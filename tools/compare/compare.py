"""Comparison loop: the same case in the reference player and in Godot, diffed.

    compare.py record CASE   reference player -> committed golden node dumps (+ local PNGs)
    compare.py record CASE --reference-only
                             reference player -> local PNGs only, committed goldens untouched
    compare.py check CASE    Godot -> node diff against goldens (nodes and traces only)
    compare.py check --pixels CASE
                             also score SSIM/ΔE against the local reference captures
    compare.py run CASE      record (when the SWF and player are present), then check
    compare.py all           check every case's nodes and traces
    compare.py accept CASE   after the owner accepts a screen: its scores become the floor
    compare.py diff CASE --dumps DIR
                             node diffs of Godot dumps already written to DIR (the dev
                             playground's Diff panel), as JSON on stdout

`check` compares state before pixels: every capture's node diff (and every tick of a
`trace` action, tools/compare/tick_trace.py) runs first and the report names the first place
the replays part (`first divergence`). The per-change loop is nodes and traces; SSIM/ΔE run
only with `--pixels`, only for captures whose nodes match (and, when the case lists
`pixel_captures`, only for those keyframes). `check --pixels CASE` scores pixels at
acceptance, and `accept` needs a report made with `--pixels`.

`record` needs the SWF and a reference player built with `-Display`/`build.sh`. `check`
needs only Godot 4.5, so agents without the SWF can still run the node diff. Captures
with original art stay in .scratch/compare and are never committed.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent))  # tools/, for replay_reference
import golden_io  # noqa: E402
import nodes  # noqa: E402
try:
    import pixels  # noqa: E402
except ImportError as _pixels_error:  # numpy or Pillow missing: node diffs (`diff`) still work
    class _MissingPixels:
        def __getattr__(self, name, error=_pixels_error):
            raise ImportError(f'pixel scoring needs numpy and Pillow: {error}')
    pixels = _MissingPixels()
import tick_trace as traces  # noqa: E402

CASES = HERE / 'cases'
GOLDENS = ROOT / 'tests' / 'goldens'
WORK = ROOT / '.scratch' / 'compare'
DEFAULT_SWF = ROOT / '.scratch' / 'edition-5-research' / 'agame-bomb-it-5-zh-fix.swf'
FLOOR_SLACK = {'ssim': 0.001, 'delta_e': 0.25}
# Filters the reference player does not draw (Ruffle's wgpu backend: render/wgpu/src/filters.rs).
UNRENDERED_FILTERS = ('GradientGlowFilter', 'GradientBevelFilter')


def load_case(name):
    path = CASES / f'{name}.json'
    if not path.is_file():
        raise SystemExit(f'No case {name!r}; cases: {", ".join(sorted(p.stem for p in CASES.glob("*.json")))}')
    case = json.loads(path.read_text(encoding='utf-8'))
    captures = [a['capture'] for a in case['actions'] if 'capture' in a]
    names = captures + [n for n, _ in case_traces(case)]
    if not names or len(set(names)) != len(names):
        raise SystemExit(f'{name}: a case needs at least one capture or trace, each with a unique name')
    for _trace, ticks in case_traces(case):
        if not isinstance(ticks, int) or ticks < 1:
            raise SystemExit(f'{name}: trace {_trace} needs "ticks" of at least 1')
    return path, case, captures


def case_traces(case):
    """(name, ticks) of each `trace` action: N single frames, the scene dumped after each."""
    return [(a['trace'], a.get('ticks')) for a in case['actions'] if 'trace' in a]


def default_player():
    base = ROOT / '.scratch' / 'edition-5-research' / 'ruffle-runtime' / 'target' / 'ci' / 'probe'
    return base.with_suffix('.exe') if platform.system() == 'Windows' else base


def default_godot():
    if os.environ.get('GODOT'):
        return os.environ['GODOT']
    mac = Path('/Applications/Godot.app/Contents/MacOS/Godot')
    if mac.exists():
        return str(mac)
    return shutil.which('godot') or shutil.which('godot4') or 'godot'


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def reference_sha256(case_path):
    """Hash of what the reference player runs: Godot-only fields (godot_*) and Godot-only
    actions (only godot_* fields) may change freely."""
    case = json.loads(Path(case_path).read_text(encoding='utf-8'))
    strip = lambda a: {k: v for k, v in a.items() if not k.startswith('godot_')}
    case = dict(strip(case), actions=[strip(a) for a in case['actions'] if strip(a)])
    return hashlib.sha256(json.dumps(case, sort_keys=True).encode()).hexdigest()


def replay_case(name, player, swf, out=None):
    """Replay the case in the reference player into WORK/<name>/reference (or `out`).

    Shared by `record` (goldens + local PNGs) and `record --reference-only` (local PNGs only).
    Returns the case path, its captures, their replay frames, the fps setting, the SWF and
    player hashes, and the directory the captures were written to.
    """
    from replay_reference import ReferenceSession, SWF_SHA256
    case_path, case, captures = load_case(name)
    if not swf.is_file():
        raise SystemExit(f'record needs the SWF at {swf} (pass --swf)')
    if sha256(swf) != SWF_SHA256:
        raise SystemExit('Not the recorded publisher SWF')
    if not player.is_file():
        raise SystemExit(f'Reference player not built: {player} (run tools/reference_player/build.sh)')
    import tempfile
    if out is None:
        out = WORK / name / 'reference'
        shutil.rmtree(out, ignore_errors=True)
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    # Same reason as replay_reference: Ruffle rejects dot-prefixed SWF paths.
    with tempfile.TemporaryDirectory(prefix='bombit5-compare-') as staging:
        loaded = Path(staging) / 'original.swf'
        loaded.write_bytes(swf.read_bytes())
        session = ReferenceSession(player, loaded, out)
        frames, trace_frames, fps = {}, {}, None
        ok = False
        try:
            for action in case['actions']:
                if 'fixture' in action:
                    session.fixture(action['fixture'])
                if 'command' in action:
                    fps = session.command(action['command'])['fps_setting']
                if 'capture' in action:
                    capture = action['capture']
                    fps = session.command(f'display {capture}.display.json')['fps_setting']
                    session.capture(capture)
                    frames[capture] = session.frame
                if 'trace' in action:
                    # One frame at a time, the scene after each (no PNG: traces are state only).
                    trace_frames[action['trace']] = []
                    for tick in range(action['ticks']):
                        session.command('step 1')
                        fps = session.command(f'display {action["trace"]}.t{tick:04d}.display.json')['fps_setting']
                        trace_frames[action['trace']].append(session.frame)
            ok = True
        finally:
            session.close(check=ok)
    return {'case_path': case_path, 'captures': captures, 'frames': frames, 'trace_frames': trace_frames,
            'fps': fps, 'swf_sha256': sha256(swf), 'player_sha256': sha256(player), 'out': out}


def reference_meta(name, case_path, swf_sha256):
    """The committed meta, after checking the replay inputs match it before anything replays."""
    meta_path = GOLDENS / name / 'meta.json'
    if not meta_path.is_file():
        try:
            shown = meta_path.relative_to(ROOT)
        except ValueError:
            shown = meta_path
        raise SystemExit(f'{name}: no committed goldens at {shown}; '
                         'the reference would not correspond to the golden')
    meta = json.loads(meta_path.read_text(encoding='utf-8'))
    problems = []
    if meta.get('swf_sha256') != swf_sha256:
        problems.append(f'swf_sha256 is {meta.get("swf_sha256")}, replayed {swf_sha256}')
    if meta.get('case_sha256') not in (reference_sha256(case_path), sha256(case_path)):
        problems.append(f'case_sha256 is {meta.get("case_sha256")}, replayed {reference_sha256(case_path)}')
    if problems:
        raise SystemExit(f'{name}: the reference would not correspond to the golden: ' + '; '.join(problems))
    return meta


def scene_exclusions(case, name, capture, golden, other):
    """What neither side can reproduce when a scene is diffed: a screen's random effects
    (FallSnow's confetti) and the text, clip frames and alpha the original drives on the host
    clock. Both `check` and reference verification run this; only `check` applies owner edits
    and localization (the golden alone is the owner's screen, the replay is the original).

    Returns the two scenes, the effects report, the pixel masks for what was taken out, and
    the case fields that named it."""
    golden, other, effects = nodes.split_effects(golden, other, effects_of(name, capture))
    masks = [b for e in effects.values() for b in e['bounds']]
    # Text the original takes from the host's wall clock (TIME: `Game.countTime` polls
    # `new Date().getSeconds()`, which the reference player does not step with its frames)
    # cannot match frame for frame; the case names it: only its presence is compared, and
    # its place is left out of the pixel score.
    wall_clock = case.get('wall_clock_text', {})
    for side in (golden, other):
        for n in side['nodes']:
            if any(nodes.path_endswith(n['path'], suffix) for suffix in wall_clock):
                n.pop('text', None)
                if side is golden and n.get('render_bounds'):
                    masks += [n['render_bounds']]
    # Likewise a clip frame the original drives on the host's clock (TweenMax: the
    # map-loading screen's progress bar): present and placed, its frame not compared.
    wall_frames = case.get('wall_clock_frame', {})
    for side in (golden, other):
        for n in side['nodes']:
            if any(nodes.path_endswith(n['path'], suffix) for suffix in wall_frames):
                n.pop('frame', None)
                if side is golden and n.get('render_bounds'):
                    masks += [n['render_bounds']]
    # And a clip whose alpha the original tweens on the host's clock (TweenMax.from: the
    # projectiles' 0.2 s fade-in), named by class: present, placed and framed, its alpha not
    # compared and its place left out of the pixel score.
    wall_alpha = case.get('wall_clock_alpha', {})
    faded_paths = {n['path'] for n in golden['nodes'] if n.get('class') in wall_alpha}
    for side in (golden, other):
        for n in side['nodes']:
            if n['path'] in faded_paths:
                n.pop('alpha', None)
                if side is golden and n.get('render_bounds'):
                    masks += [n['render_bounds']]
    return {'golden': golden, 'other': other, 'effects': effects, 'masks': masks,
            'wall_clock_text': wall_clock, 'wall_clock_frame': wall_frames,
            'wall_clock_alpha': faded_paths}


def _is_effect_node(node, how):
    """Whether a replayed node is the effect the layout declares, not a static node that
    happens to sit at the effect's path: the layout names the class (`flash.display::Bitmap`
    for FallSnow), or a kind when it has no class."""
    declared = how.get('class')
    if declared:
        return node.get('class') == declared
    declared = how.get('kind')
    if declared:
        return node.get('kind') == declared
    return True


def _tag_original_effects(scene, effects):
    """Mark the replayed original's effect nodes like Godot marks its own (the display-list
    dump has no such field), so `nodes.split_effects` takes them out of both sides.

    Only a node at the effect's path whose class/kind is the one the layout declares is
    tagged: a static or wrong-class node stays in the scene, so it shows up as an extra
    node instead of being silently dropped with the golden effect's bounds."""
    by_path = {path: (effect, how) for effect, how in effects.items() for path in how.get('nodes', {})}
    tagged = []
    for n in scene['nodes']:
        effect, how = by_path.get(n['path'], (None, None))
        tagged.append(dict(n, effect=effect) if effect and _is_effect_node(n, how) else n)
    return dict(scene, nodes=tagged)


