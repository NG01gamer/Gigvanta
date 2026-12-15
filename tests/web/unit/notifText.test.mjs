// notificationText(n, facts): the server's English notification, written again
// in the reader's language. Fixtures are the exact English the latest migration
// that inserts each kind writes (grep "private.notify(" supabase/migrations).
import { test } from 'node:test';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import { useStrings } from '../../../website/js/core/i18n.js';
import { notificationText } from '../../../website/js/core/notifText.js';
import { loadStrings } from './helpers.mjs';

const NNBSP = ' ';
const JOB = '11111111-2222-4333-8444-555555555555';
const CONV = '99999999-2222-4333-8444-555555555555';
const ACTOR = 'aaaaaaaa-2222-4333-8444-555555555555';
const T = 'Hlídání psa';
const NAME = 'Eva N.';

const PRIVATE_BODY = 'Because your year of birth says you may be under 18, your profile is now private: signed-in '
  + 'members see only your first name and the first letter of your surname. People who aren\'t signed in never see the '
  + 'profile of anyone under 18. You can turn Private profile off in Settings; your full name and profile are then '
  + 'shown to signed-in members only.';

const row = (o) => ({ id: 'n1', user_id: 'u1', link_id: JOB, actor_id: null, read: false,
                      created_at: '2026-12-07T10:00:00Z', ...o });

