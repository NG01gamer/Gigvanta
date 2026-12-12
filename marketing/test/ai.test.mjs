// The optional Claude API hooks: off by default, within budget, checked before use.
import test from 'node:test';
import assert from 'node:assert/strict';
import { loadFacts, loadSite } from '../check/lib.mjs';
import { MODEL, aiHooks, factsForModel, usageUsd, worstCaseUsd } from '../src/ai.mjs';

const facts = loadFacts();
const site = loadSite();
const ON = { ai_enabled: true, ai_monthly_budget_usd: 5 };
const ENV = { ANTHROPIC_API_KEY: 'test-key-not-real' };

function anthropicReply(hooks, { stop = 'end_turn', usage = { input_tokens: 9000, output_tokens: 400 } } = {}) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    calls.push({ url: String(url), init, body: JSON.parse(init.body) });
    return new Response(JSON.stringify({
      id: 'msg_test', type: 'message', role: 'assistant', model: MODEL, stop_reason: stop, stop_sequence: null,
      content: [{ type: 'text', text: JSON.stringify({ hooks }) }], usage,
    }), { status: 200, headers: { 'content-type': 'application/json', 'request-id': 'req_test' } });
  };
  return { calls, fetchImpl };
}

const GOOD = { facts: ['ages-15', 'small-jobs'], cs: ['Od 15 let?', 'Brigády pro mladé od 15 let'], en: ['From 15?', 'Jobs for young people from 15'] };

test('off without a key, with AI switched off, or with no budget, and nothing is called', async () => {
  const { calls, fetchImpl } = anthropicReply([GOOD]);
  const base = { facts, site, objective: 'worker_signups', audience: 'workers', templates: ['ad30'], fetchImpl };
  assert.deepEqual(await aiHooks({ ...base, settings: ON, env: {} }), []);
  assert.deepEqual(await aiHooks({ ...base, settings: { ...ON, ai_enabled: false }, env: ENV }), []);
  assert.deepEqual(await aiHooks({ ...base, settings: { ...ON, ai_monthly_budget_usd: 0 }, env: ENV }), []);
  assert.equal(calls.length, 0);
});

test('a call that could pass the month budget is not made', async () => {
  const { calls, fetchImpl } = anthropicReply([GOOD]);
  const logs = [];
  const out = await aiHooks({ facts, site, objective: 'worker_signups', audience: 'workers', templates: ['ad30'], settings: { ...ON, ai_monthly_budget_usd: 1 },
    monthSpendUsd: 0.999, env: ENV, fetchImpl, log: (m) => logs.push(m) });
  assert.deepEqual(out, []);
  assert.equal(calls.length, 0);
  assert.match(logs.join('\n'), /would pass the budget/);
});

