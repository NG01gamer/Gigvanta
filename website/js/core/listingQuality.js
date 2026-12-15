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

// ----- Under 18: night work, long shifts and long weeks written in words -----

const Y_UNIT = '(?:h|hod|hodin|hodina|hodiny|hodinu|hour|hours|hr|hrs)';
const Y_NUM = '([0-9]{1,3})(?:[.,]([0-9]{1,2}))?';
const Y_WEEK = '(?:tydne|tydenne|tyden|tydnu|week|weekly|mesicne|mesic|month|monthly)';
const Y_DAY = '(?:denne|daily|days?|nonstop|v\\s+kuse|in\\s+a\\s+row|straight'
  + '|/\\s*(?:den|day|smen\\p{L}*|shift\\p{L}*)'
  + '|(?:za|na|per|a|each|every|kazdy|kazdou)\\s+(?:den|day|smen\\p{L}*|shift)'
  + '|smen\\p{L}*|shift\\p{L}*'
  + '|bez\\s+prestavky|without\\s+(?:a\\s+)?break)';
// A part of the day after a whole hour ("11 večer", "6 ráno").
const Y_PART = '(?:vecer|odpoledne|rano|dopoledne)';
const PM_PARTS = ['vecer', 'odpoledne'];
// What a span of whole numbers counts when it isn't hours ("2-3 lidi", "22-25 Kč", "1-2x").
const Y_COUNT = new RegExp('^(?:let|roku?|years?|yrs|kc|czk|eur|korun\\p{L}*|tisic\\p{L}*|%|€|\\$|,-'
  + '|min\\p{L}*|lid\\p{L}*|osob\\p{L}*|people|persons?|det\\p{L}*|kids?'
  + '|children|kus\\p{L}*|ks|pcs|dn\\p{L}*|den|days?|tyd\\p{L}*|weeks?'
  + '|mesic\\p{L}*|months?|km|kg|g|l|m|cm|mm|x|krat|times|stup\\p{L}*'
  + '|trid\\p{L}*|rocnik\\p{L}*|bod\\p{L}*)$', 'u');
const Y_UNIT_ONLY = new RegExp(`^${Y_UNIT}$`, 'u');
const Y_PART_ONLY = new RegExp(`^${Y_PART}$`, 'u');
// The server's \m and \M (the start and the end of a word), and "no letter next".
const W_START = '(?<![\\p{L}\\p{N}_])';
const W_END = '(?![\\p{L}\\p{N}_])';
const NO_LETTER = '(?!\\p{L})';
const yre = (s) => new RegExp(s, 'gu');
const ynum = (a, b) => Number(`${a}.${b || '0'}`);
const FROM_WORDS = ['od', 'from', 'v', 'at'];
const CLOCK_H = `${W_START}(od|from|do|until|till|to|v|at)\\s+([0-9]{1,2})\\s*(?:h|hod)\\.?${NO_LETTER}(?!\\s*${Y_WEEK})`;
// Numbers in words, nula to dvacet čtyři in their case forms ("od čtyř ráno", "dvanáctihodinové").
const NUMBER_WORDS = [
  ['dvacet\\s+jedna|jednadvacet', '21'], ['dvacet\\s+dva|dvaadvacet', '22'],
  ['dvacet\\s+tri|triadvacet', '23'], ['dvacet\\s+ctyri|ctyriadvacet', '24'],
  ['nula|nuly|nule', '0'], ['jedna|jeden|jedno|jedne|jednu|jednoho|jednom', '1'], ['dva|dve|dvou|dvema', '2'],
  ['tri|trech|trem|tremi', '3'], ['ctyri|ctyr|ctyrech|ctyrem|ctyrmi', '4'], ['pet|peti', '5'], ['sest|sesti', '6'],
  ['sedm|sedmi', '7'], ['osm|osmi', '8'], ['devet|deviti', '9'], ['deset|deseti', '10'],
  ['jedenact|jedenacti', '11'], ['dvanact|dvanacti', '12'], ['trinact|trinacti', '13'], ['ctrnact|ctrnacti', '14'],
  ['patnact|patnacti', '15'], ['sestnact|sestnacti', '16'], ['sedmnact|sedmnacti', '17'], ['osmnact|osmnacti', '18'],
  ['devatenact|devatenacti', '19'], ['dvacet|dvaceti', '20'],
].map(([w, d]) => [new RegExp(`${W_START}(?:${w})(?=hodin|krat|[^\\p{L}]|$)`, 'gu'), d]);
// A full stop that ends a sentence, not a date ("do 23. 12.", "od 4. ledna").
const Y_STOP = '\\.(?!\\s*[0-9])(?!\\s*(?:ledn|unor|brezn|dubn|kvetn|cerv|srpn|zari|rijn|listop|prosin))';
const WEEK_START = /^(?:tyd|week|mesic|month|uvaz)/u;
// The days in a week: "6 dní v týdnu", "6x týdně", "6 days a week"; a span of weekdays ("po-so",
// "pondělí až neděle", "Mon-Sun"); every day ("každý den", "i o víkendech", "denně" not next to hours).
const DAYS_A_WEEK = `${W_START}([0-9]{1,2})\\s*[-–—]?\\s*(?:x|×|krat|dn\\p{L}*|den|days?|times)\\.?`
  + `\\s*(?:(?:v|ve|za|na|a|per|each|in\\s+a|/)\\s*)?(?:tydnu|tydne|tydenne|tyden|week|weekly)${W_END}`;
