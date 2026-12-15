// A job's schedule as one line of text, in Czech or English:
//   "Sat 12 Dec, 18:00–22:00", "1–5 Jul, Mon–Fri, 8:00–14:00",
//   "Every Saturday, 9:00–13:00 · from 9 Jan", "Flexible hours".
// The words live here (like format.js), so both languages are at hand at once:
// "Schedule details" is regenerated only while it is still the generated text
// of either language.
//
// Nothing here touches document or window at import time (node --test imports it).
import { hhmm, isoWeekday, shiftMinutes } from './schedule.js';

const WORDS = {
  en: {
    days: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
    fullDays: ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'],
    every: ['Every Monday', 'Every Tuesday', 'Every Wednesday', 'Every Thursday', 'Every Friday',
      'Every Saturday', 'Every Sunday'],
    everyWeek: 'Every week',
    months: ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
    date: (d, m) => `${d} ${WORDS.en.months[m - 1]}`,
    sameMonth: (d1, d2, m) => `${d1}–${d2} ${WORDS.en.months[m - 1]}`,
    from: (s) => `from ${s}`,
    until: (s) => `until ${s}`,
    nextDay: '(next day)',
    flexible: 'Flexible hours',
  },
  cs: {
    days: ['po', 'út', 'st', 'čt', 'pá', 'so', 'ne'],
    fullDays: ['pondělí', 'úterý', 'středa', 'čtvrtek', 'pátek', 'sobota', 'neděle'],
    every: ['Každé pondělí', 'Každé úterý', 'Každou středu', 'Každý čtvrtek', 'Každý pátek',
      'Každou sobotu', 'Každou neděli'],
    everyWeek: 'Každý týden',
    date: (d, m) => `${d}. ${m}.`,
    sameMonth: (d1, d2, m) => `${d1}.–${d2}. ${m}.`,
    from: (s) => `od ${s}`,
    until: (s) => `do ${s}`,
    nextDay: '(do dalšího dne)',
    flexible: 'Čas podle dohody',
  },
};

const parts = (date) => {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(date ?? ''));
  return m ? { y: Number(m[1]), m: Number(m[2]), d: Number(m[3]) } : null;
};
const dateText = (date, w) => {
  const p = parts(date);
  return p ? w.date(p.d, p.m) : '';
};
function rangeText(start, end, w) {
  const a = parts(start);
  const b = parts(end);
  if (!a || !b) return dateText(start, w) || dateText(end, w);
  if (a.y === b.y && a.m === b.m) return w.sameMonth(a.d, b.d, a.m);
  return `${w.date(a.d, a.m)} – ${w.date(b.d, b.m)}`;
}

/** [1, 2, 3, 5] -> "Mon–Wed, Fri": three or more days in a row read as a range. */
function dayList(weekdays, w) {
  const days = [...new Set((weekdays || []).map(Number))].filter((d) => d >= 1 && d <= 7).sort((a, b) => a - b);
  const out = [];
  for (let i = 0; i < days.length;) {
    let j = i;
    while (j + 1 < days.length && days[j + 1] === days[j] + 1) j += 1;
    if (j - i >= 2) out.push(`${w.days[days[i] - 1]}–${w.days[days[j] - 1]}`);
    else for (let k = i; k <= j; k += 1) out.push(w.days[days[k] - 1]);
    i = j + 1;
  }
  return out.join(', ');
}

/** '08:00:00' -> '8:00' */
const clock = (time) => {
  const t = hhmm(time);
  return t ? t.replace(/^0(\d)/, '$1') : '';
};
function timesText(job, w) {
  if (!hhmm(job.start_time) || !hhmm(job.end_time)) return '';
  const overnight = hhmm(job.end_time) <= hhmm(job.start_time);
  return `${clock(job.start_time)}–${clock(job.end_time)}${overnight ? ` ${w.nextDay}` : ''}`;
}

/** Short weekday names, Monday first: 'Mon' … 'Sun', 'po' … 'ne'. */
export function weekdayNames(lang) {
  return [...(WORDS[lang] || WORDS.en).days];
}

/** Monday..Sunday written out, for screen readers ('ne' alone reads as "no"). */
export function weekdayFullNames(lang) {
  return [...(WORDS[lang] || WORDS.en).fullDays];
}