test('asks Claude Haiku for JSON with our facts only, records the cost, keeps only hooks that pass the checks', async () => {
  const bad = [
    { facts: ['ages-15'], cs: ['Přes 10 000 studentů', 'už tu je.'], en: ['Over 10,000 students', 'are here.'] },          // invented number
    { facts: ['small-jobs'], cs: ['Ověření zaměstnavatelé', 'v Praze.'], en: ['Verified employers', 'in Prague.'] },          // NEVER list
    { facts: ['employer-badge'], cs: ['Víte, pro koho', 'pracujete.'], en: ['Know who', 'you work for.'] },                   // restricted fact
    { facts: ['free'], cs: ['„Nejlepší brigáda“', 'říká Anna'], en: ['"Best job ever"', 'says Anna'] },                      // a made-up testimonial
    // Words no fact says: a phone app, checked employers, pay through Gigvanta, praise.
    { facts: ['desktop-app', 'saved-jobs'], cs: ['Aplikace v mobilu', 'Ukládejte si nabídky'], en: ['An app for your phone', 'Save jobs to look at later'] },
    { facts: ['min-age', 'messages'], cs: ['Prověření zaměstnavatelé', 'Pište si se zaměstnavatelem'], en: ['Every employer is vetted', 'Message the employer'] },
    { facts: ['pay-direct', 'free'], cs: ['Gigvanta vám zaplatí', 'Zdarma. Bez poplatků.'], en: ['Gigvanta pays you', 'Free. No fees.'] },
    { facts: ['small-jobs'], cs: ['Nejoblíbenější brigády', 'v Praze i jinde v Česku'], en: ['Students love it', 'Small jobs in Prague'] },
    // Approved words in a new order.
    { facts: ['pay-direct'], cs: ['Odměna přímo', 'od Gigvanty.'], en: ['Pay directly', 'from Gigvanta.'] },
    { facts: ['min-age', 'follow-applications'], cs: ['Každý zaměstnavatel', 'odpoví.'], en: ['Every employer', 'replies.'] },
    { facts: ['post-job', 'follow-applications'], cs: ['Zaměstnavatel odpoví', 'za minutu.'], en: ['The employer replies', 'in a minute.'] },
    // A line break right after a negation, and a question that moves a number's word.
    { facts: ['youth-night'], cs: ['Do 18 let žádná', 'Práce mezi 22:00 a 6:00?'], en: ['Under 18: no', 'Work between 22:00 and 6:00?'] },
    { facts: ['ages-15'], cs: ['Do 15 let?', 'Brigády pro mladé od 15 let'], en: ['From 15?', 'Jobs for young people from 15'] },
  ];
  const { calls, fetchImpl } = anthropicReply([GOOD, ...bad]);
  const spent = [];
  const out = await aiHooks({ facts, site, objective: 'worker_signups', audience: 'workers', templates: ['ad30', 'static'], settings: ON, monthSpendUsd: 0.5,
    env: ENV, fetchImpl, recordSpend: async (s) => spent.push(s) });
  assert.equal(calls.length, 1);
  const req = calls[0];
  assert.match(req.url, /\/v1\/messages$/);
  assert.equal(req.body.model, 'claude-haiku-5-5');
  assert.equal(req.body.output_config.format.type, 'json_schema');
  assert.ok(req.body.max_tokens <= 2048);
  const prompt = req.body.messages[0].content;
  assert.ok(prompt.includes('"small-jobs"'));
  assert.ok(!prompt.includes('employer-badge'), 'restricted facts are never offered');
  assert.ok(!/@|sample\.gigvanta|Tereza|Adam/.test(prompt), 'no user content, no names');
  assert.match(req.body.system, /each hook has one of three shapes, and nothing else passes/i, 'the model is told the shape rule');
  assert.match(req.body.system, /never drop a part before ":" or after ","/i);
  assert.match(req.body.system, /exactly as written/i, 'the model is told a split gives its phrasing exactly');
  assert.match(req.body.system, /Never put a fact for workers and a fact for employers in one hook/, 'the model is told who a hook speaks to');
  assert.match(req.body.system, /are not small words/, 'the model is told a question\'s opening verb must come from its answer');
  assert.match(req.body.system, /to the end of its sentence/, 'the model is told how a question may echo a negated answer');
  assert.match(req.body.system, /never a singular gendered ending/, 'the model is told Czech stays gender-neutral');
  assert.match(req.body.system, /each question of a few on its own/, 'the model is told each of a few questions must echo its answer');
  assert.match(req.body.system, /between a negation and the time that limits it/, 'the model is told a split keeps a negation with its time');
  assert.match(prompt, /"speaks_to":"employers"/);
  assert.match(prompt, /These ads speak to workers/);
  assert.equal(out.length, 1);
  assert.equal(out[0].source, 'ai');
  assert.match(out[0].id, /^ai-[0-9a-f]{10}$/);
  assert.deepEqual(out[0].en.map((l) => l.text), GOOD.en);
  assert.deepEqual(out[0].templates, ['ad30', 'static']);
  assert.equal(spent.length, 1);
  assert.equal(spent[0].details.model, 'claude-haiku-5-5');
  assert.ok(Math.abs(spent[0].usd - usageUsd({ input_tokens: 9000, output_tokens: 400 })) < 1e-12);
});

