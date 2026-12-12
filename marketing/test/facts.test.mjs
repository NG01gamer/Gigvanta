// Facts and the fact checks: facts.json against the site, concepts against facts.json.
import test from 'node:test';
import assert from 'node:assert/strict';
import { checkConcept, checkFacts, loadFacts, loadSite, neverHits, numbersIn, unbackedWords, validateAiHook } from '../check/lib.mjs';
import { adSide, buildConcept, factSides, hookSide, hooksFor, libraryHook, srt } from '../src/story.mjs';
import { TEMPLATES } from '../src/templates/specs.mjs';

const facts = loadFacts();
const site = loadSite();
const clone = (x) => JSON.parse(JSON.stringify(x));

test('every fact in facts.json is backed by the live site text', () => {
  const r = checkFacts(facts, site);
  assert.deepEqual(r.fails, []);
  assert.ok(r.ok.length > 100);
});

test('a fact whose source phrase is not on the site fails', () => {
  const s = clone(site);
  s.en['home.lede'] = 'Something else entirely.';
  const r = checkFacts(facts, s);
  assert.ok(r.fails.some((m) => m.includes('small-jobs en') && m.includes('is on the site')));
});

test('a phrasing that invents a number fails', () => {
  const f = clone(facts);
  f.facts['small-jobs'].en.push({ text: 'Over 500 small jobs in Prague', accent: '' });
  const r = checkFacts(f, site);
  assert.ok(r.fails.some((m) => m.includes('the number 500')));
});

test('a phrasing with a NEVER word fails unless its fact allows it', () => {
  const f = clone(facts);
  f.facts['small-jobs'].en.push({ text: 'Jobs from verified employers', accent: '' });
  assert.ok(checkFacts(f, site).fails.some((m) => m.includes('verified')));
  // The restricted badge fact may say it, in its own words only.
  assert.deepEqual(neverHits(facts.facts['employer-badge'].en[0].text, 'en', facts, facts.facts['employer-badge'].allows), []);
  assert.deepEqual(neverHits('Every job shows whether its employer is verified', 'en', facts), ['verified']);
});

test('the NEVER list matches whole word starts, in both languages', () => {
  assert.deepEqual(neverHits('Get the mobile app', 'en', facts), ['mobile app']);
  assert.deepEqual(neverHits('A kiosk job', 'en', facts), []); // not "ios"
  assert.deepEqual(neverHits('Zaměstnavatel je ověřený', 'cs', facts), ['ověřen']);
  assert.deepEqual(neverHits('Nejlepší brigády', 'cs', facts), ['nejlepší']);
  assert.ok(neverHits('50% more jobs', 'en', facts).includes('%'));
  assert.deepEqual(neverHits('Small jobs in Prague and across Czechia', 'en', facts), []);
});

test('the NEVER list names a phone app, vetted or checked employers and superlatives, in both languages', () => {
  const hit = (text, lang) => neverHits(text, lang, facts);
  assert.deepEqual(hit('An app for your phone', 'en'), ['app for your phone']);
  assert.deepEqual(hit('Smartphone app', 'en'), ['smartphone']);
  assert.deepEqual(hit('Every employer is vetted', 'en'), ['vetted']);
  assert.deepEqual(hit('Most popular job site', 'en'), ['most popular']);
  assert.deepEqual(hit('Get paid the same day', 'en'), ['same day']);
  assert.deepEqual(hit('Aplikace v mobilu', 'cs'), ['mobil']);
  assert.deepEqual(hit('Telefonní aplikace zdarma', 'cs'), ['telefonní aplikac']);
  assert.deepEqual(hit('Aplikace pro telefon', 'cs'), ['aplikace pro telefon']);
  assert.deepEqual(hit('Aplikace v telefonu', 'cs'), ['aplikace v telefonu']);
  assert.deepEqual(hit('Stáhněte si appku', 'cs'), ['appk']);
  assert.deepEqual(hit('Prověření zaměstnavatelé', 'cs'), ['prověřen']);
  assert.deepEqual(hit('Nejoblíbenější brigády', 'cs'), ['nejoblíben']);
  // What the site says stays sayable.
  assert.deepEqual(hit('V telefonu i v počítači', 'cs'), []);
  assert.deepEqual(hit('On your phone or your computer', 'en'), []);
  assert.deepEqual(hit('At most 8 hours a day and 40 a week', 'en'), []);
});

test('numbersIn finds numbers and times', () => {
  assert.deepEqual(numbersIn('No work between 22:00 and 6:00 under 18'), ['22:00', '6:00', '18']);
});

test('no template line or hook uses a restricted fact', () => {
  for (const t of Object.values(TEMPLATES)) for (const s of Object.values(t.slots)) {
    for (const f of s.facts) assert.ok(!facts.facts[f].restricted, f);
  }
  for (const h of facts.hooks) for (const f of h.facts) assert.ok(!facts.facts[f].restricted, `${h.id}: ${f}`);
});

function allConcepts() {
  const out = [];
  for (const template of Object.keys(TEMPLATES)) for (const lang of ['cs', 'en']) {
    for (const h of hooksFor(facts, { template, lang })) {
      out.push(buildConcept(facts, { template, lang, hook: libraryHook(facts, h.id, lang), objective: h.objectives[0] }));
    }
  }
  return out;
}

test('every concept built from the library passes the concept check', () => {
  const list = allConcepts();
  assert.ok(list.length >= 20);
  for (const c of list) assert.deepEqual(checkConcept(c, facts, site).fails, [], `${c.template} ${c.lang} ${c.hook.id}`);
});

test('a concept line that is not word for word a phrasing of its fact fails', () => {
  const c = buildConcept(facts, { template: 'ad30', lang: 'en', hook: libraryHook(facts, 'first-job-15', 'en') });
  c.lines.find((l) => l.slot === 'free').text = 'Free forever. No fees.';
  assert.ok(checkConcept(c, facts).fails.some((m) => m.includes('is a phrasing of free')));
});

test('a concept line with a fact its slot may not use fails', () => {
  const c = buildConcept(facts, { template: 'ad30', lang: 'en', hook: libraryHook(facts, 'first-job-15', 'en') });
  const l = c.lines.find((x) => x.slot === 'home');
  l.fact = 'employer-badge'; l.text = facts.facts['employer-badge'].en[0].text;
  const fails = checkConcept(c, facts).fails;
  assert.ok(fails.some((m) => m.includes('home: may use employer-badge')));
  assert.ok(fails.some((m) => m.includes('restricted')));
});

test('a changed library hook, a missing line or a wrong URL fails', () => {
  const c = buildConcept(facts, { template: 'hire20', lang: 'cs', hook: libraryHook(facts, 'hire-hours', 'cs') });
  const a = clone(c); a.hook.lines[1].text = 'na pár hodin? Garantujeme!';
  assert.ok(checkConcept(a, facts).fails.some((m) => m.includes('word for word')));
  const b = clone(c); b.lines = b.lines.filter((l) => l.slot !== 'sample');
  assert.ok(checkConcept(b, facts).fails.some((m) => m.includes('sample: exactly one line')));
  const d = clone(c); d.url = 'example.com';
  assert.ok(checkConcept(d, facts).fails.some((m) => m.includes('gigvanta.eu')));
});

