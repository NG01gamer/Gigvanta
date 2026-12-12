// Builds a concept: everything one advertisement says, line by line, each
// line carrying the fact it comes from (src/facts.json). Pure functions with
// no I/O, shared by the Remotion compositions (default props), the concept
// engine (src/concepts.mjs), the renderer (captions) and the checks.
//
// A concept:
//   { version, template, objective, audience, lang, variant, feature,
//     hook: { id, source: 'library'|'ai', facts: [...], lines: [{text, accent}, {text, accent}] },
//     lines: [{ slot, fact, text, accent }],   one per slot of the template
//     screens: [...], url: 'gigvanta.eu', storyboard: [{ from, until, slots, text }] }
import { FPS, TEMPLATES } from './templates/specs.mjs';

export const CONCEPT_VERSION = 1;

/** The phrasings of a fact in a language: [{text, accent}]. */
export function phrasings(facts, factId, lang) {
  const f = facts.facts[factId];
  return (f && Array.isArray(f[lang])) ? f[lang] : [];
}

/** Library hooks that suit a template (and objective, if given) in a language. */
export function hooksFor(facts, { template, objective = null, lang }) {
  return facts.hooks.filter((h) => h.templates.includes(template)
    && (!objective || h.objectives.includes(objective))
    && Array.isArray(h[lang]) && h[lang].length === 2);
}

/** A library hook as a concept's hook. */
export function libraryHook(facts, id, lang) {
  const h = facts.hooks.find((x) => x.id === id);
  if (!h) throw new Error(`unknown hook ${id}`);
  return { id: h.id, source: 'library', facts: [...h.facts], feature: h.feature || null, lines: h[lang].map((l) => ({ text: l.text, accent: l.accent || '' })) };
}

// --- who an ad speaks to ------------------------------------------------------
//
// An ad speaks to workers or to employers: it ends on their button (Find work,
// Post a job). A poster for anyone but employers ends on Find work, as below.
const sideOfAudience = (audience) => (audience === 'employers' ? 'employers' : audience === 'all' || !audience ? null : 'workers');

/**
 * Who each fact speaks to, read from what already uses it: the slots of the
 * templates made for one side (TEMPLATES[t].audience; a feature's facts fill
 * feature15, a worker template) and the audiences of the library hooks built
 * on it. 'employers' or 'workers' when only that side's ads and hooks use it
 * (post-job, applicants, work-done, employers-lede; small-jobs, messages,
 * ...), null when both sides do (free, pay-direct) or neither does (browser,
 * languages, min-age).
 */
export function factSides(facts) {
  const seen = {};
  const add = (id, side) => { if (side) (seen[id] ||= new Set()).add(side); };
  for (const spec of Object.values(TEMPLATES)) {
    const side = sideOfAudience(spec.audience);
    for (const slot of Object.values(spec.slots)) for (const f of slot.facts) add(f, side);
  }
  const featureSide = sideOfAudience(TEMPLATES.feature15.audience);
  for (const f of Object.values(facts.features || {})) { add(f.line, featureSide); add(f.sub, featureSide); }
  for (const h of facts.hooks || []) for (const a of h.audiences || []) for (const f of h.facts) add(f, sideOfAudience(a));
  return Object.fromEntries(Object.keys(facts.facts).map((id) => [id, seen[id] && seen[id].size === 1 ? [...seen[id]][0] : null]));
}

/** Who a hook built on these facts speaks to: 'employers', 'workers', 'both' (its facts speak to both sides) or null (to either). */
export function hookSide(facts, ids) {
  const sides = factSides(facts);
  const found = new Set((ids || []).map((id) => sides[id]).filter(Boolean));
  return found.size > 1 ? 'both' : found.size ? [...found][0] : null;
}

/** Who a concept speaks to: the side of the call to action it ends on (cta-post-job: employers, cta-find-work: workers). */
export function adSide(facts, concept) {
  const cta = ((concept && concept.lines) || []).find((l) => l.slot === 'cta');
  return cta ? factSides(facts)[cta.fact] || null : null;
}

// The facts a poster's line may use, by audience, in order of preference.
const POSTER_LINES = {
  workers: ['small-jobs', 'search-filters', 'free'],
  employers: ['post-job', 'applicants', 'free'],
  parents: ['youth-protection', 'small-jobs'],
  all: ['small-jobs', 'youth-protection', 'free'],
};

/** The screen (footage name without the language) a poster shows. */
export function posterScreen(facts, concept) {
  if (concept.feature) {
    const f = facts.features[concept.feature];
    return f.poster || f.screens[f.screens.length > 1 ? 1 : 0];
  }
  return concept.audience === 'employers' ? 'phone-applicants-new' : 'phone-jobs';
}

/**
 * buildConcept(facts, {template, lang, hook, objective, audience, variant, choices})
 * hook: a concept hook (libraryHook(...) or a checked AI hook).
 * choices: optional {slot: {fact, phrasing}} to vary the lines; anything not
 * chosen takes the slot's first fact and its default phrasing.
 */