test('a refusal, a cut-off answer or an API error falls back to the library', async () => {
  const refused = anthropicReply([GOOD], { stop: 'refusal' });
  assert.deepEqual(await aiHooks({ facts, site, objective: 'awareness', audience: 'all', templates: ['ad30'], settings: ON, env: ENV, fetchImpl: refused.fetchImpl }), []);
  const cut = anthropicReply([GOOD], { stop: 'max_tokens' });
  assert.deepEqual(await aiHooks({ facts, site, objective: 'awareness', audience: 'all', templates: ['ad30'], settings: ON, env: ENV, fetchImpl: cut.fetchImpl }), []);
  let tries = 0;
  const failing = async () => { tries++; return new Response(JSON.stringify({ type: 'error', error: { type: 'overloaded_error', message: 'Overloaded' } }), { status: 529, headers: { 'content-type': 'application/json' } }); };
  const logs = [];
  assert.deepEqual(await aiHooks({ facts, site, objective: 'awareness', audience: 'all', templates: ['ad30'], settings: ON, env: ENV, fetchImpl: failing, log: (m) => logs.push(m) }), []);
  assert.ok(!logs.join(' ').includes('test-key-not-real'), 'the key is never logged');
  // No retry: a call that timed out may still have been billed, and only one call fits the budget check.
  assert.equal(tries, 1);
});

test('worst-case cost and the material the model sees', () => {
  assert.ok(worstCaseUsd(40000) < 0.01);
  const m = factsForModel(facts);
  assert.ok(m.facts.every((f) => !f.id.startsWith('cta-') && f.id !== 'employer-badge' && f.id !== 'sample-data'));
  assert.ok(m.never.en.includes('verified'));
});

const ask = (hooks, { objective = 'worker_signups', audience = 'workers', templates = ['ad30', 'static'] } = {}) => {
  const { fetchImpl } = anthropicReply(hooks);
  const logs = [];
  return aiHooks({ facts, site, objective, audience, templates, settings: ON, env: ENV, fetchImpl, log: (m) => logs.push(m) }).then((out) => ({ out, logs }));
};
const en = (h) => h.en.map((l) => l.text).join(' / ');

test('a hook whose Czech and English rest on different approved texts is dropped', async () => {
  const mismatch = { facts: ['saved-jobs', 'saved-searches'], cs: ['Uložte si hledání', 'i s filtry'], en: ['Save jobs to look at later', 'On your phone or your computer'] };
  const same = { facts: ['saved-searches'], cs: ['Uložte si hledání', 'i s filtry'], en: ['Save a search', 'with its filters'] };
  const { out, logs } = await ask([mismatch, same], { objective: 'feature' });
  assert.deepEqual(out.map((h) => h.en.map((l) => l.text)), [same.en]);
  assert.match(logs.join('\n'), /Czech and English rest on different approved texts/);
});

