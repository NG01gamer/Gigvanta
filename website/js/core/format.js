// How numbers, places, durations, times, ages and categories read on screen.
// Functions that take `lang` work in that language whatever is loaded (the
// words they need live here); the others use the loaded strings through t().
//
// Nothing here touches document or window at import time (node --test imports it).
import { t, getLang } from './i18n.js';

const NNBSP = ' ';
const NBSP = ' ';

/** The 11 stored categories, in order (ui-reference §3). The stored value stays English. */
export const CATEGORIES = [
  'Tutoring', 'Programming', 'Graphic design', 'Pet sitting', 'Gardening', 'Photography',
  'Event assistance', 'Retail assistance', 'Social media management', 'Freelancing', 'Household assistance',
];
const SLUGS = [
  'tutoring', 'programming', 'graphic-design', 'pet-sitting', 'gardening', 'photography',
  'event-assistance', 'retail-assistance', 'social-media', 'freelancing', 'household-assistance',
];
export const DISTRICTS = Array.from({ length: 10 }, (_, i) => `Praha ${i + 1}`);
// Places outside Prague: thirteen cities, then "elsewhere in Czechia". Stored in
// Czech as they read (the server's jobs_location_canonical), so older apps show them.
export const ELSEWHERE = 'Jinde v ČR';
export const ONLINE = 'Online';
export const OUTSIDE_PRAGUE = [
  'Brno', 'Ostrava', 'Plzeň', 'Liberec', 'Olomouc', 'České Budějovice', 'Hradec Králové',
  'Ústí nad Labem', 'Pardubice', 'Zlín', 'Jihlava', 'Karlovy Vary', 'Kladno', ELSEWHERE,
];
/** Every location a job can have, in the order the lists show them. */
export const LOCATIONS = [...DISTRICTS, ...OUTSIDE_PRAGUE, ONLINE];
/** The lists' groups: Prague, outside Prague, Online. */
export const LOCATION_GROUPS = [
  { key: 'prague', places: DISTRICTS },
  { key: 'outside', places: OUTSIDE_PRAGUE },
  { key: 'online', places: [ONLINE] },
];
export const DURATION_KINDS = ['hours', 'day', 'days', 'ongoing'];
export const EXPERIENCE_LEVELS = ['none', 'some', 'experienced'];

const WORDS = {
  en: {
    hourly: 'Kč/h', fixed: 'Kč fixed',
    justNow: 'just now', min: (n) => `${n} min ago`, h: (n) => `${n} h ago`, yesterday: 'yesterday',
    d: (n) => `${n} d ago`, memberSince: (s) => `Member since ${s}`,
  },
  cs: {
    hourly: 'Kč/h', fixed: 'Kč celkem',
    justNow: 'právě teď', min: (n) => `před ${n} min`, h: (n) => `před ${n} h`, yesterday: 'včera',
    d: (n) => (n === 1 ? 'před 1 dnem' : `před ${n} dny`), memberSince: (s) => `Členem od ${s}`,
  },
};
const LOCALE = { en: 'en-GB', cs: 'cs-CZ' };
const words = (lang) => WORDS[lang] || WORDS[getLang()] || WORDS.en;
const locale = (lang) => LOCALE[lang] || LOCALE[getLang()] || 'en-GB';

/** 1500 -> "1 500" (narrow no-break spaces), 350.5 -> "350,5"; no decimals when whole. */
function payNumber(amount) {
  const n = Number(amount);
  if (!Number.isFinite(n)) return '';
  const [int, frac] = Math.abs(n).toFixed(2).split('.');
  const grouped = int.replace(/\B(?=(\d{3})+(?!\d))/g, NNBSP);
  const dec = frac.replace(/0+$/, '');
  return `${n < 0 ? '-' : ''}${grouped}${dec ? `,${dec}` : ''}`;
}

/** payParts(1500, 'hourly', 'en') -> {number: '1 500', unit: 'Kč/h'} */
export function payParts(amount, type, lang = getLang()) {
  const w = words(lang);
  return { number: payNumber(amount), unit: type === 'hourly' ? w.hourly : w.fixed };
}

/** The number, a no-break space, then the unit. */
export function payText(amount, type, lang = getLang()) {
  const p = payParts(amount, type, lang);
  return `${p.number}${NBSP}${p.unit}`;
}

/** A stored location as it reads: "Jinde v ČR" and "Online" in the loaded language, the rest as stored. */
export function locationLabel(stored) {
  if (stored === ELSEWHERE) return t('location.elsewhere');
  if (stored === ONLINE) return t('location.online');
  return String(stored ?? '');
}

/** 'prague' -> "Prague", 'outside' -> "Outside Prague", 'online' -> "Online". */
export function locationGroupLabel(key) {
  return t(`location.group.${key}`);
}

