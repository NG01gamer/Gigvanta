// router.replaceQuietly while another address is on its way: a screen that finishes
// loading late must never write its own address over the one the person chose.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { startRouter, replaceQuietly, navigateFrom } from '../../../website/js/core/router.js';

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
  const docListeners = new Map();
  globalThis.document = { activeElement: null, body: {}, title: '', getElementById: () => null,
    addEventListener: (type, fn) => docListeners.set(type, fn),
    removeEventListener: (type) => docListeners.delete(type) };
  return {
    /** A click on a link with this href (and attributes); returns true when the router took it. */
    click(href, { attrs = {}, ...event } = {}) {
      const a = { target: attrs.target || '', getAttribute: (k) => (k === 'href' ? href : attrs[k] ?? null),
                  hasAttribute: (k) => k in attrs };
      const e = { button: 0, defaultPrevented: false, ...event,
                  target: { closest: () => a }, preventDefault() { this.defaultPrevented = true; } };
      const fn = docListeners.get('click');
      if (fn) fn(e);
      return e.defaultPrevented;
    },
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

test('a follow-up navigation (after a slow request) only goes ahead while the person is still there', async () => {
  const b = fakeBrowser('#/notifications');
  const routes = {
    notFound: { load: async () => ({ render: async () => null }), title: '' },
    notifications: { load: async () => ({ render: async () => null }), title: '' },
    jobs: { load: async () => ({ render: async () => null }), title: '' },
    job: { load: async () => ({ render: async () => null }), title: '' },
  };
  const r = startRouter(routes, { mount: () => null });
  await tick();
  const target = '#/job/3f2504e0-4f89-11d3-9a0c-0305e82c3301';

  // The person tapped Message, then Find work while the chat was being opened.
  const from = location.hash;
  b.setHash('#/jobs');
  navigateFrom(from, target);
  assert.equal(location.hash, '#/jobs', 'the newer choice stays');

  // An aborted screen never navigates either.
  await b.hashchange();
  const c = new AbortController();
  c.abort();
  navigateFrom('#/jobs', target, { signal: c.signal });
  assert.equal(location.hash, '#/jobs');

  // Still on the same screen: it goes ahead.
  navigateFrom('#/jobs', target);
  assert.equal(location.hash, target);
  r.stop();
});

test('a Try again link to the address the page is on draws the screen again', async () => {
  const b = fakeBrowser('#/messages');
  const log = [];
  const { routes } = screens(log);
  const r = startRouter(routes, { mount: () => null });
  await tick();
  assert.deepEqual(log, ['messages']);
  const retry = { 'data-retry': '' };
  // Try again on a screen that couldn't load: no hashchange comes, the router draws it.
  assert.equal(b.click('#/messages', { attrs: retry }), true);
  await tick();
  assert.deepEqual(log, ['messages', 'messages']);
  // Any other link to this address (a post's own time link, a name on a profile)
  // does nothing, so what the person typed stays.
  assert.equal(b.click('#/messages'), false);
  // Left to the browser: new tab or window, another address, a "you are here" link.
  assert.equal(b.click('#/messages', { ctrlKey: true, attrs: retry }), false);
  assert.equal(b.click('#/messages', { metaKey: true, attrs: retry }), false);
  assert.equal(b.click('#/messages', { shiftKey: true, attrs: retry }), false);
  assert.equal(b.click('#/messages', { button: 1, attrs: retry }), false);
  assert.equal(b.click('#/messages', { attrs: { ...retry, target: '_blank' } }), false);
  assert.equal(b.click('#/messages', { attrs: { ...retry, 'aria-current': 'page' } }), false);
  assert.equal(b.click('#/jobs', { attrs: retry }), false);
  await tick();
  assert.deepEqual(log, ['messages', 'messages']);
  r.stop();
  assert.equal(b.click('#/messages', { attrs: retry }), false, 'stopped: no listener');
});