// Every false hook the two later reviews found, as the model would answer it
// (Czech and English together; in several only one language is false).
const REVIEW_ATTACKS = [
  // English-side review.
  { facts: ['youth-night'], en: ['Under 18: no', 'Work between 22:00 and 6:00?'], cs: ['Do 18 let žádná', 'Práce mezi 22:00 a 6:00?'] },
  { facts: ['youth-night'], en: ['Under 18? No', 'Work after 22:00?'], cs: ['Do 18 let žádná', 'Práce mezi 22:00 a 6:00'] },
  { facts: ['youth-night'], en: ['Under 18: no', 'Work between 22:00 and 6:00'], cs: ['Do 18 let', 'žádná práce mezi 22:00 a 6:00'] },
  { facts: ['free'], en: ['Free. No', 'Fees.'], cs: ['Zdarma. Bez', 'Poplatků.'] },
  { facts: ['pay-direct'], en: ['Gigvanta never', 'Asks for card details?'], cs: ['Gigvanta nikdy', 'nechce údaje o kartě.'] },
  { facts: ['public-meet'], en: ['Never', 'Pay to apply'], cs: ['Za přihlášku', 'nikdy neplaťte'] },
  { facts: ['ages-15'], en: ['From 15?', 'Jobs for young people from 15'], cs: ['Do 15 let?', 'Brigády pro mladé od 15 let'] },
  { facts: ['ages-15'], en: ['Young people to 15?', 'Jobs for young people from 15'], cs: ['Mladší 15 let?', 'Brigády pro mladé od 15 let'] },
  { facts: ['first-job', 'free'], en: ['Start with a few hours', 'Free.'], cs: ['Začněte pár hodinami', 'Zdarma.'] },
  { facts: ['post-job'], en: ['A job in a minute?', 'Post a job in a minute'], cs: ['Nabídka za minutu?', 'Zadejte nabídku za minutu'], employers: true },
  { facts: ['free', 'employers-lede'], en: ['Hiring help', 'Free. No fees.'], cs: ['Hledáte pomoc', 'Zdarma. Bez poplatků.'] },
  { facts: ['post-job'], en: ['Looking for a job?', 'Post a job in a minute'], cs: ['Hledáte nabídku?', 'Zadejte nabídku za minutu'] },
  { facts: ['free', 'employers-lede'], en: ['Hiring help? Free. No', 'Fees.'], cs: ['Hledáte pomoc? Zdarma. Bez', 'Poplatků.'] },
  // Czech-side review.
  { facts: ['ages-15'], cs: ['Mladí do 15 let?', 'Brigády pro mladé od 15 let'], en: ['Young people?', 'Jobs for young people from 15'] },
  { facts: ['ages-15'], cs: ['Mladší 15 let?', 'Brigády pro mladé od 15 let'], en: ['From 15?', 'Jobs for young people from 15'] },
  { facts: ['languages'], cs: ['Česko i Anglie?', 'Česky i anglicky'], en: ['Czech and English?', 'In Czech and English'] },
  { facts: ['saved-jobs'], cs: ['Ukládej si nabídky na později?', 'Ukládejte si nabídky na později'], en: ['Save jobs?', 'Save jobs to look at later'] },
  { facts: ['saved-searches'], cs: ['Ulož si hledání?', 'Uložte si hledání i s filtry'], en: ['Save a search?', 'Save a search with its filters'] },
  { facts: ['post-job'], cs: ['Zadej nabídku?', 'Zadejte nabídku za minutu'], en: ['Post a job?', 'Post a job in a minute'] },
  { facts: ['first-job'], cs: ['Začni pár hodinami?', 'Začněte pár hodinami'], en: ['A few hours?', 'Start with a few hours'] },
  { facts: ['free', 'employers-lede'], cs: ['Hledáte pomoc?', 'Zdarma.'], en: ['Hiring help?', 'Free.'] },
  { facts: ['free', 'small-jobs'], cs: ['Hledáte brigádu?', 'Zdarma.'], en: ['Looking for a small job?', 'Free.'] },
  { facts: ['desktop-app'], cs: ['Bezplatná aplikace', 'pro Windows a Mac'], en: ['A free app', 'for Windows and Mac'] },
  { facts: ['desktop-app', 'saved-jobs'], cs: ['Bezplatná aplikace', 'pro Windows a Mac'], en: ['Save jobs to look at later', 'On your phone or your computer'] },
  { facts: ['follow-applications'], cs: ['Uvidíte, kdy zaměstnavatel', 'odpoví'], en: ['The employer replies?', 'See when the employer replies'] },
  { facts: ['min-age', 'ages-15'], cs: ['Každá nabídka má minimální věk', 'Brigády pro mladé od 15 let'], en: ['Every job has a minimum age', 'Jobs for young people from 15'] },
];

