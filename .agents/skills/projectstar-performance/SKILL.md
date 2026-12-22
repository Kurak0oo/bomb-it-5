---
name: projectstar-performance
description: Use for Projectstar arena performance work, deterministic simulation and AI optimization, atlas loading, rendering and phone benchmark review.
---

# Projectstar performance

[AGENTS.md](../../../AGENTS.md), [worker.md](../../../docs/agents/worker.md) and the assignment brief override both skills.
This guide overrides [godot-optimization](../godot-optimization/SKILL.md). Links assume repository installation.
Keep behavior, original art and timing identical across hosts. Only the ui role handles visuals.
Follow the assigned gate. For implementation work launch first, then run focused checks, compare per-tick hashes and verify protected files remain unchanged.
Never relax thresholds or change goldens to pass.

## Physical iPhone targets

A requires at least 35 updates/s over 60 s and CPU work per updating frame at most 28 ms median and 33 ms p95.
Aim for B at 16 ms median. Require zero gaps over 100 ms and zero image decodes, resizes or new image textures during play.
Touch to first changed frame must stay below 100 ms p95. Keep peak WASM memory at or below baseline and work to reduce it.

| Mean allowance per update | ms |
|---|---:|
| Actors, board, HUD and refresh | 6 |
| Image work | 0.5 |
| Scene traversal | 2 |
| State reads and copies | 2 |
| Test probes | 0 |
| Engine draw and other | 5 |
| Enemy AI | 4 |
| Browser and engine gap | 4 |
| Rules | 2.5 |
| Host step and remainder | 1 |
| Total | 27 |

## State and search

Preserve the [35 Hz scheduler](../../../scripts/simulation/tick_scheduler.gd) and seeded AVM draws.
Presentation and copying dominate. Rules and collision took only 2.7 ms combined.
Avoid ECS for four robots and a few dozen objects. Reordering rules risks determinism.
Use packed arrays narrowly for search, grid and slots to reduce lookups and copying.

Keep [snapshot()](../../../scripts/simulation/bomb_simulation.gd) unchanged for tests, playground, history and replay.
Production consumers borrow live references read-only within a frame. Hash before and after each consumer in debug/tests.
Refresh points and assign missing bomb serials once before pre-step AI reads. Freeze rule writes during command collection.
Skip scheduler deep copies of observations and commands except that rejected commands need an owned original for retry.
Pass pause, session and bindings separately. Interpolate from two packed position arrays without retaining old snapshots.

Derive 255 PackedInt32Array flag entries and ordered occupants from the authoritative arrays and dictionaries.
Update on every write and compare against a rebuild after every update. The 17×15 grid already partitions space for AI.
Avoid quadtrees and actor-wide bit packing. Check these exceptions individually.

- Separate flying bombs. Movement._passable and _occupied ignore them while Perception.is_open counts them.
- Preserve first-bomb order in _passable when a mine shares a cell with a bomb.
- Toy-hand arms block AI search alone. Portals, belts and crocodiles pass can_stand but fail empty.
- In [AI search](../../../scripts/simulation/ai_search.gd), keep earliest insertion among equal minimum estimates. A heap risks changing ties.
  Use generation counters to reset packed parent, estimate and length data.

Compare full rounds across four modes, every arena and three seeds each. Match every tick hash, AI command and random draw.
Report median and whole-step p99. A median gain can hide a p99 regression, which fails the AI gate.

## Retained arena drawing

Keep the old arena selectable until all content is accepted. Keep SwfScreen for menus and results with an atlas adapter,
and its source PNG path for reference. Use a no-display control and replay identical draw lists through pooled Sprite2D,
RenderingServer canvas items and a single moving-sprite _draw node. Choose the fastest correct replay.
If even that costs over 10 ms, stop and escalate.

Resolve sprite and clip IDs to integers at round load. Preserve [GameActors](../../../scripts/ui/game_actors.gd) _step order,
Flash timing and AS3 citations. Convert _show calls to slot writes. Procedural animation would replace original art.
Keep transforms for movement, flips and blinking. Pool sound players and fixed draw slots to avoid node churn.
Track sprite, transform, colour, order and dirty flags. Allocate no arrays, dictionaries, strings or nodes per frame.
Draw static cells once and update only changed cells, slots and HUD values. Define ownership and cleanup for pause, retry, scene change and exit.
Batch atlases with one material. Count extra calls for spawn blink offsets, glow and blend exceptions.
Preserve display order even when robots pass behind blocks. Compare art, transform, colour and order per tick with identical inputs.
Resolve the first state or draw discrepancy before pixels. The owner judges visuals and motion on the phone.

## Loading and size

ASTC atlases avoid runtime decoding. Announce missing ASTC and use the recorded fallback.
Prefetch next-screen sheets in the background, uploading at most one per frame. Drop response bytes after upload.
Virtual filesystem storage duplicated 67 MB of GPU sheets in memory. Use a compact binary atlas index to avoid parsing actors.json.
Use content hashes for caching and handle cleared caches. Check offline retry.
Trim unused resources and test tools at export because GDScript lacks tree shaking.
Only separately authorized template experiments may evaluate speed flags and module trimming on unmodified Godot.
Require at least 10% lower median CPU and at most 3 MB extra compressed download, subject to host support.

## Validation

Use iOS Simulator wherever possible for routine checks. Reserve physical evidence for final performance validation.
On the same powered iPhone disable Low Power Mode. Use Cinema, three opponents, seed 4242, scripted inputs and an injected game clock.
Alternate builds for at least three runs each, cooling three minutes between runs. Keep the Mac idle during measurements.
Compare matching update numbers. Report median, p95, p99, worst, updates/s, draw calls, memory and all discarded runs.
Include a timer-free run. Confirm all modes and arenas and ten minutes of continuous play for heat.

After A passes, proceed to full arena coverage. For 28–40 ms misses isolate one over-budget part for one task.
If cost is distributed across scripts, price compiled hot loops for the owner. Above 40 ms or after the replay stop,
propose a small TypeScript/PixiJS comparison using identical sheets before considering any rewrite.

See [environment facts](../../../docs/agents/env-facts.md) for exact headless commands.
Use the Mac Godot binary, a declared log path with an existing parent for logging aborts and headless import for missing caches.
Bound launches with --quit-after and avoid interactive debugging. Keep worktrees pack-free without symlinks.
Missing title and bomb images, Cinema board and unlock tip failures occurred on pack-free base. Reproduce on base and recheck
the exact candidate with the pack. The 845 threshold depends on C6-R3b. Report every case_runner.gd still-in-use warning.
Headless Chrome may abort with signal 6. Mark unavailable browser checks SKIPPED and follow the assigned gate.
