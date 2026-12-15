// The API modules: jobs, applications, saved jobs, reports, blocks and profiles.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { listOpenJobs, getJob, invalidateJobs } from '../../../website/js/api/jobs.js';
import { myApplicationFor, apply, myStatusByJob, myApplications, withdraw } from '../../../website/js/api/applications.js';
import { reviewsFor, myReviewKeys, leaveReview } from '../../../website/js/api/reviews.js';
import { savedJobIds, setSaved, savedJobs } from '../../../website/js/api/saved.js';
import { myReportedIds, report, REPORT_REASONS } from '../../../website/js/api/reports.js';
import { block, unblock, blockedUsers } from '../../../website/js/api/blocks.js';
import { getProfile, PROFILE_COLUMNS } from '../../../website/js/api/profiles.js';

const ME = '11111111-1111-4111-8111-111111111111';
const JOB = '22222222-2222-4222-8222-222222222222';
const OTHER = '33333333-3333-4333-8333-333333333333';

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
  invalidateJobs();
});

test('open jobs: one request for up to 1000, newest first, cached for a minute per person', async () => {
  reply(200, [{ id: JOB }]);
  assert.deepEqual(await listOpenJobs(), [{ id: JOB }]);
  assert.deepEqual(await listOpenJobs(), [{ id: JOB }]);
  assert.equal(calls.length, 1);
  assert.equal(path(calls[0]), '/rest/v1/public_jobs?select=*&order=created_at.desc&limit=1000');
  signIn();
  reply(200, []);
  assert.deepEqual(await listOpenJobs(), []);
  assert.equal(calls.length, 2, 'another person gets their own list');
  invalidateJobs();
  await listOpenJobs();
  assert.equal(calls.length, 3);
});

test('a job: public first, then the own or applied-to row when signed in', async () => {
  reply(200, [{ id: JOB, title: 'Pes' }]);
  assert.deepEqual(await getJob(JOB), { id: JOB, title: 'Pes' });
  assert.equal(path(calls[0]), `/rest/v1/public_jobs?select=*&id=eq.${JOB}`);

  calls = [];
  reply(200, []);
  assert.equal(await getJob(JOB), null);
  assert.equal(calls.length, 1, 'signed out, nothing else is asked');

  signIn();
  calls = [];
  reply(200, []);
  reply(200, [{ id: JOB, title: 'Pes', status: 'closed', employer_id: OTHER }]);
  reply(200, [{ id: OTHER, display_name: 'Kavárna', avatar_color: '#4F7CAC' }]);
  const j = await getJob(JOB);
  assert.equal(path(calls[1]), `/rest/v1/jobs?select=*&id=eq.${JOB}`);
  assert.equal(j.status, 'closed');
  assert.equal(j.employer_name, 'Kavárna');
  assert.equal(j.employer_avatar_color, '#4F7CAC');
});

test('a job I was hired on that waits for review again comes as a moderator approved it', async () => {
  signIn();
  reply(200, []);
  reply(200, []);
  reply(200, [{ id: JOB, title: 'Pes', status: 'open', employer_id: OTHER, under_review: true, approved_copy: true }]);
  reply(200, [{ id: OTHER, display_name: 'Kavárna', avatar_color: '#4F7CAC' }]);
  const j = await getJob(JOB);
  assert.equal(path(calls[2]), '/rest/v1/rpc/my_application_jobs');
  assert.equal(calls[2].method, 'POST');
  assert.equal(j.title, 'Pes');
  assert.equal(j.under_review, true);
  assert.equal(j.employer_name, 'Kavárna');
  calls = [];
  reply(200, []);
  reply(200, []);
  reply(200, []);
  assert.equal(await getJob(JOB), null);
});

