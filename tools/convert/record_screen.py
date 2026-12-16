"""Record a screen's behaviour and art from the reference player (converter v2, SWF machine).

    python3 tools/convert/record_screen.py timeline main-menu   # -> tests/goldens/<case>/<capture>.timeline.json
    python3 tools/convert/record_screen.py states main-menu     # -> tests/goldens/<case>/<capture>.states.json
    python3 tools/convert/record_screen.py art main-menu        # -> original/screens/<screen>/ (local pack)

timeline: the case is replayed one frame at a time. From the frame a screen's root clip
first appears until its capture, and then for one full period after it with no input,
every display object under the root is recorded (stage matrix, visibility, clip frame,
presence), stored as changes only. The period is the least common multiple of the clip
lengths under the root (capped). Also recorded: how many frames after the last input the
screen opened, so Godot opens it as late as the original.

states: the case is replayed to the capture; then each interactive instance is hovered,
pressed and released away from it (so nothing navigates), and each switch is clicked
through its frames. The clip frame shown in each state is recorded, and its art rendered.

panels (after art): the HUD panels of robots the gameplay capture lacks, from the art-only
case tools/convert/cases/hud-robots.json.

sets (after art): each other stage set's floor, tiles and features on the gameplay screen
(layout `board.rounds`), from that set's own round (e.g. gameplay-zoo-start), into
original/screens/game/sets/<set>/; the CASE argument is ignored (use game's: gameplay-cinema-start);
`--sets candy_factory` renders only those sets.

cartoons (after art): the round's end cartoons (`GameEndCartoon`: winCartoon, loseCartoon,
timeUpCartoon), each made by its own class (`symbol`) in the UI container and rendered at
every frame, its text localised in full.

items (after actors): the pickups' PixelClip bitmaps, each pickup made by its own class
(`pickup` fixture), and 3× frames of the cases that show them.

actors (after art): the gameplay screen's moving actors (robots, bombs, flames, box breaks,
portals), each library clip made by its own class (`symbol`) and rendered alone at every
frame the round can show.

art (after tools/convert/layout.py): every piece is rendered at 3× with `piece`: static
pieces once, sequence pieces at every recorded frame (identical images stored once).
Everything is self-checked: at the capture frame the pieces, laid back together, must
reproduce the reference player's own frame.
"""
import argparse
from functools import reduce
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import zipfile

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parent / 'compare'))
import golden_io  # noqa: E402
import layout as layouts  # noqa: E402
import pixels  # noqa: E402

GOLDENS = ROOT / 'tests' / 'goldens'
PACK = ROOT / 'original' / 'screens'
# The en-US strings of the localised text fields (tools/convert/localization.py).
LOCALIZATION = ROOT / 'scenes' / 'swf' / 'localization.json'
SCALE = 3
MAX_PERIOD = 600


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def default_player():
    base = ROOT / '.scratch' / 'edition-5-research' / 'ruffle-runtime' / 'target' / 'ci' / 'probe'
    return base.with_suffix('.exe') if platform.system() == 'Windows' else base


REFERENCE_3X = 'reference-3x.json'


