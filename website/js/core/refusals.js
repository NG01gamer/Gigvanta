// Turns a failed request into a sentence people can read: errorMessage(err, ctx) -> {key, params?}.
// It never shows raw JSON or a code. The rules below run in order; the English
// wording is the app's (docs/web/server-reference.md §5, docs/web/ui-reference.md §7).
//
// Nothing here touches document or window at import time (node --test imports it).
import { ADULT_WEEK_HOURS, FIXED_MAX, HOURLY_MAX, minWageOn } from './listingQuality.js';
import { pragueToday } from './schedule.js';

/** Where the request came from; each has its own fallback sentence error.<ctx>. */
export const CONTEXTS = ['message', 'conversation', 'contact', 'job', 'post', 'comment', 'review', 'application',
  'save', 'search', 'report', 'profile', 'account', 'auth', 'verification', 'moderation', 'marketing', 'support', 'generic'];

/** Server hints with their own sentence refusal.<hint>, also those of verification, moderation and admins. */
export const HINTS = ['minor_contact', 'minor_reply_needed', 'restricted', 'job_hidden', 'job_hidden_locked',
  'repost', 'blocked', 'not_employer', 'bad_ico', 'under_18', 'documents_missing', 'not_moderator', 'own_case',
  'not_pending', 'reason_needed', 'name_mismatch', 'documents_remain', 'no_documents', 'youth_hours', 'youth_hours_started', 'bad_schedule',
  'job_ended', 'too_many_searches', 'not_admin', 'work_under_way', 'not_found', 'is_admin', 'moderator_minor', 'moderator_year_missing',
  'query_short',
  'reason_long', 'draft_job', 'adult_unconfirmed', 'birth_year_set', 'employer_under_18', 'bad_year',
  'verification_closed', 'before_start', 'not_confirmed', 'reason_refused', 'comment_refused', 'name_locked',
  'job_text_locked',
  // The listing rules (20261229000000_listing_quality.sql).
  'job_title_short', 'job_description_short', 'job_description_repetitive', 'job_schedule_incomplete',
  'job_schedule_unrealistic', 'job_pay_unrealistic',
  // Help and support (20261229000200_support.sql).
  'support_topic', 'support_message_short', 'support_message_long', 'support_email', 'support_bot_check',
  'support_reply_empty', 'support_no_account', 'support_conflict', 'support_reply_limit',
  // A request marked done; one reply per moderator to someone under 18 (20261229000200_support.sql).
  'support_done', 'support_reply_once',
  // A suspended sender can't read a reply; a possible minor's safety request isn't closed
  // unanswered (20261229000200_support.sql).
  'sender_suspended', 'support_unanswered',
  // A listing changed while the moderator read it; a company's link and registered name
  // (20261229000400_listing_support_checks.sql).
  'listing_changed', 'company_link_needed', 'company_email_not_business', 'registered_name_needed',
  // Hiring on a job waiting for review (20261229000500_review_hold_fixes.sql); at most 3 waiting
  // at once before an employer is trusted (20261229000600_review_followups.sql).
  'job_under_review', 'listing_pending_limit',
  // Suspended accounts and the admins' Users tab (rpc/admin_suspend_account).
  'suspended', 'reason_required', 'bad_until', 'already_suspended', 'is_moderator', 'admin_suspension',
  'account_suspended',
  // The admins' Marketing page (rpc/marketing_*).
  'ad_not_pending', 'ad_not_approved', 'ad_not_withdrawable', 'review_first', 'bad_platform', 'bad_time', 'note_long',
  'paid_ads_off', 'emergency_stopped', 'stop_separate', 'bad_concepts', 'bad_variants', 'bad_formats', 'bad_languages',
  'bad_ai_budget', 'campaign_name', 'campaign_objective', 'campaign_audience', 'campaign_languages', 'campaign_platforms',
  'campaign_status', 'campaign_utm', 'campaign_dates', 'campaign_notes', 'utm_taken', 'utm_locked', 'bad_handle',
  // Profiles under 18 stay private, teens' first messages wait for a reply, a chat
  // can't start with an account that isn't there, a published job stays published,
  // re-applying has a limit, and a reported profile's text is locked.
  'minor_private', 'teen_reply_needed', 'unavailable', 'no_back_to_draft', 'reopen_limit', 'profile_text_locked'];

const CONFLICT = { application: 'apply.already', review: 'review.already', report: 'report.already' };

/**
 * A suspended account (hint `suspended` on a write, `user_banned` at sign-in): the
 * sentence with the contact address the request found (api/http.js suspensionContact),
 * or the one that points to the website's contact details.
 */
function suspended(key, contact) {
  const c = typeof contact === 'string' ? contact.trim() : '';
  return c ? { key: `${key}Contact`, params: { contact: c } } : { key };
}