def _scene_problems(case, name, golden_path, capture, replayed):
    """Differences between the replayed display list and one committed golden, briefly.

    Both sides here are the original (the committed golden and this replay), so owner edits
    and localization are not applied: they would invent differences. Only the exclusions
    `check` also makes before its node diff are applied."""
    if not golden_io.exists(golden_path):
        return [f'capture {capture} has no committed golden']
    frame = replayed['frames'].get(capture)
    if frame is None:
        return [f'capture {capture} has no replayed frame']
    try:
        dump = json.loads((Path(replayed.get('out') or WORK / name / 'reference') / f'{capture}.display.json')
                          .read_text(encoding='utf-8'))
        scene = nodes.normalize_reference(dump)
    except (OSError, ValueError) as error:
        return [f'capture {capture} replayed no readable display list ({error})']
    scene['frame'] = frame
    golden = golden_io.load(golden_path)
    scene = _tag_original_effects(scene, effects_of(name, capture))
    shared = scene_exclusions(case, name, capture, golden, scene)
    # `check` fails on an effect whose rules do not hold; refusing only when the scene has
    # no differences would drop the effect and mask its bounds.
    differences = [f'{effect}: {"; ".join(how["problems"])}'
                   for effect, how in shared['effects'].items() if not how['passed']]
    report = nodes.diff(shared['golden'], shared['other'], replayed.get('tolerances'))
    differences += [f'missing {path}' for path in report['missing']]
    differences += [f'extra {path}' for path in report['extra']]
    differences += [f'{item["path"]}: {"; ".join(item["problems"])}' for item in report['mismatches']]
    # Like `check`, refuse only what `nodes.diff` calls a difference: a hidden golden node
    # the replay does not build is not missing (`matched < reference_nodes`).
    if not differences:
        return []
    return [f'capture {capture} scene differs: ' + '; '.join(differences[:5])]


