// api/messages.js: the inbox, a thread, sending, marking read and starting a chat.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { openConversation, orderedPair, inbox, thread, send, markRead, conversation, forgetBlocks }
  from '../../../website/js/api/messages.js';

const ME = '11111111-1111-4111-8111-111111111111';
const LOW = '00000000-0000-4000-8000-000000000001';
const HIGH = 'ffffffff-0000-4000-8000-000000000001';
const JOB = '22222222-2222-4222-8222-222222222222';
const CONV = '33333333-3333-4333-8333-333333333333';

let calls = [];
let routes = [];
/** on(method, pathPrefix, status, body | (call) => body): the first matching route answers; once: used once. */
const on = (method, prefix, status, body, { once = false, headers } = {}) => routes.push({ method, prefix, status, body, once, headers });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));

beforeEach(async () => {
  calls = [];
  routes = [];
  forgetBlocks();
  globalThis.fetch = async (url, init = {}) => {
    const c = { url: String(url), method: init.method || 'GET', body: init.body ? JSON.parse(init.body) : undefined };
    calls.push(c);
    const i = routes.findIndex((r) => r.method === c.method && path(c).startsWith(r.prefix));
    if (i < 0) return new Response('[]', { status: 200 });
    const r = routes[i];
    if (r.once) routes.splice(i, 1);
    const body = typeof r.body === 'function' ? r.body(c) : r.body;
    return new Response(body === undefined ? '' : JSON.stringify(body), { status: r.status, headers: r.headers });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
  calls = [];
});

const posts = (prefix) => calls.filter((c) => c.method === 'POST' && path(c).startsWith(prefix));

test('the pair is stored lower id first', () => {
  assert.deepEqual(orderedPair(ME, LOW), [LOW, ME]);
  assert.deepEqual(orderedPair(ME, HIGH), [ME, HIGH]);
  assert.deepEqual(orderedPair(HIGH.toUpperCase(), ME), [ME, HIGH]);
});

test('an existing conversation is used without asking contact_check', async () => {
  on('GET', '/rest/v1/conversations', 200, [{ id: CONV }]);
  assert.deepEqual(await openConversation(LOW, JOB), { conversationId: CONV });
  assert.equal(path(calls[0]), `/rest/v1/conversations?select=id&user_a=eq.${LOW}&user_b=eq.${ME}&job_id=eq.${JOB}&former_job_id=is.null`);
  assert.equal(calls.length, 1);
  await openConversation(HIGH, null);
  assert.equal(path(calls[1]), `/rest/v1/conversations?select=id&user_a=eq.${ME}&user_b=eq.${HIGH}&job_id=is.null&former_job_id=is.null`);
});

test('contact_check refusals come back as their sentence key, and nothing is made', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: 'minor_contact' });
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'refusal.minor_contact' });
  assert.deepEqual(posts('/rest/v1/rpc/contact_check')[0].body, { p_other: LOW });
  assert.equal(posts('/rest/v1/conversations').length, 0);
});

test('a 429 from contact_check is about starting chats', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 429, { code: 'PT429', hint: 'rate_limit', message: '…' });
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'refusal.contact_rate_limit' });
});

test('allowed: the conversation is made with the ordered pair', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: null });
  on('POST', '/rest/v1/conversations', 201, [{ id: CONV }]);
  assert.deepEqual(await openConversation(HIGH, JOB), { conversationId: CONV });
  assert.deepEqual(posts('/rest/v1/conversations')[0].body, { user_a: ME, user_b: HIGH, job_id: JOB });
});

test('a 403 with an empty body asks contact_check again for the reason', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: null }, { once: true });
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: 'restricted' });
  on('POST', '/rest/v1/conversations', 403, []);
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'refusal.restricted' });
  assert.equal(posts('/rest/v1/rpc/contact_check').length, 2);
});

test('an account that is not there, or a reason the website does not know, from contact_check', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: 'unavailable' }, { once: true });
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'refusal.unavailable' });
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: 'a_reason_from_later' }, { once: true });
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'error.conversation' });
  assert.equal(posts('/rest/v1/conversations').length, 0, 'nothing is made');
});

test('the daily limit on new chats between young people is named', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 429, { code: 'PT429', hint: 'rate_limit', details: 'minor_chat', message: '…' });
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'refusal.minor_chat_rate_limit' });
});

test('a 403 whose header the page can read gives its reason without asking again', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: null });
  on('POST', '/rest/v1/conversations', 403, [], { headers: { 'X-Gigvanta-Refusal': 'unavailable' } });
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'refusal.unavailable' });
  assert.equal(posts('/rest/v1/rpc/contact_check').length, 1);
});

test('a 403 with no reason to be had is the conversation sentence', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: null });
  on('POST', '/rest/v1/conversations', 403, []);
  assert.deepEqual(await openConversation(LOW, null), { refusalKey: 'error.conversation' });
});

test('a 409 means it was made meanwhile: it is looked up again', async () => {
  on('GET', '/rest/v1/conversations', 200, [], { once: true });
  on('GET', '/rest/v1/conversations', 200, [{ id: CONV }]);
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: null });
  on('POST', '/rest/v1/conversations', 409, { code: '23505', message: 'duplicate' });
  assert.deepEqual(await openConversation(LOW, null), { conversationId: CONV });
});

