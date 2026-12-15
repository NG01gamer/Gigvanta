// Listing quality: what makes a job worth publishing, as the server checks it
// (supabase/migrations/20261229000000_listing_quality.sql). A job that opens,
// and an edit of an open or closed job's text, schedule or pay, needs
//   a title of at least 8 characters and 2 words,
//   a description of at least 120 characters and 20 words that doesn't just
//   repeat itself or the title,
//   a complete schedule (times for a day, a run of dates or every week; the
//   details of a flexible one), at most 48
//   hours in any 7 days for adults (for a flexible job, the hours its details
//   start with: 20261229000600_review_followups.sql),
//   hourly pay of at least the Czech minimum wage on the job's last known day
//   (the newest known rate for a job without an end) and at most 2,000 Kč;
//   fixed pay at most 200,000 Kč and, for a job with times, at least the
//   minimum wage for one shift (for a run of dates, every shift of the run:
//   20261229000600_review_followups.sql); for a flexible job, at least the
//   newest rate for the hours its schedule details start with, else for one
//   hour (20261229000500_review_hold_fixes.sql).
// Characters are counted as a reader sees them (invisible ones left out, a run
// of white space as one space), and only words of 2 letters or more count
// toward the minimums (20261229000400_listing_support_checks.sql). A
// description's 120 characters are letters, digits and single spaces only
// (20261229000600_review_followups.sql).
// The cases in supabase/tests/fixtures/listing_quality_cases.json hold for
// this file, the server and the desktop app (src/utils/ListingQuality.cpp).
//
// Nothing here touches document or window at import time (node --test imports it).

import { weekMinutes, shiftMinutes, daysBetween, addDays, isoWeekday } from './schedule.js';

/** The minimum hourly wage by the day it came into force (MPSV: 356/2025 Sb., 171/2026 Sb.). */
export const MIN_HOURLY_WAGE = [
  { from: '2026-01-01', czk: 134.4 },
  { from: '2027-01-01', czk: 148.3 },
];
export const HOURLY_MAX = 2000;
export const FIXED_MAX = 200000;
export const ADULT_WEEK_HOURS = 48;
export const TITLE_MIN_CHARS = 8;
export const TITLE_MIN_WORDS = 2;
export const DESCRIPTION_MIN_CHARS = 120;
export const DESCRIPTION_MIN_WORDS = 20;

const LETTER = /\p{L}/u;
const TOKEN = /[\p{L}0-9]+/gu;

/** Lower case with the accents taken off, as the server's private.fold. */
export function fold(s) {
  return String(s ?? '').normalize('NFKD').toLowerCase().replace(/[̀-ͯ]/g, '');
}

/** The runs of letters and digits, folded, in order (invisible characters left out before and after folding). */
export function tokens(s) {
  return visible(fold(visible(s))).match(TOKEN) || [];
}

/** The tokens with a letter in them: the words. */
export function words(s) {
  return tokens(s).filter((t) => LETTER.test(t));
}

/** The words that count toward the minimums: those with 2 letters or more. */
export function countedWords(s) {
  return words(s).filter((t) => (t.match(/\p{L}/gu) || []).length >= 2);
}

// Unicode's Default_Ignorable code points, the Hangul fillers and the blank Braille pattern, as the
// server's private.listing_visible (20261229000500_review_hold_fixes.sql).
const INVISIBLE = /[\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u202A-\u202E\u2060-\u206F\u2800\u3164\uFE00-\uFE0F\uFEFF\uFFA0\uFFF0-\uFFF8\u{1BCA0}-\u{1BCA3}\u{1D173}-\u{1D17A}\u{E0000}-\u{E0FFF}]/gu;

/** The text without the characters nobody sees. */
export function visible(s) {
  return String(s ?? '').replace(INVISIBLE, '');
}

/** Characters (not UTF-16 units) as a reader sees them: invisible ones left out, each run of white space one space, none around. */
export function chars(s) {
  return [...visible(s).replace(/\s+/gu, ' ').trim()].length;
}

/**
 * The letters and digits of the text (NFC: a letter with its accents is one), each run of white
 * space one space, none around: punctuation, symbols, emoji and combining marks left out, as the
 * server's private.listing_text_chars.
 */
