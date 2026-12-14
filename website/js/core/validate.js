// Form checks. Each returns null when the value is fine, else {key, params?} for t().
// They only give earlier, friendlier feedback: the server enforces every rule.
// Lengths count characters (code points), as the server's char_length does.
//
// Nothing here touches document or window at import time (node --test imports it).
import { CATEGORIES, LOCATIONS, DURATION_KINDS, EXPERIENCE_LEVELS, pragueYear } from './format.js';
import { normalizeSchedule, scheduleProblems, pragueToday } from './schedule.js';
import { ADULT_WEEK_HOURS, FIXED_MAX, HOURLY_MAX, descriptionProblem, payProblem, scheduleProblem, titleProblem }
  from './listingQuality.js';

const len = (s) => [...String(s ?? '')].length;
const str = (s) => String(s ?? '');
const err = (key, params) => (params ? { key, params } : { key });
const tooLong = (s, max, key) => (len(s) > max ? err(key, { count: len(s) - max }) : null);

export function fullName(s) {
  const v = str(s).trim();
  if (len(v) < 2) return err('form.err.nameRequired');
  return tooLong(v, 80, 'form.err.nameLong');
}

export function email(s) {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(str(s).trim()) ? null : err('form.err.email');
}

export function newPassword(s) {
  return len(s) >= 8 ? null : err('form.err.passwordShort');
}

export function signInPassword(s) {
  return len(s) >= 4 ? null : err('form.err.passwordRequired');
}

/**
 * Workers must give a year and count as 15 or over (year-only, Prague year); employers
 * must give one and count as 18 or over (20261224100000_minor_privacy.sql).
 */
export function birthYear(s, role, now = new Date()) {
  const v = str(s).trim();
  // Each role's message gives an example year that role may enter.
  const bad = err(role === 'employer' ? 'refusal.bad_year' : 'auth.err.birthYear');
  if (!v) return role === 'worker' || role === 'employer' ? bad : null;
  const year = pragueYear(now);
  if (!/^\d{4}$/.test(v) || Number(v) < year - 100 || Number(v) > year) return bad;
  if (role === 'worker' && year - Number(v) - 1 < 15) return err('auth.err.tooYoung');
  if (role === 'employer' && year - Number(v) - 1 < 18) return err('auth.err.employerTooYoung');
  return null;
}

const SPACES = /[\s\u00a0\u202f]/g;
const MAX_PAY = 999999;

/** "1 500" -> 1500 (digit groups as typed, also with no-break spaces); anything but whole crowns -> undefined. */
export function wholeCrowns(s) {
  const v = str(s).replace(SPACES, '');
  return /^\d{1,9}$/.test(v) ? Number(v) : undefined;
}

const TEXT_KEYS = {
  job_title_short: ['title', 'post_job.err.titleShort'],
  job_description_short: ['description', 'post_job.err.descriptionShort'],
  job_description_repetitive: ['description', 'post_job.err.descriptionRepetitive'],
};

/**
 * The listing rules (core/listingQuality.js, the server's listing_check) for a
 * job that opens or an edit of an open or closed one: only what changed is
 * checked, as on the server, so an older job saves as it is.
 */
