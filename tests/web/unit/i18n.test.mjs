import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { detectLang, useStrings, t, getLang } from '../../../website/js/core/i18n.js';

const SITE = fileURLToPath(new URL('../../../website/', import.meta.url));
const load = (lang) => JSON.parse(readFileSync(join(SITE, 'i18n', `${lang}.json`), 'utf8'));

test('detect prefers stored then czech browsers', () => {
  assert.equal(detectLang(null, ['cs-CZ', 'en']), 'cs');
  assert.equal(detectLang(null, ['sk']), 'cs');
  assert.equal(detectLang(null, ['de', 'en-GB']), 'en');
  assert.equal(detectLang('en', ['cs']), 'en');
  assert.equal(detectLang('cs', ['en-US']), 'cs');
  assert.equal(detectLang('xx', ['SK-sk']), 'cs');
  assert.equal(detectLang(null, []), 'en');
  assert.equal(detectLang(null, undefined), 'en');
});

test('czech plurals', () => {
  useStrings('cs', { x: { one: '{count} den', few: '{count} dny', many: '{count} dne', other: '{count} dní' } });
  assert.equal(getLang(), 'cs');
  assert.equal(t('x', { count: 1 }), '1 den');
  assert.equal(t('x', { count: 3 }), '3 dny');
  assert.ok(['1,5 dne', '1.5 dne'].includes(t('x', { count: 1.5 })), t('x', { count: 1.5 }));
  assert.equal(t('x', { count: 5 }), '5 dní');
});

test('english plurals and placeholders', () => {
  useStrings('en', { y: { one: '{count} job by {name}', other: '{count} jobs by {name}' }, z: 'Hi {name}, {name}!' });
  assert.equal(t('y', { count: 1, name: 'Eva' }), '1 job by Eva');
  assert.equal(t('y', { count: 1200, name: 'Eva' }), '1,200 jobs by Eva');
  assert.equal(t('z', { name: '<b>' }), 'Hi <b>, <b>!');
  assert.equal(t('z'), 'Hi {name}, {name}!');
});

test('a missing key gives the key and a warning', () => {
  useStrings('en', {});
  const warn = console.warn;
  const seen = [];
  console.warn = (...a) => seen.push(a.join(' '));
  try {
    assert.equal(t('nope.missing'), 'nope.missing');
  } finally {
    console.warn = warn;
  }
  assert.equal(seen.length, 1);
});

// Flat dotted keys; values are strings, plural objects or arrays of paragraphs.
function flatten(obj, prefix = '', out = {}) {
  for (const [k, v] of Object.entries(obj)) {
    const key = prefix ? `${prefix}.${k}` : k;
    if (v && typeof v === 'object' && !Array.isArray(v) && !('other' in v)) flatten(v, key, out);
    else out[key] = v;
  }
  return out;
}
const placeholders = (v) => {
  const text = typeof v === 'string' ? v : Array.isArray(v) ? v.join('\n') : Object.values(v).join('\n');
  return [...new Set([...text.matchAll(/\{(\w+)\}/g)].map((m) => m[1]))].sort();
};

test('both languages have the same keys and placeholders', () => {
  const cs = flatten(load('cs'));
  const en = flatten(load('en'));
  assert.deepEqual(Object.keys(cs).sort(), Object.keys(en).sort());
  for (const [key, v] of Object.entries(en)) {
    for (const [lang, val] of [['en', v], ['cs', cs[key]]]) {
      if (typeof val === 'string') assert.ok(val.trim() !== '', `${lang} ${key} is empty`);
      else if (Array.isArray(val)) {
        assert.ok(val.length > 0, `${lang} ${key} is an empty list`);
        for (const p of val) assert.ok(typeof p === 'string' && p.trim() !== '', `${lang} ${key} has an empty paragraph`);
      } else {
        assert.ok(val && typeof val.other === 'string', `${lang} ${key} plural has no "other"`);
        for (const [form, s] of Object.entries(val)) {
          assert.ok(['zero', 'one', 'two', 'few', 'many', 'other'].includes(form), `${lang} ${key}.${form}`);
          assert.ok(typeof s === 'string' && s.trim() !== '', `${lang} ${key}.${form} is empty`);
        }
      }
    }
    assert.equal(typeof cs[key] === 'string', typeof v === 'string', `${key}: same kind of value`);
    assert.deepEqual(placeholders(cs[key]), placeholders(v), `${key}: same placeholders`);
  }
});