def verify_reference_goldens(name, replay, meta=None):
    """Fail unless the committed goldens describe the same case, SWF, capture frames and scene
    as the replay, so the local reference PNGs can stand in for the goldens' original capture.

    The scene is rebuilt from the replayed display lists exactly as `record` makes the goldens,
    then diffed with the same node diff as `check` (it reads display-list paths and fields, not
    the per-run Ruffle `name`). A different player build is accepted when its scene matches:
    the meta's player recorded the golden, and scene equality is the evidence.
    """
    if meta is None:
        meta = reference_meta(name, replay['case_path'], replay['swf_sha256'])
    case = json.loads(Path(replay['case_path']).read_text(encoding='utf-8'))
    replay = dict(replay, tolerances=case.get('tolerances'))
    problems = []
    frames = meta.get('frames') or {}
    for capture in replay['captures']:
        recorded, replayed = frames.get(capture), replay['frames'].get(capture)
        if recorded != replayed:
            problems.append(f'capture {capture} is at frame {recorded}, replayed {replayed}')
            continue
        problems += _scene_problems(case, name, GOLDENS / name / f'{capture}.json', capture, replay)
    if problems:
        raise SystemExit(f'{name}: the reference would not correspond to the golden: ' + '; '.join(problems))
    return {'player_sha256': replay.get('player_sha256'),
            'player_matches': replay.get('player_sha256') == meta.get('player_sha256')}


def write_reference_provenance(out, case_path, replay, captures, golden_dir):
    """The local reference's provenance, checked by `check` before it uses the PNGs."""
    provenance = {'case_sha256': reference_sha256(case_path), 'swf_sha256': replay['swf_sha256'],
                  'player_sha256': replay.get('player_sha256'),
                  'frames': {capture: replay['frames'][capture] for capture in captures},
                  'golden_sha256': {capture: golden_io.sha256(golden_dir / f'{capture}.json') for capture in captures}}
    (out / 'reference.json').write_text(json.dumps(provenance, indent=1, sort_keys=True) + '\n', encoding='utf-8')


