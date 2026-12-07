// Writes that go out while this account's token is being refreshed, and another
// tab signs in as someone else meanwhile: they are never sent with the other
// account's token, so nothing typed by one person is stored as another's, and
// one person's data never comes back for another.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, getSession, accessToken } from '../../../website/js/api/auth.js';
import { exportMyData } from '../../../website/js/api/account.js';
import { createPost, comment, deletePost, deleteComment, setLike } from '../../../website/js/api/feed.js';
import { send } from '../../../website/js/api/messages.js';
import { apply, withdraw, setStatus } from '../../../website/js/api/applications.js';
import { updateProfile, updatePrivateDetails } from '../../../website/js/api/profiles.js';
import { createJob, updateJob, setJobStatus, deleteJob } from '../../../website/js/api/jobs.js';

const A = '11111111-1111-4111-8111-111111111111';
const B = '22222222-2222-4222-8222-222222222222';
const X = '33333333-3333-4333-8333-333333333333';
const now = () => Math.floor(Date.now() / 1000);

let seen = [];

beforeEach(async () => {
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  globalThis.fetch = async () => new Response(null, { status: 204 });
  await signOut();
  // A's token is due a refresh; while the refresh is on its way, B signs in elsewhere.
  acceptSession({ accessToken: 'at-A', refreshToken: 'rt-A', expiresAt: now() + 10, user: { id: A, email: 'a@example.com' } });
  seen = [];
  globalThis.fetch = async (url, init = {}) => {
    const u = String(url);
    if (u.includes('grant_type=refresh_token')) {
      acceptSession({ accessToken: 'at-B', refreshToken: 'rt-B', expiresAt: now() + 3600, user: { id: B, email: 'b@example.com' } });
      return new Response(JSON.stringify({ access_token: 'at-A2', refresh_token: 'rt-A2', expires_in: 3600,
                                           user: { id: A, email: 'a@example.com' } }), { status: 200 });
    }
    if (u.includes('/logout')) return new Response(null, { status: 204 });
    seen.push(`${init.method || 'GET'} ${u.replace('http://sb.test', '')} ${init.headers && init.headers.Authorization}`);
    return new Response(JSON.stringify([{ id: X, status: 'withdrawn' }]), { status: 200, headers: { 'content-type': 'application/json' } });
  };
});

async function neverAsB(name, call) {
  await assert.rejects(call(), (e) => e.status === 401, `${name} went through`);
  assert.ok(!seen.some((s) => s.endsWith('Bearer at-B') && !s.startsWith('GET')), `${name}:\n${seen.join('\n')}`);
  assert.equal(getSession().user.id, B);
}

test('download my data for A is never answered with B\'s data', async () => {
  await neverAsB('export', () => exportMyData({ userId: A }));
  assert.ok(!seen.some((s) => s.includes('export_my_data')), seen.join('\n'));
});

test('download my data refuses at once when another account is signed in now', async () => {
  acceptSession({ accessToken: 'at-B', refreshToken: 'rt-B', expiresAt: now() + 3600, user: { id: B, email: 'b@example.com' } });
  await assert.rejects(exportMyData({ userId: A }), (e) => e.status === 401);
  assert.equal(seen.length, 0);
});

test('a post typed by A is never stored as B\'s', async () => {
  await neverAsB('createPost', () => createPost('A typed this'));
});

test('a comment typed by A is never stored as B\'s', async () => {
  await neverAsB('comment', () => comment(X, 'A typed this'));
});

test('deleting a post goes out as A only', async () => {
  await neverAsB('deletePost', () => deletePost(X));
});
test('deleting a comment goes out as A only', async () => {
  await neverAsB('deleteComment', () => deleteComment(X));
});
test('a like goes out as A only', async () => {
  await neverAsB('setLike', () => setLike(X, true));
});

test('a message typed by A is never sent as B', async () => {
  await neverAsB('send', () => send(X, 'A typed this'));
});

test('applying goes out as A only', async () => {
  await neverAsB('apply', () => apply(X, 'A typed this'));
});
test('withdrawing goes out as A only', async () => {
  await neverAsB('withdraw', () => withdraw(X));
});
test('accepting, declining, starting or completing goes out as A only', async () => {
  await neverAsB('setStatus', () => setStatus(X, 'completed', { from: 'in_progress', hours: 2 }));
});

test('profile and private details changes go out as A only', async () => {
  await neverAsB('updateProfile', () => updateProfile({ bio: 'A typed this' }));
});
test('private details changes go out as A only', async () => {
  await neverAsB('updatePrivateDetails', () => updatePrivateDetails({ phone: '123' }));
});

test('a job posted by A is never stored as B\'s', async () => {
  await neverAsB('createJob', () => createJob({ title: 'A typed this' }, { publish: true }));
});
test('a job edit goes out as A only', async () => {
  await neverAsB('updateJob', () => updateJob(X, { title: 'A typed this' }));
});
test('closing a job goes out as A only', async () => {
  await neverAsB('setJobStatus', () => setJobStatus(X, 'closed'));
});
test('deleting a job goes out as A only', async () => {
  await neverAsB('deleteJob', () => deleteJob(X));
});