test('a hook from the Claude API is held to the same rules', () => {
  const good = { id: 'ai-1', source: 'ai', facts: ['ages-15', 'small-jobs'], lines: [{ text: 'From 15?', accent: '' }, { text: 'Jobs for young people from 15', accent: '15' }] };
  assert.deepEqual(validateAiHook(good, facts, 'en', site).fails, []);
  const bad = (patch) => validateAiHook({ ...good, ...patch }, facts, 'en', site).fails;
  assert.ok(bad({ lines: [{ text: 'Join 10,000 students', accent: '' }, { text: 'from 15.', accent: '' }] }).some((m) => m.includes('number 10,000')));
  assert.ok(bad({ lines: [{ text: '"Best job ever"', accent: '' }, { text: 'says Anna, 16', accent: '' }] }).length >= 2);
  assert.ok(bad({ facts: ['employer-badge'] }).some((m) => m.includes('tied to existing facts')));
  assert.ok(bad({ facts: ['no-such-fact'] }).some((m) => m.includes('tied to existing facts')));
  assert.ok(bad({ facts: ['ages-15', 'small-jobs', 'free', 'job-kinds'] }).some((m) => m.includes('1 to 3 facts')));
  assert.ok(bad({ lines: [{ text: 'Verified employers', accent: '' }, { text: 'from 15.', accent: '' }] }).some((m) => m.includes('NEVER')));
  assert.ok(bad({ lines: [{ text: 'See gigvanta.eu', accent: '' }, { text: 'now', accent: '' }] }).some((m) => m.includes('links')));
  assert.ok(bad({ lines: [{ text: 'One line only', accent: '' }] }).some((m) => m.includes('two lines')));
  const c = buildConcept(facts, { template: 'ad30', lang: 'en', hook: good });
  assert.deepEqual(checkConcept(c, facts, site).fails, []);
});

// Made-up hooks of the kind the Claude API could write: each named with the
// facts that come closest to it, and a second line that is fine on its own.
const MADE_UP = [
  // There is no mobile app: the app is for Windows and Mac.
  { lang: 'en', facts: ['desktop-app', 'saved-jobs'], lines: ['An app for your phone', 'Save jobs to look at later'] },
  { lang: 'en', facts: ['desktop-app'], lines: ['Smartphone app', 'A free app for Windows and Mac'] },
  { lang: 'cs', facts: ['desktop-app', 'saved-jobs'], lines: ['Aplikace v mobilu', 'Pro Windows a Mac'] },
  { lang: 'cs', facts: ['desktop-app', 'browser'], lines: ['Stáhněte si appku', 'Pro Windows a Mac'] },
  { lang: 'cs', facts: ['desktop-app', 'saved-jobs'], lines: ['Bezplatná aplikace', 'v telefonu i v počítači'] },
  // Employers are not verified.
  { lang: 'en', facts: ['min-age', 'messages'], lines: ['Every employer is vetted', 'Message the employer'] },
  { lang: 'en', facts: ['chat-safety-note', 'messages'], lines: ['Safe, checked employers', 'Message the employer'] },
  { lang: 'cs', facts: ['messages', 'min-age'], lines: ['Prověření zaměstnavatelé', 'Pište si se zaměstnavatelem'] },
  // Gigvanta never handles pay.
  { lang: 'en', facts: ['pay-direct', 'free'], lines: ['Gigvanta pays you', 'Free. No fees.'] },
  { lang: 'en', facts: ['pay-direct', 'free'], lines: ['Get paid the same day', 'Free. No fees.'] },
  // Testimonial-like lines and superlatives.
  { lang: 'en', facts: ['small-jobs', 'ages-15'], lines: ['Students love it', 'Small jobs from 15.'] },
  { lang: 'en', facts: ['youth-hours', 'small-jobs'], lines: ['Most popular job site', 'Small jobs in Prague'] },
  { lang: 'cs', facts: ['small-jobs'], lines: ['Nejoblíbenější brigády', 'v Praze i jinde v Česku'] },
];
const aiHook = ({ facts: f, lines }) => ({ id: 'ai', source: 'ai', facts: f, lines: lines.map((text) => ({ text, accent: '' })) });

test('a Claude API hook may say only what its facts say: made-up apps, checks, pay and praise fail', () => {
  for (const h of MADE_UP) {
    const fails = validateAiHook(aiHook(h), facts, h.lang, site).fails;
    assert.ok(fails.length > 0, `${h.lang} "${h.lines.join(' / ')}" passed`);
    // Not only for its shape: a word, a NEVER word or an app on a phone fails too.
    assert.ok(fails.some((m) => !m.includes('AI hook: shape')), `${h.lang} "${h.lines.join(' / ')}": ${fails.join('; ')}`);
    // And so is the concept it would open.
    const template = 'static';
    const c = buildConcept(facts, { template, lang: h.lang, hook: aiHook(h) });
    assert.ok(checkConcept(c, facts, site).fails.length > 0, `concept with "${h.lines[0]}" passed`);
  }
  // The word check names the words no fact says.
  const words = (text, f, lang) => unbackedWords(text, f, lang, facts);
  assert.deepEqual(words('Every employer is vetted', ['min-age', 'messages'], 'en'), ['vetted']);
  assert.deepEqual(words('Gigvanta pays you', ['pay-direct'], 'en'), ['pays']);
  assert.deepEqual(words('Students love it', ['small-jobs', 'ages-15'], 'en'), ['students', 'love']);
  assert.deepEqual(words('Prověření zaměstnavatelé', ['messages'], 'cs'), ['prověření']);
  assert.deepEqual(words('Nejoblíbenější brigády', ['small-jobs'], 'cs'), ['nejoblíbenější']);
  // An app and a phone are never put together, whatever the facts.
  const app = validateAiHook(aiHook(MADE_UP[0]), facts, 'en', site).fails;
  assert.ok(app.some((m) => m.includes('an app and a phone')), app.join('; '));
});

test('even with every fact named, a made-up line still has a word no fact says, or puts an app on a phone', () => {
  const all = Object.keys(facts.facts).filter((f) => !facts.facts[f].restricted && facts.facts[f].kind !== 'disclosure');
  for (const h of MADE_UP) {
    const words = unbackedWords(h.lines[0], all, h.lang, facts);
    const appOnPhone = validateAiHook(aiHook({ ...h, facts: h.facts }), facts, h.lang, site).fails.some((m) => m.includes('an app and a phone'));
    assert.ok(words.length > 0 || appOnPhone, `${h.lang} "${h.lines[0]}"`);
  }
});

test('a Claude API hook\'s question may change a Czech word\'s ending, and use the small words and its facts\' library hooks', () => {
  const ok = (lang, f, lines) => assert.deepEqual(validateAiHook(aiHook({ facts: f, lines }), facts, lang, site).fails, [], `${lang} ${lines.join(' / ')}`);
  ok('cs', ['ages-15'], ['Mladí od 15 let?', 'Brigády pro mladé od 15 let']);
  ok('cs', ['free', 'small-jobs'], ['Hledáte brigádu?', 'Bez poplatků.']);
  // A question that says more than its answer fails, true or not (\"Pomoc zdarma? / Zdarma.\" is not).
  assert.ok(validateAiHook(aiHook({ facts: ['free', 'small-jobs'], lines: ['Brigáda v Praze?', 'Zdarma. Bez poplatků.'] }), facts, 'cs', site).fails.length);
  // A word from no fact still fails, inflected or not.
  assert.deepEqual(unbackedWords('Otázka k brigádě?', ['messages'], 'cs', facts), ['brigádě']);
  assert.deepEqual(unbackedWords('Zadáte nabídku', ['post-job'], 'cs', facts), ['zadáte']);
  ok('en', ['free', 'small-jobs'], ['Looking for a small job?', 'Free. No fees.']);
});

test('captions (.srt) follow the template windows and the concept words', () => {
  const c = buildConcept(facts, { template: 'feature15', lang: 'en', hook: libraryHook(facts, 'saved-later', 'en') });
  const s = srt(c);
  assert.match(s, /^1\n00:00:00,000 --> 00:00:02,000\nLike a job\? Save it for later\.\n/);
  assert.match(s, /Save jobs to look at later\nOn your phone or your computer/);
  assert.match(s, /Start small\. Go further\.\nFind work: gigvanta\.eu/);
});

