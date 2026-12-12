// Renders the advertisements: every language x format (or the ones asked for),
// then sets the loudness for social video (-14 LUFS, -1 dBTP) with FFmpeg,
// moves the index to the front for streaming, and writes a poster frame and
// the captions as .srt next to each video.
//
//   node render/render.mjs [--only ad30-cs-vertical,ad30-en-square] [--out out/<date>]
//
// Needs public/footage (capture/capture.mjs) and public/audio (audio/make_music.py).
import { bundle } from '@remotion/bundler';
import { renderMedia, renderStill, selectComposition } from '@remotion/renderer';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '..');
const REPO = path.resolve(ROOT, '..');
const arg = (n, d) => { const i = process.argv.indexOf(`--${n}`); return i > 0 ? process.argv[i + 1] : d; };
const today = new Date().toISOString().slice(0, 10);
const OUT = path.resolve(ROOT, arg('out', `out/${today}`));
const only = arg('only', '');
const browserExecutable = process.env.REMOTION_BROWSER
  || ['/opt/pw-browsers/chromium_headless_shell-1243/chrome-headless-shell-linux64/chrome-headless-shell'].find((p) => fs.existsSync(p)) || null;

// Brand fonts come from the repository's assets, never a copy kept here.
const pub = path.join(ROOT, 'public');
fs.mkdirSync(path.join(pub, 'fonts'), { recursive: true });
for (const f of fs.readdirSync(path.join(REPO, 'assets/fonts')).filter((f) => f.endsWith('.ttf'))) {
  fs.copyFileSync(path.join(REPO, 'assets/fonts', f), path.join(pub, 'fonts', f));
}
const manifestFile = path.join(pub, 'footage/manifest.json');
if (!fs.existsSync(manifestFile)) throw new Error('no footage: run capture/capture.mjs first');
if (!fs.existsSync(path.join(pub, 'audio/music-30.wav'))) throw new Error('no music: run audio/make_music.py first');
const manifest = JSON.parse(fs.readFileSync(manifestFile, 'utf8'));

fs.mkdirSync(OUT, { recursive: true });
console.log('bundling…');
const serveUrl = await bundle({ entryPoint: path.join(ROOT, 'src/index.ts'), publicDir: pub });
const ids = ['cs', 'en'].flatMap((l) => ['vertical', 'square', 'landscape'].map((f) => `ad30-${l}-${f}`))
  .filter((id) => !only || only.split(',').includes(id));

const COPY = JSON.parse(fs.readFileSync(path.join(ROOT, 'src/copy.json'), 'utf8'));
// Caption windows in frames (src/Ad30.tsx, scene table T).
const CUES = [[0, 66, (c) => `${c.hook[0].text} ${c.hook[1].text}`], [80, 205, (c) => c.scenes.home.text], [211, 330, (c) => c.scenes.jobs.text],
  [336, 540, (c) => c.scenes.apply.text], [546, 630, (c) => c.scenes.status.text], [636, 742, (c) => `${c.scenes.safety.text}\n${c.scenes.safetySub}`],
  [752, 822, (c) => `${c.free.text}\n${c.freeSub}`], [840, 900, (c) => `${c.slogan.join(' ')}\n${c.cta}: ${c.url}`]];
const stamp = (f) => { const ms = Math.round(f / 30 * 1000); const p = (n, w = 2) => String(n).padStart(w, '0');
  return `${p(Math.floor(ms / 3600000))}:${p(Math.floor(ms / 60000) % 60)}:${p(Math.floor(ms / 1000) % 60)},${p(ms % 1000, 3)}`; };
const srt = (lang) => CUES.map(([a, b, fn], i) => `${i + 1}\n${stamp(a)} --> ${stamp(b)}\n${fn(COPY[lang])}\n`).join('\n');
for (const id of ids) {
  const [, lang, format] = id.split('-');
  const inputProps = { lang, format, manifest, music: 'audio/music-30.wav' };
  const composition = await selectComposition({ serveUrl, id, inputProps, browserExecutable });
  const raw = path.join(OUT, `${id}.raw.mp4`);
  const final = path.join(OUT, `gigvanta-30s-${lang}-${format}.mp4`);
  const t0 = Date.now();
  await renderMedia({ composition, serveUrl, codec: 'h264', crf: 12, pixelFormat: 'yuv420p', audioCodec: 'aac', audioBitrate: '320k',
    outputLocation: raw, inputProps, browserExecutable, concurrency: Number(process.env.RENDER_CONCURRENCY || 3),
    onProgress: ({ progress }) => { if (Math.round(progress * 100) % 25 === 0) process.stdout.write(`\r${id} ${Math.round(progress * 100)}%  `); } });
  // Final encode: standard (limited) range BT.709 H.264 that every platform
  // accepts, and the loudness social video expects (-14 LUFS, -1 dBTP).
  execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-i', raw,
    '-vf', 'scale=in_range=pc:out_range=tv:in_color_matrix=bt709:out_color_matrix=bt709,format=yuv420p',
    '-c:v', 'libx264', '-preset', 'slow', '-crf', '18', '-profile:v', 'high', '-color_range', 'tv',
    '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709',
    '-af', 'loudnorm=I=-14:TP=-1.5:LRA=11', '-ar', '48000', '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', final]);
  fs.unlinkSync(raw);
  await renderStill({ composition, serveUrl, output: path.join(OUT, `gigvanta-30s-${lang}-${format}.jpg`), frame: 872, inputProps,
    browserExecutable, imageFormat: 'jpeg', jpegQuality: 90 });
  fs.writeFileSync(path.join(OUT, `gigvanta-30s-${lang}.srt`), srt(lang));
  console.log(`\r${id} done in ${Math.round((Date.now() - t0) / 1000)} s -> ${path.relative(ROOT, final)}`);
}
