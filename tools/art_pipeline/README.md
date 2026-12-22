# Art pipeline

Batch tool that turns artwork from the reference SWF into lightly modified
**candidate art** for the Art Workbench's 281 named slots. It never applies
anything: it does not write `assets/skins/active.json` or `assets/skins/imports/`.
Review every candidate yourself, then import the ones you choose in the workbench
with **Replace image…** (ADR 0006, tag `pre-restart`).

## Run

```
python tools/art_pipeline/run.py [--swf PATH] [--only TOKENS] [--resume] [--jobs N] [--no-zip]
```

- `--swf`: pass the local SWF path explicitly. If omitted, the tool checks
  the canonical file under `.scratch/` first, then `research/*.swf`,
  and stops if none exists. It never downloads the game. A different input is
  copied to the canonical path; a hash other than the recorded publisher build is
  warned about.
- `--only`: comma-separated filters: `slots`, `assets`, `mapped`, `unmapped`, a
  slot id or prefix (`actor.human`, `board.`), an asset key or name substring
  (`_r0_Down`, `bitmap_97`), or a type (`bitmap`, `sprite`, `shape`).
- `--resume`: skip jobs whose candidate already matches the current inputs and
  settings. Every stage is deterministic and idempotent; failures are logged and
  the batch continues.

Requirements: Python 3.11+, `numpy pillow resvg-py vtracer spandrel torch`
(`cairosvg` is a rendering fallback). Java is found or installed (apt, then a
Temurin JRE from GitHub). JPEXS FFDec 26.3.0 and the Real-ESRGAN anime 6B weights
are downloaded from their GitHub releases into `.scratch/tools/` and hash-checked.

## Reference art pack

The `original` profile uses this local art pack. The design decision is recorded
in ADR 0008 under `pre-restart:docs/adr/`.

Build the pack with the following command.

```
python tools/art_pipeline/original_pack.py [--swf PATH] [--resume] [--jobs N]
```

It runs the same extraction and slot layout with no modification and no upscaling,
writes each slot sheet to `original/art/slots/<slot>/candidate.png` and the pack
manifest to `original/active.json`. The game draws that pack beneath any workbench
replacement; slots with no SWF source keep the native drawing. `original/` is
ignored by git: the repository is public, so the pack never leaves your machine.
Sheets animate at the workbench default of 8 fps.

## Cinema atlas

Run from the repository root with Python 3.9+ and Godot 4.5. Set `ATLAS_PACK`
to the absolute path of the local `original` directory. Keep sheets and
comparisons in ignored scratch. Use a new output directory for each bake.

```sh
export GODOT=/Applications/Godot.app/Contents/MacOS/Godot
export ATLAS_PACK="${ATLAS_PACK:-$PWD/original}"
out=.scratch/P2-ATD1
python3 -B tools/art_pipeline/atlas.py --pack "$ATLAS_PACK" --godot "$GODOT" \
  --out "$out/work" --side 1024 --tier 2.25:astc --tier 2.25:webp --tier 3:rgba \
  --repeat --summary "$out/index-summary.json"
"$GODOT" --headless --path . -s tests/atlas_data_check.gd
"$GODOT" --path . -s tests/atlas_data_check.gd -- --render
```

`--repeat` compares the index and every encoded sheet byte for byte by
SHA-256. Without `work/index.json`, the check builds and removes a temporary
3× RGBA bake. Use the full command above for the ASTC and WebP checks.
The graphical run writes a local ZIP named `compare` with paired crops and
a JSON manifest of absolute 8-bit RGBA errors. The reference uses
`SwfScreen` frame-locked at 3×. The test drawer only reads the atlas.

### Index version 1

* `sources[file]` lists stable sprite IDs. Match the recorded `origin`,
  `scale` and `at` when a file has multiple registrations. Each sprite
  records a tile ID, source pixel trim (x, y, width, height), group, and
  transform from trimmed source pixels. A blank tile ID is transparent.
  Local transforms already undo the capture matrix. For `stage` records
  the caller applies its own offset and inverse placement. Matrices store
  the two basis columns followed by the translation. No screen pads apply.
