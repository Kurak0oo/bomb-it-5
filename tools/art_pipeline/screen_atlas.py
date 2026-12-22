"""Bake the non-game screen packs into one v1 index and bounded 1024px sheets.

Run from an imported project: python3 -B tools/art_pipeline/screen_atlas.py
--pack original --out .scratch/screens --godot /path/to/Godot
"""
import argparse
from collections import defaultdict
import hashlib
import json
import math
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

if __package__:
    from . import atlas, phone_variants
else:
    import atlas
    import phone_variants

ROOT = atlas.ROOT
LAYOUTS = ROOT / "scenes/swf"
SCREENS = ("title", "menu", "settings", "character", "loading_map", "pause",
           "score", "controls", "powerups", "game_over", "game_win")
TIERS = [atlas.tier("3:rgba"), atlas.tier("2.25:astc")]
MAX_BYTES = 128 << 20


def require(condition, detail):
    if not condition:
        raise ValueError(detail)


def read(path):
    def unique(pairs):
        result = dict(pairs)
        require(len(result) == len(pairs), f"duplicate key in {path}")
        return result
    return json.loads(path.read_bytes(), object_pairs_hook=unique)


def identity(fields):
    return hashlib.sha256(atlas.canonical(fields).encode()).hexdigest()[:24]


def vector(value, length):
    return (isinstance(value, list) and len(value) == length and
            all(type(x) in (int, float) and math.isfinite(x) for x in value))


def registration(pack, piece):
    file = piece["file"]
    require(isinstance(file, str) and re.fullmatch(r"(?:[\w-]+/)*[\w.-]+\.png", file)
            and piece.get("pack", pack) == pack, f"invalid source {pack}/{file}")
    file = pack + "/" + file
    origin, size, scale = piece["pixel_origin"], piece["pixel_size"], piece["scale"]
    at = piece.get("at")
    require(vector(origin, 2) and vector(size, 2) and all(type(i) is int and i > 0 for i in size)
            and math.prod(size) * 4 <= MAX_BYTES and type(scale) in (int, float)
            and scale in (1, 3), f"bad geometry {file}")
    if "at" in piece:
        require(vector(at, 6) and abs(at[0]*at[3] - at[1]*at[2]) > 1e-10, f"bad matrix {file}")
    sid = identity([file, *origin, scale, at])
    return sid, dict(file=file, origin=origin, size=size, scale=scale, at=at,
                     space="stage" if at is None else "local")


def moved_head(piece, layout):
    # SwfScreen.add_robot_head uses the destination p1head and Vector2 (float32)
    # subtraction before adding the pixel delta to the source's double origin.
    def single(value):
        return struct.unpack("f", struct.pack("f", value))[0]
    target, = (n["stage_matrix"] for n in layout["nodes"] if n.get("name") == "p1head")
    at = list(map(single, target))
    delta = [single(at[i] - single(piece["at"][i])) for i in (4, 5)]
    return dict(piece, at=at, pixel_origin=[x+d*piece["scale"] for x, d in zip(piece["pixel_origin"], delta)])


def group_for(screen, node, bucket, key):
    if not node:
        return screen + ":removed"
    path = node["path"]
    if screen == "menu" and path.endswith("/howToPlay"):
        return "menu:original"
    if screen not in ("character", "score"):
        return screen
    # CharacterSelectUI.selectRobotIcon selects frame 3 for P1. The ordinary
    # unselected icons for the other seven robots are visible simultaneously.
    icon = re.search(r"/robotIcon(\d+)$", path)
    if icon:
        if bucket == "frame_sequences":
            return "character:r" + icon[1] if key == "3" else "character:unselected"
        if bucket == "frames" and key == "3":
            return "character:r" + icon[1]
        if bucket == "frames" and key == "4":
            return "character:p2"
        if bucket == "sequences" and node["frame"] == 3:
            return "character:r" + icon[1]
    if "/robotStage2" in path:
        return "character:p2"
    # ClothesPanel.onGetRobotHandler and UnlockTipScreen.selectRobotBtn use
    # the same numbered panel and robot subtree, including all clothing states.
    robot = re.search(r"/(?:Art_clothPanel|robotMc/robot)(\d+)(?:/|$)", path)
    if robot:
        return screen + ":r" + robot[1]
    if "/Art_unlockAnimas/" in path:
        return "score:burst"
    if "/UI_UNLOCK_TIP/" in path:
        return "score:tip"
    return screen