/** The schedule as one line in `lang` ('cs' | 'en'); '' when the job has no schedule. */
export function scheduleText(job, lang) {
  const w = WORDS[lang] || WORDS.en;
  const kind = job && job.schedule_kind;
  if (kind === 'flexible') return w.flexible;
  const times = timesText(job || {}, w);
  const list = [];
  let tail = '';
  if (kind === 'once') {
    if (!parts(job.start_date)) return '';
    list.push(`${w.days[isoWeekday(job.start_date) - 1]} ${dateText(job.start_date, w)}`);
  } else if (kind === 'dates') {
    // Without a date there is nothing to say yet: no text, not ", 9:00–13:00".
    if (!parts(job.start_date) && !parts(job.end_date)) return '';
    list.push(rangeText(job.start_date, job.end_date, w));
    if (Array.isArray(job.weekdays) && job.weekdays.length) list.push(dayList(job.weekdays, w));
  } else if (kind === 'weekly') {
    const days = [...new Set((job.weekdays || []).map(Number))];
    const named = dayList(days, w);
    list.push(days.length === 1 ? w.every[days[0] - 1] : named ? `${w.everyWeek}: ${named}` : w.everyWeek);
    const from = parts(job.start_date);
    const until = parts(job.end_date);
    if (from && until) tail = rangeText(job.start_date, job.end_date, w);
    else if (from) tail = w.from(dateText(job.start_date, w));
    else if (until) tail = w.until(dateText(job.end_date, w));
  } else {
    return '';
  }
  if (times) list.push(times);
  const line = list.filter(Boolean).join(', ');
  return tail ? `${line} · ${tail}` : line;
}

/**
 * "Schedule details" after the schedule changed from `previous` (as stored, or
 * null) to `next`: regenerated in `lang` while the text is empty or still the
 * generated text of the stored schedule in either language; otherwise the
 * employer's own text is kept (own: true).
 */
export function durationFor(current, previous, next, lang) {
  const text = String(current ?? '');
  const generated = previous ? [scheduleText(previous, 'cs'), scheduleText(previous, 'en')].map((g) => g.trim()).filter(Boolean) : [];
  if (text.trim() === '' || generated.includes(text.trim())) {
    const fresh = scheduleText(next, lang);
    return { text: fresh || text, own: false };
  }
  return { text, own: true };
}

/** duration_kind as the schedule implies it; `chosen` for Flexible and for jobs without a schedule. */
export function derivedDurationKind(job, chosen) {
  const kind = job && job.schedule_kind;
  if (kind === 'once') {
    const shift = shiftMinutes(job);
    return shift !== null && shift <= 240 ? 'hours' : 'day';
  }
  if (kind === 'dates') return 'days';
  if (kind === 'weekly') return 'ongoing';
  return chosen;
}

/**
 * Whether a job waits for a Gigvanta moderator whoever posts it (the server's
 * private.listing_youth_review, 20261229000600_review_followups.sql): every job
 * open to people under 18 (min_age below 18, 15 when unset), and again after any
 * change to its words, schedule or age.
 */
export function youthReviewed(job) {
  return !!job && (Number(job.min_age) || 15) < 18;
}

/**
 * The i18n key that says why a held job waits: `${base}Youth` for a job youthReviewed() holds
 * (whoever posts it), else `base` (a new employer's first job).
 */
export function reviewKey(base, job) {
  return youthReviewed(job) ? `${base}Youth` : base;
}

/**
 * The server's fixed reason for a listing taken out of review because its employer may be under
 * 18 (private.withdraw_unconfirmed_listings, 20261229000600_review_followups.sql). Shown in the
 * reader's language; a moderator's own reason stays as written.
 */
export const ADULT_ONLY_REASON = 'Employers on Gigvanta must be 18 or over, so this listing was taken out of review.';

/**
 * The server's fixed reason for an approved open listing taken off Gigvanta because its employer's
 * year of birth says they may be under 18 (same function).
 */
export const ADULT_TAKEN_DOWN_REASON = 'Employers on Gigvanta must be 18 or over, so this listing was taken off Gigvanta.';

/**
 * The reason to show for a declined listing: `t(adultKey)` for ADULT_ONLY_REASON,
 * `t(takenDownKey)` for ADULT_TAKEN_DOWN_REASON, else the reason.
 */
export function reviewReasonText(reason, t, adultKey = 'my_jobs.review.adultOnly',
                                 takenDownKey = 'my_jobs.review.adultTakenDown') {
  if (reason === ADULT_ONLY_REASON) return t(adultKey);
  if (reason === ADULT_TAKEN_DOWN_REASON) return t(takenDownKey);
  return reason;
}