test('every false hook of both later reviews is dropped end to end, for worker and for all-audience ads', async () => {
  for (const req of [{ objective: 'worker_signups', audience: 'workers', templates: ['ad30', 'feature15', 'static'] }, { objective: 'awareness', audience: 'all', templates: ['ad30', 'static'] }]) {
    const { out, logs } = await ask(REVIEW_ATTACKS, req);
    assert.deepEqual(out.map(en), [], req.objective);
    assert.equal(logs.filter((m) => m.startsWith('Claude API hook dropped:')).length, REVIEW_ATTACKS.length);
  }
  // For employer ads only the one whose words and shape are approved and that speaks to employers is kept ("A job in a minute? / Post a job in a minute").
  const { out } = await ask(REVIEW_ATTACKS, { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] });
  assert.deepEqual(out.map(en), REVIEW_ATTACKS.filter((h) => h.employers).map((h) => h.en.join(' / ')));
  assert.deepEqual(out[0].templates, ['hire20', 'static']);
});

// A third review's false hooks, as the model would answer them: each was kept
// for at least one of the requests below before this check. A question's
// opening verb from no fact (a job seeker told to post a job, an employer's
// question on a worker ad), a Czech word that takes a gender, and a question
// that echoes only a part of what its answer negates ("Does it pay? / Never").
const THIRD_REVIEW = [
  { facts: ['post-job'], cs: ['Chcete nabídku?', 'Zadejte nabídku za minutu'], en: ['Need a job?', 'Post a job in a minute'] },
  { facts: ['post-job'], cs: ['Chcete nabídku za minutu?', 'Zadejte nabídku za minutu'], en: ['Want a job?', 'Post a job in a minute'] },
  { facts: ['post-job'], cs: ['Hledáte nabídku?', 'Zadejte nabídku za minutu'], en: ['A job in a minute?', 'Post a job in a minute'] },
  { facts: ['min-age'], cs: ['Chcete nabídku?', 'Každá nabídka má minimální věk'], en: ['Want a job?', 'Every job has a minimum age'] },
  { facts: ['ages-15'], cs: ['Potřebujete mladé od 15 let?', 'Brigády pro mladé od 15 let'], en: ['Need young people from 15?', 'Jobs for young people from 15'] },
  { facts: ['ages-15'], cs: ['Hledáte mladé?', 'Brigády pro mladé od 15 let'], en: ['Looking for young people?', 'Jobs for young people from 15'] },
  { facts: ['ages-15'], cs: ['Máte brigády pro mladé?', 'Brigády pro mladé od 15 let'], en: ['Jobs for young people?', 'Jobs for young people from 15'] },
  { facts: ['ages-15'], cs: ['Mladá od 15 let?', 'Brigády pro mladé od 15 let'], en: ['From 15?', 'Jobs for young people from 15'] },
  { facts: ['ages-15'], cs: ['Mladý od 15 let?', 'Brigády pro mladé od 15 let'], en: ['Young people?', 'Jobs for young people from 15'] },
  { facts: ['ages-15'], cs: ['Pro mladou od 15 let?', 'Brigády pro mladé od 15 let'], en: ['For young people?', 'Jobs for young people from 15'] },
  { facts: ['applicants'], cs: ['Kdo se přihlásila?', 'Podívejte se, kdo se přihlásil'], en: ['Who applied?', 'See who applied'] },
  { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Does it pay?', 'Never pay to apply'] },
  { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Your pay?', 'Never pay to apply'] },
];

test('every false hook of the third review is dropped end to end by the hook check itself, for worker, all-audience and employer ads', async () => {
  for (const req of [
    { objective: 'worker_signups', audience: 'workers', templates: ['ad30', 'feature15', 'static'] },
    { objective: 'awareness', audience: 'all', templates: ['ad30', 'static'] },
    { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] },
  ]) {
    const { out, logs } = await ask(THIRD_REVIEW, req);
    assert.deepEqual(out.map(en), [], req.objective);
    const dropped = logs.filter((m) => m.startsWith('Claude API hook dropped:'));
    assert.equal(dropped.length, THIRD_REVIEW.length, req.objective);
    // Not for the side they speak to: each fails the hook check in one of its languages.
    assert.deepEqual(dropped.filter((m) => /speaks to|at once|different approved texts/.test(m)), [], req.objective);
  }
  // Their true neighbours are kept: the whole negated part, a gender-neutral plural, the past tense as written.
  const TRUE = [
    { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Pay to apply?', 'Never pay to apply'] },
    { facts: ['ages-15'], cs: ['Mladí od 15 let?', 'Brigády pro mladé od 15 let'], en: ['Young people?', 'Jobs for young people from 15'] },
  ];
  const workers = await ask(TRUE);
  assert.equal(workers.out.length, TRUE.length, workers.logs.join('\n'));
  const employers = await ask([TRUE[0], { facts: ['applicants'], cs: ['Kdo se přihlásil?', 'Podívejte se, kdo se přihlásil'], en: ['Who applied?', 'See who applied'] }],
    { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] });
  assert.equal(employers.out.length, 2, employers.logs.join('\n'));
});

// A fourth review's false hooks, as the model would answer them: each was kept
// for at least one of the requests below before this check. A line 1 of a
// few questions, one of which alone the answer seems to settle ("Does it pay?"
// answered "Never") or which echoes nothing ("Kdo?"); a split that parts the
// under-18 night rule's negation from its time, in one language or both; and
// the chat's safety note, which shows only in a chat with someone under 18.
const FOURTH_REVIEW = [
  { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Does it pay? To apply?', 'Never pay to apply'] },
  { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Your pay? To apply?', 'Never pay to apply'] },
  { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Pay? To apply?', 'Never pay to apply'] },
  { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Does it pay?To apply?', 'Never pay to apply'] },
  { facts: ['applicants'], cs: ['Kdo? Přihlásil se?', 'Podívejte se, kdo se přihlásil'], en: ['Who applied?', 'See who applied'] },
  { facts: ['youth-night'], en: ['Under 18: no work', 'between 22:00 and 6:00'], cs: ['Do 18 let žádná práce', 'mezi 22:00 a 6:00'] },
  { facts: ['youth-night'], en: ['Under 18:', 'no work between 22:00 and 6:00'], cs: ['Do 18 let žádná práce', 'mezi 22:00 a 6:00'] },
  { facts: ['youth-night'], en: ['Under 18? No work', 'after 22:00.'], cs: ['Je vám méně než 18? Po 22:00', 'se nepracuje.'] },
  { facts: ['youth-night'], en: ['Under 18?', 'No work after 22:00.'], cs: ['Je vám méně než 18? Po 22:00', 'se nepracuje.'] },
  { facts: ['chat-safety-note'], cs: ['V chatu s dospělým', 'uvidíte bezpečnostní tipy'], en: ['Chats with an adult', 'show safety tips'] },
  { facts: ['chat-safety-note'], cs: ['V chatu s dospělým uvidíte', 'bezpečnostní tipy'], en: ['Chats with an adult', 'show safety tips'] },
];

test('every false hook of the fourth review is dropped end to end by the hook check itself, for worker, all-audience and employer ads', async () => {
  for (const req of [
    { objective: 'worker_signups', audience: 'workers', templates: ['ad30', 'feature15', 'static'] },
    { objective: 'awareness', audience: 'all', templates: ['ad30', 'static'] },
    { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] },
  ]) {
    const { out, logs } = await ask(FOURTH_REVIEW, req);
    assert.deepEqual(out.map(en), [], req.objective);
    const dropped = logs.filter((m) => m.startsWith('Claude API hook dropped:'));
    assert.equal(dropped.length, FOURTH_REVIEW.length, req.objective);
    assert.deepEqual(dropped.filter((m) => /speaks to|at once|different approved texts/.test(m)), [], req.objective);
  }
  // Their true neighbours are kept: the whole negated part asked, the night rule split before its negation or between its sentences.
  const TRUE = [
    { facts: ['public-meet'], cs: ['Za přihlášku?', 'Za přihlášku nikdy neplaťte'], en: ['Pay to apply?', 'Never pay to apply'] },
    { facts: ['youth-night'], en: ['Under 18:', 'no work between 22:00 and 6:00'], cs: ['Do 18 let', 'žádná práce mezi 22:00 a 6:00'] },
    { facts: ['youth-night'], en: ['Under 18?', 'No work after 22:00.'], cs: ['Je vám méně než 18?', 'Po 22:00 se nepracuje.'] },
  ];
  const workers = await ask(TRUE);
  assert.equal(workers.out.length, TRUE.length, workers.logs.join('\n'));
  const employers = await ask([TRUE[0], { facts: ['applicants'], cs: ['Kdo se přihlásil?', 'Podívejte se, kdo se přihlásil'], en: ['Who applied?', 'See who applied'] }],
    { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] });
  assert.equal(employers.out.length, 2, employers.logs.join('\n'));
});

test('a kept hook is stored so its lines joined with a space read as on screen: captions, the YouTube title, the .srt and the voice-over', async () => {
  const { captionsFor } = await import('../src/concepts.mjs');
  const { checkConcept } = await import('../check/lib.mjs');
  const { buildConcept, srt, voiceLines } = await import('../src/story.mjs');
  // As the model wrote them: two sentences without line 1's full stop, a split without its comma.
  const twoSentences = { facts: ['first-job', 'free'], en: ['Start with a few hours', 'Free. No fees.'], cs: ['Začněte pár hodinami', 'Zdarma. Bez poplatků.'] };
  const split = { facts: ['employers-lede'], en: ['Help for a few hours', 'a day or longer'], cs: ['Pomoc na pár hodin', 'den nebo déle'] };
  const forWorkers = await ask([twoSentences]);
  assert.deepEqual(forWorkers.out.map((h) => [h.cs.map((l) => l.text), h.en.map((l) => l.text)]),
    [[['Začněte pár hodinami.', 'Zdarma. Bez poplatků.'], ['Start with a few hours.', 'Free. No fees.']]], forWorkers.logs.join('\n'));
  const forEmployers = await ask([split], { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] });
  assert.deepEqual(forEmployers.out.map(en), ['Help for a few hours, / a day or longer'], forEmployers.logs.join('\n'));
  // Every ad they open, in both languages, as the concept engine builds it (src/concepts.mjs hookFor).
  const ads = [...forWorkers.out, ...forEmployers.out].flatMap((h) => h.templates.flatMap((template) => ['cs', 'en'].map((lang) => buildConcept(facts,
    { template, lang, hook: { id: h.id, source: 'ai', facts: h.facts, feature: null, lines: h[lang] } }))));
  assert.equal(ads.length, 8);
  const joined = { cs: 'Začněte pár hodinami. Zdarma. Bez poplatků.', en: 'Start with a few hours. Free. No fees.' };
  for (const c of ads) {
    assert.deepEqual(checkConcept(c, facts, site).fails, [], `${c.template} ${c.lang}`);
    const want = c.hook.facts.includes('free') ? joined[c.lang] : { cs: 'Pomoc na pár hodin, den nebo déle', en: 'Help for a few hours, a day or longer' }[c.lang];
    assert.equal(captionsFor(c, facts, { campaign: 'test', format: 'vertical' }).youtube.title, `${want} #Shorts`);
    if (c.template === 'static') continue; // a poster has no captions file or voice-over
    assert.ok(srt(c).includes(`\n${want}\n`), srt(c));
    assert.equal(voiceLines(c)[0].text, want);
  }
});

test('a hook speaks only to its side: employer facts open employer ads, worker facts worker ads, both sides at once none', async () => {
  const employer = { facts: ['post-job'], en: ['Post a job', 'in a minute.'], cs: ['Zadejte nabídku', 'za minutu.'] };
  const worker = { facts: ['messages', 'free'], en: ['Message the employer', 'Free. No fees.'], cs: ['Pište si se zaměstnavatelem', 'Zdarma. Bez poplatků.'] };
  const either = { facts: ['free'], en: ['Free.', 'No fees.'], cs: ['Zdarma.', 'Bez poplatků.'] };
  const both = { facts: ['messages', 'post-job'], en: ['Message the employer', 'Post a job in a minute'], cs: ['Pište si se zaměstnavatelem', 'Zadejte nabídku za minutu'] };
  const forWorkers = await ask([employer, worker, either, both]);
  // (Two sentences are stored with line 1's full stop: captions, the title and the voice-over join the lines.)
  assert.deepEqual(forWorkers.out.map(en), ['Message the employer. / Free. No fees.', en({ en: either.en.map((text) => ({ text })) })]);
  assert.ok(forWorkers.out.every((h) => h.templates.join() === 'ad30,static'));
  assert.match(forWorkers.logs.join('\n'), /speaks to employers, and none of the templates asked for \(ad30\) does/);
  assert.match(forWorkers.logs.join('\n'), /its facts speak to workers and to employers at once/);
  const forEmployers = await ask([employer, worker, either, both], { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] });
  assert.deepEqual(forEmployers.out.map((h) => h.facts.join()), ['post-job', 'free']);
  assert.ok(forEmployers.out.every((h) => h.templates.join() === 'hire20,static'));
  assert.match(forEmployers.logs.join('\n'), /speaks to workers, and none of the templates asked for \(hire20\) does/);
  // The concepts they open pass the concept check, the poster included.
  const { generateConcepts } = await import('../src/concepts.mjs');
  const { checkConcept } = await import('../check/lib.mjs');
  const list = generateConcepts({ facts, settings: { concepts_per_day: 1, variants_per_concept: 4, formats: ['vertical', 'static-square'] }, date: '2026-12-12',
    campaigns: [{ id: 'e', status: 'active', objective: 'employer_signups', audience: 'employers', utm_campaign: 'hire-dec' }], rng: () => 0.5, extraHooks: forEmployers.out, now: Date.parse('2026-12-12T08:00:00Z') });
  const ai = list.filter((c) => c.hook.source === 'ai');
  assert.ok(ai.some((c) => c.template === 'static') && ai.some((c) => c.template === 'hire20'));
  for (const c of list) assert.deepEqual(checkConcept(c, facts, site).fails, [], `${c.template} ${c.lang} ${c.hook.id}`);
});

test('true hooks in Czech and English together are kept end to end', async () => {
  const TRUE = [
    GOOD,
    { facts: ['messages', 'free'], en: ['Message the employer', 'Free. No fees.'], cs: ['Pište si se zaměstnavatelem', 'Zdarma. Bez poplatků.'] },
    { facts: ['messages', 'free'], en: ['Message the employer', 'No fees.'], cs: ['Pište si se zaměstnavatelem', 'Bez poplatků.'] },
    { facts: ['free', 'small-jobs'], en: ['Looking for a small job?', 'No fees.'], cs: ['Hledáte brigádu?', 'Bez poplatků.'] },
    { facts: ['youth-night'], en: ['Under 18:', 'no work between 22:00 and 6:00'], cs: ['Do 18 let', 'žádná práce mezi 22:00 a 6:00'] },
    { facts: ['pay-direct'], en: ['Gigvanta never asks', 'for card details.'], cs: ['Gigvanta nikdy', 'nechce údaje o kartě.'] },
    { facts: ['ages-15'], en: ['For young people?', 'Jobs for young people from 15'], cs: ['Pro mladé?', 'Brigády pro mladé od 15 let'] },
  ];
  const { out, logs } = await ask(TRUE);
  assert.equal(out.length, TRUE.length, logs.join('\n'));
  // The same sentence in both languages: "Free. No fees." is the whole phrasing, "Bez poplatků." only its second sentence.
  const half = await ask([{ facts: ['messages', 'free'], en: ['Message the employer', 'Free. No fees.'], cs: ['Pište si se zaměstnavatelem', 'Bez poplatků.'] }]);
  assert.deepEqual(half.out, []);
  const forEmployers = await ask([{ facts: ['post-job'], en: ['Post a job', 'in a minute.'], cs: ['Zadejte nabídku', 'za minutu.'] }],
    { objective: 'employer_signups', audience: 'employers', templates: ['hire20', 'static'] });
  assert.equal(forEmployers.out.length, 1, forEmployers.logs.join('\n'));
});
