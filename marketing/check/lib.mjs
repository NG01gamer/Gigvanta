// The fact and quality checks, as functions (check/check.mjs runs them from
// the command line, worker/generate.mjs on every advertisement it makes).
// Each returns { ok: [messages], fails: [messages] }.
//
// Facts: every fact in src/facts.json is backed by the live site's text
// (website/i18n), and every number it says is in that text. Concepts: every
// line of an ad is one of the phrasings of the fact it names, in a slot that
// may use that fact; the hook is one of the library's, or a Claude API hook
// in an approved shape (hookShape: one approved phrasing of its facts split
// over two lines exactly as written, a short question that only echoes the
// whole approved sentence answering it, or two whole approved sentences),
// with no word but small ones that its facts don't say, stored so that its
// lines joined with a space (captions, title, voice-over) read as they do on
// screen; the hook speaks to the side the ad speaks to; nothing says a word
// from the NEVER list. These
// checks hold an ad to approved words and shapes; they don't judge tone or
// how two true lines read together beyond the rules named here, and every ad
// still waits for an admin's approval before anything is published.
// Media: length, frame rate, size, codecs, loudness, no black or frozen
// stretch, captions and poster present.
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { TEMPLATES, SIZES, FPS, isStill } from '../src/templates/specs.mjs';
import { adSide, hookSide, srt as srtOf } from '../src/story.mjs';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const REPO = path.resolve(ROOT, '..');
export const LANGS = ['cs', 'en'];

export function loadFacts() {
  return JSON.parse(fs.readFileSync(path.join(ROOT, 'src/facts.json'), 'utf8'));
}

export function loadSite() {
  return Object.fromEntries(LANGS.map((l) => [l, JSON.parse(fs.readFileSync(path.join(REPO, `website/i18n/${l}.json`), 'utf8'))]));
}

const report = () => {
  const r = { ok: [], fails: [] };
  r.check = (cond, msg) => { (cond ? r.ok : r.fails).push(msg); return !!cond; };
  return r;
};
const merge = (into, from) => { into.ok.push(...from.ok); into.fails.push(...from.fails); return into; };
const flat = (v) => (Array.isArray(v) ? v.join(' ') : typeof v === 'object' && v ? Object.values(v).join(' ') : String(v ?? ''));
const words = (s) => String(s).split(' ').filter(Boolean);

/** Numbers and times a text says: '15', '22:00', '134.40'. */
export function numbersIn(text) {
  return String(text).match(/\d+(?:[:.,]\d+)?/g) || [];
}

/** The NEVER-list terms a text uses (matched at the start of a word, any case). */
export function neverHits(text, lang, facts, allows = []) {
  const low = String(text).toLowerCase();
  return facts.never[lang].filter((term) => {
    const t = term.toLowerCase();
    if (allows.some((a) => t.startsWith(a.toLowerCase()) || a.toLowerCase().startsWith(t))) return false;
    if (!/^[\p{L}\p{N}]/u.test(t)) return low.includes(t);
    const esc = t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    return new RegExp(`(?<![\\p{L}\\p{N}])${esc}`, 'u').test(low);
  });
}

/** The site text behind a fact, per language (its source keys joined). */
export function sourceText(facts, site, factId, lang) {
  const f = facts.facts[factId];
  return (f && f.sources ? f.sources : []).map((s) => flat(site[lang][s.key])).join(' ');
}

