"""Certify alpha-only menu samples against a specific source and screen bake.

Run from the repository root with the directory containing index.json. Writes
only a recipe. A new bake requires a new source audit and runtime allow-list.
"""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image

if __package__:
    from .atlas import canonical
    from .phone_variants import select
else:
    from atlas import canonical
    from phone_variants import select

LAYOUT = "4f61c0908f279fed42a2099b4d8be29a924d2f6c04826051f1f8fca25b8f884c"
# Same nodes and timing. Only two owner_edits explanations differ.
LAYOUT_NOTES = "63ea03219a525d2813fd4d2e00837be596d9c61913245899852794daaee3b1ce"
MANIFEST = "b7a9e2b2472ff94f2b402147ff249f67c8119409a25ac118433cdf8fef6582fd"
INDEX = "60921ba3b223aba389380488c7e39fc398d6cbfd24e848e9c7412e94c5fb2f35"
SOURCES = "329a432a7826e3d8563d2f2d4093d3b03a3f8b3c0505ba1a5b870a156d1cc82f"
# MainMenuUI.initView starts bg.stars and bg.mc. Buttons and mm are independent.
LEAVES = {"mc/@1": "Normal", "mc/@3": "Normal",
          "stars/@1": "HardLight", "stars/@25": "Normal"}


def require(ok, where):
    if not ok:
        raise ValueError(where)


def pinned(path, digest, *alternates):
    data = path.read_bytes()
    require(hashlib.sha256(data).hexdigest() in (digest, *alternates), f"changed {path.name}")
    return json.loads(data)


def short_id(value):
    return hashlib.sha256(canonical(value).encode()).hexdigest()[:24]


def validate_chain(path, nodes, manifest, blend):
    leaf = path
    while path:
        node = nodes[path]
        own = path == leaf
        require(node["role"] == ("sequence" if own else "group")
                and node["blend_mode"] == (blend if own else "Normal")
                and node["effective_visible"] and not node["filters"]
                and (own or node["alpha"] == 1)
                and not node.keys() & {"action", "moved_by", "parent_frame", "timeline_of",
                                      "art_index", "mask", "clip_mask", "button_state",
                                      "initially_hidden", "follow_parent"}
                and all(path not in manifest.get(k, {}) for k in
                        ("states", "frames", "frame_sequences", "pieces")), path)
        for key, state in node.get("track", []):
            # Ancestor clips advance their own frame number, never their pose.
            require(state and len(state) == 10 and state[:6] == node["stage_matrix"]
                    and state[6] == 1 and state[8] == node["character_id"]
                    and (state[7] == node["frame"] and 0 <= state[9] <= 1
                         if own else state[9] == 1), (path, key))
        path = node["parent"]


def validate(layout, manifest, index):
    nodes = {n["path"]: n for n in layout["nodes"]}
    seq = manifest["sequences"]
    targets = {layout["screen_root"] + "/bg/" + k: v for k, v in LEAVES.items()}
    require(len(nodes) == len(layout["nodes"]) and len(seq) == 8
            and {p for p, n in nodes.items() if n["role"] == "sequence"} == seq.keys()
            and targets.keys() <= seq.keys(), "sequence membership")
    tier = index["tiers"][1]
    require((tier["format"], tier["scale"], tier["side"]) == ("astc", 2.25, 1024), "tier")
    phone = select(manifest)
    tracks, files, aliases = {}, {}, {}
    for path, rows in seq.items():
        node = nodes[path]
        cid = short_id(["menu", "sequences", path, ""])
        clip = index["clips"][cid]
        keys = node["art_frames"]
        require(keys == sorted(set(keys)) == list(map(int, rows)) and keys[0] == 0
                and clip["frames"].keys() == rows.keys() and clip["total"] == len(rows), path)
        tracks[path] = {"clip": cid}
        for key, row in rows.items():
            name = row["file"]
            file = "menu/" + name
            sid = short_id([file, *row["pixel_origin"], row["scale"], None])
            src = index["sprites"][sid]
            require(row.keys() == {"file", "pixel_origin", "pixel_size", "scale", "render_bounds"}
                    and clip["frames"][key] == {"sprite": sid}
                    and index["sources"][file] == [sid] and src["file"] == file
                    and src["at"] is None and src["space"] == "stage"
                    and src["origin"] == row["pixel_origin"] and src["size"] == row["pixel_size"]
                    and row["scale"] == src["scale"] == 3 and file not in index["masks"]
                    and files.setdefault(name, sid) == sid, (path, key))
            if name in phone:
                fit = "cover" if phone[name]["background"] else "stage"
                aliases[file[:-4] + ".webp"] = dict(sprite=sid, fit=fit)
                tracks[path]["fit"] = fit
        if path not in targets:
            continue
        validate_chain(path, nodes, manifest, targets[path])
        track = node["track"]
        require([k for k, _ in track] == keys and node["baked"]
                and not any(p.startswith(path + "/") for p in nodes)
                and len({canonical(dict(row, file="")) for row in rows.values()}) == 1, path)
        peak, state = max(track, key=lambda item: item[1][9])
        require(state[9] > 0, path)
        tracks[path].update(peak=peak, alpha=state[9], blend=targets[path])
    require(aliases == index["aliases"], "phone identities")
    return tracks, files


