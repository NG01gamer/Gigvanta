// Find work's search, filters, sort and their place in the address (#/jobs?…).
// The search folds accents and case like the app (NFKD, marks removed).
//
// Nothing here touches document or window at import time (node --test imports it).
import { t } from './i18n.js';
import {
  CATEGORIES, DISTRICTS, OUTSIDE_PRAGUE, ELSEWHERE, ONLINE, DURATION_KINDS, EXPERIENCE_LEVELS,
  categorySlug, categoryFromSlug, categoryLabel, locationLabel, payParts,
} from './format.js';
import { matchesWhen, fitsWeek, lastDay, pragueToday } from './schedule.js';

/** Find work's When values, in the order the address and the summary list them. */
export const WHEN = ['weekend', 'afterschool', 'summer'];

/** 'Hlídání PSA' -> 'hlidani psa' */
export function fold(s) {
  return String(s ?? '').normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
}

const terms = (q) => fold(q).split(/\s+/).filter(Boolean);

/** The skills of a profile, as "Matches my skills" uses them: split on commas, folded, at least 2 characters. */
export function skillItems(skills) {
  return String(skills ?? '').split(',').map((x) => fold(x.trim())).filter((x) => x.length >= 2);
}

const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/**
 * True when one of the profile's skills appears as a whole word or phrase in
 * the job's skills or title (folded like search). Letters and digits are word
 * characters; anything else (spaces, _, +, -, …) is a boundary.
 */
export function skillMatch(profileSkills, job) {
  if (!job) return false;
  const hay = fold(`${job.skills ?? ''}\n${job.title ?? ''}`);
  return skillItems(profileSkills).some((item) => new RegExp(
    `(^|[^\\p{L}\\p{N}])${escapeRe(item)}($|[^\\p{L}\\p{N}])`, 'u',
  ).test(hay));
}
const ONE_OFF = ['hours', 'day'];

// The location filter: a stored place, or an area ('prague' = any Praha N,
// 'outside' = any place outside Prague).
const AREAS = { prague: DISTRICTS, outside: OUTSIDE_PRAGUE };
const area = (loc) => (Object.hasOwn(AREAS, loc) ? AREAS[loc] : null);
// loc=1..10 (Praha N, as links always had it), loc=prague|outside, and a readable
// slug for each other place: 'plzen', 'usti-nad-labem', 'elsewhere', 'online'.
const placeSlug = (p) => (p === ELSEWHERE ? 'elsewhere' : fold(p).replace(/\s+/g, '-'));
const LOC_SLUGS = new Map([
  ...DISTRICTS.map((d, i) => [d, String(i + 1)]),
  ...Object.keys(AREAS).map((a) => [a, a]),
  ...[...OUTSIDE_PRAGUE, ONLINE].map((p) => [p, placeSlug(p)]),
]);
const LOC_FROM_SLUG = new Map([...LOC_SLUGS].map(([value, slug]) => [slug, value]));

function inLocation(job, loc) {
  const places = area(loc);
  return places ? places.includes(job.location) : job.location === loc;
}

/**
 * f = {q, category (stored value), location (a stored place, or 'prague' / 'outside'), remote,
 *      duration, oneOff, experience, payType, minPay, maxAge, when: ['weekend'|'afterschool'|'summer'],
 *      fit, mySkills}
 * ctx = {hiddenCategories: Set, reportedJobIds: Set, today: 'YYYY-MM-DD' (Prague's today by default),
 *        availability: Set of codes like 'sat-am' | null (never set: `fit` is ignored),
 *        mySkills: the profile's skills ('' or none usable: `mySkills` is ignored)}
 * Jobs whose last day has passed are left out (the server closes them at night).
 */
