"""Build the LAN packs from an external raw art tree. Run from the project root."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


def pngs(value):
    if isinstance(value, str) and value.endswith(".png"):
        yield value
    elif isinstance(value, (list, dict)):
        for child in value.values() if isinstance(value, dict) else value:
            yield from pngs(child)


def read(path):
    return json.loads(path.read_bytes())


def inventory(source, work):
    screens = source / "screens"
    game = screens / "game"
    groups = {}
    generated = {}

    def images(root, data):
        return {root / name for name in pngs(data)}

    def table(name, data):
        path = work / ("index.json" if name == "actors" else name + ".json")
        path.write_text(json.dumps(data, separators=(",", ":")))
        generated[path] = "screens/game/actors/" + path.name
        groups[name].add(path)

    fonts = source / "fonts/fonts.json"
    groups["common"] = {fonts, *(source / "audio").glob("*.mp3")}
    for family in read(fonts).values():
        groups["common"].update(fonts.parent / f for f in family)
    for path in sorted(screens.rglob("manifest.json")):
        name = path.parent.name
        root = game if game in path.parents else path.parent
        data = read(path)
        if name == "character":
            # Frame 3 plays only after CharacterSelectUI.selectRobotIcon.
            for key, frames in list(data["frame_sequences"].items()):
                icon = key.split("/")[-1]
                if icon.startswith("robotIcon") and icon != "robotIcon0":
                    groups[icon] = images(root, frames.pop("3"))
        groups[name] = {path} | images(root, data)
    phone = screens / "menu/phone/phone.json"
    groups["menu"] |= {phone} | images(phone.parent.parent, read(phone))
    groups["score"] |= images(screens / "score", read(Path("scenes/swf/score_tip_art.json")))
    for name in ("items", "cartoons"):
        path = game / name / (name + ".json")
        groups[name] = {path} | images(game, read(path))

    art = read(game / "actors/actors.json")
    robots = art.pop("robots")
    groups["actors"] = images(game, art)
    parts = {}
    # Partition by the actual keys, including -1 for absent clothing layers.
    # A small index lets GameActors.resolve_look_key choose each clip before download.
    for cls, clip in robots.items():
        looks = clip.pop("looks")
        clip["looks"] = dict.fromkeys(looks, {})
        for key, frames in looks.items():
            name = "look_" + cls.split("_")[1] + "_" + key.replace("|", "_")
            parts.setdefault(name, {})[cls] = {key: frames}
    for name, data in parts.items():
        groups[name] = images(game, data)
        table(name, data)
    table("actors", dict(art, robots=robots))

    # A raw path has exactly one owner. Hoist shared frames to the earliest dependency.
    counts = Counter(f for files in groups.values() for f in files)
    for name, files in groups.items():
        shared = {f for f in files if counts[f] > 1}
        files -= shared
        groups["actors" if name.startswith("look_") or name == "actors" else "common"].update(shared)
    result = {}
    for name, files in groups.items():
        entries = {}
        for path in sorted(files):
            rel = generated[path] if path in generated else path.resolve().relative_to(source).as_posix()
            entries["res://original/" + rel] = str(path)
        result[name] = entries
    return result


def build(source, out, godot, log):
    source = source.resolve()
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        groups = inventory(source, work)
        plan = work / "plan.json"
        plan.write_text(json.dumps(groups))
        subprocess.run([godot, "--headless", "--log-file", log, "--path", ".",
                        "--script", "res://tools/web/build_packs.gd", "--", plan, out], check=True)
        manifest = {}
        for name, entries in sorted(groups.items()):
            path = out / (name + ".pck")
            names = sorted(entries)
            manifest[name] = dict(name=path.name, bytes=path.stat().st_size,
                                  sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                                  contents=hashlib.sha256("\n".join(names).encode()).hexdigest(),
                                  files=names)
            print(path.name, path.stat().st_size, "bytes")
        (out / "manifest.json").write_text(json.dumps(manifest, indent=1))
        print("Packs total", sum(m["bytes"] for m in manifest.values()), "bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--godot", required=True)
    parser.add_argument("--log", required=True)
    build(**vars(parser.parse_args()))