def record(name, player, swf, reference_only=False):
    if reference_only:
        case_path, _case, captures = load_case(name)
        if not swf.is_file():
            raise SystemExit(f'record needs the SWF at {swf} (pass --swf)')
        meta = reference_meta(name, case_path, sha256(swf))
        out, tmp = WORK / name / 'reference', WORK / name / 'reference.tmp'
        old = WORK / name / 'reference.old'
        shutil.rmtree(tmp, ignore_errors=True)
        try:
            replay = replay_case(name, player, swf, out=tmp)
            verified = verify_reference_goldens(name, replay, meta)
            write_reference_provenance(tmp, case_path, replay, captures, GOLDENS / name)
            # Swap the verified replay in only now; restore the old reference if the swap fails.
            shutil.rmtree(old, ignore_errors=True)
            if out.exists() or out.is_symlink():
                out.rename(old)
            try:
                tmp.rename(out)
            except BaseException:
                if old.exists():
                    old.rename(out)
                raise
            shutil.rmtree(old, ignore_errors=True)
        except BaseException:
            shutil.rmtree(tmp, ignore_errors=True)
            raise
        try:
            shown = out.relative_to(ROOT)
        except ValueError:
            shown = out
        print(f'recorded reference for {name}: {len(captures)} capture(s) in {shown}')
        if not verified['player_matches']:
            print(f'  reference player {str(verified["player_sha256"])[:12]}… differs from the golden\'s '
                  f'{str(meta.get("player_sha256"))[:12]}…; scene matches, accepting')
        return
    replay = replay_case(name, player, swf)
    case_path, captures, frames = replay['case_path'], replay['captures'], replay['frames']
    out = replay['out']
    target = GOLDENS / name
    target.mkdir(parents=True, exist_ok=True)
    for capture in captures:
        dump = json.loads((out / f'{capture}.display.json').read_text(encoding='utf-8'))
        golden = nodes.normalize_reference(dump)
        golden['frame'] = frames[capture]
        golden_io.dump(golden, target / f'{capture}.json')
    trace_frames = replay.get('trace_frames') or {}
    for trace_name, ticks in trace_frames.items():
        scenes = []
        for tick, frame in enumerate(ticks):
            dump = json.loads((out / f'{trace_name}.t{tick:04d}.display.json').read_text(encoding='utf-8'))
            scene = nodes.normalize_reference(dump)
            scene['frame'] = frame
            scenes.append(scene)
        golden_io.dump(traces.encode(scenes), target / f'{trace_name}.trace.json')
    meta = {'case': name, 'case_sha256': reference_sha256(case_path), 'swf_sha256': replay['swf_sha256'],
            'player_sha256': replay['player_sha256'], 'fps': replay['fps'], 'frames': frames,
            'note': 'Recorded by tools/compare/compare.py record; regenerate rather than edit.'}
    if trace_frames:
        meta['traces'] = trace_frames
    (target / 'meta.json').write_text(json.dumps(meta, indent=1, sort_keys=True) + '\n', encoding='utf-8')
    write_reference_provenance(out, case_path, replay, captures, target)
    print(f'recorded {name}: {len(captures)} capture(s), goldens in {target.relative_to(ROOT)}')


def run_godot(name, case_path, godot, fps):
    out = WORK / name / 'godot'
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    command = [godot, '--path', str(ROOT), '--fixed-fps', str(int(round(fps))), '--resolution', '700x510',
               '--script', 'res://tools/compare/godot_capture.gd', '--', '--case', str(case_path), '--out', str(out)]
    command += json.loads(Path(case_path).read_text(encoding='utf-8')).get('godot_args', [])
    if platform.system() == 'Linux' and not os.environ.get('DISPLAY') and shutil.which('xvfb-run'):
        command = ['xvfb-run', '-a', '-s', '-screen 0 1280x720x24'] + command
    result = subprocess.run(command, capture_output=True, text=True, timeout=600)
    (out / 'godot-stdout.log').write_text(result.stdout + result.stderr, encoding='utf-8')
    if result.returncode != 0:
        raise SystemExit(f'Godot failed ({result.returncode}); see {out / "godot-stdout.log"}')
    return out


CEILING_MARGIN = {'ssim': 0.02, 'delta_e': 2.0}


def reference_3x_player(path):
    """The player build that rendered a 3× image, from the screen's `reference-3x.json`
    (`record_screen.py record_reference_3x`). None for images recorded before it."""
    manifest = path.parent / 'reference-3x.json'
    if not manifest.is_file():
        return None
    try:
        images = json.loads(manifest.read_text(encoding='utf-8')).get('images') or {}
    except (OSError, ValueError):
        return None
    entry = images.get(path.name)
    if isinstance(entry, dict):
        return entry.get('player_sha256')
    return entry if isinstance(entry, str) else None


def resampling_ceiling(case, capture, reference_png):
    """How close the original's own 3× frame of this capture, scaled to 1×, comes to its 1×
    frame. The art pack keeps that 3× frame (record_screen.py art). None without the pack."""
    from PIL import Image
    big = None
    for layout_path in sorted((ROOT / 'scenes' / 'swf').glob('*.json')):
        layout = json.loads(layout_path.read_text(encoding='utf-8'))
        if 'screen' not in layout:
            continue  # localization.json
        if layout.get('source', {}).get('golden') == f'tests/goldens/{case}/{capture}.json':
            big = ROOT / 'original' / 'screens' / layout['screen'] / 'reference-3x.png'
    if big is None or not big.is_file():
        big = next(iter((ROOT / 'original' / 'screens').glob(f'*/reference-3x-{case}-{capture}.png')), None)
    if big is None or not big.is_file():
        return None
    # The ceiling only means the current build's render if the 3× image came from it.
    rendered_by = reference_3x_player(big)
    provenance = WORK / case / 'reference' / 'reference.json'
    reference_by = None
    if provenance.is_file():
        try:
            reference_by = json.loads(provenance.read_text(encoding='utf-8')).get('player_sha256')
        except (OSError, ValueError):
            reference_by = None
    if not rendered_by:
        print(f'  note: {big.name}: 3x ceiling image has no recorded player; it may compare builds')
    elif not reference_by:
        print(f'  note: {big.name}: reference player unknown; the 3x ceiling may compare builds')
    elif rendered_by != reference_by:
        print(f'  note: {big.name} was rendered by reference player {rendered_by[:12]}…, the reference '
              f'capture by {reference_by[:12]}…; the 3×→1× ceiling compares different player builds')
    small = WORK / case / f'{capture}-reference-3x-to-1x.png'
    Image.open(big).convert('RGB').resize((700, 510), Image.LANCZOS).save(small)
    _, masks = owner_edits(case, capture)
    # The 3× frame shows the localised fields (record_screen.py `localize`), the 1× one not.
    golden = golden_io.load(GOLDENS / case / f'{capture}.json')
    masks = masks + localize_golden(golden)[1]
    result = pixels.compare(reference_png, small, WORK / case / f'{capture}-ceiling-heatmap.png', masks=masks)
    return {k: result[k] for k in ('ssim', 'max_region_delta_e')}


