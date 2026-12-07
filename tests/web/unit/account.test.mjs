// api/account.js: the data download and deleting the account.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, getSession, accessToken } from '../../../website/js/api/auth.js';
import { exportMyData, exportFileName, deleteMyAccount } from '../../../website/js/api/account.js';

const ME = '11111111-1111-4111-8111-111111111111';

let calls = [];
let routes = [];
const on = (method, prefix, status, body) => routes.push({ method, prefix, status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));
const sent = (method, prefix) => calls.filter((c) => c.method === method && path(c).startsWith(prefix));

function signIn() {
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
}

beforeEach(async () => {
  calls = [];
  routes = [];
  globalThis.fetch = async (url, init = {}) => {
    const c = { url: String(url), method: init.method || 'GET', body: init.body ? JSON.parse(init.body) : undefined };
    calls.push(c);
    const r = routes.find((x) => x.method === c.method && path(c).startsWith(x.prefix));
    if (!r) return new Response('[]', { status: 200 });
    return new Response(r.body === undefined ? '' : JSON.stringify(r.body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
});

test('signed out, nothing is sent', async () => {
  await assert.rejects(exportMyData(), (e) => e.status === 401);
  await assert.rejects(deleteMyAccount('pw'), (e) => e.status === 401);
  assert.equal(calls.length, 0);
});

test('export: rpc/export_my_data and a dated file name', async () => {
  signIn();
  on('POST', '/rest/v1/rpc/export_my_data', 200, { format: 'gigvanta-export-1' });
  assert.deepEqual(await exportMyData(), { format: 'gigvanta-export-1' });
  assert.equal(exportFileName(new Date('2026-12-07T23:30:00Z')), 'gigvanta-data-2026-12-08.json');
});

test('delete account: each answer, and signing out only once deleted', async () => {
  for (const answer of ['wrong_password', 'too_many_attempts', 'password_changed_recently']) {
    signIn();
    routes = [];
    on('POST', '/rest/v1/rpc/delete_my_account', 200, answer);
    assert.equal(await deleteMyAccount('pw'), answer);
    assert.ok(getSession(), `${answer} keeps the session`);
  }
  routes = [];
  on('POST', '/rest/v1/rpc/delete_my_account', 200, 'deleted');
  assert.equal(await deleteMyAccount('pw'), 'deleted');
  assert.deepEqual(sent('POST', '/rest/v1/rpc/delete_my_account').at(-1).body, { p_password: 'pw' });
  assert.equal(getSession(), null);
});

test('delete account: refused before anything is sent when another account is signed in now', async () => {
  signIn();
  on('POST', '/rest/v1/rpc/delete_my_account', 200, 'deleted');
  await assert.rejects(deleteMyAccount('pw', { userId: '22222222-2222-4222-8222-222222222222' }), (e) => e.status === 401);
  assert.equal(calls.length, 0);
  assert.equal(getSession().user.id, ME);
  assert.equal(await deleteMyAccount('pw', { userId: ME }), 'deleted');
  assert.equal(getSession(), null);
});

test('delete account: a switch while it was on its way does not sign out the other account', async () => {
  signIn();
  const OTHER = '22222222-2222-4222-8222-222222222222';
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method || 'GET' });
    if (!String(url).includes('/rpc/delete_my_account')) return new Response('{}', { status: 200 });
    // Another tab signs in as someone else while the answer is on its way.
    acceptSession({ accessToken: 'at2', refreshToken: 'rt2', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                    user: { id: OTHER, email: 'other@example.com' } });
    return new Response(JSON.stringify('deleted'), { status: 200 });
  };
  assert.equal(await deleteMyAccount('pw', { userId: ME }), 'deleted');
  assert.equal(getSession().user.id, OTHER);
});

// The token is taken after the account check: a refresh or a retry hands back
// whatever session is stored by then, which another tab may have switched.
const OTHER_SESSION = { accessToken: 'at-B', refreshToken: 'rt-B', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                        user: { id: '22222222-2222-4222-8222-222222222222', email: 'b@example.com' } };
const authOf = (init) => init.headers && init.headers.Authorization;

test('delete account: never sent with the token of an account signed in during a refresh', async () => {
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 10,
                  user: { id: ME, email: 'me@example.com' } });
  const seen = [];
  globalThis.fetch = async (url, init = {}) => {
    seen.push(`${url} ${authOf(init)}`);
    if (String(url).includes('grant_type=refresh_token')) {
      acceptSession(OTHER_SESSION); // another tab signs in as someone else meanwhile
      return new Response(JSON.stringify({ access_token: 'at-2', refresh_token: 'rt-2', expires_in: 3600,
                                           user: { id: ME, email: 'me@example.com' } }), { status: 200 });
    }
    return new Response(JSON.stringify('deleted'), { status: 200 });
  };
  await assert.rejects(deleteMyAccount('pw', { userId: ME }), (e) => e.status === 401);
  assert.ok(!seen.some((x) => x.includes('delete_my_account')), seen.join('\n'));
  assert.equal(getSession().user.id, OTHER_SESSION.user.id);
});

test('delete account: a 401 is never retried as an account signed in meanwhile', async () => {
  signIn();
  const seen = [];
  globalThis.fetch = async (url, init = {}) => {
    seen.push(`${url} ${authOf(init)}`);
    if (String(url).includes('delete_my_account')) {
      acceptSession(OTHER_SESSION);
      return new Response(JSON.stringify({ message: 'JWT expired' }), { status: 401 });
    }
    return new Response('{}', { status: 200 });
  };
  await assert.rejects(deleteMyAccount('pw', { userId: ME }), (e) => e.status === 401);
  assert.deepEqual(seen.filter((x) => x.includes('delete_my_account')), ['http://sb.test/rest/v1/rpc/delete_my_account Bearer at']);
  assert.equal(getSession().user.id, OTHER_SESSION.user.id);
});
