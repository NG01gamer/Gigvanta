// A new employer's first listing waits for a moderator
// (supabase/migrations/20261229000100_listing_review.sql): the moderators' calls,
// the log's words and the employer's notice.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { listingQueue, decideListing, LISTING_REASON_MAX } from '../../../website/js/api/moderation.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { notificationText } from '../../../website/js/core/notifText.js';
import { logAction, logItem } from '../../../website/js/screens/moderation.js';
import { parseRoute, href } from '../../../website/js/core/router.js';
import { loadStrings } from './helpers.mjs';
import { assertFormalCzech } from './czech.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const JOB = '22222222-2222-4222-8222-222222222222';
const strings = { en: loadStrings('en'), cs: loadStrings('cs') };

let calls = [];
let reply = { status: 200, body: [] };

beforeEach(async () => {
  reply = { status: 200, body: [] };
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method || 'GET', body: init.body ? JSON.parse(init.body) : null });
    return new Response(reply.body === null ? '' : JSON.stringify(reply.body), { status: reply.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
});

test('the queue and a decision go to their functions', async () => {
  reply.body = [{ id: JOB, title: 'Pomoc na zahradě' }];
  assert.deepEqual(await listingQueue(), [{ id: JOB, title: 'Pomoc na zahradě' }]);
  assert.match(calls[0].url, /\/rest\/v1\/rpc\/mod_listing_queue$/);
  reply.body = { id: JOB, review_state: 'declined' };
  await decideListing(JOB, 'decline', '  Doplňte prosím popis práce.  ', 'v1');
  assert.match(calls[1].url, /\/rest\/v1\/rpc\/mod_decide_listing$/);
  assert.deepEqual(calls[1].body, { p_job: JOB, p_decision: 'decline', p_reason: 'Doplňte prosím popis práce.',
                                    p_seen: 'v1' });
  // The version the moderator read goes with it (20261229000400_listing_support_checks.sql).
  await decideListing(JOB, 'approve', '', 'abc123');
  assert.deepEqual(calls[2].body, { p_job: JOB, p_decision: 'approve', p_reason: null, p_seen: 'abc123' });
  assert.equal(LISTING_REASON_MAX, 500);
});

test('a non-array answer reads as an empty queue', async () => {
  reply.body = null;
  assert.deepEqual(await listingQueue(), []);
});

test('the tab is a moderation section', () => {
  assert.deepEqual(parseRoute('#/moderation/listings').params, { section: 'listings' });
  assert.equal(href('moderation', { section: 'listings' }), '#/moderation/listings');
});

test('the log says what was decided and names the job as it was', () => {
  for (const lang of ['en', 'cs']) {
    const s = strings[lang];
    useStrings(lang, s);
    assert.equal(logAction({ action: 'listing', decision: 'approve' }), s['mod.log.listing.approve']);
    assert.equal(logAction({ action: 'listing', decision: 'decline' }), s['mod.log.listing.decline']);
    assert.equal(logAction({ action: 'listing', decision: 'later' }), 'later');
    assert.equal(logItem({ action: 'listing', details: { title: 'Pomoc na zahradě' } }),
      s['mod.log.item'].replace('{text}', 'Pomoc na zahradě'));
  }
});

test('the employer\'s notice: approved, or not with the reason, and a link to the job in My jobs', () => {
  const approved = { kind: 'listing_review', title: 'Listing approved', link_id: JOB,
    body: 'A Gigvanta moderator approved your job. It is now visible on Gigvanta.' };
  const declined = { kind: 'listing_review', title: 'Listing not approved', link_id: JOB,
    body: 'Doplňte prosím, co přesně budete dělat.' };
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const a = notificationText(approved, { jobTitle: 'Tajná nabídka' });
    assert.equal(a.title, strings[lang]['notif.listing_review.approved.title']);
    assert.equal(a.href, `#/my-jobs/${JOB}`);
    const d = notificationText(declined, { jobTitle: 'Tajná nabídka' });
    assert.ok(d.body.includes('Doplňte prosím, co přesně budete dělat.'), d.body);
    assert.equal(d.href, `#/my-jobs/${JOB}`);
    for (const r of [a, d]) assert.ok(!`${r.title} ${r.body}`.includes('Tajná nabídka'), 'no job title');
  }
});

