// The daily generator: today's concepts, rendered, checked, and sent to the
// approval queue. Nothing is ever published from here: every ad goes into
// marketing_ads as 'pending_review', and only a person's approval in the
// dashboard (then a schedule) lets the publisher post it.
//
//   node worker/generate.mjs [--capture] [--date YYYY-MM-DD] [--seed n]
//   node worker/generate.mjs --dry-run [--capture]   render and check into out/<date>/dry-run, no upload, no database write
//
// Steps: read the settings (stop here if automation is off or the emergency
// stop is on), the active campaigns and the results so far; capture footage
// once (--capture runs capture/run.sh on the local "mkt" stack); build the
// concepts (src/concepts.mjs, optionally with Claude API hooks, src/ai.mjs);
// render every concept in every format asked for; run the fact and quality
// checks on each; upload what passed to the private bucket (ads/<date>/<id>.*)
// and add it to the queue with its check report, caption, hashtags and link.
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkOutput, loadFacts, loadSite } from '../check/lib.mjs';
import { aiHooks } from '../src/ai.mjs';
import { captionsFor, generateConcepts, planObjectives, seededRandom, templatesFor } from '../src/concepts.mjs';
import { isStill, TEMPLATES } from '../src/templates/specs.mjs';
import { SECRET_NAMES, logEvent, readSettings, redact, restFromEnv } from './rest.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

/** What a dry run uses when there is no database to read. */
export const DRY_RUN_SETTINGS = { automation_enabled: true, emergency_stop: false, concepts_per_day: 1, variants_per_concept: 2,
  formats: ['vertical'], languages: ['cs', 'en'], ai_enabled: false, ai_monthly_budget_usd: 0, paid_ads_budget_czk: 0 };

const TYPES = { mp4: 'video/mp4', jpg: 'image/jpeg', png: 'image/png', srt: 'text/plain' };

async function history(rest, now) {
  const since = new Date(now.getTime() - 90 * 86400000);
  const [ads, metrics, signups] = await Promise.all([
    rest.select('marketing_ads', { select: 'id,template,concept,variant,platform,published_at,link', status: 'eq.published', published_at: `gte.${since.toISOString()}` }),
    rest.select('marketing_metrics', { select: 'ad_id,captured_at,views,likes,comments,shares,clicks', captured_at: `gte.${since.toISOString()}` }),
    rest.select('marketing_signups', { select: 'day,utm_campaign,utm_source,role,count', day: `gte.${since.toISOString().slice(0, 10)}` }),
  ]);
  return { ads: ads || [], metrics: metrics || [], signups: signups || [] };
}

async function monthSpend(rest, now) {
  const start = `${now.toISOString().slice(0, 7)}-01T00:00:00Z`;
  const rows = await rest.select('marketing_spend', { select: 'usd', kind: 'eq.ai', at: `gte.${start}` });
  return (rows || []).reduce((t, r) => t + Number(r.usd || 0), 0);
}

/** The words of a concept worth keeping with the ad: hook, lines, facts used, storyboard, captions, learning. */
export function conceptRecord(concept, format) {
  const factsUsed = [...new Set([...concept.hook.facts, ...concept.lines.map((l) => l.fact)])];
  const { formats, ...rest } = concept;
  return { ...rest, format, facts_used: factsUsed };
}

/** The marketing_ads row for a rendered, checked ad. */
export function adRow({ id, concept, format, report, keys }) {
  const platform = (concept.platforms && concept.platforms[0]) || 'tiktok';
  const cap = concept.captions[platform];
  return {
    id,
    campaign_id: concept.campaign_id || null,
    template: concept.template,
    concept: conceptRecord(concept, format),
    lang: concept.lang,
    format,
    variant: concept.variant,
    status: 'pending_review',
    check_report: report,
    video_path: keys.mp4 || null,
    poster_path: keys.png || keys.jpg || null,
    caption: cap.caption,
    hashtags: cap.hashtags,
    link: cap.link,
    created_by: 'generator',
  };
}

/**
 * generate({...}) -> {made, failed, skipped, dir, reason?}
 * Everything outside (database, renderer, checks, capture, Claude API, voice) can be swapped for tests.
 */