export function textChars(s) {
  return [...visible(s).normalize('NFC').replace(/[^\p{L}\p{N}\s]/gu, '').replace(/\s+/gu, ' ').trim()].length;
}

/** 'job_title_short' | 'job_description_short' | 'job_description_repetitive' | null: the server's first problem. */
export function textProblem(title, description) {
  return titleProblem(title) || descriptionProblem(title, description);
}

/** 'job_title_short' | null. */
export function titleProblem(title) {
  const short = chars(title) < TITLE_MIN_CHARS || countedWords(title).length < TITLE_MIN_WORDS;
  return short ? 'job_title_short' : null;
}

/** 'job_description_short' | 'job_description_repetitive' | null (the title counts for the repetition). */
export function descriptionProblem(title, description) {
  const titleTokens = tokens(title);
  const all = tokens(description);
  const list = all.filter((t) => LETTER.test(t));
  const counted = list.filter((t) => (t.match(/\p{L}/gu) || []).length >= 2).length;
  if (textChars(description) < DESCRIPTION_MIN_CHARS || counted < DESCRIPTION_MIN_WORDS) return 'job_description_short';
  const distinct = new Set(list).size;
  if (distinct < 10 || distinct * 4 < list.length) return 'job_description_repetitive';
  const joined = [...all.join('')];
  const counts = new Map();
  for (const c of joined) counts.set(c, (counts.get(c) || 0) + 1);
  const most = Math.max(0, ...counts.values());
  if (most * 10 > joined.length * 3 || /(\p{L})\1{5}/u.test(fold(description))) return 'job_description_repetitive';
  // The title over again: with each time it appears taken out, fewer than 12 words are left.
  let left = 0;
  for (let i = 0; i < all.length;) {
    if (titleTokens.length && titleTokens.every((t, k) => all[i + k] === t)) i += titleTokens.length;
    else {
      if (LETTER.test(all[i])) left += 1;
      i += 1;
    }
  }
  return left < 12 ? 'job_description_repetitive' : null;
}

const blank = (v) => v === undefined || v === null || String(v).trim() === '';

/**
 * 'job_schedule_incomplete' | 'job_schedule_unrealistic' | null for a schedule
 * that passes scheduleProblems (core/schedule.js). `job` has the six schedule
 * columns, duration and min_age.
 */
export function scheduleProblem(job) {
  const kind = job && job.schedule_kind;
  if (!kind) return 'job_schedule_incomplete';
  const age = Number(job.min_age) || 15;
  if (kind === 'flexible') {
    if (chars(job.duration) === 0) return 'job_schedule_incomplete';
    // More hours than an adult's week (20261229000600_review_followups.sql).
    return age >= 18 && (flexibleRawMinutes(job.duration) || 0) > ADULT_WEEK_HOURS * 60 ? 'job_schedule_unrealistic' : null;
  }
  const days = Array.isArray(job.weekdays) ? job.weekdays.length : 0;
  if (blank(job.start_time) || blank(job.end_time) || (kind !== 'weekly' && blank(job.start_date))
      || (kind === 'dates' && blank(job.end_date)) || (kind === 'weekly' && !days)) {
    return 'job_schedule_incomplete';
  }
  if (age >= 18 && (weekMinutes(job) || 0) > ADULT_WEEK_HOURS * 60) return 'job_schedule_unrealistic';
  return null;
}

/** The last day there is: a job without an end takes the newest known rate. */
export const NO_END = '9999-12-31';

/**
 * The day whose minimum wage a job must pay: its last known day, never before today;
 * NO_END for one without an end (every week without an until date, flexible).
 */
export function wageDay(job, today) {
  const kind = job && job.schedule_kind;
  if (kind === 'flexible' || (kind === 'weekly' && blank(job.end_date))) return NO_END;
  const last = kind === 'once' ? job.start_date
    : kind === 'dates' ? job.end_date
      : kind === 'weekly' ? job.end_date : null;
  return !blank(last) && String(last) > today ? String(last) : today;
}

const FLEXIBLE_HOURS = /^([0-9]{1,3})(?:[.,]([0-9]{1,2}))?\s*(h|hod|hodin|hodina|hodiny|hour|hours|hr|hrs)\.?([^\p{L}]|$)/u;

/**
 * The minutes a flexible job's schedule details start with ("40 h", "3 hodiny", "2,5 hod"),
 * at least 60 and at most ADULT_WEEK_HOURS; 60 when they don't start with hours.
 */
