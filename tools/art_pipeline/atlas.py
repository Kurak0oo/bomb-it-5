"""Bake Cinema and the standalone round into renderer-independent atlas data."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ROBOTS = (0, 1, 6, 3)  # game.gd DEFAULT_ROBOTS


def canonical(value):
    return json.dumps(value, separators=(",", ":"), sort_keys=True, allow_nan=False)


def relative(parent, child):
    """parent^-1 * child, with basis columns followed by translation."""
    a, b, c, d, x, y = parent
    det = a * d - b * c

    def local(u, v):
        return [(d * u - c * v) / det, (a * v - b * u) / det]

    return local(*child[:2]) + local(*child[2:4]) + local(child[4] - x, child[5] - y)


def collect(game):
    actors = json.loads((game / "actors/actors.json").read_bytes())
    manifest = json.loads((game / "manifest.json").read_bytes())
    layout = json.loads((ROOT / "scenes/swf/game.json").read_bytes())
    hits = {n["path"] for n in layout["nodes"] if n.get("action") and n.get("kind") != "text"}
    sprites, sources, clips, robots, files = {}, {}, {}, {}, {}
    index = dict(version=1, sprites=sprites, sources=sources, clips=clips, robots=robots,
                 bounds=actors["weapons"]["bounds"], hand2=actors["effects"]["hand2"])

    def sprite(piece, group, hit=False):
        file = piece["file"]
        scale = piece["scale"]
        x, y = piece["pixel_origin"]
        at = piece.get("at")
        if group != "game" and not at:
            raise ValueError(f"{file} missing actor registration")
        registration = [file, x, y, scale, at]
        sid = hashlib.sha256(canonical(registration).encode()).hexdigest()[:24]
        record = dict(file=file, group=group, space="local" if at else "stage",
                      at=at, origin=[x, y], size=piece["pixel_size"], scale=scale)
        if sprites.setdefault(sid, record) != record:
            raise ValueError(f"ambiguous sprite {sid}")
        ids = sources.setdefault(file, [])
        if sid not in ids:
            ids.append(sid)
        info = files.setdefault(file, dict(group=group, scale=scale, size=piece["pixel_size"]))
        if hit:
            info["hit"] = True
        return sid

    def clip(name, frames, group="shared", total=None, **metadata):
        rows = {}
        for key, piece in frames.items():
            row = {}
            rows[key] = row
            if not piece:
                continue
            row["sprite"] = sprite(piece, group)
            if "loops" in piece:
                row["attachments"] = [
                    dict(clip="loop_art:" + loop["art"], transform=relative(piece["at"], loop["at"]))
                    for loop in piece["loops"]]
            if "times_at" in piece:
                row["counter"] = relative(piece["times_at"], piece["at"])
            if "frames" in piece:
                # Preserve nested frame identities without carrying display paths.
                row["tracks"] = {track(k): v for k, v in piece["frames"].items()}
        clips[name] = dict(total=len(rows) if total is None else total, frames=rows, **metadata)

    for robot in ROBOTS:
        group = f"r{robot}"
        for name, data in actors["robots"].items():
            if not name.startswith(f"_{group}_"):
                continue
            default = "%d|%d" % (0 if data["body"] else -1, 0 if data["hat"] else -1)
            frames = data["looks"][default]
            first = next(iter(data["looks"].values())).get("1", {})
            at = first.get("at", actors["at"])
            # RobotView.setRobotMc stops bodyMc before hatMc. Keep the entire key
            # domain for clamping, even when a different look's art isn't installed.
            robots[name] = {key: data[key] for key in ("body", "hat", "body_frames", "hat_frames")}
            robots[name].update(keys=list(data["looks"]), looks={default: name},
                                hand=relative(at, data.get("hand", at))[4:])
            clip(name, frames, group, data["frames"], labels=data.get("labels", {}),
                 next=data.get("next", {}))

    weapons = actors["weapons"]
    for bucket in ("played", "still", "loop_art"):
        for name, frames in actors[bucket].items():
            clip(f"{bucket}:{name}", frames)
    for name, data in actors["loops"].items():
        clip("loops:" + name, data["frames"], periods=data["periods"])
    for prefix, table in (("nested", actors["nested"]), ("weapons:aged", weapons["aged"])):
        for name, roots in table.items():
            for root, frames in roots.items():
                clip(f"{prefix}:{name}:{root}", frames)
    for bucket in ("held", "play"):
        for name, data in weapons[bucket].items():
            clip(f"weapons:{bucket}:{name}", data["images"], total=data["frames"])
    for name, frames in weapons["played"].items():
        clip("weapons:played:" + name, frames)
    for bucket in ("times", "digits"):
        clip("weapons:" + bucket, weapons[bucket])
    for name, data in actors["effects"]["clips"].items():
        clip("effects:" + name, data["images"], total=data["frames"])

    # Screen paths stay in the adapter. Its file + registration lookup also
    # covers imported panels and the stage-space pieces with no recorded at.
    for bucket in ("pieces", "frames", "states", "sequences", "frame_sequences"):
        for key, entry in manifest[bucket].items():
            for piece in pieces(entry):
                sprite(piece, "game", key in hits)
    for bucket in ("tiles", "features"):
        clip("game:" + bucket, manifest[bucket], "game")

    # PixelClip.playArr indexes the bitmap array from zero. Keep duplicate
    # entries and the recorded wrap point independent of sprite deduplication.
    items = json.loads((game / "items/items.json").read_bytes())
    for kind, data in items["items"].items():
        frames = {str(i): piece for i, piece in enumerate(data["bitmaps"])}
        clip("items:" + kind, frames, cycle=data["cycle"])

    # GameEndCartoon.setCartoon selects one MovieClip. Keep all its numbered
    # frames, including ones skipped by the tween, in a separately loadable group.
    cartoons = json.loads((game / "cartoons/cartoons.json").read_bytes())
    for name, data in cartoons["cartoons"].items():
        group = "cartoons:" + name
        clip(group, data["frames"], group, data["total_frames"])
    return index, files


def pieces(value):
    if isinstance(value, dict) and "file" in value:
        yield value
    elif isinstance(value, (dict, list)):
        for child in value.values() if isinstance(value, dict) else value:
            yield from pieces(child)


def track(path):
    if path == "/":
        return "root"
    return ".".join("flame" if k == "fire_Play" else str(int(k[1:]))
                    for k in path[1:].split("/"))


def bake(args, out):
    index, files = collect(args.pack / "screens/game")
    out.mkdir(parents=True, exist_ok=True)
    job = out / "job.json"
    job.write_text(canonical(dict(root=str(args.pack / "screens/game"), files=files,
                                  sprites=index["sprites"], side=args.side, tiers=args.tier)))
    subprocess.run([args.godot, "--headless", "--path", str(ROOT), "--quit-after", "1",
                    "--log-file", str(out / "encode.log"), "-s",
                    "res://tools/art_pipeline/atlas_encode.gd", "--", str(job)], check=True)
    result = out / "encoded.json"
    encoded = json.loads(result.read_bytes())
    for path in (job, result, out / "encode.log"):
        path.unlink()
    lookup = encoded.pop("lookup")
    index.update(encoded)
    transforms = index.pop("transforms")
    for sid, record in index["sprites"].items():
        record.update(lookup[record["file"]], transform=transforms[sid])
    for tier in index["tiers"]:
        groups = {}
        for record in index["sprites"].values():
            sheets = groups.setdefault(record["group"], set())
            if record["tile"]:
                sheets.update(part["sheet"] for part in tier["tiles"][record["tile"]]["parts"])
        tier["groups"] = {k: sorted(v) for k, v in groups.items()}
    (out / "index.json").write_text(canonical(index))
    return index


def tier(value):
    scale, fmt = value.split(":")
    if fmt not in ("astc", "webp", "rgba") or not math.isfinite(float(scale)) or float(scale) <= 0:
        raise ValueError(value)
    return dict(scale=float(scale), format=fmt)


def hashes(folder):
    return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(folder.iterdir())}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack", type=Path, default=ROOT / "original")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tier", action="append", type=tier, metavar="SCALE:astc|webp|rgba")
    parser.add_argument("--side", type=int, default=1024)
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    parser.add_argument("--repeat", action="store_true", help="compare a second full bake")
    parser.add_argument("--summary", type=Path)
    args = parser.parse_args()
    args.pack = args.pack.resolve()
    out = args.out.resolve()
    if ROOT / ".scratch" not in out.parents or (out.exists() and any(out.iterdir())):
        parser.error("--out must be an empty or new directory below .scratch/")
    if args.side < 16 or args.side & (args.side - 1):
        parser.error("--side must be a power of two >= 16")
    args.tier = args.tier or [tier("2.25:astc")]
    index = bake(args, out)
    digest = hashes(out)
    if args.repeat:
        with tempfile.TemporaryDirectory(dir=out.parent) as other:
            bake(args, Path(other))
            if hashes(Path(other)) != digest:
                raise RuntimeError("repeat bake differed")
            print("Identical files:", len(digest))
    if args.summary:
        summary = dict(sha256=digest, identical_repeat=args.repeat, side=args.side,
                       clips=len(index["clips"]), sprites=len(index["sprites"]),
                       sources=len(index["sources"]), masks=len(index["masks"]),
                       empty={k: v["file"] for k, v in index["sprites"].items() if not v["tile"]},
                       tiers=[dict(scale=t["scale"], format=t["format"], tiles=len(t["tiles"]),
                                   groups={g: len(s) for g, s in t["groups"].items()},
                                   sheets=len(t["sheets"]), bytes=sum(t["sheets"].values()))
                              for t in index["tiers"]])
        args.summary.write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
    main()