def owner_edits(case, capture):
    """Owner edits of the screen recorded by this capture (from its generated layout), and
    the stage rectangles they change: original and new places, excluded from pixels."""
    for layout_path in sorted((ROOT / 'scenes' / 'swf').glob('*.json')):
        layout = json.loads(layout_path.read_text(encoding='utf-8'))
        if 'screen' not in layout:
            continue  # localization.json
        golden = layout.get('source', {}).get('golden', '')
        # The screen's main capture, another capture of the same screen (a dropdown open), or
        # a capture of a case that names the screen it shows (`screen`: the gameplay screen
        # later in the round).
        other = golden.startswith(f'tests/goldens/{case}/') and any(
            n.get('from_capture') == capture for n in layout.get('nodes', []))
        named = load_case(case)[1].get('screen') == layout.get('screen')
        if golden == f'tests/goldens/{case}/{capture}.json' or other or named:
            edits = layout.get('owner_edits', {})
            masks = []
            for info in edits.get('removed', {}).values():
                if info.get('render_bounds'):
                    masks.append(info['render_bounds'])
            for info in edits.get('moved', {}).values():
                if info.get('render_bounds'):
                    b, (dx, dy) = info['render_bounds'], info['by']
                    masks += [b, [b[0] + dx, b[1] + dy, b[2] + dx, b[3] + dy]]
            return edits, masks
    return {}, []


def localize_golden(golden):
    """The golden as the original shows it with its branding system: each NewTransText field
    still showing its authoring placeholder gets its en-US text (layout.py `_localized_text`,
    which the layouts and the art use too). The local 1× reference capture still shows the
    placeholder, so each such field's place is left out of the pixel score (returned)."""
    sys.path.insert(0, str(HERE.parent / 'convert'))
    from layout import _localized_text
    by_path = {n['path']: n for n in golden['nodes']}
    nodes, masks = [], []
    for n in golden['nodes']:
        text = _localized_text(n, by_path.get(n['path'].rsplit('/', 1)[0]))
        if text is not None:
            n = dict(n, text=text)
            if n.get('effective_visible') and n.get('render_bounds'):
                masks.append(n['render_bounds'])
        nodes.append(n)
    return dict(golden, nodes=nodes), masks


def effects_of(case, capture):
    """The run-time effects (`effects`, layout.py) of the screen this capture records."""
    for layout_path in sorted((ROOT / 'scenes' / 'swf').glob('*.json')):
        layout = json.loads(layout_path.read_text(encoding='utf-8'))
        if 'screen' not in layout:
            continue  # localization.json
        if layout.get('source', {}).get('golden') == f'tests/goldens/{case}/{capture}.json':
            return layout.get('effects', {})
    return {}


def reference_provenance_problem(name, capture, case_path, meta, golden_path):
    """Why the local reference cannot stand in for this golden, or None when it can."""
    path = WORK / name / 'reference' / 'reference.json'
    if not path.is_file():
        return 'reference.json is missing'
    try:
        provenance = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return 'reference.json is unreadable'
    if provenance.get('case_sha256') != reference_sha256(case_path):
        return 'the case changed since the reference was recorded (case_sha256)'
    frames, golden_frames = provenance.get('frames') or {}, meta.get('frames') or {}
    if frames.get(capture) != golden_frames.get(capture):
        return (f'the reference is at frame {frames.get(capture)}, the golden at '
                f'{golden_frames.get(capture)} (frames)')
    recorded = (provenance.get('golden_sha256') or {}).get(capture)
    if recorded != golden_io.sha256(golden_path):
        return 'the committed golden changed since the reference was recorded (golden_sha256)'
    return None


def node_entry(case, name, capture, golden, actual):
    """The node diff of one scene (a capture, or one tick of a trace), after the exclusions
    both sides share; returns the report entry and the regions the pixel score leaves out."""
    edits, masks = owner_edits(name, capture)
    golden = nodes.apply_owner_edits(golden, edits)
    frames = case.get('godot_owner_frames', {}).get(capture, {})
    if frames:
        golden, frame_masks = nodes.apply_owner_frames(golden, frames)
        masks = masks + frame_masks
    golden, placeholder_masks = localize_golden(golden)
    masks = masks + placeholder_masks
    # What neither side can reproduce (a screen's random effects, and the text, clip frames
    # and alpha the original drives on the host clock) is taken out of both sides here and
    # out of the pixel score. Reference verification makes the same exclusions.
    shared = scene_exclusions(case, name, capture, golden, actual)
    golden, actual = shared['golden'], shared['other']
    effects = shared['effects']
    masks = masks + shared['masks']
    # A filter the reference player cannot draw (Ruffle's wgpu backend skips GradientGlowFilter
    # and GradientBevelFilter: the invincible robot's colour cycle) is drawn by Godot only;
    # its node's place is left out of the pixel score.
    unrendered = [n for n in golden['nodes'] if n.get('effective_visible') and n.get('render_bounds')
                  and any(f.get('type') in UNRENDERED_FILTERS for f in n.get('filter_list') or [])]
    masks = masks + [n['render_bounds'] for n in unrendered]
    # Flash applies a clip's alpha to each shape inside it, so overlapping shapes add up;
    # a baked image fades as one. Where the case says so (`composite_alpha`), a faded
    # baked node's place is left out of the pixel score (its alpha is still compared).
    if case.get('composite_alpha'):
        baked = {n['path'] for n in actual['nodes'] if n.get('baked')}
        faded = [n for n in golden['nodes'] if n.get('effective_visible') and n.get('render_bounds')
                 and n.get('alpha', 1.0) < 1.0 and n['path'] in baked]
        masks = masks + [n['render_bounds'] for n in faded]
    else:
        faded = []
    entry = {'node': nodes.diff(golden, actual, case.get('tolerances'))}
    if unrendered:
        entry['unrendered_filters'] = sorted(n['path'] for n in unrendered)
    if faded:
        entry['composite_alpha'] = sorted(n['path'] for n in faded)
    if shared['wall_clock_text']:
        entry['wall_clock_text'] = sorted(shared['wall_clock_text'])
    if shared['wall_clock_frame']:
        entry['wall_clock_frame'] = sorted(shared['wall_clock_frame'])
    if shared['wall_clock_alpha']:
        entry['wall_clock_alpha'] = sorted(shared['wall_clock_alpha'])
    if effects:
        entry['effects'] = {k: {f: v[f] for f in ('original', 'godot', 'problems', 'passed')} for k, v in effects.items()}
        entry['node']['passed'] &= all(e['passed'] for e in effects.values())
    if edits.get('removed') or edits.get('moved'):
        entry['owner_edits'] = {'removed': sorted(edits.get('removed', {})), 'moved': sorted(edits.get('moved', {}))}
    if frames:
        entry['owner_frames'] = sorted(frames)
    return entry, masks