def check_layout(screen, layout, manifest):
    require(layout["screen"] == manifest["screen"] == screen and
            manifest["schema"] == "bombit5-original-screen-v2" and
            manifest["golden_sha256"] == layout["source"]["golden_sha256"], screen + " source")
    if "localization_sha256" in manifest:
        digest = hashlib.sha256((LAYOUTS / "localization.json").read_bytes()).hexdigest()
        require(digest == manifest["localization_sha256"], screen + " localization")
    nodes = {n["path"]: n for n in layout["nodes"]}
    require(len(nodes) == len(layout["nodes"]), screen + " duplicate nodes")
    require(set(layout["pieces"]) == manifest["pieces"].keys() <= nodes.keys(), screen + " pieces")
    for bucket, field in (("sequences", "art_frames"), ("frames", "widget_frames"),
                          ("frame_sequences", "frame_sequences"), ("states", "states")):
        table = manifest.get(bucket, {})
        expected = {p for p, n in nodes.items() if n.get(field)}
        extra = table.keys() - expected
        require(expected <= table.keys() and (not extra or bucket == "states" and
                extra <= layout["owner_edits"]["removed"].keys()), screen + " " + bucket)
        for path in expected:
            keys = nodes[path][field]
            if bucket == "states":
                keys = [v for v in keys.values() if type(v) is int] + keys.get("click_cycle", [])
            require(set(map(str, keys)) == table[path].keys(), f"{bucket} keys {path}")
            if bucket == "frame_sequences":
                for key, seq in table[path].items():
                    require(seq["capture"] == keys[key]["capture"] in layout["extra_timelines"] and
                            seq["frames"].keys() == set(map(str, keys[key]["art_frames"])), path)
    return nodes


