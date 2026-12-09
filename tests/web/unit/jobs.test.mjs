// An employer's own jobs: posting, editing, the edit warnings and My jobs.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { createJob, updateJob, myJob, applicantSummary, closedSince, jobPatch, invalidateJobs, listOpenJobs,
  myJobs, setJobStatus, deleteJob, minAgeChoices }
  from '../../../website/js/api/jobs.js';

const ME = '11111111-1111-4111-8111-111111111111';
const JOB = '22222222-2222-4222-8222-222222222222';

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

const FIELDS = { title: 'Hlídání psa', description: 'Procházka', category: 'Pet sitting', location: 'Praha 7',
                 payment_type: 'hourly', payment: 180, duration: '2 h', duration_kind: 'hours',
                 experience_level: 'none', remote: false, skills: 'psi', min_age: 15 };

test('a new job is published or saved as a draft, and Find work loads again', async () => {
  signIn();
  reply(200, [{ id: 'old' }]);
  await listOpenJobs();
  reply(201, [{ id: JOB, status: 'open' }]);
  assert.deepEqual(await createJob(FIELDS, { publish: true }), { id: JOB, status: 'open' });
  assert.equal(calls[1].method, 'POST');
  assert.equal(path(calls[1]), '/rest/v1/jobs');
  assert.deepEqual(calls[1].body, { ...FIELDS, status: 'open' });
  assert.match(calls[1].headers.Prefer, /return=representation/);
  assert.equal(calls[1].headers.Authorization, `Bearer at-${ME}`);
  reply(200, []);
  await listOpenJobs();
  assert.equal(calls.length, 3, 'the cached list was dropped');

  calls = [];
  reply(201, [{ id: JOB, status: 'draft' }]);
  await createJob(FIELDS, { publish: false });
  assert.equal(calls[0].body.status, 'draft');
});

test('a new job only sends the known fields', async () => {
  signIn();
  reply(201, [{ id: JOB }]);
  await createJob({ ...FIELDS, employer_id: 'someone', status: 'closed', hidden: true }, { publish: true });
  assert.deepEqual(calls[0].body, { ...FIELDS, status: 'open' });
});

test('signed out, nothing is posted', async () => {
  await assert.rejects(createJob(FIELDS, { publish: true }), (e) => e.status === 401);
  assert.equal(calls.length, 0);
});

test('an edit patches the job and gives the saved row; nothing changed is an error', async () => {
  signIn();
  reply(200, [{ id: JOB, title: 'Nový' }]);
  assert.deepEqual(await updateJob(JOB, { title: 'Nový' }), { id: JOB, title: 'Nový' });
  assert.equal(calls[0].method, 'PATCH');
  assert.equal(path(calls[0]), `/rest/v1/jobs?id=eq.${JOB}`);
  assert.deepEqual(calls[0].body, { title: 'Nový' });
  assert.match(calls[0].headers.Prefer, /return=representation/);

  reply(200, []);
  await assert.rejects(updateJob(JOB, { title: 'X' }), (e) => e.status === 404);
});

test('my own job, or null when it is not mine', async () => {
  signIn();
  reply(200, [{ id: JOB, status: 'draft', hidden: false, employer_id: ME }]);
  assert.equal((await myJob(JOB)).status, 'draft');
  assert.equal(path(calls[0]), `/rest/v1/jobs?select=*&id=eq.${JOB}&employer_id=eq.${ME}`);
  reply(200, []);
  assert.equal(await myJob(JOB), null);
});

test('the applicant summary: who holds the pay, and who a higher minimum age could close', async () => {
  signIn();
  reply(200, [
    { id: 'a1', status: 'pending' }, { id: 'a2', status: 'accepted' }, { id: 'a3', status: 'in_progress' },
    { id: 'a4', status: 'completed' }, { id: 'a5', status: 'withdrawn' }, { id: 'a6', status: 'rejected' },
  ]);
  const s = await applicantSummary(JOB);
  assert.equal(path(calls[0]), `/rest/v1/applications?select=id,status&job_id=eq.${JOB}`);
  assert.equal(s.accepted, 2, 'accepted or in progress');
  assert.deepEqual(s.waiting.map((a) => a.id), ['a1', 'a2']);
});

test('applications a save closed: those that were waiting and are now rejected', async () => {
  signIn();
  reply(200, [{ id: 'a1', status: 'rejected' }, { id: 'a2', status: 'accepted' }]);
  assert.equal(await closedSince([{ id: 'a1', status: 'pending' }, { id: 'a2', status: 'accepted' }]), 1);
  assert.equal(path(calls[0]), '/rest/v1/applications?select=id,status&id=in.(a1,a2)');
  calls = [];
  assert.equal(await closedSince([]), 0);
  assert.equal(calls.length, 0);
});

