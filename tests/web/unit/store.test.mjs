// core/store.js: `me` always belongs to the account that is signed in now, even
// when another account's profile can't be loaded after a switch.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, accessToken } from '../../../website/js/api/auth.js';
import { loadMe, getMe, clearMe, refreshCounts, getCounts, toMe } from '../../../website/js/core/store.js';

const ADULT = '11111111-1111-4111-8111-111111111111';
const MINOR = '22222222-2222-4222-8222-222222222222';
const YEAR = new Date().getFullYear();
const ROWS = {
  [ADULT]: { profile: { id: ADULT, role: 'employer', display_name: 'Adam' }, details: { birth_year: YEAR - 30 } },
  [MINOR]: { profile: { id: MINOR, role: 'worker', display_name: 'Eva' }, details: { birth_year: YEAR - 16 } },
};

let detailsDown = false;
let moderators = new Set();
let moderatorDown = false;
let admins = new Set();
let adminAsked = 0;

beforeEach(() => {
  const map = new Map();
  globalThis.localStorage = {
    get length() { return map.size; },
    key: (i) => [...map.keys()][i] ?? null,
    getItem: (k) => (map.has(k) ? map.get(k) : null),
    setItem: (k, v) => map.set(k, String(v)),
    removeItem: (k) => map.delete(k),
  };
  detailsDown = false;
  moderators = new Set();
  moderatorDown = false;
  admins = new Set();
  adminAsked = 0;
  globalThis.fetch = async (url, init = {}) => {
    const u = new URL(String(url));
    if (u.pathname.endsWith('/rpc/am_i_admin')) {
      adminAsked += 1;
      const who = String((init.headers || {}).Authorization || '').replace('Bearer at-', '');
      return Response.json(admins.has(who));
    }
    if (u.pathname.endsWith('/rpc/am_i_moderator')) {
      if (moderatorDown) return new Response('{}', { status: 503, headers: { 'content-type': 'application/json' } });
      const who = String((init.headers || {}).Authorization || '').replace('Bearer at-', '');
      return Response.json(moderators.has(who));
    }
    const id = (u.searchParams.get('id') || u.searchParams.get('user_id') || '').replace(/^eq\./, '');
    if (u.pathname.endsWith('/private_details')) {
      if (detailsDown) return new Response('{}', { status: 503, headers: { 'content-type': 'application/json' } });
      return Response.json(ROWS[id] ? [ROWS[id].details] : []);
    }
    if (u.pathname.endsWith('/profiles')) return Response.json(ROWS[id] ? [ROWS[id].profile] : []);
    return new Response('', { status: 204 });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  clearMe();
});

const signInAs = (id) => acceptSession({ accessToken: `at-${id}`, refreshToken: `rt-${id}`,
  expiresAt: Math.floor(Date.now() / 1000) + 3600, user: { id, email: `${id}@example.com` } });

test('loadMe reads the signed-in account', async () => {
  signInAs(MINOR);
  const me = await loadMe();
  assert.equal(me.id, MINOR);
  assert.ok(me.age < 18);
  assert.equal(getMe(), me);
});

test("after a switch to another account, the previous account's profile is never given out", async () => {
  signInAs(ADULT);
  assert.ok((await loadMe()).age >= 18);
  signInAs(MINOR); // another tab, a confirm link or a recovery code
  assert.equal(getMe(), null, 'no stale adult profile for the minor');
});

test("a failed load after a switch leaves no profile, not the previous account's", async () => {
  signInAs(ADULT);
  await loadMe();
  signInAs(MINOR);
  detailsDown = true;
  await assert.rejects(loadMe());
  assert.equal(getMe(), null);
  signInAs(ADULT);
  assert.equal(getMe(), null, 'the adult profile was forgotten, not kept aside');
});

test('a failed reload for the same account keeps what was loaded', async () => {
  signInAs(MINOR);
  await loadMe();
  detailsDown = true;
  await assert.rejects(loadMe());
  assert.equal(getMe().id, MINOR);
});

test('isModerator comes from the server, and is false when it can\'t say', async () => {
  signInAs(ADULT);
  assert.equal((await loadMe()).isModerator, false);
  moderators.add(ADULT);
  assert.equal((await loadMe()).isModerator, true);
  moderatorDown = true;
  const me = await loadMe();
  assert.equal(me.id, ADULT, 'the profile still loads');
  assert.equal(me.isModerator, false);
});

test('isAdmin is asked only of a moderator, and an admin is a moderator too', async () => {
  signInAs(ADULT);
  admins.add(ADULT);
  assert.equal((await loadMe()).isAdmin, false);
  assert.equal(adminAsked, 0, 'someone who moderates nothing is not asked');
  moderators.add(ADULT);
  const me = await loadMe();
  assert.equal(me.isAdmin, true);
  assert.equal(me.isModerator, true);
  assert.equal(adminAsked, 1);
  admins.delete(ADULT);
  assert.equal((await loadMe()).isAdmin, false);
  const session = { user: { id: ADULT, email: 'a@example.com' } };
  assert.equal(toMe(session, { role: 'worker' }, null, false, true).isModerator, true);
  assert.equal(toMe(session, { role: 'worker' }, null, true).isAdmin, false);
});

test('an older unread count that comes back last does not replace a newer one', async () => {
  // A poll asks while a notification is still unread (2); the row is marked read and the
  // refresh after it asks again (1). The second answer comes back first.
  signInAs(ADULT);
  const held = [];
  globalThis.fetch = (url) => new Promise((resolve) => {
    const u = new URL(String(url));
    held.push({ notifications: u.pathname.endsWith('/notifications'),
                answer: (n) => resolve(new Response('[]', { status: 200,
                  headers: { 'content-type': 'application/json', 'content-range': `*/${n}` } })) });
  });
  const answer = (calls, n) => { for (const c of calls) c.answer(c.notifications ? n : 0); };
  const first = refreshCounts();
  await new Promise((r) => setTimeout(r, 0));
  const firstCalls = held.splice(0);
  const second = refreshCounts();
  await new Promise((r) => setTimeout(r, 0));
  answer(held.splice(0), 1);
  await second;
  assert.equal(getCounts().notifications, 1);
  answer(firstCalls, 2);
  await first;
  assert.equal(getCounts().notifications, 1, 'the newer count stays');
});

test('when a later unread count fails, the earlier one that came is shown', async () => {
  // A poll asks (2 unread) and, before it answers, the refresh after a screen change
  // asks again and fails. The poll's answer is newer than what the bell shows.
  signInAs(ADULT);
  const shown = getCounts().notifications;
  const held = [];
  globalThis.fetch = (url) => new Promise((resolve) => {
    const u = new URL(String(url));
    held.push({ notifications: u.pathname.endsWith('/notifications'),
                answer: (n) => resolve(n === null
                  ? new Response('{}', { status: 503, headers: { 'content-type': 'application/json' } })
                  : new Response('[]', { status: 200,
                    headers: { 'content-type': 'application/json', 'content-range': `*/${n}` } })) });
  });
  const answer = (calls, n) => { for (const c of calls) c.answer(n === null ? null : (c.notifications ? n : 0)); };
  const first = refreshCounts();
  await new Promise((r) => setTimeout(r, 0));
  const firstCalls = held.splice(0);
  const second = refreshCounts();
  await new Promise((r) => setTimeout(r, 0));
  answer(held.splice(0), null);
  await assert.rejects(second);
  assert.equal(getCounts().notifications, shown, 'nothing came yet');
  answer(firstCalls, shown + 2);
  await first;
  assert.equal(getCounts().notifications, shown + 2);
});

test('toMe: when the person is free and their profile skills', () => {
  const session = { user: { id: MINOR, email: 'eva@example.com' } };
  const me = toMe(session, { id: MINOR, role: 'worker', skills: 'IT' }, { availability: ['sat-am'] });
  assert.deepEqual(me.availability, ['sat-am']);
  assert.equal(me.skills, 'IT');
  assert.equal(toMe(session, null, {}).availability, null);
  assert.equal(toMe(session, null, {}).skills, '');
  assert.deepEqual(toMe(session, { role: 'worker' }, { availability: [] }).availability, []);
  assert.equal(toMe(session, { role: 'worker' }, null).availability, null);
});
