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

const GOOD = { facts: ['ages-15', 'small-jobs'], cs: ['Volno po škole?', 'Brigády od 15 let.'], en: ['Free after school?', 'Small jobs from 15.'] };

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
  const failing = async () => new Response(JSON.stringify({ type: 'error', error: { type: 'overloaded_error', message: 'Overloaded' } }), { status: 529, headers: { 'content-type': 'application/json' } });
  const logs = [];
  assert.deepEqual(await aiHooks({ facts, site, objective: 'awareness', audience: 'all', templates: ['ad30'], settings: ON, env: ENV, fetchImpl: failing, log: (m) => logs.push(m) }), []);
  assert.ok(!logs.join(' ').includes('test-key-not-real'), 'the key is never logged');
});

test('worst-case cost and the material the model sees', () => {
  assert.ok(worstCaseUsd(40000) < 0.01);
  const m = factsForModel(facts);
  assert.ok(m.facts.every((f) => !f.id.startsWith('cta-') && f.id !== 'employer-badge' && f.id !== 'sample-data'));
  assert.ok(m.never.en.includes('verified'));
});
