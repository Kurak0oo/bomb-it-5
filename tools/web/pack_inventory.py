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
        if name == "modes":
            # The mode's manifest is data. Flag and progress art is Green Zone's; the coin
            # table is Pac-Man's. Arcade and Kill fetch neither.
            art = images(root, data)
            green_zone = images(root, {"flag": data.get("flag", {}), "progress": data.get("progress", {})})
            pac_man = images(root, {"items": data.get("items", {})})
            if green_zone & pac_man or green_zone | pac_man != art:
                raise ValueError("modes manifest art is not partitioned by flag/progress/items")
            groups[name] = {path}
            groups["modes_green_zone_art"] = green_zone
            groups["modes_pac_man_art"] = pac_man
            continue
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
    robot_art = {}
    # Partition by the actual keys, including -1 for absent clothing layers.
    # A small index lets GameActors.resolve_look_key choose each clip before download.
    for cls, clip in robots.items():
        looks = clip.pop("looks")
        robot_art.setdefault(int(cls.split("_")[1].lstrip("r")), set()).update(images(game, looks))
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
    # Robot-only art shared between one robot's outfits moves out of actors into
    # actors_r<N>: a round mounts the packs of its seated robots only. Art used by
    # several robots, or by no robot, stays in actors.
    owner_of = {}
    for robot, paths in robot_art.items():
        for path in paths:
            owner_of.setdefault(path, set()).add(robot)
    for path in sorted(groups["actors"]):
        owners = owner_of.get(path)
        if owners and len(owners) == 1:
            groups["actors"].discard(path)
            groups.setdefault("actors_r%d" % next(iter(owners)), set()).add(path)
    assert "actors_r6" not in groups and "actors_r7" not in groups
    # Frames shared between several robots are tiny; keep them out of the effect art so an
    # uncovered robot's round does not fetch 25 MB of covered effects for 14 pictures.
    shared_robot = {p for p in groups["actors"] if len(owner_of.get(p, ())) > 1}
    assert len(shared_robot) == 14, len(shared_robot)
    groups["actors"] -= shared_robot
    groups["actors_shared_art"] = shared_robot
    # Split the gameplay packs into data (JSON) and art (PNG/WebP). Robot-only art
    # packs are art already; look tables and the actors index are data. Packs that
    # only show outside the sheets' coverage (loading map, pause, menus, arenas) stay whole.
    for name in list(groups):
        if name in ("game", "items", "cartoons", "actors") or name.startswith("look_") or name.startswith("actors_r"):
            files = groups[name]
            data = {p for p in files if p.suffix not in (".png", ".webp")}
            art = files - data
            if name.startswith("actors_r"):
                assert not data and art, name
                groups[name + "_art"] = art
                del groups[name]
            else:
                groups[name] = data
                assert data, name
                if art: groups[name + "_art"] = art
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
