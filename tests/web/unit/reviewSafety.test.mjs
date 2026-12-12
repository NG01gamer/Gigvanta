// Reviews that can be reported and removed, an employer's review that waits for the
// worker's confirmation, work that starts on the job's first day, and work under way
// that either side can cancel (20261224200000_review_safety.sql).
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { profileReviews } from '../../../website/js/api/profiles.js';
import { adminDeleteReview } from '../../../website/js/api/moderation.js';
import { cancelWork, canReviewWorker, CANCEL_REASON_MAX } from '../../../website/js/api/applications.js';
import { startsLater } from '../../../website/js/core/schedule.js';
import { timelineSteps } from '../../../website/js/ui/timeline.js';
import { reviewActions } from '../../../website/js/ui/profileParts.js';
import { errorMessage } from '../../../website/js/core/refusals.js';
import { useStrings, t } from '../../../website/js/core/i18n.js';
import { logAction } from '../../../website/js/screens/moderation.js';
import { loadStrings } from './helpers.mjs';
import { assertFormalCzech } from './czech.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '33333333-3333-4333-8333-333333333333';
const R1 = '44444444-4444-4444-8444-444444444444';
const REVIEW = '55555555-5555-4555-8555-555555555555';

let calls = [];
let routes = [];
const on = (method, prefix, status, body) => routes.push({ method, prefix, status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));

function signIn(id = ME) {
  acceptSession({ accessToken: `at-${id}`, refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id, email: 'me@example.com' } });
}

