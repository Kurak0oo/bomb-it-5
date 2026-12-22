"""Serve the exported game on a trusted LAN."""
import argparse
from collections import OrderedDict
import gzip
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
from urllib.parse import unquote

sys.dont_write_bytecode = True
from export import OUT, build, local


def encoding(header, compressible):
    weights = {}
    for item in header.lower().split(","):
        name, sep, param = item.partition(";")
        match = re.fullmatch(r"q=(0(?:\.\d{0,3})?|1(?:\.0{0,3})?)", param.strip())
        weights[name.strip()] = float(match[1]) if match else int(not sep)
    quality = weights.get("gzip", weights.get("*", 0))
    identity = weights.get("identity")
    if compressible and quality and (identity is None or quality >= identity):
        return "gzip"
    if weights.get("identity", weights.get("*", 1)):
        return "identity"
    return None


# Serialize misses so simultaneous requests for the same build share one result.
_cache = OrderedDict()
_lock = threading.Lock()
_CACHE_BYTES = 32 * 1024 * 1024


def compressed(stream, tag):
    with _lock:
        if tag in _cache:
            _cache.move_to_end(tag)
            return _cache[tag]
        data = gzip.compress(stream.read(), compresslevel=4, mtime=0)
        if len(data) <= _CACHE_BYTES:
            while sum(map(len, _cache.values())) + len(data) > _CACHE_BYTES:
                _cache.popitem(last=False)
            _cache[tag] = data
        return data


class Handler(BaseHTTPRequestHandler):
    types = {".html": "text/html; charset=utf-8", ".js": "application/javascript",
             ".wasm": "application/wasm", ".pck": "application/octet-stream",
             ".png": "image/png", ".json": "application/json", ".md": "text/plain"}

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = unquote(self.path.partition("?")[0])
        if path == "/":
            path = "/index.html"
        root = self.server.root
        if not path.startswith("/") or "\\" in path or "\0" in path or ".." in path.split("/"):
            return self.send_error(403)
        file = (root / path[1:]).resolve()
        if root not in file.parents or not file.is_file():
            return self.send_error(404)
        compressible = file.name in ("index.wasm", "index.pck") or file.suffix == ".js"
        coding = encoding(",".join(self.headers.get_all("Accept-Encoding", [])), compressible)
        if coding is None:
            return self.send_error(406)
        with file.open("rb") as stream:
            stat = os.fstat(stream.fileno())
            tag = None
            unchanged = False
            if file.suffix in (".wasm", ".pck", ".js"):
                # Include inode for atomic replacement and ctime for preserved mtimes.
                tag = (f'W/"{stat.st_dev}-{stat.st_ino}-{stat.st_size}-'
                       f'{stat.st_mtime_ns}-{stat.st_ctime_ns}-{coding}"')
                validators = ",".join(self.headers.get_all("If-None-Match", []))
                unchanged = any(v.strip() in ("*", tag, tag[2:]) for v in validators.split(","))

            data = compressed(stream, tag) if coding == "gzip" and not unchanged else None
            self.send_response(304 if unchanged else 200)
            self.send_header("Cache-Control", "no-cache" if tag else "no-store")
            if tag:
                self.send_header("ETag", tag)
            if compressible:
                self.send_header("Vary", "Accept-Encoding")
            if not unchanged:
                self.send_header("Content-Type", self.types.get(file.suffix, "application/octet-stream"))
                self.send_header("Content-Length", str(len(data) if data is not None else stat.st_size))
                if data is not None:
                    self.send_header("Content-Encoding", "gzip")
            self.end_headers()
            if not unchanged and self.command == "GET":
                if data is None:
                    shutil.copyfileobj(stream, self.wfile)
                else:
                    self.wfile.write(data)


def lan_ip():
    # A VPN may own the default route even when the phone is on local Wi-Fi.
    if sys.platform == "darwin":
        result = subprocess.run(["/sbin/ifconfig", "-a"], capture_output=True, text=True)
        for block in re.split(r"(?m)^(?=\w+:)", result.stdout):
            if block.startswith("en") and "status: active" in block:
                match = re.search(r"\binet ([0-9.]+) ", block)
                if match:
                    return match.group(1)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        try:
            sock.connect(("192.0.2.1", 80))
            return sock.getsockname()[0]
        except OSError:
            return socket.gethostbyname(socket.gethostname())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8060)
    parser.add_argument("--out", type=Path, default=OUT)
    parser.add_argument("--no-build", action="store_true")
    args = parser.parse_args()
    root = local(args.out)
    if not args.no_build:
        build(root)
    if not (root / "index.html").is_file():
        parser.error("Missing index.html. Run without --no-build first.")
    with ThreadingHTTPServer((args.host, args.port), Handler) as server:
        server.root = root
        host = lan_ip() if args.host == "0.0.0.0" else args.host
        print(f"http://{host}:{server.server_port}/?phone=1   (Ctrl-C to stop)", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