export async function generate({
  rest, dryRun = false, date = new Date().toISOString().slice(0, 10), now = new Date(), env = process.env, log = console.log,
  rng = seededRandom(`${date}`), outDir = null, captureFootage = false,
  renderer = null, checker = null, capture = null, ai = aiHooks, voice = null,
} = {}) {
  const facts = loadFacts();
  const site = loadSite();
  if (!rest && !dryRun) throw new Error('SUPABASE_URL and SUPABASE_SERVICE_KEY are needed (or use --dry-run)');
  const write = !dryRun && rest;
  const settings = rest ? await readSettings(rest) : { ...DRY_RUN_SETTINGS };
  if (!dryRun && (settings.emergency_stop || !settings.automation_enabled)) {
    const reason = settings.emergency_stop ? 'the emergency stop is on' : 'automation is switched off';
    log(`nothing to do: ${reason}`);
    return { made: 0, failed: 0, skipped: 0, reason };
  }
  if (Number(settings.paid_ads_budget_czk || 0) !== 0) throw new Error('paid advertising is not supported: the paid budget must be 0');
  const campaigns = rest ? (await rest.select('marketing_campaigns', { select: '*', status: 'eq.active' })) || [] : [];
  const past = rest ? await history(rest, now) : {};
  const dir = outDir || path.join(ROOT, 'out', date, dryRun ? 'dry-run' : 'queue');
  fs.mkdirSync(dir, { recursive: true });

  // Claude API hooks (optional; never in a dry run, whose spend would go unrecorded).
  let extraHooks = [];
  if (!dryRun && settings.ai_enabled && env.ANTHROPIC_API_KEY) {
    let spent = await monthSpend(rest, now);
    const plans = planObjectives({ campaigns, date, n: Number(settings.concepts_per_day ?? 1) });
    const seen = new Set();
    for (const p of plans) {
      const k = `${p.objective}/${p.audience}`;
      if (seen.has(k)) continue;
      seen.add(k);
      const hooks = await ai({ facts, site, objective: p.objective, audience: p.audience, templates: [...templatesFor(p.objective, p.audience), 'static'],
        settings, monthSpendUsd: spent, env, log,
        recordSpend: async ({ usd, details }) => {
          // Rounded up to the column's 4 decimals, so the recorded spend is never below the real one.
          const recorded = Math.ceil(usd * 1e4) / 1e4;
          spent += recorded;
          await rest.insert('marketing_spend', { kind: 'ai', usd: recorded, details }, { returning: false });
        } });
      extraHooks.push(...hooks);
    }
  }

  const concepts = generateConcepts({ facts, settings, campaigns, history: past, date, rng, extraHooks, now: now.getTime() });
  log(`${concepts.length} concepts for ${date} (${dryRun ? 'dry run' : 'to the approval queue'})`);
  if (!concepts.length) return { made: 0, failed: 0, skipped: 0, dir };

  if (captureFootage) await (capture || runCapture)(log);
  const r = renderer || await import('../render/lib.mjs');
  const check = checker || ((base) => checkOutput(base, facts, site));
  const speak = voice || (await import('../render/tts.mjs')).voiceOver;
  const { serveUrl, manifest } = await r.prepare({ log });

  const result = { made: 0, failed: 0, skipped: 0, dir, ads: [] };
  for (const concept of concepts) {
    const clips = TEMPLATES[concept.template].kind === 'video' ? await speak(concept, { env, log }) : [];
    if (clips.length) concept.voice_over = true;
    for (const format of concept.formats) {
      const id = randomUUID();
      const base = dryRun ? path.join(dir, `${concept.template}-${concept.lang}-${format}-${concept.variant}-${concept.concept_key}`) : path.join(dir, id);
      try {
        await r.renderAd({ serveUrl, manifest, concept, format, outBase: base, voice: clips, log: () => {} });
      } catch (e) {
        result.failed++;
        await logEvent(write ? rest : null, { source: 'generator', kind: 'render_failed', details: { template: concept.template, lang: concept.lang, format, error: redact(e.message, env) } }, log);
        continue;
      }
      const c = check(base);
      const report = { passed: c.ok.length, failed: c.fails.length, fails: c.fails, ok: c.ok, checked_at: new Date().toISOString() };
      if (c.fails.length) {
        result.failed++;
        await logEvent(write ? rest : null, { source: 'generator', kind: 'check_failed', details: { template: concept.template, lang: concept.lang, format, fails: c.fails.slice(0, 20) } }, log);
        continue;
      }
      const exts = isStill(format) ? ['png', 'jpg'] : ['mp4', 'jpg', 'srt'];
      const keys = Object.fromEntries(exts.map((x) => [x, `ads/${date}/${id}.${x}`]));
      // Captions per format: a YouTube title says #Shorts only for the vertical video.
      const row = adRow({ id, concept: { ...concept, captions: captionsFor(concept, facts, { campaign: concept.utm_campaign, format }) }, format, report, keys });
      if (write) {
        for (const x of exts) await rest.upload(keys[x], fs.readFileSync(`${base}.${x}`), TYPES[x]);
        await rest.insert('marketing_ads', row, { returning: false });
        await logEvent(rest, { source: 'generator', kind: 'ad_created', ad_id: id, details: { template: concept.template, lang: concept.lang, format, variant: concept.variant, hook: concept.hook.id } }, log);
      } else {
        fs.writeFileSync(`${base}.row.json`, `${JSON.stringify(row, null, 1)}\n`);
      }
      result.made++;
      result.ads.push({ id, base, template: concept.template, lang: concept.lang, format, variant: concept.variant, hook: concept.hook.id });
    }
  }
  if (write) {
    await logEvent(rest, { source: 'generator', kind: 'generate_done', details: { date, made: result.made, failed: result.failed } }, log);
    try { await cleanup({ rest, now, log }); } catch (e) { log(`cleanup skipped: ${redact(e.message, env)}`); }
  }
  if (dryRun) fs.writeFileSync(path.join(dir, 'report.json'), `${JSON.stringify({ date, settings, ...result }, null, 1)}\n`);
  return result;
}

