// When the work is: a job's schedule and the rules around it.
//
// A schedule is any object with the six job columns as the server returns
// them: schedule_kind ('once' | 'dates' | 'weekly' | 'flexible' | null),
// start_date / end_date ('YYYY-MM-DD'), weekdays (ISO, 1 = Monday .. 7 = Sunday),
// start_time / end_time ('HH:MM' or 'HH:MM:SS'), plus min_age.
//
// Dates are Prague calendar days. They are handled as 'YYYY-MM-DD' strings
// through Date.UTC, never in the browser's own time zone, so a browser
// elsewhere in the world, near midnight or on the weekend the clocks change
// sees the same days as the server.
//
// Nothing here touches document or window at import time (node --test imports it).

export const KINDS = ['once', 'dates', 'weekly', 'flexible'];
export const SCHEDULE_FIELDS = ['schedule_kind', 'start_date', 'end_date', 'weekdays', 'start_time', 'end_time'];
/** The summer holidays, as month-day: 1 July to 31 August. */
export const SUMMER = { from: '07-01', to: '08-31' };
/** Parts of a day in minutes from midnight: mornings 6-12, afternoons 12-17, evenings 17-22. */
export const PARTS = { am: [360, 720], pm: [720, 1020], eve: [1020, 1320] };
const DAY_CODES = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
/** The 21 parts of a week, day by day: 'mon-am', 'mon-pm', 'mon-eve', 'tue-am' … 'sun-eve'. */
export const AVAILABILITY_CODES = DAY_CODES.flatMap((d) => Object.keys(PARTS).map((p) => `${d}-${p}`));

const DAY_MS = 864e5;
const DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/;

function utc(date) {
  const m = DATE_RE.exec(String(date ?? ''));
  return m ? Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3])) : NaN;
}
const iso = (ms) => new Date(ms).toISOString().slice(0, 10);
const isDate = (date) => !Number.isNaN(utc(date));
/** Whole days from a to b ('YYYY-MM-DD'). */
export const daysBetween = (a, b) => Math.round((utc(b) - utc(a)) / DAY_MS);

/** Today's date on Prague's calendar, 'YYYY-MM-DD'. */
export function pragueToday(now = new Date()) {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Prague', year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(now);
  const get = (type) => parts.find((p) => p.type === type).value;
  return `${get('year')}-${get('month')}-${get('day')}`;
}

/** '2026-03-29' -> 7 (Sunday). */
export function isoWeekday(date) {
  const d = new Date(utc(date)).getUTCDay();
  return d === 0 ? 7 : d;
}

/** '2026-10-24' + 2 -> '2026-10-26'. */
export function addDays(date, n) {
  return iso(utc(date) + n * DAY_MS);
}

/** '09:00:00' -> '09:00'; '' or null -> null. */
export function hhmm(time) {
  const m = /^(\d{1,2}):(\d{2})/.exec(String(time ?? ''));
  return m ? `${m[1].padStart(2, '0')}:${m[2]}` : null;
}

/** '09:30' -> 570; null when missing. */
function minutes(time) {
  const t = hhmm(time);
  return t ? Number(t.slice(0, 2)) * 60 + Number(t.slice(3)) : null;
}

const blank = (v) => v === undefined || v === null || v === '';
const has = (job, key) => !!job && !blank(job[key]);

function weekdayList(v) {
  if (!Array.isArray(v)) return null;
  const list = [...new Set(v.map(Number))].sort((a, b) => a - b);
  return list.length ? list : null;
}

/** The fields each kind keeps. */
const KEEPS = {
  once: ['start_date', 'start_time', 'end_time'],
  dates: ['start_date', 'end_date', 'weekdays', 'start_time', 'end_time'],
  weekly: ['start_date', 'end_date', 'weekdays', 'start_time', 'end_time'],
  flexible: [],
};

/**
 * The six fields as they are sent: empty -> null, times 'HH:MM', weekdays sorted
 * and unique ([] -> null), and null for every field the kind doesn't use.
 */
