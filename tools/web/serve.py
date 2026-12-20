"""Serve the exported game on a trusted LAN."""
import argparse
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
        with file.open("rb") as stream:
            self.send_response(200)
            self.send_header("Content-Type", self.types.get(file.suffix, "application/octet-stream"))
            self.send_header("Content-Length", str(file.stat().st_size))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if self.command == "GET":
                shutil.copyfileobj(stream, self.wfile)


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