export function flexibleMinutes(duration) {
  const minutes = flexibleRawMinutes(duration);
  if (minutes === null) return 60;
  return Math.min(Math.max(minutes, 60), ADULT_WEEK_HOURS * 60);
}

/**
 * The minutes a flexible job's schedule details start with, without a floor or cap; null when they
 * don't start with hours (the server's private.listing_flexible_raw_minutes).
 */
export function flexibleRawMinutes(duration) {
  const m = fold(visible(duration)).trim().match(FLEXIBLE_HOURS);
  return m ? Math.round(Number(`${m[1]}.${m[2] || '0'}`) * 60) : null;
}

/**
 * The working days of a run of dates: its days, only the chosen weekdays when there are any; at
 * least 1 (the server's private.listing_run_days).
 */
export function runDays(job) {
  const iso = /^\d{4}-\d{2}-\d{2}$/;
  if (!iso.test(String(job.start_date || '')) || !iso.test(String(job.end_date || '')) || job.end_date < job.start_date) return 1;
  const chosen = Array.isArray(job.weekdays) && job.weekdays.length ? job.weekdays.map(Number) : null;
  const span = Math.min(daysBetween(job.start_date, job.end_date), 365);
  let n = 0;
  for (let i = 0; i <= span; i += 1) if (!chosen || chosen.includes(isoWeekday(addDays(job.start_date, i)))) n += 1;
  return Math.max(1, n);
}

/**
 * The least fixed pay: for a job with times the minimum wage of its wage day for one shift (a run
 * of dates: for every shift of it), for a flexible job the newest rate for flexibleMinutes of its
 * schedule details; rounded up to whole Kč, as {min, wage, minutes, flexible, shifts}; null without
 * times or a rate.
 */
export function fixedMinimum(job, today) {
  const kind = job && job.schedule_kind;
  if (!['once', 'dates', 'weekly', 'flexible'].includes(kind)) return null;
  const flexible = kind === 'flexible';
  const shift = flexible ? flexibleMinutes(job.duration) : shiftMinutes(job);
  const wage = minWageOn(wageDay(job, today));
  if (shift === null || !wage) return null;
  const shifts = kind === 'dates' ? runDays(job) : 1;
  const minutes = shift * shifts;
  return { min: Math.ceil((Math.round(wage.czk * 100) * minutes) / 6000), wage, minutes, flexible, shifts,
           shiftMinutes: shift };
}

/** The rate in force on `day` ({from, czk}), or null before the first one. */
export function minWageOn(day) {
  let found = null;
  for (const w of MIN_HOURLY_WAGE) if (w.from <= day) found = w;
  return found;
}

/**
 * The pay's problem, or null: {hint: 'job_pay_unrealistic', reason: 'min' | 'hourlyMax' | 'fixedMax' |
 * 'fixedMin' | 'fixedMinRun' (a run of dates) | 'fixedMinHours' (a flexible job), wage?, min?, hours?
 * (of one shift, or of a flexible job), shifts?}. `job` has payment_type, payment (a number) and the schedule.
 */
export function payProblem(job, today) {
  const pay = Number(job && job.payment);
  if (job.payment_type === 'hourly') {
    const wage = minWageOn(wageDay(job, today));
    if (wage && pay < wage.czk) return { hint: 'job_pay_unrealistic', reason: 'min', wage };
    if (pay > HOURLY_MAX) return { hint: 'job_pay_unrealistic', reason: 'hourlyMax' };
  } else if (pay > FIXED_MAX) {
    return { hint: 'job_pay_unrealistic', reason: 'fixedMax' };
  } else {
    const f = fixedMinimum(job, today);
    if (f && pay < f.min) {
      const reason = f.flexible ? 'fixedMinHours' : f.shifts > 1 ? 'fixedMinRun' : 'fixedMin';
      return { hint: 'job_pay_unrealistic', reason, wage: f.wage, min: f.min, hours: f.shiftMinutes / 60,
               shifts: f.shifts };
    }
  }
  return null;
}

/** The rate from today on and the next known one, for the hint beside hourly pay. */
export function wageNow(today) {
  const now = minWageOn(today);
  const next = MIN_HOURLY_WAGE.find((w) => w.from > today) || null;
  return { now, next };
}