test('apply inserts, or re-opens a withdrawn application', async () => {
  signIn();
  reply(200, []);
  reply(201, [{ id: 'a1', status: 'pending' }]);
  assert.deepEqual(await apply(JOB, 'Ráda pomůžu'), { id: 'a1', status: 'pending' });
  assert.equal(path(calls[0]), `/rest/v1/applications?select=*&job_id=eq.${JOB}&worker_id=eq.${ME}`);
  assert.equal(calls[1].method, 'POST');
  assert.equal(path(calls[1]), '/rest/v1/applications');
  assert.deepEqual(calls[1].body, { job_id: JOB, cover_message: 'Ráda pomůžu' });
  assert.match(calls[1].headers.Prefer, /return=representation/);

  calls = [];
  reply(200, [{ id: 'a1', status: 'withdrawn' }]);
  reply(200, [{ id: 'a1', status: 'pending' }]);
  await apply(JOB, 'Znovu');
  assert.equal(calls[1].method, 'PATCH');
  assert.equal(path(calls[1]), '/rest/v1/applications?id=eq.a1');
  assert.deepEqual(calls[1].body, { status: 'pending', cover_message: 'Znovu' });
});

test('my application for a job, and all of mine by job', async () => {
  signIn();
  reply(200, [{ id: 'a1', job_id: JOB, status: 'accepted' }]);
  assert.equal((await myApplicationFor(JOB)).status, 'accepted');
  reply(200, [{ job_id: JOB, status: 'pending' }]);
  const all = await myStatusByJob();
  assert.equal(all.get(JOB), 'pending');
  assert.equal(path(calls[1]), `/rest/v1/applications?select=job_id,status&worker_id=eq.${ME}`);
});

test('saving upserts the pair with deleted as the switch', async () => {
  signIn();
  reply(200, [{ job_id: JOB }]);
  assert.deepEqual([...await savedJobIds()], [JOB]);
  assert.equal(path(calls[0]), `/rest/v1/saved_jobs?select=job_id&user_id=eq.${ME}&deleted=is.false`);
  reply(201, null);
  await setSaved(JOB, true);
  assert.equal(calls[1].method, 'POST');
  assert.equal(path(calls[1]), '/rest/v1/saved_jobs?on_conflict=user_id,job_id');
  assert.match(calls[1].headers.Prefer, /resolution=merge-duplicates/);
  assert.deepEqual(calls[1].body, { user_id: ME, job_id: JOB, deleted: false });
  reply(201, null);
  await setSaved(JOB, false);
  assert.equal(calls[2].body.deleted, true);
});

test('saved jobs: open ones from public_jobs, the rest as no longer listed', async () => {
  signIn();
  const GONE = '44444444-4444-4444-8444-444444444444';
  reply(200, [{ job_id: OTHER }, { job_id: JOB }, { job_id: GONE }]);
  reply(200, [{ id: JOB, title: 'Open one' }]);
  reply(200, [{ id: OTHER, title: 'Closed one', status: 'closed' }]);
  const list = await savedJobs();
  assert.equal(path(calls[0]), `/rest/v1/saved_jobs?select=job_id,updated_at&user_id=eq.${ME}&deleted=is.false&order=updated_at.desc`);
  assert.equal(path(calls[1]), `/rest/v1/public_jobs?select=*&id=in.(${OTHER},${JOB},${GONE})`);
  assert.equal(path(calls[2]), `/rest/v1/jobs?select=id,title,status&id=in.(${OTHER},${GONE})`);
  assert.deepEqual(list, [
    { id: OTHER, title: 'Closed one', status: 'closed', unlisted: true },
    { id: JOB, title: 'Open one' },
    { id: GONE, unlisted: true },
  ]);
});

test('no saved jobs asks nothing more', async () => {
  signIn();
  reply(200, []);
  assert.deepEqual(await savedJobs(), []);
  assert.equal(calls.length, 1);
});