def pixels(path, sprite):
    with Image.open(path) as image:
        require(list(image.size) == sprite["size"], path.name)
        data = np.array(image.convert("RGBA"))
        box = image.convert("RGBA").getchannel("A").getbbox()
    # Godot 4.5 Image.premultiply_alpha. Check against the real encoder's tile ID.
    for c in range(3):
        data[:, :, c] = (data[:, :, c].astype(np.uint16) * data[:, :, 3] + 255) >> 8
    if box:
        x, y, end_x, end_y = box
        x, y = max(0, x-1), max(0, y-1)
        used = data[y:end_y+1, x:end_x+1]
        h, w = used.shape[:2]
        digest = hashlib.sha256(used.tobytes()).hexdigest()[:24]
        require(sprite["trim"] == [x, y, w, h] and sprite["tile"] == f"{w}x{h}@3.0-{digest}", path.name)
    else:
        require(sprite["tile"] == "" and not data.any(), path.name)
    return data


def residual(peak, sample, ratio):
    table = np.rint(np.arange(256) * ratio).astype(np.int16)
    error = np.abs(table[peak] - sample)
    require(error.max() <= 2, f"source residual {error.max()}")
    return error.max(axis=(0, 1)).tolist(), int(error.sum())


def generate(folder, pack, layout_path):
    layout = pinned(layout_path, LAYOUT, LAYOUT_NOTES)
    manifest = pinned(pack / "manifest.json", MANIFEST)
    index = pinned(folder / "index.json", INDEX)
    tracks, files = validate(layout, manifest, index)
    digest = hashlib.sha256()
    for name in sorted(files):
        digest.update(hashlib.sha256((pack / name).read_bytes()).digest())
    require(digest.hexdigest() == SOURCES, "changed source PNGs")
    proof = {}
    for node in layout["nodes"]:
        path = node["path"]
        spec = tracks.get(path, {})
        if "peak" not in spec:
            continue
        rows = manifest["sequences"][path]
        peak_name = rows[str(spec["peak"])]["file"]
        peak = pixels(pack / peak_name, index["sprites"][files[peak_name]])
        seen, errors = {}, []
        for key, state in node["track"]:
            name = rows[str(key)]["file"]
            alpha = state[9]
            if name in seen:
                require(seen[name] == alpha, (path, key))
                continue
            seen[name] = alpha
            src = index["sprites"][files[name]]
            require((src["tile"] == "") == (alpha == 0), (path, key, "blank"))
            err, total = residual(peak, pixels(pack / name, src), alpha / spec["alpha"])
            errors.append(dict(key=key, maximum=err, absolute=total))
        proof[path] = dict(texels=len(errors)*peak.shape[0]*peak.shape[1], errors=errors)
    return canonical(dict(version=1, index=INDEX, manifest=MANIFEST, layout=LAYOUT,
                          sources=SOURCES, tracks=tracks)) + "\n", proof


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--pack", type=Path, default=Path("original/screens/menu"))
    args = parser.parse_args()
    recipe, proof = generate(args.folder, args.pack, Path("scenes/swf/menu.json"))
    args.out.write_text(recipe)
    print(canonical(proof))
