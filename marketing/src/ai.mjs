// Optional: new hook phrasings from the Claude API. OFF unless all of these
// hold: ANTHROPIC_API_KEY is set, the admin switched AI on in the dashboard
// (marketing_settings.ai_enabled), and this month's recorded spend plus the
// call's worst-case cost stays within the monthly budget the admin set.
//
// The model sees only our own facts (src/facts.json: ids, what each means,
// whom each speaks to, their approved phrasings, the library hooks and the
// NEVER list), never any user content. It answers in JSON (structured
// output). A hook it writes is dropped unless all of these hold:
//  - it passes check/lib.mjs validateAiHook in both languages: among other
//    rules an approved shape (hookShape): one approved phrasing (or library
//    hook) of its facts split over two lines exactly as written, capitals and
//    marks included, never cut right after a negation nor between a negation
//    and the time that limits it; a short question, or a few, each of which
//    only echoes the whole approved sentence (of two words or more) that
//    answers it (its opening verb too, and after a negation all the answer
//    negates; in Czech no gender of its own); or two whole approved sentences
//    of its facts. Any word its facts don't say is a small word
//    (unbackedWords), and every number is in its facts;
//  - its Czech and English rest on the same approved texts in the same shape
//    (sameHookSources);
//  - it speaks to the side of at least one of the video templates asked for
//    (hookSide: a hook on a fact for employers, such as post-job or
//    employers-lede, only opens employer ads; one on facts for workers only
//    worker ads; one on facts for both sides none). It then opens those
//    templates and the poster made beside them, whose check (checkConcept)
//    holds it to the same side.
// A kept hook is stored as the check gives it back, line 1 ending as in
// running text (a split's mark at the break, the first of two sentences'
// full stop), because captions, the YouTube title and the voice-over join the
// two lines with a space; checkConcept holds every ad to that.
// Facts that need their context (marked "hook": false) are never offered. So
// the model chooses which approved sentences open an ad and how to ask about
// them, within these rules; an admin still approves every ad before it is
// published. Every call's cost is recorded (marketing_spend) through
// recordSpend. One call per request, never retried (a call that timed out may
// still be billed). Any error means no AI hooks: the library is used instead.
import Anthropic from '@anthropic-ai/sdk';
import { createHash } from 'node:crypto';
import { sameHookSources, validateAiHook } from '../check/lib.mjs';
import { factSides, hookSide } from './story.mjs';
import { TEMPLATES } from './templates/specs.mjs';

export const MODEL = 'claude-haiku-5-5';
// USD per token (Claude Haiku 5.5, prompts up to 100K tokens).
export const PRICE = { input: 0.10 / 1e6, output: 0.50 / 1e6 };
export const MAX_TOKENS = 2048;