test('a report stores the English reason and its details, once per person', async () => {
  signIn();
  reply(201, null);
  await report('job', JOB, { reason: 'scam', details: '  Chce zálohu  ' });
  assert.equal(path(calls[0]), '/rest/v1/reports?on_conflict=reporter_id,target_kind,target_id');
  assert.match(calls[0].headers.Prefer, /resolution=ignore-duplicates/);
  assert.deepEqual(calls[0].body, { target_kind: 'job', target_id: JOB, reason: `${REPORT_REASONS.scam}: Chce zálohu` });
  reply(201, null);
  await report('job', JOB, { reason: 'other', details: '' });
  assert.equal(calls[1].body.reason, REPORT_REASONS.other);
  reply(200, [{ target_id: JOB }]);
  assert.deepEqual([...await myReportedIds('job')], [JOB]);
  assert.equal(path(calls[2]), `/rest/v1/reports?select=target_id&reporter_id=eq.${ME}&target_kind=eq.job`);
  assert.equal(REPORT_REASONS.scam, 'Scam, or asks me to pay money');
});

test('block and unblock upsert the pair', async () => {
  signIn();
  reply(201, null);
  await block(OTHER);
  assert.equal(path(calls[0]), '/rest/v1/blocked_users?on_conflict=blocker_id,blocked_id');
  assert.deepEqual(calls[0].body, { blocker_id: ME, blocked_id: OTHER, deleted: false });
  reply(201, null);
  await unblock(OTHER);
  assert.equal(calls[1].body.deleted, true);
  reply(200, [{ blocked_id: OTHER }]);
  assert.deepEqual(await blockedUsers(), [OTHER]);
});

test('a profile with an explicit column list, or null', async () => {
  reply(200, [{ id: OTHER, display_name: 'Eva' }]);
  assert.equal((await getProfile(OTHER)).display_name, 'Eva');
  assert.equal(path(calls[0]), `/rest/v1/profiles?select=${PROFILE_COLUMNS}&id=eq.${OTHER}`);
  assert.doesNotMatch(PROFILE_COLUMNS, /\*/);
  reply(200, []);
  assert.equal(await getProfile(OTHER), null);
});

test('my applications with their jobs and the employers\' names, newest change first', async () => {
  signIn();
  reply(200, [
    { id: 'a1', job_id: JOB, status: 'pending', jobs: { id: JOB, title: 'Pes', employer_id: OTHER, status: 'open',
                                                         schedule_kind: 'once', start_date: '2027-07-10', end_date: null } },
    { id: 'a2', job_id: 'j-gone', status: 'withdrawn', jobs: null },
  ]);
  reply(200, []);
  reply(200, [{ id: OTHER, display_name: 'Firma' }]);
  const rows = await myApplications();
  assert.equal(path(calls[0]),
    `/rest/v1/applications?select=*,jobs(id,title,employer_id,status,schedule_kind,start_date,end_date)&worker_id=eq.${ME}&order=updated_at.desc,created_at.desc`);
  // A row without its job asks whether it waits for review again (rpc/my_application_jobs).
  assert.equal(path(calls[1]), '/rest/v1/rpc/my_application_jobs');
  assert.equal(path(calls[2]), `/rest/v1/profiles?select=id,display_name&id=in.(${OTHER})`);
  assert.deepEqual(rows[0].job, { id: JOB, title: 'Pes', employer_id: OTHER, employer_name: 'Firma', status: 'open',
                                  schedule_kind: 'once', start_date: '2027-07-10', end_date: null });
  assert.equal(rows[1].job, null);
  assert.ok(!('jobs' in rows[0]));
});

test('my applications: one whose job waits for review again keeps the approved job, whatever its status', async () => {
  signIn();
  reply(200, [
    { id: 'a1', job_id: JOB, status: 'pending', jobs: null },
    { id: 'a2', job_id: 'j-gone', status: 'withdrawn', jobs: null },
  ]);
  reply(200, [{ id: JOB, title: 'Pes', employer_id: OTHER, status: 'open', schedule_kind: null, start_date: null,
                end_date: null, under_review: true, approved_copy: true }]);
  reply(200, [{ id: OTHER, display_name: 'Firma' }]);
  const rows = await myApplications();
  assert.equal(path(calls[1]), '/rest/v1/rpc/my_application_jobs');
  assert.deepEqual(rows[0].job, { id: JOB, title: 'Pes', employer_id: OTHER, employer_name: 'Firma', status: 'open',
                                  schedule_kind: null, start_date: null, end_date: null, under_review: true,
                                  approved_copy: true });
  assert.equal(rows[1].job, null);

  // Every job there: no extra request.
  calls = [];
  reply(200, [{ id: 'a1', job_id: JOB, status: 'pending',
                jobs: { id: JOB, title: 'Pes', employer_id: OTHER, status: 'open', schedule_kind: null,
                        start_date: null, end_date: null } }]);
  reply(200, [{ id: OTHER, display_name: 'Firma' }]);
  await myApplications();
  assert.equal(calls.length, 2);
  assert.equal(path(calls[1]), `/rest/v1/profiles?select=id,display_name&id=in.(${OTHER})`);
});