test('other failures are thrown for the caller to explain', async () => {
  on('POST', '/rest/v1/rpc/contact_check', 200, { refusal: null });
  on('POST', '/rest/v1/conversations', 500, { message: 'boom' });
  await assert.rejects(openConversation(LOW, null), (e) => e.status === 500);
});

test('inbox: newest first, names and job titles, unread counts, blocked people left out', async () => {
  const C2 = '44444444-4444-4444-8444-444444444444';
  const C3 = '55555555-5555-4555-8555-555555555555';
  const MINE_BLOCKED = '66666666-6666-4666-8666-666666666666';
  const REPORTED = '77777777-7777-4777-8777-777777777777';
  on('GET', '/rest/v1/conversations', 200, [
    { id: CONV, user_a: LOW, user_b: ME, job_id: JOB, minor_adult: true,
      messages: [{ id: REPORTED, body: 'zavolej', sender_id: LOW }, { id: 'm1', body: 'Ahoj', sender_id: LOW }] },
    { id: C2, user_a: ME, user_b: HIGH, job_id: null, messages: [] },
    { id: C3, user_a: ME, user_b: MINE_BLOCKED, job_id: null, messages: [] },
  ]);
  on('GET', '/rest/v1/messages', 200, [{ conversation_id: CONV }, { conversation_id: CONV }]);
  on('GET', '/rest/v1/reports', 200, [{ target_id: REPORTED }]);
  on('GET', '/rest/v1/blocked_users', 200, [{ blocked_id: MINE_BLOCKED }]);
  on('POST', '/rest/v1/rpc/is_blocked', 200, (c) => c.body.b === HIGH);
  on('GET', '/rest/v1/profiles', 200, [{ id: LOW, display_name: 'Eva' }]);
  on('GET', '/rest/v1/jobs', 200, [{ id: JOB, title: 'Pes' }]);
  const list = await inbox();
  assert.equal(list.length, 1);
  assert.equal(list[0].conversation.id, CONV);
  assert.equal(list[0].conversation.messages, undefined);
  assert.equal(list[0].other.display_name, 'Eva');
  assert.deepEqual(list[0].job, { id: JOB, title: 'Pes' });
  assert.equal(list[0].last.id, 'm1', 'a reported message is never the preview');
  assert.equal(list[0].unread, 2);
  assert.equal(list.hiddenByMyBlocks, 1);
  const conv = calls.find((c) => path(c).startsWith('/rest/v1/conversations'));
  assert.match(path(conv), /select=\*,messages\(id,body,sender_id,created_at,read\)&messages\.order=created_at\.desc&messages\.limit=5&order=last_message_at\.desc/);
  const unread = calls.find((c) => path(c).startsWith('/rest/v1/messages'));
  assert.equal(path(unread), `/rest/v1/messages?select=conversation_id&read=eq.false&sender_id=neq.${ME}&limit=1000`);
  // The block answers are remembered for a while.
  const asked = posts('/rest/v1/rpc/is_blocked').length;
  await inbox();
  assert.equal(posts('/rest/v1/rpc/is_blocked').length, asked);
});

test('one conversation with whether either side blocked the other', async () => {
  on('GET', '/rest/v1/conversations', 200, [{ id: CONV, user_a: ME, user_b: HIGH, job_id: null }]);
  on('GET', '/rest/v1/profiles', 200, [{ id: HIGH, display_name: 'Petr' }]);
  on('POST', '/rest/v1/rpc/is_blocked', 200, true);
  const c = await conversation(CONV);
  assert.equal(c.other.display_name, 'Petr');
  assert.equal(c.blocked, true);
  assert.equal(c.job, null);
  routes = [];
  assert.equal(await conversation(CONV), null);
});

test('thread, send and mark read', async () => {
  on('GET', '/rest/v1/messages', 200, [{ id: 'm1' }]);
  assert.deepEqual(await thread(CONV), [{ id: 'm1' }]);
  assert.equal(path(calls[0]), `/rest/v1/messages?select=*&conversation_id=eq.${CONV}&order=created_at.asc,id.asc&limit=1000`);
  await thread(CONV, { after: '2026-12-07T10:00:00+00:00' });
  assert.match(path(calls[1]), /created_at=gte\.2026-12-07T10:00:00\+00:00$/);
  assert.match(calls[1].url, /created_at=gte\.2026-12-07T10%3A00%3A00%2B00%3A00/, 'the + is encoded');

  on('POST', '/rest/v1/messages', 201, [{ id: 'm2', body: 'Ahoj' }]);
  assert.deepEqual(await send(CONV, 'Ahoj'), { id: 'm2', body: 'Ahoj' });
  assert.deepEqual(posts('/rest/v1/messages')[0].body, { conversation_id: CONV, body: 'Ahoj' });

  on('POST', '/rest/v1/messages', 429, { code: 'PT429', hint: 'rate_limit' });
  routes.splice(routes.findIndex((r) => r.status === 201), 1);
  await assert.rejects(send(CONV, 'Ahoj'), (e) => e.status === 429);

  calls = [];
  await markRead(CONV);
  const patches = calls.filter((c) => c.method === 'PATCH').map(path).sort();
  assert.deepEqual(patches, [
    `/rest/v1/messages?conversation_id=eq.${CONV}&sender_id=neq.${ME}&read=eq.false`,
    `/rest/v1/notifications?user_id=eq.${ME}&kind=eq.message&link_id=eq.${CONV}&read=eq.false`,
  ]);
});
