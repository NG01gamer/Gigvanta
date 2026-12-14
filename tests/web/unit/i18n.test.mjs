import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { detectLang, useStrings, t, getLang, setLang, onLangChange, hasText } from '../../../website/js/core/i18n.js';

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

test('hasText says whether a key has text, without a warning', () => {
  useStrings('en', { 'a.b': 'x' });
  const warn = console.warn;
  const seen = [];
  console.warn = (...a) => seen.push(a.join(' '));
  try {
    assert.equal(hasText('a.b'), true);
    assert.equal(hasText('a.c'), false);
    assert.equal(hasText('constructor'), false);
  } finally {
    console.warn = warn;
  }
  assert.deepEqual(seen, []);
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
  // Until employers can ask to be verified, every job shows "Not verified yet".
  assert.equal(load('en')['home.parents4'], 'Every job shows whether its employer is verified.');
  assert.doesNotMatch(load('cs')['home.parents4'], /mohou ověřit/);
});

test('the Community house rules say who can really read a post', () => {
  // Signed out, the web shows posts and comments of public profiles (public_feed is readable without an account).
  const en = load('en')['feed.rules.read'];
  const cs = load('cs')['feed.rules.read'];
  assert.match(en, /^Anyone can read what you post here, even without an account\b/);
  assert.match(en, /private profile, or if you're under 18, only people signed in to Gigvanta/);
  assert.match(cs, /kdokoli, i bez účtu/);
  assert.match(cs, /soukromý profil/);
  assert.match(cs, /není 18/);
  assert.match(cs, /přihlášen/);
});

test('the texts about who sees a profile say that signed-out visitors never see anyone under 18', () => {
  const en = load('en');
  const cs = load('cs');
  for (const k of ['settings.privateBody', 'auth.notice.worker', 'settings.privateMinor', 'notif.profile_private.switched.body']) {
    assert.match(en[k], /under 18/i, `en ${k}`);
    assert.match(cs[k], /18/, `cs ${k}`);
  }
  // What a public profile shows, said in full.
  for (const w of ['full name', 'profile text', 'skills', 'location', 'reviews', 'posts']) {
    assert.ok(en['settings.privateBody'].includes(w), w);
  }
  assert.match(en['privacy.keep.body'][1], /under 18 starts private and is never shown to people who aren't signed in/);
  assert.match(en['home.faq.data.a'][0], /Under 18, the profile starts private/);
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

// Intl.PluralRules('cs') gives 'one' for 1, 'few' for 2–4, 'many' only for decimals
// (1,5) and 'other' for 0 and 5 or more. Every Czech plural is rendered here, so a
// swapped 'many' and 'other' can't come back unnoticed.
const CS_PLURALS = {
  'form.err.nameLong': ['(máte o 0 znaků víc)', '(máte o 1 znak víc)', '(máte o 2 znaky víc)', '(máte o 5 znaků víc)', '(máte o 1,5 znaku víc)'],
  'apply.err.long': ['(máte o 0 znaků víc)', '(máte o 1 znak víc)', '(máte o 2 znaky víc)', '(máte o 5 znaků víc)', '(máte o 1,5 znaku víc)'],
  'msg.err.long': ['(máte o 0 znaků víc)', '(máte o 1 znak víc)', '(máte o 2 znaky víc)', '(máte o 5 znaků víc)', '(máte o 1,5 znaku víc)'],
  'jobs.count': ['0 volných nabídek', '1 volná nabídka', '2 volné nabídky', '5 volných nabídek', '1,5 volné nabídky'],
  'jobs.showing': ['z 0 nabídek', 'z 1 nabídky', 'z 2 nabídek', 'z 5 nabídek', 'z 1,5 nabídky'],
  'job.moreSkills': ['+0 dalších', '+1 další', '+2 další', '+5 dalších', '+1,5 další'],
  'job.reviews': ['z 0 hodnocení', 'z 1 hodnocení', 'ze 2 hodnocení', 'z 5 hodnocení', 'z 1,5 hodnocení'],
  'report.err.long': ['(teď 0)', '(teď 1)', '(teď 2)', '(teď 5)', '(teď 1,5)'],
  'nav.notificationsUnread': ['Oznámení, 0 nepřečtených', 'Oznámení, 1 nepřečtené', 'Oznámení, 2 nepřečtená', 'Oznámení, 5 nepřečtených', 'Oznámení, 1,5 nepřečteného'],
  'notif.unread': ['0 nepřečtených', '1 nepřečtené', '2 nepřečtená', '5 nepřečtených', '1,5 nepřečteného'],
  'review.star': ['0 hvězdiček', '1 hvězdička', '2 hvězdičky', '5 hvězdiček', '1,5 hvězdičky'],
  'saved.count': ['0 uložených nabídek', '1 uložená nabídka', '2 uložené nabídky', '5 uložených nabídek', '1,5 uložené nabídky'],
  'saved.search.new': ['0 nových', '1 nová', '2 nové', '5 nových', '1,5 nové'],
  'msg.found': ['Nalezeno 0 konverzací', 'Nalezena 1 konverzace', 'Nalezeny 2 konverzace', 'Nalezeno 5 konverzací', 'Nalezeno 1,5 konverzace'],
  'msg.unread': ['0 nepřečtených', '1 nepřečtená', '2 nepřečtené', '5 nepřečtených', '1,5 nepřečtené'],
  'nav.messagesUnread': ['Zprávy, 0 nepřečtených', 'Zprávy, 1 nepřečtená', 'Zprávy, 2 nepřečtené', 'Zprávy, 5 nepřečtených', 'Zprávy, 1,5 nepřečtené'],
  'profile.reviewCount': ['0 hodnocení', '1 hodnocení', '2 hodnocení', '5 hodnocení', '1,5 hodnocení'],
  'profile.completedCount': ['0 dokončených prací', '1 dokončená práce', '2 dokončené práce', '5 dokončených prací', '1,5 dokončené práce'],
  'profile.openJobCount': ['0 otevřených nabídek', '1 otevřená nabídka', '2 otevřené nabídky', '5 otevřených nabídek', '1,5 otevřené nabídky'],
  'profile.err.bioLong': ['(o 0 víc)', '(o 1 víc)', '(o 2 víc)', '(o 5 víc)', '(o 1,5 víc)'],
  'profile.err.experienceLong': ['(o 0 víc)', '(o 1 víc)', '(o 2 víc)', '(o 5 víc)', '(o 1,5 víc)'],
  'profile.stars': ['0 z 5 hvězdiček', '1 z 5 hvězdiček', '2 z 5 hvězdiček', '5 z 5 hvězdiček', '1,5 z 5 hvězdiček'],
  'settings.hiddenCount': ['0 skrytých', '1 skrytá', '2 skryté', '5 skrytých', '1,5 skryté'],
  'feed.likes': ['0 lajků', '1 lajk', '2 lajky', '5 lajků', '1,5 lajku'],
  'post_job.ageNote': ['Máte 0 přihlášek', 'Máte 1 přihlášku', 'Máte 2 přihlášky', 'Máte 5 přihlášek', 'Máte 1,5 přihlášky'],
  'post_job.closedByAge': ['zrušilo 0 přihlášek', 'zrušila 1 přihláška', 'zrušily 2 přihlášky', 'zrušilo 5 přihlášek',
    'zrušilo 1,5 přihlášky'],
  'my_jobs.stat.open': ['otevřených', 'otevřená', 'otevřené', 'otevřených', 'otevřené'],
  'my_jobs.stat.draft': ['konceptů', 'koncept', 'koncepty', 'konceptů', 'konceptu'],
  'my_jobs.stat.waiting': ['čeká na vás', 'čeká na vás', 'čekají na vás', 'čeká na vás', 'čeká na vás'],
  'my_jobs.stat.underway': ['přijatých nebo', 'přijatá nebo', 'přijaté nebo', 'přijatých nebo', 'přijaté nebo'],
  'my_jobs.applicants': ['0 přihlášek', '1 přihláška', '2 přihlášky', '5 přihlášek', '1,5 přihlášky'],
  'my_jobs.new': ['0 nových', '1 nová', '2 nové', '5 nových', '1,5 nové'],
  'my_jobs.deleteBody': ['Smaže se i 0 přihlášek', 'Smaže se i 1 přihláška', 'Smažou se i 2 přihlášky',
    'Smaže se i 5 přihlášek', 'Smaže se i 1,5 přihlášky'],
  'mod.overdue': ['0 souborů s doklady je', '1 soubor s dokladem je', '2 soubory s doklady jsou', '5 souborů s doklady je',
    '1,5 souboru s doklady je'],
  'mod.report.reporters': ['Nahlásilo 0 osob', 'Nahlásila 1 osoba', 'Nahlásily 2 osoby', 'Nahlásilo 5 osob',
    'Nahlásilo 1,5 osoby'],
  'mod.users.count.jobs': ['0 nabídek', '1 nabídka', '2 nabídky', '5 nabídek', '1,5 nabídky'],
  'mod.users.count.posts': ['0 příspěvků', '1 příspěvek', '2 příspěvky', '5 příspěvků', '1,5 příspěvku'],
  'mod.users.count.comments': ['0 komentářů', '1 komentář', '2 komentáře', '5 komentářů', '1,5 komentáře'],
  'mod.users.keptHidden': ['0 položek zůstává skrytých', '1 položka zůstává skrytá', '2 položky zůstávají skryté',
    '5 položek zůstává skrytých', '1,5 položky zůstává skryté'],
};

test('every czech plural reads right for 0, 1, 2, 5 and 1,5', () => {
  const cs = load('cs');
  const plurals = Object.keys(cs).filter((k) => cs[k] && typeof cs[k] === 'object' && !Array.isArray(cs[k]));
  assert.deepEqual(plurals.sort(), Object.keys(CS_PLURALS).sort(), 'add each new czech plural to CS_PLURALS');
  useStrings('cs', cs);
  for (const [key, expected] of Object.entries(CS_PLURALS)) {
    [0, 1, 2, 5, 1.5].forEach((count, i) => {
      const text = t(key, { count, shown: 3, word: 'skvělé' }).replace(/ /g, ' ');
      assert.ok(text.includes(expected[i]), `${key} with ${count}: "${text}" should contain "${expected[i]}"`);
    });
  }
});

test('wording that must stay: one reviewed person, and no private details sent to Messages', () => {
  const cs = load('cs');
  const en = load('en');
  // "Ohodnoťte: {name}" is one person; "jejich" would read as plural in Czech.
  assert.doesNotMatch(cs['review.body'], /\bjejich\b/);
  // Minors are told never to share their address or contacts in chat, so the
  // Community rules don't send that kind of data to Messages either.
  for (const s of [cs['feed.rules.private'], en['feed.rules.private']]) assert.doesNotMatch(s, /Zpráv|Messages/);
});

test('in czech, two sentences read naturally', () => {
  const cs = load('cs');
  // "tu vaši" left the noun out; the application is named.
  assert.match(cs['notif.job_closed.closed.body'],
    /Zaměstnavatel může vaši přihlášku stále přijmout, nebo ji můžete stáhnout v Mých přihláškách\.$/);
  // One "a" in a list of three, not two.
  assert.match(cs['safety.note.adult'], /Držte se tématu práce, zůstaňte na Gigvantě a neptejte se/);
  // The reject dialog says what is turned down, not "Odmítnout: Eva?".
  assert.equal(cs['applicants.rejectTitle'], 'Odmítnout přihlášku: {name}?');
});

test('in czech, the block dialog never guesses whether the person is a man or a woman', () => {
  // The title names them ("Zablokovat: Bára …?"), so "jeho" / "ho" right after it reads wrong for a woman.
  const cs = load('cs');
  for (const k of ['block.body.job', 'block.body.feed', 'block.body.chat']) {
    assert.doesNotMatch(cs[k], /(^|\s)(jeho|ho|jí|ji|její|on|ona)(\s|[.,]|$)/i, k);
    assert.match(cs[k], /Zablokování můžete zrušit v Nastavení\.$/, k);
  }
});

test('in czech, a group of people is never "ti, kdo" (gender-neutral: "lidé, kteří")', () => {
  const cs = flatten(load('cs'));
  for (const [k, v] of Object.entries(cs)) {
    const text = typeof v === 'string' ? v : Array.isArray(v) ? v.join('\n') : Object.values(v).join('\n');
    assert.doesNotMatch(text, /(^|[\s(])(ti|ty|těm|těch|těmi), kdo\b/i, k);
  }
});

test('the last language picked wins, even when its file arrives first', async () => {
  // Czech is picked, then English before cs.json has arrived; en.json comes back first.
  const replies = {};
  const saved = { fetch: globalThis.fetch, document: globalThis.document };
  globalThis.fetch = (url) => new Promise((resolve) => {
    replies[/(cs|en)\.json$/.exec(url)[1]] = (dict) => resolve({ ok: true, json: async () => dict });
  });
  globalThis.document = { documentElement: {} };
  const told = [];
  const stop = onLangChange((l) => told.push(l));
  try {
    useStrings('en', { hello: 'Hello' });
    const cs = setLang('cs');
    const en = setLang('en');
    replies.en({ hello: 'Hello' });
    await en;
    replies.cs({ hello: 'Ahoj' });
    await cs;
    assert.equal(getLang(), 'en');
    assert.equal(t('hello'), 'Hello');
    assert.equal(globalThis.document.documentElement.lang, 'en');
    assert.deepEqual(told, ['en']);
  } finally {
    stop();
    globalThis.fetch = saved.fetch;
    globalThis.document = saved.document;
  }
});