export function normalizeSchedule(s = {}) {
  const kind = KINDS.includes(s && s.schedule_kind) ? s.schedule_kind : null;
  const keeps = kind ? KEEPS[kind] : [];
  const value = {
    start_date: blank(s.start_date) ? null : String(s.start_date),
    end_date: blank(s.end_date) ? null : String(s.end_date),
    weekdays: weekdayList(s.weekdays),
    start_time: hhmm(s.start_time),
    end_time: hhmm(s.end_time),
  };
  const out = { schedule_kind: kind };
  for (const k of SCHEDULE_FIELDS.slice(1)) out[k] = keeps.includes(k) ? value[k] : null;
  return out;
}

/** Minutes from start to end; an end at or before the start is the next day. Null without both times. */
export function shiftMinutes(job) {
  const s = minutes(job && job.start_time);
  const e = minutes(job && job.end_time);
  if (s === null || e === null) return null;
  return e - s + (e <= s ? 1440 : 0);
}

/** The ISO weekdays of a run of dates, in order; each day at most once. */
function runDays(start, end) {
  const n = Math.min(daysBetween(start, end), 6);
  const out = new Set();
  for (let i = 0; i <= n; i += 1) out.add(isoWeekday(addDays(start, i)));
  return [...out].sort((a, b) => a - b);
}

/** The ISO weekdays the job works on, sorted; [] without a schedule. */
export function jobDays(job) {
  const kind = job && job.schedule_kind;
  if (kind === 'once') return isDate(job.start_date) ? [isoWeekday(job.start_date)] : [];
  if (kind === 'weekly') return weekdayList(job.weekdays) || [];
  if (kind === 'dates') {
    if (!isDate(job.start_date) || !isDate(job.end_date) || job.end_date < job.start_date) return [];
    const days = runDays(job.start_date, job.end_date);
    const chosen = weekdayList(job.weekdays);
    return chosen ? days.filter((d) => chosen.includes(d)) : days;
  }
  return [];
}

/** The most minutes of work in any 7 days (as the server counts them); null without times. */
export function weekMinutes(job) {
  const shift = shiftMinutes(job);
  if (shift === null) return null;
  const kind = job.schedule_kind;
  if (kind === 'once') return shift;
  if (kind === 'weekly') return (weekdayList(job.weekdays) || []).length * shift;
  if (kind === 'dates' && isDate(job.start_date) && isDate(job.end_date) && job.end_date >= job.start_date) {
    const chosen = weekdayList(job.weekdays);
    const span = Math.min(daysBetween(job.start_date, job.end_date), 30);
    let most = 0;
    for (let i = 0; i <= span; i += 1) {
      const from = addDays(job.start_date, i);
      const last = Math.min(6, daysBetween(from, job.end_date));
      let count = 0;
      for (let k = 0; k <= last; k += 1) {
        if (!chosen || chosen.includes(isoWeekday(addDays(from, k)))) count += 1;
      }
      most = Math.max(most, count);
    }
    return most * shift;
  }
  return null;
}

/** The job's last working day, or null when it has none (weekly without an until date, flexible). */
export function lastDay(job) {
  const kind = job && job.schedule_kind;
  if (kind === 'once') return has(job, 'start_date') ? job.start_date : null;
  if (kind === 'dates' || kind === 'weekly') return has(job, 'end_date') ? job.end_date : null;
  return null;
}

/**
 * startsLater(job, today) -> true while the job's first day (start_date) is after
 * today in Prague: the server starts or completes no work before it.
 */
export function startsLater(job, today = pragueToday()) {
  return !!(job && job.start_date && String(job.start_date) > today);
}

/** True when the job's last day is before `today` (Prague's): it takes no more applications. */
export function hasEnded(job, today = pragueToday()) {
  const last = lastDay(job);
  return !!last && last < today;
}

