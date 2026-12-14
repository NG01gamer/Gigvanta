// The concept engine: what to make today.
//
//   objective (the active campaign's, or a daily rotation: awareness ->
//   worker_signups -> employer_signups -> feature) -> template and hook, chosen
//   by an epsilon-greedy bandit over (template, hook) from real results ->
//   the lines (facts only) -> variants A/B... (same lines, different hooks) ->
//   one concept per variant and language, with captions and tracked links.
//
// Learning: each published ad earns a reward from its latest views per day and
// the sign-ups attributed to it through its utm link (marketing_signups is a
// per-day count per utm_campaign and utm_source; a day's count is shared among
// the ads with that link live then, by their views). An ad without a campaign
// links with organic-YYYY-MM (the month it was made), and the database counts
// sign-ups under that name for this month's and last month's (20261227200000_
// marketing_organic.sql): they go to the organic ads of that month only, never
// to a campaign's ads, and a campaign's never to an organic ad. A sign-up weighs as much
// as 10,000 views a day. 80 % of the time the best (template, hook) wins, 20 %
// of the time a random one is tried (exploration); a hook never tried counts
// as average, so new hooks get their turn.
import { OBJECTIVES, ROTATION, TEMPLATES, VIDEO_FORMATS, STILL_FORMATS } from './templates/specs.mjs';
import { buildConcept, libraryHook, lineText, phrasings } from './story.mjs';

export const EPSILON = 0.2;
export const SIGNUP_WEIGHT = 10;          // reward of one sign-up = 10 x (1000 views a day)
export const ATTRIBUTION_DAYS = 14;       // a sign-up counts for ads published up to 14 days before it
export const PLATFORMS = ['tiktok', 'instagram', 'youtube', 'facebook'];
const DAY = 86400000;

