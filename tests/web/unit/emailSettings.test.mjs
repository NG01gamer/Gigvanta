// Which emails an account gets: its settings, the stop link and the address facts.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken, emailFacts } from '../../../website/js/api/auth.js';
import { GROUPS, getEmailSettings, setEmailSetting, stopEmails, isReservedAddress } from '../../../website/js/api/emailSettings.js';

const ME = '11111111-1111-4111-8111-111111111111';
const ADDRESSES = JSON.parse(readFileSync(fileURLToPath(new URL('../../../supabase/tests/fixtures/email_addresses.json', import.meta.url)), 'utf8'));

let calls = [];
let replies = [];
const reply = (status, body) => replies.push({ status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));

beforeEach(async () => {
  calls = [];
  replies = [];
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method || 'GET', headers: init.headers || {},
                 body: init.body ? JSON.parse(init.body) : undefined });
    const r = replies.shift() || { status: 200, body: [] };
    return new Response(r.body === undefined ? '' : JSON.stringify(r.body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  acceptSession({ accessToken: 'user-token', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@seznam.cz' } });
  calls = [];
});

test('the three groups, all on while nothing was saved', async () => {
  assert.deepEqual(GROUPS, ['applications', 'messages', 'account']);
  reply(200, []);
  assert.deepEqual(await getEmailSettings(), { applications: 'on', messages: 'on', account: 'on' });
  assert.equal(path(calls[0]), '/rest/v1/email_settings?select=applications,messages,account');
  assert.equal(calls[0].headers.Authorization, 'Bearer user-token');
  reply(200, [{ applications: 'off', messages: 'on', account: 'off' }]);
  assert.deepEqual(await getEmailSettings(), { applications: 'off', messages: 'on', account: 'off' });
});

test('one change is saved as one upsert of that group only', async () => {
  reply(201);
  await setEmailSetting('messages', 'off');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].method, 'POST');
  assert.ok(calls[0].url.endsWith('email_settings?on_conflict=user_id'), calls[0].url);
  assert.equal(calls[0].headers.Prefer, 'resolution=merge-duplicates,return=minimal');
  assert.deepEqual(calls[0].body, { messages: 'off' });
  assert.equal(calls[0].headers.Authorization, 'Bearer user-token');
  await assert.rejects(setEmailSetting('weekly', 'off'));
  await assert.rejects(setEmailSetting('messages', 'maybe'));
  assert.equal(calls.length, 1);
});

test('a stop link goes out with the anon key, never the signed-in token', async () => {
  reply(200, { group: 'all' });
  assert.deepEqual(await stopEmails('tok', 'all'), { group: 'all' });
  assert.equal(calls[0].method, 'POST');
  assert.equal(path(calls[0]), '/rest/v1/rpc/email_unsubscribe');
  assert.deepEqual(calls[0].body, { p_token: 'tok', p_group: 'all' });
  assert.equal(calls[0].headers.Authorization, 'Bearer anon');
  assert.notEqual(calls[0].headers.Authorization, 'Bearer user-token');
});

test('an address counts as proven only when a confirmation was sent to it', async () => {
  reply(200, { email: 'me@seznam.cz', email_confirmed_at: 'x', confirmation_sent_at: null, email_change_sent_at: null });
  assert.deepEqual(await emailFacts(), { email: 'me@seznam.cz', proven: false });
  assert.equal(path(calls[0]), '/auth/v1/user');
  assert.equal(calls[0].headers.Authorization, 'Bearer user-token');
  reply(200, { email: 'me@seznam.cz', email_confirmed_at: 'x', confirmation_sent_at: 'x', email_change_sent_at: null });
  assert.deepEqual(await emailFacts(), { email: 'me@seznam.cz', proven: true });
  reply(200, { email: 'me@seznam.cz', email_confirmed_at: 'x', confirmation_sent_at: null, email_change_sent_at: 'x' });
  assert.equal((await emailFacts()).proven, true);
  reply(200, { email: 'me@seznam.cz', email_confirmed_at: null, confirmation_sent_at: 'x', email_change_sent_at: null });
  assert.equal((await emailFacts()).proven, false);
});

test('a change still waiting for its confirmation does not prove the current address', async () => {
  reply(200, { email: 'me@seznam.cz', new_email: 'new@seznam.cz', email_confirmed_at: 'x', confirmation_sent_at: null,
    email_change_sent_at: 'x' });
  assert.equal((await emailFacts()).proven, false);
  reply(200, { email: 'me@seznam.cz', new_email: '', email_confirmed_at: 'x', confirmation_sent_at: null, email_change_sent_at: 'x' });
  assert.equal((await emailFacts()).proven, true);
  reply(200, { email: 'me@seznam.cz', new_email: 'new@seznam.cz', email_confirmed_at: 'x', confirmation_sent_at: 'x',
    email_change_sent_at: 'x' });
  assert.equal((await emailFacts()).proven, true);
});

test('reserved addresses: the same list as the server', () => {
  for (const row of ADDRESSES) assert.equal(isReservedAddress(row.email), row.reserved, row.email);
  assert.equal(isReservedAddress(''), true);
  assert.equal(isReservedAddress(null), true);
});