class Collector:
    def __init__(self):
        self.index = dict(version=1, sprites={}, clips={}, sources={}, robots={}, masks={},
                          aliases={}, loads={})
        self.files = {}
        self.uses = defaultdict(set)

    def add(self, pack, piece, group, hit=False):
        sid, rec = registration(pack, piece)
        file = rec["file"]
        require(self.index["sprites"].setdefault(sid, rec) == rec, f"registration collision {file}")
        self.uses[sid].add(group)
        ids = self.index["sources"].setdefault(file, [])
        if sid not in ids:
            ids.append(sid)
        info = self.files.setdefault(file, dict(size=rec["size"], scale=rec["scale"]))
        require((info["size"], info["scale"]) == (rec["size"], rec["scale"]), file + " grid conflict")
        if hit:
            info["hit"] = True
        return sid

    def clip(self, locator, rows, **fields):
        # Hide node paths. Each table keeps its original key domain, including
        # repeated sprites, sparse timeline indices and zero. No playback rules.
        name = identity(locator)
        require(name not in self.index["clips"] and rows, f"clip collision or empty {locator}")
        self.index["clips"][name] = dict(total=len(rows), frames=rows, **fields)
        return name

    def screen(self, pack, screen):
        manifest = read(pack / screen / "manifest.json")
        layout = read(LAYOUTS / (screen + ".json"))
        nodes = check_layout(screen, layout, manifest)
        for bucket in ("pieces", "sequences", "frames", "states", "frame_sequences"):
            for path, table in manifest.get(bucket, {}).items():
                node = nodes.get(path, {})
                button = "action" in node and "stage_bounds" in node and node["kind"] != "text"
                widget = "widget_frames" in node
                if bucket == "pieces":
                    table = {str(table.get("index", layout["timeline"]["capture_index"])): table}
                streams = table if bucket == "frame_sequences" else {"": {"frames": table}}
                for state, stream in streams.items():
                    rows, order = {}, {}
                    for key, piece in sorted(stream["frames"].items(), key=lambda item: int(item[0])):
                        group = group_for(screen, node, bucket, state or key)
                        # Let a caller retain a rolling set of menu sheets. Key
                        # repeats reuse the page of the image's first occurrence.
                        if screen == "menu" and bucket == "sequences":
                            rank = order.setdefault(piece["file"], len(order))
                            if rank:
                                group = f"menu:motion:{identity(path)}:{(rank-1)//8}"
                        hit = button and (not widget or bucket == "frames" and key == str(node.get("frame", 1)))
                        rows[key] = dict(sprite=self.add(screen, piece, group, hit))
                        if "index" in piece:
                            rows[key]["index"] = piece["index"]
                    self.clip([screen, bucket, path, state], rows,
                              **({"capture": stream["capture"]} if state else {}))
        if screen == "menu":
            phone = read(pack / screen / "phone/phone.json")
            require(phone["frames"].keys() == {p for p,n in nodes.items() if n.get("name") == "howToPlay"},
                    "missing phone frames")
            for path, table in phone["frames"].items():
                require(nodes[path].get("action") and table.keys() == manifest["states"][path].keys(), path)
                self.clip([screen, "phone", path], {k: dict(sprite=self.add(screen, p, "menu:phone", True))
                                                   for k, p in table.items()})
            # Only exact members selected by the production packer can alias.
            for file, meta in phone_variants.select(manifest).items():
                sid, = self.index["sources"]["menu/" + file]
                alias = "menu/" + Path(file).with_suffix(".webp").name
                self.index["aliases"][alias] = dict(sprite=sid, fit="cover" if meta["background"] else "stage")
        if screen == "game_win":
            snow = manifest["effects"]["FallSnow"]
            require(len(snow["frames"]) == 6 and snow["bitmap_size"] == layout["effects"]["FallSnow"]["bitmap_size"], "FallSnow grid")
            # FallSnow.init draws each source at its own top left, at zoom 1.
            rows = {}
            for i, file in enumerate(snow["frames"]):
                piece = dict(file=file, scale=1.0, pixel_origin=[0, 0], pixel_size=snow["bitmap_size"])
                rows[str(i)] = dict(sprite=self.add(screen, piece, "game_win:snow"))
            self.clip(["game_win", "FallSnow"], rows)

    def preview(self, pack):
        # ControlsPreview._load reads the Candy Factory set from the game
        # pack. _draw_piece uses render_bounds relative to the capture anchor,
        # whereas the floor window is a crop in the original bitmap grid.
        table = read(pack / "game/sets/candy_factory/manifest.json")
        require(table["schema"] == "bombit5-original-set-v1" and table["set"] == "candy_factory"
                and len(table["tiles"]) == 48, "settings preview table")
        (path, floor), = table["pieces"].items()
        for locator, frames in ((["preview", "floor", path], {"0": floor}),
                                (["preview", "tiles"], table["tiles"])):
            rows = {}
            for key, piece in frames.items():
                bounds = piece["render_bounds"]
                require(piece["file"].startswith("sets/candy_factory/") and "at" in piece
                        and vector(bounds, 4), "invalid preview source " + key)
                rows[key] = dict(sprite=self.add("game", piece, "settings:preview"), bounds=bounds)
            self.clip(locator, rows)

    def tips(self):
        tips = read(LAYOUTS / "score_tip_art.json")
        layouts = {s: read(LAYOUTS / (s + ".json")) for s in ("score", "game_over", "game_win")}
        count = tips["robot_head"]["total_frames"]
        require(set(tips) == {"robot_head"} | set(map(str, range(count))), "tip robots")
        for robot in map(str, range(count)):
            tip = tips[robot]
            if robot != "0":
                require(tip["button"].keys() == {"3"} and tip["score_head"].keys() == {"win", "loss"},
                        "invalid tip keys " + robot)
            head = self.add("score", tip["head"], "score:r" + robot)
            self.clip(["tip", robot, "head"], {str(int(robot)+1): dict(sprite=head)})
            if robot == "0":
                continue
            # UnlockTipScreen._addPickedButton replaces the entire button only
            # if the child head is missing. The old preview is reference-only.
            for kind, group, hit in (("button", "fallback", True), ("preview", "reference", False)):
                frames = tip[kind] if kind == "button" else {robot: tip[kind]}
                self.clip(["tip", robot, kind], {k: dict(sprite=self.add("score", p, "score:"+group, hit))
                                                 for k, p in frames.items()})
            for screen in ("source", *layouts):
                rows = {}
                for phase in ("win", "loss"):
                    if screen in ("game_over", "game_win") and (screen == "game_over") != (phase == "win"):
                        continue
                    piece = tip["score_head"][phase]
                    if screen != "source":
                        piece = moved_head(piece, layouts[screen])
                    rows[phase] = dict(sprite=self.add("score", piece, "score:head" + robot))
                self.clip(["score_head", robot, screen], rows)

    def finish(self):
        loads = defaultdict(set)
        for sid, uses in self.uses.items():
            group = next(iter(uses)) if len(uses) == 1 else "shared:" + identity(sorted(uses))
            self.index["sprites"][sid]["group"] = group
            for use in uses:
                loads[use].add(group)
        self.index["loads"] = {k: sorted(v) for k, v in loads.items()}
        for ids in self.index["sources"].values():
            ids.sort()
        return self.index, self.files


def collect(pack):
    collector = Collector()
    for screen in SCREENS:
        collector.screen(pack, screen)
    collector.tips()
    collector.preview(pack)
    return collector.finish()


def batches(files):
    """Never let the encoder hold the full menu or more than one pack."""
    batch, used, owner = {}, 0, None
    for file in sorted(files, key=lambda f: (f.split("/")[0], files[f]["scale"], files[f]["group"], f)):
        info = files[file]
        cost = math.prod(info["size"]) * 4
        key = file.split("/")[0], info["scale"]
        if batch and (key != owner or used + cost > MAX_BYTES):
            yield batch
            batch, used = {}, 0
        owner = key
        used += cost
        batch[file] = info
    if batch:
        yield batch


