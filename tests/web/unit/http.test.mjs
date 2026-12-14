import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure, rest, rpc, authRequest, ApiError } from '../../../website/js/api/http.js';

const ALLOWED = new Set(['apikey', 'authorization', 'content-type', 'prefer', 'range']);
let calls = [];
let replies = [];

function reply(status, body, headers = {}) {
  replies.push({ status, body, headers });
}

beforeEach(() => {
  calls = [];
  replies = [];
  globalThis.fetch = async (url, init = {}) => {
    const headers = Object.fromEntries(Object.entries(init.headers || {}).map(([k, v]) => [k.toLowerCase(), v]));
    calls.push({ url: String(url), method: init.method || 'GET', headers, body: init.body });
    const r = replies.shift();
    if (!r) throw new TypeError('Failed to fetch');
    const text = r.body === undefined ? '' : typeof r.body === 'string' ? r.body : JSON.stringify(r.body);
    return new Response(r.status === 204 ? null : text, { status: r.status, headers: r.headers });
  };
  let n = 1;
  configure({
    url: 'http://sb.test',
    anonKey: 'anon',
    getToken: async ({ forceRefresh } = {}) => {
      if (forceRefresh) n += 1;
      return `tok-${n}`;
    },
  });
});

test('count comes from content-range', async () => {
  reply(200, [{ id: 1 }], { 'Content-Range': '0-19/57' });
  const r = await rest('GET', 'jobs', { query: { select: 'id', limit: 20 }, count: true });
  assert.equal(r.count, 57);
  assert.deepEqual(r.data, [{ id: 1 }]);
  assert.equal(calls[0].url, 'http://sb.test/rest/v1/jobs?select=id&limit=20');
  assert.match(calls[0].headers.prefer, /count=exact/);
  assert.equal(calls[0].headers.authorization, 'Bearer tok-1');
  assert.equal(calls[0].headers.apikey, 'anon');
  reply(200, [], { 'Content-Range': '*/0' });
  assert.equal((await rest('GET', 'jobs?select=id', { count: true, query: { limit: 1 } })).count, 0);
  assert.equal(calls[1].url, 'http://sb.test/rest/v1/jobs?select=id&limit=1');
});

test('postgrest error becomes ApiError', async () => {
  reply(403, { code: '42501', hint: 'blocked', message: 'x', details: 'd' });
  await assert.rejects(rest('PATCH', 'applications?id=eq.1', { body: { status: 'accepted' } }), (err) => {
    assert.ok(err instanceof ApiError);
    assert.equal(err.status, 403);
    assert.equal(err.hint, 'blocked');
    assert.equal(err.code, '42501');
    assert.equal(err.details, 'd');
    assert.equal(err.message, 'x');
    return true;
  });
  reply(403, []);
  await assert.rejects(rest('POST', 'conversations', { body: {} }), (err) => err.status === 403 && Array.isArray(err.body));
  reply(422, { code: 422, error_code: 'user_already_exists', msg: 'User already registered' });
  await assert.rejects(authRequest('POST', 'signup', {}), (err) => err.status === 422 && err.code === 'user_already_exists'
    && err.message === 'User already registered');
});

test('a suspended account\'s refused write carries the contact address, asked once per page', async () => {
  reply(403, { code: '42501', hint: 'suspended', message: 'your account is suspended' });
  reply(500, { message: 'down' }); // the first ask fails: nothing is kept, the next refusal asks again
  await assert.rejects(rpc('send_message', { p_body: 'x' }), (err) => err.hint === 'suspended' && err.contact === null);
  assert.equal(calls[1].url, 'http://sb.test/rest/v1/rpc/suspension_contact');
  assert.equal(calls[1].headers.authorization, 'Bearer anon');
  reply(403, { code: '42501', hint: 'suspended', message: 'x' });
  reply(200, 'pomoc@example.org');
  await assert.rejects(rest('POST', 'posts', { body: { body: 'x' } }), (err) => err.contact === 'pomoc@example.org');
  reply(403, { code: '42501', hint: 'suspended', message: 'x' });
  await assert.rejects(rest('PATCH', 'profiles?id=eq.1', { body: { bio: 'x' } }), (err) => err.contact === 'pomoc@example.org');
  assert.equal(calls.length, 5, 'the address is asked for once it was found');
  // Other refusals ask nothing.
  reply(403, { code: '42501', hint: 'blocked', message: 'x' });
  await assert.rejects(rest('POST', 'messages', { body: {} }), (err) => err.hint === 'blocked' && !('contact' in err));
  assert.equal(calls.length, 6);
});