test('the new texts are in both languages, the Czech formal', () => {
  const keys = Object.keys(strings.en).filter((k) => /^(mod\.listings\.|my_jobs\.review\.|job\.review\.|notif\.listing_review\.|mod\.log\.listing\.)/.test(k)
    || ['post_job.publishedForReview', 'post_job.savedForReview', 'mod.tab.listings'].includes(k));
  assert.ok(keys.length > 40, String(keys.length));
  for (const k of keys) {
    assert.ok(strings.cs[k], k);
    assertFormalCzech(strings.cs[k], k);
  }
});

// 20261229000400_listing_support_checks.sql: a job changed while the moderator read it, a new
// job from an older app kept as a draft, a company's link and registered name.
test('a new job kept as a draft: the notice in the reader\'s language, linked to the job', () => {
  const n = { kind: 'listing_quality', title: 'Job saved as a draft', link_id: JOB,
    body: 'Your new job was saved as a draft, so nobody else sees it yet. The title is too short: use at least 8 '
      + 'characters and 2 words that say what the work is. Change it in My jobs, Drafts, then publish it.' };
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const r = notificationText(n, {});
    assert.equal(r.title, strings[lang]['notif.listing_quality.draft.title']);
    assert.equal(r.body, strings[lang]['notif.listing_quality.draft.body']);
    assert.equal(r.href, `#/my-jobs/${JOB}`);
  }
});

test('the texts for a changed listing and a company\'s link are in both languages, the Czech formal', () => {
  const keys = ['refusal.listing_changed', 'refusal.company_link_needed', 'refusal.company_email_not_business',
    'refusal.registered_name_needed', 'mod.listings.gone', 'mod.verify.link', 'mod.verify.linkHint',
    'mod.verify.linkChoose', 'mod.verify.link.business_email', 'mod.verify.registeredName',
    'mod.verify.registeredNameHint', 'notif.listing_quality.draft.title', 'notif.listing_quality.draft.body',
    'refusal.support_busy', 'refusal.support_busyContact', 'post_job.err.payFixedMin', 'post_job.err.payFixedMinRun', 'post_job.publishedForReview', 'mod.ares.lede', 'mod.ares.match'];
  for (const k of keys) {
    assert.ok(strings.en[k], k);
    assert.ok(strings.cs[k], k);
    assertFormalCzech(strings.cs[k], k);
  }
  // A matching name in the register is not proof that the person acts for the company.
  assert.match(strings.en['mod.ares.match'], /doesn't prove/);
  assert.doesNotMatch(strings.en['mod.ares.lede'], /without ID files/);
});

test('the staff support list pages past 200 by offset, and says how many there are in both languages', async () => {
  const { supportQueue, SUPPORT_PAGE } = await import('../../../website/js/api/support.js');
  assert.equal(SUPPORT_PAGE, 200);
  reply.body = [{ id: JOB, queue_total: 431 }];
  assert.deepEqual(await supportQueue('new'), [{ id: JOB, queue_total: 431 }]);
  assert.match(calls[0].url, /\/rest\/v1\/rpc\/mod_support_queue$/);
  assert.deepEqual(calls[0].body, { p_state: 'new', p_offset: 0 });
  await supportQueue('done', { offset: 400 });
  assert.deepEqual(calls[1].body, { p_state: 'done', p_offset: 400 });
  await supportQueue('weird', { offset: -5 });
  assert.deepEqual(calls[2].body, { p_state: 'new', p_offset: 0 });
  for (const lang of ['en', 'cs']) {
    useStrings(strings[lang]);
    for (const key of ['mod.support.more', 'mod.support.prevPage', 'mod.support.nextPage']) {
      assert.ok(strings[lang][key], `${lang} ${key}`);
    }
    assert.match(strings[lang]['mod.support.more'], /\{first\}.*\{last\}.*\{total\}/);
  }
  assertFormalCzech(strings.cs['mod.support.more']);
  // The Czech approval notice doesn't promise that everyone sees the job.
  assert.doesNotMatch(strings.cs['notif.listing_review.approved.body'], /všichni/);
});

test('a live listing taken off Gigvanta because the employer may be under 18 reads in the page\'s language', async () => {
  // private.withdraw_unconfirmed_listings (20261229000600_review_followups.sql): an approved open
  // listing has its own fixed words (it was never in review).
  const { ADULT_TAKEN_DOWN_REASON, reviewReasonText } = await import('../../../website/js/core/scheduleText.js');
  const n = { kind: 'listing_review', title: 'Listing taken off Gigvanta', body: ADULT_TAKEN_DOWN_REASON, link_id: JOB };
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const out = notificationText(n);
    assert.equal(out.title, strings[lang]['notif.listing_review.adultTakenDown.title']);
    assert.equal(out.body, strings[lang]['notif.listing_review.adultTakenDown.body']);
    const t = (k) => strings[lang][k];
    assert.equal(reviewReasonText(ADULT_TAKEN_DOWN_REASON, t), strings[lang]['my_jobs.review.adultTakenDown']);
  }
  assert.doesNotMatch(strings.en['my_jobs.review.adultTakenDown'], /review/);
  assertFormalCzech(strings.cs['my_jobs.review.adultTakenDown']);
  assertFormalCzech(strings.cs['notif.listing_review.adultTakenDown.body']);
});

