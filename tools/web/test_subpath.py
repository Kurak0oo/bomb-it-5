"""Serve a minimal export and exercise both pack URL paths over loopback."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

WEB = Path(__file__).resolve().parent
# serve.py and export.py are sibling scripts, not an installed package.
sys.path.insert(0, str(WEB))
try:
    import serve
finally:
    sys.path.pop(0)

PACKS = ("common", "title", "menu", "settings", "character", "robotIcon1",
         "game", "actors", "look_r1_-1_-1")
RUNTIME = ("index.js", "index.wasm", "index.pck", "index.audio.worklet.js",
           "index.audio.position.worklet.js")

# Use the served shell's loader. Stand in for Godot startup and the browser's
# document-relative fetch, keeping the real HTTP requests visible to the test.
PROBE = r"""
const vm = require('node:vm');
const [baseURI, names, gd] = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));
const document = {baseURI, getElementById: () => ({}), querySelector: () => ({}),
                  addEventListener() {}};
const window = {addEventListener() {}};
function request(path, options) {
  const url = new URL(path, baseURI);
  if (url.origin !== new URL(baseURI).origin) throw Error('Off-site URL: ' + url);
  return fetch(url, options);
}

async function run() {
  const html = await (await fetch(baseURI)).text();
  const src = html.match(/<script src="([^"]+)"/)[1];
  await (await request(src)).arrayBuffer();
  const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
  let executable;
  class Engine {
    constructor(config) { executable = config.executable; }
    copyToFS() {}
  }
  const context = {window, document, Engine, AbortController, setTimeout, clearTimeout,
                   innerHeight: 400, innerWidth: 800, getComputedStyle: () => ({}),
                   fetch: request, URL};
  vm.runInNewContext(script, context);
  for (const ext of ['wasm', 'pck', 'audio.worklet.js', 'audio.position.worklet.js'])
    await (await request(executable + '.' + ext)).arrayBuffer();

  for (const name of names) {
    const job = window.gamePacks.start(name, '/userfs/' + name + '.pck');
    while (!job.done) await new Promise(resolve => setTimeout(resolve, 1));
  }

  // Evaluate the URL expressions passed to HTTPRequest with the browser
  // interfaces they use. Fail if the fallback stops matching this small subset.
  const fallback = gd.split('http.download_file = dest')[1].split('http.queue_free')[0];
  const bindings = [...fallback.matchAll(/var (\w+)(?:: \w+)? :?= (JavaScriptBridge\..+)/g)];
  const argument = fallback.match(/http\.request\((.*)\) == OK/)[1];
  const JavaScriptBridge = {
    get_interface: key => ({location: new URL(baseURI), document})[key],
    create_object: (key, ...args) => new ({URL})[key](...args)
  };
  for (const name of names) {
    const scope = {JavaScriptBridge, name};
    for (const [, key, expr] of bindings) scope[key] = vm.runInNewContext(expr, scope);
    const url = vm.runInNewContext(argument, scope);
    await (await request(new URL(url))).arrayBuffer();  // HTTPRequest needs a full URL.
  }
}
run().catch(error => { console.error(error); process.exitCode = 1; });
"""


class ExportHandler(serve.Handler):
    def do_GET(self):
        path = self.path.partition("?")[0]
        if path != "/" and path.endswith("/"):
            self.path = path + "index.html"
        super().do_GET()

    def log_request(self, code, size=None):
        self.server.requests.append((self.path.partition("?")[0], code))

    def log_message(self, *args):
        pass


class SubpathTest(unittest.TestCase):
    def check_export(self, prefix, page):
        with tempfile.TemporaryDirectory() as tmp, serve.ThreadingHTTPServer(
                ("127.0.0.1", 0), ExportHandler) as server:
            server.root = Path(tmp).resolve()
            server.requests = []
            export = server.root / prefix.lstrip("/")
            (export / "packs").mkdir(parents=True)
            shell = (WEB / "shell.html").read_text()
            html = (shell.replace("$GODOT_URL", "index.js")
                    .replace("$GODOT_CONFIG", '{"executable":"index"}')
                    .replace("$GODOT_PROJECT_NAME", "Demo").replace("$GODOT_HEAD_INCLUDE", ""))
            (export / "index.html").write_text(html)
            assets = [*RUNTIME, *(f"packs/{name}.pck" for name in PACKS)]
            for asset in assets:
                (export / asset).write_bytes(b"fixture")
            thread = threading.Thread(target=server.serve_forever, args=(0.01,))
            thread.start()
            try:
                url = f"http://127.0.0.1:{server.server_port}{prefix}{page}?phone=1#start"
                gd = (WEB.parents[1] / "scripts/web_packs.gd").read_text()
                subprocess.run(["node", "-e", PROBE], input=json.dumps([url, PACKS, gd]),
                               text=True, timeout=15, check=True)
            finally:
                server.shutdown()
                thread.join()
            expected = ["index.html" if prefix != "/" else "", *RUNTIME]
            split = len(expected)
            self.assertEqual(server.requests[:split], [(prefix + name, 200) for name in expected])
            packs = [(prefix + f"packs/{name}.pck", 200) for name in PACKS]
            with self.subTest(loader="shell"):
                self.assertEqual(server.requests[split:split + len(packs)], packs)
            with self.subTest(loader="HTTPRequest"):
                self.assertEqual(server.requests[split + len(packs):], packs)

    def test_nested(self):
        for page in ("", "index.html"):
            with self.subTest(page=page):
                self.check_export("/toy/demo/", page)

    def test_root(self):
        self.check_export("/", "")
