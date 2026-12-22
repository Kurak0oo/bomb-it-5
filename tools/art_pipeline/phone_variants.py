"""Bake just the animated phone menu from an external art tree and web pack index.

Run from the project root. Give the output directory to WEB_PACK_ROOT for tests.
Original paths and all non-menu resources are read only.
"""
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
MENU = "res://original/screens/menu/"
BACKGROUND = "/root1/__mainMc/GameMc/@0/@0/bg/mc/"
SEQUENCES = {BACKGROUND + "@1": 65, BACKGROUND + "@3": 65,
             "/root1/__mainMc/GameMc/@0/@0/mm": 112}


def select(manifest):
    """Each PNG must have one registration grid and no users outside the three tracks."""
    selected = {}
    other = dict(manifest)
    other["sequences"] = dict(manifest["sequences"])
    for path, count in SEQUENCES.items():
        files = {}
        for piece in other["sequences"].pop(path).values():
            name = piece["file"]
            if Path(name).name != name or not name.endswith(".png"):
                raise ValueError(name)
            grid = {k: piece[k] for k in ("pixel_origin", "pixel_size", "scale")}
            if files.setdefault(name, grid) != grid or name in selected:
                raise ValueError(f"Ambiguous registration for {name}")
        if len(files) != count:
            raise ValueError(f"{path} has {len(files)} images, expected {count}")
        for name, grid in files.items():
            selected[name] = dict(grid, background=path.startswith(BACKGROUND))
    untouched = json.dumps(other)
    if any(json.dumps(name) in untouched for name in selected):
        raise ValueError("Frame also used outside the phone sequences")
    return selected


def build(source, index, out, godot, log):
    source, out = source.resolve(), out.resolve()
    scratch = (ROOT / ".scratch").resolve()
    if scratch not in out.parents or source in out.parents or source == out:
        raise ValueError("Write variants only under .scratch, outside the original tree")
    out.mkdir(parents=True, exist_ok=True)
    menu = source / "screens/menu"
    manifest = json.loads((menu / "manifest.json").read_bytes())
    selected = select(manifest)
    request = out / "frames.json"
    request.write_text(json.dumps(selected))
    cmd = [godot, "--headless", "--path", ".", "--log-file", log,
           "--script", "res://tools/web/build_packs.gd", "--"]
    subprocess.run(cmd + ["--phone", request, menu, out], check=True)
    scales = json.loads((out / "scales.json").read_bytes())
    manifest["phone_sequences"] = {}
    for path in SEQUENCES:
        manifest["phone_sequences"][path] = scales["cover" if path.startswith(BACKGROUND) else "stage"]
        for piece in manifest["sequences"][path].values():
            piece["file"] = Path(piece["file"]).with_suffix(".webp").name
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + "\n")

    # Reuse the inventory's ownership and ordering, including common files shared
    # with other screens. Only menu.pck changes. common and settings support local runs.
    inventory = json.loads(index.read_bytes())
    plan = {}
    for group in ("common", "menu", "settings"):
        entries = {}
        for key in inventory[group]["files"]:
            original = source / key.removeprefix("res://original/")
            name = key.removeprefix(MENU)
            if name in selected:
                key = MENU + Path(name).with_suffix(".webp").name
                original = out / Path(key).name
            elif name == "manifest.json":
                original = out / name
            entries[key] = str(original)
        plan[group] = entries
    if sum(k.endswith(".webp") for k in plan["menu"]) != len(selected):
        raise ValueError("Menu inventory does not match source")
    request = out / "plan.json"
    request.write_text(json.dumps(plan))
    subprocess.run(cmd + [request, out], check=True)
    print(len(selected), "images,", (out / "menu.pck").stat().st_size, "menu pack bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("index", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--godot", required=True)
    parser.add_argument("--log", required=True, type=Path)
    build(**vars(parser.parse_args()))
