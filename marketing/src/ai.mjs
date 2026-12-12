// Optional: new hook phrasings from the Claude API. OFF unless all of these
// hold: ANTHROPIC_API_KEY is set, the admin switched AI on in the dashboard
// (marketing_settings.ai_enabled), and this month's recorded spend plus the
// call's worst-case cost stays within the monthly budget the admin set.
//
// The model sees only our own facts (src/facts.json: ids, what each means,
// their approved phrasings, the library hooks and the NEVER list), never any
// user content. It answers in JSON (structured output); every hook it writes
// must pass check/lib.mjs validateAiHook in both languages, or it is dropped.
// Every call's cost is recorded (marketing_spend) through recordSpend. Any
// error means no AI hooks: the library is used instead.
import Anthropic from '@anthropic-ai/sdk';
import { createHash } from 'node:crypto';
import { validateAiHook } from '../check/lib.mjs';

export const MODEL = 'claude-haiku-5-5';
// USD per token (Claude Haiku 5.5, prompts up to 100K tokens).
export const PRICE = { input: 0.10 / 1e6, output: 0.50 / 1e6 };
export const MAX_TOKENS = 2048;

const SYSTEM = `You write short opening hooks for video advertisements for Gigvanta (gigvanta.eu), a Czech website for small jobs.
Rules, all of them strict:
- Use ONLY the facts given. Say nothing they do not say. No numbers except those in the facts. No statistics, prices, user counts, testimonials, quotes, reviews, promises or guarantees.
- Each hook is two short lines (at most 32 characters each) that work as the first second of a video, in Czech (cs) and in English (en) with the same meaning.
- Czech: polite plural (vykání), gender-neutral wording; never "ti, kdo".
- No links, handles, hashtags, emoji or exclamation marks in a row. Sentence case.
- Never use any word from the NEVER list.
- For each hook, list the ids of the facts it is built on.`;

/** The facts the model may use, without anything restricted. */
export function factsForModel(facts) {
  const usable = Object.entries(facts.facts).filter(([id, f]) => !f.restricted && f.kind !== 'disclosure' && !id.startsWith('cta-') && id !== 'slogan');
  return {
    facts: usable.map(([id, f]) => ({ id, about: f.about, cs: f.cs.map((p) => p.text), en: f.en.map((p) => p.text) })),
    example_hooks: facts.hooks.map((h) => ({ facts: h.facts, cs: h.cs.map((l) => l.text), en: h.en.map((l) => l.text) })),
    never: facts.never,
  };
}

/** Worst-case cost of one call in USD: every input character a token, and max_tokens out. */
export function worstCaseUsd(promptChars) {
  return promptChars * PRICE.input + MAX_TOKENS * PRICE.output;
}

/** The cost of a finished call from its usage. */
export function usageUsd(usage) {
  const input = (usage.input_tokens || 0) + (usage.cache_creation_input_tokens || 0) + (usage.cache_read_input_tokens || 0);
  return input * PRICE.input + (usage.output_tokens || 0) * PRICE.output;
}

/**
 * aiHooks({facts, objective, audience, settings, monthSpendUsd, recordSpend}) -> [hook, ...]
 * Each hook: {id: 'ai-<hash>', source: 'ai', facts, audiences, templates, objectives, cs: [lines], en: [lines]}
 * in the library's shape, already validated in both languages. [] when off,
 * over budget, or on any error.
 */
export async function aiHooks({ facts, site = null, objective, audience, templates, settings, monthSpendUsd = 0, recordSpend = async () => {},
  env = process.env, fetchImpl = undefined, log = () => {}, count = 3 }) {
  if (!env.ANTHROPIC_API_KEY || !settings || !settings.ai_enabled) return [];
  const budget = Number(settings.ai_monthly_budget_usd || 0);
  const material = JSON.stringify(factsForModel(facts));
  const ask = `Facts (JSON):\n${material}\n\nWrite ${count} new hooks for the objective "${objective}" and the audience "${audience}". They must differ from the example hooks.`;
  const worst = worstCaseUsd(SYSTEM.length + ask.length);
  if (!(monthSpendUsd + worst <= budget)) {
    log(`Claude API skipped: this month's spend ${monthSpendUsd.toFixed(4)} USD + up to ${worst.toFixed(4)} USD would pass the budget of ${budget.toFixed(2)} USD`);
    return [];
  }
  const ids = JSON.parse(material).facts.map((f) => f.id);
  const schema = {
    type: 'object',
    properties: {
      hooks: { type: 'array', items: { type: 'object', properties: {
        facts: { type: 'array', items: { type: 'string', enum: ids } },
        cs: { type: 'array', items: { type: 'string' } },
        en: { type: 'array', items: { type: 'string' } },
      }, required: ['facts', 'cs', 'en'], additionalProperties: false } },
    },
    required: ['hooks'],
    additionalProperties: false,
  };
  let response;
  try {
    const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY, maxRetries: 1, timeout: 60_000, ...(fetchImpl ? { fetch: fetchImpl } : {}) });
    response = await client.messages.create({
      model: MODEL,
      max_tokens: MAX_TOKENS,
      system: SYSTEM,
      messages: [{ role: 'user', content: ask }],
      output_config: { effort: 'low', format: { type: 'json_schema', schema } },
    });
  } catch (e) {
    log(`Claude API call failed (${e && e.status ? e.status : e && e.name}); using the hook library`);
    return [];
  }
  const usd = usageUsd(response.usage || {});
  try {
    await recordSpend({ usd, details: { model: MODEL, input_tokens: response.usage?.input_tokens || 0, output_tokens: response.usage?.output_tokens || 0 } });
  } catch (e) {
    log(`could not record the Claude API cost: ${e.message}`);
  }
  if (response.stop_reason !== 'end_turn') {
    log(`Claude API stopped with ${response.stop_reason}; using the hook library`);
    return [];
  }
  let data;
  try {
    const text = response.content.filter((b) => b.type === 'text').map((b) => b.text).join('');
    data = JSON.parse(text);
  } catch {
    log('Claude API answer was not JSON; using the hook library');
    return [];
  }
  const out = [];
  for (const h of Array.isArray(data && data.hooks) ? data.hooks : []) {
    const factsOf = Array.isArray(h.facts) ? [...new Set(h.facts)] : [];
    const asHook = (lang) => ({ id: 'ai', source: 'ai', facts: factsOf, lines: (Array.isArray(h[lang]) ? h[lang] : []).map((t) => ({ text: String(t).trim(), accent: '' })) });
    const fails = ['cs', 'en'].flatMap((lang) => validateAiHook(asHook(lang), facts, lang, site).fails);
    if (fails.length) { log(`Claude API hook dropped: ${fails[0]}`); continue; }
    const cs = asHook('cs').lines;
    const en = asHook('en').lines;
    const id = `ai-${createHash('sha256').update(JSON.stringify([cs, en])).digest('hex').slice(0, 10)}`;
    out.push({ id, source: 'ai', facts: factsOf, audiences: [audience], objectives: [objective], templates: templates.filter((t) => t !== 'feature15'), cs, en });
  }
  log(`Claude API: ${out.length} of ${(data.hooks || []).length} new hooks passed the checks (${usd.toFixed(5)} USD)`);
  return out;
}