test('401 refreshes once then retries', async () => {
  reply(401, { message: 'JWT expired' });
  reply(200, [{ ok: true }]);
  const r = await rest('GET', 'profiles');
  assert.deepEqual(r.data, [{ ok: true }]);
  assert.equal(calls.length, 2);
  assert.equal(calls[0].headers.authorization, 'Bearer tok-1');
  assert.equal(calls[1].headers.authorization, 'Bearer tok-2');
  reply(401, { message: 'JWT expired' });
  reply(401, { message: 'JWT expired' });
  await assert.rejects(rest('GET', 'profiles'), (err) => err.status === 401);
  assert.equal(calls.length, 4, 'only one retry');
});

test('signed out requests use the anon key', async () => {
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: async () => null });
  reply(200, []);
  await rest('GET', 'public_jobs');
  assert.equal(calls[0].headers.authorization, 'Bearer anon');
  reply(200, []);
  await rest('GET', 'public_jobs', { auth: false });
  assert.equal(calls[1].headers.authorization, 'Bearer anon');
  reply(401, { code: '42501', message: 'permission denied' });
  await assert.rejects(rest('POST', 'saved_jobs', { body: {} }), (err) => err.status === 401 && err.signedOut === true);
  assert.equal(calls.length, 3, 'no refresh and no retry when signed out');
});

test('network failure is status 0', async () => {
  await assert.rejects(rest('GET', 'jobs'), (err) => err instanceof ApiError && err.status === 0);
});

test('rpc posts its arguments', async () => {
  reply(200, { allowed: true });
  assert.deepEqual(await rpc('contact_check', { other: 'x' }), { allowed: true });
  assert.equal(calls[0].url, 'http://sb.test/rest/v1/rpc/contact_check');
  assert.equal(calls[0].method, 'POST');
  assert.deepEqual(JSON.parse(calls[0].body), { other: 'x' });
  reply(204);
  assert.equal(await rpc('nothing'), null);
});

test('no custom headers', async () => {
  reply(200, [], { 'Content-Range': '0-0/0' });
  await rest('GET', 'jobs', { count: true, prefer: 'return=representation' });
  reply(201, [{}]);
  await rest('POST', 'jobs', { body: { a: 1 }, prefer: 'return=representation' });
  reply(200, {});
  await rpc('x', {});
  reply(200, {});
  await authRequest('POST', 'token?grant_type=password', { email: 'a', password: 'b' });
  reply(200, {});
  await authRequest('GET', 'user', undefined, { token: 'tok-9' });
  assert.equal(calls.at(-1).headers.authorization, 'Bearer tok-9');
  for (const c of calls) {
    for (const h of Object.keys(c.headers)) assert.ok(ALLOWED.has(h), `${c.url} sends ${h}`);
  }
});

test('not configured means the site has no server', async () => {
  configure({ url: null, anonKey: null, getToken: async () => null });
  await assert.rejects(rest('GET', 'jobs'), (err) => err.status === 0 && err.code === 'offline_site');
  assert.equal(calls.length, 0);
});

test('asUser: only a token for that account is sent, also on the retry', async () => {
  const asked = [];
  configure({ getToken: async (o = {}) => { asked.push(o); return o.asUser === 'u1' ? `tok-${asked.length}` : null; } });
  reply(200, 'deleted');
  assert.equal(await rpc('delete_my_account', { p_password: 'pw' }, { asUser: 'u1' }), 'deleted');
  assert.deepEqual(asked[0], { asUser: 'u1' });
  assert.equal(calls[0].headers.authorization, 'Bearer tok-1');

  // Another account is signed in by the time the token is ready: nothing is sent.
  calls = [];
  await assert.rejects(rpc('delete_my_account', { p_password: 'pw' }, { asUser: 'u2' }),
    (err) => err instanceof ApiError && err.status === 401);
  assert.equal(calls.length, 0);

  // A 401, and the fresh token is no longer this account's: no second try.
  let n = 0;
  configure({ getToken: async (o = {}) => { n += 1; return n === 1 && o.asUser === 'u1' ? 'tok-a' : null; } });
  calls = [];
  reply(401, { message: 'JWT expired' });
  await assert.rejects(rpc('delete_my_account', {}, { asUser: 'u1' }), (err) => err.status === 401);
  assert.equal(calls.length, 1);
  assert.equal(n, 2);
});

// ---------------------------------------------------------------------------
// Storage
// ---------------------------------------------------------------------------

