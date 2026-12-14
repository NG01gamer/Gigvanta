import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import * as auth from '../../../website/js/api/auth.js';
import { takeAuthFragment } from '../../../website/js/core/router.js';
import { readFileSync } from 'node:fs';

let calls;
let replies;
let mem;

const gotrue = (id, email, n = 1) => ({
  access_token: `at-${id}-${n}`, refresh_token: `rt-${id}-${n}`, expires_in: 3600,
  expires_at: Math.floor(Date.now() / 1000) + 3600, user: { id, email },
});
const stored = () => (mem.has('gv.session') ? JSON.parse(mem.get('gv.session')) : null);

beforeEach(() => {
  calls = [];
  replies = [];
  mem = new Map();
  globalThis.localStorage = {
    getItem: (k) => (mem.has(k) ? mem.get(k) : null),
    setItem: (k, v) => mem.set(k, String(v)),
    removeItem: (k) => mem.delete(k),
  };
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method, body: init.body ? JSON.parse(init.body) : undefined,
                 auth: init.headers.Authorization });
    const r = replies.shift();
    if (!r) throw new TypeError('Failed to fetch');
    if (r.wait) await r.wait;
    return new Response(JSON.stringify(r.body ?? {}), { status: r.status || 200 });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => auth.accessToken(o) });
  auth.configureAuth({ siteUrl: 'https://example.test/Gigvanta/' });
});

test('sign-up sends a PKCE challenge and keeps the verifier here', async () => {
  replies.push({ body: { id: 'u1', email: 'a@b.cz' } }); // Confirm email on: a user, no session
  const r = await auth.signUp({ email: ' a@b.cz ', password: 'x'.repeat(8), fullName: ' Eva ', role: 'worker', birthYear: '2008' });
  assert.deepEqual(r, { needsConfirmation: true });
  const c = calls[0];
  assert.equal(c.url, 'http://sb.test/auth/v1/signup?redirect_to=https%3A%2F%2Fexample.test%2FGigvanta%2F');
  assert.deepEqual(c.body.data, { full_name: 'Eva', role: 'worker', birth_year: 2008 });
  assert.equal(c.body.code_challenge_method, 's256');
  assert.match(c.body.code_challenge, /^[A-Za-z0-9_-]{43}$/);
  const pkce = JSON.parse(mem.get('gv.pkce'));
  assert.ok(pkce.verifier.length >= 43 && pkce.verifier.length <= 128);
  assert.equal(pkce.email, 'a@b.cz');
  assert.ok(pkce.until > Date.now() + 23 * 3600e3);
  assert.equal(stored(), null);

  // The confirm link comes back with ?code=…: only this verifier can exchange it.
  replies.push({ body: gotrue('u1', 'a@b.cz') });
  const x = await auth.exchangeCode('the-code');
  assert.equal(x.kind, 'signedIn');
  assert.deepEqual(calls[1].body, { auth_code: 'the-code', code_verifier: pkce.verifier });
  assert.match(calls[1].url, /token\?grant_type=pkce$/);
  assert.equal(stored().user.id, 'u1');
  assert.equal(mem.has('gv.pkce'), false);
});

test('an employer sign-up leaves out the birth year; a session signs in at once', async () => {
  replies.push({ body: gotrue('e1', 'e@b.cz') }, { body: {} }); // my_suspension: not suspended
  const r = await auth.signUp({ email: 'e@b.cz', password: 'x'.repeat(8), fullName: 'Firma', role: 'employer' });
  assert.deepEqual(r, { needsConfirmation: false });
  assert.deepEqual(calls[0].body.data, { full_name: 'Firma', role: 'employer' });
  assert.match(calls[1].url, /\/rest\/v1\/rpc\/my_suspension$/);
  assert.equal(calls[1].auth, 'Bearer at-e1-1', 'asked as the new session');
  assert.equal(stored().user.id, 'e1');
  assert.equal(mem.has('gv.pkce'), false);
});