const ERR = {
  when: 'post_job.err.when',
  past: 'post_job.err.pastDate',
  far: 'post_job.err.farDate',
  shift: 'post_job.err.shift',
  days: 'post_job.err.days',
  outside: 'post_job.err.daysOutside',
  order: 'post_job.err.endBeforeStart',
  weekly: 'post_job.err.weeklyLong',
  dates: 'post_job.err.datesTooLong',
};

/**
 * What the server would refuse as bad_schedule: {field: i18n key}, {} when fine.
 * `stored` is the job as saved: like the server, a date that is the same as
 * stored (with the same kind) may have passed.
 */
export function scheduleProblems(job, today, stored = null) {
  const p = {};
  const kind = job ? job.schedule_kind : null;
  const set = (field, key) => { if (!p[field]) p[field] = key; };
  const others = SCHEDULE_FIELDS.slice(1);
  if (blank(kind) || kind === 'flexible') {
    for (const k of others) if (has(job, k) && !(k === 'weekdays' && Array.isArray(job[k]) && !job[k].length)) set(k, ERR.when);
    return p;
  }
  if (!KINDS.includes(kind)) return { schedule_kind: ERR.when };
  for (const k of ['start_date', 'end_date']) if (has(job, k) && !isDate(job[k])) set(k, ERR.when);
  if (kind === 'once') {
    if (!has(job, 'start_date')) set('start_date', ERR.when);
    if (has(job, 'end_date')) set('end_date', ERR.when);
    if (Array.isArray(job.weekdays) ? job.weekdays.length : has(job, 'weekdays')) set('weekdays', ERR.when);
  } else if (kind === 'dates') {
    if (!has(job, 'start_date')) set('start_date', ERR.when);
    if (!has(job, 'end_date')) set('end_date', ERR.when);
  } else if (kind === 'weekly' && !(Array.isArray(job.weekdays) && job.weekdays.length)) {
    set('weekdays', ERR.days);
  }
  if (Array.isArray(job.weekdays) && job.weekdays.length) {
    const w = job.weekdays.map(Number);
    if (w.some((d) => !Number.isInteger(d) || d < 1 || d > 7) || new Set(w).size !== w.length) set('weekdays', ERR.days);
  }
  const start = has(job, 'start_date') && isDate(job.start_date) ? job.start_date : null;
  const end = has(job, 'end_date') && isDate(job.end_date) ? job.end_date : null;
  if (kind === 'dates' && start && end) {
    if (end <= start) set('end_date', ERR.order);
    else if (daysBetween(start, end) > 30) set('end_date', ERR.dates);
    else if (Array.isArray(job.weekdays) && job.weekdays.length
             && !runDays(start, end).some((d) => job.weekdays.map(Number).includes(d))) set('weekdays', ERR.outside);
  }
  if (kind === 'weekly' && start && end) {
    if (end < start) set('end_date', ERR.order);
    else if (daysBetween(start, end) > 366) set('end_date', ERR.weekly);
  }
  const s = has(job, 'start_time');
  const e = has(job, 'end_time');
  if (s !== e) set(s ? 'end_time' : 'start_time', ERR.when);
  else if (s && (minutes(job.start_time) === null || minutes(job.end_time) === null)) set('start_time', ERR.when);
  else if (s) {
    const shift = shiftMinutes(job);
    if (shift < 15 || shift > 720) set('end_time', ERR.shift);
  }
  const sameKind = !!stored && stored.schedule_kind === kind;
  const changed = (k) => !sameKind || (stored[k] ?? null) !== (job[k] ?? null);
  if (start && changed('start_date')) {
    if (start < today) set('start_date', ERR.past);
    else if (daysBetween(today, start) > 365) set('start_date', ERR.far);
  }
  if (end && changed('end_date')) {
    if (end < today) set('end_date', ERR.past);
    else if (kind === 'weekly' && !start && daysBetween(today, end) > 366) set('end_date', ERR.far);
  }
  return p;
}