def pixel_entry(case, name, capture, case_path, meta, golden_dir, out, floor, masks):
    """SSIM and regional ΔE for one capture against the local reference PNG."""
    reference_png = WORK / name / 'reference' / f'{capture}.png'
    if not reference_png.is_file():
        return {'passed': None, 'skipped': 'no local reference capture (record on the SWF machine)'}
    stale = reference_provenance_problem(name, capture, case_path, meta, golden_dir / f'{capture}.json')
    if stale:
        return {'passed': None, 'skipped': 'local reference is stale or unverified: re-run record --reference-only',
                'reason': stale}
    thresholds = dict(case.get('thresholds', {}))
    ceiling = resampling_ceiling(name, capture, reference_png)
    if ceiling:
        # No 3× pipeline can beat the original's own 3× render scaled to 1×.
        base = dict(pixels.DEFAULT_THRESHOLDS, **thresholds)
        thresholds['ssim'] = min(base['ssim'], ceiling['ssim'] - CEILING_MARGIN['ssim'])
        thresholds['delta_e'] = max(base['delta_e'], ceiling['max_region_delta_e'] + CEILING_MARGIN['delta_e'])
    if capture in floor:
        base = dict(pixels.DEFAULT_THRESHOLDS, **thresholds)
        thresholds['ssim'] = max(base['ssim'], floor[capture]['ssim'] - FLOOR_SLACK['ssim'])
        thresholds['delta_e'] = min(base['delta_e'], floor[capture]['max_region_delta_e'] + FLOOR_SLACK['delta_e'])
    result = pixels.compare(reference_png, out / f'{capture}.png',
                            WORK / name / f'{capture}-heatmap.png', thresholds, masks)
    if ceiling:
        result['ceiling'] = ceiling
    return result


def check(name, godot, pixels=False):
    # Callers keep passing the flag as `pixels` (the CLI's --pixels); in the body the
    # boolean is `score_pixels` so the module `pixels` stays available.
    score_pixels = pixels
    pixels = sys.modules[__name__].pixels
    case_path, case, captures = load_case(name)
    golden_dir = GOLDENS / name
    meta_path = golden_dir / 'meta.json'
    if not meta_path.is_file():
        raise SystemExit(f'No goldens for {name}; run `compare.py record {name}` on a machine with the SWF')
    meta = json.loads(meta_path.read_text(encoding='utf-8'))
    if meta['case_sha256'] not in (reference_sha256(case_path), sha256(case_path)):
        raise SystemExit(f'{name}: the case changed since its goldens were recorded; record again')
    floor_path = golden_dir / 'floor.json'
    floor = json.loads(floor_path.read_text(encoding='utf-8')) if floor_path.is_file() else {}
    out = run_godot(name, case_path, godot, meta['fps'])
    report = {'case': name, 'captures': {}, 'traces': {}, 'pixels': score_pixels, 'passed': True,
              'case_sha256': reference_sha256(case_path),
              'golden_sha256': {capture: golden_io.sha256(golden_dir / f'{capture}.json')
                                for capture in captures}}
    keyframes = case.get('pixel_captures')
    diffs = diff_dumps(name, out)
    for capture, entry in diffs['captures'].items():
        masks = diffs['masks'][capture]
        # State first: pixels only once the scene's nodes match, and only on the case's
        # keyframes when it lists them. Without --pixels the per-change loop leaves them
        # for acceptance.
        if not entry['node']['passed']:
            entry['pixel'] = {'passed': None, 'skipped': 'nodes differ: fix the state first'}
        elif not score_pixels:
            entry['pixel'] = {'passed': None, 'skipped': 'pixels run at acceptance: check --pixels'}
        elif keyframes is not None and capture not in keyframes:
            entry['pixel'] = {'passed': None, 'skipped': 'not one of the case\'s pixel_captures'}
        else:
            entry['pixel'] = pixel_entry(case, name, capture, case_path, meta, golden_dir, out, floor, masks)
        report['captures'][capture] = entry
        report['passed'] &= entry['node']['passed'] and entry['pixel']['passed'] is not False
    report['traces'] = diffs['traces']
    report['passed'] &= all(t['passed'] for t in diffs['traces'].values())
    report['first_divergence'] = diffs['first_divergence']
    (WORK / name / 'report.json').write_text(json.dumps(report, indent=1) + '\n', encoding='utf-8')
    print_report(report)
    return report