test('a code without this browser\'s verifier signs nobody in', async () => {
  const r = await auth.exchangeCode('someone-elses-code');
  assert.deepEqual(r, { kind: 'confirmedSignIn' });
  assert.equal(calls.length, 0);
  assert.equal(stored(), null);
  mem.set('gv.pkce', JSON.stringify({ verifier: 'v'.repeat(64), email: 'a@b.cz', until: Date.now() - 1 }));
  assert.deepEqual(await auth.exchangeCode('c'), { kind: 'confirmedSignIn' });
  assert.equal(calls.length, 0, 'an expired verifier is not used');
  mem.set('gv.pkce', JSON.stringify({ verifier: 'v'.repeat(64), email: 'a@b.cz', until: Date.now() + 1000 }));
  replies.push({ status: 404, body: { error_code: 'flow_state_not_found', msg: 'invalid flow state' } });
  assert.deepEqual(await auth.exchangeCode('c'), { kind: 'confirmedSignIn' });
  assert.equal(stored(), null);
  assert.equal(mem.has('gv.pkce'), false);
});

test('an exchange never silently replaces another account', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('other', 'other@b.cz'))));
  mem.set('gv.pkce', JSON.stringify({ verifier: 'v'.repeat(64), email: 'a@b.cz', until: Date.now() + 1000 }));
  replies.push({ body: gotrue('u1', 'a@b.cz') });
  const r = await auth.exchangeCode('c');
  assert.equal(r.kind, 'askReplace');
  assert.equal(r.currentEmail, 'other@b.cz');
  assert.equal(stored().user.id, 'other');
  auth.acceptSession(r.session);
  assert.equal(stored().user.id, 'u1');
});

test('tokens in a link fragment are never stored, and their session is ended once', async () => {
  replies.push({ status: 204 });
  const r = await auth.consumeAuthFragment('#access_token=a&refresh_token=b&expires_in=3600&type=signup');
  assert.deepEqual(r, { kind: 'confirmedSignIn' });
  assert.equal(stored(), null);
  assert.equal(calls.length, 1, 'exactly one call: the logout');
  assert.equal(calls[0].method, 'POST');
  assert.equal(calls[0].url, 'http://sb.test/auth/v1/logout?scope=local');
  assert.equal(calls[0].auth, 'Bearer a', "with the link's own access token");

  // A failed logout changes nothing (the server is down, or the token already expired).
  calls = [];
  replies.push({ status: 401, body: { error_code: 'bad_jwt' } });
  assert.equal((await auth.consumeAuthFragment('#access_token=r1&refresh_token=b&type=recovery')).kind, 'confirmedSignIn');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].auth, 'Bearer r1');
  calls = [];
  assert.equal((await auth.consumeAuthFragment('#access_token=r2&refresh_token=b&type=magiclink')).kind, 'confirmedSignIn',
    'offline: still no error');
  assert.equal(calls.length, 1);
  assert.equal(stored(), null);

  // Errors and messages carry no session: nothing is sent.
  calls = [];
  const e = await auth.consumeAuthFragment('#error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid');
  assert.deepEqual(e, { kind: 'error', code: 'otp_expired', text: 'Email link is invalid' });
  assert.deepEqual(await auth.consumeAuthFragment('#message=Confirmation+link+accepted'),
    { kind: 'message', text: 'Confirmation link accepted' });
  assert.equal(calls.length, 0);
});

test('a link fragment with tokens leaves the address bar at once, before anything awaits', () => {
  const replaced = [];
  const hist = { replaceState: (st, title, url) => replaced.push(url) };
  const loc = { pathname: '/Gigvanta/', search: '', hash: '#access_token=a&refresh_token=b&type=recovery' };
  // Synchronous: the address is clean when it returns, with nothing awaited.
  const held = takeAuthFragment(loc, hist);
  assert.equal(held, '#access_token=a&refresh_token=b&type=recovery');
  assert.deepEqual(replaced, ['/Gigvanta/#/']);
  // A screen, an error or a message holds no token: the router handles those as before.
  for (const hash of ['#/jobs', '#error=access_denied&error_code=otp_expired', '#message=ok', '']) {
    assert.equal(takeAuthFragment({ ...loc, hash }, hist), null, hash);
  }
  assert.equal(replaced.length, 1);
});