/**
 * "Praha 2 · Remote possible", "Praha 2", "Remote" or "In person" (long: "Can be done remotely").
 * An Online job is just "Online".
 */
export function placeText(job, { long = false } = {}) {
  if (job && job.location === ONLINE) return locationLabel(ONLINE);
  const where = job && job.location ? locationLabel(job.location) : '';
  const remote = !!(job && job.remote);
  if (where) return remote ? `${where} · ${t(long ? 'job.remoteLong' : 'job.remotePossible')}` : where;
  return t(remote ? 'job.remote' : 'job.inPerson');
}

/** "One day (Saturday)", or either part alone. */
export function durationText(job) {
  const kind = job && DURATION_KINDS.includes(job.duration_kind) ? t(`duration.${job.duration_kind}`) : '';
  const detail = job && job.duration ? String(job.duration).trim() : '';
  if (kind && detail) return `${kind} (${detail})`;
  return kind || detail;
}

/** Full date and time, "17 Nov 2026, 15:00". */
export function dateTimeText(iso, lang = getLang()) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return new Intl.DateTimeFormat(locale(lang), {
    day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit',
  }).format(d);
}

/** A calendar date ("2026-12-07") written out: "7 December 2026", "7. prosince 2026". */
export function longDate(isoDate, lang = getLang()) {
  const d = new Date(`${String(isoDate).slice(0, 10)}T00:00:00Z`);
  if (Number.isNaN(d.getTime())) return '';
  return new Intl.DateTimeFormat(locale(lang), { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' }).format(d);
}

const dayNumber = (d) => Math.round(new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime() / 864e5);

/** "just now", "5 min ago", "3 h ago" (today), "yesterday", "3 d ago" (< 14 days), then the date. */
export function relativeTime(iso, now = new Date(), lang = getLang()) {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  const w = words(lang);
  const secs = Math.max(0, (now.getTime() - d.getTime()) / 1000);
  const days = dayNumber(now) - dayNumber(d);
  if (secs < 60) return w.justNow;
  if (secs < 3600) return w.min(Math.floor(secs / 60));
  if (days <= 0) return w.h(Math.floor(secs / 3600));
  if (days === 1) return w.yesterday;
  if (days < 14) return w.d(days);
  return dateTimeText(d, lang);
}

/** "Member since November 2026" / "Členem od listopadu 2026" (Czech needs the genitive month). */
export function memberSince(iso, lang = getLang()) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  let text;
  if (lang === 'cs') {
    // Formatting with the day gives the genitive ("7. listopadu 2026"); then the day is dropped.
    const parts = new Intl.DateTimeFormat('cs-CZ', { day: 'numeric', month: 'long', year: 'numeric' }).formatToParts(d);
    const i = parts.findIndex((p) => p.type === 'month');
    text = parts.slice(i).map((p) => p.value).join('').trim();
  } else {
    text = new Intl.DateTimeFormat(locale(lang), { month: 'long', year: 'numeric' }).format(d);
  }
  return words(lang).memberSince(text);
}

/** The current calendar year in Prague. */
export function pragueYear(now = new Date()) {
  return Number(new Intl.DateTimeFormat('en', { timeZone: 'Europe/Prague', year: 'numeric' }).format(now));
}

/** Year-only and conservative: Prague year − birth year − 1. */
export function ageFromBirthYear(y, now = new Date()) {
  return pragueYear(now) - Number(y) - 1;
}

// Pre-brand avatar colours and the Gigvanta tone each becomes
// (qml/components/Avatar.qml). Keys are lower-case #rrggbb.
const LEGACY_COLORS = {
  '#7955f5': '#7A8B2E', '#4f7cf5': '#5F7480', '#2fbf71': '#6E8C78',
  '#f5a623': '#B8862E', '#e5484d': '#B06F4F', '#b967ff': '#8A6A55',
  '#20b4e8': '#4F7F7A', '#e17aa0': '#B0925A', '#58c7a3': '#5B7A3C',
  '#4f7cac': '#5F7480',
};

export function brandColor(hex) {
  return LEGACY_COLORS[String(hex || '').toLowerCase()] || hex;
}

/** 'Social media management' -> 'social-media'. Unknown values become a lower-case, hyphenated form. */
export function categorySlug(stored) {
  const i = CATEGORIES.indexOf(stored);
  if (i >= 0) return SLUGS[i];
  return String(stored || '').trim().toLowerCase().replace(/\s+/g, '-');
}

/** The stored category from its URL slug, or null. */
export function categoryFromSlug(slug) {
  const i = SLUGS.indexOf(slug);
  return i >= 0 ? CATEGORIES[i] : null;
}

/** The translated label; an unknown (older) value is shown as it is. */
export function categoryLabel(stored) {
  const i = CATEGORIES.indexOf(stored);
  return i >= 0 ? t(`category.${SLUGS[i]}`) : String(stored || '');
}