test('an edit sends only what changed, and an untouched pay keeps its exact amount', () => {
  const job = { ...FIELDS, payment: 180.5, status: 'open' };
  assert.deepEqual(jobPatch(job, { ...FIELDS, payment: 181 }), {}, 'the field shows 181 for 180.50');
  assert.deepEqual(jobPatch(job, { ...FIELDS, payment: 200, title: 'Jiný' }), { payment: 200, title: 'Jiný' });
  assert.deepEqual(jobPatch(job, { ...FIELDS, payment: 181, min_age: 18, remote: true }), { min_age: 18, remote: true });
  assert.deepEqual(jobPatch({ ...job, skills: null }, { ...FIELDS, payment: 181, skills: '' }), {});
});

test('the age choices keep a stored minimum age the form does not offer, so an edit never lowers it', () => {
  assert.deepEqual(minAgeChoices(15), [15, 16, 18]);
  assert.deepEqual(minAgeChoices(18), [15, 16, 18]);
  assert.deepEqual(minAgeChoices(undefined), [15, 16, 18], 'a new job');
  assert.deepEqual(minAgeChoices(17), [15, 16, 17, 18]);
  assert.deepEqual(minAgeChoices(21), [15, 16, 18, 21]);
  assert.deepEqual(minAgeChoices('19'), [15, 16, 18, 19]);
  for (const age of [17, 21]) {
    const job = { ...FIELDS, min_age: age, status: 'open' };
    assert.deepEqual(jobPatch(job, { ...FIELDS, min_age: age, title: 'Jiný' }), { title: 'Jiný' }, `${age}+ stays`);
    assert.deepEqual(jobPatch(job, { ...FIELDS, min_age: String(age) }), {}, 'the select gives a string');
    assert.deepEqual(jobPatch(job, { ...FIELDS, min_age: 18 }), { min_age: 18 }, 'a chosen change is sent');
  }
});

test('my jobs, newest first, each with its applications counted by status', async () => {
  signIn();
  reply(200, [
    { id: 'j1', status: 'open', title: 'A', applications: [{ status: 'pending' }, { status: 'pending' }, { status: 'accepted' }] },
    { id: 'j2', status: 'draft', title: 'B', applications: [] },
  ]);
  const jobs = await myJobs();
  assert.equal(path(calls[0]), `/rest/v1/jobs?select=*,applications(status)&employer_id=eq.${ME}&order=created_at.desc`);
  assert.deepEqual(jobs[0].applicantCounts, { pending: 2, accepted: 1 });
  assert.deepEqual(jobs[1].applicantCounts, {});
  assert.equal('applications' in jobs[0], false);
});

test('close, reopen and publish patch the status', async () => {
  signIn();
  reply(200, [{ id: JOB, status: 'closed' }]);
  assert.deepEqual(await setJobStatus(JOB, 'closed'), { id: JOB, status: 'closed' });
  assert.equal(calls[0].method, 'PATCH');
  assert.equal(path(calls[0]), `/rest/v1/jobs?id=eq.${JOB}`);
  assert.deepEqual(calls[0].body, { status: 'closed' });
  assert.equal(calls[0].headers.Authorization, `Bearer at-${ME}`);
});

test('delete: a row back means deleted; 200 with nothing means work under way; a hidden job is refused', async () => {
  signIn();
  reply(200, [{ id: JOB }]);
  assert.equal(await deleteJob(JOB), 'deleted');
  assert.equal(calls[0].method, 'DELETE');
  assert.equal(path(calls[0]), `/rest/v1/jobs?id=eq.${JOB}`);
  assert.match(calls[0].headers.Prefer, /return=representation/);

  reply(200, []);
  assert.equal(await deleteJob(JOB), 'work_under_way');

  reply(403, { code: '42501', message: 'hidden', hint: 'job_hidden_locked' });
  await assert.rejects(deleteJob(JOB), (e) => e.status === 403 && e.hint === 'job_hidden_locked');
});

const stored = { title: 'Starý', schedule_kind: 'weekly', weekdays: [6], start_date: '2026-11-01', end_date: null,
                 start_time: '09:00:00', end_time: '13:00:00' };