test('storage upload: raw bytes, the checked type, no x-upsert', async () => {
  const { storageUpload } = await import('../../../website/js/api/http.js');
  reply(200, { Key: 'id-documents/u1/document.jpg' });
  const file = new Blob([new Uint8Array([0xFF, 0xD8, 0xFF, 0xE0])], { type: 'text/html' });
  await storageUpload('id-documents', 'u1/document.jpg', file, 'image/jpeg');
  const c = calls[0];
  assert.equal(c.method, 'POST');
  assert.equal(c.url, 'http://sb.test/storage/v1/object/id-documents/u1/document.jpg');
  assert.equal(c.headers['content-type'], 'image/jpeg');
  assert.equal(c.headers.authorization, 'Bearer tok-1');
  assert.ok(!('x-upsert' in c.headers));
  for (const h of Object.keys(c.headers)) assert.ok(ALLOWED.has(h), `header ${h}`);
  assert.equal(c.body, file);
  // Without a checked type nothing is sent.
  await assert.rejects(storageUpload('id-documents', 'u1/x.jpg', file, ''), /type/);
  assert.equal(calls.length, 1);
});

test('storage errors carry the status Storage meant', async () => {
  const { storageUpload, storageRemove } = await import('../../../website/js/api/http.js');
  reply(400, { statusCode: '403', error: 'Unauthorized', message: 'new row violates row-level security policy', code: 'AccessDenied' });
  await assert.rejects(storageUpload('id-documents', 'u1/document.jpg', new Blob(['x']), 'image/jpeg'),
    (e) => e instanceof ApiError && e.status === 403 && e.code === 'AccessDenied');
  reply(400, { statusCode: '413', error: 'Payload too large', message: 'too big', code: 'EntityTooLarge' });
  await assert.rejects(storageUpload('id-documents', 'u1/document.jpg', new Blob(['x']), 'image/jpeg'),
    (e) => e.status === 413);
  reply(500, 'oops');
  await assert.rejects(storageRemove('id-documents', ['u1/a.jpg']), (e) => e.status === 500);
});

test('storage sign, fetch, list and remove', async () => {
  const { storageSign, storageFetch, storageList, storageRemove } = await import('../../../website/js/api/http.js');
  reply(200, { signedURL: '/object/sign/id-documents/u1/document.jpg?token=abc' });
  assert.equal(await storageSign('id-documents', 'u1/document.jpg'), '/object/sign/id-documents/u1/document.jpg?token=abc');
  assert.equal(calls[0].url, 'http://sb.test/storage/v1/object/sign/id-documents/u1/document.jpg');
  assert.deepEqual(JSON.parse(calls[0].body), { expiresIn: 60 });

  // The bytes, never a Blob typed by whatever the uploader declared.
  replies.push({ status: 200, body: '<html>', headers: { 'Content-Type': 'text/html' } });
  const buf = await storageFetch('/object/sign/id-documents/u1/document.jpg?token=abc');
  assert.ok(buf instanceof ArrayBuffer);
  assert.equal(new TextDecoder().decode(buf), '<html>');
  assert.equal(calls[1].url, 'http://sb.test/storage/v1/object/sign/id-documents/u1/document.jpg?token=abc');
  // Only a signed object path of this project is fetched.
  await assert.rejects(storageFetch('https://evil.example/x'), /signed/);
  await assert.rejects(storageFetch('//evil.example/object/sign/x'), /signed/);
  assert.equal(calls.length, 2);

  reply(200, [{ name: 'document.jpg', id: '1' }, { name: 'selfie.png', id: '2' }, { name: 'sub', id: null }]);
  assert.deepEqual(await storageList('id-documents', 'u1'), ['document.jpg', 'selfie.png']);
  assert.equal(calls[2].url, 'http://sb.test/storage/v1/object/list/id-documents');
  assert.equal(JSON.parse(calls[2].body).prefix, 'u1');

  reply(200, [{ name: 'u1/document.jpg' }]);
  assert.deepEqual(await storageRemove('id-documents', ['u1/document.jpg', 'u1/document.png']), ['u1/document.jpg']);
  assert.equal(calls[3].method, 'DELETE');
  assert.equal(calls[3].url, 'http://sb.test/storage/v1/object/id-documents');
  assert.deepEqual(JSON.parse(calls[3].body), { prefixes: ['u1/document.jpg', 'u1/document.png'] });
  // Nothing to remove sends nothing.
  assert.deepEqual(await storageRemove('id-documents', []), []);
  assert.equal(calls.length, 4);
});

test('storage paths are encoded one part at a time', async () => {
  const { storageUpload } = await import('../../../website/js/api/http.js');
  reply(200, {});
  await storageUpload('id-documents', 'u1/a b#?.jpg', new Blob(['x']), 'image/jpeg');
  assert.equal(calls[0].url, 'http://sb.test/storage/v1/object/id-documents/u1/a%20b%23%3F.jpg');
});