const WEEKDAY = '(pondeli|po|utery|ut|streda|st|ctvrtek|ct|patek|pa|sobota|so|nedele|ne|monday|mon'
  + '|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)';
const WEEKDAY_SPAN = `${W_START}${WEEKDAY}\\.?(?:\\s*[-–—]\\s*|\\s+(?:az|do|to|through|thru|until|till)\\s+)${WEEKDAY}${W_END}`;
const WEEKDAY_NUMBER = { po: 1, mo: 1, ut: 2, tu: 2, st: 3, we: 3, ct: 4, th: 4, pa: 5, fr: 5, so: 6, sa: 6, ne: 7, su: 7 };
const EVERY_DAY = `${W_START}(?:kazdy\\s+den|kazdodenne|every\\s+(?:single\\s+)?day|denne|daily`
  + '|cely\\s+tyden|(?:the\\s+)?whole\\s+week|all\\s+week'
  + '|i\\s+o\\s+vikend\\p{L}*|vcetne\\s+vikend\\p{L}*|including\\s+(?:the\\s+)?weekends?|weekends?\\s+included'
  + `|(?:and|plus)\\s+(?:the\\s+)?weekends?)${W_END}`;
// English numbers in words: tens and units ("forty-five"), then one to twenty-four and the tens; "ten"
// only before hours, a time or a span (it is also a Czech word: "ten den").
const EN_TENS = { twenty: 20, thirty: 30, forty: 40, fifty: 50, sixty: 60, seventy: 70, eighty: 80 };
const EN_UNITS = { one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9 };
const EN_WORDS = { ...EN_UNITS, eleven: 11, twelve: 12, thirteen: 13, fourteen: 14, fifteen: 15, sixteen: 16,
  seventeen: 17, eighteen: 18, nineteen: 19, ...EN_TENS };
const EN_COMPOUND = new RegExp(`${W_START}(${Object.keys(EN_TENS).join('|')})[-–—\\s]+(${Object.keys(EN_UNITS).join('|')})${NO_LETTER}`, 'gu');
const EN_WORD = new RegExp(`${W_START}(${Object.keys(EN_WORDS).join('|')})${NO_LETTER}`, 'gu');
const EN_TEN = new RegExp(`${W_START}ten(?=[-–—\\s]*(?:hours?${W_END}|hrs?${W_END}|h${W_END}|[ap]\\.?m${W_END}|o.?clock|to${W_END}|until|till|[-–—]|[0-9]))`, 'gu');

/**
 * Whether a title, a description or schedule details ask for more than someone under 18 may work:
 * the night (the word, or a clock time or span from 22:00 to 06:00: "22:00-06:00", "od 22:00 do
 * 6:00", "22-6", "10pm"), a shift over 8 hours ("12 hodin denně", "8:00-20:00"), over 40 hours
 * named in all, or a day's hours times the days in a week over 40 ("každý den 8 hodin", "6x týdně 8
 * hodin", "po-ne 7 hodin denně"). Read loosely, as the server's private.listing_flexible_youth_problem
 * (20261229000600_review_followups.sql), which refuses such a job for people under 18 (youth_hours).
 */
