const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, 'shell.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const calls = [];
const writes = [];
const timers = new Set();
const bytes = Uint8Array.of(0, 255, 128, 1).buffer;
const success = {status: 200, arrayBuffer: async () => bytes};
let respond = () => success;
let diskFull = false;
const window = {addEventListener() {}};
vm.runInNewContext(script, {
  window, AbortController, $GODOT_CONFIG: {},
  document: {getElementById: () => ({}), querySelector: () => ({}), addEventListener() {}},
  getComputedStyle: () => ({}), innerWidth: 800, innerHeight: 400,
  Engine: class {
    copyToFS(dest, buffer) {
      if (diskFull) throw Error('disk full');
      writes.push({dest, buffer});
    }
  },
  fetch(url, {signal}) {
    calls.push({url, signal});
    return respond();
  },
  setTimeout(fn, ms) {
    assert.equal(ms, 90000);
    timers.add(fn);
    return fn;
  },
  clearTimeout: fn => timers.delete(fn)
});

const dest = '/userfs/menu.pck';
const start = () => window.gamePacks.start('menu', dest);
const flush = () => new Promise(resolve => setImmediate(resolve));
async function finished(job, ok) {
  await flush();
  assert.equal(job.done, true);
  assert.equal(job.ok, ok);
  assert.equal(timers.size, 0);
}

async function run() {
  const first = start();
  assert.equal(first.done, false);
  await finished(first, true);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, 'packs/menu.pck');
  assert.deepEqual(writes, [{dest, buffer: bytes}]);
  assert.equal(writes[0].buffer, bytes);

  for (respond of [
    () => ({...success, status: 404}),
    () => Promise.reject(Error('offline')),
    () => ({status: 200, arrayBuffer: async () => { throw Error('truncated'); }})
  ]) await finished(start(), false);
  respond = () => success;
  diskFull = true;
  await finished(start(), false);
  diskFull = false;
  assert.equal(writes.length, 1);

  // Simulate a late body even after abort. It must never overwrite the retry.
  let release;
  respond = () => ({status: 200, arrayBuffer: () => new Promise(resolve => { release = resolve; })});
  const slow = start();
  await flush();
  assert.equal(timers.size, 1);
  const [expire] = timers;
  timers.delete(expire);
  expire();
  assert.equal(calls.at(-1).signal.aborted, true);
  await finished(slow, false);
  respond = () => success;
  await finished(start(), true);
  release(bytes);
  await finished(slow, false);
  assert.deepEqual(writes, [{dest, buffer: bytes}, {dest, buffer: bytes}]);
  assert.equal(calls.length, 7);
  console.log('PASS: browser pack bytes, paths, errors, timeout, late completion and retry');
}
run().catch(error => { console.error(error); process.exitCode = 1; });
