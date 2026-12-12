// Renders example advertisements from the library (no database needed):
// each template x language x format asked for, with the first library hook
// that suits it (or the hooks named), then the captions, poster frames and
// concept files beside them. worker/generate.mjs renders the daily concepts.
//
//   node render/render.mjs [--templates ad30,hire20,feature15,static] [--langs cs,en]
//                          [--formats vertical,square,landscape,static-square,static-vertical]
//                          [--hooks first-job-15,hire-hours] [--out out/<date>] [--sheets]
//   node render/render.mjs --concept some.concept.json [--formats vertical]
//
// Needs public/footage (capture/run.sh) and public/audio (audio/make_music.py).
import fs from 'node:fs';
import path from 'node:path';
import { buildConcept, hooksFor, libraryHook } from '../src/story.mjs';
import { TEMPLATES } from '../src/templates/specs.mjs';
import { ROOT, frameSheet, prepare, renderAd, sheetTimes } from './lib.mjs';
import { voiceOver } from './tts.mjs';

const arg = (n, d) => { const i = process.argv.indexOf(`--${n}`); return i > 0 ? process.argv[i + 1] : d; };
const list = (n, d) => String(arg(n, d)).split(',').filter(Boolean);
const today = new Date().toISOString().slice(0, 10);
const OUT = path.resolve(ROOT, arg('out', `out/${today}`));
const facts = JSON.parse(fs.readFileSync(path.join(ROOT, 'src/facts.json'), 'utf8'));
const sheets = process.argv.includes('--sheets');

const jobs = [];
const conceptFile = arg('concept', '');
if (conceptFile) {
  const c = JSON.parse(fs.readFileSync(path.resolve(conceptFile), 'utf8'));
  for (const format of list('formats', c.format || TEMPLATES[c.template].formats[0])) jobs.push({ concept: c, format });
} else {
  const hooks = list('hooks', '');
  for (const template of list('templates', 'ad30')) for (const lang of list('langs', 'cs,en')) {
    const fits = hooksFor(facts, { template, lang });
    const hook = hooks.find((h) => fits.some((x) => x.id === h)) || fits[0].id;
    const concept = buildConcept(facts, { template, lang, hook: libraryHook(facts, hook, lang) });
    const formats = list('formats', TEMPLATES[template].formats.join(',')).filter((f) => TEMPLATES[template].formats.includes(f));
    for (const format of formats) jobs.push({ concept, format });
  }
}

const { serveUrl, manifest } = await prepare();
fs.mkdirSync(OUT, { recursive: true });
for (const { concept, format } of jobs) {
  const base = path.join(OUT, `gigvanta-${concept.template}-${concept.lang}-${format}`);
  const t0 = Date.now();
  const voice = TEMPLATES[concept.template].kind === 'video' ? await voiceOver(concept, { log: console.log }) : [];
  const { files } = await renderAd({ serveUrl, manifest, concept, format, outBase: base, voice, log: (m) => process.stdout.write(`\r${m}   `) });
  if (sheets && files.mp4) frameSheet(files.mp4, `${base}.frames.png`, { times: sheetTimes(concept) });
  console.log(`\r${path.basename(base)} done in ${Math.round((Date.now() - t0) / 1000)} s`);
}
console.log('out:', path.relative(ROOT, OUT));
