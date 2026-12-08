// api/verification.js: the own verification row, the request, and the ID files.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { myVerification, requestVerification, uploadDocument, myDocuments, removeOwnDocuments, statusOf, folderOpen,
  myStatus, SLOTS } from '../../../website/js/api/verification.js';

const ME = '11111111-1111-4111-8111-111111111111';
const JPEG = new Uint8Array([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10]);
const PNG = new Uint8Array([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0]);

let calls = [];
let routes = [];
const on = (method, prefix, status, body) => routes.push({ method, prefix, status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));
const storageCalls = () => calls.filter((c) => path(c).startsWith('/storage/v1'));

function signIn() {
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
}

beforeEach(async () => {
  calls = [];
  routes = [];
  globalThis.fetch = async (url, init = {}) => {
    const headers = Object.fromEntries(Object.entries(init.headers || {}).map(([k, v]) => [k.toLowerCase(), v]));
    let body = init.body;
    if (typeof body === 'string') { try { body = JSON.parse(body); } catch { /* raw */ } }
    const c = { url: String(url), method: init.method || 'GET', headers, body };
    calls.push(c);
    const r = routes.find((x) => x.method === c.method && path(c).startsWith(x.prefix));
    if (!r) return new Response('[]', { status: 200 });
    return new Response(r.body === undefined ? '' : JSON.stringify(r.body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
  signIn();
});

test('the own row is read by naming its columns, never decided_by', async () => {
  on('GET', '/rest/v1/employer_verifications', 200, [{ user_id: ME, state: 'pending', kind: 'company' }]);
  assert.deepEqual(await myVerification(), { user_id: ME, state: 'pending', kind: 'company' });
  const u = new URL(calls[0].url);
  const select = u.searchParams.get('select');
  assert.notEqual(select, '*');
  assert.ok(!select.split(',').includes('decided_by'));
  for (const col of ['state', 'kind', 'company_name', 'legal_name', 'reject_reason', 'rejected_by', 'name_changed_from']) {
    assert.ok(select.split(',').includes(col), col);
  }
  assert.equal(u.searchParams.get('user_id'), `eq.${ME}`);
  routes = [];
  on('GET', '/rest/v1/employer_verifications', 200, []);
  assert.equal(await myVerification(), null);
});

test('a request names every field the server takes', async () => {
  on('POST', '/rest/v1/rpc/request_verification', 200, 'pending');
  assert.equal(await requestVerification({ kind: 'company', companyName: ' Firma Test s.r.o. ', ico: '255 966 41',
                                           businessEmail: '', website: 'https://firma.cz' }), 'pending');
  assert.deepEqual(calls[0].body, { p_kind: 'company', p_company_name: 'Firma Test s.r.o.', p_ico: '25596641',
                                    p_business_email: null, p_website: 'https://firma.cz', p_legal_name: null });
  await requestVerification({ kind: 'person', legalName: 'Jana Testová' });
  assert.deepEqual(calls[1].body, { p_kind: 'person', p_company_name: null, p_ico: null, p_business_email: null,
                                    p_website: null, p_legal_name: 'Jana Testová' });
});

test('a file that is not a JPEG, PNG or PDF by its bytes is refused before anything is sent', async () => {
  const bad = [
    new File([new TextEncoder().encode('GIF89a....')], 'photo.gif', { type: 'image/gif' }),
    new File([new TextEncoder().encode('<html><script>alert(1)</script>')], 'photo.jpg', { type: 'image/jpeg' }),
    new File([new TextEncoder().encode('<svg xmlns="http://www.w3.org/2000/svg"/>')], 'photo.png', { type: 'image/png' }),
    new File([], 'empty.jpg', { type: 'image/jpeg' }),
    new File([JPEG, new Uint8Array(8 * 1024 * 1024)], 'big.jpg', { type: 'image/jpeg' }),
  ];
  for (const f of bad) {
    await assert.rejects(uploadDocument('document', f), (e) => e.status === 400 && e.code === 'bad_file', f.name);
  }
  await assert.rejects(uploadDocument('passport', new File([JPEG], 'a.jpg')), (e) => e.code === 'bad_slot');
  assert.equal(calls.length, 0);
});

test('an upload clears the slot first, then sends the sniffed type under the fixed name', async () => {
  on('DELETE', '/storage/v1/object/id-documents', 200, [{ name: `${ME}/document.jpg` }]);
  on('POST', `/storage/v1/object/id-documents/${ME}/document.png`, 200, { Key: 'x' });
  // The browser's type and the name say JPEG; the bytes say PNG.
  await uploadDocument('document', new File([PNG], 'scan.jpg', { type: 'image/jpeg' }));
  const [del, up] = storageCalls();
  assert.equal(del.method, 'DELETE');
  assert.deepEqual(del.body, { prefixes: ['jpg', 'png', 'pdf'].map((x) => `${ME}/document.${x}`) });
  assert.equal(up.method, 'POST');
  assert.equal(path(up), `/storage/v1/object/id-documents/${ME}/document.png`);
  assert.equal(up.headers['content-type'], 'image/png');
  assert.ok(!('x-upsert' in up.headers));
  assert.deepEqual(SLOTS, ['document', 'document-back', 'selfie']);
});

test('myDocuments gives the slots in the own folder', async () => {
  on('POST', '/storage/v1/object/list/id-documents', 200,
    [{ name: 'selfie.png', id: '1' }, { name: 'document.pdf', id: '2' }, { name: 'other.txt', id: '3' }]);
  assert.deepEqual(await myDocuments(), ['document', 'selfie']);
  assert.equal(calls[0].body.prefix, ME);
});

test('the folder is open unless a request waits (a rename re-check stays open)', () => {
  assert.equal(folderOpen(null), true);
  for (const state of ['unverified', 'rejected', 'verified']) assert.equal(folderOpen({ state, kind: 'person' }), true);
  assert.equal(folderOpen({ state: 'pending', kind: 'person' }), false);
  assert.equal(folderOpen({ state: 'pending', kind: 'company' }), false);
  assert.equal(folderOpen({ state: 'pending', kind: 'person', name_changed_from: 'Jana' }), true);
});

test('removeOwnDocuments: deletes what is there, or says the files are locked', async () => {
  on('GET', '/rest/v1/employer_verifications', 200, [{ user_id: ME, state: 'rejected', kind: 'person' }]);
  on('POST', '/storage/v1/object/list/id-documents', 200, [{ name: 'document.jpg', id: '1' }, { name: 'selfie.png', id: '2' }]);
  on('DELETE', '/storage/v1/object/id-documents', 200, [{ name: `${ME}/document.jpg` }, { name: `${ME}/selfie.png` }]);
  assert.equal(await removeOwnDocuments(), 'removed');
  assert.deepEqual(calls.find((c) => c.method === 'DELETE').body, { prefixes: [`${ME}/document.jpg`, `${ME}/selfie.png`] });

  calls = [];
  routes = [];
  on('GET', '/rest/v1/employer_verifications', 200, [{ user_id: ME, state: 'pending', kind: 'person' }]);
  assert.equal(await removeOwnDocuments(), 'locked');
  assert.equal(storageCalls().length, 0);

  // A waiting company request has no ID files to keep.
  calls = [];
  routes = [];
  on('GET', '/rest/v1/employer_verifications', 200, [{ user_id: ME, state: 'pending', kind: 'company' }]);
  assert.equal(await removeOwnDocuments(), 'removed');
  assert.equal(storageCalls().length, 0);
});

test('signed out nothing is sent', async () => {
  await signOut();
  calls = [];
  await assert.rejects(myVerification(), (e) => e.status === 401);
  await assert.rejects(uploadDocument('document', new File([JPEG], 'a.jpg')), (e) => e.status === 401);
  assert.equal(calls.length, 0);
});

test('the status line for each state', () => {
  assert.deepEqual(statusOf(null), { state: 'unverified', key: 'verify.status.unverified' });
  assert.deepEqual(statusOf({ state: 'unverified' }), { state: 'unverified', key: 'verify.status.unverified' });
  assert.deepEqual(statusOf({ state: 'pending', kind: 'company' }), { state: 'pending', key: 'verify.status.pending' });
  assert.deepEqual(statusOf({ state: 'pending', kind: 'person', name_changed_from: 'Jana Testová' }),
    { state: 'renamed', key: 'verify.status.renamed' });
  assert.deepEqual(statusOf({ state: 'verified', kind: 'company', company_name: 'Firma Test s.r.o.' }),
    { state: 'verified', key: 'verify.badge.company', params: { name: 'Firma Test s.r.o.' } });
  assert.deepEqual(statusOf({ state: 'verified', kind: 'person' }), { state: 'verified', key: 'verify.badge.person' });
  assert.deepEqual(statusOf({ state: 'rejected', rejected_by: 'moderator', reject_reason: 'Fotka je rozmazaná' }),
    { state: 'rejected', key: 'verify.status.rejected', params: { reason: 'Fotka je rozmazaná' } });
  assert.deepEqual(statusOf({ state: 'rejected', rejected_by: 'expired' }), { state: 'expired', key: 'verify.status.expired' });
});

test('a renamed person with both new files is waiting for a moderator', () => {
  const row = { state: 'pending', kind: 'person', name_changed_from: 'Jana Testová' };
  assert.deepEqual(statusOf(row, ['document', 'selfie']), { state: 'renamedReady', key: 'verify.status.pending' });
  assert.deepEqual(statusOf(row, ['document', 'document-back', 'selfie']),
    { state: 'renamedReady', key: 'verify.status.pending' });
  assert.deepEqual(statusOf(row, ['document']), { state: 'renamed', key: 'verify.status.renamed' });
  assert.deepEqual(statusOf(row, null), { state: 'renamed', key: 'verify.status.renamed' });
  // Files say nothing in any other state.
  assert.deepEqual(statusOf({ state: 'pending', kind: 'person' }, ['document', 'selfie']),
    { state: 'pending', key: 'verify.status.pending' });
});

test('myStatus lists the files only for a rename re-check', async () => {
  on('GET', '/rest/v1/employer_verifications', 200, [{ user_id: ME, state: 'pending', kind: 'company' }]);
  assert.deepEqual(await myStatus(), { row: { user_id: ME, state: 'pending', kind: 'company' },
                                       status: { state: 'pending', key: 'verify.status.pending' } });
  assert.equal(storageCalls().length, 0);

  routes = [];
  calls = [];
  const renamed = { user_id: ME, state: 'pending', kind: 'person', name_changed_from: 'Jana Testová' };
  on('GET', '/rest/v1/employer_verifications', 200, [renamed]);
  on('POST', '/storage/v1/object/list/id-documents', 200, [{ name: 'document.jpg', id: '1' }, { name: 'selfie.png', id: '2' }]);
  assert.deepEqual((await myStatus()).status, { state: 'renamedReady', key: 'verify.status.pending' });

  // When the files can't be listed, the status falls back to asking for them.
  routes = [];
  on('GET', '/rest/v1/employer_verifications', 200, [renamed]);
  on('POST', '/storage/v1/object/list/id-documents', 500, { message: 'down' });
  assert.deepEqual((await myStatus()).status, { state: 'renamed', key: 'verify.status.renamed' });
});
