// Renders single frames of the advertisements as PNG, to check a layout
// without rendering whole videos (render.mjs must have run once, for fonts).
//
//   node render/stills.mjs <out dir> <frames, e.g. 40,300,880> <template-format ids, e.g. ad30-vertical,hire20-square> [--lang cs] [--hook id]
import { renderStill, selectComposition } from '@remotion/renderer';
import fs from 'node:fs';
import path from 'node:path';
import { buildConcept, hooksFor, libraryHook } from '../src/story.mjs';
import { TEMPLATES, compositionId } from '../src/templates/specs.mjs';
import { ROOT, browserExecutable, prepare } from './lib.mjs';

const pos = process.argv.slice(2).filter((a, i, all) => !a.startsWith('--') && !(all[i - 1] || '').startsWith('--'));
const arg = (n, d) => { const i = process.argv.indexOf(`--${n}`); return i > 0 ? process.argv[i + 1] : d; };
const [out, frameList, idList] = pos;
if (!out || !frameList || !idList) throw new Error('usage: stills.mjs <out dir> <frames> <template-format ids>');
const lang = arg('lang', 'cs');
const facts = JSON.parse(fs.readFileSync(path.join(ROOT, 'src/facts.json'), 'utf8'));
const { serveUrl, manifest } = await prepare();
fs.mkdirSync(out, { recursive: true });
for (const id of idList.split(',')) {
  const template = id.split('-')[0];
  const format = id.slice(template.length + 1);
  const fits = hooksFor(facts, { template, lang });
  const hook = fits.find((h) => h.id === arg('hook', '')) || fits[0];
  const concept = { ...buildConcept(facts, { template, lang, hook: libraryHook(facts, hook.id, lang) }), format };
  const inputProps = { concept, format, manifest, music: TEMPLATES[template].music };
  const composition = await selectComposition({ serveUrl, id: compositionId(template, format), inputProps, browserExecutable: browserExecutable() });
  for (const fr of frameList.split(',').map(Number)) {
    await renderStill({ composition, serveUrl, output: path.join(out, `${id}-${lang}-${String(fr).padStart(3, '0')}.png`), frame: fr, inputProps, browserExecutable: browserExecutable(), scale: 0.5 });
  }
}
console.log('stills in', out);
