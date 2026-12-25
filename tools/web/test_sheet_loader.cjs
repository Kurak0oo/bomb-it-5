const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, 'shell.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const SIZE = 8;
const timers = new Set();
let calls = [];
const window = {addEventListener() {}};
vm.runInNewContext(script, {
  window, AbortController, Uint8Array, $GODOT_CONFIG: {},
  document: {getElementById: () => ({}), querySelector: () => ({}), addEventListener() {}},
  getComputedStyle: () => ({}), innerWidth: 800, innerHeight: 400,
  Engine: class {},
  fetch(url, {signal}) {
    return new Promise((resolve, reject) => {
      // A reply can still arrive after abort. Tests settle each one by hand.
      calls.push({url, signal, reject, reply(status, ...chunks) {
        resolve({status, body: {getReader: () => ({
          async read() { return chunks.length ? {done: false, value: await chunks.shift()} : {done: true}; }
        })}});
      }});
    });
  },
  setTimeout(fn, ms) {
    assert.equal(ms, 15000);
    const timer = {fn};
    timers.add(timer);
    return timer;
  },
  clearTimeout: timer => timers.delete(timer)
});

const flush = async () => { for (let i = 0; i < 5; i++) await new Promise(r => setImmediate(r)); };
const sheet = value => new Uint8Array(SIZE).fill(value);
const names = count => Array.from({length: count}, (_, i) => 's' + i);
const open = count => { calls = []; return window.gameSheets.open('/atlas', names(count).join(','), SIZE); };
function idle(queue) {
  assert.deepEqual([queue.ready, queue.active, queue.held, timers.size], [false, 0, 0, 0]);
  assert.equal(queue.take(), null);
}

async function run() {
  // Replies in reverse still come out in order, within both limits.
  let queue = open(12);
  assert.deepEqual(calls.map(c => c.url), names(6).map(n => `/atlas/${n}?gzip=1`));
  for (const i of [5, 4, 3, 2, 1]) calls[i].reply(200, sheet(i));
  await flush();
  assert.equal(queue.ready, false);
  assert.equal(queue.take(), null);
  assert.deepEqual([calls.length, queue.held, queue.active], [8, 8, 3]);
  calls[0].reply(200, sheet(0).subarray(0, 3), sheet(0).subarray(3));
  await flush();
  assert.equal(calls.length, 8);
  for (let i = 0; i < 12; i++) {
    assert.equal(queue.ready, true);
    assert.deepEqual(queue.take(), sheet(i));
    assert.ok(queue.held <= 8 && queue.active <= 6);
    for (const [n, call] of calls.entries()) if (n > 5) call.reply(200, sheet(n));
    await flush();
  }
  assert.equal(calls.length, 12);
  assert.equal(queue.failed, '');
  idle(queue);

  for (const [act, reason] of [
    [c => c.reply(404), 'status 404 s1'],
    [c => c.reject(Error('offline')), 'offline s1'],
    [c => c.reply(200, sheet(1).subarray(1)), 'too short s1'],
    [c => c.reply(200, sheet(1), sheet(1)), 'too long s1'],
    [c => c.reply(200, sheet(1).subarray(1), Promise.reject(Error('cut off'))), 'cut off s1']
  ]) {
    queue = open(9);
    calls[0].reply(200, sheet(0));
    await flush();
    act(calls[1]);
    await flush();
    assert.equal(queue.failed, reason);
    assert.ok(calls.every(c => c.signal.aborted));
    const sent = calls.length;
    for (const c of calls) c.reply(200, sheet(9));  // Late replies change nothing.
    await flush();
    assert.equal(calls.length, sent);
    assert.equal(queue.failed, reason);
    idle(queue);
  }

  // Each chunk restarts the silence limit.
  queue = open(1);
  let release;
  const [first] = timers;
  calls[0].reply(200, sheet(0).subarray(0, 4), new Promise(resolve => { release = resolve; }));
  await flush();
  assert.equal(timers.size, 1);
  assert.equal(timers.has(first), false);
  [...timers][0].fn();
  assert.equal(queue.failed, 'timeout s0');
  assert.equal(calls[0].signal.aborted, true);
  release(sheet(0).subarray(4));
  await flush();
  idle(queue);

  // Leaving a screen, then opening the next one while old replies arrive.
  queue = open(9);
  const old = calls;
  queue.close();
  assert.equal(queue.failed, '');
  const next = open(1);
  for (const c of old) c.reply(200, sheet(7));
  calls[0].reply(200, sheet(0));
  await flush();
  idle(queue);
  assert.deepEqual(next.take(), sheet(0));
  await flush();
  idle(next);
  console.log('PASS: sheet order, limits, failures, silence limit, cancel and late replies');
}
run().catch(error => { console.error(error); process.exitCode = 1; });