test('main.js takes the fragment out first, before any other statement runs', () => {
  const src = readFileSync(new URL('../../../website/js/main.js', import.meta.url), 'utf8');
  const code = src.split('\n').filter((l) => l.trim() && !/^\s*(\/\/|import\s)/.test(l));
  assert.equal(code[0], 'const AUTH_FRAGMENT = takeAuthFragment(location, history);');
  assert.match(src, /authFragment: AUTH_FRAGMENT/);
});

test('an email-change link ends its own session and re-reads the user with the existing one', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'old@b.cz'))));
  replies.push({ status: 204 }, { body: { id: 'u1', email: 'new@b.cz' } });
  const r = await auth.consumeAuthFragment('#access_token=evil&refresh_token=evil&type=email_change');
  assert.deepEqual(r, { kind: 'emailChange' });
  const logouts = calls.filter((c) => /logout\?scope=local$/.test(c.url));
  assert.deepEqual(logouts.map((c) => c.auth), ['Bearer evil'], 'exactly one logout, with the link\'s token');
  const read = calls.find((c) => c.method === 'GET');
  assert.equal(read.auth, 'Bearer at-u1-1', 'the stored token, not the one in the link');
  assert.equal(stored().user.email, 'new@b.cz');
  assert.equal(stored().accessToken, 'at-u1-1');
});

test('one refresh for many callers; a refused refresh signs out', async () => {
  const s = auth.toSession(gotrue('u1', 'a@b.cz'));
  s.expiresAt = Math.floor(Date.now() / 1000) + 30;
  mem.set('gv.session', JSON.stringify(s));
  replies.push({ body: gotrue('u1', 'a@b.cz', 2) });
  const [a, b] = await Promise.all([auth.accessToken(), auth.accessToken()]);
  assert.equal(a, 'at-u1-2');
  assert.equal(b, 'at-u1-2');
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].body, { refresh_token: 'rt-u1-1' });
  assert.equal(stored().refreshToken, 'rt-u1-2');
  assert.equal(await auth.accessToken(), 'at-u1-2', 'fresh: no second refresh');
  assert.equal(calls.length, 1);

  replies.push({ status: 400, body: { error_code: 'refresh_token_not_found', msg: 'Invalid Refresh Token' } });
  assert.equal(await auth.accessToken({ forceRefresh: true }), null);
  assert.equal(stored(), null);
});

test('a refresh that fails on the network keeps the session', async () => {
  const s = auth.toSession(gotrue('u1', 'a@b.cz'));
  s.expiresAt = Math.floor(Date.now() / 1000) + 10;
  mem.set('gv.session', JSON.stringify(s));
  assert.equal(await auth.accessToken(), 'at-u1-1');
  assert.equal(stored().refreshToken, 'rt-u1-1');
});

test('sign out ends this session only and forgets it', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
  const seen = [];
  const off = auth.onSessionChange((sess) => seen.push(sess));
  replies.push({ status: 204 });
  await auth.signOut();
  off();
  assert.equal(stored(), null);
  assert.match(calls[0].url, /logout\?scope=local$/);
  assert.equal(calls[0].auth, 'Bearer at-u1-1');
  assert.deepEqual(seen, [null]);
});

test('signing out while a refresh is on its way stays signed out', async () => {
  const s = auth.toSession(gotrue('u1', 'a@b.cz'));
  s.expiresAt = Math.floor(Date.now() / 1000) - 10; // left signed in for over an hour
  mem.set('gv.session', JSON.stringify(s));
  let answer;
  replies.push({ body: gotrue('u1', 'a@b.cz', 2), wait: new Promise((r) => { answer = r; }) });
  replies.push({ status: 204 }, { status: 204 });
  const token = auth.accessToken();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(calls.length, 1, 'the refresh is on its way');
  const out = auth.signOut();
  assert.equal(stored(), null, 'signed out at once');
  answer();
  assert.equal(await token, null, 'the late answer gives no token');
  await out;
  assert.equal(stored(), null, 'the late answer does not sign in again');
  const logouts = calls.filter((c) => /logout\?scope=local$/.test(c.url)).map((c) => c.auth);
  assert.ok(logouts.includes('Bearer at-u1-2'), 'the new session is ended too');
});