def diff_dumps(name, out, partial=False):
    """Node diffs of the Godot dumps in `out` against the committed goldens, in case order:
    what `check` reports before pixels, and what the dev playground's Diff panel shows.

    Returns {'captures': {capture: entry}, 'masks': {capture: pixel masks}, 'traces':
    {trace: summary}, 'first_divergence'}. With `partial`, a capture without a dump is left
    out, and so is a trace tick without one (the playground diffs one capture or tick, or a
    replay that stopped early); `check` needs every dump."""
    _case_path, case, _captures = load_case(name)
    golden_dir = GOLDENS / name
    result = {'captures': {}, 'masks': {}, 'traces': {}}
    order = []  # (label, tick, node diff) in case order, for the first divergence
    for action in case['actions']:
        if 'capture' in action:
            capture = action['capture']
            dump = out / f'{capture}.nodes.json'
            if partial and not dump.is_file():
                continue
            golden = golden_io.load(golden_dir / f'{capture}.json')
            actual = json.loads(dump.read_text(encoding='utf-8'))
            entry, masks = node_entry(case, name, capture, golden, actual)
            result['captures'][capture] = entry
            result['masks'][capture] = masks
            order.append((capture, None, entry['node']))
        if 'trace' in action:
            trace_name = action['trace']
            scenes = traces.decode(golden_io.load(golden_dir / f'{trace_name}.trace.json'))
            ticks = []
            for tick, golden in enumerate(scenes):
                dump = out / f'{trace_name}.t{tick:04d}.nodes.json'
                if partial and not dump.is_file():
                    continue
                actual = json.loads(dump.read_text(encoding='utf-8'))
                entry, _masks = node_entry(case, name, f'{trace_name}.t{tick:04d}', golden, actual)
                ticks.append((trace_name, tick, entry['node']))
                if partial:  # the playground shows one tick's rows and the golden's bounds
                    result.setdefault('ticks', {})[f'{trace_name}.t{tick:04d}'] = (entry, golden)
            if partial and not ticks:
                continue
            failed = [t for t in ticks if not t[2]['passed']]
            result['traces'][trace_name] = {'ticks': len(ticks), 'passed': not failed,
                                            'failed_ticks': [t[1] for t in failed],
                                            'first_divergence': traces.first_divergence(ticks)}
            order += ticks
    result['first_divergence'] = traces.first_divergence(order)
    return result


def playground_diff(name, out):
    """`diff_dumps` of whatever dumps `out` holds, for the dev playground's Diff panel: each
    capture's node diff plus, for every missing or mismatched node, the golden's stage bounds
    (`render_bounds`, else `stage_bounds`, else a small box at its matrix origin) so the panel
    can outline where the original drew it."""
    diffs = diff_dumps(name, out, partial=True)
    captures = {}
    for capture, entry in diffs['captures'].items():
        golden = golden_io.load(GOLDENS / name / f'{capture}.json')
        captures[capture] = dict(entry, bounds=_golden_bounds(entry, golden))
    # A trace tick is listed like a capture, under `<trace>.tNNNN` (its dump's name).
    for label, (entry, golden) in diffs.get('ticks', {}).items():
        captures[label] = dict(entry, bounds=_golden_bounds(entry, golden))
    return {'case': name, 'captures': captures, 'traces': diffs['traces'],
            'first_divergence': diffs['first_divergence']}


def _golden_bounds(entry, golden):
    """The golden's stage box of each missing or mismatched node of a diff entry."""
    by_path = {n['path']: n for n in golden['nodes']}
    node = entry['node']
    bounds = {}
    for path in node['missing'] + [m['path'] for m in node['mismatches']]:
        ref = by_path.get(path, {})
        box = ref.get('render_bounds') or ref.get('stage_bounds')
        if not box and ref.get('stage_matrix'):
            x, y = ref['stage_matrix'][4], ref['stage_matrix'][5]
            box = [x - 4, y - 4, x + 4, y + 4]
        if box:
            bounds[path] = box
    return bounds


