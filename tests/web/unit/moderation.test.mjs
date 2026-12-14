// api/moderation.js: the queues, the logged look at ID files, and deciding
// before deleting.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { resolveObjectURL } from 'node:buffer';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { amIModerator, verificationQueue, openDocuments, decideVerification, reportQueue, resolveReport, recentLog,
  aresLink, safeWebsite } from '../../../website/js/api/moderation.js';

const ME = '11111111-1111-4111-8111-111111111111';
const JANA = '33333333-3333-4333-8333-333333333333';
const JPEG = [0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10];
const PNG = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0];
const PDF = [...Buffer.from('%PDF-1.4\n')];
const HTML = [...Buffer.from('<html><script>alert(1)</script></html>')];
// Stored names: <slot>-<32 hex digits>.<ext>.
const DOC = 'document-0123456789abcdef0123456789abcdef.jpg';
const BACK = 'document-back-0123456789abcdef0123456789abcdef.pdf';
const SELFIE = 'selfie-fedcba9876543210fedcba9876543210.png';

let calls = [];
let routes = [];
const on = (method, prefix, status, body, raw = false) => routes.push({ method, prefix, status, body, raw });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));
const said = () => calls.map((c) => `${c.method} ${path(c).split('?')[0]}`);

beforeEach(async () => {
  calls = [];
  routes = [];
  globalThis.fetch = async (url, init = {}) => {
    let body = init.body;
    if (typeof body === 'string') { try { body = JSON.parse(body); } catch { /* raw */ } }
    const c = { url: String(url), method: init.method || 'GET', body };
    calls.push(c);
    const r = routes.find((x) => x.method === c.method && path(c).startsWith(x.prefix));
    if (!r) return new Response(null, { status: 204 });
    if (r.raw) return new Response(new Uint8Array(r.body), { status: r.status, headers: { 'content-type': 'text/html' } });
    if (r.status === 204) return new Response(null, { status: 204 });
    return new Response(r.body === undefined ? '' : JSON.stringify(r.body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
});

test('amIModerator asks the server and says no when it can\'t', async () => {
  on('POST', '/rest/v1/rpc/am_i_moderator', 200, true);
  assert.equal(await amIModerator(), true);
  routes = [];
  on('POST', '/rest/v1/rpc/am_i_moderator', 503, { message: 'down' });
  assert.equal(await amIModerator(), false);
  await signOut();
  calls = [];
  assert.equal(await amIModerator(), false);
  assert.equal(calls.length, 0);
});

test('verificationQueue gives the requests and the overdue count', async () => {
  on('POST', '/rest/v1/rpc/mod_verification_queue', 200, { requests: [{ user_id: JANA }], overdue_documents: 3 });
  assert.deepEqual(await verificationQueue(), { requests: [{ user_id: JANA }], overdueDocuments: 3 });
  routes = [];
  on('POST', '/rest/v1/rpc/mod_verification_queue', 200, {});
  assert.deepEqual(await verificationQueue(), { requests: [], overdueDocuments: 0 });
});

test('openDocuments logs the look first, then fetches each file and types it by its bytes', async () => {
  on('POST', '/rest/v1/rpc/mod_open_document', 204);
  on('POST', '/storage/v1/object/list/id-documents', 200, [
    { name: SELFIE, id: '1' }, { name: DOC, id: '2' }, { name: BACK, id: '3' }, { name: 'document.jpg', id: '4' }]);
  for (const n of [DOC, BACK, SELFIE]) {
    on('POST', `/storage/v1/object/sign/id-documents/${JANA}/${n}`, 200, { signedURL: `/object/sign/id-documents/${JANA}/${n}?token=${n}` });
  }
  on('GET', `/storage/v1/object/sign/id-documents/${JANA}/${DOC}`, 200, JPEG, true);
  on('GET', `/storage/v1/object/sign/id-documents/${JANA}/${BACK}`, 200, PDF, true);
  on('GET', `/storage/v1/object/sign/id-documents/${JANA}/${SELFIE}`, 200, PNG, true);
  const docs = await openDocuments(JANA);
  assert.equal(said()[0], 'POST /rest/v1/rpc/mod_open_document');
  assert.deepEqual(calls[0].body, { p_user: JANA });
  assert.deepEqual(docs.map((d) => [d.slot, d.kind, d.type]),
    [['document', 'image', 'image/jpeg'], ['document-back', 'pdf', 'application/pdf'], ['selfie', 'image', 'image/png']]);
  for (const d of docs) assert.match(d.url, /^blob:/);
  // The signed links last a minute.
  for (const c of calls.filter((x) => path(x).includes('/object/sign/') && x.method === 'POST')) {
    assert.deepEqual(c.body, { expiresIn: 60 });
  }
  const blob = resolveObjectURL(docs[2].url);
  assert.equal(blob.type, 'image/png');
  assert.deepEqual([...new Uint8Array(await blob.arrayBuffer())], PNG);
  for (const d of docs) URL.revokeObjectURL(d.url);
});

test('a file that is not a JPEG, PNG or PDF is never turned into a URL', async () => {
  on('POST', '/rest/v1/rpc/mod_open_document', 204);
  on('POST', '/storage/v1/object/list/id-documents', 200, [{ name: DOC, id: '1' }]);
  on('POST', `/storage/v1/object/sign/id-documents/${JANA}/${DOC}`, 200,
    { signedURL: `/object/sign/id-documents/${JANA}/${DOC}?token=x` });
  on('GET', `/storage/v1/object/sign/id-documents/${JANA}/${DOC}`, 200, HTML, true);
  const realCreate = URL.createObjectURL;
  let made = 0;
  URL.createObjectURL = (b) => { made += 1; return realCreate(b); };
  try {
    const docs = await openDocuments(JANA);
    assert.deepEqual(docs, [{ name: DOC, slot: 'document', kind: 'refused', type: null, url: null }]);
    assert.equal(made, 0);
  } finally {
    URL.createObjectURL = realCreate;
  }
});

test('a refused look stops before any file is signed', async () => {
  on('POST', '/rest/v1/rpc/mod_open_document', 403, { code: '42501', hint: 'not_pending', message: 'x' });
  await assert.rejects(openDocuments(JANA), (e) => e.hint === 'not_pending');
  assert.deepEqual(said(), ['POST /rest/v1/rpc/mod_open_document']);
});

test('deciding: the decision first, then the files, then the record that they are gone', async () => {
  on('POST', '/rest/v1/rpc/mod_decide_verification', 200, 'verified');
  on('POST', '/storage/v1/object/list/id-documents', 200, [{ name: 'document.jpg', id: '1' }, { name: 'selfie.png', id: '2' }]);
  on('DELETE', '/storage/v1/object/id-documents', 200, [{ name: `${JANA}/document.jpg` }, { name: `${JANA}/selfie.png` }]);
  on('POST', '/rest/v1/rpc/mod_documents_deleted', 204);
  const r = await decideVerification(JANA, 'verify', { legalName: ' Jana Testová ', adultConfirmed: true });
  assert.deepEqual(r, { state: 'verified', documentsDeleted: true });
  assert.deepEqual(said(), ['POST /rest/v1/rpc/mod_decide_verification', 'POST /storage/v1/object/list/id-documents',
    'DELETE /storage/v1/object/id-documents', 'POST /rest/v1/rpc/mod_documents_deleted']);
  assert.deepEqual(calls[0].body, { p_user: JANA, p_decision: 'verify', p_reason: null, p_legal_name: 'Jana Testová',
                                    p_adult_confirmed: true, p_registered_name: null, p_link: null });
  assert.equal(calls[1].body.prefix, JANA);
  assert.deepEqual(calls[2].body, { prefixes: [`${JANA}/document.jpg`, `${JANA}/selfie.png`] });
  assert.deepEqual(calls[3].body, { p_user: JANA });
});

test("a company's approval sends how the link was confirmed and the registered name", async () => {
  on('POST', '/rest/v1/rpc/mod_decide_verification', 200, 'verified');
  on('POST', '/storage/v1/object/list/id-documents', 200, []);
  on('POST', '/rest/v1/rpc/mod_documents_deleted', 204);
  await decideVerification(JANA, 'verify', { registeredName: ' Firma Test s.r.o. ', link: 'business_email' });
  assert.deepEqual(calls[0].body, { p_user: JANA, p_decision: 'verify', p_reason: null, p_legal_name: null,
                                    p_adult_confirmed: false, p_registered_name: 'Firma Test s.r.o.', p_link: 'business_email' });
});

test('a reject sends only the reason', async () => {
  on('POST', '/rest/v1/rpc/mod_decide_verification', 200, 'rejected');
  on('POST', '/storage/v1/object/list/id-documents', 200, []);
  on('POST', '/rest/v1/rpc/mod_documents_deleted', 204);
  assert.deepEqual(await decideVerification(JANA, 'reject', { reason: ' Fotka je rozmazaná ', legalName: 'x', adultConfirmed: true }),
    { state: 'rejected', documentsDeleted: true });
  assert.deepEqual(calls[0].body, { p_user: JANA, p_decision: 'reject', p_reason: 'Fotka je rozmazaná', p_legal_name: null,
                                    p_adult_confirmed: false, p_registered_name: null, p_link: null });
  // Nothing to delete: no delete request, but the record is still asked for.
  assert.deepEqual(said(), ['POST /rest/v1/rpc/mod_decide_verification', 'POST /storage/v1/object/list/id-documents',
    'POST /rest/v1/rpc/mod_documents_deleted']);
});

test('a refused decision deletes nothing', async () => {
  for (const hint of ['not_pending', 'reason_needed', 'name_mismatch', 'documents_missing']) {
    calls = [];
    routes = [];
    on('POST', '/rest/v1/rpc/mod_decide_verification', 403, { code: '42501', hint, message: 'x' });
    await assert.rejects(decideVerification(JANA, 'verify', { legalName: 'Jana', adultConfirmed: true }), (e) => e.hint === hint);
    assert.deepEqual(said(), ['POST /rest/v1/rpc/mod_decide_verification'], hint);
  }
  calls = [];
  routes = [];
  globalThis.fetch = async (url, init = {}) => { calls.push({ url: String(url), method: init.method }); throw new TypeError('offline'); };
  await assert.rejects(decideVerification(JANA, 'reject', { reason: 'x' }), (e) => e.status === 0);
  assert.equal(calls.length, 1);
});

test('when the files can\'t be deleted, the decision stands and says so', async () => {
  on('POST', '/rest/v1/rpc/mod_decide_verification', 200, 'verified');
  on('POST', '/storage/v1/object/list/id-documents', 200, [{ name: 'document.jpg', id: '1' }]);
  on('DELETE', '/storage/v1/object/id-documents', 500, { statusCode: '500', message: 'boom' });
  assert.deepEqual(await decideVerification(JANA, 'verify', { legalName: 'Jana', adultConfirmed: true }),
    { state: 'verified', documentsDeleted: false });
  assert.ok(!said().includes('POST /rest/v1/rpc/mod_documents_deleted'));

  calls = [];
  routes = [];
  on('POST', '/rest/v1/rpc/mod_decide_verification', 200, 'verified');
  on('POST', '/storage/v1/object/list/id-documents', 200, [{ name: 'document.jpg', id: '1' }]);
  on('DELETE', '/storage/v1/object/id-documents', 200, []);
  on('POST', '/rest/v1/rpc/mod_documents_deleted', 403, { code: '42501', hint: 'documents_remain', message: 'x' });
  assert.deepEqual(await decideVerification(JANA, 'verify', { legalName: 'Jana', adultConfirmed: true }),
    { state: 'verified', documentsDeleted: false });
});

test('reports and the log', async () => {
  on('POST', '/rest/v1/rpc/mod_report_queue', 200, [{ target_kind: 'job', target_id: JANA, own_case: false }]);
  on('POST', '/rest/v1/rpc/mod_resolve_report', 204);
  on('POST', '/rest/v1/rpc/mod_log', 200, [{ id: 2 }, { id: 1 }]);
  assert.deepEqual(await reportQueue(), [{ target_kind: 'job', target_id: JANA, own_case: false }]);
  await resolveReport('job', JANA, 'restore', '  ok  ');
  assert.deepEqual(calls[1].body, { p_target_kind: 'job', p_target_id: JANA, p_decision: 'restore', p_note: 'ok' });
  await resolveReport('post', JANA, 'uphold', '');
  assert.deepEqual(calls[2].body, { p_target_kind: 'post', p_target_id: JANA, p_decision: 'uphold', p_note: null });
  assert.deepEqual(await recentLog(), [{ id: 2 }, { id: 1 }]);
  assert.deepEqual(calls[3].body, { p_limit: 50 });
});

test('the ARES link and the website link', () => {
  assert.equal(aresLink('25596641'), 'https://ares.gov.cz/ekonomicke-subjekty?ico=25596641');
  assert.equal(aresLink('2559 6641'), null);
  assert.equal(aresLink(null), null);
  assert.equal(safeWebsite('https://firma.cz'), 'https://firma.cz');
  assert.equal(safeWebsite('HTTP://firma.cz/a'), 'HTTP://firma.cz/a');
  for (const bad of ['javascript:alert(1)', 'firma.cz', ' https://firma.cz', 'data:text/html,x', '', null]) {
    assert.equal(safeWebsite(bad), null, String(bad));
  }
});