/** A small seeded random generator (mulberry32), so a day's choices can be replayed in tests. */
export function seededRandom(seed) {
  let a = typeof seed === 'number' ? seed : [...String(seed)].reduce((h, c) => Math.imul(h ^ c.charCodeAt(0), 2654435761) >>> 0, 1779033703);
  return () => {
    a |= 0; a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// --- links and captions ------------------------------------------------------------

export const organicCampaign = (date) => `organic-${String(date).slice(0, 7)}`;
/** True for an organic post's link name (organic-YYYY-MM), as the database tells them (private.marketing_is_organic). */
export const isOrganicCampaign = (name) => /^organic-\d{4}-(0[1-9]|1[0-2])$/.test(String(name ?? ''));

/** The utm_campaign of an ad's tracked link, or null. */
export function linkCampaign(link) {
  try { return new URL(link).searchParams.get('utm_campaign'); } catch { return null; }
}

/** https://gigvanta.eu/?utm_campaign=<campaign>&utm_source=<platform> */
export function utmLink(campaign, platform) {
  if (!PLATFORMS.includes(platform)) throw new Error(`unknown platform ${platform}`);
  if (!/^[a-z0-9-]{3,40}$/.test(campaign)) throw new Error(`bad utm_campaign ${campaign}`);
  return `https://gigvanta.eu/?utm_campaign=${campaign}&utm_source=${platform}`;
}

/** The same link for another platform (the publisher posts to the platform the admin chose). */
export function linkFor(link, platform) {
  const u = new URL(link);
  return utmLink(u.searchParams.get('utm_campaign'), platform);
}

const sentence = (t) => (/[.?!:]$/.test(t.trim()) ? t.trim() : `${t.trim()}.`);
const MAIN_LINES = { ad30: ['home', 'apply', 'free'], hire20: ['post', 'applicants', 'free'], feature15: ['line', 'sub'], static: ['line'] };

/**
 * captionsFor(concept, facts, {campaign, format}) -> {tiktok, instagram, youtube, facebook}
 * each {caption, hashtags, link} (+ title for YouTube), built from the
 * concept's own lines (facts only), the call to action and the tracked link.
 */
export function captionsFor(concept, facts, { campaign, format = 'vertical' }) {
  const lang = concept.lang;
  const tags = facts.hashtags[lang];
  const hashtags = [...new Set([...tags.common, ...(tags[concept.audience] || tags.workers)])].slice(0, 5);
  const hook = concept.hook.lines.map((l) => l.text).join(' ');
  const body = (MAIN_LINES[concept.template] || []).map((s) => lineText(concept, s)).filter(Boolean).map(sentence).join(' ');
  const cta = lineText(concept, 'cta');
  const sample = sentence(lineText(concept, 'sample'));
  const out = {};
  for (const platform of PLATFORMS) {
    const link = utmLink(campaign, platform);
    const shortForm = platform === 'tiktok' || platform === 'instagram';
    // Links in TikTok and Instagram captions aren't clickable: the address is written out.
    const caption = shortForm
      ? `${hook}\n${body}\n${cta}: ${facts.url}\n${hashtags.join(' ')}`
      : `${hook}\n${body}\n${cta}: ${link}\n\n${sample}\n${hashtags.join(' ')}`;
    out[platform] = { caption: caption.slice(0, 2200), hashtags, link };
    if (platform === 'youtube') {
      out[platform].title = `${hook}${format === 'vertical' ? ' #Shorts' : ''}`.slice(0, 100);
    }
  }
  return out;
}

// --- objectives ------------------------------------------------------------------------

const dayNumber = (date) => Math.floor(Date.parse(`${String(date).slice(0, 10)}T00:00:00Z`) / DAY);

/** Campaigns running on a date (status active, within their dates). */
export function activeCampaigns(campaigns, date) {
  const d = String(date).slice(0, 10);
  return (campaigns || []).filter((c) => c.status === 'active' && (!c.starts_on || c.starts_on <= d) && (!c.ends_on || c.ends_on >= d))
    .sort((a, b) => String(a.created_at || '').localeCompare(String(b.created_at || '')) || String(a.id).localeCompare(String(b.id)));
}

/** What each of today's n concepts is for: [{objective, audience, campaign|null, utm_campaign, languages, platforms}]. */
export function planObjectives({ campaigns, date, n, languages = ['cs', 'en'] }) {
  const active = activeCampaigns(campaigns, date);
  return Array.from({ length: n }, (_, i) => {
    if (active.length) {
      const c = active[i % active.length];
      return { objective: c.objective, audience: c.audience, campaign: c, utm_campaign: c.utm_campaign,
        languages: (c.languages && c.languages.length ? c.languages : languages).filter((l) => languages.includes(l)),
        platforms: c.platforms && c.platforms.length ? c.platforms : PLATFORMS };
    }
    const objective = ROTATION[(dayNumber(date) * n + i) % ROTATION.length];
    return { objective, audience: OBJECTIVES[objective].audience, campaign: null, utm_campaign: organicCampaign(date), languages, platforms: PLATFORMS };
  });
}

// --- learning -------------------------------------------------------------------------

export const armKey = (template, hookId) => `${template}:${hookId}`;

/**
 * learn({ads, metrics, signups, now}) -> {arms: {key: {n, reward, mean}}, ads: {id: {utm_campaign, views, viewsPerDay, signups, reward}}}
 * ads: marketing_ads rows (published ones count); metrics: marketing_metrics rows; signups: marketing_signups rows,
 * a campaign's and an organic month's alike: a row goes to the live ads whose link has its utm_campaign and
 * whose platform is its utm_source, so organic-2026-12 goes to December's organic ads only.
 */
export function learn({ ads = [], metrics = [], signups = [], now = Date.now() }) {
  const live = ads.filter((a) => a.published_at && a.platform && a.concept && a.concept.hook);
  const latest = new Map();
  for (const m of metrics) {
    const cur = latest.get(m.ad_id);
    if (!cur || String(m.captured_at) > String(cur.captured_at)) latest.set(m.ad_id, m);
  }
  const per = {};
  for (const a of live) {
    const views = Number((latest.get(a.id) || {}).views || 0);
    const days = Math.max(1, (now - Date.parse(a.published_at)) / DAY);
    per[a.id] = { utm_campaign: linkCampaign(a.link), views, viewsPerDay: views / days, signups: 0 };
  }
  for (const s of signups) {
    const end = Date.parse(`${s.day}T23:59:59Z`);
    const cands = live.filter((a) => {
      const at = Date.parse(a.published_at);
      return per[a.id].utm_campaign === s.utm_campaign && a.platform === s.utm_source && at <= end && end - at <= ATTRIBUTION_DAYS * DAY;
    });
    if (!cands.length) continue;
    const total = cands.reduce((t, a) => t + per[a.id].views, 0);
    for (const a of cands) per[a.id].signups += Number(s.count || 0) * (total > 0 ? per[a.id].views / total : 1 / cands.length);
  }
  const arms = {};
  for (const a of live) {
    const p = per[a.id];
    p.reward = p.viewsPerDay / 1000 + SIGNUP_WEIGHT * p.signups;
    const key = armKey(a.template, a.concept.hook.id);
    const arm = arms[key] || (arms[key] = { n: 0, reward: 0, mean: 0 });
    arm.n += 1; arm.reward += p.reward; arm.mean = arm.reward / arm.n;
  }
  return { arms, ads: per };
}

/** An arm's value: its mean reward, or (never tried) the average of the tried arms. */
function valueOf(key, stats) {
  if (stats.arms[key]) return stats.arms[key].mean;
  const tried = Object.values(stats.arms);
  return tried.length ? tried.reduce((t, a) => t + a.mean, 0) / tried.length : 0;
}

/** The chance each arm is picked first: epsilon spread evenly, the rest to the best. */
export function armWeights(arms, stats, epsilon = EPSILON) {
  const values = arms.map((a) => valueOf(armKey(a.template, a.hook.id), stats));
  const best = Math.max(...values);
  const nBest = values.filter((v) => v === best).length;
  return Object.fromEntries(arms.map((a, i) => [armKey(a.template, a.hook.id), epsilon / arms.length + (values[i] === best ? (1 - epsilon) / nBest : 0)]));
}

/**
 * chooseArms(arms, stats, {epsilon, rng, count}) -> [{template, hook, value, explored}]
 * The first is epsilon-greedy; the next ones are other hooks for the same
 * template (and the same feature, where there is one), best first or random
 * when exploring, then any other arm.
 */
export function chooseArms(arms, stats, { epsilon = EPSILON, rng = Math.random, count = 2 } = {}) {
  if (!arms.length) return [];
  const scored = arms.map((a) => ({ ...a, value: valueOf(armKey(a.template, a.hook.id), stats), tie: rng() }));
  const byValue = [...scored].sort((x, y) => y.value - x.value || x.tie - y.tie);
  const explore = rng() < epsilon;
  const first = explore ? scored[Math.floor(rng() * scored.length)] : byValue[0];
  const picked = [{ ...first, explored: explore }];
  const rest = byValue.filter((a) => a !== first);
  // Variants keep the first one's template, and its feature where another hook shows the same one.
  const feat = (a) => a.hook.feature || null;
  const same = rest.filter((a) => a.template === first.template);
  const sameFeature = same.filter((a) => feat(a) === feat(first));
  const otherFeature = same.filter((a) => feat(a) !== feat(first));
  const other = rest.filter((a) => a.template !== first.template);
  const order = explore ? [...shuffle(sameFeature, rng), ...shuffle(otherFeature, rng), ...other] : [...sameFeature, ...otherFeature, ...other];
  for (const a of order) {
    if (picked.length >= count) break;
    if (picked.some((p) => p.hook.id === a.hook.id)) continue;
    picked.push({ ...a, explored: explore });
  }
  return picked.map(({ tie, ...a }) => a);
}

function shuffle(list, rng) {
  const a = [...list];
  for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(rng() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; }
  return a;
}

// --- concepts -----------------------------------------------------------------------

/** The video templates for an objective and audience. */
export function templatesFor(objective, audience) {
  if (audience === 'employers') return ['hire20'];
  return OBJECTIVES[objective].templates.filter((t) => TEMPLATES[t].kind === 'video' && t !== 'hire20');
}

/** The (template, hook) arms for an objective and audience, AI hooks included. */
export function armsFor(facts, { objective, audience, extraHooks = [] }) {
  const hooks = [...facts.hooks, ...extraHooks];
  const fits = (h, t, strict) => h.templates.includes(t) && h.cs && h.en
    && (!strict || (audience === 'all' || (h.audiences || []).includes(audience)) && (h.objectives || []).includes(objective));
  for (const strict of [true, false]) {
    const arms = templatesFor(objective, audience).flatMap((t) => hooks.filter((h) => fits(h, t, strict)).map((hook) => ({ template: t, hook })));
    if (arms.length) return arms;
  }
  return [];
}

/**
 * Line choices shared by all variants of one concept: a fact no hook of theirs
 * already says, and one of its phrasings. hookFacts: the facts of every
 * variant's hook. A slot with a single fact that a hook uses takes another
 * phrasing of it where there is one, so no line says a hook again (hire20's
 * "Post a job in a minute" after the hook "Post a job / in a minute.").
 */
export function chooseLines(facts, template, hookFacts, rng) {
  const spec = TEMPLATES[template];
  const choices = {};
  const inHooks = new Set(hookFacts);
  const used = new Set(hookFacts);
  const count = (fact) => Math.min(phrasings(facts, fact, 'cs').length, phrasings(facts, fact, 'en').length);
  for (const [slot, s] of Object.entries(spec.slots)) {
    if (s.facts.length === 1) {
      const [fact] = s.facts;
      const n = count(fact);
      if (inHooks.has(fact) && n > 1) choices[slot] = { fact, phrasing: ((s.phrasing || 0) + 1) % n };
      continue;
    }
    const options = s.facts.filter((f) => !used.has(f));
    if (!options.length) continue;
    const fact = options[Math.floor(rng() * options.length)];
    used.add(fact);
    choices[slot] = { fact, phrasing: Math.floor(rng() * count(fact)) };
  }
  return choices;
}

const hookFor = (hook, lang) => (hook.source === 'ai'
  ? { id: hook.id, source: 'ai', facts: hook.facts, feature: null, lines: hook[lang] }
  : null);

/**
 * generateConcepts({facts, settings, campaigns, history, date, rng, extraHooks}) -> [concept]
 * One concept per (planned concept, variant, language), each with
 * {concept_key, formats, campaign_id, utm_campaign, platforms, captions, learning}.
 */
export function generateConcepts({ facts, settings, campaigns = [], history = {}, date, rng = Math.random, extraHooks = [], now = Date.now() }) {
  const n = Math.max(0, Math.min(10, Number(settings.concepts_per_day ?? 1)));
  const variants = Math.max(1, Math.min(4, Number(settings.variants_per_concept ?? 2)));
  const languages = (settings.languages && settings.languages.length ? settings.languages : ['cs', 'en']).filter((l) => ['cs', 'en'].includes(l));
  const formats = (settings.formats && settings.formats.length ? settings.formats : ['vertical']);
  const videoFormats = formats.filter((f) => VIDEO_FORMATS.includes(f));
  const stillFormats = formats.filter((f) => STILL_FORMATS.includes(f));
  const stats = learn({ ...history, now });
  const out = [];
  planObjectives({ campaigns, date, n, languages }).forEach((plan, i) => {
    const arms = armsFor(facts, { objective: plan.objective, audience: plan.audience, extraHooks });
    const picks = chooseArms(arms, stats, { rng, count: variants });
    if (!picks.length) return;
    const template = picks[0].template;
    // The variants of a template share their lines, so no line may repeat any of their hooks.
    const choices = chooseLines(facts, template, picks.filter((p) => p.template === template).flatMap((p) => p.hook.facts), rng);
    const key = `${date}-${i + 1}`;
    picks.forEach((pick, v) => {
      const variant = String.fromCharCode(65 + v);
      for (const lang of plan.languages) {
        const hook = hookFor(pick.hook, lang) || libraryHook(facts, pick.hook.id, lang);
        const jobs = [];
        if (videoFormats.length) jobs.push({ template: pick.template, formats: videoFormats.filter((f) => TEMPLATES[pick.template].formats.includes(f)) });
        if (stillFormats.length && pick.hook.templates.includes('static')) jobs.push({ template: 'static', formats: stillFormats });
        for (const job of jobs) {
          if (!job.formats.length) continue;
          const concept = buildConcept(facts, { template: job.template, lang, hook, objective: plan.objective,
            audience: plan.audience === 'all' ? null : plan.audience, variant, choices: job.template === template ? choices : {} });
          concept.concept_key = key;
          concept.formats = job.formats;
          concept.campaign_id = plan.campaign ? plan.campaign.id : null;
          concept.utm_campaign = plan.utm_campaign;
          concept.platforms = plan.platforms;
          concept.captions = captionsFor(concept, facts, { campaign: plan.utm_campaign, format: job.formats[0] });
          concept.learning = { arm: armKey(pick.template, pick.hook.id), value: Number(pick.value.toFixed(4)), explored: !!pick.explored,
            weights: v === 0 ? armWeights(arms, stats) : undefined };
          out.push(concept);
        }
      }
    });
  });
  return out;
}