const form = { title: 'Nový', schedule_kind: 'weekly', weekdays: [6], start_date: '2026-11-01', end_date: '',
               start_time: '09:00', end_time: '13:00' };

test('jobPatch leaves an unchanged schedule out', () => {
  assert.deepEqual(jobPatch(stored, form), { title: 'Nový' });
  assert.deepEqual(jobPatch(stored, { ...form, weekdays: [6, 7] }), { title: 'Nový', weekdays: [6, 7] });
  assert.deepEqual(jobPatch(stored, { ...form, weekdays: [7, 6, 6] }), { title: 'Nový', weekdays: [6, 7] });
  const old = { title: 'Starý', schedule_kind: null, start_date: null, end_date: null, weekdays: null, start_time: null, end_time: null };
  assert.deepEqual(jobPatch(old, { title: 'Nový', schedule_kind: '', start_date: '', end_date: '', weekdays: [], start_time: '', end_time: '' }),
    { title: 'Nový' });
  assert.deepEqual(jobPatch({ title: 'Starý' }, { title: 'Nový', schedule_kind: '', weekdays: [] }), { title: 'Nový' });
});

test('jobPatch sends a duration kind the schedule implies only with a schedule change', () => {
  // Posted through the API or the app: Mon, Wed, Fri for a week, saved as "A few hours".
  const run = { title: 'Starý', duration_kind: 'hours', schedule_kind: 'dates', start_date: '2027-07-05',
                end_date: '2027-07-11', weekdays: [1, 3, 5], start_time: '09:00:00', end_time: '13:00:00' };
  const same = { title: 'Nový', duration_kind: 'days', schedule_kind: 'dates', start_date: '2027-07-05',
                 end_date: '2027-07-11', weekdays: [1, 3, 5], start_time: '09:00', end_time: '13:00' };
  assert.deepEqual(jobPatch(run, same), { title: 'Nový' });
  assert.deepEqual(jobPatch({ ...run, schedule_kind: 'weekly', start_date: null, end_date: null },
                            { ...same, schedule_kind: 'weekly', start_date: '', end_date: '', duration_kind: 'ongoing' }),
    { title: 'Nový' });
  assert.deepEqual(jobPatch(run, { ...same, end_date: '2027-07-12' }),
    { title: 'Nový', end_date: '2027-07-12', duration_kind: 'days' });
  // Flexible and older jobs: the employer chooses the duration kind.
  const flex = { title: 'Starý', duration_kind: 'hours', schedule_kind: 'flexible', start_date: null, end_date: null,
                 weekdays: null, start_time: null, end_time: null };
  assert.deepEqual(jobPatch(flex, { title: 'Starý', duration_kind: 'day', schedule_kind: 'flexible', start_date: '',
                                    end_date: '', weekdays: [], start_time: '', end_time: '' }), { duration_kind: 'day' });
  assert.deepEqual(jobPatch({ title: 'Starý', duration_kind: 'hours' }, { title: 'Starý', duration_kind: 'day', schedule_kind: '', weekdays: [] }),
    { duration_kind: 'day' });
});

test('a kind change clears what the new kind does not allow', () => {
  assert.deepEqual(jobPatch(stored, { ...form, schedule_kind: 'once', start_date: '2027-07-10' }),
    { title: 'Nový', schedule_kind: 'once', start_date: '2027-07-10', weekdays: null });
  assert.deepEqual(jobPatch(stored, { ...form, schedule_kind: 'flexible' }),
    { title: 'Nový', schedule_kind: 'flexible', start_date: null, weekdays: null, start_time: null, end_time: null });
});

test('createJob sends nulls, never empty strings', async () => {
  signIn();
  reply(201, [{ id: JOB }]);
  await createJob({ ...FIELDS, schedule_kind: 'flexible', start_date: '', end_date: '', start_time: '', end_time: '',
                    weekdays: [] }, { publish: true });
  assert.deepEqual(calls[0].body, { ...FIELDS, schedule_kind: 'flexible', start_date: null, end_date: null,
                                    weekdays: null, start_time: null, end_time: null, status: 'open' });
  calls = [];
  reply(201, [{ id: JOB }]);
  await createJob({ ...FIELDS, schedule_kind: 'once', start_date: '2027-07-10', end_date: '2027-07-12', weekdays: [6],
                    start_time: '09:00:00', end_time: '' }, { publish: false });
  assert.deepEqual(calls[0].body, { ...FIELDS, schedule_kind: 'once', start_date: '2027-07-10', end_date: null,
                                    weekdays: null, start_time: '09:00', end_time: null, status: 'draft' });
});
