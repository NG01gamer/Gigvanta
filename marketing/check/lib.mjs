// The fact and quality checks, as functions (check/check.mjs runs them from
// the command line, worker/generate.mjs on every advertisement it makes).
// Each returns { ok: [messages], fails: [messages] }.
//
// Facts: every fact in src/facts.json is backed by the live site's text
// (website/i18n), and every number it says is in that text. Concepts: every
// line of an ad is one of the phrasings of the fact it names, in a slot that
// may use that fact; the hook is one of the library's (or a Claude API hook
// that passes the same rules); nothing says a word from the NEVER list.
// Media: length, frame rate, size, codecs, loudness, no black or frozen
// stretch, captions and poster present.
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { TEMPLATES, SIZES, FPS, isStill } from '../src/templates/specs.mjs';
import { srt as srtOf } from '../src/story.mjs';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const REPO = path.resolve(ROOT, '..');
export const LANGS = ['cs', 'en'];

export function loadFacts() {
  return JSON.parse(fs.readFileSync(path.join(ROOT, 'src/facts.json'), 'utf8'));
}

export function loadSite() {
  return Object.fromEntries(LANGS.map((l) => [l, JSON.parse(fs.readFileSync(path.join(REPO, `website/i18n/${l}.json`), 'utf8'))]));
}

const report = () => {
  const r = { ok: [], fails: [] };
  r.check = (cond, msg) => { (cond ? r.ok : r.fails).push(msg); return !!cond; };
  return r;
};
const merge = (into, from) => { into.ok.push(...from.ok); into.fails.push(...from.fails); return into; };
const flat = (v) => (Array.isArray(v) ? v.join(' ') : typeof v === 'object' && v ? Object.values(v).join(' ') : String(v ?? ''));
const words = (s) => String(s).split(' ').filter(Boolean);

/** Numbers and times a text says: '15', '22:00', '134.40'. */
export function numbersIn(text) {
  return String(text).match(/\d+(?:[:.,]\d+)?/g) || [];
}

/** The NEVER-list terms a text uses (matched at the start of a word, any case). */
export function neverHits(text, lang, facts, allows = []) {
  const low = String(text).toLowerCase();
  return facts.never[lang].filter((term) => {
    const t = term.toLowerCase();
    if (allows.some((a) => t.startsWith(a.toLowerCase()) || a.toLowerCase().startsWith(t))) return false;
    if (!/^[\p{L}\p{N}]/u.test(t)) return low.includes(t);
    const esc = t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    return new RegExp(`(?<![\\p{L}\\p{N}])${esc}`, 'u').test(low);
  });
}

/** The site text behind a fact, per language (its source keys joined). */
export function sourceText(facts, site, factId, lang) {
  const f = facts.facts[factId];
  return (f && f.sources ? f.sources : []).map((s) => flat(site[lang][s.key])).join(' ');
}