function listingFields(f, today, stored, set) {
  const all = !stored || stored.status === 'draft';
  const when = normalizeSchedule(f);
  const was = stored ? normalizeSchedule(stored) : null;
  const textChanged = all || str(f.title) !== str(stored.title) || str(f.description) !== str(stored.description);
  const whenChanged = all || JSON.stringify(when) !== JSON.stringify(was)
    || (when.schedule_kind === 'flexible' && str(f.duration) !== str(stored.duration));
  const pay = wholeCrowns(f.payment);
  const payChanged = all || whenChanged || f.payment_type !== stored.payment_type
    || (pay !== Number(stored.payment) && pay !== Math.round(Number(stored.payment)));
  if (textChanged) {
    // Both fields are marked at once; the server names the first.
    for (const hint of [titleProblem(f.title), descriptionProblem(f.title, f.description)]) {
      if (hint) set(TEXT_KEYS[hint][0], err(TEXT_KEYS[hint][1]));
    }
  }
  if (whenChanged) {
    const problem = scheduleProblem({ ...when, duration: f.duration, min_age: f.min_age });
    if (problem === 'job_schedule_unrealistic') set('end_time', err('post_job.err.weekHours', { hours: ADULT_WEEK_HOURS }));
    else if (problem && !when.schedule_kind) set('schedule_kind', err('post_job.err.when'));
    else if (problem && when.schedule_kind === 'flexible') set('duration', err('post_job.err.flexibleDetails'));
    else if (problem && (!when.start_time || !when.end_time)) set(when.start_time ? 'end_time' : 'start_time', err('post_job.err.whenTimes'));
    else if (problem) set('schedule_kind', err('post_job.err.when'));
  }
  if (payChanged && pay !== undefined && pay > 0) {
    const p = payProblem({ ...when, duration: f.duration, payment_type: f.payment_type, payment: pay }, today);
    if (p && p.reason === 'min') {
      set('payment', err('post_job.err.payMin', { min: Math.ceil(p.wage.czk) }));
    } else if (p && p.reason === 'hourlyMax') set('payment', err('post_job.err.payHighHourly', { max: HOURLY_MAX }));
    else if (p && p.reason === 'fixedMin') {
      set('payment', err('post_job.err.payFixedMin', { min: p.min, hours: Math.round(p.hours * 100) / 100 }));
    } else if (p && p.reason === 'fixedMinRun') {
      set('payment', err('post_job.err.payFixedMinRun', { min: p.min, hours: Math.round(p.hours * 100) / 100,
                                                          shifts: p.shifts }));
    } else if (p && p.reason === 'fixedMinHours') {
      set('payment', err('post_job.err.payFixedMinHours', { min: p.min, hours: Math.round(p.hours * 100) / 100 }));
    } else if (p) set('payment', err('post_job.err.payHighFixed', { max: FIXED_MAX }));
  }
}

/**
 * The post-a-job form (ui-reference §4) -> {field: {key, params?}}; empty when all is fine.
 * The schedule is checked as it is sent (normalised) against Prague's `today`. A
 * new job needs a kind; an older job without one can be saved as it is.
 * `stored` is the job as saved: its dates may have passed while they stay the same.
 * `listing`: the job opens or stays open or closed, so the listing rules
 * (listingFields) apply too; a draft saves without them.
 */
export function jobFields(f, today = pragueToday(), { isNew = false, stored = null, listing = false } = {}) {
  const out = {};
  const set = (field, e) => { if (e) out[field] = e; };
  const title = str(f.title).trim();
  set('title', !title ? err('post_job.err.title') : tooLong(title, 120, 'post_job.err.titleLong'));
  const desc = str(f.description).trim();
  set('description', !desc ? err('post_job.err.description') : tooLong(desc, 5000, 'post_job.err.descriptionLong'));
  set('category', CATEGORIES.includes(f.category) ? null : err('post_job.err.category'));
  set('location', LOCATIONS.includes(f.location) ? null : err('post_job.err.location'));
  set('payment_type', ['hourly', 'fixed'].includes(f.payment_type) ? null : err('post_job.err.paymentType'));
  const pay = wholeCrowns(f.payment);
  const typed = str(f.payment).replace(SPACES, '');
  if (pay === undefined) set('payment', /^\d+[.,]\d+$/.test(typed) ? err('post_job.err.paymentWhole') : err('post_job.err.payment'));
  else if (pay <= 0) set('payment', err('post_job.err.payment'));
  else if (pay > MAX_PAY) set('payment', err('post_job.err.paymentHigh'));
  set('duration_kind', DURATION_KINDS.includes(f.duration_kind) ? null : err('post_job.err.durationKind'));
  const schedule = str(f.duration).trim();
  set('duration', !schedule ? err('post_job.err.schedule') : tooLong(schedule, 100, 'post_job.err.scheduleLong'));
  set('skills', tooLong(str(f.skills), 1000, 'post_job.err.skillsLong'));
  set('experience_level', EXPERIENCE_LEVELS.includes(f.experience_level) ? null : err('post_job.err.experience'));
  // The form offers 15, 16 and 18; a job saved earlier at another age the server
  // allows (15 to 21) keeps it.
  const age = Number(f.min_age);
  set('min_age', Number.isInteger(age) && age >= 15 && age <= 21 ? null : err('post_job.err.minAge'));
  const when = normalizeSchedule(f);
  if (isNew && !when.schedule_kind) set('schedule_kind', err('post_job.err.when'));
  const problems = scheduleProblems(when, today, stored ? normalizeSchedule(stored) : null);
  for (const [field, key] of Object.entries(problems)) set(field, err(key));
  // A field already marked keeps its first problem.
  if (listing) listingFields(f, today, stored, (field, e) => { if (!out[field]) set(field, e); });
  return out;
}

