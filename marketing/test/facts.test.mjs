// Facts and the fact checks: facts.json against the site, concepts against facts.json.
import test from 'node:test';
import assert from 'node:assert/strict';
import { checkConcept, checkFacts, loadFacts, loadSite, neverHits, numbersIn, validateAiHook } from '../check/lib.mjs';
import { buildConcept, hooksFor, libraryHook, srt } from '../src/story.mjs';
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
  const good = { id: 'ai-1', source: 'ai', facts: ['ages-15', 'small-jobs'], lines: [{ text: 'Free after school?', accent: '' }, { text: 'Small jobs from 15.', accent: '15.' }] };
  assert.deepEqual(validateAiHook(good, facts, 'en', site).fails, []);
  const bad = (patch) => validateAiHook({ ...good, ...patch }, facts, 'en', site).fails;
  assert.ok(bad({ lines: [{ text: 'Join 10,000 students', accent: '' }, { text: 'from 15.', accent: '' }] }).some((m) => m.includes('number 10,000')));
  assert.ok(bad({ lines: [{ text: '"Best job ever"', accent: '' }, { text: 'says Anna, 16', accent: '' }] }).length >= 2);
  assert.ok(bad({ facts: ['employer-badge'] }).some((m) => m.includes('tied to existing facts')));
  assert.ok(bad({ facts: ['no-such-fact'] }).some((m) => m.includes('tied to existing facts')));
  assert.ok(bad({ lines: [{ text: 'Verified employers', accent: '' }, { text: 'from 15.', accent: '' }] }).some((m) => m.includes('NEVER')));
  assert.ok(bad({ lines: [{ text: 'See gigvanta.eu', accent: '' }, { text: 'now', accent: '' }] }).some((m) => m.includes('links')));
  assert.ok(bad({ lines: [{ text: 'One line only', accent: '' }] }).some((m) => m.includes('two lines')));
  const c = buildConcept(facts, { template: 'ad30', lang: 'en', hook: good });
  assert.deepEqual(checkConcept(c, facts, site).fails, []);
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
