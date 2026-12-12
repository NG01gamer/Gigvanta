// The publish workflow: only a push to this repository's main (after its tests
// passed) or a release tag may deploy the site.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const read = (f) => readFileSync(fileURLToPath(new URL(`../../../.github/workflows/${f}`, import.meta.url)), 'utf8');

// The folded `if: >-` block of a job: every following line indented deeper than `if:`.
function jobIf(yaml, job) {
  const m = new RegExp(`^  ${job}:\\n([\\s\\S]*?)(?=^  [\\w-]+:|(?![\\s\\S]))`, 'm').exec(yaml);
  assert.ok(m, `job ${job} not found`);
  const f = /^(\s+)if: >-\n((?:\1\s+.*\n)+)/m.exec(m[1]);
  assert.ok(f, `job ${job} has no folded if: block`);
  return f[2].replace(/\s+/g, ' ').trim();
}

test('pages deploys only pushes from this repository', () => {
  const cond = jobIf(read('pages.yml'), 'deploy');
  assert.match(cond, /github\.event\.workflow_run\.event == 'push'/);
  assert.match(cond, /github\.event\.workflow_run\.head_repository\.full_name == github\.repository/);
  assert.match(cond, /github\.event\.workflow_run\.conclusion == 'success'/);
});

test('pages waits for the website tests instead of deploying on push', () => {
  const s = read('pages.yml');
  const on = /^on:\n([\s\S]*?)^\S/m.exec(s)[1];
  assert.doesNotMatch(on, /^\s{2}push:/m);
  assert.match(on, /workflows: \['Website tests', 'Build & release'\]/);
  assert.match(on, /workflow_dispatch:/);
});

test('website tests workflow runs unit and browser tests', () => {
  const s = read('web.yml');
  assert.match(s, /^name: Website tests$/m);
  assert.match(s, /node --test 'tests\/web\/unit\/\*\.test\.mjs'/);
  assert.match(s, /npx playwright test/);
  assert.match(s, /stack\.sh down/);
});

test('pages pins the CSP to the configured Supabase origin', () => {
  const s = read('pages.yml');
  assert.match(s, /assert csp\[0\]\.count\('https:\/\/\*\.supabase\.co'\) == 1/);
  assert.match(s, /csp\[0\]\.replace\('https:\/\/\*\.supabase\.co'/);
});

test('pages sets the bot-check site key on both pages', () => {
  const s = read('pages.yml');
  const step = /- name: Set the bot-check site key[\s\S]*?PY\n/.exec(s);
  assert.ok(step, 'no site key step');
  assert.match(step[0], /for p in \('website\/check\.html', 'website\/index\.html'\)/);
});

// A tab left open across a deploy must never mix its old modules with the new
// ones: the modules go out under a folder named after the build, so an old
// tab's import of a screen fails and the page loads again (core/staleReload.js).
test('pages publishes the modules under a folder named after the build', async () => {
  const { execFileSync } = await import('node:child_process');
  const { mkdtempSync, cpSync, readFileSync: readFile, existsSync, rmSync, readdirSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const s = read('pages.yml');
  const step = /- name: Stamp the build on the module URLs\n[\s\S]*?<<'PY'\n([\s\S]*?)\n\s*PY\n/.exec(s);
  assert.ok(step, 'no build stamp step');
  // After the steps that fill index.html, before the upload.
  assert.ok(s.indexOf(step[0]) > s.indexOf('- name: Set the bot-check site key'));
  assert.ok(s.indexOf(step[0]) < s.indexOf('actions/upload-pages-artifact'));
  assert.match(step[0], /BUILD="\$\(git rev-parse --short=12 HEAD\)"/);
  const lines = step[1].split('\n');
  const indent = Math.min(...lines.filter((l) => l.trim()).map((l) => /^ */.exec(l)[0].length));
  const code = lines.map((l) => l.slice(indent)).join('\n');

  const dir = mkdtempSync(join(tmpdir(), 'gv-stamp-'));
  try {
    cpSync(fileURLToPath(new URL('../../../website', import.meta.url)), join(dir, 'website'), { recursive: true });
    const run = (build) => execFileSync('python3', ['-c', code], { cwd: dir, env: { ...process.env, BUILD: build }, stdio: 'pipe' });
    run('0123456789ab');
    const html = readFile(join(dir, 'website', 'index.html'), 'utf8');
    assert.deepEqual(html.match(/<script type="module" src="[^"]*"><\/script>/g),
                     ['<script type="module" src="js-0123456789ab/main.js"></script>']);
    assert.ok(existsSync(join(dir, 'website', 'js-0123456789ab', 'main.js')));
    assert.ok(existsSync(join(dir, 'website', 'js-0123456789ab', 'screens', 'home.js')));
    assert.deepEqual(readdirSync(join(dir, 'website', 'js-0123456789ab')).sort(), readdirSync(join(dir, 'website', 'js')).sort());
    // The folder without a build stays for tabs opened before the first stamped deploy.
    assert.ok(existsSync(join(dir, 'website', 'js', 'main.js')));
    // Anything but a build id is refused, and so is a page that was stamped already.
    assert.throws(() => run('../x'));
    assert.throws(() => run('0123456789ab'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the modules find each other by relative paths only, so the build folder can be renamed', async () => {
  const { readdirSync, readFileSync: readFile, statSync } = await import('node:fs');
  const { join } = await import('node:path');
  const root = fileURLToPath(new URL('../../../website/js', import.meta.url));
  const files = [];
  const walk = (d) => { for (const f of readdirSync(d)) { const p = join(d, f); if (statSync(p).isDirectory()) walk(p); else if (p.endsWith('.js')) files.push(p); } };
  walk(root);
  assert.ok(files.length > 20);
  let seen = 0;
  for (const f of files) {
    const src = readFile(f, 'utf8');
    const specs = [
      ...src.matchAll(/^(?:import|export)\b[^;]*?\bfrom\s+(['"])([^'"]+)\1/gm),
      ...src.matchAll(/^import\s+(['"])([^'"]+)\1/gm),
      ...src.matchAll(/\bimport\(\s*(['"])([^'"]+)\1\s*\)/g),
    ].map((m) => m[2]);
    for (const spec of specs) assert.match(spec, /^\.\.?\//, `${f}: import of ${spec}`);
    seen += specs.length;
    assert.doesNotMatch(src, /import\.meta\.url/, `${f}: a path worked out from the module's own address`);
  }
  assert.ok(seen > 100, `${seen} imports read`);
});
