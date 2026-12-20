"""Build the LAN game without touching the working project's imports or presets."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".artifacts/web"
CACHE = ROOT / ".artifacts/godot-templates"
GODOT = os.environ.get("GODOT", "/Applications/Godot.app/Contents/MacOS/Godot")
URL = "https://downloads.godotengine.org/?version=4.5&flavor=stable&slug=export_templates.tpz&platform=templates"
# Godot_v4.5-stable_export_templates.tpz in the official SHA512-SUMS.txt
# https://github.com/godotengine/godot-builds/releases/download/4.5-stable/SHA512-SUMS.txt
SHA512 = ("1643140ac56ba8e6d18be34eb27788ec6a216e4a3f45dbcc3e01caf2b28ae9c8"
          "229832061e30200e296a1be46cec61e2b54c6d9df190b921ea1d0ad5f3f25ed1")
NAMES = ["web_nothreads_release.zip", "web_nothreads_debug.zip"]


def local(path):
    path = path.resolve()
    if ROOT not in path.parents or path.relative_to(ROOT).parts[0] in ("original", ".git"):
        raise ValueError(f"Choose a build directory inside the checkout: {path}")
    return path


def templates(cache):
    installed = Path.home() / "Library/Application Support/Godot/export_templates/4.5.stable"
    for folder in (installed, cache):
        if all((folder / name).is_file() for name in NAMES):
            return folder
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / "archive.tpz"
    if not archive.exists():
        print("Downloading Godot 4.5 export templates (1.36 GB)", flush=True)
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            target = Path(tmp) / archive.name
            subprocess.run(["curl", "-fsSL", "--retry", "3", URL, "-o", target], check=True)
            target.replace(archive)
    digest = hashlib.sha512()
    with archive.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != SHA512:
        raise ValueError(f"Invalid SHA-512, remove {archive} before retrying")
    print("Verified Godot 4.5 SHA-512", digest.hexdigest())
    with zipfile.ZipFile(archive) as bundle, tempfile.TemporaryDirectory(dir=cache) as tmp:
        for name in NAMES:
            Path(bundle.extract("templates/" + name, tmp)).replace(cache / name)
    archive.unlink()
    return cache


def build(out=OUT, cache=CACHE, original=ROOT / "original"):
    out = local(out)
    folder = templates(local(cache))
    release, debug = [json.dumps(str(folder / n), ensure_ascii=False) for n in NAMES]
    with tempfile.TemporaryDirectory(dir=ROOT, prefix=".lan-") as tmp:
        work = Path(tmp)
        project = work / "project"
        project.mkdir()
        for name in ("project.godot", "icon.svg"):
            shutil.copy(ROOT / name, project)
        for name in ("scripts", "scenes", "assets"):
            shutil.copytree(ROOT / name, project / name,
                            ignore=shutil.ignore_patterns("*.translation", "*.import", "original"))
        csv = "assets/maps/cinema-stage1.csv"
        (project / (csv + ".import")).write_text('[remap]\n\nimporter="keep"\n')
        shutil.copy(Path(__file__).with_name("shell.html"), project)
        (project / "export_presets.cfg").write_text(f'''[preset.0]
name="LAN"
platform="Web"
runnable=true
export_filter="all_resources"
include_filter="*.json,{csv}"
exclude_filter="original/*"

[preset.0.options]
custom_template/release={release}
custom_template/debug={debug}
variant/thread_support=false
html/custom_html_shell="res://shell.html"
html/canvas_resize_policy=2
''')
        # Self-contained editor state, including on Macs with a read-only user Library.
        source = Path(shutil.which(GODOT) or GODOT).resolve()
        if len(source.parents) > 2 and source.parents[2].suffix == ".app":
            # The signed macOS executable needs its bundle and Info.plist.
            bundle = source.parents[2]
            shutil.copytree(bundle, work / bundle.name, symlinks=True)
            engine = work / source.relative_to(bundle.parent)
        else:
            engine = work / "godot"
            shutil.copy(source, engine)
        (work / "_sc_").touch()
        cmd = [engine, "--headless", "--log-file", work / "godot.log", "--path", project]
        version = subprocess.check_output(cmd + ["--version"], text=True)
        if not version.startswith("4.5.stable"):
            raise ValueError(f"Expected Godot 4.5.stable, got {version}")
        subprocess.run(cmd + ["--import"], check=True)
        dist = work / "web"
        dist.mkdir()
        subprocess.run(cmd + ["--export-release", "LAN", dist / "index.html"], check=True)
        for ext in ("html", "wasm", "js", "pck"):
            if not (dist / ("index." + ext)).stat().st_size:
                raise ValueError(f"Empty {ext} export")
        pck = (dist / "index.pck").read_bytes()
        for asset in [project / csv, project / "assets/maps/layouts.json",
                      *(project / "scenes/swf").glob("*.json")]:
            if asset.read_bytes() not in pck:
                raise ValueError(f"Missing raw data: {asset}")
        subprocess.run(["python3", ROOT / "tools/web/pack_inventory.py", original,
                        dist / "packs", "--godot", engine, "--log", work / "godot.log"],
                       cwd=ROOT, check=True)
        out.mkdir(parents=True, exist_ok=True)
        packs = out / "packs"
        if packs.is_symlink():
            raise ValueError("packs must be a local directory")
        packs.mkdir(exist_ok=True)
        for file in (dist / "packs").iterdir():
            file.replace(packs / file.name)
        for file in sorted(dist.glob("index.*")):
            print(file.name, file.stat().st_size, "bytes")
            file.replace(out / file.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--templates-cache", type=Path, default=CACHE)
    parser.add_argument("--out", type=Path, default=OUT)
    parser.add_argument("--original", type=Path, default=ROOT / "original")
    args = parser.parse_args()
    build(args.out, args.templates_cache, args.original)
