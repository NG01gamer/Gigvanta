// router.replaceQuietly while another address is on its way: a screen that finishes
// loading late must never write its own address over the one the person chose.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { startRouter, replaceQuietly } from '../../../website/js/core/router.js';

function fakeBrowser(start) {
  const listeners = new Map();
  const loc = { pathname: '/', search: '', hash: start };
  const hist = {
    state: null,
    scrollRestoration: 'auto',
    replaceState(st, _title, url) {
      this.state = st;
      if (url !== undefined) { const i = url.indexOf('#'); loc.hash = i < 0 ? '' : url.slice(i); }
    },
  };
  globalThis.location = loc;
  globalThis.history = hist;
  globalThis.window = {
    addEventListener: (type, fn) => listeners.set(type, fn),
    removeEventListener: (type) => listeners.delete(type),
    scrollTo() {}, scrollY: 0,
  };
  globalThis.document = { activeElement: null, body: {}, title: '', getElementById: () => null };
  return {
    // The person (or a link) changes the address; the browser queues hashchange.
    setHash(h) { loc.hash = h; },
    hashchange() { return listeners.get('hashchange')(); },
  };
}

const tick = () => new Promise((r) => setTimeout(r, 0));

function screens(log) {
  let releaseJobs;
  const routes = {
    notFound: { load: async () => ({ render: async () => 'not found' }), title: '' },
    messages: { load: async () => ({ render: async () => { log.push('messages'); return null; } }), title: '' },
    jobs: { load: async () => ({ render: async ({ query, signal }) => {
      log.push(`jobs ${query.toString()}`);
      await new Promise((r) => { releaseJobs = r; });
      // Find work writes its filters back into the address once it has loaded.
      replaceQuietly(`#/jobs?${query.toString()}&sort=newest`, { signal });
      return null;
    } }), title: '' },
  };
  return { routes, release: () => releaseJobs() };
}

test('a screen that finishes loading after the address changed does not write over it', async () => {
  const b = fakeBrowser('#/jobs?q=zzz');
  const log = [];
  const { routes, release } = screens(log);
  const r = startRouter(routes, { mount: () => null });
  await tick();
  assert.deepEqual(log, ['jobs q=zzz']);
  b.setHash('#/messages'); // the click on Messages; its hashchange is still queued
  release();
  await tick();
  assert.equal(location.hash, '#/messages', 'the address the person chose stays');
  await b.hashchange();
  await tick();
  assert.deepEqual(log, ['jobs q=zzz', 'messages']);
  assert.equal(location.hash, '#/messages');
  r.stop();
});

test('a screen that finishes loading after the next one was drawn does not write over it', async () => {
  const b = fakeBrowser('#/jobs?q=zzz');
  const log = [];
  const { routes, release } = screens(log);
  const r = startRouter(routes, { mount: () => null });
  await tick();
  b.setHash('#/messages');
  await b.hashchange(); // Messages is drawn while Find work still waits for its answer
  await tick();
  assert.deepEqual(log, ['jobs q=zzz', 'messages']);
  release();
  await tick();
  assert.equal(location.hash, '#/messages', 'the late screen leaves the address alone');
  r.stop();
});

test('replaceQuietly still updates the address of the screen on show', async () => {
  fakeBrowser('#/jobs?q=a');
  const log = [];
  const { routes, release } = screens(log);
  const r = startRouter(routes, { mount: () => null });
  await tick();
  release();
  await tick();
  assert.equal(location.hash, '#/jobs?q=a&sort=newest');
  replaceQuietly('#/jobs?q=b');
  assert.equal(location.hash, '#/jobs?q=b');
  r.stop();
});
