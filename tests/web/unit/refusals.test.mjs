import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { errorMessage, CONTEXTS, HINTS } from '../../../website/js/core/refusals.js';
import { loadStrings, SITE } from './helpers.mjs';

const e = (o) => Object.assign(new Error(o.message || 'x'), o);

test('network, session and rate limits', () => {
  assert.deepEqual(errorMessage(e({ status: 0 }), 'message'), { key: 'error.network' });
  assert.deepEqual(errorMessage(e({ status: 0, code: 'offline_site' }), 'job'), { key: 'error.offlineSite' });
  assert.deepEqual(errorMessage(e({ status: 401 }), 'save'), { key: 'error.session' });
  assert.deepEqual(errorMessage(e({ status: 401, signedOut: true }), 'save'), { key: 'error.signInNeeded' });
  assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit' }), 'contact'), { key: 'refusal.contact_rate_limit' });
  assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit' }), 'message'), { key: 'refusal.rate_limit' });
});

test('many signed-out support requests at once: write by email instead (20261229000400)', () => {
  const busy = { status: 429, code: 'PT429', hint: 'support_busy', details: 'support' };
  assert.deepEqual(errorMessage(e(busy), 'support'), { key: 'refusal.support_busy' });
  assert.deepEqual(errorMessage(e({ ...busy, contact: ' pomoc@example.org ' }), 'support'),
    { key: 'refusal.support_busyContact', params: { contact: 'pomoc@example.org' } });
  // One sender's own limit keeps its sentence.
  assert.deepEqual(errorMessage(e({ ...busy, hint: 'rate_limit' }), 'support'), { key: 'refusal.support_rate_limit' });
});

test('the daily limit on applications has its own sentence', () => {
  const limited = e({ status: 429, code: 'PT429', hint: 'rate_limit', details: 'application',
                      message: "You're sending a lot in a short time. Wait a little and it will go through." });
  assert.deepEqual(errorMessage(limited, 'application'), { key: 'refusal.application_rate_limit' });
  // Any other 429 while applying, or on an employer's step, keeps the general sentence.
  assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit' }), 'application'), { key: 'refusal.rate_limit' });
  assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit', details: 'message' }), 'application'),
    { key: 'refusal.rate_limit' });
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  assert.equal(en['refusal.application_rate_limit'],
    "You've sent as many applications as one account can in 24 hours. Please try again later.");
  assert.equal(cs['refusal.application_rate_limit'],
    'Za 24 hodin jste poslali tolik přihlášek, kolik jeden účet může. Zkuste to prosím později.');
});

test('hints', () => {
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'minor_contact' }), 'conversation'), { key: 'refusal.minor_contact' });
  const withParams = ['job_schedule_unrealistic', 'job_pay_unrealistic'];
  for (const h of HINTS.filter((x) => !withParams.includes(x))) {
    assert.deepEqual(errorMessage(e({ status: 403, hint: h }), 'generic'), { key: `refusal.${h}` });
  }
  // The listing rules name their numbers (20261229000000_listing_quality.sql).
  assert.deepEqual(errorMessage(e({ status: 400, hint: 'job_schedule_unrealistic' }), 'job'),
    { key: 'refusal.job_schedule_unrealistic', params: { hours: 48 } });
  const pay = errorMessage(e({ status: 400, hint: 'job_pay_unrealistic' }), 'job');
  assert.equal(pay.key, 'refusal.job_pay_unrealistic');
  assert.ok(pay.params.min >= 135);
  assert.equal(pay.params.hourlyMax, 2000);
  assert.equal(pay.params.fixedMax, 200000);
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'id_fixed' }), 'job'), { key: 'error.generic' });
});