const SYSTEM = `You write short opening hooks for video advertisements for Gigvanta (gigvanta.eu), a Czech website for small jobs.
Rules, all of them strict:
- Use ONLY the facts given. Say nothing they do not say. No numbers except those in the facts. No statistics, prices, user counts, testimonials, quotes, reviews, ratings, promises or guarantees.
- Never contradict or blur these truths: there is no phone or mobile app (only a desktop app for Windows and Mac; the website works in any browser, also on a phone). Employers are not verified, checked or vetted. Gigvanta never handles pay, and pay is not instant: the worker and the employer agree on it directly. Jobs and help are paid; only Gigvanta itself is free. The under-18 rules apply only to under-18s. Workers are at least 15.
- Each hook has one of three shapes, and nothing else passes:
  1. Split: one phrasing of a fact (or one example hook built only on the facts you name) over the two lines exactly as written: line 1, a space and line 2 give the phrasing character for character, with its capitals. Keep a ".", ",", ":" or ";" that falls at the break at the end of line 1 (one left out is put back; a "?" or "!" may never be left out), and line 2 may add or drop a final "." or "!", never a "?". Never end line 1 on a word that negates what follows ("no", "not", "never", "without", "doesn't"; "žádný", "bez", "ani", "ne"): line 2 would read as the opposite. Never end line 1 on a one-word sentence after another sentence ("Hiring help? Free."). Line 1 shows alone first, so never break a sentence between a negation and the time that limits it ("Under 18: no work / between 22:00 and 6:00" reads as no work at all; "Je vám méně než 18? Po 22:00 / se nepracuje." as night work).
  2. Question: line 1 one short question, or a few (at most five words in all, each ending in "?", nothing else), and line 2 one whole phrasing of a fact, or one whole sentence of a phrasing of two words or more, exactly as written (not a line of an example hook). The question only echoes its answer, and so does each question of a few on its own ("Does it pay? To apply? / Never pay to apply" fails: "Does it pay?" alone is answered "Never"; so does "When? The employer replies?"): apart from small words (a, the, you, your, is, what; je, si, vám, co), its words are a run of the answer's words in the same order, its prepositions, conjunctions and clause words included (od 15 let, never do 15 let; from 15, never to 15; who, when; kdo, kdy), and a number keeps the word before it. The verbs need, want, looking (potřebujete, chcete, hledáte, máte) are not small words: they say whom the ad speaks to ("Need a job? / Post a job in a minute" tells a job seeker to post a job), so they too must be in that run. If the answer says no, never or without (žádný, bez, nikdy, ne-) before the words the question echoes, the question echoes everything from there to the end of its sentence ("Pay to apply? / Never pay to apply", never "Does it pay?" or "Pay?"). It never takes the end of a clause without the word that opens it ("The employer replies?" does not echo "See when the employer replies"). In Czech only a noun's or adjective's case or number ending may change, never a singular gendered ending (mladé or mladí, never mladá, mladý or mladou; no ten or ta), never a verb's person, gender or number (keep vykání: Uložte, never Ulož; přihlásil, never přihlásila), a comparative (mladé, never mladší) or another word from the same root (anglicky, never Anglie). Or the question is, word for word, the question line of an example hook built on facts you name that include the answer's fact. Never "every", "each", "all", "never", "no", "only", "Gigvanta" (každý, všichni, vždy, nikdy, žádný, jen, ne-, Gigvanta) in the question.
  3. Two sentences: two whole phrasings (or whole sentences of phrasings, two words or more each) of the facts you name, exactly as written, one per line; line 1 ends with a full stop (one left out is put back). A sentence that says every or only (každý, jen) goes only with another sentence of its own fact.
  Keep each phrasing's own punctuation and capitals. A whole sentence ends with ".", "!" or "?" in the phrasing: never drop a part before ":" or after ",". A one-word piece ("Free.", "Zdarma.") is not a sentence of its own. Only letters, digits and ordinary punctuation: no emoji or symbols. Name 1 to 3 facts.
- Who it speaks to: each fact says whether it speaks to workers, to employers or to either side (speaks_to). Never put a fact for workers and a fact for employers in one hook. A hook on a fact for employers only opens ads for employers, and one on facts for workers only ads for workers, so use facts for the side the ads speak to, or for either side.
- There is no mobile app: never put an app and a phone in the same hook.
- Each hook is two short lines (at most 32 characters each) that work as the first second of a video, in Czech (cs) and in English (en) with the same meaning: the same shape on the same phrasings in both.
- Czech: polite plural (vykání), gender-neutral wording; never "ti, kdo".
- No links, handles, hashtags, emoji or exclamation marks in a row.
- Never use any word from the NEVER list.
- For each hook, list the ids of the facts it is built on.`;