* `clips[id]` has a total and a frame dictionary. Robot IDs are clip names.
  Shared IDs follow table keys separated by colons, e.g. `nested:exp0:1`,
  `weapons:aged:laserCartoon:2`, `effects:nombril_Down` and `loops:72`.
  Keep keys as recorded, including age zero and paired periods. Nested
  tracks use `root`, `flame` or dot-separated depth numbers. Attachments
  name a clip and local transform. Playback remains with the caller.
  `robots` keeps the look keys and part counts for fallback. Only the
  default look of robots 0, 1, 6 and 3 has images. Requests for resolved
  but unbaked outfits count as missing. `masks` stores source alpha ≥128
  as one bit per pixel in row order, least significant bit first.
* `items:<kind>` in `shared` uses zero-based indices from
  `items/items.json`. Keep the recorded `cycle` for wrapping and `total`
  for the number of bitmap rows, including repeats. Each clip from
  `cartoons/cartoons.json` has its own group with the same ID as the clip,
  `cartoons:winCartoon`, `cartoons:loseCartoon` or `cartoons:timeUpCartoon`.
  Use the original one-based frame keys. Request just the selected group
  and check readiness before drawing. The first frame is needed immediately
  at ending entry, so requesting there alone cannot ensure seamless playback.
* Each tier maps groups to sheet filenames and content IDs to tiles.
  Oversized tiles have several regions with pixel offsets. The store
  compensates for rounded bake dimensions. All sheets are premultiplied.
  Raw RGBA8 and ASTC 4×4 have no header. The WebP decoder clears RGB at
  zero alpha after lossy decoding.

Construct `AtlasStore` via `preload("res://scripts/art/atlas/atlas_store.gd").new(index, provider)`.
The provider returns a PackedByteArray for a relative sheet filename, or
empty bytes on failure. HTTP Brotli delivery must be decoded before this
boundary. Pass measured supported formats in preference order to
`request(group, pixels_per_unit, formats)`. A request holds one reference.
Call `pump()` each process frame until `ready(group)`, then use
`data.robot_frame`, `data.frame` and `sprite(id).parts`. Draw each part
uncentred with linear sampling and premultiplied blending. Retain each
additional user and release once per reference. Release all references to
a group before changing its tier. Inspect `fallbacks` and `data.missing`
for diagnostics. Budget mounted VFS bytes even after texture release.
`budget` lists per-sheet payloads excluding codec and driver scratch.

## Stages

1. **Extract**: FFDec exports shapes and sprite frames as SVG, bitmaps as PNG and
   the symbol-class table into `.scratch/swf-export/`, once per SWF hash. If Java
   cannot run, `swf_fallback.py` exports shapes (solid, gradient and bitmap
   fills) and bitmaps; sprite timelines (all characters and animations), morph
   shapes and exact gradient strokes are then missed and listed in `summary.json`.
2. **Manifest** (`manifest.csv`): one row per kept asset with its slot guess.
   Tiny fragments, empty symbols and content-hash duplicates are skipped (slot
   sources are always kept). Slot sources come from `config.json`, grounded in the
   AS3 (`_propNum` pickup frames, `_bombMc` clips, `Art_Portal_<id>`, `_brick5`
   frames) and the evidence records. Assets nothing references are `unmapped`.
3. **Palette**: `palette.json` is the 64-colour master palette clustered from every
   vector fill, stroke and gradient stop. Per-asset palettes are in
   `.scratch/art_pipeline/palettes/` and copied into each candidate.
4. **Render**: vectors render at 4x with resvg, cropped to their content.
5. **Modify** (CPU, deterministic, per slot in `config.json`): `hue_shift_deg`,
   `saturation_scale`, `value_scale`, `outline_scale` (SVG stroke widths; dark
   linework for bitmaps), `remap_strength` with the editable
   `target_palette.json` (change a `to` colour to recolour everything nearest its
   `from`), and an img2img hook (below). `modify_by_prefix` and a slot's own
   `modify` entry override the defaults.
6. **Upscale**: bitmaps only, 4x with Real-ESRGAN x4plus anime 6B through
   spandrel on CPU. Bitmaps embedded inside vector art are rendered, not upscaled.