test('a refresh that comes back after another account signed in keeps that account', async () => {
  const s = auth.toSession(gotrue('u1', 'a@b.cz'));
  s.expiresAt = Math.floor(Date.now() / 1000) - 10;
  mem.set('gv.session', JSON.stringify(s));
  let answer;
  replies.push({ body: gotrue('u1', 'a@b.cz', 2), wait: new Promise((r) => { answer = r; }) });
  replies.push({ status: 204 });
  const token = auth.accessToken();
  await new Promise((r) => setTimeout(r, 0));
  const other = auth.toSession(gotrue('u2', 'b@b.cz'));
  mem.set('gv.session', JSON.stringify(other)); // another tab signed in as someone else
  answer();
  assert.equal(await token, 'at-u2-1');
  assert.equal(stored().user.id, 'u2');
  assert.equal(calls[1].auth, 'Bearer at-u1-2', 'the orphaned new session is ended');
});

test('changing the password or email sends the bot check token with the password sign-in', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
  replies.push({ body: gotrue('u1', 'a@b.cz', 2) }, { status: 204 }, { body: { id: 'u1', email: 'a@b.cz' } });
  await auth.changePassword('old-pass-1', 'new-pass-2', { captchaToken: 'tok-1' });
  assert.match(calls[0].url, /token\?grant_type=password$/);
  assert.deepEqual(calls[0].body, { email: 'a@b.cz', password: 'old-pass-1', gotrue_meta_security: { captcha_token: 'tok-1' } });
  assert.deepEqual(calls[2].body, { password: 'new-pass-2' });

  calls = [];
  replies.push({ body: gotrue('u1', 'a@b.cz', 3) }, { status: 204 }, { body: { id: 'u1', email: 'a@b.cz', new_email: 'n@b.cz' } });
  assert.deepEqual(await auth.changeEmail('n@b.cz', 'new-pass-2', { captchaToken: 'tok-2' }), { pending: true });
  assert.deepEqual(calls[0].body, { email: 'a@b.cz', password: 'new-pass-2', gotrue_meta_security: { captcha_token: 'tok-2' } });

  // No check shown (no site key, or it could not load): sent without a token, as signIn does.
  calls = [];
  replies.push({ body: gotrue('u1', 'a@b.cz', 4) }, { status: 204 }, { body: { id: 'u1', email: 'a@b.cz' } });
  await auth.changePassword('new-pass-2', 'new-pass-3');
  assert.deepEqual(calls[0].body, { email: 'a@b.cz', password: 'new-pass-2' });
});

test('changing the password or email for an account that is no longer signed in sends nothing', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u2', 'b@b.cz'))));
  await assert.rejects(auth.changePassword('pass-1', 'pass-2', { userId: 'u1' }), (e) => e.status === 401);
  await assert.rejects(auth.changeEmail('n@b.cz', 'pass-1', { userId: 'u1' }), (e) => e.status === 401);
  assert.equal(calls.length, 0);
  assert.equal(stored().user.id, 'u2');

  // The same account: it goes ahead.
  replies.push({ body: gotrue('u2', 'b@b.cz', 2) }, { status: 204 }, { body: { id: 'u2', email: 'b@b.cz' } });
  await auth.changePassword('pass-1', 'pass-2', { userId: 'u2' });
  assert.equal(calls.length, 3);
});