/** The facts the model may use, without anything restricted, each with the side it speaks to (factSides). */
export function factsForModel(facts) {
  const usable = Object.entries(facts.facts).filter(([id, f]) => !f.restricted && f.kind !== 'disclosure' && f.hook !== false && !id.startsWith('cta-') && id !== 'slogan');
  const sides = factSides(facts);
  return {
    facts: usable.map(([id, f]) => ({ id, about: f.about, speaks_to: sides[id] || 'either', cs: f.cs.map((p) => p.text), en: f.en.map((p) => p.text) })),
    example_hooks: facts.hooks.map((h) => ({ facts: h.facts, audiences: h.audiences, cs: h.cs.map((l) => l.text), en: h.en.map((l) => l.text) })),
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
 * aiHooks({facts, objective, audience, templates, settings, monthSpendUsd, recordSpend}) -> [hook, ...]
 * Each hook: {id: 'ai-<hash>', source: 'ai', facts, audiences, templates, objectives, cs: [lines], en: [lines]}
 * in the library's shape, already validated in both languages, on the same
 * approved texts in both, and kept only for the templates asked for whose
 * side it speaks to: the video templates of that side (never feature15, which
 * needs a library hook's feature) and, beside them, the poster. Its lines are
 * the ones validateAiHook gives back (`lines`: line 1 ending as in running
 * text). [] when off, over budget, or on any error.
 */
export async function aiHooks({ facts, site = null, objective, audience, templates, settings, monthSpendUsd = 0, recordSpend = async () => {},
  env = process.env, fetchImpl = undefined, log = () => {}, count = 3 }) {
  if (!env.ANTHROPIC_API_KEY || !settings || !settings.ai_enabled) return [];
  const budget = Number(settings.ai_monthly_budget_usd || 0);
  const material = JSON.stringify(factsForModel(facts));
  // The video templates asked for, and the side they speak to: a hook must speak to it, or to either side.
  const videos = (templates || []).filter((t) => TEMPLATES[t] && TEMPLATES[t].kind === 'video' && t !== 'feature15');
  const sidesAsked = [...new Set(videos.map((t) => TEMPLATES[t].audience))];
  const forSide = sidesAsked.length === 1 ? ` These ads speak to ${sidesAsked[0]}: use only facts that speak to ${sidesAsked[0]} or to either side.` : '';
  const ask = `Facts (JSON):\n${material}\n\nWrite ${count} new hooks for the objective "${objective}" and the audience "${audience}".${forSide} They must differ from the example hooks.`;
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
    const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY, maxRetries: 0, timeout: 60_000, ...(fetchImpl ? { fetch: fetchImpl } : {}) });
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
    const checked = ['cs', 'en'].map((lang) => validateAiHook(asHook(lang), facts, lang, site));
    const fails = checked.flatMap((r) => r.fails);
    if (!fails.length && !sameHookSources(...checked)) fails.push('AI hook: its Czech and English rest on different approved texts');
    // Who it speaks to: only templates of that side (hookSide), and the poster beside them.
    const side = hookSide(facts, factsOf);
    const fit = videos.filter((t) => !side || TEMPLATES[t].audience === side);
    if (!fails.length && side === 'both') fails.push('AI hook: its facts speak to workers and to employers at once');
    else if (!fails.length && !fit.length) fails.push(`AI hook: speaks to ${side || 'either side'}, and none of the templates asked for (${videos.join(', ') || 'none'}) does`);
    if (fails.length) { log(`Claude API hook dropped: ${fails[0]}`); continue; }
    // Stored as the check gives them back (validateAiHook `lines`): line 1
    // ends as in running text, since captions, the YouTube title and the
    // voice-over join the lines with a space ("Start with a few hours." /
    // "Free. No fees.", not "Start with a few hours Free. No fees.").
    const [cs, en] = checked.map((r) => r.lines.map((text) => ({ text, accent: '' })));
    const id = `ai-${createHash('sha256').update(JSON.stringify([cs, en])).digest('hex').slice(0, 10)}`;
    out.push({ id, source: 'ai', facts: factsOf, audiences: [audience], objectives: [objective], templates: [...fit, ...((templates || []).includes('static') ? ['static'] : [])], cs, en });
  }
  log(`Claude API: ${out.length} of ${(data.hooks || []).length} new hooks passed the checks (${usd.toFixed(5)} USD)`);
  return out;
}