export function buildConcept(facts, { template, lang, hook, objective = null, audience = null, variant = 'A', choices = {} }) {
  const spec = TEMPLATES[template];
  if (!spec) throw new Error(`unknown template ${template}`);
  if (!['cs', 'en'].includes(lang)) throw new Error(`unknown language ${lang}`);
  const feature = hook.feature || null;
  if (template === 'feature15' && !feature) throw new Error('feature15 needs a hook tied to a feature');
  // A poster for everyone speaks to the side its hook speaks to (hookSide), else to workers.
  const aud = audience || (template === 'static' ? (hookSide(facts, hook.facts) === 'employers' ? 'employers' : 'workers') : spec.audience);
  const featureSpec = feature ? facts.features[feature] : null;

  // The facts each slot may use: the template's, or the feature's for line/sub.
  const allowed = (slot) => {
    if (template === 'feature15' && slot === 'line') return [featureSpec.line];
    if (template === 'feature15' && slot === 'sub') return [featureSpec.sub];
    if (template === 'static' && slot === 'line') {
      if (featureSpec) return [featureSpec.line];
      return POSTER_LINES[aud].filter((f) => !hook.facts.includes(f));
    }
    if (template === 'static' && slot === 'cta') return [aud === 'employers' ? 'cta-post-job' : 'cta-find-work'];
    return spec.slots[slot].facts;
  };
  const defaultPhrasing = (slot, fact) => {
    if (template === 'feature15' && slot === 'sub') return featureSpec.subIndex || 0;
    const d = spec.slots[slot].phrasing || 0;
    // Counted in both languages, so Czech and English take the same phrasing.
    const n = Math.min(phrasings(facts, fact, 'cs').length, phrasings(facts, fact, 'en').length);
    // A slot with one fact that the hook already says takes the fact's next
    // phrasing, so the line doesn't say the hook again (hire20 after "Post a job / in a minute.").
    return spec.slots[slot].facts.length === 1 && hook.facts.includes(fact) && n > 1 ? (d + 1) % n : d;
  };

  const lines = [];
  for (const slot of Object.keys(spec.slots)) {
    const options = allowed(slot);
    const pick = choices[slot] || {};
    const fact = options.includes(pick.fact) ? pick.fact : options[0];
    const list = phrasings(facts, fact, lang);
    const idx = Number.isInteger(pick.phrasing) && pick.phrasing < list.length && pick.fact === fact ? pick.phrasing : Math.min(defaultPhrasing(slot, fact), list.length - 1);
    const p = list[idx];
    if (!p) throw new Error(`no ${lang} phrasing for ${fact} (${template}.${slot})`);
    lines.push({ slot, fact, text: p.text, accent: p.accent || '' });
  }

  const concept = {
    version: CONCEPT_VERSION,
    template, objective, audience: aud, lang, variant, feature,
    hook: { id: hook.id, source: hook.source || 'library', facts: [...hook.facts], lines: hook.lines.map((l) => ({ text: l.text, accent: l.accent || '' })) },
    lines,
    screens: [],
    url: facts.url,
  };
  concept.screens = template === 'feature15' ? [...featureSpec.screens]
    : template === 'static' ? [posterScreen(facts, concept)] : [...spec.screens];
  concept.storyboard = storyboard(concept);
  return concept;
}

/** The text of a slot in a concept ('' when the concept has none). */
export function lineText(concept, slot) {
  if (slot === 'hook') return concept.hook.lines.map((l) => l.text).join(' ');
  if (slot === 'url') return concept.url;
  const l = concept.lines.find((x) => x.slot === slot);
  return l ? l.text : '';
}

/** The caption windows of a concept, with their words. */
export function storyboard(concept) {
  const spec = TEMPLATES[concept.template];
  return spec.cues.map(([from, until, slots]) => ({ from, until, slots, text: cueText(concept, slots) }));
}

function cueText(concept, slots) {
  if (slots.includes('cta')) {
    const slogan = ['slogan1', 'slogan2'].map((s) => lineText(concept, s)).filter(Boolean).join(' ');
    return `${slogan}\n${lineText(concept, 'cta')}: ${concept.url}`;
  }
  return slots.map((s) => lineText(concept, s)).filter(Boolean).join('\n');
}

const stamp = (frame) => {
  const ms = Math.round(frame / FPS * 1000);
  const p = (n, w = 2) => String(n).padStart(w, '0');
  return `${p(Math.floor(ms / 3600000))}:${p(Math.floor(ms / 60000) % 60)}:${p(Math.floor(ms / 1000) % 60)},${p(ms % 1000, 3)}`;
};

/** The captions of a video concept as SubRip (.srt). */
export function srt(concept) {
  return storyboard(concept).map((c, i) => `${i + 1}\n${stamp(c.from)} --> ${stamp(c.until)}\n${c.text}\n`).join('\n');
}

/** The words a voice-over would read, per caption window (the hook and the lines, not the URL). */
export function voiceLines(concept) {
  return storyboard(concept).map((c) => ({ from: c.from, until: c.until,
    text: c.slots.includes('cta') ? `${lineText(concept, 'cta')}: ${concept.url}` : c.text.replace(/\n/g, ' ') }));
}
