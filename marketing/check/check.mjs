// Fact and quality checks for the advertisements. Exit code 1 if any fails.
//
//   node check/check.mjs                 facts.json against the live site's text
//   node check/check.mjs out/<date>      ... and every ad rendered there
//   node check/check.mjs out/<date> --json   the same, as one JSON report
//
// See check/lib.mjs for what each check does. Every rendered ad is
// <name>.concept.json (the words, line by line, with their fact ids) beside
// <name>.mp4 + .jpg + .srt, or <name>.png for a poster.
import fs from 'node:fs';
import path from 'node:path';
import { ROOT, checkFacts, checkOutput, loadFacts, loadSite } from './lib.mjs';

const args = process.argv.slice(2);
const json = args.includes('--json');
const dirArg = args.find((a) => !a.startsWith('--'));
const facts = loadFacts();
const site = loadSite();
const result = { facts: checkFacts(facts, site), outputs: {} };

if (dirArg) {
  const dir = path.resolve(ROOT, dirArg);
  const names = fs.existsSync(dir) ? fs.readdirSync(dir) : [];
  const bases = names.filter((f) => f.endsWith('.concept.json')).map((f) => path.join(dir, f.slice(0, -'.concept.json'.length)));
  const orphan = names.filter((f) => /\.(mp4|png)$/.test(f) && !f.endsWith('.frames.png') && !names.includes(f.replace(/\.(mp4|png)$/, '.concept.json')));
  result.outputs._dir = { ok: [], fails: [] };
  (bases.length ? result.outputs._dir.ok : result.outputs._dir.fails).push(`advertisements found in ${path.relative(ROOT, dir) || dir} (${bases.length})`);
  for (const o of orphan) result.outputs._dir.fails.push(`${o}: has no .concept.json, so its words can't be checked`);
  for (const b of bases) result.outputs[path.basename(b)] = checkOutput(b, facts, site);
}

const all = [result.facts, ...Object.values(result.outputs)];
const passed = all.reduce((n, r) => n + r.ok.length, 0);
const failed = all.reduce((n, r) => n + r.fails.length, 0);
if (json) {
  console.log(JSON.stringify({ passed, failed, facts: result.facts, outputs: result.outputs }, null, 1));
} else {
  for (const r of all) for (const m of r.ok) console.log('ok   ', m);
  for (const r of all) for (const m of r.fails) console.log('FAIL ', m);
  console.log(`${passed} passed, ${failed} failed`);
}
process.exit(failed ? 1 : 0);