export function coverMessage(s) {
  return tooLong(s, 2000, 'apply.err.long');
}

export function messageBody(s) {
  if (!str(s).trim()) return err('msg.err.empty');
  return tooLong(s, 4000, 'msg.err.long');
}

export function postBody(s) {
  if (!str(s).trim()) return err('feed.err.postEmpty');
  return tooLong(s, 1000, 'feed.err.postLong');
}

export function commentBody(s) {
  if (!str(s).trim()) return err('feed.err.commentEmpty');
  return tooLong(s, 500, 'feed.err.commentLong');
}

export function reviewComment(s) {
  return tooLong(s, 1000, 'review.err.long');
}

/** Hours worked: more than 0, up to 1000, at most 2 decimals ("3.5" or "3,5"). */
export function hours(s) {
  const v = str(s).trim();
  const ok = /^\d{1,4}([.,]\d{1,2})?$/.test(v) && Number(v.replace(',', '.')) > 0
    && Number(v.replace(',', '.')) <= 1000;
  return ok ? null : err('applicants.err.hours');
}

/** Czech company number: 8 digits, the last one a mod-11 check digit. */
export function ico(s) {
  const v = str(s).replace(/\s+/g, '');
  if (!/^\d{8}$/.test(v)) return err('verify.err.ico');
  const d = [...v].map(Number);
  const sum = d.slice(0, 7).reduce((acc, x, i) => acc + x * (8 - i), 0);
  const r = sum % 11;
  const c = r === 0 ? 1 : r === 1 ? 0 : 11 - r;
  return c === d[7] ? null : err('verify.err.ico');
}

/** The company name on a verification request: 1 to 200 characters. */
export function companyName(s) {
  const v = str(s).trim();
  if (!v) return err('verify.err.companyName');
  return tooLong(v, 200, 'verify.err.companyNameLong');
}

/** The optional business email on a verification request. */
export function businessEmail(s) {
  const v = str(s).trim();
  if (!v) return null;
  if (len(v) > 254) return err('form.err.email');
  return email(v);
}

/** Free mailboxes, as the server's private.free_mail_domain (20261229000400_listing_support_checks.sql):
 *  an address there says nothing about a company. */
export const FREE_MAIL_DOMAINS = [
  'gmail.com', 'googlemail.com', 'seznam.cz', 'email.cz', 'post.cz', 'spoluzaci.cz', 'centrum.cz', 'atlas.cz',
  'volny.cz', 'tiscali.cz', 'quick.cz', 'outlook.com', 'outlook.cz', 'hotmail.com', 'live.com', 'msn.com',
  'yahoo.com', 'icloud.com', 'me.com', 'proton.me', 'protonmail.com', 'gmx.com', 'gmx.net', 'aol.com',
  'zoho.com', 'mail.com', 'yandex.com',
];

/** Whether the address is on a free mailbox (a moderator then asks for a data-box message instead). */
export function freeMailDomain(s) {
  const v = str(s).trim().toLowerCase();
  const at = v.indexOf('@');
  return at >= 0 && FREE_MAIL_DOMAINS.includes(v.slice(at + 1).split('@')[0]);
}

/** The optional company website: the full address, http:// or https://, as the server checks it. */
export function website(s) {
  const v = str(s).trim();
  if (!v) return null;
  return /^https?:\/\/\S+$/i.test(v) && len(v) <= 200 ? null : err('verify.err.website');
}

export function phone(s) {
  return /^[+0-9 ()-]{0,20}$/.test(str(s).trim()) ? null : err('profile.err.phone');
}

/** Profile skills, comma-separated: at most 15 (duplicates count once), each up to 40 characters. */
export function skillsList(s) {
  const seen = new Set();
  const items = [];
  for (const raw of str(s).split(',')) {
    const v = raw.trim();
    if (v && !seen.has(v.toLowerCase())) { seen.add(v.toLowerCase()); items.push(v); }
  }
  if (items.length > 15) return err('profile.err.skillsCount');
  if (items.some((v) => len(v) > 40)) return err('profile.err.skillLong');
  return null;
}
