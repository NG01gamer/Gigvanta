// Czech and English. Strings come from i18n/<lang>.json: a flat map of dotted
// keys to a string, a plural object ({one, few, many, other} in Czech,
// {one, other} in English) or a list of paragraphs. Placeholders are {name};
// params.count picks the plural form through Intl.PluralRules.
//
// Nothing here touches document or window at import time (node --test imports it).

export const LANGS = ['cs', 'en'];
const KEY = 'gv.lang';
const LOCALES = { cs: 'cs-CZ', en: 'en-GB' };

let lang = 'en';
let strings = {};
const listeners = new Set();
const warned = new Set();

/** The stored choice wins when valid; else cs/sk browsers get Czech, all others English. */
export function detectLang(stored, navigatorLanguages) {
  if (LANGS.includes(stored)) return stored;
  for (const l of navigatorLanguages || []) {
    if (/^(cs|sk)(\b|[-_])/i.test(String(l || ''))) return 'cs';
  }
  return 'en';
}

export function getLang() { return lang; }

/** The BCP 47 locale for Intl formatting. */
export function getLocale() { return LOCALES[lang] || 'en-GB'; }

/** Uses these strings for `l` from now on (loadLang, and tests). */
export function useStrings(l, dict) {
  lang = LANGS.includes(l) ? l : 'en';
  strings = dict || {};
}

async function fetchStrings(l) {
  const r = await fetch(`i18n/${l}.json`, { cache: 'no-cache' });
  if (!r.ok) throw new Error(`i18n/${l}.json: ${r.status}`);
  return r.json();
}

export async function loadLang(l) {
  useStrings(l, await fetchStrings(l));
}

function fill(s, params) {
  if (!params) return s;
  return s.replace(/\{(\w+)\}/g, (m, name) => {
    if (!(name in params) || params[name] === null || params[name] === undefined) return m;
    const v = params[name];
    return typeof v === 'number' ? new Intl.NumberFormat(getLocale()).format(v) : String(v);
  });
}

function lookup(key) {
  if (Object.prototype.hasOwnProperty.call(strings, key)) return strings[key];
  if (!warned.has(`${lang}:${key}`)) {
    warned.add(`${lang}:${key}`);
    console.warn(`i18n: no text for "${key}" (${lang})`);
  }
  return undefined;
}

/** True when the loaded strings have `key` (no warning when they don't). */
export function hasText(key) {
  return Object.prototype.hasOwnProperty.call(strings, key);
}

/** t(key, params?) -> string. A missing key returns the key itself. */
export function t(key, params) {
  const v = lookup(key);
  if (v === undefined) return key;
  if (typeof v === 'string') return fill(v, params);
  if (Array.isArray(v)) return fill(v.join('\n\n'), params);
  const count = params && typeof params.count === 'number' ? params.count : NaN;
  const form = Number.isNaN(count) ? 'other' : new Intl.PluralRules(getLocale()).select(count);
  return fill(v[form] ?? v.other, params);
}

/** A list of paragraphs (long-form guide and FAQ text). */
export function tList(key, params) {
  const v = lookup(key);
  if (v === undefined) return [key];
  return (Array.isArray(v) ? v : [t(key, params)]).map((p) => fill(p, params));
}

export function storedLang() {
  try { return localStorage.getItem(KEY); } catch { return null; }
}

/** Language change listeners; returns the unsubscribe function. */
export function onLangChange(cb) {
  listeners.add(cb);
  return () => listeners.delete(cb);
}

// Counts setLang() calls, so that only the last choice is applied.
let choice = 0;

/** Loads `l`, remembers it, sets <html lang> and tells the listeners. A language
 *  picked while an earlier one is still loading wins, whichever file arrives last. */
export async function setLang(l) {
  if (!LANGS.includes(l)) l = 'en';
  const mine = ++choice;
  const dict = await fetchStrings(l);
  if (mine !== choice) return;
  useStrings(l, dict);
  try { localStorage.setItem(KEY, l); } catch { /* the site works without storage */ }
  document.documentElement.lang = l;
  for (const cb of [...listeners]) cb(l);
}

/** At boot: the stored or browser language, loaded and applied (no listeners). */
export async function initLang() {
  const l = detectLang(storedLang(), navigator.languages || [navigator.language]);
  try {
    await loadLang(l);
  } catch (e) {
    if (l === 'en') throw e;
    await loadLang('en');
  }
  document.documentElement.lang = lang;
  return lang;
}