def record_reference_3x(target, case_name, capture, player_path, file_name=None):
    """Remember which player build rendered a 3× image: the comparison's resampling ceiling
    (`compare.py resampling_ceiling`) must not compare across builds. One manifest per screen
    directory lists every 3× image there, so any pass that writes one updates only its entry.

    A manifest that cannot be read is an error, not an empty manifest: replacing it would
    forget every other image's player. The write goes through a temp file and `os.replace`,
    so a failure leaves the previous manifest whole."""
    file_name = file_name or f'reference-3x-{case_name}-{capture}.png'
    manifest_path = Path(target) / REFERENCE_3X
    images = {}
    if manifest_path.is_file():
        try:
            data = json.loads(manifest_path.read_text(encoding='utf-8'))
        except (OSError, ValueError) as error:
            raise SystemExit(f'{manifest_path}: cannot read the 3× player manifest ({error}); '
                             'delete it to start a new one') from error
        if not isinstance(data, dict) or not isinstance(data.get('images', {}), dict):
            raise SystemExit(f'{manifest_path}: "images" is not an object; delete the corrupt manifest')
        images = data.get('images', {})
    images[file_name] = {'case': case_name, 'capture': capture, 'player_sha256': sha256(player_path)}
    text = json.dumps({'schema': 'bombit5-reference-3x-v1', 'images': images},
                      indent=1, sort_keys=True) + '\n'
    fd, temp_name = tempfile.mkstemp(prefix=f'.{REFERENCE_3X}.', dir=manifest_path.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as handle:
            handle.write(text)
        os.replace(temp_name, manifest_path)
    except BaseException:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass
        raise


def all_rounds(board):
    """Every round of a screen's board: its own round, then each `board.rounds` entry.

    `board.rounds` is keyed `<set>/<mode>` and holds the other sets' Arcade rounds and the
    other modes' rounds; `board` itself is the screen's own round (Cinema, Arcade)."""
    return [board] + list(board['rounds'].values())


def _rounds_by(board, field):
    """`board.rounds` grouped by `field` (`set` or `mode`), each group in sorted key order,
    plus the groups' ids in sorted order. The order is stable however `board.rounds` is
    ordered: the sets/modes passes write manifest.json without `sort_keys`, so an added
    round that sorts first (e.g. `birthday_party/kill`) must not reorder their manifests."""
    groups = {}
    for key in sorted(board['rounds']):
        entry = board['rounds'][key]
        groups.setdefault(entry[field], []).append(entry)
    return groups, sorted(groups)


def set_rounds(board):
    """The one round each other stage set's floor, tiles and features are rendered from:
    the set's Arcade round if present, else its first round in sorted key order. Returns
    `{set id: entry}`, excluding the screen's own set."""
    groups, order = _rounds_by(board, 'set')
    rounds = {}
    for set_id in order:
        if set_id == board['set']:
            continue
        entries = groups[set_id]
        rounds[set_id] = next((e for e in entries if e['mode'] == 'arcade'), entries[0])
    return rounds


def mode_rounds(board):
    """The one round each non-Arcade mode's objects are rendered from: the mode's round on
    the screen's own set if present, else its first round in sorted key order. Returns
    `{mode id: entry}`."""
    groups, order = _rounds_by(board, 'mode')
    rounds = {}
    for mode in order:
        if mode == 'arcade':
            continue
        entries = groups[mode]
        rounds[mode] = next((e for e in entries if e['set'] == board['set']), entries[0])
    return rounds


class Player:
    """The reference player at SCALE×, one acknowledged command at a time.

    `localize` (every pass but timeline): the player replays `NewTransText.updateText` on the
    localised text fields, as the original's branding system does (`localize` command, patch
    reference-localize), so the art shows the en-US text (scenes/swf/localization.json)
    instead of the authoring placeholders (`U_TOTAL SCORE:`). Only placeholder fields: the
    others keep their authored text, as the recordings and the accepted screens show them,
    although some en-US strings differ (`START` / `START GAME`). The timeline pass records
    what the goldens hold (no branding system), so it leaves them as they are."""

    def __init__(self, player, swf, localize=True, scale=SCALE):
        from replay_reference import ReferenceSession
        self.tmp = Path(tempfile.mkdtemp(prefix='bombit5-record-'))
        staged = self.tmp / 'original.swf'  # Ruffle rejects dot-prefixed SWF paths
        staged.write_bytes(Path(swf).read_bytes())
        self.session = ReferenceSession(player, staged, self.tmp / 'session', extra_args=('--scale', str(scale)))
        self.dumps = 0
        if localize:
            self.command(f'localize {LOCALIZATION} placeholders')

    @property
    def frame(self):
        return self.session.frame

    def command(self, line):
        if line.startswith('fixture {'):
            return self.session.fixture(json.loads(line[len('fixture '):]))
        return self.session.command(line)

    def display(self):
        path = self.tmp / 'display.json'
        self.command(f'display {path}')
        self.dumps += 1
        return json.loads(path.read_text(encoding='utf-8'))

    def piece(self, path, target, frame=None, hide=None):
        self.command(f'piece {path} {target}' + (f' {frame or "-"} {",".join(hide)}' if hide else (f' {frame}' if frame else '')))
        return json.loads(Path(f'{target}.json').read_text(encoding='utf-8'))

    def shot(self, target):
        self.command(f'shot {target}')

    def close(self):
        try:
            self.session.close(check=False)
        finally:
            shutil.rmtree(self.tmp, ignore_errors=True)


def screens_of(case):
    out = {}
    for name, spec in layouts.SCREENS.items():
        if spec['golden'][0] == case:
            out[spec['golden'][1]] = (name, spec)
    if not out:
        raise SystemExit(f'no screen in tools/convert/layout.py comes from case {case}')
    return out


def load_case(case):
    return json.loads((ROOT / 'tools' / 'compare' / 'cases' / f'{case}.json').read_text(encoding='utf-8'))


def single_steps(case, capture):
    """The case's commands up to `capture`, with `step N` split into single frames."""
    for action in case['actions']:
        if action.get('capture') == capture:
            return
        if 'fixture' in action:
            yield 'fixture ' + json.dumps(action['fixture'])
        if 'command' in action:
            words = action['command'].split()
            if words[0] == 'step':
                for _ in range(int(words[1])):
                    yield 'step 1'
            else:
                yield action['command']


def root_path(dump, spec):
    for node in dump['nodes']:
        if spec.get('root_class') and node.get('class') == spec['root_class']:
            return node['path']
        if node['path'] == spec.get('root_path'):
            return node['path']
    return None


def period_of(golden, root):
    lengths = {int(n['total_frames']) for n in golden['nodes']
               if n['path'].startswith(root) and (n.get('total_frames') or 1) > 1}
    period = reduce(lambda a, b: a * b // math.gcd(a, b), lengths, 1)
    return min(period, MAX_PERIOD), period > MAX_PERIOD


def state_of(node):
    m = node.get('stage_matrix') or [1, 0, 0, 1, 0, 0]
    ct = node.get('color_transform') or {}
    # The colour transform's RGB part (a balloon's brightness tween); alpha is index 9.
    colour = [round(v, 4) for v in (ct.get('mult', [1, 1, 1])[:3] + ct.get('add', [0, 0, 0])[:3])]
    return [round(v, 4) for v in m] + [1 if node.get('effective_visible') else 0, node.get('frame') or 0,
                                        node.get('character_id') or 0, round(node.get('alpha', 1.0), 4), colour,
                                        filters_of(node)]


def filters_of(node):
    """The node's filters (index 11 of a state): a tweened blur (robot 5's entrance) changes
    how it looks, so its art is rendered again where they change. Each filter is its type
    and its numeric parameters, in name order."""
    out = []
    for f in node.get('filter_list') or ():
        values = [f.get('type', '')]
        for k in sorted(f):
            v = f[k]
            if isinstance(v, bool):
                values.append(int(v))
            elif isinstance(v, (int, float)):
                values.append(round(v, 3))
            elif isinstance(v, list):
                values += [round(x, 3) for x in v]
        out.append(values)
    return out


# ------------------------------------------------------------------ timeline

def record_timeline(case_name, player_path, swf):
    case = load_case(case_name)
    for capture, (screen, spec) in screens_of(case_name).items():
        if spec.get('timeline') is False:
            # The gameplay screen: its round moves on by itself, so it has no loop to record;
            # what it shows is laid out from the round (layout.py `board`).
            print(f'{screen}: no timeline (the round drives it)')
            continue
        golden = golden_io.load(GOLDENS / case_name / f'{capture}.json')
        p = Player(player_path, swf, localize=False)
        try:
            opened, last_input, tracks, t = None, 0, {}, 0
            root = None

            game_board = (json.loads((ROOT / 'scenes' / 'swf' / 'game.json').read_text(encoding='utf-8'))['board']
                          if spec.get('until_gone') else None)
            schedule = {'rows': {}, 'robots': None}

            def sample(index):
                dump = p.display()
                if game_board:
                    # What the screen covers: the frame each board row gets its boxes
                    # (MapMaster.createRow on its Timer) and the robots theirs (robotInit).
                    paths = {n['path'] for n in dump['nodes']}
                    for y, row in enumerate(game_board['rows']):
                        if str(y) not in schedule['rows'] and any(q.startswith(row + '/@0#1/') for q in paths):
                            schedule['rows'][str(y)] = index
                    if schedule['robots'] is None and any(n.get('class', '').startswith('_r') for n in dump['nodes']
                                                          if n['path'].startswith(game_board['container'] + '/')):
                        schedule['robots'] = index
                nodes = {n['path']: n for n in dump['nodes'] if n['path'] == root or n['path'].startswith(root + '/')}
                for path, node in nodes.items():
                    value = state_of(node)
                    track = tracks.setdefault(path, [])
                    if not track or track[-1][1] != value:
                        track.append([index, value])
                for path, track in tracks.items():
                    if path not in nodes and track[-1][1] is not None:
                        track.append([index, None])

            for line in single_steps(case, capture):
                p.command(line)
                if not line.startswith('step'):
                    last_input = p.frame
                    continue
                if root is None:
                    root = root_path(p.display(), spec)
                    if root is None:
                        continue
                    opened = p.frame
                sample(p.frame - opened)
            if root is None:
                raise SystemExit(f'{screen}: its root clip never appeared before the {capture} capture')
            capture_index = p.frame - opened
            if spec.get('until_gone'):
                # A screen the game takes down by itself (the map-loading screen): recorded
                # until its root is gone; `closed_index` is the first frame without it.
                period, capped = 0, False
                while period < MAX_PERIOD:
                    p.command('step 1')
                    if root not in {n['path'] for n in p.display()['nodes']}:
                        break
                    period += 1
                    sample(p.frame - opened)
            else:
                period, capped = period_of(golden, root)
                for _ in range(period):
                    p.command('step 1')
                    sample(p.frame - opened)
            p_closed = p.frame - opened
        finally:
            p.close()
        out = {'schema': 'bombit5-screen-timeline-v1', 'screen': screen, 'case': case_name, 'capture': capture,
               'root': root, 'opened_frame': opened, 'opened_after_input': opened - last_input,
               'capture_index': capture_index, 'period': period, 'period_capped': capped,
               **({'closed_index': p_closed, 'game_schedule': schedule} if spec.get('until_gone') else {}),
               'state': ['a', 'b', 'c', 'd', 'tx', 'ty', 'visible', 'frame', 'character', 'alpha', 'colour', 'filters'],
               'note': 'Changes only: [frame index since the screen opened, state or null when absent].',
               'tracks': tracks}
        target = GOLDENS / case_name / f'{capture}.timeline.json'
        golden_io.write_text(target, json.dumps(out, separators=(',', ':'), sort_keys=True) + '\n')
        moving = sum(1 for tr in tracks.values() if len(tr) > 1)
        print(f'{screen}: opened {opened - last_input} frames after input, capture at +{capture_index}, '
              f'period {period}{" (capped)" if capped else ""}; {moving}/{len(tracks)} nodes change '
              f'-> {target.relative_to(ROOT)}')
        for extra_capture, selectors in spec.get('extra', {}).items():
            # `capture` is this case's capture; `case/capture` is a part recorded in another
            # case (the tip's per-robot clips from results-robot<N>/unlock-tip).
            source_case, source_capture = layouts.split_extra(extra_capture, case_name)
            source = case if source_case == case_name else load_case(source_case)
            _record_extra_timeline(case_name, source_case, source, screen, spec, root,
                                   extra_capture, source_capture, selectors, player_path, swf)


def _record_extra_timeline(target_case, source_case, case, screen, spec, root, key, capture, selectors,
                           player_path, swf):
    """A part from another capture (a robot shown after its icon was clicked, the unlock tip)
    plays on its own timeline: recorded from the frame it shows (index 0), through its
    capture (`capture_index`), and one period after it with no further input, which loops.
    The screen's widget clips are recorded on that timeline too (`widgets`): a widget may
    show another frame there that animates (the selected robot's icon), which plays on this
    capture's clock (layout.py `frame_sequences`)."""
    golden = golden_io.load(GOLDENS / source_case / f'{capture}.json')
    # The source capture's screen root (same class; another case may sit at another path).
    root = next((n['path'] for n in golden['nodes']
                 if spec.get('root_class') and n.get('class') == spec['root_class']), root)
    tops = [n['path'] for n in golden['nodes'] if n['path'].startswith(root + '/') and any(
        layouts._matches(n, n['path'][len(root) + 1:], s) for s in selectors)]
    widgets = [] if '/' in key else [n['path'] for n in golden['nodes'] if n['path'].startswith(root + '/')
               and n['path'].rsplit('/', 1)[-1].split('@')[0] in spec.get('widgets', ())
               and (n.get('total_frames') or 1) > 1
               and not any(n['path'] == top or n['path'].startswith(top + '/') for top in tops)]
    inside = [n for n in golden['nodes'] if any(n['path'] == top or n['path'].startswith(top + '/') for top in tops + widgets)]
    lengths = {int(n['total_frames']) for n in inside if (n.get('total_frames') or 1) > 1}
    period = min(reduce(lambda a, b: a * b // math.gcd(a, b), lengths, 1), MAX_PERIOD)
    top_class = {n['path']: n.get('class') for n in golden['nodes'] if n['path'] in tops}
    p = Player(player_path, swf, localize=False)
    tracks, first_present = {}, None

    def sample(nodes, index):
        seen = set()
        for node in nodes:
            if any(node['path'] == top or node['path'].startswith(top + '/') for top in tops + widgets):
                seen.add(node['path'])
                value = state_of(node)
                track = tracks.setdefault(node['path'], [])
                if not track or track[-1][1] != value:
                    track.append([index, value])
        # A part removed from the display list (robot 7's first arms, swapped for others
        # during its entrance) is absent from then on, as in the screen's own timeline.
        for path, track in tracks.items():
            if path not in seen and track[-1][1] is not None:
                track.append([index, None])

    try:
        for line in single_steps(case, capture):
            p.command(line)
            if line.startswith('step'):
                nodes = p.display()['nodes']
                # Shown once all its tops are, each with its class: the clothes panel slot
                # (/@0) is on screen from the first robot on (another robot's panel), the
                # robot only after its icon is clicked.
                present = {(n['path'], n.get('class')) for n in nodes}
                if all((top, top_class[top]) in present for top in tops):
                    if first_present is None:
                        first_present, tracks = p.frame, {}  # shown (again): its timeline starts
                    sample(nodes, p.frame - first_present)
                else:
                    first_present = None
        if first_present is None:
            raise SystemExit(f'{screen}: {selectors} not shown at the {capture} capture')
        capture_index = p.frame - first_present
        for _ in range(period):
            p.command('step 1')
            sample(p.display()['nodes'], p.frame - first_present)
    finally:
        p.close()
    out = {'schema': 'bombit5-screen-timeline-v2', 'screen': screen, 'case': source_case, 'capture': capture,
           'part': key, 'root': root, 'extra': True, 'tops': tops, 'widgets': widgets, 'from_shown': True,
           'capture_index': capture_index, 'period': period, 'shown_before_capture': capture_index,
           'state': ['a', 'b', 'c', 'd', 'tx', 'ty', 'visible', 'frame', 'character', 'alpha', 'colour', 'filters'],
           'note': 'An extra part, from the frame it shows (index 0) through its capture and one period '
                   'after it with no input.',
           'tracks': tracks}
    target = layouts.extra_timeline_path(target_case, key)
    golden_io.write_text(target, json.dumps(out, separators=(',', ':'), sort_keys=True) + '\n')
    print(f'{screen}/{key}: extra parts shown {capture_index} frames before the capture, then loop over {period}')


# ------------------------------------------------------------------ states

def centre(bounds):
    return (bounds[0] + bounds[2]) / 2, (bounds[1] + bounds[3]) / 2


def record_states(case_name, player_path, swf):
    case = load_case(case_name)
    for capture, (screen, spec) in screens_of(case_name).items():
        if spec.get('states') is False:
            continue  # a ported controller drives this screen's widgets
        golden = golden_io.load(GOLDENS / case_name / f'{capture}.json')
        by_name = {}
        for node in golden['nodes']:
            last = node['path'].rsplit('/', 1)[-1].split('@')[0]
            if last in spec['interactive'] and node.get('stage_bounds'):
                by_name.setdefault(last, node)
        art_dir = PACK / screen / 'states'
        shutil.rmtree(art_dir, ignore_errors=True)
        art_dir.mkdir(parents=True, exist_ok=True)
        states, art = {}, {}
        for name, node in by_name.items():
            p = Player(player_path, swf)  # a fresh run per instance: states never leak
            try:
                for line in single_steps(case, capture):
                    p.command(line)
                path = node['path']
                x, y = centre(node['stage_bounds'])
                away = (2, 2)

                def frame_now():
                    for n in p.display()['nodes']:
                        if n['path'] == path:
                            return n.get('frame') or 1
                    return None

                def render(frame):
                    if frame is None or frame in art.get(path, {}):
                        return
                    target = art_dir / f'{len(art.get(path, {})):02d}-{hashlib.md5(path.encode()).hexdigest()[:8]}.png'
                    meta = p.piece(path, target)
                    art.setdefault(path, {})[frame] = {'file': f'states/{target.name}', **_piece_meta(meta)}

                record = {'rest': frame_now()}
                render(record['rest'])
                kind = spec.get('switches', {}).get(name) and 'switch' or 'button'
                p.command(f'move {x:.2f} {y:.2f}')
                p.command('step 1')
                record['hover'] = frame_now()
                render(record['hover'])
                if kind == 'button':
                    p.command(f'down {x:.2f} {y:.2f}')
                    p.command('step 1')
                    record['press'] = frame_now()
                    render(record['press'])
                    p.command(f'move {away[0]} {away[1]}')
                    p.command('step 1')
                    record['press_out'] = frame_now()
                    p.command(f'up {away[0]} {away[1]}')
                    p.command('step 1')
                    record['released_out'] = frame_now()
                else:
                    cycle = []
                    for _ in range(int(node.get('total_frames') or 1)):
                        p.command(f'click {x:.2f} {y:.2f}')
                        p.command('step 1')
                        cycle.append(frame_now())
                        render(cycle[-1])
                    record['click_cycle'] = cycle
                record['kind'] = kind
                states[path] = record
            finally:
                p.close()
            print(f'{screen}: {name} {record}')
        out = {'schema': 'bombit5-screen-states-v1', 'screen': screen, 'case': case_name, 'capture': capture,
               'note': 'Clip frame shown at rest, hovered, pressed (and dragged off / released off), or after '
                       'each click of a switch, as the reference player showed it.',
               'states': states}
        (GOLDENS / case_name / f'{capture}.states.json').write_text(json.dumps(out, indent=1, sort_keys=True) + '\n',
                                                                     encoding='utf-8')
        (art_dir / 'states.json').write_text(json.dumps(art, indent=1) + '\n', encoding='utf-8')


def _piece_meta(meta):
    return {'pixel_origin': meta['pixel_origin'], 'pixel_size': meta['pixel_size'], 'scale': meta['scale'],
            'render_bounds': meta['render_bounds']}



# ------------------------------------------------------------------ unlock tip

TIP_ART = ROOT / 'scenes' / 'swf' / 'score_tip_art.json'
TIP_PREVIEW = '/root1/__mainMc/GameMc/@0/@0/@0/containerMc/robotStage/robotMc/robot%d'
# The head clip inside the tip's P1 button (the button render includes it).
TIP_HEAD = '/root1/__mainMc/GameMc/@0/@0/@0/containerMc/robotBtn1/robotHeadMc'
# The tip's P1 button: the generated button baked robot 0's head, so the picked robot's
# selected frame is rendered whole, head clip included.
TIP_BUTTON = '/root1/__mainMc/GameMc/@0/@0/@0/containerMc/robotBtn1'
# `PlayerScoreUI.initData` / `OnePGameOverUI.initData`: `p1head.gotoAndStop(P1Robot + 1)`.
# The score screen and both end screens place the same `roleHead` clip at this path.
SCORE_HEAD = '/root1/__mainMc/GameMc/@0/@0/p1head'


def _tip_piece(meta, matrix, frame=None):
    """One SWF-rendered tip clip: the player's piece metadata plus the node's stage matrix."""
    out = dict(meta)
    out['at'] = list(matrix)
    if frame is not None: out['frame'] = frame
    return out


def _tip_replay(case, player_path, swf, capture, scale=SCALE):
    """Replay `case` to `capture` and return the player and its display list."""
    p = Player(player_path, swf, scale=scale)
    for line in single_steps(case, capture):
        p.command(line)
    return p, p.display()


def _tip_head(p, dump, file):
    """The P1 head `robotHeadMc` as the original composites it inside `robotBtn1`.

    `piece` of the head alone still draws it through the button's DropShadowFilter, whose
    blue then rims the head's edge; in the original that shadow lies under the opaque box.
    Building the head's class on its own loses its instance GlowFilter (the white outline).
    So the whole button is rendered twice at the capture, with and without the head
    (`piece ... - <head>`): every pixel the head does not change is identical, and the head
    piece is the with-head render's pixels where the two differ (head, glow, and any shadow
    the head casts past the box), cropped. Pixels are only selected, never recoloured."""
    import numpy as np
    head = {n['path']: n for n in dump['nodes']}.get(TIP_HEAD)
    if head is None:
        raise SystemExit(f'{TIP_HEAD} is not on the unlock-tip display list')
    with_file = file.with_name(file.stem + '-with.png')
    without_file = file.with_name(file.stem + '-without.png')
    try:
        # Headless first: `piece` hides the head without dropping the button's cached filter
        # bitmap, so a headless render after a with-head one is the stale with-head image
        # (probe 2026-12-14: 1986 pixels differ in this order, 0 in the other).
        without_meta = p.piece(TIP_BUTTON, without_file, None, [TIP_HEAD])
        with_meta = p.piece(TIP_BUTTON, with_file)
        if float(with_meta['scale']) != 1.0 or float(without_meta['scale']) != 1.0:
            raise SystemExit('the P1 head is rendered at player scale 1')
        a = np.asarray(Image.open(with_file).convert('RGBA'))
        b_img = np.asarray(Image.open(without_file).convert('RGBA'))
        ox, oy = with_meta['pixel_origin']
        bx, by = without_meta['pixel_origin']
        b = np.zeros_like(a)
        # The headless render on the with-head render's pixel grid (its bounds may be smaller).
        dx, dy = int(bx - ox), int(by - oy)
        h, w = b_img.shape[:2]
        y0, x0 = max(0, dy), max(0, dx)
        y1, x1 = min(a.shape[0], dy + h), min(a.shape[1], dx + w)
        if y1 > y0 and x1 > x0:
            b[y0:y1, x0:x1] = b_img[y0 - dy:y1 - dy, x0 - dx:x1 - dx]
        changed = np.any(a != b, axis=2)
        if not changed.any():
            raise SystemExit('the P1 head changes no pixel of its button')
        ys, xs = np.nonzero(changed)
        top, bottom, left, right = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        out = np.where(changed[..., None], a, 0).astype(np.uint8)[top:bottom, left:right]
        Image.fromarray(out, 'RGBA').save(file)
    finally:
        with_file.unlink(missing_ok=True)
        without_file.unlink(missing_ok=True)
        Path(f'{with_file}.json').unlink(missing_ok=True)
        Path(f'{without_file}.json').unlink(missing_ok=True)
    origin = [int(ox + left), int(oy + top)]
    size = [int(right - left), int(bottom - top)]
    return {'file': file.name, 'pixel_origin': origin, 'pixel_size': size, 'scale': 1.0,
            'render_bounds': [origin[0], origin[1], origin[0] + size[0], origin[1] + size[1]],
            'at': list(head['stage_matrix']), 'golden_path': TIP_HEAD}


def _tip_render(p, golden, file, frame=None, hide=None):
    """One clip of the replayed capture, rendered by `piece` at its stage matrix."""
    node = {n['path']: n for n in p.display()['nodes']}.get(golden)
    if node is None:
        raise SystemExit(f'{golden} is not on the display list')
    meta = p.piece(golden, file, frame, hide)
    piece = _tip_piece({'file': file.name, **{k: meta[k] for k in ('pixel_origin', 'pixel_size', 'scale', 'render_bounds')}},
                       node['stage_matrix'], frame)
    piece['golden_path'] = golden
    return piece


def record_tip_art(_case_name, player_path, swf):
    """The unlock tip's and score screens' per-robot clips, rendered from the SWF (`piece`).

    The generated score screen holds robot 0's baked button/robot/P1 head only; each robot's
    tip robot clip and panel come from its own recording (`score` layout `extra`,
    `results-robot<N>/unlock-tip`). This pass renders the P1 head `robotBtn1/robotHeadMc`
    for every robot 0-7 (the button's own art is rendered without it, `art_hide`), the
    picked robot's whole selected button (fallback) and preview for 1-7, and the score
    screens' p1head frames (`PlayerScoreUI.initData` / `OnePGameOverUI.initData`). The first
    capture also writes `robotHeadMc`'s stage matrix, class and total frames under
    `robot_head`.
    """
    target = PACK / 'score'
    target.mkdir(parents=True, exist_ok=True)
    out, total = {}, 0
    for robot in range(0, 9):
        # Robot 0's pick is the `results` case (it plays robot 0); only its P1 head is needed
        # (the tip's own robot0 and score head are in the generated screen already).
        case_name = 'results' if robot == 0 else f'results-robot{robot}'
        if not (ROOT / 'tools' / 'compare' / 'cases' / f'{case_name}.json').is_file():
            continue
        case = load_case(case_name)
        entry = {}
        p, dump = _tip_replay(case, player_path, swf, 'unlock-tip')
        if 'robot_head' not in out:
            # `UnlockTipScreen.initSetting` addresses this library clip
            # (`robotHeadMc.gotoAndStop(P1Robot + 1)`); the recorded button baked robot 0's
            # copy, so the generated screen needs the instance's SWF data to add it back.
            node = next((n for n in dump['nodes'] if n['path'] == TIP_HEAD), None)
            if node is None:
                raise SystemExit(f'{case_name}: {TIP_HEAD} is not on the unlock-tip display list')
            out['robot_head'] = {
                'stage_matrix': node['stage_matrix'],
                'class': node['class'],
                'total_frames': int(node.get('total_frames', 1)),
            }
        tmp = Path(tempfile.mkdtemp(prefix='bombit5-tip-'))
        try:
            # The head clip alone (`initSetting` addresses it), rendered at the capture with
            # its children at the frames they show then: `piece` does not restart them. The
            # tip draws it at ~0.92x, so render it at 1x like the score head: a 3x render
            # downsampled to 1x leaves a pale fringe on its white outline that the
            # original's 1x capture does not have. The button's own art is rendered without
            # this head (`score` layout `art_hide`), so the head drawn for every robot is
            # this one, the picked robot's.
            head_player, head_dump = _tip_replay(case, player_path, swf, 'unlock-tip', scale=1)
            try:
                file = target / f'tip-head-{robot}.png'
                entry['head'] = _tip_head(head_player, head_dump, file)
            finally:
                head_player.close()
            entry['head']['pack'] = 'score'
            total += 1
            if robot == 0:
                out[str(robot)] = entry
                continue
            file = target / f'tip-preview-{robot}.png'
            entry['preview'] = _tip_render(p, TIP_PREVIEW % robot, file)
            total += 1
            # The whole selected P1 button, rendered from this robot's capture: its head clip is
            # part of the button, so the picked robot's face and glow come with it. The capture
            # is on frame 3 (`selectRobotBtn`); rendering the clip at that frame would restart
            # its children, so the current frame is rendered as it stands. Fallback only: the
            # button's own sequence art is headless (`art_hide`).
            file = target / f'tip-button-{robot}.png'
            entry['button'] = {'3': _tip_render(p, TIP_BUTTON, file)}
            total += 1
        finally:
            p.close()
            shutil.rmtree(tmp, ignore_errors=True)
        # The score screen's own p1head instance (`p1head.gotoAndStop(P1Robot + 1)`). Its eye
        # clip blinks on the host clock: the win-score capture shows the closed eyes and the
        # loss-score capture the open ones, and the end screens repeat those two states.
        entry['score_head'] = {}
        for key, capture in (('win', 'win-score'), ('loss', 'loss-score')):
            # 1x: the score screen draws `p1head` at 1:1 and the reference captures are 1x, so
            # the SWF render is sampled once, with no 3x→1x resampling on the small head.
            p, _dump = _tip_replay(case, player_path, swf, capture, scale=1)
            try:
                file = target / f'score-head-{robot}-{key}.png'
                entry['score_head'][key] = _tip_render(p, SCORE_HEAD, file, robot + 1)
                total += 1
            finally:
                p.close()
        for key in entry['score_head']:
            entry['score_head'][key]['pack'] = 'score'  # the head art lives in the score pack
        for frame in entry['button']:
            entry['button'][frame]['pack'] = 'score'
        out[str(robot)] = entry
    TIP_ART.write_text(json.dumps(out, indent=1, sort_keys=True) + '\n', encoding='utf-8')
    print(f'tip art: {sum(1 for key in out if key.isdigit())} robots, {total} images in {target}')

# ------------------------------------------------------------------ art

def record_art(case_name, player_path, swf):
    case = load_case(case_name)
    for capture, (screen, spec) in screens_of(case_name).items():
        layout = json.loads((ROOT / 'scenes' / 'swf' / f'{screen}.json').read_text(encoding='utf-8'))
        timeline = layout.get('timeline') or {}
        PLAYER_PATHS.update({n['path']: n['golden_path'] for n in layout['nodes'] if n.get('golden_path')})
        target = PACK / screen
        target.mkdir(parents=True, exist_ok=True)
        (PACK / '.gdignore').write_text('')
        for old in target.glob('piece-*.png'):
            old.unlink()
        statics = {n['path']: n for n in layout['nodes'] if n['role'] == 'piece' and n['path'] in layout['pieces']
                   and not n.get('from_capture')}
        sequences = {n['path']: n for n in layout['nodes'] if n['role'] == 'sequence'}
        # A static piece renders at the capture if it is visible there, else at its first visible frame.
        wanted = {}
        for path, node in statics.items():
            index = timeline.get('capture_index', 0) if node.get('effective_visible') else node.get('first_visible', 0)
            # Faded out with its group at the capture: rendered where it shows (layout.py _art_index).
            index = node.get('art_index', index)
            wanted.setdefault(index, []).append(path)
        frames = timeline.get('capture_index', 0) + timeline.get('period', 0)
        p = Player(player_path, swf)
        pieces, seen = {}, {}
        tmp = Path(tempfile.mkdtemp(prefix='bombit5-art-'))
        try:
            opened = None
            # A screen that opens on the wall clock (its layout has capture phases: the score
            # screen after the original's tweens) opens at another frame in every run, so
            # its timeline starts where its root clip first shows in this run.
            on_clock = bool(timeline.get('capture_index_of'))
            for line in single_steps(case, capture):
                p.command(line)
                if line.startswith('step') and opened is None:
                    if (root_path(p.display(), spec) == layout['screen_root'] if on_clock
                            else timeline.get('opened_frame') == p.frame):
                        opened = p.frame
                if opened is not None and line.startswith('step'):
                    _render_frame(p, p.frame - opened, wanted, sequences, pieces, seen, target, tmp)
            if opened is None:
                opened = p.frame - timeline.get('capture_index', 0)
                if not timeline:  # no recorded timeline: everything renders at the capture
                    _render_frame(p, p.frame - opened, wanted, sequences, pieces, seen, target, tmp)
            p.shot(tmp / 'full.png')
            full = tmp / 'full.png'
            shutil.copy(full, target / 'reference-3x.png')
            record_reference_3x(target, case_name, capture, player_path, 'reference-3x.png')
            while p.frame - opened < frames:
                p.command('step 1')
                _render_frame(p, p.frame - opened, wanted, sequences, pieces, seen, target, tmp)
        finally:
            p.close()
        frame_sequences = {}
        frames = _record_frames_and_extras(case, capture, layout, player_path, swf, pieces, seen, target, frame_sequences)
        states = target / 'states' / 'states.json'
        manifest = {'schema': 'bombit5-original-screen-v2', 'screen': screen,
                    'golden_sha256': layout['source']['golden_sha256'], 'swf_sha256': sha256(swf),
                    'player_sha256': sha256(player_path), 'scale': SCALE,
                    'localization_sha256': sha256(LOCALIZATION),
                    'pieces': {k: v for k, v in pieces.items() if not isinstance(v, dict) or 'frames' not in v},
                    'sequences': {k: v['frames'] for k, v in pieces.items() if isinstance(v, dict) and 'frames' in v},
                    'states': json.loads(states.read_text(encoding='utf-8')) if states.is_file() else {},
                    'frames': frames, 'frame_sequences': frame_sequences}
        if layout.get('effects'):
            manifest['effects'] = _record_effects_or_keep(layout, target, swf, manifest)
        if layout.get('board'):
            manifest['tiles'], manifest['features'] = _record_tiles(case, capture, layout, player_path, swf, seen, target)
        check = _self_check(layout, manifest, target)
        manifest['self_check'] = check
        (target / 'manifest.json').write_text(json.dumps(manifest, indent=1) + '\n', encoding='utf-8')
        print(f'{screen}: {len(manifest["pieces"])} static pieces, {len(manifest["sequences"])} sequences '
              f'({len(seen)} distinct images); recomposed at the capture vs the reference frame: '
              f'SSIM {check.get("ssim")}, max region ΔE {check.get("max_region_delta_e")}')
        shutil.rmtree(tmp, ignore_errors=True)


def _record_frames_and_extras(case, capture, layout, player_path, swf, pieces, seen, target, frame_sequences):
    """Widget frames and parts from other captures, each in a fresh run up to its capture,
    so going to other frames never disturbs the timeline recording. Parts with their own
    timeline (record_screen.py timeline) render their sequences over its period first,
    with the widget frames that animate at that capture (layout.py `frame_sequences`, into
    `frame_sequences`: path -> frame -> {capture, frames}); widget frames come last, since
    they go to other frames."""
    by_capture = {}
    # (node, frame) whose frame plays as a sequence on another capture's timeline.
    frame_seqs = {}
    for node in layout['nodes']:
        for frame, seq in (node.get('frame_sequences') or {}).items():
            frame_seqs.setdefault(seq['capture'], []).append((node, frame, set(seq['art_frames'])))
            by_capture.setdefault(seq['capture'], [])
    for node in layout['nodes']:
        # Parts from another capture, and widgets hidden at this one (art_from), render there.
        where = node.get('from_capture') or node.get('art_from') or capture
        if node.get('widget_frames') or (node.get('from_capture') and node['role'] in ('piece', 'sequence')
                                         and (node['path'] in layout['pieces'] or node['role'] == 'sequence')):
            by_capture.setdefault(where, []).append(node)
    frames = {}
    main_index = (layout.get('timeline') or {}).get('capture_index', 0)
    for where, nodes in by_capture.items():
        # `where` is a capture of this case, or `case/capture` of another case's recording.
        source_case, source_capture = layouts.split_extra(where, case['name'])
        source = case if source_case == case['name'] else load_case(source_case)
        p = Player(player_path, swf)
        tmp = Path(tempfile.mkdtemp(prefix='bombit5-frames-'))
        own = (layout.get('extra_timelines') or {}).get(where)
        sequences = [n for n in nodes if n['role'] == 'sequence' and n.get('from_capture')]
        # Still pieces faded out at the capture render later on its timeline (layout.py _art_index).
        late = [n for n in nodes if n['role'] == 'piece' and n.get('from_capture') and 'art_index' in n]
        widget_seqs = frame_seqs.get(where, [])
        # A part timed from when it shows (from_shown) renders its sequence frames from then:
        # the frames before its capture while the case is replayed, the rest after it.
        from_shown = bool(own and own.get('from_shown')) and where != capture
        tops = {(PLAYER_PATHS.get(n['path'], n['path']), n.get('class')) for n in layout['nodes'] if n.get('from_capture') == where
                and next((m for m in layout['nodes'] if m['path'] == n['parent']), {}).get('from_capture') != where}
        shown_at = None

        def render_sequences(index):
            for node in late:
                if index == node['art_index']:
                    stored = _store(p, node['path'], target, tmp, seen)
                    if stored:
                        pieces[node['path']] = dict(stored, index=index)
            for node in sequences:
                if index in node.get('art_frames', []):
                    entry = pieces.setdefault(node['path'], {'frames': {}})
                    # A hidden unlock burst follows its visible sibling's clip frame at this
                    # index (layout.py `burst_follow`): same symbol, own transform.
                    frame = None
                    if node.get('burst_follow'):
                        # Same symbol and lockstep as the visible sibling; its frame-start
                        # index was recorded by layout.py `burst_frame_start`.
                        total = max(1, int(node.get('total_frames', 1)))
                        start = int(node.get('burst_frame_start', 0))
                        frame = 1 + max(0, min(index - start, total - 1))
                    stored = _store(p, node['path'], target, tmp, seen, frame, node.get('art_hide'))
                    if stored:
                        entry['frames'][str(index)] = stored
            # A widget at the frame it shows there, as it plays (no gotoAndStop).
            for node, frame, art_frames in widget_seqs:
                if index in art_frames:
                    entry = frame_sequences.setdefault(node['path'], {}).setdefault(
                        frame, {'capture': where, 'frames': {}})
                    stored = _store(p, node['path'], target, tmp, seen)
                    if stored:
                        entry['frames'][str(index)] = stored

        try:
            for line in single_steps(source, source_capture):
                p.command(line)
                if from_shown and (sequences or widget_seqs or late) and line.startswith('step'):
                    if tops <= {(n['path'], n.get('class')) for n in p.display()['nodes']}:
                        shown_at = shown_at or p.frame
                        render_sequences(p.frame - shown_at)
                    else:
                        shown_at = None
            index = p.frame - shown_at if from_shown and shown_at else 0
            base = index if where != capture else main_index
            # The player's own 3× frame at this capture: the comparison's resampling ceiling.
            p.shot(target / f'reference-3x-{source["name"]}-{source_capture}.png')
            record_reference_3x(target, source['name'], source_capture, player_path)
            present = {n['path'] for n in p.display()['nodes']}
            for node in nodes:
                path = node['path']
                if (node.get('from_capture') and node['role'] == 'piece' and 'art_index' not in node
                        and PLAYER_PATHS.get(path, path) in present):
                    stored = _store(p, path, target, tmp, seen, hide=node.get('art_hide'))
                    if stored:
                        pieces[path] = dict(stored, index=base)
            if (sequences or widget_seqs or late) and own and from_shown:
                start = index
                for index in range(start, int(own['capture_index']) + int(own['period']) + 1):
                    if index > start:
                        p.command('step 1')
                    render_sequences(index)
            elif (sequences or widget_seqs or late) and own:
                for index in range(own['period'] + 1):
                    if index:
                        p.command('step 1')
                    render_sequences(index)
            dump = p.display()['nodes']
            present = {n['path'] for n in dump}
            shown = {n['path'] for n in dump if n.get('effective_visible')}
            for node in nodes:
                path = node['path']
                if not node.get('widget_frames'):
                    continue
                if PLAYER_PATHS.get(path, path) not in present:
                    print(f'  warning: {path} not on the display list at the {where} capture; no art')
                    continue
                if PLAYER_PATHS.get(path, path) not in shown and not node.get('art_from'):
                    # A hidden clip renders nothing (the HUD panel of a robot not in this round).
                    print(f'  note: {path} is hidden at the {where} capture; no frame art')
                    continue
                hide = list(node.get('frames_hide') or []) + list(node.get('art_hide') or [])
                for frame in node['widget_frames']:
                    stored = _store(p, path, target, tmp, seen, frame, hide or None)
                    if stored:
                        frames.setdefault(path, {})[str(frame)] = dict(stored, index=(index if from_shown else base + index) if where != capture else main_index)
        finally:
            p.close()
            shutil.rmtree(tmp, ignore_errors=True)
    return frames


# Box._SKIP_FRAMES: `_brick5` frames that are not box art (beginNum + 23, the wall and the
# centre, is one of them but MapMaster.createRow draws it all the same).
SKIP_FRAMES = (24, 61, 62, 63, 64, 72, 86, 96, 112, 113)


def _record_tiles(case, capture, layout, player_path, swf, seen, target, p=None):
    """The board's tile art (layout.py `board`), at the capture: one image per `_brick5`
    frame the stage set draws (`beginNum` .. `beginNum + 23`) and per box kind (`Box.setItem`:
    a breakable box, `isExist`, shrinks its clip to 0.9 and centres it in the 32-unit cell),
    and one per board feature class (a Portal). A box recorded with that frame and kind is
    rendered whole; any other frame is rendered by sending a recorded box's `_brick5` there,
    and its clip moved to where `setItem` centres that frame (from the frame's width and
    height). Each image keeps the stage matrix of the box it was rendered in (`at`), so the
    board view can place it on any cell."""
    board = layout['board']
    tiles, features = {}, {}
    own = p is None
    if own:
        p = Player(player_path, swf)
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-tiles-'))
    try:
        if own:
            for line in single_steps(case, capture):
                p.command(line)
        dump = {n['path']: n for n in p.display()['nodes']}
        begin = board['begin_num']
        frames = [f for f in range(begin, begin + 24) if f not in SKIP_FRAMES or f == begin + 23]
        for exist in (False, True):
            hosts = [b for b in board['boxes'] if b['shown'] and b['exist'] == exist]
            if not hosts:
                print(f'  warning: no {"breakable" if exist else "fixed"} box at the capture; no such tiles')
                continue
            for frame in frames:
                key = f'{frame}|{int(exist)}'
                same = next((b for b in hosts if b['frame'] == frame), None)
                if same:
                    stored = _store(p, same['path'], target, tmp, seen)
                    if stored:
                        tiles[key] = dict(stored, at=dump[same['path']]['stage_matrix'], source=same['path'])
                    continue
                host = hosts[0]
                stored = _store(p, host['brick'], target, tmp, seen, frame)
                if not stored:
                    continue
                box, mc = dump[host['path']]['stage_matrix'], dump[host['path'] + '/@0']['stage_matrix']
                shift = [0.0, 0.0]
                if exist:
                    # Box.setItem: `_mc.x = (32 - _mc.width) / 2` (and y), in the box's units.
                    cs = box[0]
                    rb = stored['render_bounds']
                    for k in (0, 1):
                        new = (32 - (rb[2 + k] - rb[k]) / cs) / 2
                        old = (mc[4 + k] - box[4 + k]) / cs
                        shift[k] = (new - old) * cs
                origin = [stored['pixel_origin'][k] + round(shift[k] * SCALE) for k in (0, 1)]
                tiles[key] = dict(stored, pixel_origin=origin, at=box, source=host['brick'], frame_sent=frame)
        for feature in board['features']:
            if feature['class'] in features:
                continue
            # The feature's clip, or its container when that stands on the clip's cell (layout.py
            # `node`: the candy machine sits inside a container left at the board's origin).
            path = feature['path'] + feature.get('node', '')
            stored = _store(p, path, target, tmp, seen)
            if stored:
                features[feature['class']] = dict(stored, at=dump[path]['stage_matrix'], source=path)
    finally:
        if own:
            p.close()
        shutil.rmtree(tmp, ignore_errors=True)
    print(f'board: {len(tiles)} tile images, {len(features)} feature images')
    return tiles, features


def _render_frame(p, index, wanted, sequences, pieces, seen, target, tmp):
    for path in wanted.get(index, []):
        stored = _store(p, path, target, tmp, seen)
        if stored:
            pieces[path] = dict(stored, index=index)
    for path, node in sequences.items():
        if index in node.get('art_frames', []):
            entry = pieces.setdefault(path, {'frames': {}})
            stored = _store(p, path, target, tmp, seen)
            if stored:
                entry['frames'][str(index)] = stored


# Layout paths may rename library clips by class; the player knows their original paths.
PLAYER_PATHS = {}


def _store(p, path, target, tmp, seen, frame=None, hide=None, prefix='piece'):
    raw = tmp / 'piece.png'
    meta = p.piece(PLAYER_PATHS.get(path, path), raw, frame, hide)
    if meta.get('missing'):
        return None  # not on the display list at this frame
    digest = hashlib.sha256(raw.read_bytes() + json.dumps(meta['pixel_origin']).encode()).hexdigest()
    if digest not in seen:
        name = f'{prefix}-{sum(1 for v in seen.values() if v.startswith(prefix + "-")):05d}.png'
        Image.open(raw).save(target / name)
        seen[digest] = name
    return {'file': seen[digest], **_piece_meta(meta)}


def _blend(below, layer, mode):
    """Composite `layer` over `below` with a Flash blend mode (as scripts/ui/swf_blend.gdshader)."""
    if mode in ('Normal', 'Layer', None):
        return Image.alpha_composite(below, layer)
    d = np.asarray(below, float)[..., :3] / 255
    s = np.asarray(layer, float) / 255
    a = s[..., 3:4]
    src = s[..., :3]
    formulas = {
        'Multiply': lambda: src * d, 'Screen': lambda: 1 - (1 - src) * (1 - d),
        'Lighten': lambda: np.maximum(src, d), 'Darken': lambda: np.minimum(src, d),
        'Difference': lambda: np.abs(src - d), 'Add': lambda: np.minimum(src + d, 1),
        'Subtract': lambda: np.maximum(d - src, 0),
        'Overlay': lambda: np.where(d < 0.5, 2 * src * d, 1 - 2 * (1 - src) * (1 - d)),
        'HardLight': lambda: np.where(src < 0.5, 2 * src * d, 1 - 2 * (1 - src) * (1 - d)),
    }
    b = formulas.get(mode, lambda: src)()
    out = d * (1 - a) + b * a
    return Image.fromarray(np.dstack([out * 255, np.full(out.shape[:2], 255.0)]).round().astype(np.uint8), 'RGBA')


def _paste_board(composite, layout, manifest, target):
    """The recorded round's boxes and features, from their tile art (_record_tiles)."""
    board = layout['board']
    cm = board['container_matrix']
    items = [(b, manifest.get('tiles', {}).get(f'{b["frame"]}|{int(b["exist"])}')) for b in board['boxes'] if b['shown']]
    items += [(f, manifest.get('features', {}).get(f['class'])) for f in board['features']]
    # Painter's order: row by row, the platforms under the boxes (Game.displayReInit).
    items.sort(key=lambda it: (it[0]['cell'][1], 0 if 'class' in it[0] else 1))
    for item, art in items:
        if not art:
            continue
        x = cm[4] + cm[0] * (board['excursion'][0] + board['grid'] * item['cell'][0])
        y = cm[5] + cm[3] * (board['excursion'][1] + board['grid'] * item['cell'][1])
        dx, dy = round((x - art['at'][4]) * SCALE), round((y - art['at'][5]) * SCALE)
        image = Image.open(target / art['file']).convert('RGBA')
        layer = Image.new('RGBA', composite.size, (0, 0, 0, 0))
        layer.paste(image, (art['pixel_origin'][0] + dx, art['pixel_origin'][1] + dy))
        composite = Image.alpha_composite(composite, layer)
    return composite


def _self_check(layout, manifest, target):
    timeline = layout.get('timeline') or {}
    index = str(timeline.get('capture_index', 0))
    bg = tuple(layout['stage'].get('background') or [255, 255, 255, 255])
    composite = Image.new('RGBA', (700 * SCALE, 510 * SCALE), tuple(bg[:3]) + (255,))
    board = layout.get('board')
    in_board = pasted = False
    for node in layout['nodes']:
        entry = None
        if board:
            under = node['path'] == board['container'] or node['path'].startswith(board['container'] + '/')
            if in_board and not under and not pasted:
                # The board's tiles lie in its row layers, under everything after the board.
                composite = _paste_board(composite, layout, manifest, target)
                pasted = True
            in_board = in_board or under
        if node.get('from_capture'):
            continue  # recorded in another capture (e.g. a closed dropdown)
        if node['role'] == 'piece' and node.get('effective_visible') and 'art_index' not in node:
            entry = manifest['pieces'].get(node['path'])
        elif node['role'] == 'sequence' and node.get('effective_visible'):
            entry = manifest['sequences'].get(node['path'], {}).get(index)
        elif node['role'] == 'group' and node.get('effective_visible') and node.get('frames_hide') is not None:
            # A group widget draws its frame art (its parts laid out inside come after it).
            entry = manifest.get('frames', {}).get(node['path'], {}).get(str(node.get('frame')))
        if not entry:
            continue
        image = Image.open(target / entry['file']).convert('RGBA')
        layer = Image.new('RGBA', composite.size, (0, 0, 0, 0))
        layer.paste(image, tuple(entry['pixel_origin']))
        composite = _blend(composite, layer, node.get('blend_mode', 'Normal'))
    composite.convert('RGB').save(target / 'composite.png')
    # Owner edits (removed nodes) are absent from the composite on purpose; leave them out.
    masks = [[v * SCALE for v in info['render_bounds']] for info in layout.get('owner_edits', {}).get('removed', {}).values()
             if info.get('render_bounds')]
    # So are the random effects' nodes (FallSnow's confetti), which the port makes at run time.
    masks += [[v * SCALE for v in n['render_bounds']] for e in layout.get('effects', {}).values()
              for n in e['nodes'].values() if n.get('render_bounds')]
    # And the board's moving actors (slice b: robots, bombs, items, flames).
    masks += [[v * SCALE for v in d['render_bounds']] for d in (layout.get('board') or {}).get('dynamic', {}).values()
              if d.get('render_bounds')]
    result = pixels.compare(target / 'reference-3x.png', target / 'composite.png', target / 'composite-heatmap.png',
                            masks=masks)
    return {k: result.get(k) for k in ('ssim', 'max_region_delta_e', 'regions_over', 'worst_region')}


class EffectsUnavailable(RuntimeError):
    """The effect art cannot be rendered now; recorded art may stand in only if it matches."""


class EffectSymbolMissing(LookupError):
    """An effect's art class is not a symbol class of the SWF (the only missing-symbol case)."""


def _ffdec_missing(download=False):
    """Why FFDec cannot render now (None when it can).

    `download=False` is the pre-check that never fetches: an uncached jar is unavailable.
    `download=True` lets `bakeoff.ensure_ffdec` fetch the jar when Java is present (which
    needs the network), so only a missing Java makes FFDec unavailable up front; a failed
    download surfaces from `_record_screen_effects` as `EffectsUnavailable`."""
    jar = ROOT / '.scratch' / 'tools' / 'ffdec' / 'ffdec.jar'
    if not jar.is_file():
        if download and shutil.which('java'):
            return None
        return f'FFDec is not cached at {jar.relative_to(ROOT)}'
    if not shutil.which('java'):
        return 'Java is not on PATH (FFDec needs Java)'
    return None


def _record_effects_or_keep(layout, target, swf, manifest):
    """Render the effects, or keep the recorded art when FFDec cannot (see the finding in
    `_keep_recorded_effects`). An uncached jar is downloaded when Java is present; only a
    missing Java, a failed download, or a missing effect symbol falls back. Every other
    failure propagates."""
    try:
        unavailable = _ffdec_missing(download=True)
        if unavailable:
            raise EffectsUnavailable(unavailable)
        return _record_screen_effects(layout, target, swf)
    except (EffectsUnavailable, FileNotFoundError, EffectSymbolMissing, subprocess.CalledProcessError) as error:
        return _keep_recorded_effects(layout, target, manifest, error)


def _keep_recorded_effects(layout, target, manifest, error):
    """The effect art already in the pack, if it is the art the current SWF and layout need.

    A re-render of the screen's pieces does not change the effect art, but stale art must not
    stand in for a new SWF or layout: the manifest's SWF and golden hashes, each effect's
    identity (its art class) and bitmap size, and every frame it names must still match."""
    previous = target / 'manifest.json'
    old = {}
    if previous.is_file():
        try:
            old = json.loads(previous.read_text(encoding='utf-8'))
        except (OSError, ValueError) as parse_error:
            raise SystemExit(f'{target}: cannot keep the recorded effects: {previous} is unreadable '
                             f'({parse_error})') from parse_error
        if not isinstance(old, dict):
            raise SystemExit(f'{target}: cannot keep the recorded effects: {previous} is unreadable '
                             '(not a JSON object)')
    problem = _effects_mismatch(layout, target, manifest, old)
    if problem:
        raise SystemExit(f'{layout["screen"]}: effects not re-rendered ({error}) and the recorded '
                         f'effect art cannot be kept: {problem}')
    print(f'  effects not re-rendered ({error}); keeping the recorded effect art')
    return old['effects']


def _effects_mismatch(layout, target, manifest, old):
    """Why the recorded effects cannot stand in for this render (None when they can)."""
    effects = old.get('effects')
    if not isinstance(effects, dict):
        return 'the manifest has no recorded effects'
    if old.get('swf_sha256') != manifest['swf_sha256']:
        return 'recorded for a different SWF'
    if old.get('golden_sha256') != manifest['golden_sha256']:
        return 'recorded for a different golden capture'
    if set(effects) != set(layout['effects']):
        return (f'recorded for {", ".join(sorted(effects))} but the layout has '
                f'{", ".join(sorted(layout["effects"]))}')
    for effect, how in layout['effects'].items():
        entry = effects[effect]
        if not isinstance(entry, dict):
            return f'{effect}: the recorded entry is not an object'
        if entry.get('art_class') != how['art_class']:
            return f'{effect}: art class {entry.get("art_class")!r} is not {how["art_class"]!r}'
        if entry.get('bitmap_size') != list(how['bitmap_size']):
            return f'{effect}: bitmap size {entry.get("bitmap_size")} is not {list(how["bitmap_size"])}'
        frames = entry.get('frames')
        if not isinstance(frames, list) or not frames:
            return f'{effect}: no recorded frames'
        missing = [name for name in frames if not (target / name).is_file()]
        if missing:
            return f'{effect}: missing {missing[0]}'
    return None


def _is_swf(path):
    """Whether the file starts with an SWF magic (FWS, CWS or ZWS)."""
    try:
        with open(path, 'rb') as handle:
            return handle.read(3) in (b'FWS', b'CWS', b'ZWS')
    except OSError:
        return False


def _ensure_ffdec(swf=None):
    """The FFDec jar, downloading it when it is not cached. `bakeoff.ensure_ffdec` may raise
    a SystemExit (no Java, wrong checksum) or a network/zip error; any of those is a reason
    the recorded effect art may stand in, so it becomes `EffectsUnavailable`.

    A missing jar is only worth a download for a real SWF: a stub or a path that is not an
    SWF cannot render, and downloading FFDec for it would hide that behind the network."""
    jar = ROOT / '.scratch' / 'tools' / 'ffdec' / 'ffdec.jar'
    if not jar.is_file() and swf is not None and not _is_swf(swf):
        raise EffectsUnavailable(f'{Path(swf).name} is not an SWF; FFDec will not be downloaded for it')
    sys.path.insert(0, str(HERE.parent / 'bakeoff'))
    import bakeoff
    try:
        return bakeoff.ensure_ffdec()
    except (OSError, SystemExit, zipfile.BadZipFile) as error:
        raise EffectsUnavailable(f'FFDec is unavailable: {error}') from error


def _record_screen_effects(layout, target, swf):
    """The art of a screen's run-time effects (`effects`, layout.py), into the local pack:
    FallSnow draws each frame of the library clip `fallSnow` into a BitmapData(25, 25)
    at the identity matrix (`FallSnow.init`), so each frame is exported with FFDec at zoom 1
    (the SWF's symbol class names the sprite) and the clip's area from its origin to the
    bitmap size is kept. Godot draws them at that source resolution (scripts/ui/fall_snow.gd).

    Frames are written to a staging directory and swapped in only once every effect has
    rendered: a failure part way leaves the recorded `effects/` untouched."""
    import re
    jar = _ensure_ffdec(swf)
    out = {}
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-effects-'))
    staging = None
    try:
        subprocess.run(['java', '-jar', str(jar), '-export', 'symbolClass', str(tmp / 'symbols'), str(swf)],
                       check=True, capture_output=True, timeout=600)
        symbols = {}
        for line in (tmp / 'symbols' / 'symbols.csv').read_text(encoding='utf-8').splitlines():
            ident, _, cls = line.partition(';')
            symbols[cls.strip().strip('"')] = int(ident)
        staging = Path(tempfile.mkdtemp(prefix='.effects-', dir=target))
        for effect, how in layout['effects'].items():
            try:
                ident = symbols[how['art_class']]
            except KeyError:
                raise EffectSymbolMissing(f'{effect}: {how["art_class"]!r} is not a symbol class of '
                                          f'{Path(swf).name}') from None
            for fmt in ('png', 'svg'):
                subprocess.run(['java', '-jar', str(jar), '-selectid', str(ident), '-zoom', '1', '-format', f'sprite:{fmt}',
                                '-export', 'sprite', str(tmp / fmt), str(swf)], check=True, capture_output=True, timeout=600)
            frames = []
            w, h = how['bitmap_size']
            pngs = sorted(next((tmp / 'png').iterdir()).glob('*.png'), key=lambda f: int(f.stem))
            for png in pngs:
                svg = next((tmp / 'svg').iterdir()) / f'{png.stem}.svg'
                # The frame image starts at the sprite's bounds; its SVG's first group says
                # where the clip's origin lies in it.
                m = re.search(r'<g transform="matrix\(([^)]*)\)"', svg.read_text(encoding='utf-8'))
                tx, ty = (float(v) for v in m.group(1).split(',')[4:6])
                bitmap = Image.new('RGBA', (w, h), (0, 0, 0, 0))
                bitmap.paste(Image.open(png).convert('RGBA'), (round(-tx), round(-ty)))
                name = f'{how["art_class"]}-{png.stem}.png'
                bitmap.save(staging / name)
                frames.append(f'effects/{name}')
            out[effect] = {'art_class': how['art_class'], 'character_id': ident, 'bitmap_size': [w, h],
                           'frames': frames, 'source': 'FFDec sprite frames at zoom 1'}
            print(f'{effect}: {len(frames)} frames of {how["art_class"]} (character {ident})')
        folder = target / 'effects'
        stale = target / '.effects-old'
        shutil.rmtree(stale, ignore_errors=True)
        if folder.exists() or folder.is_symlink():
            folder.rename(stale)
        try:
            staging.rename(folder)
        except BaseException:
            if stale.exists():
                stale.rename(folder)
            raise
        staging = None
        shutil.rmtree(stale, ignore_errors=True)
    finally:
        if staging is not None:
            shutil.rmtree(staging, ignore_errors=True)
        shutil.rmtree(tmp, ignore_errors=True)
    return out


# ------------------------------------------------------------------ moving actors

ROBOTS = range(8)
ROBOT_CLASSES = ('_Down', '_Left', '_Right', '_Up', '_Dead')
# Library clips the round makes at run time (Bomb.createMC, Bomb.blast, Tool.CreateBoxExpMovie,
# Portal) whose art is keyed by how long they have been on the display list: their own
# timeline plays (bomb0) or a nested clip plays under a stopped root (exp0, the portal).
PLAYED = {'bomb0': {'frame': 'p', 'ages': 378},  # lcm of its 27 and its fuse spark's 14 frames
          'Art_Portal_1': {'frame': 'p', 'ages': 40}, 'Art_Portal_2': {'frame': 'p', 'ages': 40}}
NESTED = {'exp0': {'roots': range(1, 10), 'ages': 22}}
STILL = ('brickExp',)


# `RobotModel.vehicle` of the rides: CarProp `_Car`, MotoCycleProp `_Skateboard` (Cinema),
# HorseProp `_forg`, DragonProp `_Elephant` (Zoo).
VEHICLES = ('', '_Car', '_Skateboard', '_forg', '_Elephant')
DIRECTIONS = ('_Down', '_Left', '_Right', '_Up')
# Children of a robot clip that RobotView itself sends to a frame (the look, the feet) or
# places things at: never a loop of the clip's own.
ROBOT_DRIVEN = ('bodyMc', 'hatMc', 'rightfoot', 'leftfoot', 'hand', 'hand2')


def _robot_classes(robot):
    yield from (f'_r{robot}{v}{d}' for v in VEHICLES for d in DIRECTIONS)
    yield f'_r{robot}_Dead'


# Owner edit 2026-11-22: robot 0's Down clip has no hatMc in the original; its front hat
# comes from robot1_special_108 head/hatMc (character 1323).  The front view is the
# character-select/unlock-tip display; its stopped frame is robot1_special_108.frame44.
FRONT_HAT_CLASS = 'BOMBIT5UI_fla.robot1_special_108'
FRONT_HAT_FRAME = 44
FRONT_HAT_FRAMES = 4
FRONT_HAT_NAME = '/root1/frontHatRef'
FRONT_HEAD_PATH = FRONT_HAT_NAME + '/head'
FRONT_HAT_PATH = FRONT_HEAD_PATH + '/hatMc'


def _affine_inverse(m):
    a, b, c, d, tx, ty = (float(v) for v in m)
    det = a * d - b * c
    if abs(det) < 1e-12:
        raise ValueError(f'singular matrix: {m}')
    ia, ib, ic, id_ = d / det, -b / det, -c / det, a / det
    return [ia, ib, ic, id_, -(ia * tx + ic * ty), -(ib * tx + id_ * ty)]


def _affine_compose(p, q):
    """p * q, in the [a, b, c, d, tx, ty] convention of the display-list matrices."""
    pa, pb, pc, pd, ptx, pty = (float(v) for v in p)
    qa, qb, qc, qd, qtx, qty = (float(v) for v in q)
    return [pa * qa + pc * qb, pb * qa + pd * qb,
            pa * qc + pc * qd, pb * qc + pd * qd,
            pa * qtx + pc * qty + ptx, pb * qtx + pd * qty + pty]


def _front_hat_stage(head_stage, front_head_stage):
    """The front hat's stage space -> the Down body's stage space for one frame:
    M(down @46 at this frame) * inverse(M(front head 1318 instance))."""
    return _affine_compose(head_stage, _affine_inverse(front_head_stage))


def _front_hat_pixels(head_stage, front_head_stage, hat_origin, body_origin):
    """The front hat image's pixels -> the Down body image's pixels, for one frame.

    The brief's placement: M(down @46 at this frame) * inverse(M(front head 1318
    instance)) * M(front hat 1323 instance).  Both images are rendered at SCALE, and each
    crop's `pixel_origin` is its top-left, so the stage matrix is converted to a pixel
    affine: q = SCALE * A((p + hat_origin) / SCALE) - body_origin."""
    a = _front_hat_stage(head_stage, front_head_stage)
    tx = a[0] * hat_origin[0] + a[2] * hat_origin[1] + SCALE * a[4] - body_origin[0]
    ty = a[1] * hat_origin[0] + a[3] * hat_origin[1] + SCALE * a[5] - body_origin[1]
    return [a[0], a[1], a[2], a[3], tx, ty]


def _transform_bounds(bounds, matrix):
    """A stage-space rectangle through an affine matrix (its four corners)."""
    x0, y0, x1, y1 = bounds
    xs, ys = [], []
    for x, y in ((x0, y0), (x1, y0), (x0, y1), (x1, y1)):
        xs.append(matrix[0] * x + matrix[2] * y + matrix[4])
        ys.append(matrix[1] * x + matrix[3] * y + matrix[5])
    return [min(xs), min(ys), max(xs), max(ys)]


def _bounds_union(a, b):
    return [min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])]


def _front_hat_layer(image, size, forward):
    """`image` resampled by the forward pixel affine `forward`, on a `size` transparent layer."""
    inv = _affine_inverse(forward)
    data = (inv[0], inv[2], inv[4], inv[1], inv[3], inv[5])
    return image.transform(size, Image.AFFINE, data, resample=Image.BICUBIC)


def _pixel_bounds(size, forward):
    """The pixel rectangle an image of `size` covers after the forward pixel affine."""
    w, h = size
    xs, ys = [], []
    for x, y in ((0, 0), (w, 0), (0, h), (w, h)):
        xs.append(forward[0] * x + forward[2] * y + forward[4])
        ys.append(forward[1] * x + forward[3] * y + forward[5])
    return [min(xs), min(ys), max(xs), max(ys)]


def _compose_front_hat(body, hat, forward):
    """`hat` over `body` with the forward pixel affine, on a canvas grown to hold both."""
    x0, y0, x1, y1 = _pixel_bounds(hat.size, forward)
    left, top = min(0, math.floor(x0)), min(0, math.floor(y0))
    right, bottom = max(body.width, math.ceil(x1)), max(body.height, math.ceil(y1))
    size = (right - left, bottom - top)
    canvas = Image.new('RGBA', size, (0, 0, 0, 0))
    canvas.paste(body, (-left, -top))
    layer = _front_hat_layer(hat, size, [forward[0], forward[1], forward[2], forward[3],
                                         forward[4] - left, forward[5] - top])
    return Image.alpha_composite(canvas, layer), left, top


def _record_front_hat_down(p, target, tmp, seen, out):
    """Owner edit 2026-11-22: robot 0's Down clip has no hatMc in the original; its front hat
    comes from robot1_special_108 head/hatMc (character 1323).  Compose the front hat onto
    every Down body look the pass recorded (all of them for all-looks, the recorded rounds'
    for round mode) at every hat frame, for the pack's full 7x4 look grid where present.

    The reference player's `symbol` can place an instance only at an x/y with its authored
    scale, not at the front hat's 0.1533 Down scale, so the 1323 instance is rendered alone
    by the player and composited here at the pack's SCALE with the exact display-list
    affine above (no screenshot measurement).  The composition runs after every other
    clip, so their image names/bytes stay as they were; hat 0 (1323 frame 1, the no-hat
    frame) reuses the clip's existing body image."""
    entry = out['robots'].get('_r0_Down')
    if not entry:
        return
    p.command(f'symbol /root1 {FRONT_HAT_CLASS} frontHatRef 0 0 {FRONT_HAT_FRAME}')
    tree = {n['path']: n for n in p.display()['nodes']}
    if FRONT_HEAD_PATH not in tree or FRONT_HAT_PATH not in tree:
        raise RuntimeError('owner edit: robot1_special_108 head/hatMc missing at frame 44')
    front_head = tree[FRONT_HEAD_PATH]['stage_matrix']
    hats = {}
    for h in range(1, FRONT_HAT_FRAMES):
        source = tmp / f'front-hat-{h + 1}.png'
        meta = p.piece(FRONT_HAT_PATH, source, h + 1)
        if meta.get('missing'):
            raise RuntimeError(f'owner edit: robot1_special_108 hat frame {h + 1} missing')
        if meta.get('clipped_by_viewport'):
            raise RuntimeError(f'owner edit: robot1_special_108 hat frame {h + 1} is clipped by '
                               'the viewport; its crop cannot be composed')
        hats[h] = (Image.open(source).convert('RGBA'), meta['pixel_origin'], meta['render_bounds'])
    p.command(f'unsymbol {FRONT_HAT_NAME}')

    def save(image, meta):
        raw = tmp / 'front-hat-composite.png'
        image.save(raw)
        digest = hashlib.sha256(raw.read_bytes() + json.dumps(meta['pixel_origin']).encode()).hexdigest()
        if digest not in seen:
            name = f'robot-{sum(1 for v in seen.values() if v.startswith("robot-")):05d}.png'
            image.save(target / name)
            seen[digest] = name
        return {**meta, 'file': 'actors/' + seen[digest]}

    # A round-mode pass records only the body looks the recorded rounds use; compose the
    # front hat for those (the default and all-looks passes have every look).
    body_looks = {}
    for key, look in entry['looks'].items():
        cloth, _, hat = key.partition('|')
        if hat == '-1' and cloth.isdigit():
            body_looks[int(cloth)] = look
    looks_out = {}
    for c in sorted(body_looks):
        base_look = body_looks[c]
        # 1323 frame 1 is the no-hat frame (effectively transparent), so hat 0 is the clip.
        looks_out[f'{c}|0'] = base_look
        for f in range(1, int(entry['frames']) + 1):
            p.command(f'symbol /root1 _r0_Down r 400 200 {f} {c} -1')
            tree = {n['path']: n for n in p.display()['nodes']}
            p.command('unsymbol /root1/r')
            head = tree.get('/root1/r/@46')
            if not head:
                raise RuntimeError(f'owner edit: _r0_Down body {c} frame {f} has no @46')
            base = base_look[str(f)]
            body = Image.open(target / Path(base['file']).name).convert('RGBA')
            stage = _front_hat_stage(head['stage_matrix'], front_head)
            for h, (hat, hat_origin, hat_bounds) in hats.items():
                forward = _front_hat_pixels(head['stage_matrix'], front_head, hat_origin, base['pixel_origin'])
                # The clip's own crop can stop just above the head; grow it to hold the hat's
                # full extent and move the pixel origin with it, so `at` still places it.
                composed, left, top = _compose_front_hat(body, hat, forward)
                meta = dict(base)
                meta['pixel_origin'] = [base['pixel_origin'][0] + left, base['pixel_origin'][1] + top]
                meta['pixel_size'] = [composed.width, composed.height]
                # The bounds are the art's content (the body's plus the placed hat's), not the
                # crop rectangle: the transparent margins the crop grew are not drawn.
                meta['render_bounds'] = [round(v, 4) for v in _bounds_union(
                    base['render_bounds'], _transform_bounds(hat_bounds, stage))]
                looks_out.setdefault(f'{c}|{h}', {})[str(f)] = save(composed, meta)

    edited = dict(entry)
    edited.update({'hat': True, 'hat_frames': FRONT_HAT_FRAMES, 'looks': looks_out,
                   'owner_edit': 'front_hat'})
    out['robots']['_r0_Down'] = edited


def _record_robots(p, target, seen, looks, all_looks, out):
    """Every robot clip a Cinema round shows, at every frame, per look (see record_actors).

    A nested clip that plays on its own while the robot clip stands still (found by stepping
    two frames: its frame moves) is a *loop*: the robot's images leave it out (`piece … HIDE`)
    and it is rendered alone at each of its frames, once per symbol (`loop_art`), with its
    stage matrix at every root frame (`loops` of each image). Godot draws it as its own node
    over the robot (scripts/ui/game_actors.gd), so a clip costs root frames + loop frames,
    not their product. The hand (`hand`, where `AbstractWeapon.updateWeaponDisplay` puts the
    weapon) is kept at frame 1, as setRobotMc leaves the new clip there. Frame labels are
    kept (`TryToKillCommandChain`: a vehicle hit sends the clip to `dead`).

    The clips are made on the main timeline (`/root1`), not on a board row: the player takes
    commands of at most 256 bytes, and a clip with four loops to hide needs short paths. Each
    image keeps the stage matrix it was rendered at, so Godot places it all the same."""
    name = '/root1/r'
    tmp = Path(tempfile.mkdtemp(prefix='b5', dir='/tmp'))

    def add(cls, frame, cloth=-1, hat=-1):
        p.command(f'symbol /root1 {cls} r 400 200 {frame} {cloth} {hat}')

    def nodes():
        return {n['path'][len(name):]: n for n in p.display()['nodes'] if n['path'] == name or n['path'].startswith(name + '/')}

    def store(at, hide=None):
        stored = _store(p, name, target, tmp, seen, None, hide, 'robot')
        if stored:
            stored['file'] = 'actors/' + stored['file']
            stored['at'] = at
        return stored

    out['robots'] = {}
    out['loop_art'] = {}
    for robot in ROBOTS:
        for cls in _robot_classes(robot):
            add(cls, 1)
            tree = nodes()
            p.command(f'unsymbol {name}')
            if '' not in tree:
                continue
            # RobotView.setRobotMc's descent: bodyMc from the clip, hatMc from bodyMc when it holds one.
            body = '/bodyMc' in tree
            hat_from = '/bodyMc' if body and '/bodyMc/hatMc' in tree else ''
            hat = f'{hat_from}/hatMc' in tree

            def innermost(start, child):
                path = f'{start}/{child}'
                while f'{path}/{child}' in tree:
                    path += f'/{child}'
                return tree[path]['total_frames']

            # RobotView.setRobotMc sends the innermost bodyMc/hatMc to gotoAndStop(look + 1):
            # these are the clip's true look counts, whatever looks this pass rendered.
            entry = {'frames': tree['']['total_frames'], 'body': body, 'hat': hat,
                     'body_frames': innermost('', 'bodyMc') if body else 0,
                     'hat_frames': innermost(hat_from, 'hatMc') if hat else 0,
                     'looks': {}, 'labels': {}}
            at = tree['']['stage_matrix']
            if '/hand' in tree:
                entry['hand'] = tree['/hand']['stage_matrix']
            if all_looks:
                bodies = range(entry['body_frames']) if body else [0]
                hats = range(entry['hat_frames']) if hat else [0]
                wanted = {(c, h) for c in bodies for h in hats}
            else:
                wanted = looks[robot]
            for cloth, hat_id in sorted({(c if body else -1, h if hat else -1) for c, h in wanted}):
                # Its loops: nested clips whose frame moves while the root stands still.
                add(cls, 1, cloth, hat_id)
                before = nodes()
                p.command('step 2')  # (a nested clip made with its parent shows frame 1 twice)
                after = nodes()
                p.command(f'unsymbol {name}')
                loops = sorted(k for k, n in before.items() if k and n.get('total_frames', 1) > 1
                               and k.rsplit('/', 1)[-1] not in ROBOT_DRIVEN
                               and k in after and after[k].get('frame') != n.get('frame'))
                loops = [k for k in loops if not any(k.startswith(o + '/') for o in loops)]
                loop_keys = {}
                for k in loops:
                    key = f'{before[k].get("character_id")}x{before[k]["total_frames"]}'
                    loop_keys[k] = key
                    if key in out['loop_art']:
                        continue
                    add(cls, 1, cloth, hat_id)
                    frames = {}
                    for f in range(1, before[k]['total_frames'] + 1):
                        stored = _store(p, name + k, target, tmp, seen, f, None, 'robot')
                        if stored:
                            stored['file'] = 'actors/' + stored['file']
                            stored['at'] = before[k]['stage_matrix']
                            frames[str(f)] = stored
                    p.command(f'unsymbol {name}')
                    out['loop_art'][key] = frames
                frames = {}
                for frame in range(1, entry['frames'] + 1):
                    add(cls, frame, cloth, hat_id)
                    tree = nodes() if loops or frame == 1 or not entry['labels'] else None
                    # (only the loops on the display list at this frame: hiding a path the
                    # frame lacks can stop the player)
                    stored = store(at, [name + k for k in loops if k in tree] or None)
                    p.command(f'unsymbol {name}')
                    if tree and tree[''].get('label'):
                        entry['labels'].setdefault(tree['']['label'], frame)
                    if stored:
                        if loops:
                            stored['loops'] = [{'art': loop_keys[k], 'at': tree[k]['stage_matrix']}
                                               for k in loops if k in tree and tree[k].get('effective_visible', True)]
                        frames[str(frame)] = stored
                entry['looks'][f'{cloth}|{hat_id}'] = frames
                entry['loops'] = len(loops)
            out['robots'][cls] = entry
        print(f'  robot {robot}: {len(seen)} images so far')
    _record_front_hat_down(p, target, tmp, seen, out)
    print(f'  robot 0: front hat on _r0_Down ({out["robots"].get("_r0_Down", {}).get("owner_edit", "missing")})')


def _record_plays(p, out):
    """How each robot clip plays: made playing (`symbol … p`) and stepped, the frame after each
    frame (`next`). A ride's clip loops over its driving frames only (frame scripts send it
    back before its `dead` frames), which its frame count alone does not tell."""
    for cls, entry in out['robots'].items():
        p.command(f'symbol /root1 {cls} r 400 200 p')
        seen_frames = []
        for _ in range(int(entry['frames']) + 3):
            p.command('step 1')
            seen_frames.append(next(n for n in p.display()['nodes'] if n['path'] == '/root1/r')['frame'])
        p.command('unsymbol /root1/r')
        nxt = {}
        for a, b in zip(seen_frames, seen_frames[1:]):
            if a != b:
                nxt[str(a)] = b
        entry['next'] = nxt


# `AbstractWeapon._weaponName` and `_showWeaponMcNum` of each weapon a Cinema round can drop,
# by the simulation's name (HammerProp, FlamerProp, LaserGunProp, TripleShootGunProp,
# ShotGunProp, LandmineProp, BoxingProp).
WEAPONS = {'hammer': ('sinker', 12), 'flamer': ('thrower', 5), 'laser': ('lasergun', 16), 'triple': ('shotgun', 15),
           'shotgun': ('fireball', 17), 'landmine': ('mine', 6), 'boxing': ('boxing', 14)}


# The action clips `bombDown` makes (`createWeaponPlay`: `<name><Direction>_Play`; LaserGunProp
# one `lasergun_Play`; BoxingProp `_Play`, `_Play_2`, `_Play_3` by reach; TripleShootGunProp
# and LandmineProp an empty MovieClip).
PLAY_CLASSES = [f'{w}{d}_Play' for w in ('sinker', 'thrower', 'fireball') for d in DIRECTIONS] + ['lasergun_Play'] + \
    [f'boxing{d}_Play{v}' for d in DIRECTIONS for v in ('', '_2', '_3')]


def _record_weapons(p, add, nodes, name, target, tmp, seen, at, out, xy):
    """The weapons' clips: the held clip `<name><Direction>` (`updateWeaponDisplay`, at the
    robot's hand) and the action clip `<name><Direction>_Play` (`bombDown`) at every frame,
    rendered where the robots are; `showTimes` (`setWeaponTimesMc`) per weapon with its
    `showWeaponMc` frame and its count left out, and the count's digits from the live round:
    the `pickup` fixture gives the player a hammer ("2"), one blow leaves "1"."""
    out['weapons'] = {'held': {}, 'play': {}, 'times': {}, 'digits': {}}

    def frames_of(cls, kind):
        add(cls, 1)
        tree = nodes()
        p.command(f'unsymbol {name}')
        if '' not in tree:
            return None
        frames = {}
        for frame in range(1, tree['']['total_frames'] + 1):
            add(cls, frame)
            stored = _store(p, name, target, tmp, seen, None, None, 'weapon')
            p.command(f'unsymbol {name}')
            if stored:
                stored['file'] = 'actors/' + stored['file']
                stored['at'] = at
                frames[str(frame)] = stored
        return {'frames': tree['']['total_frames'], 'images': frames}

    for cls in PLAY_CLASSES:
        got = frames_of(cls, 'play')
        if got:
            out['weapons']['play'][cls] = got
    for kind, (weapon, show) in WEAPONS.items():
        for d in DIRECTIONS:
            got = frames_of(f'{weapon}{d}', 'held')
            if got:
                out['weapons']['held'][f'{weapon}{d}'] = got
                # LaserGunProp.bombDown / FlamerProp.countFirePos: the action starts at the held
                # clip's `gunpoint` (its frame 1: robotMoveStop has sent the clip there).
                add(f'{weapon}{d}', 1)
                tree = nodes()
                p.command(f'unsymbol {name}')
                if '/gunpoint' in tree:
                    got['gunpoint'] = _local_point(tree[''], tree['/gunpoint'])
        p.command(f'symbol {name.rsplit("/", 1)[0]} showTimes refsym {xy} 1 -1 -1 showWeaponMc={show}')
        stored = _store(p, name, target, tmp, seen, None, [name + '/timesNum'], 'weapon')
        p.command(f'unsymbol {name}')
        if stored:
            stored['file'] = 'actors/' + stored['file']
            stored['at'] = at
            out['weapons']['times'][kind] = stored
        print(f'  weapon {kind}: {len(seen)} images so far')
    _record_shots(p, add, nodes, name, target, tmp, seen, at, out)
    # The count's digits, from the round itself.
    p.command('fixture ' + json.dumps({'op': 'pickup', 'kind': 'hammer'}))
    p.command('step 2')
    for digit in ('2', '1'):
        dump = {n['path']: n for n in p.display()['nodes']}
        times = next((path for path, n in dump.items() if n.get('class') == 'showTimes'), None)
        if times and times + '/timesNum' in dump:
            stored = _store(p, times + '/timesNum', target, tmp, seen, None, None, 'weapon')
            if stored:
                stored['file'] = 'actors/' + stored['file']
                stored['at'] = dump[times + '/timesNum']['stage_matrix']
                stored['times_at'] = dump[times]['stage_matrix']
                out['weapons']['digits'][digit] = stored
        if digit == '2':
            p.command('kd space')
            p.command('step 1')
            p.command('ku space')
            p.command('step 1')
    print(f'  weapon digits: {sorted(out["weapons"]["digits"])}')


def _record_effects(p, add, nodes, name, target, tmp, seen, at, out):
    """The robots' effect clips (`effects`): the shield `nombril_<Direction>` (ShieldProp.initMc,
    RobotView.setRobotMc: made per direction and put in the robot's clip at its `hand2`), the
    invincibility introduction `invincibityPlay` (InvincibilityProp.changeStage, in the robot's
    `itemMc`), each at every frame, rendered where the robots are; and per robot clip the place
    of its `hand2` child (`_shieldContainer.x/y = hand2.x/y`; a clip without one shows no shield,
    the rides). The portal transit (SendRobotCommand) only fades the robot's clip, and the
    invincibility's GradientGlowFilter (CountInvincibilityCommand) is drawn by Godot: the
    reference player renders no GradientGlowFilter (Ruffle's wgpu backend skips it)."""
    out['effects'] = {'clips': {}, 'hand2': {}}

    def frames_of(cls):
        add(cls, 1)
        tree = nodes()
        p.command(f'unsymbol {name}')
        if '' not in tree:
            return None
        frames = {}
        for frame in range(1, tree['']['total_frames'] + 1):
            add(cls, frame)
            stored = _store(p, name, target, tmp, seen, None, None, 'effect')
            p.command(f'unsymbol {name}')
            if stored:
                stored['file'] = 'actors/' + stored['file']
                stored['at'] = at
                frames[str(frame)] = stored
        return {'frames': tree['']['total_frames'], 'images': frames}

    for cls in [f'nombril{d}' for d in DIRECTIONS] + ['invincibityPlay']:
        got = frames_of(cls)
        if got:
            out['effects']['clips'][cls] = got
    for robot in ROBOTS:
        for cls in _robot_classes(robot):
            add(cls, 1)
            tree = nodes()
            p.command(f'unsymbol {name}')
            if '/hand2' in tree:
                # (getChildByName: a direct child; its x and y, in the clip's own space)
                out['effects']['hand2'][cls] = tree['/hand2']['matrix'][4:6]
    print(f'  effects: {sorted(out["effects"]["clips"])}, hand2 in {len(out["effects"]["hand2"])} robot clips')


def _local_point(clip, child):
    """Where `child`'s registration point lies in `clip`'s own coordinates (stage matrices)."""
    a, b, c, d, tx, ty = clip['stage_matrix']
    x, y = child['stage_matrix'][4] - tx, child['stage_matrix'][5] - ty
    det = a * d - b * c
    return [round((d * x - c * y) / det, 4), round((a * y - b * x) / det, 4)]


def _local_bounds(clip):
    """A clip's own bounds (`width`/`height` in AS3 come from these, filters left out) in its
    coordinates, from its stage bounds and stage matrix (no rotation in the weapon clips)."""
    a, _, _, d, tx, ty = clip['stage_matrix']
    x0, y0, x1, y1 = clip['stage_bounds']
    xs, ys = sorted([(x0 - tx) / a, (x1 - tx) / a]), sorted([(y0 - ty) / d, (y1 - ty) / d])
    return [round(xs[0], 4), round(ys[0], 4), round(xs[1], 4), round(ys[1], 4)]


# Weapon clips whose image depends on how long they have been on the display list, not only on
# the frame AS3 sends them to (`_record_shots`):
# - made playing (`new`, never stopped), by age: FlamerProp.bombDown's thrower<Direction>_Play
#   (one frame holding the 24-frame `fire_Play` that FlamerPlayCommand watches) and
#   LandmineBomb's `mine_bomb` (Bomb.createMC; it loops);
# - stopped at a frame while nested clips play on, by root frame and age: ShootLaserCommand's
#   `laserCartoon` (gotoAndStop(_chosMcArr[k])), `lasergun_Play` (LaserGunPlayCommand stops it at
#   frame 11; its nested 2-frame clip flickers on), FireballBomb's `ninjialBomb_fire` and
#   TripleShootGunBomb's `bullet_fire` (createMC: gotoAndStop by direction).
SHOTS_PLAYED = {**{f'thrower{d}_Play': 26 for d in DIRECTIONS}, 'mine_bomb': 30}
SHOTS_AGED = {'laserCartoon': (range(1, 13), 14), 'lasergun_Play': (range(1, 13), 2),
              'ninjialBomb_fire': (range(1, 5), 36), 'bullet_fire': (range(1, 5), 1)}


def _record_shots(p, add, nodes, name, target, tmp, seen, at, out):
    """The weapons' clips that play on their own (SHOTS_PLAYED, SHOTS_AGED): each image with the
    frames of the clip and its nested clips (`frames`, '/' the clip's own), and the laser's
    `laserCartoon` bounds per frame (ShootLaserCommand places each piece by the `width` and
    `height` of the one before)."""
    weapons = out['weapons']
    weapons['played'], weapons['aged'], weapons['bounds'] = {}, {}, {}

    def store(tree):
        stored = _store(p, name, target, tmp, seen, None, None, 'weapon')
        if stored:
            stored['file'] = 'actors/' + stored['file']
            stored['at'] = at
            stored['frames'] = {k or '/': v.get('frame') for k, v in tree.items() if v.get('total_frames', 1) > 1}
        return stored or {}

    for cls, ages in SHOTS_PLAYED.items():
        add(cls, 'p')
        by_age = {}
        for age in range(ages):
            by_age[str(age)] = store(nodes())
            p.command('step 1')
        p.command(f'unsymbol {name}')
        weapons['played'][cls] = by_age
    for cls, (roots, ages) in SHOTS_AGED.items():
        weapons['aged'][cls] = {}
        for root in roots:
            add(cls, root)
            by_age = {}
            for age in range(ages):
                tree = nodes()
                if age == 0 and cls == 'laserCartoon':
                    weapons['bounds'].setdefault(cls, {})[str(root)] = _local_bounds(tree[''])
                by_age[str(age)] = store(tree)
                p.command('step 1')
            p.command(f'unsymbol {name}')
            weapons['aged'][cls][str(root)] = by_age
        print(f'  weapon shots {cls}: {len(seen)} images so far')


def _write_actors(target, out, done, previous):
    """actors.json with the parts recorded so far (`done`); the others as they were."""
    keys = {'robots': ('robots', 'loop_art'), 'weapons': ('weapons',), 'clips': ('played', 'nested', 'still', 'loops'),
            'effects': ('effects',)}
    merged = dict(out)
    for part, names in keys.items():
        if part not in done:
            for key in names:
                if key in previous:
                    merged[key] = previous[key]
    (target / 'actors.json').write_text(json.dumps(merged, indent=1) + '\n', encoding='utf-8')


def record_actors(case_name, player_path, swf, all_looks=True, parts=('robots', 'plays', 'weapons', 'clips', 'effects')):
    """The moving actors' art (checkpoint 4 slice b), into original/screens/<screen>/actors/:
    each library clip the round makes at run time is constructed by its own class with the
    reference player's `symbol` (art pass only), put on the board's first row layer, and
    rendered alone with `piece`:

    - robots `_r<n><vehicle><Down|Left|Right|Up|Dead>` at every frame (`RobotView.setRobotMc`:
      vehicle '' on foot, `_Car` (CarProp) and `_Skateboard` (MotoCycleProp), Cinema's rides),
      with every look of every robot (innermost `bodyMc` at clothID + 1, `hatMc` at hatID + 1,
      --looks all, the default), or just the default look and the recorded rounds' looks
      (layout `board.looks`, --looks round). A nested loop the clip plays on its own (eyes blinking,
      a hat's feather) is left out of the clip's images and rendered alone at each of its
      frames, with its place at each root frame (`_record_robots`);
    - each weapon's held clip, its `_Play` clip and the `showTimes` counter (`_record_weapons`);
    - the robots' effect clips: the shield, the invincibility introduction, each robot clip's
      `hand2` (`_record_effects`, key `effects`);
    - bomb0 and the portals by age (their timelines play, as made with `new`), exp0 at each
      root frame by age of its nested clip (the root is stopped), brickExp at each frame;
    - a box running loops of its own (the centre's marquee), on stage at every combination.

    Each image keeps the stage matrix it was rendered at (`at`). The art session stops the
    AI first (fixture) so the round cannot end while it renders."""
    case = load_case(case_name)
    screen = 'game'
    layout = json.loads((ROOT / 'scenes' / 'swf' / f'{screen}.json').read_text(encoding='utf-8'))
    board = layout['board']
    capture = Path(layout['source']['golden']).stem
    target = PACK / screen / 'actors'
    parts = set(parts)
    previous = {}
    if parts >= {'robots', 'weapons', 'clips'}:
        shutil.rmtree(target, ignore_errors=True)
    elif (target / 'actors.json').is_file():
        previous = json.loads((target / 'actors.json').read_text(encoding='utf-8'))
        for part in parts:
            for old in target.glob(f'{ {"robots": "robot", "weapons": "weapon", "clips": "piece", "plays": "-", "effects": "effect"}[part]}-*.png'):
                old.unlink()
    target.mkdir(parents=True, exist_ok=True)
    host = board['layers']['robot'][0]
    m = board['container_matrix']
    x, y = board['excursion'][0] + 7 * board['grid'], board['excursion'][1] + 6 * board['grid']
    at = [m[0], m[1], m[2], m[3], m[4] + m[0] * x + m[2] * y, m[5] + m[1] * x + m[3] * y]
    looks = {r: {(0, 0)} for r in range(8)}
    # Every recorded round's looks: the screen's own, each other stage set's and each other
    # game mode's (`board.rounds`).
    for own in all_rounds(board):
        for robot, look in zip(own['robots'], own.get('looks', [])):
            looks[robot].add(tuple(max(0, v) for v in look))  # -1: the clip has none; its default
    p = Player(player_path, swf)
    seen = {}
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-actors-'))
    out = {'schema': 'bombit5-original-actors-v1', 'swf_sha256': sha256(swf), 'player_sha256': sha256(player_path),
           'scale': SCALE, 'host': host, 'at': at, 'robots': {}, 'played': {}, 'nested': {}, 'still': {}}
    name = f'{host}/refsym'

    def store(frame=None, hide=None, prefix='piece'):
        stored = _store(p, name, target, tmp, seen, frame, hide, prefix)
        if stored:
            stored['file'] = 'actors/' + stored['file']
            stored['at'] = at
        return stored

    def add(cls, frame, cloth=-1, hat=-1):
        p.command(f'symbol {host} {cls} refsym {x} {y} {frame} {cloth} {hat}')

    def nodes():
        return {n['path'][len(name):]: n for n in p.display()['nodes'] if n['path'] == name or n['path'].startswith(name + '/')}

    try:
        for line in single_steps(case, capture):
            p.command(line)
        for actor in (1, 2, 3):
            p.command('fixture ' + json.dumps({'op': 'ai-control', 'actor': actor, 'mode': 'stop'}))
        # The weapons first: their count's digits come from the live round, which the robots'
        # many stepped frames would run out of time (180 s).
        if 'weapons' in parts:
            _record_weapons(p, add, nodes, name, target, tmp, seen, at, out, f'{x} {y}')
            _write_actors(target, out, parts & {'weapons'}, previous)
            # 3× frames of the cases that show rides and weapons (the pixel score's ceiling).
            for other in CASES_WITH_RIDES:
                _shots(load_case(other), other, player_path, swf, PACK / screen)
        if 'effects' in parts:
            _record_effects(p, add, nodes, name, target, tmp, seen, at, out)
            _write_actors(target, out, parts & {'weapons', 'effects'}, previous)
            for other in CASES_WITH_EFFECTS:
                _shots(load_case(other), other, player_path, swf, PACK / screen)
        if 'robots' in parts:
            _record_robots(p, target, seen, looks, all_looks, out)
            if 'plays' not in parts:
                # Keep how each clip plays (`next`, the rides' frame scripts) from the last plays pass.
                for cls, entry in out['robots'].items():
                    if 'next' in previous.get('robots', {}).get(cls, {}):
                        entry['next'] = previous['robots'][cls]['next']
            _write_actors(target, out, parts & {'weapons', 'robots'}, previous)
        if 'plays' in parts:
            if 'robots' not in parts:
                out['robots'] = previous.get('robots', {})
            _record_plays(p, out)
        for cls, how in (PLAYED.items() if 'clips' in parts else ()):
            add(cls, how['frame'])
            ages, tree = {}, None
            for age in range(how['ages']):
                tree = nodes()
                stored = store()
                if stored:
                    stored['frames'] = {k or '/': v.get('frame') for k, v in tree.items() if v.get('total_frames', 1) > 1}
                    ages[str(age)] = stored
                p.command('step 1')
            p.command(f'unsymbol {name}')
            out['played'][cls] = ages
        for cls, how in (NESTED.items() if 'clips' in parts else ()):
            roots = {}
            for root in how['roots']:
                add(cls, root)
                by_nested = {}
                for age in range(how['ages']):
                    tree = nodes()
                    nested = [v.get('frame') for k, v in tree.items() if k and v.get('total_frames', 1) > 1]
                    key = str(nested[0] if nested else 0)
                    if key not in by_nested:
                        stored = store()
                        by_nested[key] = stored or {}
                    p.command('step 1')
                p.command(f'unsymbol {name}')
                roots[str(root)] = by_nested
            out['nested'][cls] = roots
        for cls in (STILL if 'clips' in parts else ()):
            add(cls, 1)
            total = nodes()['']['total_frames']
            p.command(f'unsymbol {name}')
            frames = {}
            for frame in range(1, total + 1):
                add(cls, frame)
                stored = store()
                p.command(f'unsymbol {name}')
                if stored:
                    frames[str(frame)] = stored
            out['still'][cls] = frames
        # A box whose frame runs nested loops of its own (the centre's marquee: lights and a
        # screen): the recorded box rendered on stage at every combination, stepping the round.
        out['loops'] = {}
        for box in (board['boxes'] if 'clips' in parts else ()):
            if not box.get('loop_frames') or str(box['frame']) in out['loops']:
                continue
            dump = {n['path']: n for n in p.display()['nodes']}
            loops = [n for n in dump.values() if n['path'].startswith(box['brick'] + '/') and n.get('total_frames', 1) > 1]
            periods = [n['total_frames'] for n in loops]
            frames = {}
            for age in range(math.lcm(*periods)):
                key = '|'.join(str((n['frame'] - 1 + age) % n['total_frames'] + 1) for n in loops)
                stored = _store(p, box['path'], target, tmp, seen)
                if stored:
                    stored['file'] = 'actors/' + stored['file']
                    stored['at'] = dump[box['path']]['stage_matrix']
                    frames[key] = stored
                p.command('step 1')
            out['loops'][str(box['frame'])] = {'periods': periods, 'frames': frames}
            print(f'  box frame {box["frame"]}: {len(frames)} loop images')
        # 3× frames of the gameplay cases' other captures: the pixel score's resampling ceiling.
        for other in sorted(CASES_WITH_ACTORS if 'clips' in parts else ()):
            if other == case_name:
                continue
            _shots(load_case(other), other, player_path, swf, PACK / screen)
    finally:
        p.close()
        shutil.rmtree(tmp, ignore_errors=True)
    # A partial run (--parts) keeps the other parts of the previous actors.json.
    if 'plays' in parts and 'robots' not in parts:
        parts = parts | {'robots'}  # (out['robots'] now holds the previous clips with `next`)
        if 'loop_art' in previous:
            out['loop_art'] = previous['loop_art']
    _write_actors(target, out, parts, previous)
    print(f'actors: {len(out["robots"])} robot clips, {len(seen)} distinct images in {target}')


# ------------------------------------------------------------------ stage sets

# Clips a set's features make while the round runs, made playing and rendered at each age
# (`played`): Spellbook.signItemPosition's warning signs
# (`Art_Sign_Red` for a bomb, `Art_Sign_Blue` otherwise).
RUNTIME_CLASSES = {'magic_library': ('Art_Sign_Blue', 'Art_Sign_Red')}
# Clips a set's features make stopped at run time and step themselves (`stopped`, by frame):
# ConveyorBelt.addDisappearAni's `Art_Prop_Disappear` (`stop()`, then `gotoAndStop(currentFrame
# + 1)` once per tick), rendered unrotated (the replica turns it as the AS3 does).
STOPPED_CLASSES = {'candy_factory': ('Art_Prop_Disappear',)}


def record_sets(_case_name, player_path, swf, only=None):
    """Each other stage set's board art on the gameplay screen (layout `board.rounds`, after
    art), into original/screens/game/sets/<set>/manifest.json, from that set's own round's
    first frame (its case and capture, e.g. gameplay-zoo-start):

    - `pieces`: the floor, the board container's children before the rows (bgContainer with
      `BackGround_<Set>`, `AbstractMapSet.init`), each with the matrix it was rendered at;
    - `tiles` and `features`: as the screen's own (`_record_tiles`), from that round's boxes;
    - `played`: each feature class made by its own class (`symbol`) at frame 1 and rendered at
      every frame its nested loops play through (Crocodile.setMc: `Art_Crocodile` stopped at
      1, its water loop playing), by the nested loop's frame;
    - `frames`: each other frame of a feature class (Crocodile: frame 2, mouth open;
      Art_Spellbook: its flip, frames 2-69), its body without its nested clips, and each
      nested clip alone at each of its frames (`mouthOpen_mc`, sent one frame per tick by
      `Crocodile.runEngine`; the water loop). The clips a feature makes at run time
      (`RUNTIME_CLASSES`: the spellbook's warning signs) are made playing and kept in
      `played` by age, each with the root's frame.
    Also the player's own 3× frame of the capture (the comparison's resampling ceiling)."""
    layout = json.loads((ROOT / 'scenes' / 'swf' / 'game.json').read_text(encoding='utf-8'))
    board = layout['board']
    pieces_of_screen = {n['path'] for n in layout['nodes'] if n['role'] == 'piece'}
    for set_id, entry in set_rounds(board).items():
        if only and set_id not in only:
            continue
        golden = Path(entry['golden'])
        case_name, capture = golden.parent.name, golden.stem
        case = load_case(case_name)
        merged = dict(board, **{k: entry[k] for k in layouts.SET_FIELDS})
        prefix = f'sets/{set_id}/'
        target = PACK / 'game' / prefix
        shutil.rmtree(target, ignore_errors=True)
        target.mkdir(parents=True)
        out = {'schema': 'bombit5-original-set-v1', 'set': set_id, 'golden_sha256': entry['golden_sha256'],
               'swf_sha256': sha256(swf), 'player_sha256': sha256(player_path), 'scale': SCALE,
               'pieces': {}, 'played': {}, 'frames': {}, 'stopped': {}}
        seen = {}
        p = Player(player_path, swf)
        tmp = Path(tempfile.mkdtemp(prefix='bombit5-sets-'))
        try:
            for line in single_steps(case, capture):
                p.command(line)
            p.shot(PACK / 'game' / f'reference-3x-{case_name}-{capture}.png')
            record_reference_3x(PACK / 'game', case_name, capture, player_path)
            for path, node in entry['floor'].items():
                if path in pieces_of_screen and node.get('effective_visible'):
                    stored = _store(p, path, target, tmp, seen)
                    if stored:
                        out['pieces'][path] = dict(stored, at=node['stage_matrix'])
            out['tiles'], out['features'] = _record_tiles(case, capture, {'board': merged}, player_path, swf, seen,
                                                          target, p)
            # The features' own frames, each made by its class on the first row's robot layer
            # (the round's AI stopped, as in `actors`, so the round cannot end meanwhile).
            for actor in (1, 2, 3):
                p.command('fixture ' + json.dumps({'op': 'ai-control', 'actor': actor, 'mode': 'stop'}))
            host = board['layers']['robot'][0]
            m = board['container_matrix']
            x, y = board['excursion'][0] + 7 * board['grid'], board['excursion'][1] + 6 * board['grid']
            at = [m[0], m[1], m[2], m[3], m[4] + m[0] * x + m[2] * y, m[5] + m[1] * x + m[3] * y]
            name = f'{host}/refsym'

            def tree():
                return {n['path'][len(name):]: n for n in p.display()['nodes']
                        if n['path'] == name or n['path'].startswith(name + '/')}

            def store(path=name, frame=None, hide=None):
                stored = _store(p, path, target, tmp, seen, frame, hide)
                return dict(stored, at=at) if stored else None

            # A run-time clip plays from its making (`Attach.getMovieClip`, never stopped): made
            # playing (`p`), it is rendered at each age until its timeline holds (`played`, by
            # age; each image with the root's frame).
            for cls in RUNTIME_CLASSES.get(set_id, ()):
                p.command(f'symbol {host} {cls} refsym {x} {y} p')
                total = tree()['']['total_frames']
                ages = {}
                for age in range(total + 1):
                    nodes = tree()
                    if '' not in nodes:
                        break
                    stored = store()
                    if stored:
                        stored['frame'] = nodes[''].get('frame')
                        ages[str(age)] = stored
                    p.command('step 1')
                if '' in tree():
                    p.command(f'unsymbol {name}')
                out['played'][cls] = ages
            for cls in STOPPED_CLASSES.get(set_id, ()):
                p.command(f'symbol {host} {cls} refsym {x} {y} 1')
                nodes = tree()
                total = nodes['']['total_frames']
                nested = [k for k, n in nodes.items() if k and n.get('total_frames', 1) > 1]
                p.command(f'unsymbol {name}')
                frames = {}
                for frame in range(1, total + 1):
                    p.command(f'symbol {host} {cls} refsym {x} {y} {frame}')
                    stored = store()
                    if stored:
                        frames[str(frame)] = stored
                    p.command(f'unsymbol {name}')
                # Every frame stands alone (`nested` lists clips that would play on their own).
                out['stopped'][cls] = {'total': total, 'frames': frames, 'nested': nested}
            for cls in sorted({f['class'] for f in entry['features']}):
                p.command(f'symbol {host} {cls} refsym {x} {y} 1')
                nodes = tree()
                total = nodes['']['total_frames']
                loops = [n['total_frames'] for k, n in nodes.items() if k and n.get('total_frames', 1) > 1]
                ages = {}
                # One age past the period: made by `new`, a loop shows its first frame twice, so
                # its last frame comes at age lcm (without it the replica's loop is a frame short).
                for age in range(math.lcm(*loops) + 1 if loops else 1):
                    nodes = tree()
                    stored = store()
                    if stored:
                        stored['frames'] = {k: n.get('frame') for k, n in nodes.items()
                                            if k and n.get('total_frames', 1) > 1}
                        ages[str(age)] = stored
                    p.command('step 1')
                p.command(f'unsymbol {name}')
                out['played'][cls] = ages
                for frame in range(2, total + 1):
                    p.command(f'symbol {host} {cls} refsym {x} {y} {frame}')
                    nodes = tree()
                    # Nested clips directly under the root (each a clip of its own).
                    nested = sorted(k for k, n in nodes.items() if k and k.count('/') == 1
                                    and n.get('total_frames', 1) > 1)
                    body = store(hide=[name + k for k in nested]) if nested else store()
                    parts = {}
                    for k in nested:
                        parts[k] = {}
                        for f in range(1, nodes[k]['total_frames'] + 1):
                            stored = store(name + k, f)
                            if stored:
                                parts[k][str(f)] = stored
                    p.command(f'unsymbol {name}')
                    out['frames'].setdefault(cls, {})[str(frame)] = {
                        'body': body, 'parts': parts, 'order': [k for k in nodes if k in nested]}
        finally:
            p.close()
            shutil.rmtree(tmp, ignore_errors=True)

        def prefixed(value):
            if isinstance(value, dict):
                return {k: (prefix + v if k == 'file' else prefixed(v)) for k, v in value.items()}
            return value
        out = prefixed(out)
        (target / 'manifest.json').write_text(json.dumps(out, indent=1) + '\n', encoding='utf-8')
        print(f'set {set_id}: {len(out["pieces"])} floor pieces, {len(out["tiles"])} tiles, '
              f'{len(out["features"])} features, {len(seen)} distinct images in {target}')


# ------------------------------------------------------------------ game modes

# Frames the modes pass follows the flag's nested clip after the capture (its idle loop).
FLAG_LOOP_FRAMES = 150
# Items the modes pass compares to find a coin on the Pac-Man board (the most common image).
COIN_CANDIDATES = 12
MAX_COIN_STEPS = 240  # 4 frames per bitmap, as many bitmaps as `items` allows (MAX_ITEM_IMAGES)


def _record_flag_got_it(player_path, swf, clip, loop, store):
    """The flag after `Flag.complete` as the round plays it: the case gameplay-greenzone-flag up to
    its `holding` capture (the player on the flag), then a frame at a time: from the first frame the
    nested clip leaves its idle loop (`gotoAndPlay("got it")`), the whole clip each frame
    (`FLAG_GOT_IT_FRAMES`), with the nested clip's frame."""
    case = load_case('gameplay-greenzone-flag')
    p = Player(player_path, swf)
    shots = []
    # The player's bar as it plays while held, one image a frame from the frame it is made: the
    # bar's own sub-clips (sparkles) play on their own, so its frames made stopped do not show them.
    bar = []

    def held_bar(nodes):
        held = [k for k, n in nodes.items() if k.rsplit('/', 1)[0] == clip and (n.get('class') or '') == 'r0_progress']
        if held:
            stored = store(p, held[0], at=nodes[held[0]]['stage_matrix'])
            stored['frame'] = nodes[held[0]].get('frame')
            bar.append(stored)
    try:
        on_board = False
        for line in single_steps(case, 'holding'):
            p.command(line)
            on_board = on_board or '"reposition"' in line
            if on_board and line == 'step 1':
                held_bar({n['path']: n for n in p.display()['nodes']})
        last = None
        for _ in range(200):
            p.command('step 1')
            nodes = {n['path']: n for n in p.display()['nodes']}
            if clip not in nodes:
                break
            if not shots:
                held_bar(nodes)
            frame = nodes[loop]['frame']
            # Still idle: the loop's next frame (68 goes back to 37).
            idle = last is None or frame == (FLAG_IDLE_FIRST if last == FLAG_IDLE_LAST else last + 1)
            last = frame
            if not shots and idle:
                continue
            # Bars left by now (`complete` takes them off); hide any that remain.
            bars = [k for k, n in nodes.items() if k.startswith(clip + '/') and (n.get('class') or '').endswith('_progress')]
            stored = store(p, clip, hide=bars or None, at=nodes[clip]['stage_matrix'])
            if stored:
                stored['frame'] = frame
            shots.append(stored)
            if len(shots) >= FLAG_GOT_IT_FRAMES:
                break
    finally:
        p.close()
    return shots, bar


# The flag's nested clip loops 37..68 (recorded `loop`); `got it` frames come after.
FLAG_IDLE_FIRST, FLAG_IDLE_LAST = 37, 68
FLAG_GOT_IT_FRAMES = 40


def record_modes(_case_name, player_path, swf):
    """The game modes' own board objects on the gameplay screen (layout `board.rounds`, after
    art), into original/screens/game/modes/manifest.json:

    - `flag` (GreenZoneMode.mapLoadOver: `new Flag(game, x, y)`; `Flag.setMc`: a `_brick5`
      stopped at `_mcNum` 160): its `body` without the nested clip, the nested clip alone at
      each of its frames (`parts`, with the label each frame shows), `loop`: the nested clip's
      frame on each frame from the capture on, as the round plays it (the AI stopped), `played`:
      the whole clip on those frames, and `got_it`: the whole clip on each
      frame after `complete`, and `bar_played`: the player's bar on each frame it is held
      (`_record_flag_got_it`);
    - `progress` (`Flag.runEngine`: `Attach.getMovieClip("r" + robotID + "_progress")`, stopped
      at `int(totalTime / maxTime * 100)`): each robot's bar at each frame, made by its class
      (`symbol`), unscaled (the board view applies `scaleX = scaleY = 2`);
    - `items.coin` (PacManMode.mapLoadOver: `new CoinProp`, `_propNum` 36): the PixelClip bitmaps
      of a coin on the round's board, from the capture on until they wrap (`PixelClip.playArr`:
      a bitmap per 4 frames), and `first_change`: frames from the capture to its first change,
      which places the map-load items' age on the round's first frame.
    Also the player's own 3× frame of each mode's capture (the comparison's resampling ceiling)."""
    layout = json.loads((ROOT / 'scenes' / 'swf' / 'game.json').read_text(encoding='utf-8'))
    board = layout['board']
    modes = mode_rounds(board)
    prefix = 'modes/'
    target = PACK / 'game' / prefix
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir(parents=True)
    out = {'schema': 'bombit5-original-modes-v1', 'swf_sha256': sha256(swf), 'player_sha256': sha256(player_path),
           'scale': SCALE, 'goldens': {mode: e['golden_sha256'] for mode, e in modes.items()},
           'flag': {}, 'progress': {}, 'items': {}}
    seen = {}
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-modes-'))
    m, grid, ex = board['container_matrix'], board['grid'], board['excursion']

    def cell_at(cell):
        x, y = ex[0] + cell[0] * grid, ex[1] + cell[1] * grid
        return [m[0], m[1], m[2], m[3], m[4] + m[0] * x + m[2] * y, m[5] + m[1] * x + m[3] * y]

    def run_to(mode):
        entry = modes[mode]
        golden = Path(entry['golden'])
        case_name, capture = golden.parent.name, golden.stem
        case = load_case(case_name)
        p = Player(player_path, swf)
        for line in single_steps(case, capture):
            p.command(line)
        p.shot(PACK / 'game' / f'reference-3x-{case_name}-{capture}.png')
        record_reference_3x(PACK / 'game', case_name, capture, player_path)
        for actor in (1, 2, 3):
            p.command('fixture ' + json.dumps({'op': 'ai-control', 'actor': actor, 'mode': 'stop'}))
        return p, entry

    def store(p, path, frame=None, hide=None, at=None):
        stored = _store(p, path, target, tmp, seen, frame, hide)
        if stored:
            stored['file'] = prefix + stored['file']
            if at is not None:
                stored['at'] = at
        return stored

    try:
        if 'green_zone' in modes:
            p, entry = run_to('green_zone')
            try:
                flag = entry['mode_objects'][0]
                clip, loop = flag['path'] + flag['node'], flag['path'] + flag['loop']

                def node(path):
                    return next((n for n in p.display()['nodes'] if n['path'] == path), None)
                # The nested clip's frame on each frame the round plays (its idle loop).
                # Each frame's whole clip as the round plays it (`played`, beside `loop`): the
                # nested clip's own sub-clips (stars) play on their own, so a frame
                # rendered alone (`parts`) does not show them where the round has them.
                at = node(clip)['stage_matrix']
                frames = [node(loop)['frame']]
                played = [store(p, clip, at=at)]
                for _ in range(FLAG_LOOP_FRAMES):
                    p.command('step 1')
                    frames.append(node(loop)['frame'])
                    played.append(store(p, clip, at=at))
                total = node(loop)['total_frames']
                # Both drawn on the `_brick5`'s node (at 30/32 in its container): its matrix.
                body = store(p, clip, hide=[loop], at=at)
                parts = {}
                for f in range(1, total + 1):
                    stored = store(p, loop, f, at=at)
                    shown = node(loop)
                    if stored:
                        stored['label'] = shown.get('label') if shown.get('frame') == f else None
                        parts[str(f)] = stored
                out['flag'] = {'body': body, 'parts': parts, 'total': total, 'loop': frames,
                               'clip_frame': flag['frame'], 'played': played}
                out['flag']['got_it'], out['flag']['bar_played'] = _record_flag_got_it(player_path, swf, clip, loop, store)
                # Each robot's progress bar, made by its class on the first row's robot layer.
                host = board['layers']['robot'][0]
                x, y = ex[0] + 7 * grid, ex[1] + 6 * grid
                bar_at = cell_at((7, 6))
                name = f'{host}/refsym'
                for robot in range(8):
                    cls = f'r{robot}_progress'
                    p.command(f'symbol {host} {cls} refsym {x} {y} 1')
                    total = node(name)['total_frames']
                    p.command(f'unsymbol {name}')
                    bars = {}
                    for f in range(1, total + 1):
                        p.command(f'symbol {host} {cls} refsym {x} {y} {f}')
                        stored = store(p, name, at=bar_at)
                        if stored:
                            bars[str(f)] = stored
                        p.command(f'unsymbol {name}')
                    out['progress'][cls] = {'total': total, 'frames': bars}
                    print(f'  {cls}: {total} frames')
            finally:
                p.close()
        if 'pac_man' in modes:
            p, entry = run_to('pac_man')
            try:
                # A coin: the most common image among some map-load items (the others are the
                # four drawn items and the hidden NullWeapon).
                p.shot(tmp / 'frame.png')
                candidates = entry['items'][len(entry['items']) // 2:][:COIN_CANDIDATES]
                images = {}
                for item in candidates:
                    stored = store(p, item['path'])
                    images.setdefault(stored['file'] if stored else None, []).append(item)
                coin = max((v for k, v in images.items() if k), key=len)[0]
                at = cell_at(coin['cell'])
                shown = [store(p, coin['path'], at=at)]
                first_change = None
                for step in range(1, MAX_COIN_STEPS + 1):
                    p.command('step 1')
                    p.shot(tmp / 'frame.png')
                    stored = store(p, coin['path'], at=at)
                    if stored['file'] == shown[-1]['file']:
                        continue
                    first_change = first_change or step
                    if stored['file'] == shown[0]['file'] and len(shown) > 1:
                        break
                    shown.append(stored)
                out['items']['coin'] = {'cycle': len(shown), 'bitmaps': shown, 'first_change': first_change,
                                        'cell': coin['cell']}
                print(f'  coin: {len(shown)} bitmaps, first change {first_change} frames after the capture')
            finally:
                p.close()
        for mode in modes:
            if mode not in ('green_zone', 'pac_man'):
                golden = Path(modes[mode]['golden'])
                _shots(load_case(golden.parent.name), golden.parent.name, player_path, swf, PACK / 'game')
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    (target / 'manifest.json').write_text(json.dumps(out, indent=1) + '\n', encoding='utf-8')
    print(f'modes: flag {len(out["flag"].get("parts", {}))} frames, {len(out["progress"])} progress bars, '
          f'{len(out["items"])} item kinds, {len(seen)} distinct images in {target.relative_to(ROOT)}')


# ------------------------------------------------------------------ end cartoons

# `GameEndCartoon.setCartoon`'s library classes: `AbstractGameMode.win`, `lose`, and every
# edition-5 mode's `timeOut` (ArcadeMode, KillMode, GreenZoneMode, PacManMode).
CARTOONS = ('winCartoon', 'loseCartoon', 'timeUpCartoon')


def record_cartoons(case_name, player_path, swf):
    """The round's end cartoons, into original/screens/game/cartoons/: on the case's capture
    (a running round, the AI stopped), each class is made by its own constructor with the
    reference player's `symbol` in the UI container (`game.uiManager.uiContainer`, where
    `GameEndCartoon.setCartoon` adds it, after the HUD) at its origin, and rendered alone at
    every frame (`gotoAndStop`, as the tween's FramePlugin sets it; the clips have no nested
    timeline of their own). Each image is the whole stage: the clips dim it (black, alpha
    0.2). As in every art pass, only placeholder text fields are localised (`localize FILE
    placeholders`): the owner keeps the authored texts (`YOU LOSE!`, not the en-US `YOU LOSE.`).
    Each image keeps the stage matrix it was rendered at (`at`)."""
    case = load_case(case_name)
    layout = json.loads((ROOT / 'scenes' / 'swf' / 'game.json').read_text(encoding='utf-8'))
    capture = Path(layout['source']['golden']).stem
    hud = next(n for n in layout['nodes'] if n.get('class') == 'UI_interface')
    host = hud['parent']
    target = PACK / 'game' / 'cartoons'
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir(parents=True)
    p = Player(player_path, swf, localize=False)
    seen = {}
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-cartoons-'))
    name = f'{host}/refsym'
    out = {'schema': 'bombit5-original-cartoons-v1', 'swf_sha256': sha256(swf), 'player_sha256': sha256(player_path),
           'scale': SCALE, 'host': host, 'cartoons': {}}
    try:
        for line in single_steps(case, capture):
            p.command(line)
        for actor in (1, 2, 3):
            p.command('fixture ' + json.dumps({'op': 'ai-control', 'actor': actor, 'mode': 'stop'}))
        p.command(f'localize {LOCALIZATION} placeholders')
        for cls in CARTOONS:
            p.command(f'symbol {host} {cls} refsym 0 0 1')
            root = next(n for n in p.display()['nodes'] if n['path'] == name)
            p.command(f'unsymbol {name}')
            frames, texts = {}, set()
            for frame in range(1, root['total_frames'] + 1):
                p.command(f'symbol {host} {cls} refsym 0 0 {frame}')
                dump = p.display()['nodes']
                texts |= {n['text'] for n in dump if n['path'].startswith(name + '/') and n.get('text')}
                at = next(n for n in dump if n['path'] == name)['stage_matrix']
                stored = _store(p, name, target, tmp, seen, None, None, cls)
                p.command(f'unsymbol {name}')
                if stored:
                    stored['file'] = 'cartoons/' + stored['file']
                    stored['at'] = at
                    frames[str(frame)] = stored
            out['cartoons'][cls] = {'total_frames': root['total_frames'], 'texts': sorted(texts), 'frames': frames}
            print(f'{cls}: {len(frames)} of {root["total_frames"]} frames, text {sorted(texts)}')
    finally:
        p.close()
        shutil.rmtree(tmp, ignore_errors=True)
    (target / 'cartoons.json').write_text(json.dumps(out, indent=1) + '\n', encoding='utf-8')
    print(f'cartoons: {len(seen)} distinct images in {target}')


# ------------------------------------------------------------------ items

# The pickups the reference player's `pickup` fixture can make (each an original class made by
# its own constructor, `AbstractItem.init`), by the simulation's name for them.
ITEM_FIXTURES = {'capacity': 'capacity', 'power': 'power', 'speed': 'speed', 'life': 'life', 'shield': 'shield',
                 'invincible': 'invincibility', 'car': 'car', 'moto': 'moto', 'landmine': 'landmine',
                 'hammer': 'hammer', 'flamer': 'flamer', 'laser': 'laser', 'triple': 'triple', 'shotgun': 'fireball',
                 'kick': 'kick', 'boxing': 'boxing'}  # (patch reference-item-kinds)
MAX_ITEM_IMAGES = 60


def record_items(case_name, player_path, swf):
    """The pickups' art (checkpoint 4 slice b2), into original/screens/game/items/: on the
    round's first frame (the AI stopped), each pickup is made by its own class through the
    `pickup` fixture on the player's cell, the player moved on (`reposition`) before the
    engine runs, so all of them stand on the board from the same frame. An item draws a
    `PixelClip`: `PixelList.checkOut` drew every third frame of its `prop` clip into a bitmap
    and `playArr` shows bitmap k from age 4k + 1, wrapping before the last one. Each bitmap
    is rendered (`piece`, after a full render that dispatches the RENDER event the Bitmap
    waits for) once it shows (bitmap 0 at age 2), until the sequence wraps; `cycle` is the number of bitmaps shown. Then 3× frames of the cases
    whose captures show items (the pixel score's ceiling)."""
    case = load_case(case_name)
    layout = json.loads((ROOT / 'scenes' / 'swf' / 'game.json').read_text(encoding='utf-8'))
    board = layout['board']
    capture = Path(layout['source']['golden']).stem
    target = PACK / 'game' / 'items'
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir(parents=True)
    m, grid, ex = board['container_matrix'], board['grid'], board['excursion']

    def at(cell):
        x, y = ex[0] + cell[0] * grid, ex[1] + cell[1] * grid
        return [m[0], m[1], m[2], m[3], m[4] + m[0] * x + m[2] * y, m[5] + m[1] * x + m[3] * y]

    taken = {tuple(b['cell']) for b in board['boxes']} | {tuple(f['cell']) for f in board['features']}
    w, h = board['size']
    free = [(x, y) for y in range(1, h - 1) for x in range(1, w - 1) if (x, y) not in taken]
    p = Player(player_path, swf)
    seen = {}
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-items-'))
    out = {'schema': 'bombit5-original-items-v1', 'swf_sha256': sha256(swf), 'player_sha256': sha256(player_path),
           'scale': SCALE, 'items': {}}
    try:
        for line in single_steps(case, capture):
            p.command(line)
        for actor in (1, 2, 3):
            p.command('fixture ' + json.dumps({'op': 'ai-control', 'actor': actor, 'mode': 'stop'}))
        # Where the robots stand (the layout's robots, by the centre of their bounds): a
        # reposition onto another robot's footprint is refused, which ends the session.
        robots = []
        for info in board['dynamic'].values():
            b = info['render_bounds']
            x = ((b[0] + b[2]) / 2 - m[4]) / m[0] - ex[0]
            y = (b[3] - 4 - m[5]) / m[3] - ex[1]
            robots.append((int(x // grid), int(y // grid)))
        free = [c for c in free if all(abs(c[0] - r[0]) > 1 or abs(c[1] - r[1]) > 1 for r in robots)]
        placed = {}
        for kind, cell in zip(ITEM_FIXTURES, free):
            p.command('fixture ' + json.dumps({'op': 'reposition', 'x': cell[0], 'y': cell[1]}))
            p.command('fixture ' + json.dumps({'op': 'pickup', 'kind': ITEM_FIXTURES[kind]}))
            placed[kind] = cell
        rest = free[len(placed)]
        p.command('fixture ' + json.dumps({'op': 'reposition', 'x': rest[0], 'y': rest[1]}))
        images = {kind: [] for kind in placed}
        done = set()
        age = 0
        while len(done) < len(placed) and age < 4 * MAX_ITEM_IMAGES + 2:
            p.command('step 1')
            age += 1
            # Bitmap k shows from age 4k + 1; bitmap 0 is rendered at age 2 (see above).
            k = 0 if age == 2 else (age - 1) // 4 if age > 2 and (age - 1) % 4 == 0 else None
            if k is None:
                continue
            # A full render first: it dispatches the RENDER event that hands PixelClip's
            # Bitmap its bitmapData (`renderhandler`), which `piece` alone does not.
            p.shot(tmp / 'frame.png')
            dump = p.display()['nodes']
            for kind, cell in placed.items():
                if kind in done:
                    continue
                row = board['rows'][cell[1]]
                want = at(cell)
                node = next((n for n in dump if n['path'].rsplit('/', 1)[0] == row and n['kind'] != 'shape'
                             and abs(n["stage_matrix"][4] - want[4]) < 0.1 and abs(n["stage_matrix"][5] - want[5]) < 0.1
                             and int(n['path'].rsplit('#', 1)[-1] if '#' in n['path'].rsplit('/', 1)[-1] else 0) >= 5), None)
                if node is None:
                    raise SystemExit(f'item {kind} at {cell} is not on the board')
                stored = _store(p, node['path'], target, tmp, seen)
                stored['file'] = 'items/' + stored['file']
                stored['at'] = want
                shown = images[kind]
                if k >= 2 and shown[k - 1]['file'] == shown[0]['file'] and stored['file'] == shown[1]['file']:
                    shown.pop()
                    done.add(kind)
                    continue
                shown.append(stored)
        for kind, shown in images.items():
            out['items'][kind] = {'cycle': len(shown), 'bitmaps': shown}
            print(f'  {kind}: {len(shown)} bitmaps')
        for other in sorted(CASES_WITH_ITEMS):
            _shots(load_case(other), other, player_path, swf, PACK / 'game')
    finally:
        p.close()
        shutil.rmtree(tmp, ignore_errors=True)
    (target / 'items.json').write_text(json.dumps(out, indent=1) + '\n', encoding='utf-8')
    print(f'items: {len(out["items"])} kinds, {len(seen)} distinct images in {target.relative_to(ROOT)}')


# Cases whose captures show pickups (3× frames for the pixel score's ceiling).
CASES_WITH_ITEMS = ('gameplay-cinema-item',)


# ------------------------------------------------------------------ HUD panels

def record_panels(_case_name, player_path, swf):
    """The HUD panels of the robots the gameplay screen's capture does not show
    (`robotUI<N>`, hidden there), into original/screens/game/panels/ and the game manifest
    (after `art`, which rewrites the manifest): the art-only case tools/convert/cases/
    hud-robots.json plays a round with other robots, and each panel shown there is rendered
    as the main capture's panels are (every frame of the panel with its counters hidden,
    every frame of its face clip, its fields)."""
    case = json.loads((HERE / 'cases' / 'hud-robots.json').read_text(encoding='utf-8'))
    layout = json.loads((ROOT / 'scenes' / 'swf' / 'game.json').read_text(encoding='utf-8'))
    manifest_path = PACK / 'game' / 'manifest.json'
    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    # A re-run replaces what an earlier one added.
    for source in ('frames', 'pieces'):
        for path in [k for k, v in manifest[source].items()
                     if any(str(x.get('file', '')).startswith('panels/') for x in (v.values() if 'file' not in v else [v]))]:
            del manifest[source][path]
    target = PACK / 'game' / 'panels'
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir(parents=True)
    panels = [n for n in layout['nodes'] if n.get('widget_frames') and n['path'].rsplit('/', 1)[-1].startswith('robotUI')
              and n['path'] not in manifest['frames']]
    p = Player(player_path, swf)
    seen = {}
    tmp = Path(tempfile.mkdtemp(prefix='bombit5-panels-'))
    done = []
    try:
        for action in case['actions']:
            if 'command' in action:
                p.command(action['command'])
        dump = {n['path']: n for n in p.display()['nodes']}
        shown = {path for path, n in dump.items() if n.get('effective_visible')}

        def keep(stored, path):
            # Rendered where this round placed the panel (another slot than the layout's).
            stored['file'] = 'panels/' + stored['file']
            return dict(stored, index=0, at=dump[path]['stage_matrix'])

        for panel in panels:
            if panel['path'] not in shown:
                continue
            for node in [n for n in layout['nodes'] if n['path'] == panel['path'] or n['path'].startswith(panel['path'] + '/')]:
                if node.get('widget_frames'):
                    for frame in node['widget_frames']:
                        stored = _store(p, node['path'], target, tmp, seen, frame, node.get('frames_hide'))
                        if stored:
                            manifest['frames'].setdefault(node['path'], {})[str(frame)] = keep(stored, node['path'])
                elif node['role'] == 'piece':
                    stored = _store(p, node['path'], target, tmp, seen)
                    if stored:
                        manifest['pieces'][node['path']] = keep(stored, node['path'])
            done.append(panel['path'].rsplit('/', 1)[-1])
    finally:
        p.close()
        shutil.rmtree(tmp, ignore_errors=True)
    manifest['panels_from'] = {'case': 'tools/convert/cases/hud-robots.json', 'panels': done}
    manifest_path.write_text(json.dumps(manifest, indent=1) + '\n', encoding='utf-8')
    print(f'panels: {", ".join(done) or "none"} ({len(seen)} distinct images) -> {target.relative_to(ROOT)}')


# Cases whose captures show the gameplay screen past its first frame (their 3× frames give
# the pixel score's ceiling, compare.py resampling_ceiling).
CASES_WITH_ACTORS = ('gameplay-cinema-bomb',)
CASES_WITH_RIDES = ('gameplay-cinema-ride', 'gameplay-cinema-hammer', 'gameplay-cinema-flamer', 'gameplay-cinema-laser',
                    'gameplay-cinema-fireball', 'gameplay-cinema-boxing', 'gameplay-cinema-landmine',
                    'gameplay-cinema-triple')
CASES_WITH_EFFECTS = ('gameplay-cinema-shield', 'gameplay-cinema-invincible', 'gameplay-cinema-portal')


def _shots(case, case_name, player_path, swf, target):
    p = Player(player_path, swf)
    try:
        for action in case['actions']:
            if 'fixture' in action:
                p.command('fixture ' + json.dumps(action['fixture']))
            if 'command' in action:
                p.command(action['command'])
            if 'capture' in action:
                p.shot(target / f'reference-3x-{case_name}-{action["capture"]}.png')
                record_reference_3x(target, case_name, action['capture'], player_path)
    finally:
        p.close()


def record_fonts(_case_name, _player_path, swf):
    """The SWF's embedded fonts as TTF (FFDec), for live text, in the local pack:
    original/fonts/ with fonts.json mapping each family to its files, largest first (the
    SWF embeds several subsets of one family; the others serve as fallbacks)."""
    sys.path.insert(0, str(HERE.parent / 'bakeoff'))
    import bakeoff
    jar = bakeoff.ensure_ffdec()
    out = ROOT / 'original' / 'fonts'
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    (ROOT / 'original' / '.gdignore').write_text('')
    import subprocess
    subprocess.run(['java', '-jar', str(jar), '-format', 'font:ttf', '-export', 'font', str(out), str(swf)],
                   check=True, capture_output=True, timeout=1800)
    families = {}
    for f in sorted(out.glob('*.ttf')):
        family = f.stem.split('_', 1)[1] if '_' in f.stem else f.stem
        family = family.split('_')[0]
        families.setdefault(family, []).append(f.name)
    for family in families:
        families[family].sort(key=lambda n: -(out / n).stat().st_size)
    (out / 'fonts.json').write_text(json.dumps(families, indent=1, sort_keys=True) + '\n', encoding='utf-8')
    print(f'fonts: {sum(len(v) for v in families.values())} files, families {", ".join(sorted(families))}')


# ------------------------------------------------------------------ phone art

# The main menu's HOW TO PLAY button; on phones it opens the Settings hub and reads SETTINGS
# (checkpoint 6, C6-S1, owner's decision 2026-12-16). Its label is the localised field
# `@9/MainMenu_3` (a NewTransText), so the button is rendered whole from the SWF with that
# field's string set to SETTINGS by the original's own `NewTransText.updateText`
# (`localize`): the gear, stripe, filters and the field's font and shrink-to-fit are the
# SWF's. Only the string differs from the original.
PHONE_SETTINGS = '/root1/__mainMc/GameMc/@0/@0/howToPlay'
PHONE_STRINGS = {'MainMenu_3': 'SETTINGS'}


def record_phone_art(case_name, player_path, swf):
    """The phone layout's relabelled menu button, rest and hover frames, from the SWF."""
    case = load_case(case_name)
    out_dir = PACK / 'menu' / 'phone'
    out_dir.mkdir(parents=True, exist_ok=True)
    states = json.loads((GOLDENS / case_name / 'menu.states.json').read_text(encoding='utf-8'))['states'][PHONE_SETTINGS]
    p = Player(player_path, swf, localize=False)
    try:
        strings = p.tmp / 'phone-strings.json'
        strings.write_text(json.dumps({'source': 'checkpoint 6 phone label', 'strings': PHONE_STRINGS}), encoding='utf-8')
        for line in single_steps(case, 'menu'):
            p.command(line)
        changes = p.tmp / 'phone-localized.json'
        p.command(f'localize {strings}')
        p.command('step 1')
        p.command(f'localized {changes}')
        changed = json.loads(changes.read_text(encoding='utf-8'))
        if not any(c[1].startswith(PHONE_SETTINGS + '/') and c[3] == 'SETTINGS' for c in changed):
            raise SystemExit(f'localize did not relabel {PHONE_SETTINGS}: {changed}')
        node = {n['path']: n for n in p.display()['nodes']}[PHONE_SETTINGS]
        frames = {}
        for frame in sorted({int(states['rest']), int(states['hover'])}):
            target = out_dir / f'settings-{frame}.png'
            meta = p.piece(PHONE_SETTINGS, target, frame)
            frames[str(frame)] = {'file': f'phone/{target.name}', **_piece_meta(meta), 'at': node['stage_matrix']}
        (out_dir / 'phone.json').write_text(json.dumps({'schema': 'bombit5-phone-art-v1', 'case': case_name,
                                                        'strings': PHONE_STRINGS, 'frames': {PHONE_SETTINGS: frames}},
                                                       indent=1) + '\n', encoding='utf-8')
        print(f'phone: {PHONE_SETTINGS} frames {sorted(frames)} -> {out_dir}')
    finally:
        p.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('what', choices=['timeline', 'states', 'art', 'fonts', 'actors', 'items', 'panels', 'cartoons',
                                         'sets', 'modes', 'shots', 'tips', 'phone'])
    parser.add_argument('case')
    parser.add_argument('--player', type=Path, default=default_player())
    parser.add_argument('--swf', type=Path, default=ROOT / '.scratch' / 'edition-5-research' / 'agame-bomb-it-5-zh-fix.swf')
    parser.add_argument('--parts', default='robots,plays,weapons,clips,effects',
                        help='actors: which parts to record again (robots, plays, weapons, clips, effects); the others are kept')
    parser.add_argument('--sets', default='',
                        help='sets: the stage sets to render, comma separated (default: every set in board.rounds)')
    parser.add_argument('--looks', choices=['round', 'all'], default='all',
                        help='actors: every look of every robot (all, the default), or just the default and recorded looks (round)')
    args = parser.parse_args()
    if args.what == 'actors':
        record_actors(args.case, args.player.resolve(), args.swf, args.looks == 'all', args.parts.split(','))
        return 0
    if args.what == 'items':
        record_items(args.case, args.player.resolve(), args.swf)
        return 0
    if args.what == 'cartoons':
        record_cartoons(args.case, args.player.resolve(), args.swf)
        return 0
    if args.what == 'shots':
        # Only the original's own 3× frame of each capture (the comparison's resampling
        # ceiling), for a gameplay case whose art the other passes already hold.
        _shots(load_case(args.case), args.case, args.player.resolve(), args.swf, PACK / 'game')
        return 0
    if args.what == 'sets':
        record_sets(args.case, args.player.resolve(), args.swf, [x for x in args.sets.split(',') if x] or None)
        return 0
    if args.what == 'modes':
        record_modes(args.case, args.player.resolve(), args.swf)
        return 0
    if args.what == 'panels':
        record_panels(args.case, args.player.resolve(), args.swf)
        return 0
    if args.what == 'tips':
        record_tip_art(args.case, args.player.resolve(), args.swf)
        return 0
    if args.what == 'phone':
        record_phone_art(args.case, args.player.resolve(), args.swf)
        return 0
    if not args.swf.is_file():
        raise SystemExit(f'needs the SWF at {args.swf}')
    if not args.player.is_file():
        raise SystemExit(f'reference player not built: {args.player} (run tools/reference_player/build.sh)')
    {'timeline': record_timeline, 'states': record_states, 'art': record_art, 'fonts': record_fonts}[args.what](
        args.case, args.player.resolve(), args.swf)
    return 0


if __name__ == '__main__':
    sys.exit(main())