function jsFiles(dir) {
  return readdirSync(dir).flatMap((f) => {
    const p = join(dir, f);
    return statSync(p).isDirectory() ? jsFiles(p) : p.endsWith('.js') ? [p] : [];
  });
}

test('every literal key used in js exists', () => {
  const en = flatten(load('en'));
  const missing = [];
  let used = 0;
  for (const file of jsFiles(join(SITE, 'js'))) {
    const src = readFileSync(file, 'utf8');
    for (const m of src.matchAll(/(?<![\w.$])t\(\s*'([^']+)'/g)) {
      used += 1;
      if (!(m[1] in en)) missing.push(`${file.slice(SITE.length)}: ${m[1]}`);
    }
  }
  assert.ok(used > 0, 'no t() calls found');
  assert.deepEqual(missing, []);
});

test('in czech, applying never reads like signing in', () => {
  const cs = load('cs');
  const signIn = /přihlásit se|přihlášen/i;
  assert.match(cs['nav.signIn'], signIn);
  for (const k of ['job.apply', 'job.applyFor', 'job.applied', 'job.applyState.pending', 'apply.closed', 'apply.already']) {
    assert.doesNotMatch(cs[k], signIn, k);
    assert.doesNotMatch(cs[k], /přihlásit|přihlásil/i, k);
  }
});

test('the front page does not promise employer verification before it exists', () => {
  // Until employers can ask to be verified (M4), every job shows "Not verified yet".
  assert.equal(load('en')['home.parents4'], 'Every job shows whether its employer is verified.');
  assert.doesNotMatch(load('cs')['home.parents4'], /mohou ověřit/);
});

test('the Community house rules say who can really read a post', () => {
  // Signed out, the web shows posts and comments of public profiles (public_feed is readable without an account).
  const en = load('en')['feed.rules.read'];
  const cs = load('cs')['feed.rules.read'];
  assert.match(en, /^Anyone can read what you post here, even without an account\b/);
  assert.match(en, /private profile, only people signed in to Gigvanta/);
  assert.match(cs, /kdokoli, i bez účtu/);
  assert.match(cs, /soukromý profil/);
  assert.match(cs, /přihlášen/);
});

test('in czech, progress messages always speak as "we"', () => {
  const cs = load('cs');
  const singular = Object.entries(cs)
    .filter(([, v]) => typeof v === 'string' && v.endsWith('…'))
    .filter(([, v]) => /^\p{L}+(ám|ím|uji|uju)$/u.test(v.split(/\s/)[0]))
    .map(([k, v]) => `${k}: ${v}`);
  assert.deepEqual(singular, []);
  assert.equal(cs['profile.toOwn'], 'Přejít na svůj profil');
});

test('in czech, a name never follows a preposition (it would have to be declined)', () => {
  // "Nová zpráva od Pan Novák" reads wrong; names stay in the nominative, so no
  // preposition right before {name}. "uživatele {name}" and "Nahlásit: {name}" are fine.
  const prep = /(^|[\s„(])(od|pro|s|se|k|ke|u|o|na|za|po|před|nad|pod|bez|ode)\s+\{(name|employer|worker|author)\}/i;
  for (const [k, v] of Object.entries(load('cs'))) {
    for (const text of typeof v === 'string' ? [v] : Object.values(v)) assert.doesNotMatch(text, prep, k);
  }
});

test('in czech, "nabídka" is a job offer, never the menu on a post', () => {
  const s = load('cs');
  assert.doesNotMatch(s['feed.rules.report'], /nabíd/i);
  assert.match(s['feed.rules.report'], new RegExp(s['feed.moreActions']));
});
