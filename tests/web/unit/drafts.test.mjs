// core/drafts.js: unsent chat text is kept per person and per conversation,
// and signing out (or deleting the account) forgets all of it.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, onSessionChange } from '../../../website/js/api/auth.js';
import { deleteMyAccount } from '../../../website/js/api/account.js';
import { readDraft, writeDraft, clearDrafts, dropStaleDrafts } from '../../../website/js/core/drafts.js';

const A = '11111111-1111-4111-8111-111111111111';
const B = '22222222-2222-4222-8222-222222222222';
const CONV = '33333333-3333-4333-8333-333333333333';

let mem;
function fakeStorage(map) {
  return {
    get length() { return map.size; },
    key: (i) => [...map.keys()][i] ?? null,
    getItem: (k) => (map.has(k) ? map.get(k) : null),
    setItem: (k, v) => map.set(k, String(v)),
    removeItem: (k) => map.delete(k),
  };
}

beforeEach(() => {
  mem = new Map();
  globalThis.sessionStorage = fakeStorage(mem);
  globalThis.fetch = async (url) => {
    if (String(url).includes('rpc/delete_my_account')) return new Response('"deleted"', { status: 200 });
    return new Response('', { status: 204 });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: async () => 'at' });
});

const signInAs = (id) => acceptSession({ accessToken: 'at', refreshToken: `rt-${id}`,
  expiresAt: Math.floor(Date.now() / 1000) + 3600, user: { id, email: `${id}@example.com` } });

test('a draft belongs to one person: another account never sees it', () => {
  writeDraft(A, CONV, 'my home address is Secret Street 5');
  assert.equal(readDraft(A, CONV), 'my home address is Secret Street 5');
  assert.equal(readDraft(B, CONV), '');
  assert.equal(readDraft(null, CONV), '');
  writeDraft(A, CONV, '');
  assert.equal(readDraft(A, CONV), '');
  assert.equal(mem.size, 0);
});

test('without a person nothing is stored', () => {
  writeDraft(null, CONV, 'hello');
  assert.equal(mem.size, 0);
});

test('clearDrafts forgets every draft and nothing else', () => {
  writeDraft(A, CONV, 'one');
  writeDraft(B, CONV, 'two');
  mem.set('gv.draft.old-style', 'three');
  mem.set('gv.other', 'keep');
  clearDrafts();
  assert.deepEqual([...mem.keys()], ['gv.other']);
});

test('signing out forgets every draft in this tab', async () => {
  signInAs(A);
  writeDraft(A, CONV, 'call me 777123456');
  await signOut();
  assert.equal(readDraft(A, CONV), '');
  assert.equal(mem.size, 0);
});

test('deleting the account forgets every draft in this tab', async () => {
  signInAs(A);
  writeDraft(A, CONV, 'call me 777123456');
  assert.equal(await deleteMyAccount('pw'), 'deleted');
  assert.equal(mem.size, 0);
});

function withLocalStorage(fn) {
  return async () => {
    const local = new Map();
    const handlers = [];
    globalThis.localStorage = fakeStorage(local);
    globalThis.addEventListener = (type, h) => { if (type === 'storage') handlers.push(h); };
    try {
      await fn({ local, fromOtherTab: (key, newValue) => { for (const h of handlers) h({ key, newValue }); } });
    } finally {
      delete globalThis.localStorage;
      delete globalThis.addEventListener;
    }
  };
}

test('signing out in another tab forgets this tab\'s drafts; an expired session keeps them', withLocalStorage(async ({ local, fromOtherTab }) => {
  const off = onSessionChange(() => {});
  signInAs(A);
  writeDraft(A, CONV, 'call me 777123456');

  // The other tab's refresh was refused (the session ran out): this person's draft stays for next time.
  local.delete('gv.session');
  fromOtherTab('gv.session', null);
  assert.equal(readDraft(A, CONV), 'call me 777123456');

  // The other tab signed out on purpose: its sign-out mark changes, and this tab forgets its drafts too.
  signInAs(A);
  const mine = new Map(mem);
  await signOut();
  const mark = local.get('gv.lastSignOut');
  assert.ok(mark, 'signing out leaves a mark every tab can see, now or later');
  // Back to this tab's own sessionStorage, as it was: the other tab signed out, not this one.
  mem.clear();
  for (const [k, v] of mine) mem.set(k, v);
  assert.equal(mem.size, 1);
  fromOtherTab('gv.lastSignOut', mark);
  assert.equal(readDraft(A, CONV), '');
  assert.equal([...mem.keys()].some((k) => k.startsWith('gv.draft.')), false);
  // New drafts after that are kept.
  writeDraft(A, CONV, 'again');
  assert.equal(readDraft(A, CONV), 'again');
  off();
}));

test('a tab that was away during a sign-out elsewhere forgets its drafts when it comes back', withLocalStorage(async ({ local }) => {
  signInAs(A);
  writeDraft(A, CONV, 'secret draft text');
  // Another tab signs out while this one is on another site (no storage event reaches it).
  local.set('gv.lastSignOut', 'another-tab-sign-out');
  local.delete('gv.session');
  // Back on the site: on boot or pageshow, or on the next read.
  dropStaleDrafts();
  assert.equal([...mem.keys()].some((k) => k.startsWith('gv.draft.')), false);
  assert.equal(readDraft(A, CONV), '');
}));

test('readDraft alone never gives out a draft written before a sign-out', withLocalStorage(async ({ local }) => {
  signInAs(A);
  writeDraft(A, CONV, 'secret draft text');
  local.set('gv.lastSignOut', 'another-tab-sign-out');
  signInAs(A); // the same person signs in again later
  assert.equal(readDraft(A, CONV), '');
}));

test('drafts from before any sign-out mark stay until a sign-out happens', withLocalStorage(async ({ local }) => {
  signInAs(A);
  writeDraft(A, CONV, 'hello');
  dropStaleDrafts();
  assert.equal(readDraft(A, CONV), 'hello');
  local.delete('gv.session'); // expired, not signed out
  dropStaleDrafts();
  assert.equal(readDraft(A, CONV), 'hello');
}));

test('the site works without storage', () => {
  globalThis.sessionStorage = undefined;
  writeDraft(A, CONV, 'x');
  assert.equal(readDraft(A, CONV), '');
  clearDrafts();
  Object.defineProperty(globalThis, 'sessionStorage', { configurable: true, get() { throw new Error('blocked'); } });
  writeDraft(A, CONV, 'x');
  assert.equal(readDraft(A, CONV), '');
  clearDrafts();
  delete globalThis.sessionStorage;
});