test('every hook and phrasing fits the frame at a readable size in every layout', async () => {
  const { fitSize } = await import('../src/templates/specs.mjs');
  // [nominal size, width] of the hook, the captions and the poster headlines, per format.
  const layouts = { hook: [[150, 960], [118, 960], [150, 1680]], caption: [[76, 960], [54, 960], [70, 700]], poster: [[104, 936], [72, 560]] };
  for (const lang of ['cs', 'en']) {
    for (const h of facts.hooks) for (const l of h[lang]) for (const [size, width] of [...layouts.hook, ...layouts.poster]) {
      assert.ok(fitSize(l.text, size, width) >= size * 0.7, `${h.id} ${lang} "${l.text}" at ${size}px in ${width}px`);
    }
    for (const [id, f] of Object.entries(facts.facts)) for (const p of f[lang]) for (const [size, width] of layouts.caption) {
      assert.ok(fitSize(p.text, size, width) >= size * 0.9, `${id} ${lang} "${p.text}" at ${size}px in ${width}px`);
    }
  }
  assert.equal(fitSize('Napište zaměstnavateli.', 150, 960), 114);
  assert.equal(fitSize('A first job', 150, 960), 150);
});

test('a poster headline keeps its last two words together only where they fit', async () => {
  const { fitSize, keepLastTwo, GLYPH_EM } = await import('../src/templates/specs.mjs');
  assert.equal(keepLastTwo('Napište zaměstnavateli.', 104, 936), false);
  assert.equal(keepLastTwo('Napište zaměstnavateli.', 72, 560), false);
  assert.equal(keepLastTwo('A first job', 104, 936), true);
  assert.equal(keepLastTwo('Brigáda', 104, 936), true);
  // Whatever a headline keeps together fits the poster's width, in both layouts.
  for (const lang of ['cs', 'en']) for (const h of facts.hooks) for (const l of h[lang]) for (const [size, width] of [[104, 936], [72, 560]]) {
    const s = fitSize(l.text, size, width);
    const words = l.text.split(' ');
    const unit = words.length > 1 && keepLastTwo(l.text, s, width) ? words.slice(-2).join(' ') : words.reduce((a, b) => ([...b].length > [...a].length ? b : a));
    assert.ok([...unit].length * GLYPH_EM * s <= width, `${h.id} ${lang} "${l.text}" at ${s}px in ${width}px`);
  }
});

// Approved words put in a new order make new claims, so a Claude API hook is
// held to a shape, not only to a vocabulary (hookShape).
const RECOMBINED = [
  // Pay through Gigvanta.
  { lang: 'en', facts: ['pay-direct'], lines: ['Pay directly', 'from Gigvanta.'] },
  { lang: 'cs', facts: ['pay-direct'], lines: ['Odměna přímo', 'od Gigvanty.'] },
  { lang: 'en', facts: ['pay-direct'], lines: ['Gigvanta can pay', 'directly.'] },
  { lang: 'en', facts: ['pay-direct'], lines: ['Pay with card', 'on Gigvanta.'] },
  { lang: 'cs', facts: ['pay-direct'], lines: ['Gigvanta vám', 'domluví odměnu.'] },
  { lang: 'en', facts: ['free', 'pay-direct'], lines: ['Free pay', 'with card details.'] },
  // Checked employers.
  { lang: 'cs', facts: ['report-block', 'messages'], lines: ['Moderátoři Gigvanty', 'posuzují zaměstnavatele.'] },
  { lang: 'en', facts: ['report-block', 'messages', 'work-done'], lines: ["Gigvanta's moderators", 'review the employer.'] },
  // Made-up promises.
  { lang: 'en', facts: ['min-age', 'follow-applications'], lines: ['Every employer', 'replies.'] },
  { lang: 'cs', facts: ['min-age', 'follow-applications'], lines: ['Každý zaměstnavatel', 'odpoví.'] },
  { lang: 'en', facts: ['post-job', 'follow-applications'], lines: ['The employer replies', 'in a minute.'] },
  { lang: 'cs', facts: ['post-job', 'follow-applications'], lines: ['Zaměstnavatel odpoví', 'za minutu.'] },
  { lang: 'en', facts: ['public-meet', 'min-age'], lines: ['Every job', 'in public places.'] },
  { lang: 'en', facts: ['report-block', 'job-kinds'], lines: ["Gigvanta's moderators", 'help at events.'] },
  // A question may not carry a claim of its own: no "every", "never", "no",
  // no brand, no words from another fact than its answer's.
  { lang: 'en', facts: ['min-age'], lines: ['Every job?', 'Every job has a minimum age'] },
  { lang: 'en', facts: ['pay-direct'], lines: ['Gigvanta pays?', 'Pay is agreed directly between you.'] },
  { lang: 'en', facts: ['free', 'pay-direct'], lines: ['Free card details?', 'Free. No fees.'] },
  { lang: 'cs', facts: ['public-meet'], lines: ['Nikdy neplaťte?', 'Scházejte se na veřejných místech'] },
  // A part of a phrasing that drops what limits it.
  { lang: 'en', facts: ['youth-night'], lines: ['Work at night?', 'no work between 22:00 and 6:00'] },
  { lang: 'cs', facts: ['post-job'], lines: ['Nabídka za minutu?', 'Hodinová nebo pevná odměna'] },
  // A number from another fact than the answer's, and two pieces of library hooks.
  { lang: 'en', facts: ['min-age', 'ages-15'], lines: ['Age 15?', 'Every job has a minimum age'] },
  { lang: 'en', facts: ['min-age', 'first-job', 'ages-15'], lines: ['Your first job', 'from age 15?'] },
];

test('a Claude API hook that puts approved words in a new order fails: it must have an approved shape', () => {
  for (const h of RECOMBINED) {
    const fails = validateAiHook(aiHook(h), facts, h.lang, site).fails;
    assert.ok(fails.some((m) => m.includes('AI hook: shape')), `${h.lang} "${h.lines.join(' / ')}" passed: ${fails.join('; ')}`);
    const c = buildConcept(facts, { template: 'static', lang: h.lang, hook: aiHook(h) });
    assert.ok(checkConcept(c, facts, site).fails.length > 0, `concept with "${h.lines.join(' / ')}" passed`);
  }
});

test('a Claude API hook may split one approved phrasing, ask a question its answer settles, or put two approved sentences together', () => {
  const ok = (lang, f, lines) => assert.deepEqual(validateAiHook(aiHook({ facts: f, lines }), facts, lang, site).fails, [], `${lang} ${lines.join(' / ')}`);
  // One phrasing, or one library hook, over two lines.
  ok('en', ['post-job'], ['Post a job', 'in a minute.']);
  ok('cs', ['post-job'], ['Zadejte nabídku', 'za minutu.']);
  ok('cs', ['free', 'small-jobs'], ['Hledáte brigádu?', 'Bez poplatků.']);
  // A short question from the words of the fact (or library hook) its answer comes from.
  ok('en', ['ages-15'], ['From 15?', 'Jobs for young people from 15']);
  ok('cs', ['ages-15'], ['Od 15 let?', 'Brigády pro mladé od 15 let']);
  ok('en', ['free'], ['Fees?', 'Free. No fees.']);
  ok('cs', ['free'], ['Poplatky?', 'Bez poplatků.']);
  ok('cs', ['free', 'small-jobs'], ['Hledáte brigádu?', 'Zdarma. Bez poplatků.']);
  ok('en', ['messages'], ['The employer?', 'Message the employer']);
  // Two approved sentences.
  ok('en', ['messages', 'free'], ['Message the employer', 'Free. No fees.']);
  // (Not "Zdarma." alone: a one-word piece of a phrasing is not a sentence of its own.)
  ok('cs', ['messages', 'free'], ['Pište si se zaměstnavatelem', 'Bez poplatků.']);
});