export function filterJobs(jobs, f = {}, ctx = {}) {
  const words = terms(f.q);
  const hidden = ctx.hiddenCategories || new Set();
  const reported = ctx.reportedJobIds || new Set();
  const today = ctx.today || pragueToday();
  const when = whenList(f.when);
  const fit = f.fit && ctx.availability ? ctx.availability : null;
  const mySkills = f.mySkills && skillItems(ctx.mySkills).length ? ctx.mySkills : null;
  return jobs.filter((j) => {
    if (hidden.has(j.category) || reported.has(j.id)) return false;
    const last = lastDay(j);
    if (last && last < today) return false;
    if (!when.every((w) => matchesWhen(j, w))) return false;
    if (fit && !fitsWeek(j, fit)) return false;
    if (mySkills && !skillMatch(mySkills, j)) return false;
    if (f.category && j.category !== f.category) return false;
    if (f.location && !inLocation(j, f.location)) return false;
    if (f.remote && !j.remote && j.location !== ONLINE) return false;
    if (f.duration && j.duration_kind !== f.duration) return false;
    if (f.oneOff && !ONE_OFF.includes(j.duration_kind)) return false;
    if (f.experience && j.experience_level !== f.experience) return false;
    if (f.payType && j.payment_type !== f.payType) return false;
    if (f.minPay && !(Number(j.payment) >= f.minPay)) return false;
    if (f.maxAge && (Number(j.min_age) || 15) > f.maxAge) return false;
    if (words.length) {
      // The category counts as well, as stored (English) and as shown: a job filed
      // under Programming is found by "programming" or "programování".
      const hay = fold([j.title, j.description, j.skills, j.employer_name, j.category,
                        j.category ? categoryLabel(j.category) : ''].filter(Boolean).join('\n'));
      if (!words.every((w) => hay.includes(w))) return false;
    }
    return true;
  });
}

const time = (j) => {
  const v = Date.parse(j.created_at);
  return Number.isNaN(v) ? 0 : v;
};
const hasPay = (j) => (j.payment_type === 'hourly' || j.payment_type === 'fixed')
  && j.payment !== null && j.payment !== undefined && Number.isFinite(Number(j.payment));
// Pay sorts: hourly rates first, then fixed prices, then jobs without pay.
const payGroup = (j) => (!hasPay(j) ? 2 : j.payment_type === 'hourly' ? 0 : 1);

/** sortJobs(jobs, 'newest'|'pay_desc'|'pay_asc') -> a sorted copy. Ties go newest first. */
export function sortJobs(jobs, how = 'newest') {
  const out = [...jobs];
  const newest = (a, b) => time(b) - time(a);
  if (how === 'pay_desc' || how === 'pay_asc') {
    const dir = how === 'pay_desc' ? -1 : 1;
    out.sort((a, b) => (payGroup(a) - payGroup(b))
      || (payGroup(a) < 2 ? dir * (Number(a.payment) - Number(b.payment)) : 0)
      || newest(a, b));
  } else {
    out.sort(newest);
  }
  return out;
}

/** Known When values only, each once, in the order of WHEN. */
const whenList = (list) => WHEN.filter((w) => Array.isArray(list) && list.includes(w));

const positive = (v) => {
  const n = Number(v);
  return v !== null && v !== '' && Number.isFinite(n) && n > 0 ? n : null;
};

/**
 * #/jobs?q=&cat=<slug>&loc=1..10|prague|outside|<place slug>|elsewhere|online&remote=1&dur=&oneoff=1&exp=
 *   &pay=hourly|fixed&min=&age=&when=weekend,afterschool,summer&fit=1&myskills=1 -> f
 */
