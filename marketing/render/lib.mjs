// Rendering, as functions (render/render.mjs and worker/generate.mjs use them).
//
// prepare() copies the brand fonts into public/, checks the footage and the
// music are there, and bundles the compositions once. renderAd() renders one
// concept in one format:
//   video  -> <base>.mp4 (loudness -14 LUFS, -1 dBTP, H.264 + AAC, faststart),
//             <base>.jpg (a frame of the end card), <base>.srt (captions)
//   poster -> <base>.png (+ <base>.jpg, for Instagram)
// and always <base>.concept.json, the words with their fact ids, for the checks.
import { bundle } from '@remotion/bundler';
import { renderMedia, renderStill, selectComposition } from '@remotion/renderer';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { FPS, TEMPLATES, compositionId, isStill } from '../src/templates/specs.mjs';
import { srt, storyboard } from '../src/story.mjs';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const REPO = path.resolve(ROOT, '..');
export const PUBLIC = path.join(ROOT, 'public');

export function browserExecutable() {
  return process.env.REMOTION_BROWSER
    || ['/opt/pw-browsers/chromium_headless_shell-1243/chrome-headless-shell-linux64/chrome-headless-shell'].find((p) => fs.existsSync(p)) || null;
}

/** Fonts in place, footage and music present, the compositions bundled: {serveUrl, manifest}. */
export async function prepare({ log = console.log } = {}) {
  // Brand fonts come from the repository's assets, never a copy kept here.
  fs.mkdirSync(path.join(PUBLIC, 'fonts'), { recursive: true });
  for (const f of fs.readdirSync(path.join(REPO, 'assets/fonts')).filter((x) => x.endsWith('.ttf'))) {
    fs.copyFileSync(path.join(REPO, 'assets/fonts', f), path.join(PUBLIC, 'fonts', f));
  }
  const manifestFile = path.join(PUBLIC, 'footage/manifest.json');
  if (!fs.existsSync(manifestFile)) throw new Error('no footage: run capture/run.sh first');
  for (const t of Object.values(TEMPLATES)) {
    if (t.music && !fs.existsSync(path.join(PUBLIC, t.music))) throw new Error(`no ${t.music}: run audio/make_music.py first`);
  }
  const manifest = JSON.parse(fs.readFileSync(manifestFile, 'utf8'));
  log('bundling…');
  const serveUrl = await bundle({ entryPoint: path.join(ROOT, 'src/index.ts'), publicDir: PUBLIC });
  return { serveUrl, manifest };
}

/** The frame a video's poster image is taken from: the end card, once the call to action is in. */
export const posterFrame = (template) => TEMPLATES[template].hit + 32;

/**
 * renderAd({serveUrl, manifest, concept, format, outBase, voice}) -> {files: {mp4, jpg, srt, png, concept}}
 * voice: optional [{from, file}] clips in public/ (render/tts.mjs makes them).
 */
export async function renderAd({ serveUrl, manifest, concept, format, outBase, voice = [], log = () => {} }) {
  const spec = TEMPLATES[concept.template];
  if (!spec.formats.includes(format)) throw new Error(`${concept.template} has no ${format} format`);
  fs.mkdirSync(path.dirname(outBase), { recursive: true });
  const id = compositionId(concept.template, format);
  const withFormat = { ...concept, format };
  const inputProps = { concept: withFormat, format, manifest, music: spec.music, voice };
  const browser = browserExecutable();
  const composition = await selectComposition({ serveUrl, id, inputProps, browserExecutable: browser });
  const files = { concept: `${outBase}.concept.json` };
  if (isStill(format)) {
    files.png = `${outBase}.png`;
    files.jpg = `${outBase}.jpg`;
    await renderStill({ composition, serveUrl, output: files.png, frame: 0, inputProps, browserExecutable: browser, imageFormat: 'png' });
    // Instagram takes JPEG only: the same poster as a high-quality JPEG.
    execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-i', files.png, '-q:v', '2', files.jpg]);
  } else {
    const raw = `${outBase}.raw.mp4`;
    files.mp4 = `${outBase}.mp4`;
    files.jpg = `${outBase}.jpg`;
    files.srt = `${outBase}.srt`;
    let shown = -1;
    await renderMedia({ composition, serveUrl, codec: 'h264', crf: 12, pixelFormat: 'yuv420p', audioCodec: 'aac', audioBitrate: '320k',
      outputLocation: raw, inputProps, browserExecutable: browser, concurrency: Number(process.env.RENDER_CONCURRENCY || 3),
      onProgress: ({ progress }) => { const p = Math.floor(progress * 4) * 25; if (p !== shown) { shown = p; log(`${path.basename(outBase)} ${p}%`); } } });
    // Final encode: standard (limited) range BT.709 H.264 that every platform
    // accepts, and the loudness social video expects (-14 LUFS, -1 dBTP).
    execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-i', raw,
      '-vf', 'scale=in_range=pc:out_range=tv:in_color_matrix=bt709:out_color_matrix=bt709,format=yuv420p',
      '-c:v', 'libx264', '-preset', 'slow', '-crf', '18', '-profile:v', 'high', '-color_range', 'tv',
      '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709',
      '-af', 'loudnorm=I=-14:TP=-1.5:LRA=11', '-ar', '48000', '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', files.mp4]);
    fs.unlinkSync(raw);
    await renderStill({ composition, serveUrl, output: files.jpg, frame: posterFrame(concept.template), inputProps,
      browserExecutable: browser, imageFormat: 'jpeg', jpegQuality: 90 });
    fs.writeFileSync(files.srt, srt(concept));
  }
  fs.writeFileSync(files.concept, `${JSON.stringify(withFormat, null, 1)}\n`);
  return { files };
}

/** When to look at a video concept: a moment into each caption window, once its words are in. */
export const sheetTimes = (concept) => storyboard(concept).map((c) => (c.from + Math.min(48, Math.round((c.until - c.from) * 0.6))) / FPS);

/** A sheet of frames of a video side by side (for reviewing without playing it); `times` in seconds. */
export function frameSheet(mp4, out, { times, height = 480 } = {}) {
  const dur = Number(execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', mp4]).toString());
  const at = times && times.length ? times : Array.from({ length: 6 }, (_, i) => (dur * (i + 0.5)) / 6);
  const tmp = fs.mkdtempSync(path.join(path.dirname(out), '.sheet-'));
  const frames = at.map((t, i) => {
    const f = path.join(tmp, `${i}.png`);
    execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-ss', Math.min(t, dur - 0.05).toFixed(2), '-i', mp4, '-frames:v', '1', '-vf', `scale=-2:${height}`, f]);
    return f;
  });
  execFileSync('ffmpeg', ['-loglevel', 'error', '-y', ...frames.flatMap((f) => ['-i', f]),
    '-filter_complex', `${frames.map((_, i) => `[${i}]pad=iw+12:ih:6:0:0x111310[p${i}]`).join(';')};${frames.map((_, i) => `[p${i}]`).join('')}hstack=${frames.length}`, out]);
  fs.rmSync(tmp, { recursive: true, force: true });
  return out;
}