/** facts.json against the live site's text. */
export function checkFacts(facts, site) {
  const r = report();
  for (const [id, f] of Object.entries(facts.facts)) {
    for (const lang of LANGS) {
      const list = f[lang];
      r.check(Array.isArray(list) && list.length > 0, `${id}: has ${lang} phrasings`);
      if (f.kind !== 'disclosure') {
        r.check(f.sources.length > 0, `${id}: names its sources on the site`);
        for (const s of f.sources) {
          const exists = site[lang][s.key] !== undefined;
          r.check(exists, `${id} ${lang}: source key ${s.key} exists`);
          for (const p of s[lang] || []) {
            r.check(exists && flat(site[lang][s.key]).toLowerCase().includes(p.toLowerCase()), `${id} ${lang}: "${p}" is on the site (${s.key})`);
          }
        }
      }
      const body = sourceText(facts, site, id, lang);
      for (const p of list || []) {
        const hits = neverHits(p.text, lang, facts, f.allows || []);
        r.check(!hits.length, `${id} ${lang}: "${p.text}" uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
        for (const n of numbersIn(p.text)) r.check(body.includes(n), `${id} ${lang}: the number ${n} in "${p.text}" is in its sources`);
        for (const a of words(p.accent || '')) r.check(words(p.text).includes(a), `${id} ${lang}: accent "${a}" is a word of "${p.text}"`);
      }
    }
  }
  for (const h of facts.hooks) {
    r.check(h.facts.length > 0 && h.facts.every((f) => facts.facts[f] && !facts.facts[f].restricted && facts.facts[f].kind !== 'disclosure'),
      `hook ${h.id}: tied to facts (${h.facts.join(', ')})`);
    if (h.feature) r.check(!!facts.features[h.feature], `hook ${h.id}: its feature ${h.feature} exists`);
    for (const lang of LANGS) {
      const lines = h[lang] || [];
      r.check(lines.length === 2, `hook ${h.id} ${lang}: two lines`);
      const body = h.facts.map((f) => sourceText(facts, site, f, lang)).join(' ');
      const text = lines.map((l) => l.text).join(' ');
      const hits = neverHits(text, lang, facts);
      r.check(!hits.length, `hook ${h.id} ${lang}: uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
      for (const n of numbersIn(text)) r.check(body.includes(n), `hook ${h.id} ${lang}: the number ${n} is in its facts' sources`);
      for (const l of lines) for (const a of words(l.accent || '')) r.check(words(l.text).includes(a), `hook ${h.id} ${lang}: accent "${a}" is a word of "${l.text}"`);
    }
  }
  for (const [id, f] of Object.entries(facts.features)) {
    r.check(!!facts.facts[f.line] && !!facts.facts[f.sub], `feature ${id}: its facts exist`);
  }
  r.check(facts.url === 'gigvanta.eu', 'the call to action points at gigvanta.eu');
  return r;
}

const QUOTES = /["“”„«»‚‘’']/;

/**
 * The rules a hook written by the Claude API must pass before it is used, the
 * same as a library hook's plus: two short lines, no quotes (no made-up
 * testimonials), no links, handles or hashtags, and every number it says is in
 * the sources of the facts it names.
 */
export function validateAiHook(hook, facts, lang, site = null) {
  const r = report();
  const ids = Array.isArray(hook && hook.facts) ? hook.facts : [];
  r.check(ids.length > 0 && ids.every((f) => facts.facts[f] && !facts.facts[f].restricted && !['disclosure'].includes(facts.facts[f].kind) && !f.startsWith('cta-') && f !== 'slogan'),
    `AI hook: tied to existing facts (${ids.join(', ')})`);
  const lines = Array.isArray(hook && hook.lines) ? hook.lines : [];
  r.check(lines.length === 2, 'AI hook: two lines');
  const text = lines.map((l) => String(l && l.text || '')).join(' ');
  for (const l of lines) {
    const t = String(l && l.text || '');
    r.check(t.trim().length > 0 && t.length <= 32 && !/[\n\r\t]/.test(t), `AI hook: line "${t}" is 1 to 32 characters on one line`);
    for (const a of words(l && l.accent || '')) r.check(words(t).includes(a), `AI hook: accent "${a}" is a word of "${t}"`);
  }
  r.check(!QUOTES.test(text.replace(/(\p{L})['’](\p{L})/gu, '$1$2')), 'AI hook: no quotation marks');
  r.check(!/https?:|www\.|@|#|\.eu\b|\.cz\b|\.com\b/i.test(text), 'AI hook: no links, handles or hashtags');
  r.check(!/!{2,}|[A-ZÁČĎÉĚÍŇÓŘŠŤÚŮÝŽ]{4,}/.test(text), 'AI hook: no shouting');
  const hits = neverHits(text, lang, facts);
  r.check(!hits.length, `AI hook: uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
  const body = ids.map((f) => [...phr(facts, f, lang), site ? sourceText(facts, site, f, lang) : ''].join(' ')).join(' ');
  for (const n of numbersIn(text)) r.check(body.includes(n), `AI hook: the number ${n} is in its facts`);
  return r;
}
const phr = (facts, id, lang) => ((facts.facts[id] || {})[lang] || []).map((p) => p.text);

/** One concept: every line from a fact, in a slot allowed to use it, nothing from the NEVER list. */
export function checkConcept(concept, facts, site = null) {
  const r = report();
  const c = concept || {};
  const spec = TEMPLATES[c.template];
  if (!r.check(!!spec, `concept: known template (${c.template})`)) return r;
  r.check(LANGS.includes(c.lang), `concept: language ${c.lang}`);
  const lang = c.lang;
  // The hook.
  const hook = c.hook || {};
  if (hook.source === 'ai') {
    merge(r, validateAiHook(hook, facts, lang, site));
  } else {
    const lib = facts.hooks.find((h) => h.id === hook.id);
    const same = lib && Array.isArray(hook.lines) && lib[lang].length === hook.lines.length
      && lib[lang].every((l, i) => l.text === hook.lines[i].text);
    r.check(!!same, `hook ${hook.id}: is the library hook, word for word`);
    if (lib) r.check(lib.templates.includes(c.template), `hook ${hook.id}: suits ${c.template}`);
  }
  // The lines: one per slot, each from an allowed fact, word for word.
  const feature = c.feature ? facts.features[c.feature] : null;
  if (c.template === 'feature15') r.check(!!feature, `concept: feature ${c.feature} exists`);
  const allowedFor = (slot) => {
    if (c.template === 'feature15' && feature && slot === 'line') return [feature.line];
    if (c.template === 'feature15' && feature && slot === 'sub') return [feature.sub];
    if (c.template === 'static' && slot === 'line') return Object.keys(facts.facts).filter((f) => !facts.facts[f].restricted && facts.facts[f].kind !== 'disclosure' && !f.startsWith('cta-') && f !== 'slogan');
    return spec.slots[slot].facts;
  };
  const lines = Array.isArray(c.lines) ? c.lines : [];
  for (const slot of Object.keys(spec.slots)) {
    const found = lines.filter((l) => l.slot === slot);
    r.check(found.length === 1, `${slot}: exactly one line`);
  }
  for (const l of lines) {
    const f = facts.facts[l.fact];
    if (!r.check(!!f, `${l.slot}: carries a known fact id (${l.fact})`)) continue;
    r.check(!!spec.slots[l.slot], `${l.slot}: is a slot of ${c.template}`);
    if (spec.slots[l.slot]) r.check(allowedFor(l.slot).includes(l.fact), `${l.slot}: may use ${l.fact}`);
    r.check(!f.restricted, `${l.slot}: ${l.fact} is not a restricted fact`);
    const exact = (f[lang] || []).some((p) => p.text === l.text);
    r.check(exact, `${l.slot}: "${l.text}" is a phrasing of ${l.fact}`);
    const hits = neverHits(l.text, lang, facts, exact ? (f.allows || []) : []);
    r.check(!hits.length, `${l.slot}: uses no NEVER word${hits.length ? ` (${hits.join(', ')})` : ''}`);
    for (const a of words(l.accent || '')) r.check(words(l.text).includes(a), `${l.slot}: accent "${a}" is a word of the line`);
  }
  r.check(c.url === 'gigvanta.eu', 'the call to action points at gigvanta.eu');
  if (spec.kind === 'video') {
    r.check(spec.cues[0][0] === 0 && spec.cues[0][2].includes('hook') && spec.cues[0][1] <= 2 * FPS + 6, 'the hook opens the ad, in its first second');
    r.check(spec.cues.some((q) => q[2].includes('cta')), 'the ad ends on the call to action');
  }
  return r;
}

// --- media ----------------------------------------------------------------------

function ffmpegErr(args) {
  // ffmpeg reports its measurements on stderr, whatever the exit code.
  return spawnSync('ffmpeg', args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).stderr || '';
}

export function probe(file) {
  return JSON.parse(execFileSync('ffprobe', ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', file]).toString());
}

/** A rendered video against its template and format. */
export function checkVideo(file, { template, format }) {
  const r = report();
  const f = path.basename(file);
  const spec = TEMPLATES[template];
  const want = spec.durationInFrames / FPS;
  const p = probe(file);
  const v = p.streams.find((s) => s.codec_type === 'video');
  const a = p.streams.find((s) => s.codec_type === 'audio');
  const dur = Number(p.format.duration);
  r.check(Math.abs(dur - want) <= 0.2, `${f}: ${want} s long (${dur.toFixed(2)} s)`);
  r.check(v && v.codec_name === 'h264' && v.pix_fmt === 'yuv420p', `${f}: H.264, yuv420p`);
  r.check(v && v.r_frame_rate === `${FPS}/1`, `${f}: ${FPS} fps`);
  r.check(v && SIZES[format] && v.width === SIZES[format].w && v.height === SIZES[format].h, `${f}: ${format} size ${v?.width}x${v?.height}`);
  r.check(a && a.codec_name === 'aac', `${f}: AAC audio`);
  r.check(fs.statSync(file).size <= 60 * 1024 * 1024, `${f}: under 60 MB`);
  const loud = ffmpegErr(['-hide_banner', '-nostats', '-i', file, '-af', 'ebur128=peak=true', '-f', 'null', '-']);
  const I = Number((loud.match(/I:\s+(-?[\d.]+) LUFS/g) || []).pop()?.match(/-?[\d.]+/)[0]);
  const peak = Number((loud.match(/Peak:\s+(-?[\d.]+) dBFS/g) || []).pop()?.match(/-?[\d.]+/)[0]);
  r.check(Math.abs(I + 14) <= 1.5, `${f}: loudness ${I} LUFS (target -14)`);
  r.check(peak <= -0.9, `${f}: true peak ${peak} dBFS (at most -1)`);
  const vis = ffmpegErr(['-hide_banner', '-nostats', '-i', file, '-an', '-vf', 'blackdetect=d=1.5:pix_th=0.04,freezedetect=n=0.001:d=1.5', '-f', 'null', '-']);
  r.check(!/black_start/.test(vis), `${f}: no black stretch over 1.5 s`);
  const frozen = (vis.match(/freeze_start: ([\d.]+)/g) || []).map((m) => Number(m.split(': ')[1]));
  // The end card holds still on purpose once the call to action is in.
  r.check(frozen.every((t) => t >= spec.holdFrom), `${f}: no frozen stretch over 1.5 s before the end card${frozen.length ? ` (${frozen.join(', ')})` : ''}`);
  return r;
}

/** A poster: a PNG of the format's size. */
export function checkStill(file, { format }) {
  const r = report();
  const f = path.basename(file);
  const p = probe(file);
  const v = p.streams.find((s) => s.codec_type === 'video');
  r.check(v && v.codec_name === 'png', `${f}: PNG`);
  r.check(v && v.width === SIZES[format].w && v.height === SIZES[format].h, `${f}: ${format} size ${v?.width}x${v?.height}`);
  r.check(fs.statSync(file).size <= 15 * 1024 * 1024, `${f}: under 15 MB`);
  return r;
}

/**
 * Everything about one rendered advertisement: <base>.concept.json beside
 * <base>.mp4 (+ .jpg poster frame, + .srt captions) or <base>.png (+ .jpg).
 */
export function checkOutput(base, facts, site) {
  const r = report();
  const name = path.basename(base);
  const concept = JSON.parse(fs.readFileSync(`${base}.concept.json`, 'utf8'));
  const format = concept.format;
  r.check(!!SIZES[format], `${name}: known format (${format})`);
  merge(r, checkConcept(concept, facts, site));
  if (isStill(format)) {
    if (r.check(fs.existsSync(`${base}.png`), `${name}: the poster exists`)) merge(r, checkStill(`${base}.png`, { format }));
    r.check(fs.existsSync(`${base}.jpg`), `${name}: the poster exists as JPEG too`);
  } else {
    if (r.check(fs.existsSync(`${base}.mp4`), `${name}: the video exists`)) merge(r, checkVideo(`${base}.mp4`, { template: concept.template, format }));
    r.check(fs.existsSync(`${base}.jpg`), `${name}: the poster frame exists`);
    const hasSrt = fs.existsSync(`${base}.srt`);
    r.check(hasSrt && fs.readFileSync(`${base}.srt`, 'utf8') === srtOf(concept), `${name}: the captions (.srt) match the concept`);
  }
  return r;
}