// The password check is on its way while another tab signs out, or signs in as
// someone else: the change still goes through for the account it started for,
// but that account is never signed in here again.
for (const [label, elsewhere, after] of [
  ['a sign-out', () => mem.delete('gv.session'), null],
  ['another account signing in', () => mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u2', 'b@b.cz')))), 'u2'],
]) {
  test(`a password change whose check comes back after ${label} elsewhere keeps that`, async () => {
    mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
    let answer;
    replies.push({ body: gotrue('u1', 'a@b.cz', 2), wait: new Promise((r) => { answer = r; }) },
                 { body: { id: 'u1', email: 'a@b.cz' } }, { status: 204 });
    const done = auth.changePassword('pass-1', 'pass-2', { userId: 'u1' });
    await new Promise((r) => setTimeout(r, 0));
    assert.equal(calls.length, 1, 'the password check is on its way');
    elsewhere();
    answer();
    await done;
    assert.equal(stored() && stored().user.id, after);
    assert.equal(calls[1].method, 'PUT');
    assert.equal(calls[1].auth, 'Bearer at-u1-2', 'the change is made with the new tokens');
    assert.deepEqual(calls[1].body, { password: 'pass-2' });
    assert.match(calls[2].url, /logout\?scope=local$/);
    assert.equal(calls[2].auth, 'Bearer at-u1-2', 'the new session nobody keeps is ended');
    assert.equal(calls.length, 3);
  });

  test(`an email change whose check comes back after ${label} elsewhere keeps that`, async () => {
    mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
    let answer;
    replies.push({ body: gotrue('u1', 'a@b.cz', 2), wait: new Promise((r) => { answer = r; }) },
                 { body: { id: 'u1', email: 'n@b.cz' } }, { status: 204 });
    const done = auth.changeEmail('n@b.cz', 'pass-1', { userId: 'u1' });
    await new Promise((r) => setTimeout(r, 0));
    elsewhere();
    answer();
    assert.deepEqual(await done, { pending: false });
    assert.equal(stored() && stored().user.id, after);
    if (after) assert.equal(stored().user.email, 'b@b.cz');
    assert.equal(calls[1].auth, 'Bearer at-u1-2');
    assert.deepEqual(calls[1].body, { email: 'n@b.cz' });
    assert.equal(calls[2].auth, 'Bearer at-u1-2', 'the new session nobody keeps is ended');
  });
}

// The same account's session is refreshed (by another tab, or a poll here) while
// the password check is on its way. GoTrue ends every other session when the
// password changes, so the new session must be the one kept, or the person who
// just changed their password would be signed out everywhere.
test('a password change whose check comes back after the same account refreshed keeps the person signed in', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
  let answer;
  replies.push({ body: gotrue('u1', 'a@b.cz', 3), wait: new Promise((r) => { answer = r; }) },
               { status: 204 }, { status: 204 }, { body: { id: 'u1', email: 'a@b.cz' } });
  const done = auth.changePassword('pass-1', 'pass-2', { userId: 'u1' });
  await new Promise((r) => setTimeout(r, 0));
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz', 2)))); // rotated elsewhere
  answer();
  await done;
  assert.equal(stored().user.id, 'u1');
  assert.equal(stored().accessToken, 'at-u1-3', 'the new session is kept');
  const ended = calls.filter((c) => /logout\?scope=local$/.test(c.url)).map((c) => c.auth).sort();
  assert.deepEqual(ended, ['Bearer at-u1-1', 'Bearer at-u1-2'], 'the rotated and the old session are ended');
  const put = calls.find((c) => c.method === 'PUT');
  assert.equal(put.auth, 'Bearer at-u1-3');
  assert.deepEqual(put.body, { password: 'pass-2' });
});

test('an email change that is done at once updates the stored address', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
  replies.push({ body: gotrue('u1', 'a@b.cz', 2) }, { status: 204 }, { body: { id: 'u1', email: 'n@b.cz' } });
  assert.deepEqual(await auth.changeEmail('n@b.cz', 'pass-1', { userId: 'u1' }), { pending: false });
  assert.equal(stored().accessToken, 'at-u1-2');
  assert.equal(stored().user.email, 'n@b.cz');
  assert.equal(calls[1].auth, 'Bearer at-u1-1', 'the old session is ended');
});