7. **Cleanup**: pixels snap to the job's target palette (its own area-weighted
   colours, remapped and shifted; alpha kept), are re-traced with vtracer in
   colour mode and render at the slot size. Colour comes from the trace; alpha
   (glows, shadows, edges) from the snapped raster. Sheets follow the workbench:
   a strip, or four rows facing Down, Right, Up, Left.
8. **Review**: `candidates/` holds, per slot (`slots/<slot>/`) and per asset
   (`assets/<key>/`): `candidate.png` (import this), `before.png`, `after.png`,
   `diff.png`, traced `vectors/`, `palette.json` and `meta.json` (change %, frames
   across/rows for the workbench). `candidates/review.html` shows original,
   candidate and difference with slot/type filters and the over-15% flag.
   `candidates.zip` packs the folder; `candidates-slots.zip` holds only the slot
   candidates and their review page, a much smaller download.

Change % is the mean premultiplied RGB-or-alpha difference over visible pixels of
the preview. Defaults (hue 12°, saturation ×1.15, outline ×1.2) put characters
near 10%; greys and glassy pickups change less because a hue shift barely moves them.

### img2img hook

Set `img2img.export_inputs` to write the 4x working frames to
`.scratch/art_pipeline/img2img_inputs/<job folder>/<asset>__f<frame>.png`. Run them
through ComfyUI, Krita or another tool, save results with the same relative names
under the folder named by `img2img.dir`, and run again. Results are resized onto
the frame, blended by `img2img.strength`, keep the original alpha and still pass
through palette snapping and vectorisation.

## Notes

- Character slots use robots by colour (human `_r0`, ruby `_r1`, mint `_r6`, gold
  `_r3`). The recorded Cinema roster is `_r0` with AI `_r5`, `_r3`, `_r4`; edit the
  slot sources to switch. Every robot also has asset candidates.
- `Art_Portal_2` is blue in the SWF, though the slot is named purple.
- 18 slots have no SWF source: action poses, protection blink and portal transit
  overlays, the five touch controls, and the screen frame, HUD panels and menu
  buttons. The end cartoons are full-screen clips squeezed into 64x64 outcome slots.
- Never commit the SWF, `.scratch/`, `candidates/`, `original/` or the zips.

## Slots and sources

`catalog.json` lists every workbench slot (id, category, size). It mirrors
`scripts/art/catalog.gd`; `tests/art_catalog_check.gd` fails when they differ and
rewrites it with `WRITE_CATALOG=1`. `config.json` holds one source decision per slot;
`run.py` refuses to start while a catalogue slot has none.

Sources for the complete game: all eight robots (`_r0`–`_r7`), the horse
(`_r0_forg_*`) and dragon (`_r0_Elephant_*`) rides and their `prop` frames (46, 47),
the coin (`prop` frame 36), crocodile (`Art_Crocodile` frames 1 and 25), toy hand
(`Art_ToyHand_Down`), belt (`Art_ConveyorBelt_1`), candy machine (`Art_CandyMachine`),
spellbook (`Art_Spellbook`) and its signs (`Art_Sign_Red`/`Art_Sign_Blue`), the Green
Zone ground tile (`_brick5` frame 160) and progress bar (`r0_progress`), and the screen
backgrounds (`UI_MainMenu`, `UI_SETTING`, `UI_SELECTCHARACTER`, `UI_CONTROLS`,
`UI_LEVEL_COMPLETED_ONEP`, `UI_Dress Up`, `UI_GAMEOVERONEP`, `UI_CONGRATULATIONSONEP`).

Stage-set boxes come from `_brick5` frames as each set's map data selects them
([tile evidence](../../docs/evidence/edition-5-stage-tiles.md)): `solid_N` and
`soft_N` are the set's fixed and soft art choices, of which each round draws two.

Slots with no SWF source (`source: null`, 86 of 281; they keep native drawing):

- Every hat and outfit look (64): drawn inside the robot clips, no separate symbol.
- Character action poses (8), protection blink and portal transit overlays (2),
  touch controls (5) and seven interface panels and button states.