beforeEach(async () => {
  calls = [];
  routes = [];
  globalThis.fetch = async (url, init = {}) => {
    const c = { url: String(url), method: init.method || 'GET', headers: init.headers || {},
                body: init.body ? JSON.parse(init.body) : undefined };
    calls.push(c);
    const r = routes.find((x) => x.method === c.method && path(c).startsWith(x.prefix));
    if (!r) return new Response('[]', { status: 200 });
    return new Response(r.body === undefined ? '' : JSON.stringify(r.body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
});

const strings = { en: loadStrings('en'), cs: loadStrings('cs') };

// ---- reviews: shown, reported, removed --------------------------------------------

test('a profile lists only reviews that are neither hidden nor removed, signed in or not', async () => {
  on('GET', '/rest/v1/reviews', 200, [{ id: REVIEW, job_id: 'j', reviewer_id: R1, target_id: OTHER, rating: 2 }]);
  await profileReviews(OTHER);
  signIn();
  await profileReviews(OTHER);
  const asked = calls.filter((c) => path(c).startsWith('/rest/v1/reviews'));
  assert.equal(asked.length, 2);
  for (const c of asked) {
    const q = new URL(c.url).searchParams;
    assert.equal(q.get('hidden'), 'is.false');
    assert.equal(q.get('deleted'), 'is.false');
  }
});

test('the actions on a review: report for anyone signed in but its writer, remove for an admin', () => {
  const r = { id: REVIEW, reviewer_id: R1, target_id: OTHER };
  const keys = (opts) => reviewActions(r, opts).map((a) => a.key);
  assert.deepEqual(keys({ me: null }), [], 'signed out: nothing');
  assert.deepEqual(keys({ me: R1 }), [], 'its writer: nothing');
  assert.deepEqual(keys({ me: OTHER }), ['report'], 'the person it is about can report it');
  assert.deepEqual(keys({ me: ME }), ['report']);
  assert.deepEqual(keys({ me: ME, reported: new Set([REVIEW]) }), ['reported']);
  assert.deepEqual(keys({ me: ME, admin: true }), ['report', 'modDelete']);
  // an admin doesn't remove a review about themselves, nor their own
  assert.deepEqual(keys({ me: OTHER, admin: true }), ['report']);
  assert.deepEqual(keys({ me: R1, admin: true }), []);
});

test('an admin removes a review with the reason, as the signed-in account', async () => {
  signIn();
  on('POST', '/rest/v1/rpc/admin_delete_review', 200, null);
  await adminDeleteReview(REVIEW, '  Urážka ');
  await adminDeleteReview(REVIEW, '');
  const sent = calls.filter((c) => path(c) === '/rest/v1/rpc/admin_delete_review');
  assert.deepEqual(sent.map((c) => c.body), [{ p_review: REVIEW, p_reason: 'Urážka' }, { p_review: REVIEW, p_reason: null }]);
  assert.equal(sent[0].headers.Authorization, `Bearer at-${ME}`);
});

test('the moderators read a reported review and the removal in their log', () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    assert.ok(strings[lang]['mod.kind.review'], `${lang} mod.kind.review`);
    assert.ok(strings[lang]['mod.report.about'], `${lang} mod.report.about`);
    assert.equal(logAction({ action: 'admin', decision: 'delete', target_kind: 'review' }),
                 strings[lang]['mod.log.admin.delete.review']);
  }
  assert.equal(strings.en['mod.log.admin.delete.review'], 'Review deleted');
});

// ---- who reviews, and when work starts ------------------------------------------

test('an employer reviews a worker only once the worker confirmed the job', () => {
  assert.equal(canReviewWorker({ status: 'completed', worker_confirmed_at: null }), false);
  assert.equal(canReviewWorker({ status: 'completed', worker_confirmed_at: '2026-12-20T10:00:00Z' }), true);
  assert.equal(canReviewWorker({ status: 'cancelled', worker_confirmed_at: null }), false);
  assert.equal(canReviewWorker({ status: 'in_progress' }), false);
});

test('work starts on the job\'s first day, in Prague', () => {
  const today = '2026-12-20';
  assert.equal(startsLater({ start_date: '2026-12-21' }, today), true);
  assert.equal(startsLater({ start_date: '2026-12-20' }, today), false);
  assert.equal(startsLater({ start_date: '2026-12-01' }, today), false);
  assert.equal(startsLater({ start_date: null }, today), false);
  assert.equal(startsLater({}, today), false);
  assert.equal(startsLater(null, today), false);
});

test('the server\'s refusals about dates, reviews and a refused reason have their own words', () => {
  for (const h of ['before_start', 'not_confirmed', 'reason_refused']) {
    assert.deepEqual(errorMessage({ status: 403, hint: h }, 'application'), { key: `refusal.${h}` });
    for (const lang of ['en', 'cs']) assert.ok(strings[lang][`refusal.${h}`], `${lang} refusal.${h}`);
    assertFormalCzech(strings.cs[`refusal.${h}`], `refusal.${h}`);
  }
});

// ---- cancelling work under way ---------------------------------------------------

test('cancelling is one PATCH from in progress, with the reason trimmed or none', async () => {
  signIn();
  on('PATCH', '/rest/v1/applications', 200, [{ id: 'a1', status: 'cancelled', cancelled_by: 'worker' }]);
  assert.equal((await cancelWork('a1', '  Onemocněla jsem ')).status, 'cancelled');
  await cancelWork('a1', '   ');
  const sent = calls.filter((c) => c.method === 'PATCH');
  assert.equal(path(sent[0]), '/rest/v1/applications?id=eq.a1&status=eq.in_progress');
  assert.deepEqual(sent.map((c) => c.body), [{ status: 'cancelled', cancel_reason: 'Onemocněla jsem' },
                                             { status: 'cancelled', cancel_reason: null }]);
  assert.match(sent[0].headers.Prefer, /return=representation/);
  assert.equal(CANCEL_REASON_MAX, 150);
});

test('work that moved on meanwhile is not cancelled, and says so; a long reason is never sent', async () => {
  signIn();
  on('PATCH', '/rest/v1/applications', 200, []);
  await assert.rejects(cancelWork('a1', null), (e) => e.code === 'changed');
  calls = [];
  await assert.rejects(cancelWork('a1', 'x'.repeat(151)), (e) => e.code === 'reason_long');
  assert.equal(calls.length, 0);
  await signOut();
  await assert.rejects(cancelWork('a1', null), (e) => e.status === 401);
});

test('cancelled work ends the progress after the start', () => {
  const keys = (s) => s.map((x) => `${x.key}:${x.state}`);
  assert.deepEqual(keys(timelineSteps('cancelled')), ['applied:done', 'accepted:done', 'started:done', 'cancelled:current']);
});

test('cancelling reads in both languages, formal in czech', () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    for (const key of ['app_status.cancelled', 'timeline.cancelled', 'cancel.action', 'cancel.title', 'cancel.bodyWorker',
      'cancel.bodyEmployer', 'cancel.reason', 'cancel.confirm', 'cancel.done', 'cancel.err.long', 'cancel.byWorker',
      'cancel.byEmployer', 'cancel.byYou', 'cancel.reasonShown', 'applicants.reviewWaits', 'applicants.startsOn']) {
      assert.ok(strings[lang][key], `${lang} ${key}`);
      if (lang === 'cs') assertFormalCzech(strings.cs[key], key);
    }
    assert.doesNotMatch(t('cancel.err.long', { max: 150 }), /\{/);
  }
  assert.equal(strings.en['app_status.cancelled'], 'Cancelled');
  assert.equal(strings.cs['app_status.cancelled'], 'Zrušeno');
  // The job page's state for the worker, and the Finished group, name cancelled work too.
  assert.equal(strings.en['job.applyState.cancelled'], 'Work cancelled');
  assert.equal(strings.cs['job.applyState.cancelled'], 'Práce zrušena');
  assert.match(strings.en['applications.finishedBody'], /cancelled/);
  assert.match(strings.cs['applications.finishedBody'], /zrušené/);
});