test('a token asked for one account is never another account\'s', async () => {
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u1', 'a@b.cz'))));
  assert.equal(await auth.accessToken({ asUser: 'u1' }), 'at-u1-1');
  assert.equal(await auth.accessToken({ asUser: 'u2' }), null);

  // A's token needs a refresh; another tab signs in as B while it is on its way.
  const s = auth.toSession(gotrue('u1', 'a@b.cz'));
  s.expiresAt = Math.floor(Date.now() / 1000) - 10;
  mem.set('gv.session', JSON.stringify(s));
  let answer;
  replies.push({ body: gotrue('u1', 'a@b.cz', 2), wait: new Promise((r) => { answer = r; }) }, { status: 204 });
  const token = auth.accessToken({ asUser: 'u1' });
  await new Promise((r) => setTimeout(r, 0));
  mem.set('gv.session', JSON.stringify(auth.toSession(gotrue('u2', 'b@b.cz'))));
  answer();
  assert.equal(await token, null);
  assert.equal(stored().user.id, 'u2');

  // Someone else's session that needs a refresh is not refreshed for it.
  const b = auth.toSession(gotrue('u2', 'b@b.cz'));
  b.expiresAt = Math.floor(Date.now() / 1000) - 10;
  mem.set('gv.session', JSON.stringify(b));
  calls = [];
  assert.equal(await auth.accessToken({ asUser: 'u1', forceRefresh: true }), null);
  assert.equal(calls.length, 0);
});

test('a suspended account\'s sign-in is refused with the contact address on the error', async () => {
  replies.push({ status: 400, body: { code: 400, error_code: 'user_banned', msg: 'User is banned' } },
               { body: 'pomoc@example.org' });
  await assert.rejects(auth.signIn('a@b.cz', 'pass-1'), (err) => err.code === 'user_banned' && err.contact === 'pomoc@example.org');
  assert.equal(stored(), null);
  assert.match(calls[1].url, /\/rest\/v1\/rpc\/suspension_contact$/);
  assert.equal(calls[1].auth, 'Bearer anon', 'asked signed out');
  // A wrong password asks nothing more.
  calls = [];
  replies.push({ status: 400, body: { error_code: 'invalid_credentials', msg: 'Invalid login credentials' } });
  await assert.rejects(auth.signIn('a@b.cz', 'nope'), (err) => err.code === 'invalid_credentials' && !('contact' in err));
  assert.equal(calls.length, 1);
});

test('an email link\'s page goes on when the logout never answers', async () => {
  replies.push({ status: 204, wait: new Promise(() => {}) });   // never answers
  const t0 = Date.now();
  const r = await auth.consumeAuthFragment('#access_token=a&refresh_token=b&expires_in=3600&type=signup');
  const took = Date.now() - t0;
  assert.deepEqual(r, { kind: 'confirmedSignIn' });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].auth, 'Bearer a');
  assert.ok(took >= auth.LINK_LOGOUT_WAIT_MS - 50 && took < auth.LINK_LOGOUT_WAIT_MS + 1500, `took ${took} ms`);
  assert.equal(stored(), null);
});

// Last: it asks rpc/suspension_contact, whose answer the page then keeps.
test('a sign-up whose session belongs to a suspended account is signed out and refused with the contact', async () => {
  replies.push({ body: gotrue('s1', 's@b.cz') },
               { body: { until: null, reason: 'spam', contact: 'pomoc@example.org' } }, // my_suspension
               { status: 204, body: {} }); // logout?scope=local
  await assert.rejects(
    auth.signUp({ email: 's@b.cz', password: 'x'.repeat(8), fullName: 'Eva', role: 'worker', birthYear: '1990' }),
    (err) => err.code === 'user_banned' && err.contact === 'pomoc@example.org');
  assert.equal(stored(), null, 'nothing is stored');
  assert.match(calls[1].url, /\/rest\/v1\/rpc\/my_suspension$/);
  assert.match(calls[2].url, /\/auth\/v1\/logout\?scope=local$/);
  assert.equal(calls[2].auth, 'Bearer at-s1-1');
  assert.equal(mem.has('gv.pkce'), false);

  // Without a contact in the answer, the website's contact is asked for (signed out).
  calls = [];
  replies.push({ body: gotrue('s2', 't@b.cz') }, { body: { until: null, reason: null, contact: null } },
               { status: 204, body: {} }, { body: 'pomoc@example.org' });
  await assert.rejects(auth.signUp({ email: 't@b.cz', password: 'x'.repeat(8), fullName: 'Eva', role: 'worker' }),
    (err) => err.code === 'user_banned' && err.contact === 'pomoc@example.org');
  assert.equal(stored(), null);
});
