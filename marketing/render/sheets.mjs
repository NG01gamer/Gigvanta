// Frame sheets for rendered videos: one frame from each caption window, side
// by side, next to each video as <name>.frames.png.
//
//   node render/sheets.mjs out/<date>
import fs from 'node:fs';
import path from 'node:path';
import { frameSheet, sheetTimes } from './lib.mjs';

const dir = path.resolve(process.argv[2] || '.');
for (const f of fs.readdirSync(dir).filter((x) => x.endsWith('.mp4'))) {
  const base = path.join(dir, f.slice(0, -4));
  const concept = fs.existsSync(`${base}.concept.json`) ? JSON.parse(fs.readFileSync(`${base}.concept.json`, 'utf8')) : null;
  frameSheet(`${base}.mp4`, `${base}.frames.png`, { times: concept ? sheetTimes(concept) : undefined });
  console.log('sheet', path.basename(base));
}