export function youthTextProblem(text) {
  let t = fold(visible(text));
  // Numbers in words are read as digits.
  t = t.replace(EN_COMPOUND, (_, a, b) => String(EN_TENS[a] + EN_UNITS[b]))
    .replace(EN_WORD, (_, w) => String(EN_WORDS[w])).replace(EN_TEN, '10');
  for (const [re, d] of NUMBER_WORDS) t = t.replace(re, d);
  // Ages ("15-18 let") are no hours.
  t = t.replace(yre(`[0-9]{1,2}\\s*[-–—]\\s*[0-9]{1,2}\\s*(?:let|roku|rok|years?|yrs)${NO_LETTER}`), ' ');
  // The night, named.
  if (yre(`${W_START}(noc\\p{L}*|night\\p{L}*|overnight|midnight|nonstop|non-stop)${W_END}`).test(t)
      || /pulnoc/.test(t) || /24\s*\/\s*7/.test(t)
      || yre(`${W_START}(?:do|until|till)\\s+(?:the\\s+)?(?:rana|rano|morning)${W_END}`).test(t)) return true;
  // The longest day or shift named (for the week below).
  let daily = null;
  // Shift patterns that mean the night or shifts of 12 hours.
  if (yre(`${W_START}nepretrzit\\p{L}*\\s+provoz`).test(t) || yre(`${W_START}(?:trismenn|3[-–—\\s]*smenn)`).test(t)
      || yre(`${W_START}dvanactk`).test(t) || yre(`${W_START}kratk\\p{L}*\\s+a\\s+dlouh\\p{L}*\\s+tyd`).test(t)
      || yre(`${W_START}[0-9]{1,2}[-–—]?hodinovk`).test(t) || yre(`${W_START}3[-–—\\s]*shift`).test(t)
      || yre(`${W_START}continuous\\s+(?:operation|production|shifts?)${W_END}`).test(t)) return true;
  // A shift's length glued to its unit ("12hodinové směny"), over 8; not a week ("40hodinový pracovní týden").
  for (const m of t.matchAll(yre('(?:^|[^0-9.,:\\p{L}])([0-9]{1,3})\\s*[-–—]?\\s*hodinov\\p{L}*(?:\\s+(\\p{L}+))?(?:\\s+(\\p{L}+))?'))) {
    if (!WEEK_START.test(m[2] || '') && !WEEK_START.test(m[3] || '')) {
      if (Number(m[1]) > 8) return true;
      daily = Math.max(daily ?? 0, Number(m[1]));
    }
  }
  // "po 12 hodinách": shifts of so many hours.
  for (const m of t.matchAll(yre(`${W_START}po\\s+([0-9]{1,2})\\s*(?:hodinach|hodinkach)${W_END}`))) {
    if (Number(m[1]) > 8) return true;
    daily = Math.max(daily ?? 0, Number(m[1]));
  }
  // A whole hour in the morning ("4 ráno", "do 2 ráno"): the night before 6, or until 6.
  for (const m of t.matchAll(yre('(?:^|[^0-9:.,\\p{L}])(?:(od|do|az|v|ve|from|until|till|at)\\s+)?'
    + `([0-9]{1,2})\\s*(?:h|hod|hodin|hodiny)?\\.?\\s+(?:rano|rana)${W_END}`))) {
    const a = Number(m[2]);
    if (a < 6 || (a === 6 && ['do', 'az', 'until', 'till'].includes(m[1]))) return true;
  }
  // A bare start "od 4" in a morning shift ("ranní směna od 4"): the night.
  if (yre(`${W_START}(?:rann\\p{L}*|rano|rana|morning|early)${W_END}`).test(t)) {
    for (const m of t.matchAll(yre(`${W_START}(?:od|from)\\s+([0-9]{1,2})(?=\\s*(?:$|[,;)!?]|${Y_STOP}))`))) {
      if (Number(m[1]) < 6) return true;
    }
  }
  // A bare late hour: "do 23" (until after 22), "ve 22", "zavírání ve 23" (from 22 on); not when a word
  // other than "večer" follows ("ve 23 obcích", "do 24 hodin").
  for (const m of t.matchAll(yre(`${W_START}(do|until|till|ve|v|at|zavirani|zavreni|zaviracka|closing)`
    + `\\s+(?:(?:ve?|at)\\s+)?([0-9]{1,2})(?![0-9])(?![:.,][0-9])(?=\\s*(?:$|[,;)!?/]|vecer${W_END}|${Y_STOP}))`))) {
    const a = Number(m[2]);
    const until = ['do', 'until', 'till'].includes(m[1]);
    if (a <= 24 && ((until && a >= 23) || (!until && a >= 22))) return true;
  }
  // Hours a day or a shift, over 8: the unit then the day or shift, the day or shift first, N x M.
  for (const m of t.matchAll(yre(`(?:^|[^0-9.,:\\p{L}])${Y_NUM}\\s*[-–—]?\\s*${Y_UNIT}\\.?\\s*${Y_DAY}${NO_LETTER}`))) {
    if (ynum(m[1], m[2]) > 8) return true;
    daily = Math.max(daily ?? 0, ynum(m[1], m[2]));
  }
  for (const m of t.matchAll(yre(`${W_START}(?:denne|daily|smen\\p{L}*|shift\\p{L}*|kazdy\\s+den|every\\s+day|per\\s+day|a\\s+day`
    + '|work|works|working)[\\s:,=\\-]*(?:(?:po|of|max|asi|az|cca|up\\s+to|are|is|last|lasting|about|around)\\.?\\s+){0,3}'
    + `${Y_NUM}\\s*${Y_UNIT}${NO_LETTER}(?!\\.?\\s*(?:(?:za|na|a|per|each|every|in\\s+a|/)\\s*)?${Y_WEEK})`))) {
    if (ynum(m[1], m[2]) > 8) return true;
    daily = Math.max(daily ?? 0, ynum(m[1], m[2]));
  }
  let total = 0;
  for (const m of t.matchAll(yre(`(?:^|[^0-9.,\\p{L}])([0-9]{1,2})\\s*[x×*]\\s*${Y_NUM}\\s*${Y_UNIT}${NO_LETTER}`))) {
    const each = ynum(m[2], m[3]);
    if (each > 8) return true;
    total += (Number(m[1]) - 1) * each;
  }
  // "od 22 h", "do 23 h": a clock time, the night, not hours of work.
  for (const m of t.matchAll(yre(CLOCK_H))) {
    const a = Number(m[2]);
    const from = FROM_WORDS.includes(m[1]);
    if (a <= 24 && ((from && (a >= 22 || a < 5)) || (!from && (a >= 23 || a === 0)))) return true;
  }
  // A start said as "ve 23 hodin", "v 5 h", "začátek ve 23": the night at 22 or later or before 6
  // ("večer", "odpoledne": 12 hours later). After "v", "ve" or "at" only with hours or a part of the day.
  for (const m of t.matchAll(yre(`${W_START}(ve|v|at|zacatek(?:\\s+ve?)?|nastup(?:\\s+ve?)?`
    + `|starts?(?:\\s+at)?|starting(?:\\s+at)?)\\s+([0-9]{1,2})\\s*(h|hod|hodin|hodiny|hodinu)?\\.?\\s*(${Y_PART})?`
    + '(?![\\p{L}0-9:.,])'))) {
    let a = Number(m[2]);
    if (a <= 24 && (m[3] !== undefined || m[4] !== undefined || !['v', 've', 'at'].includes(m[1]))) {
      if (PM_PARTS.includes(m[4]) && a < 12) a += 12;
      if (a >= 22 || a < 6) return true;
    }
  }
  const sum = t.replace(yre(CLOCK_H), ' ')
    .replace(yre(`${W_START}(?:v|ve|at|zacatek|nastup)\\s+[0-9]{1,2}\\s*(?:hodin|hodiny|hodinu)${NO_LETTER}(?!\\s*${Y_WEEK})`), ' ');
  for (const m of sum.matchAll(yre(`(?:^|[^0-9.,:\\p{L}])${Y_NUM}\\s*${Y_UNIT}${NO_LETTER}`))) total += ynum(m[1], m[2]);
  if (total > 40) return true;
  // A day's length times the days in a week, over 40 ("každý den 8 hodin", "6x týdně 8 hodin").
  let days = null;
  for (const m of t.matchAll(yre(DAYS_A_WEEK))) days = Math.max(days ?? 0, Number(m[1]));
  for (const m of t.matchAll(yre(WEEKDAY_SPAN))) {
    const a = WEEKDAY_NUMBER[m[1].slice(0, 2)];
    const b = WEEKDAY_NUMBER[m[2].slice(0, 2)];
    days = Math.max(days ?? 0, ((b - a + 7) % 7) + 1);
  }
  if (days === null) {
    // "8 hodin denně" is a day's length, not every day.
    const seven = t.replace(yre(`${Y_NUM}\\s*[-–—]?\\s*${Y_UNIT}\\.?\\s*(?:denne|daily)`), ' ')
      .replace(yre(`${W_START}(?:denne|daily)[\\s:,=\\-]*(?:(?:po|max|asi|az|cca|up\\s+to|about|around)\\.?\\s+){0,3}[0-9]`), ' ');
    if (yre(EVERY_DAY).test(seven)) days = 7;
  }
  // No hours with a day or a shift but the days named ("pondělí až neděle 7 hodin"): the longest amount
  // up to 12 hours that isn't a week's or a total ("celkem 20 h").
  if (daily === null && days !== null) {
    const rest = sum.replace(yre(`${W_START}(?:celkem|dohromady|souhrnne|total|altogether|overall|in\\s+all)`
      + '[\\s:,=\\-]*(?:(?:asi|cca|max|about|around|up\\s+to)\\.?\\s+){0,2}[0-9]{1,3}(?:[.,][0-9]{1,2})?'), ' ');
    for (const m of rest.matchAll(yre(`(?:^|[^0-9.,:\\p{L}])${Y_NUM}\\s*${Y_UNIT}${NO_LETTER}`
      + `(?!\\.?\\s*(?:(?:za|na|a|per|each|every|in\\s+a|/)\\s*)?${Y_WEEK})`))) {
      const n = ynum(m[1], m[2]);
      if (n <= 12) daily = Math.max(daily ?? 0, n);
    }
  }
  if (daily !== null && daily * (days ?? 5) > 40) return true;
  // Clock times with a colon or a dot; not an amount ("2.50 h", "5.50 Kč") nor a date ("23.12.").
  let clk = t.replace(yre(`[0-9]+[.,][0-9]+\\s*(?:${Y_UNIT}${NO_LETTER}|kc|czk|eur|€|\\$|,-)`), ' ');
  clk = clk.replace(yre('(^|[^0-9])[0-9]{1,2}\\.(?:0?[1-9]|1[0-2])\\.'), '$1 ');
  for (const m of clk.matchAll(yre('(?:^|[^0-9.,\\p{L}])([0-9]{1,2})[:.]([0-5][0-9])(?![0-9])'))) {
    const a = Number(m[1]) * 60 + Number(m[2]);
    if (Number(m[1]) <= 24 && (a < 360 || a > 1320)) return true;
  }
  for (const m of clk.matchAll(yre(`${W_START}(od|from|v|at|do|until|till|to)\\s+([0-9]{1,2})[:.]([0-5][0-9])(?![0-9])`))) {
    const a = Number(m[2]) * 60 + Number(m[3]);
    const from = FROM_WORDS.includes(m[1]);
    if (Number(m[2]) <= 24 && ((from && (a >= 1320 || a < 360)) || (!from && (a > 1320 || a <= 360)))) return true;
  }
  // Spans of clock times, one at least with minutes: the night, or over 8 hours.
  for (const m of clk.matchAll(yre('(?:^|[^0-9:.,\\p{L}])([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(?:h|hod)?\\.?'
    + '\\s*(?:[-–—]|do|to|until|till|az)\\s*([0-9]{1,2})(?:[:.]([0-5][0-9]))?(?![0-9])'))) {
    if ((m[2] !== undefined || m[4] !== undefined) && Number(m[1]) <= 24 && Number(m[3]) <= 24) {
      const a = Number(m[1]) * 60 + Number(m[2] || 0);
      const b = Number(m[3]) * 60 + Number(m[4] || 0);
      if (a >= 1320 || a < 360 || b > 1320 || b <= a || b - a > 480) return true;
    }
  }
  // Spans of am/pm times, one side at least with am or pm ("8am-8pm", "9-5pm", "10am-2"): over 8 hours,
  // ending after 22:00, starting before 06:00 or wrapping past midnight.
  for (const m of t.matchAll(yre('(?:^|[^0-9\\p{L}])([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(?:(a|p)\\.?m\\.?)?\\s*'
    + `(?:[-–—]|${W_START}(?:to|until|till)${W_END})\\s*([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(?:(a|p)\\.?m\\.?)?(?![\\p{L}0-9])`))) {
    const s1 = m[3] || m[6];
    const s2 = m[6] || m[3];
    const h1 = Number(m[1]);
    const h2 = Number(m[4]);
    if (!s1 || h1 < 1 || h1 > 12 || h2 < 1 || h2 > 12) continue;
    let a = ((h1 % 12) + (s1 === 'p' ? 12 : 0)) * 60 + Number(m[2] || 0);
    let b = ((h2 % 12) + (s2 === 'p' ? 12 : 0)) * 60 + Number(m[5] || 0);
    // "9-5pm" is 9am to 5pm; "10am-2" is 10am to 2pm.
    if (!m[3] && a > b && a >= 720) a -= 720;
    else if (!m[6] && b <= a && b < 720) b += 720;
    if (a < 360 || a >= 1320 || b > 1320 || b <= a || b - a > 480) return true;
  }
  // 10pm or later, before 6am.
  for (const m of t.matchAll(yre('(?:^|[^0-9\\p{L}])([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(a|p)\\.?m\\.?(?!\\p{L})'))) {
    const h = Number(m[1]);
    if (h >= 1 && h <= 12) {
      const a = ((h % 12) + (m[3] === 'p' ? 12 : 0)) * 60 + Number(m[2] || 0);
      if (a < 360 || a >= 1320) return true;
    }
  }
  // Spans of whole hours ("22-06", "8-20", "od 22 do 6", "22 až 6", "od 11 večer do 6 ráno"); not hours
  // a week ("15-20 hodin týdně") nor a count ("2-3 lidi", "22-25 Kč", "1-2x").
  clk = t.replace(yre(`[0-9]{1,2}\\s*[-–—]\\s*[0-9]{1,3}\\s*${Y_UNIT}\\.?\\s*(?:za\\s+|/\\s*|a\\s+|per\\s+)?${Y_WEEK}`), ' ');
  const tail = `((?:\\s*(?:h|hod|hodin|hodiny)\\.?)?(?:\\s+${Y_PART})?)`;
  clk = clk.replace(yre(`${W_START}(?:od|from)\\s+([0-9]{1,2})${tail}\\s+(?:do|to|until|till)\\s+(?=[0-9])`), ' $1$2 - ');
  clk = clk.replace(yre(`(^|[^0-9:.,\\p{L}])([0-9]{1,2})${tail}\\s+(?:az|to)\\s+(?=[0-9])`), '$1$2$3 - ');
  for (const m of clk.matchAll(yre(`(?:^|[^0-9:.,\\p{L}])([0-9]{1,2})\\s*(?:(?:h|hod|hodin|hodiny)\\.?)?\\s*(${Y_PART})?\\s*[-–—]`
    + '\\s*([0-9]{1,2})(?![0-9:]|\\.[0-9])\\s*(\\p{L}+|%|€|\\$|,-)?(?:\\s+(\\p{L}+))?'))) {
    let a = Number(m[1]);
    let b = Number(m[3]);
    if (a > 24 || b > 24 || (m[4] !== undefined && Y_COUNT.test(m[4]))) continue;
    const unit = m[4] !== undefined && Y_UNIT_ONLY.test(m[4]);
    if (PM_PARTS.includes(m[2]) && a < 12) a += 12;
    if ((PM_PARTS.includes(m[4]) || (unit && PM_PARTS.includes(m[5]))) && b < 12) {
      b += 12;
      if (a < 12 && a + 12 < b) a += 12;
    }
    if (b < a && a < 12) b += 12;
    if (a >= 22 || b > 22 || b < a || b - a > 8) return true;
    if (a < 6 && b > a && !unit && (b >= 6 || m[4] === undefined || Y_PART_ONLY.test(m[4]))) return true;
  }
  return false;
}