test('messages without a hint', () => {
  assert.deepEqual(errorMessage(e({ status: 403, message: 'this worker is under the job\'s minimum age of 18' }), 'application'),
    { key: 'refusal.under_min_age', params: { age: 18 } });
  assert.deepEqual(errorMessage(e({ status: 403, message: 'pay can\'t go down or change between hourly and fixed once someone is accepted' }), 'job'),
    { key: 'refusal.pay_locked' });
  assert.deepEqual(errorMessage(e({ status: 403, message: 'this job is no longer accepting applications' }), 'application'),
    { key: 'apply.closed' });
  assert.deepEqual(errorMessage(e({ status: 409, message: 'this id is already in use' }), 'post'), { key: 'error.generic' });
  // A deleted job's id (20261227000000_safety_highs.sql): the website never sends a job's id.
  assert.deepEqual(errorMessage(e({ status: 409, message: "this id is already in use: it was a deleted job's" }), 'job'),
    { key: 'error.generic' });
  assert.deepEqual(errorMessage(e({ status: 400, message: 'Invalid login credentials', code: 'invalid_credentials' }), 'auth'),
    { key: 'auth.err.badLogin' });
  assert.deepEqual(errorMessage(e({ status: 422, message: 'User already registered' }), 'auth'), { key: 'auth.err.exists' });
  assert.deepEqual(errorMessage(e({ status: 400, message: 'x', code: 'email_exists' }), 'auth'), { key: 'auth.err.exists' });
  assert.deepEqual(errorMessage(e({ status: 400, message: 'Email not confirmed' }), 'auth'), { key: 'auth.err.notConfirmed' });
  assert.deepEqual(errorMessage(e({ status: 422, message: 'Password should be at least 8 characters.' }), 'auth'),
    { key: 'auth.err.shortPassword' });
  assert.deepEqual(errorMessage(e({ status: 400, message: 'x', code: 'reauthentication_needed' }), 'account'),
    { key: 'auth.err.reauth' });
  assert.deepEqual(errorMessage(e({ status: 400, message: 'Invalid login credentials' }), 'post'), { key: 'error.post' },
    'auth wording only in the auth context');
});

test('the bot check and a reused password', () => {
  assert.deepEqual(errorMessage(e({ status: 400, code: 'captcha_failed', message: 'captcha protection: request disallowed (invalid-input-response)' }), 'auth'),
    { key: 'auth.err.captcha' });
  assert.deepEqual(errorMessage(e({ status: 422, code: 'same_password', message: 'New password should be different from the old password.' }), 'auth'),
    { key: 'auth.err.samePassword' });
  assert.deepEqual(errorMessage(e({ status: 422, code: 'same_password', message: 'New password should be different from the old password.' }), 'account'),
    { key: 'auth.err.samePassword' });
});

test('conflicts, sign-up failures and fallbacks', () => {
  assert.deepEqual(errorMessage(e({ status: 409 }), 'application'), { key: 'apply.already' });
  assert.deepEqual(errorMessage(e({ status: 409 }), 'review'), { key: 'review.already' });
  assert.deepEqual(errorMessage(e({ status: 409 }), 'report'), { key: 'report.already' });
  assert.deepEqual(errorMessage(e({ status: 500, message: 'Database error saving new user' }), 'auth'), { key: 'auth.err.createFailed' });
  assert.deepEqual(errorMessage(e({ status: 403, body: [] }), 'conversation'), { key: 'error.conversation' });
  assert.deepEqual(errorMessage(e({ status: 500 }), 'message'), { key: 'error.message' });
  assert.deepEqual(errorMessage(e({ status: 400 }), 'nonsense'), { key: 'error.generic' });
  assert.deepEqual(errorMessage(new TypeError('x')), { key: 'error.generic' });
  assert.deepEqual(errorMessage(null, 'job'), { key: 'error.job' });
});

test('verification and moderation hints, and refused files', () => {
  const VERIFY = ['not_employer', 'bad_ico', 'under_18', 'documents_missing', 'not_moderator', 'own_case', 'not_pending',
    'reason_needed', 'name_mismatch', 'documents_remain', 'no_documents'];
  for (const h of VERIFY) {
    assert.ok(HINTS.includes(h), h);
    assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: h }), 'verification'), { key: `refusal.${h}` });
  }
  // A file the browser refused before sending, and Storage's "too large" and "wrong type".
  assert.deepEqual(errorMessage(e({ status: 400, code: 'bad_file' }), 'verification'), { key: 'verify.err.file' });
  assert.deepEqual(errorMessage(e({ status: 413, code: 'EntityTooLarge' }), 'verification'), { key: 'verify.err.file' });
  assert.deepEqual(errorMessage(e({ status: 415, code: 'InvalidMimeType' }), 'verification'), { key: 'verify.err.file' });
  // An upload the storage policies refused (folder locked, three files, ten a day).
  assert.deepEqual(errorMessage(e({ status: 403, code: 'AccessDenied' }), 'verification'), { key: 'verify.err.upload' });
  // A moderator's own upload during the 15 minutes after a look says why.
  assert.deepEqual(errorMessage(e({ status: 403, code: 'AccessDenied',
                                    message: "moderator_block: moderators can't upload their own ID files for 15 minutes" }),
                                'verification'), { key: 'verify.err.moderatorBlock' });
  // A suspended account's upload, also through a link made before the suspension.
  assert.deepEqual(errorMessage(e({ status: 403, code: 'AccessDenied',
                                    message: "suspended: this account is suspended, so it can't upload ID files for now" }),
                                'verification'), { key: 'refusal.suspended' });
  // A moderator approving a suspended account's verification.
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'account_suspended' }), 'moderation'),
    { key: 'refusal.account_suspended' });
  assert.deepEqual(errorMessage(e({ status: 403, code: 'AccessDenied', message: 'rate_limit: that\'s 10 uploads today' }),
                                'verification'), { key: 'verify.err.upload' });
  assert.deepEqual(errorMessage(e({ status: 0 }), 'verification'), { key: 'error.network' });
  const en = loadStrings('en');
  assert.equal(en['refusal.bad_ico'], "That IČO isn't valid. It has 8 digits; check it in the business register.");
  assert.equal(en['refusal.documents_missing'], 'Upload a photo of your ID and a selfie holding it first.');
  assert.equal(en['refusal.reason_needed_person'],
    'Confirm the person is 18 or over and enter their legal name as checked.');
  assert.equal(en['verify.err.file'], 'Use a JPEG, PNG or PDF file up to 8 MB.');
  // The form's own IČO check says the same as the server.
  assert.equal(en['verify.err.ico'], en['refusal.bad_ico']);
  assert.equal(en['verify.err.website'], 'Enter the full address, starting with https://');
});