def encode(godot, out, pack, batch, sprites, tiers):
    job = out / "job.json"
    job.write_text(atlas.canonical(dict(root=str(pack), files=batch, sprites=sprites, side=1024, tiers=tiers)))
    run = subprocess.run([godot, "--headless", "--path", str(ROOT), "--quit-after", "1",
                          "--log-file", str(out / "encode.log"), "-s",
                          "res://tools/art_pipeline/atlas_encode.gd", "--", str(job)],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if run.returncode or "ERROR:" in run.stdout or "Parse Error" in run.stdout:
        raise RuntimeError(f"encoder exited {run.returncode}: {run.stdout[-1500:]}")
    return read(out / "encoded.json")


def bake(pack, out, godot):
    pack = pack.resolve()
    index, files = collect(pack)
    sources, sprites = index["sources"], index["sprites"]
    for file, info in files.items():
        path = pack / file
        require(path.resolve() == path, f"linked input {file}")
        with path.open("rb") as stream:
            header = stream.read(24)
        require(header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR"
                and list(struct.unpack(">II", header[16:])) == info["size"], "wrong PNG size " + file)
        info["group"] = sprites[sources[file][0]]["group"]

    # Ask the same encoder for trim, source masks, registration and content
    # identity without allocating sheets. Then pack one representative globally.
    unique = {}
    for batch in batches(files):
        records = {sid: sprites[sid] for file in batch for sid in sources[file]}
        with tempfile.TemporaryDirectory(dir=out) as temp:
            result = encode(godot, Path(temp), pack, batch, records, [])
        index["masks"].update(result["masks"])
        for file in batch:
            lookup = result["lookup"][file]
            if lookup["tile"]:
                unique.setdefault(lookup["tile"], file)
            for sid in sources[file]:
                sprites[sid].update(lookup, transform=result["transforms"][sid])
        print("registered", next(iter(batch)), len(batch), "files", flush=True)

    tiers = [dict(t, side=1024, sheets={}, tiles={}) for t in TIERS]
    representatives = {file: files[file] for file in unique.values()}
    for batch in batches(representatives):
        # Bitmap sources (heads and confetti) stay native in both tiers.
        # Store.sprite compensates using trim.size / tile.size per axis.
        scale = next(iter(batch.values()))["scale"]
        targets = [dict(t, scale=min(t["scale"], scale)) for t in TIERS]
        with tempfile.TemporaryDirectory(dir=out) as temp:
            folder = Path(temp)
            result = encode(godot, folder, pack, batch, {}, targets)
            require(len(result["tiers"]) == len(tiers), "missing tier")
            for dest, src in zip(tiers, result["tiers"]):
                names = {}
                fmt = dest["format"]
                expected = 1024**2 * (4 if fmt == "rgba" else 1)
                require(src["format"] == fmt and src["side"] == 1024, "wrong encoding")
                for name, size in src["sheets"].items():
                    path = folder / name
                    require(path.stat().st_size == size == expected, "wrong sheet size " + name)
                    digest = hashlib.sha256(path.read_bytes()).hexdigest()
                    target = out / (digest + "." + fmt)
                    if not target.exists():
                        path.rename(target)
                    names[name] = target.name
                    dest["sheets"][target.name] = size
                for key, tile in src["tiles"].items():
                    require(key not in dest["tiles"] and tile["parts"], "tile conflict " + key)
                    for part in tile["parts"]:
                        part["sheet"] = names[part["sheet"]]
                    dest["tiles"][key] = tile
        print("packed", next(iter(batch)), len(batch), "tiles", flush=True)

    for tier in tiers:
        require(tier["tiles"].keys() == unique.keys(), "incomplete tier")
        groups = defaultdict(set)
        for rec in sprites.values():
            sheets = groups[rec["group"]]
            if rec["tile"]:
                sheets.update(p["sheet"] for p in tier["tiles"][rec["tile"]]["parts"])
        tier["groups"] = {key: sorted(names) for key, names in groups.items()}
        print(tier["format"], len(tier["sheets"]), "sheets")
    index["tiers"] = tiers
    (out / "index.json").write_text(atlas.canonical(index))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack", type=Path, default=ROOT / "original")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    args = parser.parse_args()
    pack = args.pack.resolve()
    out = args.out.resolve()
    if ROOT / ".scratch" not in out.parents or pack == out or pack in out.parents or out.exists():
        parser.error("use a new directory below .scratch outside the source pack")
    out.mkdir(mode=0o700, parents=True)
    bake(pack / "screens", out, args.godot)


if __name__ == "__main__":
    main()