def print_report(report):
    print(f'{"PASS" if report["passed"] else "FAIL"}: {report["case"]}')
    first = report.get('first_divergence')
    if first:
        where = first['at'] + (f' tick {first["tick"]}' if first['tick'] is not None else '')
        print(f'  first divergence: {where} (fix this first; later differences usually follow from it)')
        for problem in first['problems']:
            print(f'    {problem}')
    for trace_name, entry in report.get('traces', {}).items():
        print(f'  {trace_name}: trace of {entry["ticks"]} ticks, '
              + ('every tick matches' if entry['passed'] else
                 f'{len(entry["failed_ticks"])} tick(s) differ, first at tick {entry["failed_ticks"][0]}'))
    for capture, entry in report['captures'].items():
        n, p = entry['node'], entry['pixel']
        if entry.get('owner_edits'):
            e = entry['owner_edits']
            print(f'  {capture}: owner edits expected: {len(e["removed"])} removed, {len(e["moved"])} moved '
                  '(excluded from the pixel score)')
        if entry.get('owner_frames'):
            print(f'  {capture}: owner frames expected: {len(entry["owner_frames"])} clip(s) on the owner\'s '
                  'frame (excluded from the pixel score)')
        print(f'  {capture}: nodes {n["matched"]}/{n["reference_nodes"]} matched, {len(n["missing"])} missing, '
              f'{len(n["extra"])} extra, {len(n["mismatches"])} off'
              + (f'; Godot has {n["godot_unmapped_visible"]} unmapped visible nodes' if n['godot_unmapped_visible'] else ''))
        for item in n['mismatches'][:10]:
            print(f'    {item["path"]}: {"; ".join(item["problems"])}')
        for path in n['missing'][:5]:
            print(f'    missing {path}')
        if entry.get('wall_clock_text'):
            print(f'  {capture}: text on the wall clock not compared: {", ".join(entry["wall_clock_text"])}')
        if entry.get('wall_clock_frame'):
            print(f'  {capture}: clip frame on the wall clock not compared: {", ".join(entry["wall_clock_frame"])}')
        if entry.get('wall_clock_alpha'):
            print(f'  {capture}: alpha on the wall clock not compared: {", ".join(entry["wall_clock_alpha"])}')
        for effect, e in entry.get('effects', {}).items():
            print(f'  {capture}: {effect}: {e["godot"]} in Godot, {e["original"]} in the original, '
                  f'{"by its rules" if e["passed"] else "off: " + "; ".join(e["problems"][:5])} (excluded from the pixel score)')
        if p.get('skipped'):
            print(f'    pixels skipped: {p["skipped"]}')
            if p.get('reason'):
                print(f'    why: {p["reason"]}')
        elif 'error' in p:
            print(f'    pixels: {p["error"]}')
        else:
            print(f'    pixels: SSIM {p["ssim"]} (need {p["thresholds"]["ssim"]:.4g}), max region ΔE '
                  f'{p["max_region_delta_e"]} (need ≤ {p["thresholds"]["delta_e"]:.4g}), heatmap {capture}-heatmap.png'
                  + (f'; 3×→1× ceiling SSIM {p["ceiling"]["ssim"]}, ΔE {p["ceiling"]["max_region_delta_e"]}' if p.get('ceiling') else ''))


def accept(name):
    report_path = WORK / name / 'report.json'
    if not report_path.is_file():
        raise SystemExit(f'Run `compare.py check {name}` first')
    report = json.loads(report_path.read_text(encoding='utf-8'))
    if report.get('pixels') is not True:
        raise SystemExit(f'Run `compare.py check --pixels {name}` first: accepting sets pixel floors')
    if report.get('passed') is not True:
        raise SystemExit(f'{name} did not pass (see the first divergence); only a passing report sets a floor')
    stale = 'the case or its goldens changed since this report; run check --pixels <case> again'
    try:
        case_sha256 = reference_sha256(CASES / f'{name}.json')
        golden_sha256 = {capture: golden_io.sha256(GOLDENS / name / f'{capture}.json')
                         for capture in report['captures']}
    except OSError:
        raise SystemExit(stale)
    if report.get('case_sha256') != case_sha256 or report.get('golden_sha256') != golden_sha256:
        raise SystemExit(stale)
    floor = {}
    for capture, entry in report['captures'].items():
        pixel = entry['pixel']
        if pixel.get('skipped') == "not one of the case's pixel_captures":
            continue
        if not entry['node']['passed'] or pixel.get('passed') is not True:
            raise SystemExit(f'{capture} does not pass with pixels; only an accepted, passing screen sets a floor')
        floor[capture] = {k: pixel[k] for k in ('ssim', 'max_region_delta_e')}
    if not floor:
        raise SystemExit(f'{name}: no capture is left to floor; only a scored, passing capture sets a floor')
    path = GOLDENS / name / 'floor.json'
    path.write_text(json.dumps(floor, indent=1, sort_keys=True) + '\n', encoding='utf-8')
    print(f'floor recorded in {path.relative_to(ROOT)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', choices=['record', 'check', 'run', 'all', 'accept', 'diff'])
    parser.add_argument('case', nargs='?')
    parser.add_argument('--player', type=Path, default=default_player())
    parser.add_argument('--swf', type=Path, default=DEFAULT_SWF)
    parser.add_argument('--godot', default=default_godot())
    parser.add_argument('--reference-only', action='store_true',
                        help='record only the local reference capture; leave tests/goldens untouched')
    parser.add_argument('--pixels', action='store_true',
                        help='also score SSIM/ΔE for captures whose nodes match (needed before accept)')
    parser.add_argument('--dumps', type=Path,
                        help='with diff: the directory of Godot node dumps to diff')
    args = parser.parse_args()
    if args.action != 'all' and not args.case:
        parser.error('this action needs a case')
    if args.reference_only and args.action != 'record':
        parser.error('--reference-only is only valid with record')
    if args.action == 'record':
        record(args.case, args.player, args.swf, reference_only=args.reference_only)
        return 0
    if args.action == 'accept':
        accept(args.case)
        return 0
    if args.action == 'diff':
        if args.dumps is None:
            parser.error('diff needs --dumps DIR')
        print(json.dumps(playground_diff(args.case, args.dumps)))
        return 0
    if args.action == 'run':
        if args.swf.is_file() and args.player.is_file():
            record(args.case, args.player, args.swf)
        else:
            print('reference player or SWF missing: checking against the committed goldens')
        return 0 if check(args.case, args.godot, pixels=args.pixels)['passed'] else 1
    names = [args.case] if args.action == 'check' else sorted(p.stem for p in CASES.glob('*.json'))
    results = [check(name, args.godot, pixels=args.pixels)['passed'] for name in names]
    return 0 if all(results) else 1


if __name__ == '__main__':
    sys.exit(main())