test('every key it can give has text in both languages', () => {
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  const src = readFileSync(join(SITE, 'js/core/refusals.js'), 'utf8');
  const keys = new Set([...src.matchAll(/'((?:refusal|error|auth|apply|review|report|verify)\.[\w.]+)'/g)].map((m) => m[1]));
  for (const h of HINTS) keys.add(`refusal.${h}`);
  for (const c of CONTEXTS) keys.add(`error.${c}`);
  assert.ok(keys.size > 30, `${keys.size} keys`);
  for (const k of keys) {
    assert.ok(k in en, `en: ${k}`);
    assert.ok(k in cs, `cs: ${k}`);
  }
});

test('schedule refusals', () => {
  assert.equal(errorMessage({ status: 403, hint: 'youth_hours' }, 'job').key, 'refusal.youth_hours');
  assert.equal(errorMessage({ status: 403, hint: 'youth_hours_started' }, 'job').key, 'refusal.youth_hours_started');
  assert.equal(errorMessage({ status: 400, hint: 'bad_schedule' }, 'job').key, 'refusal.bad_schedule');
});

test('an ended job points at its dates, in the server\'s words', () => {
  assert.equal(errorMessage({ status: 403, hint: 'job_ended' }, 'job').key, 'refusal.job_ended');
  assert.equal(loadStrings('en')['refusal.job_ended'],
    "This job's last day has passed. Change the dates before you open it again.");
  assert.equal(loadStrings('cs')['refusal.job_ended'],
    'Poslední den této nabídky už uplynul. Než ji znovu otevřete, změňte termín.');
});

test("a limited account: a comment says so, and a review comment that can't go", () => {
  // 20261227000000_safety_highs.sql
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'restricted' }), 'comment'),
    { key: 'refusal.restricted_comment' });
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'restricted' }), 'message'),
    { key: 'refusal.restricted' });
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'comment_refused' }), 'review'),
    { key: 'refusal.comment_refused' });
  for (const lang of ['en', 'cs']) {
    const s = loadStrings(lang);
    for (const k of ['refusal.restricted_comment', 'refusal.comment_refused']) assert.ok(s[k], `${lang} ${k}`);
  }
});

test("a limited account's new name is refused in its own words", () => {
  // 20261227000000_safety_highs.sql: private.private_details_name_lock
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'name_locked' }), 'profile'),
    { key: 'refusal.name_locked' });
  for (const lang of ['en', 'cs']) assert.ok(loadStrings(lang)['refusal.name_locked'], `${lang} refusal.name_locked`);
});

test("a limited employer's job text is refused in its own words", () => {
  // 20261227000000_safety_highs.sql: private.jobs_text_lock
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'job_text_locked' }), 'job'),
    { key: 'refusal.job_text_locked' });
  for (const lang of ['en', 'cs']) assert.ok(loadStrings(lang)['refusal.job_text_locked'], `${lang} refusal.job_text_locked`);
  // The pay and the dates are locked too (a pay of 777123456 reads as a phone
  // number on the job's page); closing, a higher minimum age and deleting go.
  const en = loadStrings('en')['refusal.job_text_locked'], cs = loadStrings('cs')['refusal.job_text_locked'];
  assert.ok(en.includes('its text, pay, dates') && en.includes('raise its minimum age') && !en.includes('change its pay'), en);
  assert.ok(cs.includes('odměnu, termíny') && cs.includes('minimální věk') && !cs.includes('změnit její odměnu'), cs);
});