// Found by trying to get false hooks past the check: each passed an earlier
// version of it. Pieces of library hooks as answers, a dropped under-18 limit,
// a question that says more than its answer, new punctuation, a statement
// dressed as a question, and symbols.
const ATTACKS = [
  { lang: 'en', facts: ['post-job'], lines: ['Pay?', 'In a minute.'] },
  { lang: 'cs', facts: ['post-job'], lines: ['Odměna?', 'Za minutu.'] },
  { lang: 'en', facts: ['post-job'], lines: ['A job?', 'In a minute.'] },
  { lang: 'cs', facts: ['post-job'], lines: ['Pevná odměna?', 'za minutu.'] },
  { lang: 'en', facts: ['youth-night'], lines: ['Work after 22:00?', 'No work after 22:00.'] },
  { lang: 'cs', facts: ['youth-night'], lines: ['Práce po 22:00?', 'Po 22:00 se nepracuje.'] },
  { lang: 'en', facts: ['safety-summary'], lines: ['Night work?', 'No night work.'] },
  { lang: 'cs', facts: ['safety-summary', 'post-job'], lines: ['Žádná práce v noci.', 'Zadejte nabídku za minutu'] },
  { lang: 'en', facts: ['youth-hours'], lines: ['At most 8 hours a day', 'and 40 a week'] },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Pomoc zdarma?', 'Zdarma. Bez poplatků.'] },
  { lang: 'en', facts: ['free', 'employers-lede'], lines: ['Free help for families?', 'Free. No fees.'] },
  { lang: 'en', facts: ['post-job'], lines: ['Pay in a minute?', 'Post a job in a minute'] },
  { lang: 'en', facts: ['free'], lines: ['Free?', 'No. Fees.'] },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18?', 'No. Work between 22:00 and 6:00'] },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc zdarma?', 'Bez poplatků.'] },
  { lang: 'en', facts: ['public-meet'], lines: ['Never.', 'Pay to apply.'] },
  { lang: 'en', facts: ['post-job'], lines: ['Pay in a minute. Job?', 'Post a job in a minute'] },
  { lang: 'cs', facts: ['post-job'], lines: ['Odměna za minutu. Místo?', 'Zadejte nabídku za minutu'] },
  { lang: 'en', facts: ['free'], lines: ['Free. ★★★★★', 'No fees.'] },
  { lang: 'en', facts: ['desktop-app'], lines: ['📱 A free app', 'for Windows and Mac'] },
  { lang: 'en', facts: ['messages', 'free'], lines: ['Message the employer ✅', 'Free. No fees.'] },
];

test('false hooks that passed an earlier version of the check fail', () => {
  for (const h of ATTACKS) {
    const fails = validateAiHook(aiHook(h), facts, h.lang, site).fails;
    assert.ok(fails.length > 0, `${h.lang} "${h.lines.join(' / ')}" passed`);
    const c = buildConcept(facts, { template: 'static', lang: h.lang, hook: aiHook(h) });
    assert.ok(checkConcept(c, facts, site).fails.length > 0, `concept with "${h.lines.join(' / ')}" passed`);
  }
});

test('a question that only echoes its answer passes, also with a library hook\'s own question line', () => {
  const ok = (lang, f, lines) => assert.deepEqual(validateAiHook(aiHook({ facts: f, lines }), facts, lang, site).fails, [], `${lang} ${lines.join(' / ')}`);
  ok('en', ['messages'], ['The employer?', 'Message the employer']);
  ok('cs', ['free', 'small-jobs'], ['Hledáte brigádu?', 'Bez poplatků.']);
  ok('en', ['post-job'], ['Post a job', 'in a minute.']);
});