const AUTH_PATTERNS = [
  [/Invalid login|invalid_credentials/i, 'auth.err.badLogin'],
  [/already (been )?registered|email_exists|user_already_exists/i, 'auth.err.exists'],
  [/Email not confirmed|email_not_confirmed/i, 'auth.err.notConfirmed'],
  [/captcha/i, 'auth.err.captcha'],
  [/same_password|should be different/i, 'auth.err.samePassword'],
  [/Password should be|weak_password/i, 'auth.err.shortPassword'],
  [/reauthentication_needed/i, 'auth.err.reauth'],
];

export function errorMessage(err, ctx = 'generic') {
  const c = CONTEXTS.includes(ctx) ? ctx : 'generic';
  const e = err || {};
  const status = typeof e.status === 'number' ? e.status : null;
  const text = `${typeof e.message === 'string' ? e.message : ''} ${e.code || ''}`;

  if (e.code === 'offline_site') return { key: 'error.offlineSite' };
  // 1-3: the connection, the session, the rate limits
  if (status === 0) return { key: 'error.network' };
  if (status === 401) return { key: e.signedOut ? 'error.signInNeeded' : 'error.session' };
  if (status === 429) {
    // New chats between young people have a daily limit of their own, wherever it was hit.
    if (e.details === 'minor_chat') return { key: 'refusal.minor_chat_rate_limit' };
    if (c === 'contact') return { key: 'refusal.contact_rate_limit' };
    // Many signed-out requests at once (20261229000400_listing_support_checks.sql): write by email instead.
    if (e.hint === 'support_busy') return suspended('refusal.support_busy', e.contact);
    // Staff replies to one request have a limit of their own (20261229000200_support.sql).
    if (e.hint === 'support_reply_limit') return { key: 'refusal.support_reply_limit' };
    // The server names the limit it hit; applications have a daily one.
    if (e.details === 'support') return { key: 'refusal.support_rate_limit' };
    return { key: e.details === 'application' ? 'refusal.application_rate_limit' : 'refusal.rate_limit' };
  }
  // 4: server hints. A limited account's comment on the post of someone under 18
  // (20261227000000_safety_highs.sql) says so, not "can't message".
  if (e.hint === 'restricted' && c === 'comment') return { key: 'refusal.restricted_comment' };
  if (e.hint === 'suspended') return suspended('refusal.suspended', e.contact);
  if (e.hint === 'job_schedule_unrealistic') return { key: 'refusal.job_schedule_unrealistic', params: { hours: ADULT_WEEK_HOURS } };
  if (e.hint === 'job_pay_unrealistic') {
    const wage = minWageOn(pragueToday());
    return { key: 'refusal.job_pay_unrealistic',
             params: { min: wage ? Math.ceil(wage.czk) : 0, hourlyMax: HOURLY_MAX, fixedMax: FIXED_MAX } };
  }
  if (HINTS.includes(e.hint)) return { key: `refusal.${e.hint}` };
  // A file refused for its type or size, here (bad_file) or by Storage (413, 415).
  if (e.code === 'bad_file' || (c === 'verification' && (status === 413 || status === 415))) return { key: 'verify.err.file' };
  // An upload the server refused: the folder is waiting for a moderator, the slot
  // or the folder is full, or ten were uploaded today. A moderator who just
  // looked at someone's ID files is told why their own upload waits.
  if (c === 'verification' && status === 403 && e.code === 'AccessDenied') {
    // A suspended account's upload (20261227100100_suspension.sql) says it is suspended.
    if (/^suspended\b/.test(e.message || '')) return suspended('refusal.suspended', e.contact);
    return { key: /^moderator_block\b/.test(e.message || '') ? 'verify.err.moderatorBlock' : 'verify.err.upload' };
  }
  if (e.hint === 'id_fixed') return { key: 'error.generic' };
  // 5: refusals recognised by their message
  const age = /minimum age of (\d+)/.exec(text);
  if (age) return { key: 'refusal.under_min_age', params: { age: Number(age[1]) } };
  if (/pay can't go down/.test(text)) return { key: 'refusal.pay_locked' };
  if (/no longer accepting applications/.test(text)) return { key: 'apply.closed' };
  if (/already in use/.test(text)) return { key: 'error.generic' };
  if (c === 'auth' || c === 'account') {
    if (/user_banned|User is banned/i.test(text)) return suspended('auth.err.suspended', e.contact);
    for (const [re, key] of AUTH_PATTERNS) if (re.test(text)) return { key };
  }
  // 6: duplicates
  if (status === 409 && CONFLICT[c]) return { key: CONFLICT[c] };
  // 7: sign-up refused by the database ("Database error saving new user")
  if (status !== null && status >= 500 && c === 'auth') return { key: 'auth.err.createFailed' };
  // 8: the fallback for where it happened
  return { key: `error.${c}` };
}
