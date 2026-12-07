// An employer's applicants: the list with each worker's profile, and moving an
// application on one step at a time.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { applicantsFor, setStatus, stepRefusal, NEXT_STEPS } from '../../../website/js/api/applications.js';

const ME = '11111111-1111-4111-8111-111111111111';
const JOB = '22222222-2222-4222-8222-222222222222';
const W1 = '33333333-3333-4333-8333-333333333333';
const W2 = '44444444-4444-4444-8444-444444444444';

let calls = [];
let replies = [];
const reply = (status, body) => replies.push({ status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));

function signIn(id = ME) {
  acceptSession({ accessToken: `at-${id}`, refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id, email: 'me@example.com' } });
}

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
  calls = [];
});

test('applicants come with each worker\'s name and colour, oldest application first', async () => {
  signIn();
  reply(200, [
    { id: 'a1', job_id: JOB, worker_id: W1, status: 'pending' },
    { id: 'a2', job_id: JOB, worker_id: W2, status: 'accepted' },
    { id: 'a3', job_id: JOB, worker_id: W1, status: 'withdrawn' },
  ]);
  reply(200, [{ id: W1, display_name: 'Eva', avatar_color: '#4F7CAC', role: 'worker' }]);
  const rows = await applicantsFor(JOB);
  assert.equal(path(calls[0]), `/rest/v1/applications?select=*&job_id=eq.${JOB}&order=created_at.asc`);
  assert.equal(path(calls[1]), `/rest/v1/profiles?select=id,display_name,avatar_color&id=in.(${W1},${W2})`);
  assert.deepEqual(rows[0].worker, { id: W1, display_name: 'Eva', avatar_color: '#4F7CAC' });
  assert.deepEqual(rows[1].worker, { id: W2, display_name: '', avatar_color: null }, 'a gone profile has no name');
  assert.equal(rows.length, 3);
});

test('no applicants asks for no profiles', async () => {
  signIn();
  reply(200, []);
  assert.deepEqual(await applicantsFor(JOB), []);
  assert.equal(calls.length, 1);
});

test('the next steps follow the app: one at a time, forward only', () => {
  assert.deepEqual(NEXT_STEPS, {
    pending: ['accepted', 'rejected'], accepted: ['in_progress', 'rejected'], in_progress: ['completed'],
  });
  assert.equal(stepRefusal('pending', 'accepted'), null);
  assert.equal(stepRefusal('pending', 'rejected'), null);
  assert.equal(stepRefusal('accepted', 'in_progress'), null);
  assert.equal(stepRefusal('accepted', 'rejected'), null);
  assert.equal(stepRefusal('in_progress', 'completed'), null);
  assert.equal(stepRefusal('accepted', 'accepted'), 'applicants.err.onlyNew');
  assert.equal(stepRefusal('in_progress', 'rejected'), 'applicants.err.noDecline');
  assert.equal(stepRefusal('completed', 'rejected'), 'applicants.err.noDecline');
  assert.equal(stepRefusal('pending', 'in_progress'), 'applicants.err.acceptFirst');
  assert.equal(stepRefusal('pending', 'completed'), 'applicants.err.startFirst');
  assert.equal(stepRefusal('accepted', 'completed'), 'applicants.err.startFirst');
  assert.equal(stepRefusal('withdrawn', 'accepted'), 'applicants.err.onlyNew');
});

test('a step is one PATCH from the status it was in, as the person who pressed it', async () => {
  signIn();
  reply(200, [{ id: 'a1', status: 'accepted' }]);
  assert.equal((await setStatus('a1', 'accepted', { from: 'pending' })).status, 'accepted');
  assert.equal(calls[0].method, 'PATCH');
  assert.equal(path(calls[0]), '/rest/v1/applications?id=eq.a1&status=eq.pending');
  assert.deepEqual(calls[0].body, { status: 'accepted' });
  assert.match(calls[0].headers.Prefer, /return=representation/);
  assert.equal(calls[0].headers.Authorization, `Bearer at-${ME}`);
});

test('completing sends the hours with the same change', async () => {
  signIn();
  reply(200, [{ id: 'a1', status: 'completed', hours: 3.5 }]);
  await setStatus('a1', 'completed', { from: 'in_progress', hours: 3.5 });
  assert.deepEqual(calls[0].body, { status: 'completed', hours: 3.5 });
  calls = [];
  reply(200, [{ id: 'a1', status: 'completed' }]);
  await setStatus('a1', 'completed', { from: 'in_progress' });
  assert.deepEqual(calls[0].body, { status: 'completed' }, 'a fixed job sends no hours');
  calls = [];
  reply(200, [{ id: 'a1', status: 'accepted' }]);
  await setStatus('a1', 'accepted', { from: 'pending', hours: 2 });
  assert.deepEqual(calls[0].body, { status: 'accepted' }, 'hours only go with completing');
});

test('a step that skips one is refused here and never sent', async () => {
  signIn();
  await assert.rejects(setStatus('a1', 'completed', { from: 'accepted' }),
    (e) => e.code === 'step' && e.key === 'applicants.err.startFirst');
  assert.equal(calls.length, 0);
});

test('an application that moved on meanwhile matches nothing, and says so', async () => {
  signIn();
  reply(200, []);
  await assert.rejects(setStatus('a1', 'accepted', { from: 'pending' }), (e) => e.code === 'changed');
});

test('a server refusal comes back as it was', async () => {
  signIn();
  reply(403, { code: '42501', message: 'this worker is under the job\'s minimum age of 18' });
  await assert.rejects(setStatus('a1', 'accepted', { from: 'pending' }),
    (e) => e.status === 403 && /minimum age of 18/.test(e.message));
});

test('signed out, nothing is sent', async () => {
  await assert.rejects(setStatus('a1', 'accepted', { from: 'pending' }), (e) => e.status === 401);
  await assert.rejects(applicantsFor(JOB), (e) => e.status === 401);
  assert.equal(calls.length, 0);
});