/** facts.json against the live site's text. */
export function checkFacts(facts, site) {
  const r = report();
  for (const [id, f] of Object.entries(facts.facts)) {
    for (const lang of LANGS) {
      const list = f[lang];
      r.check(Array.isArray(list) && list.length > 0, `${id}: has ${lang} phrasings`);
      if (f.kind !== 'disclosure') {
        r.check(f.sources.length > 0, `${id}: names its sources on the site`);
        for (const s of f.sources) {
          const exists = site[lang][s.key] !== undefined;
          r.check(exists, `${id} ${lang}: source key ${s.key} exists`);
          for (const p of s[lang] || []) {
            r.check(exists && flat(site[lang][s.key]).toLowerCase().includes(p.toLowerCase()), `${id} ${lang}: "${p}" is on the site (${s.key})`);
          }
        }
      }
      const body = sourceText(facts, site, id, lang);
      for (const p of list || []) {
        const hits = neverHits(p.text, lang, facts, f.allows || []);
        r.check(!hits.length, `${id} ${lang}: "${p.text}" uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
        r.check(!appOnPhone(p.text, lang), `${id} ${lang}: "${p.text}" puts no app on a phone`);
        for (const n of numbersIn(p.text)) r.check(body.includes(n), `${id} ${lang}: the number ${n} in "${p.text}" is in its sources`);
        for (const a of words(p.accent || '')) r.check(words(p.text).includes(a), `${id} ${lang}: accent "${a}" is a word of "${p.text}"`);
      }
    }
  }
  for (const h of facts.hooks) {
    r.check(h.facts.length > 0 && h.facts.every((f) => facts.facts[f] && !facts.facts[f].restricted && facts.facts[f].kind !== 'disclosure'),
      `hook ${h.id}: tied to facts (${h.facts.join(', ')})`);
    if (h.feature) r.check(!!facts.features[h.feature], `hook ${h.id}: its feature ${h.feature} exists`);
    for (const lang of LANGS) {
      const lines = h[lang] || [];
      r.check(lines.length === 2, `hook ${h.id} ${lang}: two lines`);
      const body = h.facts.map((f) => sourceText(facts, site, f, lang)).join(' ');
      const text = lines.map((l) => l.text).join(' ');
      const hits = neverHits(text, lang, facts);
      r.check(!hits.length, `hook ${h.id} ${lang}: uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
      r.check(!appOnPhone(text, lang), `hook ${h.id} ${lang}: puts no app on a phone`);
      for (const n of numbersIn(text)) r.check(body.includes(n), `hook ${h.id} ${lang}: the number ${n} is in its facts' sources`);
      for (const l of lines) for (const a of words(l.accent || '')) r.check(words(l.text).includes(a), `hook ${h.id} ${lang}: accent "${a}" is a word of "${l.text}"`);
    }
  }
  for (const [id, f] of Object.entries(facts.features)) {
    r.check(!!facts.facts[f.line] && !!facts.facts[f.sub], `feature ${id}: its facts exist`);
  }
  r.check(facts.url === 'gigvanta.eu', 'the call to action points at gigvanta.eu');
  return r;
}

const QUOTES = /["“”„«»‚‘’']/;

// Words that carry no claim of their own: articles, pronouns, prepositions,
// conjunctions, "is"/"do" and question words. Every other word of a Claude
// API hook must come from its facts. Negations and quantities ("no", "never",
// "every", "most", "jen") are not here: they change what a fact says. Nor are
// the verbs a question opens with (need, want, looking; potřebujete, chcete,
// hledáte, máte): they say whom the ad speaks to and what that reader wants
// ("Need a job? / Post a job in a minute" tells a job seeker to post a job;
// "Potřebujete mladé od 15 let?" speaks to someone hiring teenagers), so they
// too must come from the facts: a library hook's question line brings them
// ("Hledáte brigádu?"). Nor a Czech word that marks a gender ("ten", "ta").
// Nor "už" or "jsou"/"být": "Už v telefonu?" hints at an app, and "Jsou
// zdarma?" asks about something the hook never names. A question may still
// leave one out of its echo when a library hook of the answer's fact says it
// (FRAME_WORDS: "Brigáda už od 15 let?" brings "Už od 15 let?").
export const SMALL_WORDS = {
  en: new Set(('a an the and or but of to for in on at by with from as your you yours it its is are be do does can '
    + 'what who how when where why which this that there here so if').split(' ')),
  cs: new Set(('a i ale nebo či že v ve na do z ze s se k ke o u po pro při za od jak kde kdy co kdo proč který která které '
    + 'to tak si vám vás váš vaše vaši vy je').split(' ')),
};

const FRAME_WORDS = { en: new Set(), cs: new Set(['už', 'jsou', 'být']) };

// The small words that join, place or open what a sentence says:
// prepositions, conjunctions and the words that open a clause ("from"/"to",
// "od"/"do", "and"/"or", "who"/"when", "kdo"/"kdy"). A question keeps them:
// it may use one only where its answer does, inside the run of words it
// echoes ("Do 15 let?", under 15, does not echo "Brigády pro mladé od 15
// let", from 15), and they are never all it says ("Od?").
const LINK_WORDS = {
  en: new Set('and or but of to for in on at by with from as so if when where who which that how'.split(' ')),
  cs: new Set('a i ale nebo či že v ve na do z ze s k ke o u po pro při za od kdy kde kdo jak který která které'.split(' ')),
};
// The words that open a clause inside a sentence. A question may not be the
// rest of such a clause without the word that opens it: "The employer
// replies?" lifts "the employer replies" out of "See when the employer
// replies", which promises no reply.
const CLAUSE_WORDS = {
  en: new Set('when where who which that how if whether'.split(' ')),
  cs: new Set('kdy kde kdo jak který která které že zda jestli když'.split(' ')),
};

/** The words of a text, lower case: letters and digits, with inner apostrophes and hyphens ("doesn't", "under-18s", "e-mailem"). */
const wordsOf = (text) => String(text).toLowerCase().replace(/’/g, "'").match(/[\p{L}\p{N}]+(?:['-][\p{L}\p{N}]+)*/gu) || [];

// Czech endings of nouns, adjectives and pronouns (case, number and gender;
// sameWord lets only case and number change). No verb endings, so "Uložte" never becomes "Ulož" (ty instead of vy) and
// "přihlásil" (applied) never "přihlásí" (will apply); no comparative ("mladé",
// young, is not "mladší", younger) and no new word from the same root
// ("anglicky", in English, is not "Anglie", England).
const CS_ENDINGS = new Set(['', 'a', 'á', 'e', 'é', 'ě', 'i', 'í', 'o', 'u', 'ů', 'y', 'ý', 'em', 'ou', 'ám', 'ách', 'ami', 'ech', 'ích',
  'ími', 'ím', 'ým', 'ými', 'ých', 'ého', 'ému', 'ovi', 'ové', 'ům', 'mi']);
// Of those, the endings that give an adjective one gender in the singular
// (mladý, mladá, mladou, mladého, mladému). Approved copy is gender-neutral
// ("Brigády pro mladé", for young people), so a word never takes one of these
// in place of another ending, nor loses one: "Mladá od 15 let?" (a young
// woman) does not echo "mladé".
const CS_GENDERED = new Set(['ý', 'á', 'ou', 'ého', 'ému']);
// What may follow the "-l" of a Czech past tense: gender and number
// (přihlásil, přihlásila, přihlásilo, přihlásili, přihlásily). A word whose
// common stem ends in "-l" never trades its bare form for one of these, nor
// back: "Kdo se přihlásila?" does not echo "kdo se přihlásil".
const CS_PAST = new Set(['a', 'o', 'i', 'y']);

/**
 * The same word? English: the same form ("pay" is not "pays"). Czech: the same
 * stem, so a noun's or an adjective's case or number ending may change
 * (brigáda, brigády, brigádu; mladé, mladí), but not its start (zadejte is not
 * zadáte): at least four letters, and all but the last three of the longer
 * word, in common, and what differs on both sides is a noun or adjective
 * ending (CS_ENDINGS), never a verb's (nor a past tense's gender or number,
 * CS_PAST: přihlásil is not přihlásila; nor a present tense's number:
 * ukazuje is not ukazují), and never one that gives one gender in the
 * singular (CS_GENDERED: mladé is not mladá, mladý or mladou).
 */
function sameWord(a, b, lang) {
  if (a === b) return true;
  if (lang !== 'cs') return false;
  let i = 0;
  while (i < a.length && i < b.length && a[i] === b[i]) i++;
  const ta = a.slice(i), tb = b.slice(i);
  if (i < Math.max(4, Math.max(a.length, b.length) - 3) || !CS_ENDINGS.has(ta) || !CS_ENDINGS.has(tb)) return false;
  if (CS_GENDERED.has(ta) || CS_GENDERED.has(tb)) return false;
  if (a[i - 1] === 'l' && ((ta === '' && CS_PAST.has(tb)) || (tb === '' && CS_PAST.has(ta)))) return false;
  // Nor a present tense's number, the one verb ending that is also a noun's: ukazuje is not ukazují.
  if (a[i - 1] === 'j' && [ta, tb].sort().join() === 'e,í') return false;
  return true;
}

/**
 * The words of `text` that none of the named facts says: not in their
 * phrasings, not in a library hook built only on those facts, and not a small
 * word (SMALL_WORDS). Numbers are checked separately (numbersIn). Only the
 * approved phrasings count, not the site sentences they come from, whose
 * words can mean something else out of context ("pravidla platí na serveru":
 * the rules hold on the server; "platí" alone: pays).
 */
export function unbackedWords(text, factIds, lang, facts) {
  const ids = new Set(factIds || []);
  const vocab = new Set([
    ...[...ids].flatMap((id) => phr(facts, id, lang)),
    ...facts.hooks.filter((h) => h.facts.every((f) => ids.has(f))).flatMap((h) => (h[lang] || []).map((l) => l.text)),
  ].flatMap(wordsOf));
  const small = SMALL_WORDS[lang] || new Set();
  return wordsOf(text).filter((w) => !/^\d+$/.test(w) && !small.has(w) && !vocab.has(w) && ![...vocab].some((v) => sameWord(w, v, lang)));
}

/** The sentences of a text: split after ".", "!" or "?" (not after ":" or ",", which tie a limit to what follows). */
const sentencesOf = (text) => String(text).split(/(?<=[.!?])\s+/).map((t) => t.trim()).filter(Boolean);

// Words a question may not use: they would make it a claim of its own
// (every, never, no; každý, nikdy, žádný), and the brand, which only an
// approved phrasing names.
const CLAIM_WORDS = {
  en: (w) => /^(?:every|each|all|always|never|no|not|none|nobody|nothing|only|any|guaranteed?)$/.test(w) || w.includes("n't") || w.startsWith('gigvant'),
  cs: (w) => /^(?:každ|všech|všichn|vše|vždy|nikdy|žádn|jen|pouze|ani|gigvant)/.test(w) || (w.startsWith('ne') && w !== 'nebo'),
};

// Words that negate what follows them: a split's first line may not end on
// one, or the second line, which stays on screen, reads as the opposite claim
// ("Under 18: no / work between 22:00 and 6:00", "Zdarma. Bez / poplatků.").
// A Czech verb carries its own "ne-" ("nikdy / neplaťte" stays negative), so
// there only žádný, bez, ani and a lone "ne".
const NEGATES_NEXT = {
  en: (w) => /^(?:no|not|never|none|nobody|nothing|without)$/.test(w) || w.endsWith("n't"),
  cs: (w) => /^(?:žádn\p{L}*|bez|ani|ne)$/u.test(w),
};
// Words that negate the rest of their sentence, for a question's echo: those,
// and in Czech also "nikdy" and a word's own "ne-" (neplaťte, nechce).
const NEGATES_REST = {
  en: NEGATES_NEXT.en,
  cs: (w) => NEGATES_NEXT.cs(w) || w === 'nikdy' || (w.startsWith('ne') && w !== 'nebo'),
};

// Words whose reach is a whole line: put next to another fact's sentence, a
// sentence that says every or only can be read to cover it too ("Every job
// has a minimum age / Jobs for young people from 15": every job from 15).
const QUANTIFIERS = {
  en: (w) => /^(?:every|each|all|always|only|any)$/.test(w),
  cs: (w) => /^(?:každ|všech|všichn|vše|vždy|jen|pouze)/.test(w),
};

/**
 * Where the approved sentences of a hook come from. A fact's phrasing gives
 * its whole text (for a split, or a line of its own) and its sentences (for
 * a line of their own, or an answer); a one-word piece of a longer phrasing
 * ("Free." of "Free. No fees.") is not a sentence: it leans on whatever
 * stands next to it ("Hiring help? / Free.": free help). A library hook built
 * only on named facts gives only its whole text (for a split) and its
 * question line (to ask about one of its own facts): its lines are not
 * sentences of their own ("in a minute.", "No work after 22:00." lean on the
 * line before them). Each has a key that names it in both languages (a
 * fact's phrasings are parallel: the n-th Czech one says the n-th English
 * one), so sameHookSources can hold the two languages to the same.
 */
function hookSources(ids, lang, facts) {
  const out = [];
  for (const id of ids) {
    phr(facts, id, lang).forEach((t, n) => {
      const key = `${id}#${n}`;
      const parts = sentencesOf(t);
      const sentences = [{ text: t, key }];
      if (parts.length > 1) parts.forEach((p, i) => { if (wordsOf(p).length > 1) sentences.push({ text: p, key: `${key}.${i}` }); });
      out.push({ fact: id, key, text: t, sentences });
    });
  }
  for (const h of facts.hooks.filter((x) => x.facts.every((f) => ids.includes(f)))) {
    const lines = (h[lang] || []).map((l) => l.text);
    out.push({ hook: h, key: `hook:${h.id}`, text: lines.join(' '), sentences: [], question: lines[0] && lines[0].trim().endsWith('?') ? plain(lines[0]) : null });
  }
  return out;
}

/** A line as written, with the typographic apostrophe as a plain one and no outer spaces. */
const plain = (s) => String(s).replace(/’/g, "'").trim();
/** Without a final "." or "!": a line may add, drop or swap these at its end. A "?" stays: no statement becomes a question, and no question a statement. */
const unend = (s) => s.replace(/[.!]$/, '');
/** Is `line` the approved `text`, character for character, but for a final "." or "!"? */
const sameLine = (line, text) => unend(plain(line)) === unend(plain(text));

/**
 * Do lines a and b read together as `text`, character for character, capitals
 * included? Only the whitespace at the break may change, the line break may
 * stand for the ".", ",", ":" or ";" that falls there (never a "?" or "!":
 * "Hiring help / Free. No fees." drops the question and reads as free help),
 * and line 2 may add, drop or swap a final "." or "!" (sameLine). Returns the
 * mark the break stands for ('' for none), or null when they don't.
 */
function splitOf(text, a, b) {
  const t = plain(text), A = plain(a), B = plain(b);
  if (!A || !B || !t.startsWith(A)) return null;
  let rest = t.slice(A.length);
  let mark = '';
  if (/^\s/.test(rest)) rest = rest.trimStart();
  else if (/^[.,:;]\s/.test(rest) && !/[.,:;!?]$/.test(A)) { mark = rest[0]; rest = rest.slice(1).trimStart(); }
  else return null;
  return rest.length > 0 && sameLine(B, rest) ? mark : null;
}

/** Does a text say a time ("22:00")? */
const saysTime = (t) => /\d+:\d+/.test(t);

/**
 * A Claude API hook's shape. Approved words in a new order, or with new
 * punctuation, make new claims ("Pay directly / from Gigvanta.", "Free? /
 * No. Fees."), so a hook passes only as one of:
 *  - split: line 1, a space and line 2 are one whole approved phrasing, or one
 *    whole library hook built on its facts ("Post a job / in a minute."),
 *    character for character with the same capitals; only the whitespace at
 *    the break may change, the break may stand for a ".", ",", ":" or ";"
 *    there (not a "?" or "!"), and line 2 may add, drop or swap a final "." or
 *    "!". Line 1 may not end on a word that negates what follows (NEGATES_NEXT:
 *    "Under 18: no / work between 22:00 and 6:00"), nor on a one-word sentence
 *    after another sentence ("Hiring help? Free. / No fees."). Line 1 shows
 *    alone first, so a break inside a sentence may not put a negation
 *    (NEGATES_REST) on one line and a time on the other ("Under 18: no work /
 *    between 22:00 and 6:00": no work at all; "Je vám méně než 18? Po 22:00 /
 *    se nepracuje.": night work);
 *  - question: line 2 is a whole approved sentence of a named fact's phrasing
 *    (character for character; never a one-word piece such as "Free."), and
 *    line 1 one question, or a few, of at most five words in all, that only
 *    echoes it, each question on its own as well as all of them together
 *    (a viewer reads "Does it pay? To apply? / Never pay to apply" as "Does
 *    it pay?" answered "Never"): its words other than the small words that frame a question
 *    (SMALL_WORDS, which leave out the verbs a question opens with: not "Need
 *    a job? / Post a job in a minute") are a run of that phrasing's words,
 *    prepositions, conjunctions and clause words included (LINK_WORDS), and a
 *    number with the small word before it ("From 15? / Jobs for young people
 *    from 15", not "Do 15 let? / Brigády pro mladé od 15 let"), never the end
 *    of a clause without the word that opens it (CLAUSE_WORDS: not "The
 *    employer replies? / See when the employer replies"), and after a
 *    negation in that sentence (NEGATES_REST) a run to its end ("Pay to
 *    apply? / Never pay to apply", not "Does it pay? / Never pay to apply");
 *    a Czech noun's or adjective's case or number ending may change, never to
 *    a gender (sameWord), nothing else. Or line 1 is the question line of a
 *    library hook built on named facts that include the answer's fact
 *    ("Hledáte brigádu? / Bez poplatků."). Never "every", "never", "no" or the
 *    brand (CLAIM_WORDS);
 *  - two sentences: each line is a whole approved sentence of a named fact's
 *    phrasing (not a piece of a library hook, whose lines lean on each other,
 *    and not a one-word piece); a sentence that says every or only goes only
 *    with another of its own fact (QUANTIFIERS).
 * A whole sentence ends at ".", "!" or "?", so "no work between 22:00 and
 * 6:00" without its "Under 18:" is not one. `from` names the approved texts
 * the hook rests on, by key (hookSources), for sameHookSources. `lines` are
 * the two lines as they must be stored: captions, the YouTube title and the
 * voice-over join them with a space, so line 1 gets back the mark a split's
 * break stood for ("Help for a few hours," not "Help for a few hours": a few
 * hours a day), and the first of two sentences its full stop ("Start with a
 * few hours." not "Start with a few hours Free. No fees.": free hours).
 */
export function hookShape(lines, ids, lang, facts) {
  if (lines.length !== 2) return { ok: false, why: 'not two lines' };
  const [a, b] = lines.map((l) => plain(l));
  const wa = wordsOf(a), wb = wordsOf(b);
  if (!wa.length || !wb.length) return { ok: false, why: 'an empty line' };
  const sources = hookSources(ids, lang, facts);
  const whole = sources.map((s) => ({ s, mark: splitOf(s.text, a, b) })).filter((x) => x.mark !== null);
  if (whole.length) {
    const last = wa[wa.length - 1];
    if (NEGATES_NEXT[lang](last)) return { ok: false, why: `line 1 ends on "${last}", cut off from what it negates` };
    const parts = sentencesOf(a);
    if (parts.length > 1 && wordsOf(parts[parts.length - 1]).length === 1) {
      return { ok: false, why: `line 1 ends on the one-word sentence "${parts[parts.length - 1]}", which leans on the one before it` };
    }
    const mark = whole.some((x) => x.mark === '') ? '' : whole[0].mark;
    // A break inside a sentence: line 1, on screen alone first, may not hold a
    // negation whose time is on line 2, nor a time whose negation is.
    if (!/[.!?]$/.test(a + mark)) {
      const before = parts[parts.length - 1], after = sentencesOf(b)[0];
      const negates = (t) => wordsOf(t).some(NEGATES_REST[lang]);
      if ((negates(before) && saysTime(after)) || (saysTime(before) && negates(after))) {
        return { ok: false, why: 'the break parts a negation from the time that limits it' };
      }
    }
    return { ok: true, how: 'split', from: whole.map((x) => [x.s.key]), lines: [a + mark, b] };
  }
  // The approved sentences a line is, with their keys.
  const sentence = (line) => sources.flatMap((s) => (s.fact ? s.sentences.filter((x) => sameLine(line, x.text)).map((x) => ({ fact: s.fact, source: s, key: x.key })) : []));
  const answers = sentence(b);
  const firsts = sentence(a);
  if (answers.length && firsts.length) {
    const reaches = (line) => wordsOf(line).some(QUANTIFIERS[lang]);
    const from = firsts.flatMap((x) => answers.filter((y) => y.fact === x.fact || (!reaches(a) && !reaches(b))).map((y) => [x.key, y.key]));
    if (from.length) return { ok: true, how: 'two sentences', from, lines: [/[.!?]$/.test(a) ? a : `${a}.`, b] };
    return { ok: false, why: `"${reaches(a) ? a : b}" says every or only, which would reach the other line's fact` };
  }
  // Line 1 only asks: one question or a few, no statement before or between them.
  const onlyAsks = /^[^.!:;]+\?$/.test(a.replace(/(\d)[:.,](\d)/g, '$1$2'));
  if (answers.length && onlyAsks && wa.length <= 5) {
    const claims = wa.filter((w) => CLAIM_WORDS[lang](w));
    if (claims.length) return { ok: false, why: `the question says ${claims.join(', ')}` };
    const link = LINK_WORDS[lang], clause = CLAUSE_WORDS[lang];
    const framed = sources.filter((x) => x.hook && answers.some((y) => x.hook.facts.includes(y.fact)))
      .flatMap((x) => wordsOf(x.text)).filter((w) => FRAME_WORDS[lang].has(w));
    const small = new Set([...SMALL_WORDS[lang], ...framed]);
    const num = (w) => /^\d+$/.test(w || '');
    const like = (w, v) => w === v || (!/\d/.test(w) && sameWord(w, v, lang));
    // The words that must echo the answer: all but the small words that frame
    // a question; a link word, a number and the small word before a number stay.
    const core = (ws) => ws.filter((w, i) => !small.has(w) || link.has(w) || num(w) || num(ws[i + 1]));
    // Where q is a run of an answer sentence's words (ws), not the end of a clause without its opening word.
    const runAt = (q, ws, i) => q.every((w, j) => ws[i + j] !== undefined && like(w, ws[i + j]))
      && !(clause.has(ws[i - 1]) && i + q.length === ws.length);
    // After a negation the run reaches the end of the sentence: the question
    // asks about all the answer negates ("Pay to apply? / Never pay to apply",
    // "Fees? / No fees."), not a part of it that the negation then seems to
    // answer ("Does it pay? / Never pay to apply": never paid).
    const cut = (q, ws, i) => ws.slice(0, i).some(NEGATES_REST[lang]) && i + q.length !== ws.length;
    const runs = answers.flatMap((x) => x.source.sentences.map((s) => core(wordsOf(s.text))));
    const echoesIf = (q, keep) => q.some((w) => !link.has(w)) && runs.some((ws) => ws.some((_, i) => runAt(q, ws, i) && keep(q, ws, i)));
    // Line 1 may ask a few questions ("Tutoring? Dog walking?"). A viewer reads
    // each on its own, so each echoes the answer by itself, as all of them
    // together do: in "Does it pay? To apply? / Never pay to apply" the
    // first is answered "Never", and "When?" or "Kdo?" alone echoes nothing.
    const parts = a.split('?').map((t) => t.trim()).filter((t) => wordsOf(t).length);
    const asks = [a, ...(parts.length > 1 ? parts.map((t) => `${t}?`) : [])];
    const failing = asks.find((t) => !echoesIf(core(wordsOf(t)), (q, ws, i) => !cut(q, ws, i)));
    const asked = sources.some((s) => s.question && s.question === a && answers.some((x) => s.hook.facts.includes(x.fact)));
    if (!failing || asked) return { ok: true, how: 'question', from: [...new Set(answers.map((x) => x.key))].map((k) => ['?', k]), lines: [a, b] };
    const which = failing === a ? 'the question' : `the question "${failing}"`;
    if (echoesIf(core(wordsOf(failing)), () => true)) return { ok: false, why: `${which} echoes only a part of what its answer negates` };
    return { ok: false, why: failing === a ? 'the question says more than its answer' : `${which} does not echo its answer on its own` };
  }
  if (!answers.length) return { ok: false, why: `"${b}" is not a whole approved sentence of its facts` };
  return { ok: false, why: `"${a}" is neither one short question nor a whole approved sentence` };
}

// The app is for Windows and Mac only, so nothing may put an app on a phone.
const APP_ON_PHONE = {
  en: [/(?<![\p{L}])apps?(?![\p{L}])/u, /(?<![\p{L}])(?:phones?|mobiles?|smartphones?|iphones?|android|cell)(?![\p{L}])/u],
  cs: [/(?<![\p{L}])(?:aplikac|appk|apk)/u, /(?<![\p{L}])(?:telefon|mobil|smartphon|iphon|android)/u],
};
/** Does a text speak of an app and a phone together? */
export const appOnPhone = (text, lang) => (APP_ON_PHONE[lang] || []).every((re) => re.test(String(text).toLowerCase()));

/**
 * The rules a hook written by the Claude API must pass in one language before
 * it is used, the same as a library hook's plus: tied to one to three facts
 * that hold without their context (not restricted, not "hook": false); an
 * approved shape (hookShape: one approved phrasing split over two lines
 * exactly as written, a short question, or a few, each of which only echoes
 * the whole approved sentence that answers it, or two whole approved
 * sentences), so it can't put approved words in a new order or cut one where
 * it says the opposite; every
 * word other than a small word comes from those facts' phrasings or library
 * hooks (unbackedWords); two lines of at most 32 characters; only letters,
 * digits and punctuation; no app with a phone; no quotes (no made-up
 * testimonials), no links, handles or hashtags; no NEVER word; and every
 * number it says is in its facts. The report's `from` names the approved
 * texts it rests on (sameHookSources compares the two languages), `how` its
 * shape, and `lines` the two lines as they must be stored (hookShape: line 1
 * with the mark that ends it in running text); src/ai.mjs stores them so,
 * and checkConcept holds an ad to it. Who it may speak to is checked per ad
 * (checkConcept) and in src/ai.mjs.
 */
export function validateAiHook(hook, facts, lang, site = null) {
  const r = report();
  const ids = Array.isArray(hook && hook.facts) ? hook.facts : [];
  r.check(ids.length > 0 && ids.every((f) => facts.facts[f] && !facts.facts[f].restricted && !['disclosure'].includes(facts.facts[f].kind) && facts.facts[f].hook !== false && !f.startsWith('cta-') && f !== 'slogan'),
    `AI hook: tied to existing facts (${ids.join(', ')})`);
  r.check(ids.length >= 1 && ids.length <= 3, `AI hook: tied to 1 to 3 facts (${ids.length})`);
  const lines = Array.isArray(hook && hook.lines) ? hook.lines : [];
  r.check(lines.length === 2, 'AI hook: two lines');
  const text = lines.map((l) => String(l && l.text || '')).join(' ');
  for (const l of lines) {
    const t = String(l && l.text || '');
    r.check(t.trim().length > 0 && t.length <= 32 && !/[\n\r\t]/.test(t), `AI hook: line "${t}" is 1 to 32 characters on one line`);
    for (const a of words(l && l.accent || '')) r.check(words(t).includes(a), `AI hook: accent "${a}" is a word of "${t}"`);
  }
  const shape = hookShape(lines.map((l) => (l && l.text) || ''), ids.filter((f) => facts.facts[f]), lang, facts);
  r.check(shape.ok, `AI hook: shape${shape.ok ? ` (${shape.how})` : `: ${shape.why}`}`);
  r.from = shape.from || [];
  r.how = shape.how || null;
  r.lines = shape.lines || null;
  const unbacked = unbackedWords(text, ids, lang, facts);
  r.check(!unbacked.length, `AI hook: every word comes from its facts${unbacked.length ? ` (not: ${unbacked.join(', ')})` : ''}`);
  r.check(!appOnPhone(text, lang), 'AI hook: never an app and a phone together (the app is for Windows and Mac)');
  r.check(/^[\p{L}\p{N} .,:;!?'’-]*$/u.test(text), 'AI hook: only letters, digits and punctuation (no emoji or symbols)');
  r.check(!/(?<![\p{L}\p{N}])-|-(?![\p{L}\p{N}])/u.test(text), 'AI hook: a hyphen only inside a word (never a minus or a dash)');
  r.check(!QUOTES.test(text.replace(/(\p{L})['’](\p{L})/gu, '$1$2')), 'AI hook: no quotation marks');
  r.check(!/https?:|www\.|@|#|\.eu\b|\.cz\b|\.com\b/i.test(text), 'AI hook: no links, handles or hashtags');
  r.check(!/!{2,}|[A-ZÁČĎÉĚÍŇÓŘŠŤÚŮÝŽ]{4,}/.test(text), 'AI hook: no shouting');
  const hits = neverHits(text, lang, facts);
  r.check(!hits.length, `AI hook: uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
  const body = ids.map((f) => [...phr(facts, f, lang), site ? sourceText(facts, site, f, lang) : ''].join(' ')).join(' ');
  for (const n of numbersIn(text)) r.check(body.includes(n), `AI hook: the number ${n} is in its facts`);
  return r;
}
const phr = (facts, id, lang) => ((facts.facts[id] || {})[lang] || []).map((p) => p.text);

/**
 * Do the Czech and English of a Claude API hook say the same? Both must rest
 * on the same approved texts in the same shape (a fact's phrasings are
 * parallel in the two languages), so one can't name a free app while the
 * other saves jobs on a phone. `cs` and `en` are validateAiHook reports.
 */
export function sameHookSources(cs, en) {
  const key = (x) => JSON.stringify(x);
  return (cs.from || []).some((x) => (en.from || []).some((y) => key(x) === key(y)));
}

/**
 * One concept: every line from a fact, in a slot allowed to use it, nothing
 * from the NEVER list, and a hook that speaks to the side the ad speaks to: a
 * hook on a fact for employers (hookSide) only on an ad that ends on Post a
 * job, one on facts for workers only on an ad that ends on Find work (adSide),
 * never one on facts for both. A Claude API hook is stored as validateAiHook's
 * `lines`, so its two lines joined with a space (captions, title, voice-over)
 * read as they do on screen.
 */
export function checkConcept(concept, facts, site = null) {
  const r = report();
  const c = concept || {};
  const spec = TEMPLATES[c.template];
  if (!r.check(!!spec, `concept: known template (${c.template})`)) return r;
  r.check(LANGS.includes(c.lang), `concept: language ${c.lang}`);
  const lang = c.lang;
  // The hook.
  const hook = c.hook || {};
  if (hook.source === 'ai') {
    const v = validateAiHook(hook, facts, lang, site);
    merge(r, v);
    // Captions, the YouTube title and the voice-over join the hook's lines
    // with a space, so line 1 ends as it does in running text: the mark a
    // split's break stood for, the full stop of the first of two sentences.
    const want = v.lines;
    if (want) {
      const have = (Array.isArray(hook.lines) ? hook.lines : []).map((l) => plain((l && l.text) || ''));
      r.check(want.every((t, i) => t === have[i]), `AI hook: line 1 reads "${want[0]}", as captions, the YouTube title and the voice-over join the two lines with a space`);
    }
  } else {
    const lib = facts.hooks.find((h) => h.id === hook.id);
    const same = lib && Array.isArray(hook.lines) && lib[lang].length === hook.lines.length
      && lib[lang].every((l, i) => l.text === hook.lines[i].text);
    r.check(!!same, `hook ${hook.id}: is the library hook, word for word`);
    if (lib) r.check(lib.templates.includes(c.template), `hook ${hook.id}: suits ${c.template}`);
  }
  // Who the hook speaks to (a library hook by its library facts).
  const hookFacts = hook.source === 'ai' ? hook.facts : (facts.hooks.find((h) => h.id === hook.id) || hook).facts;
  const side = hookSide(facts, Array.isArray(hookFacts) ? hookFacts : []);
  const speaks = adSide(facts, c);
  r.check(side !== 'both' && (!side || side === speaks), side === 'both'
    ? 'hook: its facts speak to workers and to employers at once'
    : `hook: speaks to ${side || 'either side'}, and the ad to ${speaks || 'no one'}`);
  // The lines: one per slot, each from an allowed fact, word for word.
  const feature = c.feature ? facts.features[c.feature] : null;
  if (c.template === 'feature15') r.check(!!feature, `concept: feature ${c.feature} exists`);
  const allowedFor = (slot) => {
    if (c.template === 'feature15' && feature && slot === 'line') return [feature.line];
    if (c.template === 'feature15' && feature && slot === 'sub') return [feature.sub];
    if (c.template === 'static' && slot === 'line') return Object.keys(facts.facts).filter((f) => !facts.facts[f].restricted && facts.facts[f].kind !== 'disclosure' && !f.startsWith('cta-') && f !== 'slogan');
    return spec.slots[slot].facts;
  };
  const lines = Array.isArray(c.lines) ? c.lines : [];
  for (const slot of Object.keys(spec.slots)) {
    const found = lines.filter((l) => l.slot === slot);
    r.check(found.length === 1, `${slot}: exactly one line`);
  }
  for (const l of lines) {
    const f = facts.facts[l.fact];
    if (!r.check(!!f, `${l.slot}: carries a known fact id (${l.fact})`)) continue;
    r.check(!!spec.slots[l.slot], `${l.slot}: is a slot of ${c.template}`);
    if (spec.slots[l.slot]) r.check(allowedFor(l.slot).includes(l.fact), `${l.slot}: may use ${l.fact}`);
    r.check(!f.restricted, `${l.slot}: ${l.fact} is not a restricted fact`);
    const exact = (f[lang] || []).some((p) => p.text === l.text);
    r.check(exact, `${l.slot}: "${l.text}" is a phrasing of ${l.fact}`);
    const hits = neverHits(l.text, lang, facts, exact ? (f.allows || []) : []);
    r.check(!hits.length, `${l.slot}: uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
    for (const a of words(l.accent || '')) r.check(words(l.text).includes(a), `${l.slot}: accent "${a}" is a word of the line`);
  }
  r.check(c.url === 'gigvanta.eu', 'the call to action points at gigvanta.eu');
  if (spec.kind === 'video') {
    r.check(spec.cues[0][0] === 0 && spec.cues[0][2].includes('hook') && spec.cues[0][1] <= 2 * FPS + 6, 'the hook opens the ad, in its first second');
    r.check(spec.cues.some((q) => q[2].includes('cta')), 'the ad ends on the call to action');
  }
  return r;
}

// --- media ----------------------------------------------------------------------

function ffmpegErr(args) {
  // ffmpeg reports its measurements on stderr, whatever the exit code.
  return spawnSync('ffmpeg', args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).stderr || '';
}

export function probe(file) {
  return JSON.parse(execFileSync('ffprobe', ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', file]).toString());
}

/** A rendered video against its template and format. */
export function checkVideo(file, { template, format }) {
  const r = report();
  const f = path.basename(file);
  const spec = TEMPLATES[template];
  const want = spec.durationInFrames / FPS;
  const p = probe(file);
  const v = p.streams.find((s) => s.codec_type === 'video');
  const a = p.streams.find((s) => s.codec_type === 'audio');
  const dur = Number(p.format.duration);
  r.check(Math.abs(dur - want) <= 0.2, `${f}: ${want} s long (${dur.toFixed(2)} s)`);
  r.check(v && v.codec_name === 'h264' && v.pix_fmt === 'yuv420p', `${f}: H.264, yuv420p`);
  r.check(v && v.r_frame_rate === `${FPS}/1`, `${f}: ${FPS} fps`);
  r.check(v && SIZES[format] && v.width === SIZES[format].w && v.height === SIZES[format].h, `${f}: ${format} size ${v?.width}x${v?.height}`);
  r.check(a && a.codec_name === 'aac', `${f}: AAC audio`);
  r.check(fs.statSync(file).size <= 60 * 1024 * 1024, `${f}: under 60 MB`);
  const loud = ffmpegErr(['-hide_banner', '-nostats', '-i', file, '-af', 'ebur128=peak=true', '-f', 'null', '-']);
  const I = Number((loud.match(/I:\s+(-?[\d.]+) LUFS/g) || []).pop()?.match(/-?[\d.]+/)[0]);
  const peak = Number((loud.match(/Peak:\s+(-?[\d.]+) dBFS/g) || []).pop()?.match(/-?[\d.]+/)[0]);
  r.check(Math.abs(I + 14) <= 1.5, `${f}: loudness ${I} LUFS (target -14)`);
  r.check(peak <= -0.9, `${f}: true peak ${peak} dBFS (at most -1)`);
  const vis = ffmpegErr(['-hide_banner', '-nostats', '-i', file, '-an', '-vf', 'blackdetect=d=1.5:pix_th=0.04,freezedetect=n=0.001:d=1.5', '-f', 'null', '-']);
  r.check(!/black_start/.test(vis), `${f}: no black stretch over 1.5 s`);
  const frozen = (vis.match(/freeze_start: ([\d.]+)/g) || []).map((m) => Number(m.split(': ')[1]));
  // The end card holds still on purpose once the call to action is in.
  r.check(frozen.every((t) => t >= spec.holdFrom), `${f}: no frozen stretch over 1.5 s before the end card${frozen.length ? ` (${frozen.join(', ')})` : ''}`);
  return r;
}

/** A poster: a PNG of the format's size. */
export function checkStill(file, { format }) {
  const r = report();
  const f = path.basename(file);
  const p = probe(file);
  const v = p.streams.find((s) => s.codec_type === 'video');
  r.check(v && v.codec_name === 'png', `${f}: PNG`);
  r.check(v && v.width === SIZES[format].w && v.height === SIZES[format].h, `${f}: ${format} size ${v?.width}x${v?.height}`);
  r.check(fs.statSync(file).size <= 15 * 1024 * 1024, `${f}: under 15 MB`);
  return r;
}

/**
 * Everything about one rendered advertisement: <base>.concept.json beside
 * <base>.mp4 (+ .jpg poster frame, + .srt captions) or <base>.png (+ .jpg).
 */
export function checkOutput(base, facts, site) {
  const r = report();
  const name = path.basename(base);
  const concept = JSON.parse(fs.readFileSync(`${base}.concept.json`, 'utf8'));
  const format = concept.format;
  r.check(!!SIZES[format], `${name}: known format (${format})`);
  merge(r, checkConcept(concept, facts, site));
  if (isStill(format)) {
    if (r.check(fs.existsSync(`${base}.png`), `${name}: the poster exists`)) merge(r, checkStill(`${base}.png`, { format }));
    r.check(fs.existsSync(`${base}.jpg`), `${name}: the poster exists as JPEG too`);
  } else {
    if (r.check(fs.existsSync(`${base}.mp4`), `${name}: the video exists`)) merge(r, checkVideo(`${base}.mp4`, { template: concept.template, format }));
    r.check(fs.existsSync(`${base}.jpg`), `${name}: the poster frame exists`);
    const hasSrt = fs.existsSync(`${base}.srt`);
    r.check(hasSrt && fs.readFileSync(`${base}.srt`, 'utf8') === srtOf(concept), `${name}: the captions (.srt) match the concept`);
  }
  return r;
}