test('withdraw moves my application to withdrawn; nothing changed is an error', async () => {
  signIn();
  reply(200, [{ id: 'a1', status: 'withdrawn' }]);
  assert.equal((await withdraw('a1')).status, 'withdrawn');
  assert.equal(calls[0].method, 'PATCH');
  assert.equal(path(calls[0]), '/rest/v1/applications?id=eq.a1');
  assert.deepEqual(calls[0].body, { status: 'withdrawn' });
  reply(200, []);
  await assert.rejects(withdraw('a1'), (e) => e.status === 403);
});

test('reviews: for a person, my keys, and a 409 counts as done', async () => {
  signIn();
  reply(200, [{ id: 'r1', rating: 5 }]);
  assert.equal((await reviewsFor(OTHER))[0].rating, 5);
  assert.equal(path(calls[0]),
    `/rest/v1/reviews?select=*&target_id=eq.${OTHER}&hidden=is.false&deleted=is.false&order=created_at.desc`);
  reply(200, [{ job_id: JOB, target_id: OTHER }]);
  assert.deepEqual([...await myReviewKeys()], [`${JOB}:${OTHER}`]);
  assert.equal(path(calls[1]), `/rest/v1/reviews?select=job_id,target_id&reviewer_id=eq.${ME}`);
  reply(201, null);
  await leaveReview({ jobId: JOB, targetId: OTHER, rating: 4, comment: '  Fajn  ' });
  assert.equal(calls[2].method, 'POST');
  assert.deepEqual(calls[2].body, { job_id: JOB, target_id: OTHER, rating: 4, comment: 'Fajn' });
  reply(409, { code: '23505', message: 'duplicate key value violates unique constraint' });
  await leaveReview({ jobId: JOB, targetId: OTHER, rating: 4, comment: '' });
  assert.ok(!('comment' in calls[3].body), 'an empty comment is not sent');
  reply(403, { code: '42501', message: 'new row violates row-level security policy' });
  await assert.rejects(leaveReview({ jobId: JOB, targetId: OTHER, rating: 4 }), (e) => e.status === 403);
});

test('block, report and review go out only as the account that started them', async () => {
  for (const [what, run, prefix] of [
    ['block', () => block(OTHER), '/rest/v1/blocked_users'],
    ['report', () => report('job', JOB, { reason: 'scam', details: '' }), '/rest/v1/reports'],
    ['review', () => leaveReview({ jobId: JOB, targetId: OTHER, rating: 5 }), '/rest/v1/reviews'],
  ]) {
    // My token needs a refresh; another tab signs in as someone else meanwhile.
    acceptSession({ accessToken: 'at-old', refreshToken: 'rt-old', expiresAt: Math.floor(Date.now() / 1000) + 10,
                    user: { id: ME, email: 'me@example.com' } });
    calls = [];
    globalThis.fetch = async (url, init = {}) => {
      calls.push({ url: String(url), method: init.method || 'GET', headers: init.headers || {} });
      if (String(url).includes('grant_type=refresh_token')) {
        signIn(OTHER);
        return new Response(JSON.stringify({ access_token: 'at-new', refresh_token: 'rt-new', expires_in: 3600,
                                             user: { id: ME, email: 'me@example.com' } }), { status: 200 });
      }
      return new Response('', { status: 201 });
    };
    await assert.rejects(run(), (e) => e.status === 401, what);
    assert.deepEqual(calls.filter((c) => path(c).startsWith(prefix)), [], `${what} was not sent`);
    await signOut();
  }
});
