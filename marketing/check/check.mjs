// Quality and fact checks for rendered advertisements. Exit code 1 if any fails.
//
//   node check/check.mjs out/<date>
//
// Facts: every claim in src/copy.json is backed by text on the live site
// (website/i18n), the ad mentions no feature from the "never claim" list, and
// the call to action points at gigvanta.eu.
// Video: each file is 30 s (+-0.2), 30 fps, the expected size, H.264 + AAC,
// loudness -14 LUFS (+-1.5) with true peak at or under -1 dBTP, and no black
// or frozen stretch longer than 1.5 s.
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const REPO = path.resolve(ROOT, '..');
const dir = path.resolve(ROOT, process.argv[2] || '');
const fails = [];
const ok = [];
const check = (cond, msg) => (cond ? ok : fails).push(msg);

// --- facts --------------------------------------------------------------------
const copy = JSON.parse(fs.readFileSync(path.join(ROOT, 'src/copy.json'), 'utf8'));
const site = Object.fromEntries(['cs', 'en'].map((l) => [l, JSON.parse(fs.readFileSync(path.join(REPO, `website/i18n/${l}.json`), 'utf8'))]));
const text = (v) => (Array.isArray(v) ? v.join(' ') : String(v ?? ''));
for (const c of copy._sources.claims) {
  for (const lang of ['cs', 'en']) {
    const body = c.keys.map((k) => text(site[lang][k])).join(' ');
    for (const k of c.keys) check(site[lang][k] !== undefined, `${lang}: source key ${k} exists`);
    for (const p of c.phrases[lang]) check(body.toLowerCase().includes(p.toLowerCase()), `${lang}: "${p}" is on the site (${c.claim})`);
  }
}
// Things Gigvanta does not do (or not yet): an ad must never say them.
const NEVER = {
  cs: ['garant', 'zaruč', 'platba přes', 'mobilní aplikac', 'ios', 'android', 'tisíce', 'nejlepší', 'ověřen'],
  en: ['guarantee', 'pay through', 'mobile app', 'ios', 'android', 'thousands', 'best ', 'verified', 'instant pay'],
};
for (const lang of ['cs', 'en']) {
  const all = JSON.stringify(copy[lang]).toLowerCase();
  for (const w of NEVER[lang]) check(!all.includes(w), `${lang}: the ad does not say "${w}"`);
  check(copy[lang].url === 'gigvanta.eu', `${lang}: the call to action points at gigvanta.eu`);
}

// --- video --------------------------------------------------------------------
const SIZES = { vertical: [1080, 1920], square: [1080, 1080], landscape: [1920, 1080] };
const files = dir && fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => f.endsWith('.mp4')) : [];
if (process.argv[2]) check(files.length > 0, `videos found in ${path.relative(ROOT, dir)}`);
for (const f of files) {
  const file = path.join(dir, f);
  const fmt = Object.keys(SIZES).find((k) => f.includes(`-${k}.`));
  const probe = JSON.parse(execFileSync('ffprobe', ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', file]).toString());
  const v = probe.streams.find((s) => s.codec_type === 'video');
  const a = probe.streams.find((s) => s.codec_type === 'audio');
  const dur = Number(probe.format.duration);
  check(Math.abs(dur - 30) <= 0.2, `${f}: 30 s long (${dur.toFixed(2)} s)`);
  check(v && v.codec_name === 'h264' && v.pix_fmt === 'yuv420p', `${f}: H.264, yuv420p`);
  check(v && v.r_frame_rate === '30/1', `${f}: 30 fps`);
  check(v && fmt && v.width === SIZES[fmt][0] && v.height === SIZES[fmt][1], `${f}: ${fmt} size ${v?.width}x${v?.height}`);
  check(a && a.codec_name === 'aac', `${f}: AAC audio`);
  const stderr = spawnErr(['-hide_banner', '-nostats', '-i', file, '-af', 'ebur128=peak=true', '-f', 'null', '-']);
  const I = Number((stderr.match(/I:\s+(-?[\d.]+) LUFS/g) || []).pop()?.match(/-?[\d.]+/)[0]);
  const peak = Number((stderr.match(/Peak:\s+(-?[\d.]+) dBFS/g) || []).pop()?.match(/-?[\d.]+/)[0]);
  check(Math.abs(I + 14) <= 1.5, `${f}: loudness ${I} LUFS (target -14)`);
  check(peak <= -0.9, `${f}: true peak ${peak} dBFS (at most -1)`);
  const vis = spawnErr(['-hide_banner', '-nostats', '-i', file, '-an', '-vf', 'blackdetect=d=1.5:pix_th=0.04,freezedetect=n=0.001:d=1.5', '-f', 'null', '-']);
  check(!/black_start/.test(vis), `${f}: no black stretch over 1.5 s`);
  const frozen = (vis.match(/freeze_start: ([\d.]+)/g) || []).map((m) => Number(m.split(': ')[1]));
  // The end card holds still on purpose from 28.6 s.
  check(frozen.every((t) => t >= 28), `${f}: no frozen stretch over 1.5 s before the end card${frozen.length ? ` (${frozen.join(', ')})` : ''}`);
}

function spawnErr(args) {
  // ffmpeg reports its measurements on stderr, whatever the exit code.
  return spawnSync('ffmpeg', args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).stderr || '';
}

for (const m of ok) console.log('ok   ', m);
for (const m of fails) console.log('FAIL ', m);
console.log(`${ok.length} passed, ${fails.length} failed`);
process.exit(fails.length ? 1 : 0);
