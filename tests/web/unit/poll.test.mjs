import { test, mock, beforeEach, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { startPoll } from '../../../website/js/core/poll.js';

const flush = () => new Promise((r) => setImmediate(r));
let doc;

beforeEach(() => {
  mock.timers.enable({ apis: ['setTimeout'] });
  const listeners = new Set();
  doc = {
    visibilityState: 'visible',
    addEventListener: (type, cb) => { if (type === 'visibilitychange') listeners.add(cb); },
    removeEventListener: (type, cb) => listeners.delete(cb),
    set(state) { this.visibilityState = state; for (const cb of [...listeners]) cb(); },
    listeners,
  };
  globalThis.document = doc;
});
afterEach(() => {
  mock.timers.reset();
  delete globalThis.document;
});

async function advance(ms) {
  mock.timers.tick(ms);
  await flush();
}

test('runs at once and then every interval', async () => {
  let n = 0;
  const stop = startPoll(async () => { n += 1; }, 20000);
  await flush();
  assert.equal(n, 1);
  await advance(19999);
  assert.equal(n, 1);
  await advance(1);
  assert.equal(n, 2);
  await advance(20000);
  assert.equal(n, 3);
  stop();
  await advance(60000);
  assert.equal(n, 3);
  assert.equal(doc.listeners.size, 0);
});

test('immediate false waits one interval', async () => {
  let n = 0;
  const stop = startPoll(async () => { n += 1; }, 1000, { immediate: false });
  await flush();
  assert.equal(n, 0);
  await advance(1000);
  assert.equal(n, 1);
  stop();
});

test('a failure doubles the delay up to 300 000', async () => {
  const at = [];
  let now = 0;
  let fail = true;
  const stop = startPoll(async () => { at.push(now); if (fail) throw new Error('down'); }, 60000);
  await flush();
  for (let i = 0; i < 6; i++) {
    // step a second at a time to the next run
    const before = at.length;
    while (at.length === before) { now += 1000; await advance(1000); }
  }
  const gaps = at.slice(1).map((t, i) => t - at[i]);
  assert.deepEqual(gaps, [120000, 240000, 300000, 300000, 300000, 300000]);
  fail = false;
  // the next success resets the delay to the interval
  let before = at.length;
  while (at.length === before) { now += 1000; await advance(1000); }
  before = at.length;
  const t0 = now;
  while (at.length === before) { now += 1000; await advance(1000); }
  assert.equal(now - t0, 60000);
  stop();
});

test('pauses while hidden and runs at once when visible again', async () => {
  let n = 0;
  const stop = startPoll(async () => { n += 1; }, 20000);
  await flush();
  assert.equal(n, 1);
  doc.set('hidden');
  await advance(100000);
  assert.equal(n, 1);
  doc.set('visible');
  await flush();
  assert.equal(n, 2);
  await advance(20000);
  assert.equal(n, 3);
  stop();
});

test('hidden at the start waits until visible', async () => {
  doc.visibilityState = 'hidden';
  let n = 0;
  const stop = startPoll(async () => { n += 1; }, 20000);
  await advance(50000);
  assert.equal(n, 0);
  doc.set('visible');
  await flush();
  assert.equal(n, 1);
  stop();
});
