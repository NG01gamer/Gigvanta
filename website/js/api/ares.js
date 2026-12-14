// ARES, the public Czech business register (https://ares.gov.cz), read in the
// moderator's browser for a company's IČO: the registered name, address, legal
// form and whether the business is still active, shown next to what the
// employer gave, so a company can be verified without ID files.
//
// The register allows browser calls (CORS *) and index.html's CSP lists it in
// connect-src. It is asked only when a moderator presses the button, at most
// once per IČO per page, without cookies or a referrer. Nothing it answers is
// stored or sent anywhere; a sole trader's (OSVČ) seat can be a home address,
// so it is only shown. When the register can't be reached (offline, blocked,
// rate-limited), the page keeps the plain link to the register's own page
// (aresLink in api/moderation.js).
import { fold } from '../core/jobFilter.js';

export const ARES_API = 'https://ares.gov.cz/ekonomicke-subjekty-v-be/rest/ekonomicke-subjekty/';
const TIMEOUT_MS = 10000;

// The legal forms an employer here is likely to have (ARES code list
// "PravniForma"); any other code is shown as its number.
export const LEGAL_FORMS = {
  101: { cs: 'Fyzická osoba podnikající (OSVČ)', en: 'Sole trader (OSVČ)' },
  111: { cs: 'Veřejná obchodní společnost', en: 'General partnership (v.o.s.)' },
  112: { cs: 'Společnost s ručením omezeným', en: 'Limited liability company (s.r.o.)' },
  113: { cs: 'Komanditní společnost', en: 'Limited partnership (k.s.)' },
  118: { cs: 'Nadační fond', en: 'Endowment fund' },
  121: { cs: 'Akciová společnost', en: 'Joint-stock company (a.s.)' },
  141: { cs: 'Obecně prospěšná společnost', en: 'Public benefit company (o.p.s.)' },
  325: { cs: 'Organizační složka státu', en: 'State organisational unit' },
  331: { cs: 'Příspěvková organizace', en: 'Subsidised organisation' },
  421: { cs: 'Odštěpný závod zahraniční právnické osoby', en: 'Branch of a foreign company' },
  701: { cs: 'Sdružení (svaz, spolek, společnost, klub ap.)', en: 'Association' },
  706: { cs: 'Spolek', en: 'Association (spolek)' },
  801: { cs: 'Obec nebo městská část', en: 'Municipality or city district' },
  804: { cs: 'Kraj', en: 'Region' },
};

/** The name of legal form `code` in `lang` ('cs' | 'en'), or null for a code not in the list. */
export function legalFormName(code, lang = 'cs') {
  const f = LEGAL_FORMS[String(code ?? '').trim()];
  return f ? (f[lang] || f.cs) : null;
}

const text = (v) => (typeof v === 'string' && v.trim() ? v.trim() : null);

/**
 * parseAres(json) -> {ico, name, address, legalForm, founded, ended, active} from the register's
 * answer for one business, or null when it isn't one. `active` is false once the business has an
 * end date (datumZaniku) or its main register says it has ended.
 */
export function parseAres(json) {
  if (!json || typeof json !== 'object' || Array.isArray(json)) return null;
  const name = text(json.obchodniJmeno);
  const ico = text(json.ico);
  if (!name || !ico) return null;
  const seat = json.sidlo && typeof json.sidlo === 'object' ? json.sidlo : {};
  const regs = json.seznamRegistraci && typeof json.seznamRegistraci === 'object' ? json.seznamRegistraci : {};
  const primary = text(json.primarniZdroj);
  const key = primary ? `stavZdroje${primary[0].toUpperCase()}${primary.slice(1).toLowerCase()}` : null;
  const state = text(key && regs[key]) || text(regs.stavZdrojeRes) || text(regs.stavZdrojeVr);
  const ended = text(json.datumZaniku);
  return {
    ico,
    name,
    address: text(seat.textovaAdresa),
    legalForm: text(String(json.pravniForma ?? '')),
    founded: text(json.datumVzniku),
    ended,
    active: !ended && (state === null || state === 'AKTIVNI'),
  };
}

// Legal-form words a name may carry or leave out ("Firma s.r.o." is "Firma").
const FORM_WORDS = /\b(spol\s*s\s*r\s*o|s\s*r\s*o|a\s*s|v\s*o\s*s|k\s*s|o\s*p\s*s|z\s*s|z\s*u|se|ltd|gmbh|inc)\b/g;

/** A business name reduced for comparing: folded, without punctuation or legal-form words. */
export function nameKey(name) {
  return fold(name).replace(/&/g, ' a ').replace(/[^\p{L}\p{N}]+/gu, ' ')
    .replace(FORM_WORDS, ' ').replace(/\s+/g, ' ').trim();
}

/** Whether the name the employer gave matches the registered one (case, accents and legal form aside). */
export function namesMatch(given, registered) {
  const a = nameKey(given);
  const b = nameKey(registered);
  return !!a && a === b;
}

const asked = new Map();

/**
 * aresLookup(ico, {signal?}) -> {found: true, entity} | {found: false} (the register has no such
 * IČO). Throws when the register can't be reached or answers anything else; a failed ask is
 * tried again next time, a good one is kept for the page.
 */
export function aresLookup(ico, { signal, fetchFn = globalThis.fetch } = {}) {
  const v = String(ico ?? '').replace(/\s+/g, '');
  if (!/^\d{8}$/.test(v)) return Promise.reject(new Error('not an IČO'));
  if (!asked.has(v)) {
    const p = ask(v, fetchFn).catch((err) => { asked.delete(v); throw err; });
    asked.set(v, p);
  }
  const p = asked.get(v);
  if (!signal) return p;
  return new Promise((resolve, reject) => {
    if (signal.aborted) { reject(signal.reason || abortError()); return; }
    signal.addEventListener('abort', () => reject(signal.reason || abortError()), { once: true });
    p.then(resolve, reject);
  });
}

function abortError() {
  const e = new Error('aborted');
  e.name = 'AbortError';
  return e;
}

async function ask(ico, fetchFn) {
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(), TIMEOUT_MS);
  try {
    const res = await fetchFn(`${ARES_API}${ico}`, {
      method: 'GET', mode: 'cors', credentials: 'omit', referrerPolicy: 'no-referrer',
      headers: { Accept: 'application/json' }, signal: stop.signal,
    });
    if (res.status === 404) return { found: false };
    if (!res.ok) throw new Error(`ARES answered ${res.status}`);
    const entity = parseAres(await res.json());
    if (!entity) throw new Error('ARES answered something else');
    return { found: true, entity };
  } finally {
    clearTimeout(timer);
  }
}

/** Forgets every answer (tests). */
export function forgetAres() {
  asked.clear();
}