/** How long files stay in the bucket: a rejected or withdrawn ad's after its review, a published ad's after it went out. */
export const KEEP_DAYS = { rejected: 14, published: 60 };

/**
 * Keeps the bucket small (Supabase's free tier has 1 GB): removes the files of
 * ads a person rejected or withdrew over 14 days ago, and of ads published
 * over 60 days ago (the platform has the post). The rows, their words, check
 * reports, post links and metrics stay. Ads waiting for review, approved or
 * scheduled keep their files.
 */
export async function cleanup({ rest, now = new Date(), log = console.log }) {
  const ago = (days) => new Date(now.getTime() - days * 86400000).toISOString();
  const select = 'id,video_path,poster_path,status';
  const old = [
    ...((await rest.select('marketing_ads', { select, status: 'in.(rejected,withdrawn)', reviewed_at: `lt.${ago(KEEP_DAYS.rejected)}`, limit: 200 })) || []),
    ...((await rest.select('marketing_ads', { select, status: 'eq.published', published_at: `lt.${ago(KEEP_DAYS.published)}`, limit: 200 })) || []),
  ];
  const keys = [];
  for (const ad of old) {
    const base = (ad.video_path || ad.poster_path || '').replace(/\.[a-z0-9]+$/, '');
    if (!base.startsWith('ads/')) continue;
    keys.push(...(ad.video_path ? ['mp4', 'jpg', 'srt'] : ['png', 'jpg']).map((x) => `${base}.${x}`));
  }
  if (!keys.length) return 0;
  await rest.remove(keys);
  await logEvent(rest, { source: 'generator', kind: 'files_removed', details: { ads: old.length, files: keys.length,
    rule: `rejected or withdrawn over ${KEEP_DAYS.rejected} days ago, published over ${KEEP_DAYS.published} days ago` } }, log);
  return keys.length;
}

/** Fresh footage from the local "mkt" stack (never the live service): run without any of the live secrets. */
function runCapture(log) {
  log('capturing footage (capture/run.sh)…');
  const env = { ...process.env };
  for (const k of [...SECRET_NAMES, 'SUPABASE_URL', 'SUPABASE_ANON_KEY']) delete env[k];
  const r = spawnSync(path.join(ROOT, 'capture/run.sh'), { stdio: 'inherit', env });
  if (r.status !== 0) throw new Error('capture/run.sh failed');
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const argv = process.argv.slice(2);
  const arg = (n) => { const i = argv.indexOf(`--${n}`); return i >= 0 ? argv[i + 1] : undefined; };
  const dryRun = argv.includes('--dry-run');
  const rest = restFromEnv();
  if (!rest && !dryRun) {
    console.log('SUPABASE_URL and SUPABASE_SERVICE_KEY are not set: nothing to generate. (Try --dry-run.)');
    process.exit(0);
  }
  const date = arg('date') || new Date().toISOString().slice(0, 10);
  generate({ rest, dryRun, date, captureFootage: argv.includes('--capture'), rng: seededRandom(arg('seed') || date) })
    .then((r) => console.log(`made ${r.made}, failed ${r.failed}${r.reason ? ` (${r.reason})` : ''}${r.dir ? `; files in ${path.relative(ROOT, r.dir)}` : ''}`),
      (e) => { console.error(redact(e.message)); process.exit(1); });
}
