"""Exercise the LAN handler over loopback without an export."""
import gzip
from http.client import HTTPConnection
import os
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

import serve


class QuietHandler(serve.Handler):
    def log_message(self, *args):
        pass


class ServeTest(unittest.TestCase):
    assets = ("index.wasm", "index.pck", "index.js", "worker.js")
    pack = "packs/title.pck"
    content = b"fixture" * 256

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        (self.root / "packs").mkdir()
        for name in (*self.assets, self.pack, "index.html"):
            (self.root / name).write_bytes(self.content)
        server = serve.ThreadingHTTPServer(("127.0.0.1", 0), QuietHandler)
        self.addCleanup(server.server_close)
        server.root = self.root
        self.address = server.server_address
        thread = threading.Thread(target=server.serve_forever, args=(0.01,))
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)

    def request(self, name, accept="gzip", method="GET", tag=None, status=200):
        headers = {"Accept-Encoding": accept}
        if tag:
            headers["If-None-Match"] = tag
        conn = HTTPConnection(*self.address, timeout=3)
        try:
            conn.request(method, "/" + name, headers=headers)
            response = conn.getresponse()
            self.assertEqual(response.status, status, name)
            return response.headers, response.read()
        finally:
            conn.close()

    def test_roundtrip_head_and_reuse(self):
        with patch.object(gzip, "compress", wraps=gzip.compress) as compress:
            for name in self.assets:
                head, empty = self.request(name, method="HEAD")
                headers, data = self.request(name + "?phone=1", "br, GZip")
                self.assertEqual(empty, b"")
                self.assertEqual(gzip.decompress(data), self.content)
                for h in (head, headers):
                    self.assertEqual(h["Content-Encoding"], "gzip")
                    self.assertEqual(h["Content-Length"], str(len(data)))
                    self.assertEqual(h["Vary"], "Accept-Encoding")
                    self.assertEqual(h["ETag"], headers["ETag"])
                identity, raw = self.request(name, "identity", tag=headers["ETag"])
                self.assertEqual(raw, self.content)
                self.assertNotEqual(identity["ETag"], headers["ETag"])
                self.assertEqual(identity["Vary"], "Accept-Encoding")
            self.assertEqual(compress.call_count, len(self.assets))

    def test_negotiation(self):
        for accept in ("", "br", "gzip;q=0, *;q=1", "identity;q=1, gzip;q=0.5"):
            h, body = self.request("index.js", accept, "HEAD")
            self.assertIsNone(h["Content-Encoding"])
            self.assertEqual(int(h["Content-Length"]), len(self.content))
            self.assertEqual(body, b"")
        self.request("index.js", "identity;q=0, gzip;q=0", status=406)
        self.assertEqual(self.request("index.js", "*")[0]["Content-Encoding"], "gzip")

    def test_revalidate_and_replace(self):
        for name in (*self.assets, self.pack):
            h, body = self.request(name)
            if name == self.pack:
                self.assertEqual(body, self.content)
                self.assertIsNone(h["Content-Encoding"])
            tag = h["ETag"]
            self.assertTrue(tag)
            self.assertEqual(h["Cache-Control"], "no-cache")
            for method in ("GET", "HEAD"):
                cached, empty = self.request(name, method=method, tag='"old", ' + tag, status=304)
                self.assertEqual(empty, b"")
                self.assertEqual(cached["ETag"], tag)
                self.assertIsNone(cached["Content-Length"])
                self.assertEqual(cached["Vary"], h["Vary"])
            path = self.root / name
            replacement = self.root / "replacement"
            replacement.write_bytes(self.content.upper())
            os.utime(replacement, ns=(0, path.stat().st_mtime_ns))
            replacement.replace(path)
            fresh, data = self.request(name, tag=tag)
            self.assertNotEqual(fresh["ETag"], tag)
            if name in self.assets:
                data = gzip.decompress(data)
            self.assertEqual(data, self.content.upper())

    def test_html_and_guards(self):
        h, body = self.request("?phone=1", tag="*")
        self.assertEqual(h["Cache-Control"], "no-store")
        self.assertIsNone(h["ETag"])
        self.assertEqual(body, self.content)
        for path in ("%2e%2e/index.js", "%5cindex.js", "index.js%00"):
            self.request(path, status=403)
        self.request("missing.js", status=404)
