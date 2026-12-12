// Renders single frames of the advertisements as PNG, to check a layout
// without rendering whole videos (render.mjs must have run once, for fonts).
//
//   node render/stills.mjs <out dir> <frames, e.g. 40,300,880> <ids, e.g. ad30-cs-vertical,ad30-en-square>
import { bundle } from '@remotion/bundler';
import { renderStill, selectComposition } from '@remotion/renderer';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const browserExecutable = process.env.REMOTION_BROWSER
  || ['/opt/pw-browsers/chromium_headless_shell-1243/chrome-headless-shell-linux64/chrome-headless-shell'].find((p) => fs.existsSync(p)) || null;
const [out, frameList, idList] = process.argv.slice(2);
if (!out || !frameList || !idList) throw new Error('usage: stills.mjs <out dir> <frames> <ids>');
const manifest = JSON.parse(fs.readFileSync(path.join(ROOT, 'public/footage/manifest.json'), 'utf8'));
const serveUrl = await bundle({ entryPoint: path.join(ROOT, 'src/index.ts'), publicDir: path.join(ROOT, 'public') });
fs.mkdirSync(out, { recursive: true });
for (const id of idList.split(',')) {
  const [, lang, format] = id.split('-');
  const inputProps = { lang, format, manifest, music: 'audio/music-30.wav' };
  const composition = await selectComposition({ serveUrl, id, inputProps, browserExecutable });
  for (const fr of frameList.split(',').map(Number)) {
    await renderStill({ composition, serveUrl, output: path.join(out, `${id}-${String(fr).padStart(3, '0')}.png`), frame: fr, inputProps, browserExecutable, scale: 0.5 });
  }
}
console.log('stills in', out);