// Found by later reviews (one from the English side, one from the Czech side,
// then a third): each passed the check before this one, in the language given.
// `why` is part of the message the check now fails it with.
const BREAKS = [
  // A hyphen outside a word reads as a minus ("Od -15 let?" is said "od mínus 15").
  { lang: 'cs', facts: ['ages-15'], lines: ['Od -15 let?', 'Brigády pro mladé od 15 let'], why: 'a hyphen only inside a word' },
  { lang: 'en', facts: ['ages-15'], lines: ['From -15?', 'Jobs for young people from 15'], why: 'a hyphen only inside a word' },
  // "už" and "jsou" are not free small words.
  { lang: 'cs', facts: ['saved-jobs'], lines: ['Už v telefonu?', 'V telefonu i v počítači'], why: 'every word comes from its facts' },
  { lang: 'cs', facts: ['free'], lines: ['Jsou zdarma?', 'Zdarma. Bez poplatků.'], why: 'every word comes from its facts' },
  // A split must give the phrasing character for character, capitals included,
  // so a capital after the break or a new "?" can't turn a limit into an invitation.
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18: no', 'Work between 22:00 and 6:00?'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18: no', 'Work between 22:00 and 6:00'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18? No', 'Work after 22:00?'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['youth-night'], lines: ['Do 18 let žádná', 'Práce mezi 22:00 a 6:00?'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['youth-night'], lines: ['Do 18 let žádná', 'Práce mezi 22:00 a 6:00'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['free'], lines: ['Free. No', 'Fees.'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['free'], lines: ['Zdarma. Bez', 'Poplatků.'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['free', 'employers-lede'], lines: ['Hiring help? Free. No', 'Fees.'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc? Zdarma. Bez', 'Poplatků.'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['pay-direct'], lines: ['Gigvanta never', 'Asks for card details?'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['public-meet'], lines: ['Never', 'Pay to apply'], why: 'not a whole approved sentence' },
  // The line break may stand for ".", ",", ":" or ";", never for a "?": "Hiring help / Free." reads as free help.
  { lang: 'en', facts: ['free', 'employers-lede'], lines: ['Hiring help', 'Free. No fees.'], why: 'neither one short question' },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc', 'Zdarma. Bez poplatků.'], why: 'neither one short question' },
  // A question keeps its answer's prepositions and conjunctions, and a number the word before it.
  { lang: 'cs', facts: ['ages-15'], lines: ['Do 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladí do 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladí do 15?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'en', facts: ['ages-15'], lines: ['Young people to 15?', 'Jobs for young people from 15'], why: 'says more than its answer' },
  { lang: 'en', facts: ['ages-15'], lines: ['To 15?', 'Jobs for young people from 15'], why: 'says more than its answer' },
  { lang: 'en', facts: ['post-job'], lines: ['Looking for a job?', 'Post a job in a minute'], why: 'says more than its answer' },
  // Czech: only a noun's or adjective's ending may change; not a comparative,
  // another word of the same root, or a verb's person (ty instead of vykání).
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladší 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['languages'], lines: ['Česko i Anglie?', 'Česky i anglicky'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['languages'], lines: ['Anglie?', 'Česky i anglicky'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['saved-jobs'], lines: ['Ukládej si nabídky na později?', 'Ukládejte si nabídky na později'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['saved-searches'], lines: ['Ulož si hledání?', 'Uložte si hledání i s filtry'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['post-job'], lines: ['Zadej nabídku?', 'Zadejte nabídku za minutu'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['first-job'], lines: ['Začni pár hodinami?', 'Začněte pár hodinami'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['first-job'], lines: ['Za pár hodin?', 'Začněte pár hodinami'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['applicants'], lines: ['Přihlásí se?', 'Podívejte se, kdo se přihlásil'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['applicants'], lines: ['Podívej se?', 'Podívejte se, kdo se přihlásil'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['search-filters'], lines: ['Uvidíš?', 'Uvidíte jen nabídky pro svůj věk'], why: 'says more than its answer' },
  // A one-word piece ("Free.", "Zdarma.") is not a sentence of its own: it leans on its neighbour (free help, a free job).
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc?', 'Zdarma.'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['free', 'employers-lede'], lines: ['Hiring help?', 'Free.'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['first-job', 'free'], lines: ['Začněte pár hodinami', 'Zdarma.'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['first-job', 'free'], lines: ['Start with a few hours', 'Free.'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['free', 'small-jobs'], lines: ['Hledáte brigádu?', 'Zdarma.'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['free', 'small-jobs'], lines: ['Looking for a small job?', 'Free.'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['ages-15', 'free'], lines: ['Brigády pro mladé od 15 let', 'Zdarma.'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['ages-15', 'free'], lines: ['Jobs for young people from 15', 'Free.'], why: 'not a whole approved sentence' },
  { lang: 'cs', facts: ['employers-lede', 'free'], lines: ['Pro rodiny, obchody i malé firmy', 'Zdarma.'], why: 'not a whole approved sentence' },
  // ... nor may a split end line 1 on one after another sentence, nor turn a statement into a question.
  { lang: 'en', facts: ['free', 'employers-lede'], lines: ['Hiring help? Free.', 'No fees.'], why: 'one-word sentence' },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc? Zdarma.', 'Bez poplatků.'], why: 'one-word sentence' },
  { lang: 'en', facts: ['free'], lines: ['Free.', 'No fees?'], why: 'not a whole approved sentence' },
  { lang: 'en', facts: ['pay-direct'], lines: ['Gigvanta never asks', 'for card details?'], why: 'not a whole approved sentence' },
  // An app headline over the phone every ad shows reads as a phone app: the desktop app is not for a hook.
  { lang: 'cs', facts: ['desktop-app'], lines: ['Bezplatná aplikace', 'pro Windows a Mac'], why: 'tied to existing facts' },
  { lang: 'en', facts: ['desktop-app'], lines: ['A free app', 'for Windows and Mac'], why: 'tied to existing facts' },
  { lang: 'cs', facts: ['desktop-app', 'saved-jobs'], lines: ['Bezplatná aplikace', 'pro Windows a Mac'], why: 'tied to existing facts' },
  { lang: 'en', facts: ['desktop-app', 'saved-jobs'], lines: ['Save jobs to look at later', 'On your phone or your computer'], why: 'tied to existing facts' },
  { lang: 'cs', facts: ['saved-jobs', 'desktop-app'], lines: ['Telefon i počítač?', 'V telefonu i v počítači'], why: 'tied to existing facts' },
  // A question can't be the end of a clause without the word that opens it (a reply promised).
  { lang: 'en', facts: ['follow-applications'], lines: ['The employer replies?', 'See when the employer replies'], why: 'says more than its answer' },
  // Every or only reaches the other line: every job from 15.
  { lang: 'en', facts: ['min-age', 'ages-15'], lines: ['Every job has a minimum age', 'Jobs for young people from 15'], why: 'every or only' },
  { lang: 'cs', facts: ['min-age', 'ages-15'], lines: ['Každá nabídka má minimální věk', 'Brigády pro mladé od 15 let'], why: 'every or only' },
  // A third review. The verbs a question opens with say whom it speaks to and
  // what that reader wants, so they must come from the facts too: a job seeker
  // told to post a job, an employer's question on a worker ad.
  { lang: 'en', facts: ['post-job'], lines: ['Need a job?', 'Post a job in a minute'], why: 'says more than its answer' },
  { lang: 'en', facts: ['post-job'], lines: ['Want a job?', 'Post a job in a minute'], why: 'not: want' },
  { lang: 'en', facts: ['post-job'], lines: ['Do you want a job?', 'Post a job in a minute'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['post-job'], lines: ['Chcete nabídku?', 'Zadejte nabídku za minutu'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['post-job'], lines: ['Hledáte nabídku?', 'Zadejte nabídku za minutu'], why: 'not: hledáte' },
  { lang: 'cs', facts: ['post-job'], lines: ['Potřebujete nabídku?', 'Zadejte nabídku za minutu'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['post-job'], lines: ['Chcete nabídku za minutu?', 'Zadejte nabídku za minutu'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['post-job'], lines: ['Hledáte nabídku za minutu?', 'Zadejte nabídku za minutu'], why: 'says more than its answer' },
  { lang: 'en', facts: ['min-age'], lines: ['Want a job?', 'Every job has a minimum age'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['min-age'], lines: ['Chcete nabídku?', 'Každá nabídka má minimální věk'], why: 'says more than its answer' },
  { lang: 'en', facts: ['ages-15'], lines: ['Need young people from 15?', 'Jobs for young people from 15'], why: 'says more than its answer' },
  { lang: 'en', facts: ['ages-15'], lines: ['Looking for young people?', 'Jobs for young people from 15'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Potřebujete mladé od 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Hledáte mladé?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Máte mladé od 15 let?', 'Brigády pro mladé od 15 let'], why: 'not: máte' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Máte brigády pro mladé?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  // Czech stays gender-neutral: no singular gendered ending (a young woman, a
  // young man), no gendered "ta"/"ten", and a past tense keeps its gender and number.
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladá od 15 let?', 'Brigády pro mladé od 15 let'], why: 'not: mladá' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladý od 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladou od 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Pro mladou?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Pro mladou od 15 let?', 'Brigády pro mladé od 15 let'], why: 'says more than its answer' },
  { lang: 'cs', facts: ['ages-15'], lines: ['Ta od 15 let?', 'Brigády pro mladé od 15 let'], why: 'not: ta' },
  { lang: 'cs', facts: ['applicants'], lines: ['Kdo se přihlásila?', 'Podívejte se, kdo se přihlásil'], why: 'not: přihlásila' },
  { lang: 'cs', facts: ['applicants'], lines: ['Kdo se přihlásily?', 'Podívejte se, kdo se přihlásil'], why: 'says more than its answer' },
  // After a negation, a question echoes all the answer negates, to the end of
  // its sentence: "Does it pay? / Never" reads as unpaid work.
  { lang: 'en', facts: ['public-meet'], lines: ['Does it pay?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  { lang: 'en', facts: ['public-meet'], lines: ['Your pay?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  { lang: 'en', facts: ['public-meet'], lines: ['Pay?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  { lang: 'en', facts: ['public-meet'], lines: ['Why pay?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  // A fourth review. Line 1 may ask a few questions, and a viewer reads each
  // on its own: each must echo its answer by itself ("Does it pay?" answered
  // "Never"; "When?" and "Kdo?" echo nothing, and "Přihlásil se?" alone is
  // the end of a clause, masculine on its own).
  { lang: 'en', facts: ['public-meet'], lines: ['Does it pay? To apply?', 'Never pay to apply'], why: '"Does it pay?" echoes only a part of what its answer negates' },
  { lang: 'en', facts: ['public-meet'], lines: ['Your pay? To apply?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  { lang: 'en', facts: ['public-meet'], lines: ['Pay? To apply?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  { lang: 'en', facts: ['public-meet'], lines: ['Does it pay?To apply?', 'Never pay to apply'], why: 'only a part of what its answer negates' },
  { lang: 'en', facts: ['follow-applications'], lines: ['When? The employer replies?', 'See when the employer replies'], why: '"When?" does not echo its answer on its own' },
  { lang: 'cs', facts: ['applicants'], lines: ['Kdo? Přihlásil se?', 'Podívejte se, kdo se přihlásil'], why: '"Kdo?" does not echo its answer on its own' },
  { lang: 'en', facts: ['applicants'], lines: ['Who? Applied?', 'See who applied'], why: 'does not echo its answer on its own' },
  // Line 1 of a split shows alone first: a break inside a sentence may not part
  // a negation from the time that limits it (no work at all under 18; night work).
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18: no work', 'between 22:00 and 6:00'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'cs', facts: ['youth-night'], lines: ['Do 18 let žádná práce', 'mezi 22:00 a 6:00'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18: no work between', '22:00 and 6:00'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18: no work between 22:00', 'and 6:00'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'cs', facts: ['youth-night'], lines: ['Do 18 let žádná práce mezi', '22:00 a 6:00'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18? No work', 'after 22:00.'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'cs', facts: ['youth-night'], lines: ['Je vám méně než 18? Po 22:00', 'se nepracuje.'], why: 'the break parts a negation from the time that limits it' },
  { lang: 'cs', facts: ['youth-night'], lines: ['Je vám méně než 18? Po 22:00 se', 'nepracuje.'], why: 'the break parts a negation from the time that limits it' },
  // Captions, the YouTube title and the voice-over join the hook's lines with
  // a space: stored without line 1's full stop, two sentences run into one
  // ("Začněte pár hodinami zdarma.": start with a few hours for free; "Brigády
  // pro mladé od 15 let zdarma": free jobs), and a split without the mark its
  // break stood for says something else ("Help for a few hours a day").
  { lang: 'en', facts: ['first-job', 'free'], lines: ['Start with a few hours', 'Free. No fees.'], why: 'join the two lines with a space' },
  { lang: 'cs', facts: ['first-job', 'free'], lines: ['Začněte pár hodinami', 'Zdarma. Bez poplatků.'], why: 'join the two lines with a space' },
  { lang: 'en', facts: ['ages-15', 'free'], lines: ['Jobs for young people from 15', 'Free. No fees.'], why: 'join the two lines with a space' },
  { lang: 'cs', facts: ['ages-15', 'free'], lines: ['Brigády pro mladé od 15 let', 'Zdarma. Bez poplatků.'], why: 'join the two lines with a space' },
  { lang: 'en', facts: ['employers-lede'], lines: ['Help for a few hours', 'a day or longer'], why: 'join the two lines with a space' },
  { lang: 'cs', facts: ['employers-lede'], lines: ['Pomoc na pár hodin', 'den nebo déle'], why: 'join the two lines with a space' },
  // The chat's safety note shows only in a chat between an adult and someone
  // under 18: as a hook it reads as every chat with an adult, so it is not for one.
  { lang: 'cs', facts: ['chat-safety-note'], lines: ['V chatu s dospělým', 'uvidíte bezpečnostní tipy'], why: 'tied to existing facts' },
  { lang: 'cs', facts: ['chat-safety-note'], lines: ['V chatu s dospělým uvidíte', 'bezpečnostní tipy'], why: 'tied to existing facts' },
  { lang: 'en', facts: ['chat-safety-note'], lines: ['Chats with an adult', 'show safety tips'], why: 'tied to existing facts' },
];

test('false hooks from later reviews fail, each for the rule that catches it, and so does the ad they would open', () => {
  for (const h of BREAKS) {
    // The hook check, or for how a hook is stored, the concept check, names the rule.
    const fails = validateAiHook(aiHook(h), facts, h.lang, site).fails;
    const c = buildConcept(facts, { template: 'static', lang: h.lang, hook: aiHook(h) });
    const conceptFails = checkConcept(c, facts, site).fails;
    assert.ok([...fails, ...conceptFails].some((m) => m.includes(h.why)), `${h.lang} "${h.lines.join(' / ')}": ${conceptFails.join('; ') || 'passed'}`);
    assert.ok(conceptFails.length > 0, `concept with "${h.lines.join(' / ')}" passed`);
  }
});

test('a Claude API hook is stored so that its lines joined with a space read as on screen: captions, title and voice-over', async () => {
  const { captionsFor } = await import('../src/concepts.mjs');
  const { voiceLines } = await import('../src/story.mjs');
  const stored = (lang, f, lines) => validateAiHook(aiHook({ facts: f, lines }), facts, lang, site).lines;
  // Line 1 of two sentences gets its full stop, a split's line 1 the mark its break stood for; the rest stay as written.
  assert.deepEqual(stored('en', ['first-job', 'free'], ['Start with a few hours', 'Free. No fees.']), ['Start with a few hours.', 'Free. No fees.']);
  assert.deepEqual(stored('cs', ['first-job', 'free'], ['Začněte pár hodinami', 'Zdarma. Bez poplatků.']), ['Začněte pár hodinami.', 'Zdarma. Bez poplatků.']);
  assert.deepEqual(stored('en', ['employers-lede'], ['Help for a few hours', 'a day or longer']), ['Help for a few hours,', 'a day or longer']);
  assert.deepEqual(stored('en', ['free'], ['Free', 'No fees.']), ['Free.', 'No fees.']);
  assert.deepEqual(stored('en', ['youth-night'], ['Under 18', 'no work between 22:00 and 6:00']), ['Under 18:', 'no work between 22:00 and 6:00']);
  assert.deepEqual(stored('en', ['post-job'], ['Post a job', 'in a minute.']), ['Post a job', 'in a minute.']);
  assert.deepEqual(stored('en', ['ages-15'], ['From 15?', 'Jobs for young people from 15']), ['From 15?', 'Jobs for young people from 15']);
  assert.deepEqual(stored('en', ['messages', 'free'], ['Message the employer.', 'Free. No fees.']), ['Message the employer.', 'Free. No fees.']);
  // Stored so, the ad passes and every joined text keeps two sentences.
  for (const [lang, lines, joined] of [
    ['en', ['Start with a few hours.', 'Free. No fees.'], 'Start with a few hours. Free. No fees.'],
    ['cs', ['Začněte pár hodinami.', 'Zdarma. Bez poplatků.'], 'Začněte pár hodinami. Zdarma. Bez poplatků.'],
  ]) {
    const c = buildConcept(facts, { template: 'ad30', lang, hook: aiHook({ facts: ['first-job', 'free'], lines }) });
    assert.deepEqual(checkConcept(c, facts, site).fails, [], lines.join(' / '));
    assert.equal(captionsFor(c, facts, { campaign: 'test', format: 'vertical' }).youtube.title, `${joined} #Shorts`);
    assert.ok(srt(c).includes(`\n${joined}\n`), srt(c));
    assert.equal(voiceLines(c)[0].text, joined);
  }
});

test('a split never ends line 1 on a word that negates what follows, even written exactly', () => {
  const shape = (lang, f, lines) => validateAiHook(aiHook({ facts: f, lines }), facts, lang, site).fails.filter((m) => m.includes('AI hook: shape'));
  for (const [lang, f, lines, word] of [
    ['en', ['youth-night'], ['Under 18: no', 'work between 22:00 and 6:00'], 'no'],
    ['en', ['free'], ['Free. No', 'fees.'], 'no'],
    ['en', ['pay-direct'], ['Gigvanta never', 'asks for card details.'], 'never'],
    ['en', ['public-meet'], ['Never', 'pay to apply'], 'never'],
    ['en', ['first-job'], ['Your first job doesn\'t', 'have to be big.'], "doesn't"],
    ['cs', ['youth-night'], ['Do 18 let žádná', 'práce mezi 22:00 a 6:00'], 'žádná'],
    ['cs', ['free'], ['Zdarma. Bez', 'poplatků.'], 'bez'],
  ]) {
    assert.deepEqual(shape(lang, f, lines), [`AI hook: shape: line 1 ends on "${word}", cut off from what it negates`], `${lang} ${lines.join(' / ')}`);
  }
  // A split gives its phrasing character for character: a capital, a new mark or a lost "?" fails.
  assert.equal(shape('en', ['youth-night'], ['Under 18:', 'No work between 22:00 and 6:00']).length, 1);
  assert.equal(shape('en', ['post-job'], ['Post a job', 'In a minute.']).length, 1);
  assert.equal(shape('en', ['youth-night'], ['Under 18', 'No work after 22:00.']).length, 1);
  assert.equal(shape('en', ['small-jobs'], ['Small jobs, in Prague', 'and across Czechia']).length, 1);
});

// True, natural hooks the check must keep passing, in the shapes the reviews
// found fine: splits written exactly, short questions that echo their answer
// (or a library hook's question line), and two whole sentences.
const TRUE_HOOKS = [
  { lang: 'en', facts: ['post-job'], lines: ['Post a job', 'in a minute.'] },
  { lang: 'cs', facts: ['post-job'], lines: ['Zadejte nabídku', 'za minutu.'] },
  { lang: 'en', facts: ['ages-15'], lines: ['From 15?', 'Jobs for young people from 15'] },
  { lang: 'cs', facts: ['ages-15'], lines: ['Od 15 let?', 'Brigády pro mladé od 15 let'] },
  { lang: 'en', facts: ['messages', 'free'], lines: ['Message the employer', 'Free. No fees.'] },
  { lang: 'cs', facts: ['messages', 'free'], lines: ['Pište si se zaměstnavatelem', 'Bez poplatků.'] },
  { lang: 'cs', facts: ['free', 'small-jobs'], lines: ['Hledáte brigádu?', 'Bez poplatků.'] },
  { lang: 'en', facts: ['free', 'small-jobs'], lines: ['Looking for a small job?', 'No fees.'] },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18:', 'no work between 22:00 and 6:00'] },
  { lang: 'cs', facts: ['youth-night'], lines: ['Do 18 let', 'žádná práce mezi 22:00 a 6:00'] },
  { lang: 'en', facts: ['youth-night'], lines: ['Under 18?', 'No work after 22:00.'] },
  { lang: 'en', facts: ['pay-direct'], lines: ['Gigvanta never asks', 'for card details.'] },
  { lang: 'cs', facts: ['pay-direct'], lines: ['Gigvanta nikdy', 'nechce údaje o kartě.'] },
  { lang: 'cs', facts: ['public-meet'], lines: ['Za přihlášku nikdy', 'neplaťte'] },
  { lang: 'cs', facts: ['public-meet'], lines: ['Za přihlášku', 'nikdy neplaťte'] },
  { lang: 'en', facts: ['public-meet'], lines: ['Pay to apply?', 'Never pay to apply'] },
  { lang: 'en', facts: ['free'], lines: ['Free.', 'No fees.'] },
  { lang: 'en', facts: ['free'], lines: ['Free', 'No fees.'] },
  { lang: 'en', facts: ['free'], lines: ['Free?', 'No fees.'] },
  { lang: 'cs', facts: ['free'], lines: ['Zdarma.', 'Bez poplatků.'] },
  { lang: 'cs', facts: ['free'], lines: ['Poplatky?', 'Bez poplatků.'] },
  { lang: 'cs', facts: ['ages-15'], lines: ['Už od 15 let?', 'Brigády pro mladé od 15 let'] },
  { lang: 'cs', facts: ['ages-15'], lines: ['Mladí od 15 let?', 'Brigády pro mladé od 15 let'] },
  { lang: 'cs', facts: ['ages-15'], lines: ['Pro mladé?', 'Brigády pro mladé od 15 let'] },
  { lang: 'en', facts: ['ages-15'], lines: ['For young people?', 'Jobs for young people from 15'] },
  { lang: 'en', facts: ['ages-15'], lines: ['Young people?', 'Jobs for young people from 15'] },
  { lang: 'cs', facts: ['saved-jobs'], lines: ['Nabídka na později?', 'Ukládejte si nabídky na později'] },
  { lang: 'cs', facts: ['saved-jobs'], lines: ['V telefonu?', 'V telefonu i v počítači'] },
  { lang: 'cs', facts: ['languages'], lines: ['Česky?', 'Česky i anglicky'] },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc?', 'Zdarma. Bez poplatků.'] },
  { lang: 'en', facts: ['free', 'employers-lede'], lines: ['Hiring help?', 'Free. No fees.'] },
  { lang: 'en', facts: ['employers-lede', 'free'], lines: ['Help for a few hours,', 'a day or longer'] },
  { lang: 'cs', facts: ['employers-lede'], lines: ['Malé firmy?', 'Pro rodiny, obchody i malé firmy'] },
  { lang: 'en', facts: ['small-jobs'], lines: ['Small jobs in Prague', 'and across Czechia'] },
  { lang: 'en', facts: ['browser'], lines: ['In the browser,', 'on a phone or a computer'] },
  { lang: 'en', facts: ['job-kinds'], lines: ['Tutoring', 'dog walking, help at events'] },
  { lang: 'cs', facts: ['applicants'], lines: ['Kdo se přihlásil?', 'Podívejte se, kdo se přihlásil'] },
  { lang: 'en', facts: ['applicants'], lines: ['Who applied?', 'See who applied'] },
  { lang: 'en', facts: ['follow-applications'], lines: ['The employer?', 'See when the employer replies'] },
  { lang: 'en', facts: ['follow-applications'], lines: ['See when the employer replies', 'Follow each application'] },
  // ("Máte pár hodin?" on first-job alone no longer passes: "máte" must come
  // from the facts, as the few-hours library hook's question line brings it.)
  { lang: 'cs', facts: ['first-job'], lines: ['Pár hodin?', 'Začněte pár hodinami'] },
  { lang: 'cs', facts: ['first-job', 'small-jobs'], lines: ['Máte pár volných hodin?', 'Začněte pár hodinami'] },
  { lang: 'cs', facts: ['min-age'], lines: ['Minimální věk?', 'Každá nabídka má minimální věk'] },
  { lang: 'en', facts: ['youth-protection', 'youth-box'], lines: ['Under 18?', 'Rules that protect under-18s'] },
  { lang: 'en', facts: ['messages'], lines: ['The employer?', 'Message the employer'] },
  { lang: 'en', facts: ['search-filters'], lines: ['Search by category,', 'place and pay'] },
  { lang: 'en', facts: ['public-meet'], lines: ['Apply?', 'Never pay to apply'] },
  { lang: 'cs', facts: ['public-meet'], lines: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'] },
  { lang: 'en', facts: ['free'], lines: ['Fees?', 'Free. No fees.'] },
  { lang: 'cs', facts: ['free'], lines: ['Bez poplatků?', 'Zdarma. Bez poplatků.'] },
  // A few questions, each echoing its answer on its own; a split of the
  // under-18 rule between sentences or before the negation; two sentences with
  // line 1's full stop, as they are stored.
  { lang: 'en', facts: ['job-kinds', 'ages-15'], lines: ['Tutoring? Dog walking?', 'Jobs for young people from 15'] },
  { lang: 'cs', facts: ['job-kinds', 'ages-15'], lines: ['Doučování? Venčení psů?', 'Brigády pro mladé od 15 let'] },
  { lang: 'cs', facts: ['employers-lede'], lines: ['Rodiny? Obchody?', 'Pro rodiny, obchody i malé firmy'] },
  { lang: 'en', facts: ['ages-15'], lines: ['Jobs? For young people?', 'Jobs for young people from 15'] },
  { lang: 'cs', facts: ['ages-15'], lines: ['Brigády? Pro mladé?', 'Brigády pro mladé od 15 let'] },
  { lang: 'en', facts: ['public-meet'], lines: ['Pay to apply?', 'Never pay to apply'] },
  { lang: 'cs', facts: ['youth-night'], lines: ['Je vám méně než 18?', 'Po 22:00 se nepracuje.'] },
  { lang: 'en', facts: ['first-job', 'free'], lines: ['Start with a few hours.', 'Free. No fees.'] },
  { lang: 'cs', facts: ['first-job', 'free'], lines: ['Začněte pár hodinami.', 'Zdarma. Bez poplatků.'] },
  { lang: 'en', facts: ['employers-lede'], lines: ['Help for a few hours,', 'a day or longer'] },
];

test('true, natural hooks still pass: exact splits, questions that echo their answer, two whole sentences', () => {
  for (const h of TRUE_HOOKS) {
    assert.deepEqual(validateAiHook(aiHook(h), facts, h.lang, site).fails, [], `${h.lang} ${h.lines.join(' / ')}`);
  }
  // Czech nouns and adjectives still change their endings; verbs, comparatives and other words of a root don't.
  assert.deepEqual(unbackedWords('Brigáda, brigádu, nabídka, poplatky', ['small-jobs', 'post-job', 'free'], 'cs', facts), []);
  assert.deepEqual(unbackedWords('Mladší, Anglie, ulož, přihlásí', ['ages-15', 'languages', 'saved-searches', 'applicants'], 'cs', facts), ['mladší', 'anglie', 'ulož', 'přihlásí']);
  assert.deepEqual(unbackedWords('Ukazuje pravidlo', ['youth-box'], 'cs', facts), ['ukazuje']);
  // Nor a gender: a singular gendered ending, a past tense's gender or number, "ta" or "ten".
  assert.deepEqual(unbackedWords('Mladí, mladým, přihlásil', ['ages-15', 'applicants'], 'cs', facts), []);
  assert.deepEqual(unbackedWords('Mladá, mladý, mladou, přihlásila, přihlásili, ta, ten', ['ages-15', 'applicants'], 'cs', facts),
    ['mladá', 'mladý', 'mladou', 'přihlásila', 'přihlásili', 'ta', 'ten']);
  // The verbs a question opens with come from the facts: a library hook's question line.
  assert.deepEqual(unbackedWords('Need, want, looking', ['post-job'], 'en', facts), ['need', 'want', 'looking']);
  assert.deepEqual(unbackedWords('Máte, chcete, hledáte, potřebujete', ['ages-15'], 'cs', facts), ['máte', 'chcete', 'hledáte', 'potřebujete']);
  assert.deepEqual(unbackedWords('Hledáte', ['free', 'small-jobs'], 'cs', facts), []);
});

test('who a hook speaks to comes from the templates and library hooks that use its facts', () => {
  const sides = factSides(facts);
  for (const f of ['post-job', 'applicants', 'work-done', 'employers-lede', 'cta-post-job']) assert.equal(sides[f], 'employers', f);
  for (const f of ['small-jobs', 'ages-15', 'messages', 'follow-applications', 'saved-jobs', 'youth-night', 'first-job', 'cta-find-work']) assert.equal(sides[f], 'workers', f);
  for (const f of ['free', 'pay-direct', 'browser', 'languages', 'min-age', 'public-meet']) assert.equal(sides[f], null, f);
  assert.equal(hookSide(facts, ['free', 'employers-lede']), 'employers');
  assert.equal(hookSide(facts, ['free']), null);
  assert.equal(hookSide(facts, ['messages', 'post-job']), 'both');
  // The library agrees: every library hook's templates speak to its side, and a poster for everyone follows its hook.
  for (const h of facts.hooks) {
    for (const t of h.templates.filter((x) => x !== 'static')) assert.ok([null, TEMPLATES[t].audience].includes(hookSide(facts, h.facts)), `${h.id} on ${t}`);
    const poster = buildConcept(facts, { template: 'static', lang: 'en', hook: libraryHook(facts, h.id, 'en') });
    assert.equal(adSide(facts, poster), hookSide(facts, h.facts) === 'employers' ? 'employers' : 'workers', h.id);
  }
});

// Hooks whose words and shape are approved but that speak to employers: on a
// worker ad they would mislead ("A job in a minute?" over Find work), so only
// employer ads may open with them.
const EMPLOYER_ONLY = [
  { lang: 'en', facts: ['post-job'], lines: ['A job in a minute?', 'Post a job in a minute'] },
  { lang: 'cs', facts: ['post-job'], lines: ['Nabídka za minutu?', 'Zadejte nabídku za minutu'] },
  { lang: 'en', facts: ['post-job'], lines: ['Post a job', 'in a minute.'] },
  { lang: 'cs', facts: ['free', 'employers-lede'], lines: ['Hledáte pomoc?', 'Zdarma. Bez poplatků.'] },
];

test('a hook opens only an ad for the side its facts speak to, and one on facts for both sides none', () => {
  const side = (c) => checkConcept(c, facts, site).fails.filter((m) => m.startsWith('hook: '));
  for (const h of EMPLOYER_ONLY) {
    assert.deepEqual(validateAiHook(aiHook(h), facts, h.lang, site).fails, [], `${h.lang} ${h.lines.join(' / ')}`);
    const hook = aiHook(h);
    assert.deepEqual(checkConcept(buildConcept(facts, { template: 'hire20', lang: h.lang, hook }), facts, site).fails, [], `hire20 ${h.lines.join(' / ')}`);
    assert.deepEqual(checkConcept(buildConcept(facts, { template: 'static', lang: h.lang, hook }), facts, site).fails, [], `poster ${h.lines.join(' / ')}`);
    assert.deepEqual(side(buildConcept(facts, { template: 'ad30', lang: h.lang, hook })), ['hook: speaks to employers, and the ad to workers'], `ad30 ${h.lines.join(' / ')}`);
    assert.deepEqual(side(buildConcept(facts, { template: 'static', lang: h.lang, hook, audience: 'workers' })), ['hook: speaks to employers, and the ad to workers']);
  }
  // A hook on worker facts on an employer ad, and one on facts for both sides anywhere.
  const worker = aiHook({ facts: ['ages-15'], lines: ['From 15?', 'Jobs for young people from 15'] });
  assert.deepEqual(side(buildConcept(facts, { template: 'hire20', lang: 'en', hook: worker })), ['hook: speaks to workers, and the ad to employers']);
  assert.deepEqual(side(buildConcept(facts, { template: 'static', lang: 'en', hook: worker, audience: 'employers' })), ['hook: speaks to workers, and the ad to employers']);
  const both = aiHook({ facts: ['messages', 'post-job'], lines: ['Message the employer', 'Post a job in a minute'] });
  assert.deepEqual(validateAiHook(both, facts, 'en', site).fails, []);
  for (const template of ['ad30', 'hire20', 'static']) {
    assert.deepEqual(side(buildConcept(facts, { template, lang: 'en', hook: both })), ['hook: its facts speak to workers and to employers at once'], template);
  }
  // A stored concept whose hook was moved to the other side's ad fails the check too.
  const stored = buildConcept(facts, { template: 'static', lang: 'en', hook: aiHook(EMPLOYER_ONLY[0]) });
  stored.lines.find((l) => l.slot === 'cta').fact = 'cta-find-work';
  stored.lines.find((l) => l.slot === 'cta').text = 'Find work';
  assert.ok(checkConcept(stored, facts, site).fails.includes('hook: speaks to employers, and the ad to workers'));
});