export function filtersFromQuery(q) {
  const f = {};
  const s = (q.get('q') || '').trim();
  if (s) f.q = s;
  const cat = categoryFromSlug(q.get('cat'));
  if (cat) f.category = cat;
  const loc = LOC_FROM_SLUG.get(q.get('loc'));
  if (loc) f.location = loc;
  if (q.get('remote') === '1') f.remote = true;
  if (DURATION_KINDS.includes(q.get('dur'))) f.duration = q.get('dur');
  if (q.get('oneoff') === '1') f.oneOff = true;
  if (EXPERIENCE_LEVELS.includes(q.get('exp'))) f.experience = q.get('exp');
  if (['hourly', 'fixed'].includes(q.get('pay'))) f.payType = q.get('pay');
  const min = positive(q.get('min'));
  if (min) f.minPay = min;
  const age = q.get('age');
  if (/^\d{2}$/.test(age || '') && Number(age) >= 15 && Number(age) <= 99) f.maxAge = Number(age);
  const when = whenList((q.get('when') || '').split(','));
  if (when.length) f.when = when;
  if (q.get('fit') === '1') f.fit = true;
  if (q.get('myskills') === '1') f.mySkills = true;
  return f;
}

/** f -> URLSearchParams, in a fixed order, leaving out what isn't set. */
export function filtersToQuery(f = {}) {
  const q = new URLSearchParams();
  if (f.q && String(f.q).trim()) q.set('q', String(f.q).trim());
  if (f.category && CATEGORIES.includes(f.category)) q.set('cat', categorySlug(f.category));
  if (LOC_SLUGS.has(f.location)) q.set('loc', LOC_SLUGS.get(f.location));
  if (f.remote) q.set('remote', '1');
  if (DURATION_KINDS.includes(f.duration)) q.set('dur', f.duration);
  if (f.oneOff) q.set('oneoff', '1');
  if (EXPERIENCE_LEVELS.includes(f.experience)) q.set('exp', f.experience);
  if (f.payType === 'hourly' || f.payType === 'fixed') q.set('pay', f.payType);
  if (positive(f.minPay)) q.set('min', String(f.minPay));
  if (f.maxAge) q.set('age', String(f.maxAge));
  const when = whenList(f.when);
  if (when.length) q.set('when', when.join(','));
  if (f.fit) q.set('fit', '1');
  if (f.mySkills) q.set('myskills', '1');
  return q;
}

/** "Remote only · Hourly rate from 200 Kč/h", or "No filters". */
export function filterSummary(f = {}) {
  const parts = [];
  if (f.q && String(f.q).trim()) parts.push(t('jobs.sum.search', { q: String(f.q).trim() }));
  if (f.category) parts.push(categoryLabel(f.category));
  if (f.location) parts.push(area(f.location) ? t(`jobs.loc.${f.location}`) : locationLabel(f.location));
  if (f.remote) parts.push(t('jobs.sum.remote'));
  if (f.duration) parts.push(t(`duration.${f.duration}`));
  if (f.oneOff) parts.push(t('jobs.sum.oneOff'));
  if (f.experience) parts.push(t(`experience.${f.experience}`));
  const amount = f.minPay ? payParts(f.minPay, f.payType || 'fixed').number : null;
  if (f.payType === 'hourly') parts.push(amount ? t('jobs.sum.hourlyFrom', { amount }) : t('jobs.sum.hourly'));
  else if (f.payType === 'fixed') parts.push(amount ? t('jobs.sum.fixedFrom', { amount }) : t('jobs.sum.fixed'));
  else if (amount) parts.push(t('jobs.sum.payFrom', { amount }));
  if (f.maxAge) parts.push(t('jobs.sum.age', { age: f.maxAge }));
  for (const w of whenList(f.when)) parts.push(t(`jobs.when.${w}`));
  if (f.fit) parts.push(t('jobs.fit'));
  if (f.mySkills) parts.push(t('jobs.mySkills'));
  return parts.length ? parts.join(' · ') : t('jobs.sum.none');
}

/** Up to n other jobs: same category first, then same place; newest first within each. */
export function similarJobs(job, all, n = 4) {
  const rank = (j) => (j.category === job.category ? 0 : j.location && j.location === job.location ? 1 : 2);
  return sortJobs(all.filter((j) => j.id !== job.id && rank(j) < 2), 'newest')
    .sort((a, b) => rank(a) - rank(b))
    .slice(0, n);
}