const under18 = (job) => (Number(job && job.min_age) || 15) < 18;
const hasTimes = (job) => minutes(job && job.start_time) !== null && minutes(job && job.end_time) !== null;

/** True when a job open to under-18s asks for night work, a shift over 8 h or over 40 h a week (the server's youth_hours). */
export function youthClash(job) {
  if (!under18(job) || !hasTimes(job)) return false;
  const s = minutes(job.start_time);
  const e = minutes(job.end_time);
  return s < 360 || e > 1320 || e <= s || shiftMinutes(job) > 480 || (weekMinutes(job) || 0) > 2400;
}

const endsLate = (job) => {
  const s = minutes(job.start_time);
  const e = minutes(job.end_time);
  return e > 1200 || e <= s;
};
const isLong = (job) => shiftMinutes(job) > 420 || (weekMinutes(job) || 0) > 2100;

/** Allowed, but worth a note for under-18s still at school: ends after 20:00, over 7 h a day or 35 h a week. */
export function youthCaution(job) {
  if (!under18(job) || !hasTimes(job)) return false;
  return endsLate(job) || isLong(job);
}

/** The "Under 18?" notes that apply to this job, as i18n keys. */
export function youthNotes(job) {
  if (!under18(job)) return [];
  const notes = [];
  if (!hasTimes(job)) notes.push('u18.noTimes');
  else {
    if (endsLate(job)) notes.push('u18.evening');
    if (isLong(job)) notes.push('u18.long');
  }
  if (!matchesWhen(job, 'summer')) notes.push('u18.schoolYear');
  return notes;
}

const inSummer = (date) => isDate(date) && date.slice(5) >= SUMMER.from && date.slice(5) <= SUMMER.to;

/** Find work's When filter: 'weekend', 'afterschool' or 'summer'. */
export function matchesWhen(job, when) {
  if (!job || !KINDS.includes(job.schedule_kind)) return false;
  if (when === 'weekend') {
    const days = jobDays(job);
    return days.length > 0 && days.every((d) => d >= 6);
  }
  if (when === 'afterschool') {
    if (!hasTimes(job) || !jobDays(job).some((d) => d <= 5)) return false;
    const s = minutes(job.start_time);
    const e = minutes(job.end_time);
    return s >= 840 && e <= 1200 && e > s;
  }
  if (when === 'summer') {
    const kind = job.schedule_kind;
    if (kind === 'once') return inSummer(job.start_date);
    if (kind === 'dates' || kind === 'weekly') {
      return inSummer(job.start_date) && inSummer(job.end_date)
        && job.start_date.slice(0, 4) === job.end_date.slice(0, 4);
    }
  }
  return false;
}

/**
 * Find work's "Fits my week": true when the worker is free whenever the job
 * needs them. `availability` is a Set of codes like 'sat-am'. A flexible job
 * always fits; a job without a schedule never does. On each of the job's days
 * every part of the day the shift touches must be free (without times: at
 * least one part that day); a shift before 06:00, after 22:00 or overnight
 * never fits.
 */
export function fitsWeek(job, availability) {
  if (!job || !KINDS.includes(job.schedule_kind)) return false;
  if (job.schedule_kind === 'flexible') return true;
  const days = jobDays(job);
  if (!days.length) return false;
  const free = availability || new Set();
  const parts = Object.keys(PARTS);
  const isFree = (day, part) => free.has(`${DAY_CODES[day - 1]}-${part}`);
  if (!hasTimes(job)) return days.every((d) => parts.some((p) => isFree(d, p)));
  const s = minutes(job.start_time);
  const e = minutes(job.end_time);
  if (e <= s || s < PARTS.am[0] || e > PARTS.eve[1]) return false;
  const touched = parts.filter((p) => s < PARTS[p][1] && e > PARTS[p][0]);
  return days.every((d) => touched.every((p) => isFree(d, p)));
}