test('a listing taken out of review because the employer may be under 18 reads in the page\'s language', async () => {
  // private.withdraw_unconfirmed_listings (20261229000600_review_followups.sql): fixed words, no moderator's.
  const { ADULT_ONLY_REASON, reviewReasonText } = await import('../../../website/js/core/scheduleText.js');
  const n = { kind: 'listing_review', title: 'Listing not approved', body: ADULT_ONLY_REASON, link_id: JOB };
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const out = notificationText(n);
    assert.equal(out.title, strings[lang]['notif.listing_review.adultOnly.title']);
    assert.equal(out.body, strings[lang]['notif.listing_review.adultOnly.body']);
    const t = (k) => strings[lang][k];
    assert.equal(reviewReasonText(ADULT_ONLY_REASON, t), strings[lang]['my_jobs.review.adultOnly']);
    assert.equal(reviewReasonText('Doplňte popis.', t), 'Doplňte popis.');
  }
  assertFormalCzech(strings.cs['my_jobs.review.adultOnly']);
  // A moderator's own reason still reads as the declined notice.
  useStrings('en', strings.en);
  assert.match(notificationText({ ...n, body: 'Doplňte popis.' }).body, /Reason: Doplňte popis\./);
});

// A job a change sent back to review, or a moderator declined, is still shown to the people who
// applied as it was last approved (rpc/my_application_jobs, 20261229000600_review_followups.sql),
// so the employer's notes never say that only they see it.
test('the held and declined notes don\'t say that nobody else sees the job', () => {
  const keys = ['job.review.pendingBody', 'job.review.pendingBodyYouth', 'my_jobs.review.pendingBody',
    'my_jobs.review.pendingBodyYouth', 'my_jobs.review.declinedBody', 'post_job.intro.held', 'post_job.intro.declined'];
  for (const k of keys) {
    assert.doesNotMatch(strings.en[k], /only you|nobody else|anyone sees|shown to anyone/i, k);
    assert.doesNotMatch(strings.cs[k], /jen vy|nikdo jiný|kdokoli uvidí/i, k);
    assert.match(strings.en[k], /Find work/, k);
    assert.match(strings.cs[k], /Najít práci/, k);
    assertFormalCzech(strings.cs[k]);
  }
});
