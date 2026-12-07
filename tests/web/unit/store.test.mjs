// core/store.js: `me` always belongs to the account that is signed in now, even
// when another account's profile can't be loaded after a switch.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession } from '../../../website/js/api/auth.js';
import { loadMe, getMe, clearMe } from '../../../website/js/core/store.js';

const ADULT = '11111111-1111-4111-8111-111111111111';
const MINOR = '22222222-2222-4222-8222-222222222222';
const YEAR = new Date().getFullYear();
const ROWS = {
  [ADULT]: { profile: { id: ADULT, role: 'employer', display_name: 'Adam' }, details: { birth_year: YEAR - 30 } },
  [MINOR]: { profile: { id: MINOR, role: 'worker', display_name: 'Eva' }, details: { birth_year: YEAR - 16 } },
};

let detailsDown = false;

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
  globalThis.fetch = async (url) => {
    const u = new URL(String(url));
    const id = (u.searchParams.get('id') || u.searchParams.get('user_id') || '').replace(/^eq\./, '');
    if (u.pathname.endsWith('/private_details')) {
      if (detailsDown) return new Response('{}', { status: 503, headers: { 'content-type': 'application/json' } });
      return Response.json(ROWS[id] ? [ROWS[id].details] : []);
    }
    if (u.pathname.endsWith('/profiles')) return Response.json(ROWS[id] ? [ROWS[id].profile] : []);
    return new Response('', { status: 204 });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: async () => 'at' });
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