// kind, server row, facts, href, what both languages must contain, a Czech word
const CASES = [
  ['application new', row({ kind: 'application', title: 'New application', body: `${NAME} applied to "${T}"`, actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, `#/my-jobs/${JOB}`, [NAME, T]],
  ['application again', row({ kind: 'application', title: 'New application', body: `${NAME} applied again to "${T}"`, actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, `#/my-jobs/${JOB}`, [NAME, T]],
  ['application_withdrawn', row({ kind: 'application_withdrawn', title: 'Application withdrawn', body: `${NAME} withdrew from "${T}"`, actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, `#/my-jobs/${JOB}`, [NAME, T]],
  ['application_status accepted', row({ kind: 'application_status', title: 'Application accepted', body: `"${T}": accepted` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status rejected', row({ kind: 'application_status', title: 'Application rejected', body: `"${T}": rejected` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status started', row({ kind: 'application_status', title: 'Job started', body: `"${T}": in progress` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status completed', row({ kind: 'application_status', title: 'Job completed', body: `"${T}": completed` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status shortlisted', row({ kind: 'application_status', title: 'Shortlisted', body: `"${T}": shortlisted` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status cancelled', row({ kind: 'application_status', title: 'Place cancelled', body: `The employer cancelled your place on ${T}.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  // Work under way cancelled (20261224200000_review_safety.sql): by the employer (the worker's
  // "Place cancelled"), by the worker (the employer's "Work cancelled"), each with an optional reason.
  ['application_status work cancelled', row({ kind: 'application_status', title: 'Place cancelled',
    body: `The employer cancelled the work on "${T}".` }), { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status work cancelled, reason', row({ kind: 'application_status', title: 'Place cancelled',
    body: `The employer cancelled the work on "${T}". Reason: Prší, přesuneme to` }),
   { jobTitle: T }, `#/job/${JOB}`, [T, 'Prší, přesuneme to']],
  ['application_withdrawn work cancelled', row({ kind: 'application_withdrawn', title: 'Work cancelled',
    body: `${NAME} cancelled the work on "${T}".`, actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, `#/my-jobs/${JOB}`, [NAME, T]],
  ['application_withdrawn work cancelled, reason', row({ kind: 'application_withdrawn', title: 'Work cancelled',
    body: `${NAME} cancelled the work on "${T}". Reason: Onemocněla jsem`, actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, `#/my-jobs/${JOB}`, [NAME, T, 'Onemocněla jsem']],
  ['application_status cancelled for age', row({ kind: 'application_status', title: 'Place cancelled',
    body: `"${T}" is now only open to people aged 18 or over, so your place was cancelled.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T, '18']],
  ['application_status closed for age', row({ kind: 'application_status', title: 'Application closed',
    body: `"${T}" is now only open to people aged 16 or over, so your application was closed.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T, '16']],
  ['application_status closed, age rules', row({ kind: 'application_status', title: 'Application closed',
    body: `"${T}" has age rules that you no longer meet after the change to your year of birth, so your application was closed.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status cancelled, age rules', row({ kind: 'application_status', title: 'Place cancelled',
    body: `"${T}" has age rules that you no longer meet after the change to your year of birth, so your place was cancelled.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['application_status age rules, started', row({ kind: 'application_status', title: 'Age rules not met',
    body: `"${T}" has age rules that you no longer meet after the change to your year of birth. You can only do work the rules allow; the employer was asked to confirm completion once that is done, or now to end the work.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['job_age_rules employer', row({ kind: 'job_age_rules', title: 'Age rules not met',
    body: `Someone working on "${T}" no longer meets the job's age rules. Give them no work outside what the rules allow, and press Confirm completion in My jobs when their work is done, or now to end it.` }),
   { jobTitle: T }, `#/my-jobs/${JOB}`, [T]],
  ['job pay', row({ kind: 'job', title: 'Pay changed', body: `The pay for "${T}" is now 1${NNBSP}500 Kč/h.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T, `1${NNBSP}500 Kč/h`]],
  ['job_closed', row({ kind: 'job_closed', title: 'Job closed', body: `"${T}" is no longer taking applications. The employer can still accept yours, or you can withdraw it from My applications.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['job_closed ended', row({ kind: 'job_closed', title: 'Job closed',
    body: `"${T}" is no longer taking applications. Its last day has passed.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  ['job_ended', row({ kind: 'job_ended', title: 'Job ended', body: `"${T}" has passed its last day and was closed.` }),
   { jobTitle: T }, `#/my-jobs/${JOB}`, [T]],
  ['job_removed', row({ kind: 'job_removed', title: 'Job removed', link_id: null,
    body: `"${T}" was removed by the employer, so your application was closed.` }),
   {}, '#/applications', [T]],
  ['job_hidden employer', row({ kind: 'job_hidden', title: 'Job hidden after reports',
    body: `"${T}" was reported and is hidden. It takes no new applications or hires, and can't be edited or deleted, until a Gigvanta moderator has reviewed it. Work already agreed can be finished.` }),
   { jobTitle: T }, `#/my-jobs/${JOB}`, [T]],
  ['job_hidden worker', row({ kind: 'job_hidden', title: 'Job on hold',
    body: `"${T}" was reported and is hidden. Nobody new can be hired for it until a Gigvanta moderator has reviewed it.` }),
   { jobTitle: T }, `#/job/${JOB}`, [T]],
  // A suspension's notice never names the job, and the page adds no title either.
  ['job_hidden on hold (a suspension)', row({ kind: 'job_hidden', title: 'Job on hold',
    body: 'A job you applied to is on hold for now. Nobody new can be hired for it until it is back.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
  ['account suspended', row({ kind: 'account_suspended', title: 'Account suspended', link_id: null,
    body: "A Gigvanta admin suspended your account until 1 Jan 2027, 00:00 (Prague time). You can't post, message, apply "
      + 'or change your profile, and what you posted is hidden. You\'re signed out until then. '
      + 'To get your data or delete your account, use the contact below. To ask about it, write to pomoc@example.org. Reason: Spam v komunitě.' }),
   {}, null, ['pomoc@example.org', 'Spam v komunitě.']],
  ['suspension lifted', row({ kind: 'account_suspended', title: 'Suspension lifted', link_id: null,
    body: 'A Gigvanta admin lifted the suspension of your account. What it hid is visible again.' }), {}, null, []],
  ['message', row({ kind: 'message', title: `New message from ${NAME}`, body: 'Ahoj, máš čas v sobotu?', link_id: CONV, actor_id: ACTOR }),
   { actorName: NAME }, `#/messages/${CONV}`, [NAME, 'Ahoj, máš čas v sobotu?']],
  ['comment', row({ kind: 'comment', title: 'New comment on your post', body: `${NAME}: Super nápad!`, link_id: CONV, actor_id: ACTOR }),
   { actorName: NAME }, `#/community/${CONV}`, [NAME, 'Super nápad!']],
  ['review', row({ kind: 'review', title: 'New review', body: `${NAME} rated you 4/5 for "${T}"`, actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, '#/me', [NAME, T, '4']],
  ['account_restricted', row({ kind: 'account_restricted', title: 'Messaging limited', link_id: null,
    body: "Several people reported your account, so you can't message anyone under 18 for now. A Gigvanta moderator will review the reports." }),
   {}, null, []],
  ['report_reviewed upheld', row({ kind: 'report_reviewed', title: 'Your report was reviewed', link_id: null,
    body: 'Thanks for reporting. A Gigvanta moderator agreed and took action.' }), {}, null, []],
  ['report_reviewed dismissed', row({ kind: 'report_reviewed', title: 'Your report was reviewed', link_id: null,
    body: 'Thanks for reporting. A Gigvanta moderator looked at it and found no rule broken.' }), {}, null, []],
  ['verification approved company', row({ kind: 'verification', title: 'Verification approved', link_id: null,
    body: 'Your account now shows the "Verified company" badge.' }), {}, '#/verification', []],
  ['verification approved person', row({ kind: 'verification', title: 'Verification approved', link_id: null,
    body: 'Your account now shows the "Verified person" badge.' }), {}, '#/verification', []],
  ['verification not approved', row({ kind: 'verification', title: 'Verification not approved', link_id: null,
    body: 'Fotka je rozmazaná' }), {}, '#/verification', ['Fotka je rozmazaná']],
  ['verification expired', row({ kind: 'verification', title: 'Verification request expired', link_id: null,
    body: 'Nobody reviewed your documents within 30 days, so we deleted them. You can ask again.' }), {}, '#/verification', ['30']],
  ['verification expired, closed', row({ kind: 'verification', title: 'Verification request expired', link_id: null,
    body: 'Nobody reviewed your request within 30 days, so it was closed and your documents will be deleted. You can ask again.' }),
    {}, '#/verification', ['30']],
  // An admin's actions (20261222000000_admins.sql).
  ['moderation job edited', row({ kind: 'moderation', title: 'Job edited by a moderator',
    body: `A Gigvanta moderator edited your job "${T}". Reason: Telefonní číslo smazáno.` }),
   {}, `#/my-jobs/${JOB}`, [T, 'Telefonní číslo smazáno.']],
  ['moderation job edited, no reason', row({ kind: 'moderation', title: 'Job edited by a moderator',
    body: `A Gigvanta moderator edited your job "${T}".` }), {}, `#/my-jobs/${JOB}`, [T]],
  ['moderation job removed', row({ kind: 'moderation', title: 'Job removed by a moderator', link_id: null,
    body: `A Gigvanta moderator removed your job "${T}". Reason: Podvod` }), {}, '#/my-jobs', [T, 'Podvod']],
  ['moderation post removed', row({ kind: 'moderation', title: 'Post removed by a moderator', link_id: null,
    body: 'A Gigvanta moderator removed your post "Prodám kolo, volejte 777 123 456".' }), {}, '#/community',
   ['Prodám kolo, volejte 777 123 456']],
  ['moderation comment removed', row({ kind: 'moderation', title: 'Comment removed by a moderator', link_id: CONV,
    body: 'A Gigvanta moderator removed your comment "Napiš mi na Insta". Reason: Žádné kontakty.' }), {},
   `#/community/${CONV}`, ['Napiš mi na Insta', 'Žádné kontakty.']],
  ['moderation comment removed, no post', row({ kind: 'moderation', title: 'Comment removed by a moderator', link_id: null,
    body: 'A Gigvanta moderator removed your comment "Napiš mi na Insta".' }), {}, '#/community', ['Napiš mi na Insta']],
  // An admin removed a review (20261224200000_review_safety.sql): its start, or its stars when it has no words.
  ['moderation review removed', row({ kind: 'moderation', title: 'Review removed by a moderator', link_id: null,
    body: 'A Gigvanta moderator removed your review "Líná a drzá holka". Reason: Urážka' }), {}, null,
   ['Líná a drzá holka', 'Urážka']],
  ['moderation review removed, stars only', row({ kind: 'moderation', title: 'Review removed by a moderator', link_id: null,
    body: 'A Gigvanta moderator removed your review "1/5".' }), {}, null, ['1/5']],
  ['job_removed by a moderator', row({ kind: 'job_removed', title: 'Job removed by a moderator', link_id: null,
    body: `"${T}" was removed by a Gigvanta moderator, so your application was closed.` }), {}, '#/applications', [T]],
  // A birth year made the profile private (20261224100000_minor_privacy.sql).
  ['profile_private', row({ kind: 'profile_private', title: 'Your profile is now private', link_id: null,
    body: PRIVATE_BODY }), {}, '#/settings', ['18']],
  ['account_restricted by a moderator', row({ kind: 'account_restricted', title: 'Messaging limited', link_id: null,
    body: "A Gigvanta moderator limited your account, so you can't message anyone under 18 for now. Reason: Žádal o fotky" }),
   {}, null, ['18', 'Žádal o fotky']],
  // The profile text a moderator's limit holds (20261228000600_abuse_followups.sql).
  ['account_restricted profile text held', row({ kind: 'account_restricted', title: 'Profile text hidden', link_id: null,
    body: "While your account is limited, your profile text, location, skills and experience are hidden and can't be changed. They come back when the limit is lifted." }),
   {}, null, []],
  // Without the job's title, to someone the employer may not write to now (20261227000000_safety_highs.sql).
  ['job pay, plain', row({ kind: 'job', title: 'Pay changed', body: 'The pay for a job you applied to has changed.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
  ['job_hidden worker, plain', row({ kind: 'job_hidden', title: 'Job on hold',
    body: 'A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta moderator has reviewed it.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
  ['job_closed, plain', row({ kind: 'job_closed', title: 'Job closed', body: 'A job you applied to is no longer taking applications. The employer can still accept yours, or you can withdraw it from My applications.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
  ['job_closed ended, plain', row({ kind: 'job_closed', title: 'Job closed',
    body: 'A job you applied to is no longer taking applications. Its last day has passed.' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status cancelled for age, plain', row({ kind: 'application_status', title: 'Place cancelled',
    body: 'A job you applied to is now only open to people aged 18 or over, so your place was cancelled.' }),
   { jobTitle: T }, `#/job/${JOB}`, ['18']],
  ['application_status closed for age, plain', row({ kind: 'application_status', title: 'Application closed',
    body: 'A job you applied to is now only open to people aged 16 or over, so your application was closed.' }),
   { jobTitle: T }, `#/job/${JOB}`, ['16']],
  ['job_removed, plain', row({ kind: 'job_removed', title: 'Job removed', link_id: null,
    body: 'A job you applied to was removed by the employer, so your application was closed.' }), {}, '#/applications', []],
  ['job_removed by a moderator, plain', row({ kind: 'job_removed', title: 'Job removed by a moderator', link_id: null,
    body: 'A job you applied to was removed by a Gigvanta moderator, so your application was closed.' }), {}, '#/applications', []],
  ['application_status accepted, plain', row({ kind: 'application_status', title: 'Application accepted',
    body: 'A job you applied to: accepted' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status rejected, plain', row({ kind: 'application_status', title: 'Application rejected',
    body: 'A job you applied to: rejected' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status started, plain', row({ kind: 'application_status', title: 'Job started',
    body: 'A job you applied to: in progress' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status completed, plain', row({ kind: 'application_status', title: 'Job completed',
    body: 'A job you applied to: completed' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status shortlisted, plain', row({ kind: 'application_status', title: 'Shortlisted',
    body: 'A job you applied to: shortlisted' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status place cancelled, plain', row({ kind: 'application_status', title: 'Place cancelled',
    body: 'The employer cancelled your place on a job you applied to.' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status work cancelled, plain', row({ kind: 'application_status', title: 'Place cancelled',
    body: 'The employer cancelled the work on a job you applied to.' }), { jobTitle: T }, `#/job/${JOB}`, []],
  ['review, plain', row({ kind: 'review', title: 'New review', body: 'You were rated 4/5 for a job.', actor_id: ACTOR }),
   { actorName: NAME, jobTitle: T }, '#/me', ['4']],
  ['application_status place cancelled for age rules, plain', row({ kind: 'application_status', title: 'Place cancelled',
    body: 'A job you applied to has age rules that you no longer meet after the change to your year of birth, so your place was cancelled.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status closed for age rules, plain', row({ kind: 'application_status', title: 'Application closed',
    body: 'A job you applied to has age rules that you no longer meet after the change to your year of birth, so your application was closed.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
  ['application_status age rules started, plain', row({ kind: 'application_status', title: 'Age rules not met',
    body: 'A job you applied to has age rules that you no longer meet after the change to your year of birth. You can only do work the rules allow; the employer was asked to confirm completion once that is done, or now to end the work.' }),
   { jobTitle: T }, `#/job/${JOB}`, []],
];

const strings = { en: loadStrings('en'), cs: loadStrings('cs') };

for (const [name, n, facts, href, contains] of CASES) {
  test(`${name}: both languages, with the name and job, and the right link`, () => {
    const out = {};
    for (const lang of ['en', 'cs']) {
      useStrings(lang, strings[lang]);
      const r = notificationText(n, facts);
      out[lang] = r;
      assert.equal(r.href, href, `${lang} href`);
      const text = `${r.title}\n${r.body}`;
      for (const c of contains) assert.ok(text.includes(c), `${lang}: "${text}" lacks "${c}"`);
      assert.ok(!/\{\w+\}/.test(text), `${lang}: unfilled placeholder in "${text}"`);
      assert.ok(!text.includes('notif.'), `${lang}: missing key in "${text}"`);
    }
    // The Czech text is written in Czech, not the server's English.
    assert.notEqual(out.cs.title, n.title, 'cs title is translated');
    assert.notEqual(out.cs.title, out.en.title, 'cs and en titles differ');
  });
}

test('application accepted reads přijat in czech', () => {
  useStrings('cs', strings.cs);
  const r = notificationText(CASES[3][1], { jobTitle: T });
  assert.match(r.body, /přijat/);
});

test('the pay keeps its czech number format', () => {
  useStrings('en', strings.en);
  const r = notificationText(CASES.find((c) => c[0] === 'job pay')[1], {});
  assert.ok(r.body.includes(`1${NNBSP}500 Kč/h`), r.body);
  assert.ok(r.body.includes(T), 'title parsed from the body when the job is not known');
});

test('review gives the rating', () => {
  useStrings('cs', strings.cs);
  const r = notificationText(CASES.find((c) => c[0] === 'review')[1], { actorName: NAME, jobTitle: T });
  assert.ok(r.body.includes('4'), r.body);
});

test('a review on a job that isn\'t approved: the name and rating in czech, no title, the current name', () => {
  // 20261229000600_review_followups.sql: "<name> rated you 4/5 for a job." while the job is held.
  const n = row({ kind: 'review', title: 'New review', body: `${NAME} rated you 4/5 for a job.`, actor_id: ACTOR });
  useStrings('cs', strings.cs);
  const cs = notificationText(n, {});
  assert.equal(cs.title, 'Nové hodnocení');
  assert.equal(cs.body, `${NAME} vás ohodnotil(a) 4/5 za práci.`);
  const renamed = notificationText(n, { actorName: 'Nove Jmeno' });
  assert.ok(renamed.body.startsWith('Nove Jmeno vás'), renamed.body);
  useStrings('en', strings.en);
  assert.equal(notificationText(n, {}).body, `${NAME} rated you 4/5 for a job.`);
});

test('verification: the badge is named in the reader\'s language, the reason as written', () => {
  const approved = (b) => CASES.find((c) => c[0] === `verification approved ${b}`)[1];
  useStrings('en', strings.en);
  assert.equal(notificationText(approved('company'), {}).title, 'Verification approved');
  assert.ok(notificationText(approved('company'), {}).body.includes(strings.en['verify.badge.companyNoName']));
  assert.ok(notificationText(approved('person'), {}).body.includes(strings.en['verify.badge.person']));
  useStrings('cs', strings.cs);
  assert.ok(notificationText(approved('company'), {}).body.includes(strings.cs['verify.badge.companyNoName']));
  assert.ok(notificationText(approved('person'), {}).body.includes(strings.cs['verify.badge.person']));
  const rejected = CASES.find((c) => c[0] === 'verification not approved')[1];
  assert.equal(notificationText(rejected, {}).body, 'Fotka je rozmazaná');
  // A verification text that doesn't parse still opens the verification screen.
  const odd = row({ kind: 'verification', title: 'Verification changed', body: 'Something else.', link_id: null });
  assert.deepEqual(notificationText(odd, {}), { title: 'Verification changed', body: 'Something else.', href: '#/verification' });
});

test('an unknown kind comes back as the server wrote it', () => {
  useStrings('cs', strings.cs);
  const n = row({ kind: 'something_new', title: 'Something new', body: 'A thing happened.' });
  assert.deepEqual(notificationText(n, {}), { title: 'Something new', body: 'A thing happened.', href: null });
});

test('text that does not parse comes back unchanged', () => {
  useStrings('cs', strings.cs);
  const n = row({ kind: 'application_status', title: 'Application updated', body: `"${T}": weird` });
  const r = notificationText(n, { jobTitle: T });
  assert.equal(r.title, 'Application updated');
  assert.equal(r.body, `"${T}": weird`);
  assert.equal(r.href, `#/job/${JOB}`);
});

test('job_removed takes its title from the body', () => {
  useStrings('en', strings.en);
  const r = notificationText(CASES.find((c) => c[0] === 'job_removed')[1], { jobTitle: 'Something else' });
  assert.ok(r.body.includes(T), r.body);
  assert.equal(r.href, '#/applications');
});

test('a deleted actor is a former member; a known name wins over the body', () => {
  useStrings('cs', strings.cs);
  const gone = { ...CASES[0][1], actor_id: null, body: `Former member applied to "${T}"` };
  assert.ok(notificationText(gone, {}).body.includes('Bývalý člen'));
  useStrings('en', strings.en);
  assert.ok(notificationText(gone, {}).body.includes('Former member'));
  const renamed = notificationText(CASES[0][1], { actorName: 'Eva Nová', jobTitle: 'Venčení' });
  assert.ok(renamed.body.includes('Eva Nová') && renamed.body.includes('Venčení'), renamed.body);
});

test('user text is kept as text', () => {
  useStrings('en', strings.en);
  const n = row({ kind: 'message', title: 'New message from <b>x</b>', body: '<img src=x onerror=alert(1)>',
                  link_id: CONV, actor_id: ACTOR });
  const r = notificationText(n, { actorName: '<b>x</b>' });
  assert.equal(r.body, '<img src=x onerror=alert(1)>');
  assert.ok(r.title.includes('<b>x</b>'));
});

test('an expired request does not claim its files are already gone', () => {
  // The clean-up deletes them later; until it has run they may still be there.
  for (const key of ['notif.verification.expired.body', 'verify.status.expired']) {
    assert.doesNotMatch(strings.en[key], /we deleted/i, `en ${key}`);
    assert.match(strings.en[key], /will be deleted/, `en ${key}`);
    assert.doesNotMatch(strings.cs[key], /smazali/, `cs ${key}`);
    assert.match(strings.cs[key], /smažeme/, `cs ${key}`);
  }
});

test('a job closed after its last day says so; one closed by hand keeps its own text', () => {
  const ended = row({ kind: 'job_closed', title: 'Job closed', link_id: 'x',
                      body: '"Hlídání" is no longer taking applications. Its last day has passed.' });
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const r = notificationText(ended, {});
    assert.equal(r.body, strings[lang]['notif.job_closed.ended.body'].replace('{job}', 'Hlídání'));
    assert.equal(r.title, strings[lang]['notif.job_closed.closed.title']);
    const byHand = notificationText(CASES.find((c) => c[0] === 'job_closed')[1], {});
    assert.equal(byHand.body, strings[lang]['notif.job_closed.closed.body'].replace('{job}', T));
  }
  assert.equal(strings.en['notif.job_closed.ended.title'], strings.en['notif.job_closed.closed.title']);
  assert.equal(strings.cs['notif.job_closed.ended.title'], strings.cs['notif.job_closed.closed.title']);
});

test('the employer\'s "Job ended" opens the job in My jobs', () => {
  useStrings('cs', strings.cs);
  const n = row({ kind: 'job_ended', title: 'Job ended', link_id: 'x', body: '"Hlídání" has passed its last day and was closed.' });
  const r = notificationText(n, {});
  assert.equal(r.href, '#/my-jobs/x');
  assert.equal(r.title, strings.cs['notif.job_ended.ended.title']);
  assert.equal(r.body, strings.cs['notif.job_ended.ended.body'].replace('{job}', 'Hlídání'));
});

test('a shortlist notice reads as the employer shortlisting you', () => {
  const n = row({ kind: 'application_status', title: 'Shortlisted', body: '"Hlídání": shortlisted', link_id: 'j' });
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const r = notificationText(n, {});
    assert.equal(r.href, '#/job/j');
    assert.equal(r.title, strings[lang]['notif.application_status.shortlisted.title']);
    assert.equal(r.body, strings[lang]['notif.application_status.shortlisted.body'].replace('{job}', 'Hlídání'));
  }
  assert.equal(strings.en['notif.application_status.shortlisted.title'], "You're on the shortlist");
  assert.equal(strings.en['notif.application_status.shortlisted.body'], 'The employer shortlisted you for “{job}”.');
  assert.equal(strings.cs['notif.application_status.shortlisted.title'], 'Jste v užším výběru');
  assert.equal(strings.cs['notif.application_status.shortlisted.body'], 'Zaměstnavatel vás zařadil do užšího výběru na „{job}“.');
});

test('age rules after a birth year change: no age in the text, and the real button names', () => {
  const pick = (name) => CASES.find((c) => c[0] === name)[1];
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    for (const name of ['application_status closed, age rules', 'application_status cancelled, age rules',
                        'application_status age rules, started', 'job_age_rules employer']) {
      const r = notificationText(pick(name), { jobTitle: T });
      assert.ok(!/\d/.test(`${r.title} ${r.body}`), `${lang} ${name}: "${r.body}" has a number`);
    }
    assert.notEqual(notificationText(pick('application_status closed, age rules'), {}).body,
                    notificationText(CASES.find((c) => c[0] === 'application_status closed for age')[1], {}).body);
    const emp = notificationText(pick('job_age_rules employer'), { jobTitle: T }).body;
    assert.ok(emp.includes(strings[lang]['applicants.complete']), `${lang}: "${emp}" names the button`);
    assert.ok(emp.includes(strings[lang]['nav.myJobs']), `${lang}: "${emp}" names My jobs`);
  }
});

test('an admin\'s notice without a reason says nothing about one, and keeps a quoted title whole', () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const plain = notificationText(CASES.find((c) => c[0] === 'moderation job edited, no reason')[1], {});
    assert.doesNotMatch(plain.body, /Reason|Důvod/);
    const quoted = notificationText(row({ kind: 'moderation', title: 'Job edited by a moderator',
      body: 'A Gigvanta moderator edited your job "Hlídání "Bařiny"". Reason: Překlep' }), {});
    assert.ok(quoted.body.includes('Hlídání "Bařiny"'), quoted.body);
    assert.ok(quoted.body.endsWith(lang === 'en' ? 'Reason: Překlep' : 'Důvod: Překlep'), quoted.body);
    const limited = notificationText(row({ kind: 'account_restricted', title: 'Messaging limited', link_id: null,
      body: "A Gigvanta moderator limited your account, so you can't message anyone under 18 for now." }), {});
    assert.doesNotMatch(limited.body, /Reason|Důvod/);
  }
  // The moderator's words aren't the employer's: each kind of removal reads its own way.
  useStrings('en', strings.en);
  const byEmployer = notificationText(CASES.find((c) => c[0] === 'job_removed')[1], {});
  const byModerator = notificationText(CASES.find((c) => c[0] === 'job_removed by a moderator')[1], {});
  assert.match(byEmployer.body, /by the employer/);
  assert.match(byModerator.body, /by a Gigvanta moderator/);
});

test('a moderator\'s notice links by its title too, as its email does, when the body doesn\'t parse', () => {
  useStrings('en', strings.en);
  const odd = (title, link_id) => notificationText(row({ kind: 'moderation', title, link_id, body: 'Something else.' }), {});
  assert.equal(odd('Job edited by a moderator', JOB).href, `#/my-jobs/${JOB}`);
  assert.equal(odd('Job edited by a moderator', null).href, '#/my-jobs');
  assert.equal(odd('Job removed by a moderator', null).href, '#/my-jobs');
  assert.equal(odd('Post removed by a moderator', null).href, '#/community');
  assert.equal(odd('Comment removed by a moderator', CONV).href, `#/community/${CONV}`);
  assert.equal(odd('Comment removed by a moderator', null).href, '#/community');
  assert.equal(odd('Profile edited by a moderator', JOB).href, null);
  assert.equal(odd('Job edited by a moderator', JOB).body, 'Something else.');
});

test('the newer profile_private notice says the profile stays private, in both languages', () => {
  // The server's text since 20261228000100_profile_visibility.sql: no switch
  // to offer, strangers see nothing (20261228000700 round of fixes).
  const sql = readFileSync(new URL('../../../supabase/migrations/20261228000100_profile_visibility.sql', import.meta.url), 'utf8');
  const m = /private\.notify\(p_user, 'profile_private', 'Your profile is now private',\s*((?:'(?:[^']|'')*'\s*)+),\s*null\)/.exec(sql);
  assert.ok(m, 'the migration writes the notice');
  const body = [...m[1].matchAll(/'((?:[^']|'')*)'/g)].map((x) => x[1].replace(/''/g, "'")).join('');
  const n = row({ kind: 'profile_private', title: 'Your profile is now private', link_id: null, body });
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const r = notificationText(n, {});
    assert.equal(r.body, strings[lang]['notif.profile_private.switched.body']);
    assert.doesNotMatch(r.body, lang === 'en' ? /turn Private profile off/ : /vypnout/, lang);
    assert.match(r.body, lang === 'en' ? /no contact with don't see it/ : /nejste v kontaktu, ho neuvidí/, lang);
    assert.match(r.body, lang === 'en' ? /always have a private profile/ : /vždy soukromý/, lang);
  }
});

test('the profile_private fixture is the server\'s own text', () => {
  const sql = readFileSync(new URL('../../../supabase/migrations/20261224100000_minor_privacy.sql', import.meta.url), 'utf8');
  const m = /private\.notify\(p_user, 'profile_private', 'Your profile is now private',\s*((?:'(?:[^']|'')*'\s*)+),\s*null\)/.exec(sql);
  assert.ok(m, 'the migration writes the notice');
  const body = [...m[1].matchAll(/'((?:[^']|'')*)'/g)].map((x) => x[1].replace(/''/g, "'")).join('');
  assert.equal(body, PRIVATE_BODY);
});

test('cancelled work: the reason follows as written, and each side reads its own words', () => {
  const pick = (name) => CASES.find((c) => c[0] === name)[1];
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const plain = notificationText(pick('application_status work cancelled'), { jobTitle: T });
    assert.doesNotMatch(plain.body, /Reason|Důvod/);
    const why = notificationText(pick('application_status work cancelled, reason'), { jobTitle: T });
    assert.ok(why.body.endsWith(lang === 'en' ? 'Reason: Prší, přesuneme to' : 'Důvod: Prší, přesuneme to'), why.body);
    // The employer cancelling work isn't the employer cancelling a place someone was accepted for.
    assert.notEqual(plain.body, notificationText(pick('application_status cancelled'), { jobTitle: T }).body);
    const byWorker = notificationText(pick('application_withdrawn work cancelled, reason'), { actorName: NAME, jobTitle: T });
    assert.ok(byWorker.body.startsWith(NAME), byWorker.body);
    assert.notEqual(byWorker.title, notificationText(CASES[2][1], { actorName: NAME, jobTitle: T }).title,
                    'not "Application withdrawn"');
  }
});

test('a notice without the job title never shows it, even when the job is known', () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    for (const [name, n, facts] of CASES.filter((c) => c[0].endsWith(', plain'))) {
      const r = notificationText(n, facts);
      assert.ok(!`${r.title}\n${r.body}`.includes(T), `${lang} ${name}: "${r.body}"`);
      assert.ok(!`${r.title}\n${r.body}`.includes(NAME), `${lang} ${name}: "${r.body}"`);
      assert.ok(r.body !== n.body || lang === 'en', `${lang} ${name}: parsed, not the server's English`);
    }
  }
});

test('a suspension says until when and whom to write to, in the reader\'s language', () => {
  const body = (until, contact, reason = '') => `A Gigvanta admin suspended your account ${until}. You can't post, message, `
    + 'apply or change your profile, and what you posted is hidden. You\'re signed out until then. To get your '
    + `data or delete your account, use the contact below. ${contact}${reason}`;
  const n = (b) => row({ kind: 'account_suspended', title: 'Account suspended', link_id: null, body: b });
  const write = 'To ask about it, write to pomoc@gigvanta.example.';
  const site = "To ask about it, use the contact details on Gigvanta's website.";
  useStrings('cs', strings.cs);
  assert.equal(notificationText(n(body('until 31 Dec 2026, 18:00 (Prague time)', write, ' Reason: Podvod.'))).body,
    'Váš účet byl pozastaven do 31. 12. 2026 18:00 (pražského času). Nemůžete nic zveřejňovat, psát zprávy, hlásit se na '
    + 'nabídky ani měnit profil a to, co jste zveřejnili, je skryté. Do té doby se nepřihlásíte. O svá data nebo '
    + 'smazání účtu požádejte přes kontakt níže. Pokud se chcete na cokoli zeptat, napište na pomoc@gigvanta.example. Důvod: Podvod.');
  const open = notificationText(n(body('until a Gigvanta admin lifts it', site))).body;
  assert.match(open, /pozastaven do doby, než pozastavení zruší admin Gigvanty\./);
  assert.doesNotMatch(open, / ho /);
  // Without an address set, the private support page (20261229000200_support.sql), never a public one.
  assert.match(open, /napište podpoře Gigvanty na gigvanta\.eu\/#\/support\.$/);
  useStrings('en', strings.en);
  assert.equal(notificationText(n(body('until a Gigvanta admin lifts it', site))).body,
    body('until a Gigvanta admin lifts it', 'To ask about it, write to Gigvanta support on gigvanta.eu/#/support.'));
  assert.equal(notificationText(n(body('until 31 Dec 2026, 18:00 (Prague time)', write, ' Reason: Spam.'))).body,
    body('until 31 Dec 2026, 18:00 (Prague time)', write, ' Reason: Spam.'));
  // An end date reads "ended", not "lifted by an admin".
  useStrings('cs', strings.cs);
  const ended = notificationText(row({ kind: 'account_suspended', title: 'Suspension lifted', link_id: null,
    body: 'The suspension of your Gigvanta account has ended. What it hid is visible again.' }));
  assert.equal(ended.title, 'Pozastavení skončilo');
  useStrings('en', strings.en);
  const endedEn = notificationText(row({ kind: 'account_suspended', title: 'Suspension lifted', link_id: null,
    body: 'The suspension of your Gigvanta account has ended. What it hid is visible again.' }));
  assert.equal(endedEn.title, 'Suspension ended');
});

test('a suspended employer\'s "on hold" notice never names the job, in either language', () => {
  const n = row({ kind: 'job_hidden', title: 'Job on hold',
    body: 'A job you applied to is on hold for now. Nobody new can be hired for it until it is back.' });
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const r = notificationText(n, { jobTitle: 'Brigáda u Nováka' });
    assert.ok(!`${r.title} ${r.body}`.includes('Brigáda u Nováka'), `${lang}: ${r.body}`);
    assert.ok(!/\{\w+\}/.test(r.body), r.body);
  }
});

test('notices about a suspended employer\'s job read plainly, without a title or a link, in either language', () => {
  const plain = [
    ['application_status', 'Application rejected', "One of your applications wasn't accepted.", 'Jedna z vašich přihlášek nebyla přijata.'],
    ['application_status', 'Place cancelled', 'One of your places was cancelled.', 'Jedno z vašich míst bylo zrušeno.'],
    ['application_status', 'Application closed', 'One of your applications was closed.', 'Jedna z vašich přihlášek byla uzavřena.'],
    ['application_status', 'Application accepted', 'One of your applications was accepted.', 'Jedna z vašich přihlášek byla přijata.'],
    ['application_status', 'Shortlisted', 'One of your applications was shortlisted.', 'Jedna z vašich přihlášek je v užším výběru.'],
    ['application_status', 'Job started', 'One of your applications was updated.', 'Jedna z vašich přihlášek se změnila.'],
    ['job', 'Pay changed', 'The pay for a job you applied to has changed.', 'Odměna za nabídku, na kterou jste se přihlásili, se změnila.'],
    ['job_closed', 'Job closed', 'A job you applied to is no longer taking applications. You can withdraw your application '
      + 'from My applications.', 'Nabídka, na kterou máte přihlášku, už nepřijímá nové přihlášky. Svou přihlášku můžete '
      + 'stáhnout v Mých přihláškách.'],
    ['job_removed', 'Job removed', 'A job you applied to was removed, so your application was closed.',
      'Nabídka, na kterou máte přihlášku, byla smazána, takže vaše přihláška byla uzavřena.'],
  ];
  for (const [kind, title, en, cs] of plain) {
    const n = row({ kind, title, body: en, link_id: null });
    useStrings('en', strings.en);
    const e = notificationText(n, { jobTitle: 'Volejte 777 123 456' });
    assert.equal(e.body, en);
    assert.ok(!/employer can still accept/i.test(e.body));
    useStrings('cs', strings.cs);
    const c = notificationText(n, { jobTitle: 'Volejte 777 123 456' });
    assert.equal(c.body, cs, `${kind}/${title}`);
    assert.ok(!c.title.includes('Volejte') && !c.body.includes('Volejte'));
    assert.ok(!/ ti, kdo/.test(c.body));
  }
});