test('a suspended account: the sentence names the contact address when the request found one', () => {
  assert.deepEqual(errorMessage(e({ status: 403, code: '42501', hint: 'suspended', contact: 'pomoc@example.org' }), 'message'),
    { key: 'refusal.suspendedContact', params: { contact: 'pomoc@example.org' } });
  // Without one (the owner hasn't set it, or it couldn't be read): the private support page.
  for (const contact of [null, undefined, '', '  ']) {
    assert.deepEqual(errorMessage(e({ status: 403, hint: 'suspended', contact }), 'post'), { key: 'refusal.suspended' });
  }
  // Every context: a job, a review, a profile edit…
  for (const c of CONTEXTS) assert.equal(errorMessage(e({ status: 403, hint: 'suspended' }), c).key, 'refusal.suspended');
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  for (const k of ['refusal.suspended', 'refusal.suspendedContact', 'auth.err.suspended', 'auth.err.suspendedContact']) {
    assert.match(en[k], /^Your account is suspended/, k);
    assert.match(cs[k], /^Váš účet je pozastavený/, k);
  }
  assert.match(en['refusal.suspendedContact'], /write to \{contact\}\.$/);
  assert.match(cs['refusal.suspendedContact'], /napište na \{contact\}\.$/);
});

test('a suspended account signing in (user_banned) is told so, with the contact address', () => {
  const banned = { status: 400, code: 'user_banned', message: 'User is banned' };
  assert.deepEqual(errorMessage(e({ ...banned, contact: 'pomoc@example.org' }), 'auth'),
    { key: 'auth.err.suspendedContact', params: { contact: 'pomoc@example.org' } });
  assert.deepEqual(errorMessage(e({ ...banned, contact: null }), 'auth'), { key: 'auth.err.suspended' });
  assert.deepEqual(errorMessage(e({ status: 400, message: 'User is banned' }), 'account'), { key: 'auth.err.suspended' });
  // Not a wrong password.
  assert.notEqual(errorMessage(e(banned), 'auth').key, 'auth.err.badLogin');
});

test('the suspension refusals of the Users tab have their own sentences', () => {
  for (const h of ['reason_required', 'bad_until', 'already_suspended', 'is_moderator', 'admin_suspension']) {
    assert.deepEqual(errorMessage(e({ status: 400, hint: h }), 'moderation'), { key: `refusal.${h}` });
  }
  assert.equal(loadStrings('en')['refusal.bad_until'], 'Pick an end in the future, at most 10 years away, or none.');
});

test('an unknown hint still gives the fallback sentence for where it happened', () => {
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'something_new' }), 'message'), { key: 'error.message' });
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'something_new' }), 'moderation'), { key: 'error.moderation' });
});

test('the hints of profile privacy, teen chats, unavailable accounts, drafts, re-applying and locked profiles', () => {
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  for (const h of ['minor_private', 'teen_reply_needed', 'unavailable', 'no_back_to_draft', 'reopen_limit', 'profile_text_locked']) {
    assert.ok(HINTS.includes(h), h);
    for (const c of CONTEXTS) assert.deepEqual(errorMessage(e({ status: 403, hint: h }), c), { key: `refusal.${h}` }, `${h} in ${c}`);
    assert.ok(en[`refusal.${h}`] && cs[`refusal.${h}`], h);
  }
  // A new chat refused for an account that isn't there, when starting it or from a profile.
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'unavailable' }), 'conversation'), { key: 'refusal.unavailable' });
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'unavailable' }), 'contact'), { key: 'refusal.unavailable' });
  assert.deepEqual(errorMessage(e({ status: 403, hint: 'profile_text_locked' }), 'profile'), { key: 'refusal.profile_text_locked' });
  assert.equal(en['refusal.reopen_limit'], "You've applied again to this job twice already, so you can't apply again.");
});

test('the daily limit on chats between young people has its own sentence, wherever it is hit', () => {
  for (const c of CONTEXTS) {
    assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit', details: 'minor_chat' }), c),
      { key: 'refusal.minor_chat_rate_limit' }, c);
  }
  // Other limits keep their sentences.
  assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit', details: 'conversation' }), 'contact'),
    { key: 'refusal.contact_rate_limit' });
  assert.deepEqual(errorMessage(e({ status: 429, hint: 'rate_limit', details: 'application' }), 'application'),
    { key: 'refusal.application_rate_limit' });
  assert.equal(loadStrings('en')['refusal.minor_chat_rate_limit'],
    "You've started as many new chats with other young people as you can today. Try again tomorrow.");
});

test('an unknown hint gives the fallback of where it happened', () => {
  for (const c of CONTEXTS) {
    assert.deepEqual(errorMessage(e({ status: 403, hint: 'something_new_from_the_server' }), c), { key: `error.${c}` }, c);
  }
});
