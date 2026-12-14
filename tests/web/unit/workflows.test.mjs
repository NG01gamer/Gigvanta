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

// ---------------------------------------------------------------------------
// Migrations reach production only after the tests pass (supabase/README.md,
// "Deploying migrations"), and production is checked every 30 minutes.
// ---------------------------------------------------------------------------

// The lines of one job: from `  <job>:` to the next job (or the end).
function jobBlock(yaml, job) {
  const m = new RegExp(`^  ${job}:\\n([\\s\\S]*?)(?=^  [\\w-]+:\\n|(?![\\s\\S]))`, 'm').exec(yaml);
  assert.ok(m, `job ${job} not found`);
  return m[1];
}

// The `run: |` script of the step with this name, unindented.
function stepRun(yaml, name) {
  const at = yaml.indexOf(`- name: ${name}\n`);
  assert.ok(at >= 0, `step ${name} not found`);
  const rest = yaml.slice(at);
  const m = /\n(\s+)run: \|\n((?:\1\s+.*\n|\s*\n)+)/.exec(rest);
  assert.ok(m, `step ${name} has no run block`);
  const lines = m[2].split('\n');
  const indent = Math.min(...lines.filter((l) => l.trim()).map((l) => /^ */.exec(l)[0].length));
  return lines.map((l) => l.slice(indent)).join('\n');
}

const uses = (yaml) => [...yaml.matchAll(/^\s*-?\s*uses:\s*(\S+)/gm)].map((m) => m[1]);

async function bash(script, env) {
  const { spawnSync } = await import('node:child_process');
  return spawnSync('bash', ['-e', '-c', script], { env: { PATH: process.env.PATH, ...env }, encoding: 'utf8' });
}

test('website tests run for every pull request and push, with no path filter', () => {
  const s = read('web.yml');
  const on = /^on:\n([\s\S]*?)^\S/m.exec(s)[1];
  assert.doesNotMatch(on, /paths(-ignore)?:/);
  assert.match(on, /^  push:\n    branches: \[main, master\]$/m);
  assert.match(on, /^  pull_request:$/m);
  // Runs on main are never cancelled by a newer push, nor replaced while
  // queued (a group of their own): deploy-db and Pages wait for each.
  assert.match(s, /cancel-in-progress: \$\{\{ github\.event_name == 'pull_request' \}\}/);
  assert.match(s, /^  group: web-tests-\$\{\{ github\.event_name == 'pull_request' && github\.ref \|\| github\.run_id \}\}$/m);
});

test('the required "Website tests" job always runs and passes only when the suite passed or was not needed', async () => {
  const s = read('web.yml');
  const gate = jobBlock(s, 'website-tests');
  assert.match(gate, /^    name: Website tests$/m);
  assert.match(gate, /^    needs: \[changes, test\]$/m);
  assert.match(gate, /^    if: always\(\)$/m);
  const test_ = jobBlock(s, 'test');
  assert.match(test_, /^    needs: changes$/m);
  assert.match(test_, /^    if: needs\.changes\.outputs\.web == 'true'$/m);
  // The suite covers the site, its tests, the server and every workflow.
  const changes = jobBlock(s, 'changes');
  assert.match(changes, /website\/\|tests\/web\/\|supabase\/\|\\\.github\/workflows\/\)/);
  assert.match(changes, /git diff --name-only --no-renames "\$BASE" HEAD/);

  const m = /\n(\s+)run: \|\n((?:\1\s+.*\n|\s*\n)+)/.exec(gate);
  const script = m[2].split('\n').map((l) => l.trim()).join('\n');
  const cases = [
    [{ CHANGES: 'success', WEB: 'true', TEST: 'success' }, 0],
    [{ CHANGES: 'success', WEB: 'false', TEST: 'skipped' }, 0],
    [{ CHANGES: 'success', WEB: 'true', TEST: 'failure' }, 1],
    [{ CHANGES: 'success', WEB: 'true', TEST: 'cancelled' }, 1],
    [{ CHANGES: 'success', WEB: 'true', TEST: 'skipped' }, 1],
    [{ CHANGES: 'failure', WEB: '', TEST: 'skipped' }, 1],
  ];
  for (const [env, code] of cases) assert.equal((await bash(script, env)).status, code, JSON.stringify(env));
});

test('the migration rules run before the server tests, and the whole server suite runs', () => {
  const rel = read('release.yml');
  const online = jobBlock(rel, 'online');
  assert.match(online, /^    name: Online accounts \(local Supabase stack\)$/m);
  assert.match(online, /fetch-depth: 0/);
  const rules = online.indexOf('python3 "$CM" --base "$BASE" --head HEAD');
  const suite = online.indexOf('run: python -m pytest -q supabase/tests\n');
  assert.ok(rules > 0 && suite > rules, 'check_migrations runs first, then every file in supabase/tests');
  // The push's previous commit, or the pull request's base.
  assert.match(online, /BASE: \$\{\{ github\.event_name == 'pull_request' && github\.event\.pull_request\.base\.sha \|\| github\.event\.before \}\}/);
  // No -k, -m or file list that could leave test_minor_privacy.py or test_review_safety.py out.
  assert.doesNotMatch(online, /pytest[^\n]*(\s-k\s|\s-m\s|--deselect|--ignore|supabase\/tests\/test_)/);

  const web = jobBlock(read('web.yml'), 'test');
  assert.match(web, /python3 "\$CM" --base "\$BASE" --head HEAD/);
});

// A scratch git repository: main with website/, a branch "pr" made by fn.
async function scratchRepo(fn) {
  const { spawnSync } = await import('node:child_process');
  const { mkdtempSync, mkdirSync, writeFileSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const dir = mkdtempSync(join(tmpdir(), 'wf-'));
  const sh = (cmd) => {
    const r = spawnSync('bash', ['-e', '-c', cmd], { cwd: dir, encoding: 'utf8',
      env: { PATH: process.env.PATH, HOME: dir, GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.com',
             GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.com' } });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const put = (f, text) => { mkdirSync(join(dir, f, '..'), { recursive: true }); writeFileSync(join(dir, f), text); };
  sh('git init -q -b main && git config commit.gpgsign false');
  put('website/js/main.js', 'console.log(1);\n'.repeat(20));
  put('.github/workflows/deploy-db.yml', 'name: Deploy database\n');
  put('supabase/tools/check_migrations.py', 'import sys\nprint("base rules")\nsys.exit(1)\n');
  put('src/a.cpp', 'int a;\n');
  sh('git add -A && git commit -qm base && git checkout -q -b pr');
  fn({ sh, put });
  sh('git add -A && git commit -qm pr');
  return { dir, sh, base: sh('git rev-parse main') };
}

test('a pull request that edits any workflow or moves a file out of website/ runs the suite', async () => {
  const script = stepRun(read('web.yml'), 'What changed');
  const { spawnSync } = await import('node:child_process');
  const { readFileSync: rf, mkdtempSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const cases = [
    [({ put }) => put('.github/workflows/deploy-db.yml', 'name: Deploy database\non: {}\n'), 'true'],
    [({ sh }) => sh('mkdir -p marketing && git mv website/js/main.js marketing/main.js'), 'true'],
    [({ put }) => put('src/a.cpp', 'int b;\n'), 'false'],
  ];
  for (const [change, want] of cases) {
    const repo = await scratchRepo(change);
    const out = join(mkdtempSync(join(tmpdir(), 'out-')), 'o');
    const r = spawnSync('bash', ['-e', '-c', script], { cwd: repo.dir, encoding: 'utf8',
      env: { PATH: process.env.PATH, EVENT: 'pull_request', BASE: repo.base, GITHUB_OUTPUT: out } });
    assert.equal(r.status, 0, r.stderr);
    assert.match(rf(out, 'utf8'), new RegExp(`^web=${want}$`, 'm'), r.stdout);
  }
});

test('the migration rules that judge a change are the base commit\'s copy, not the pushed one', async () => {
  const { spawnSync } = await import('node:child_process');
  const { mkdtempSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  for (const [file, job] of [['web.yml', 'test'], ['release.yml', 'online']]) {
    const script = stepRun(jobBlock(read(file), job), 'Migration rules');
    // The pushed commit "fixes" the rules so that they pass anything.
    const repo = await scratchRepo(({ put }) => put('supabase/tools/check_migrations.py', 'print("ok")\n'));
    const run = (base) => spawnSync('bash', ['-e', '-c', script], { cwd: repo.dir, encoding: 'utf8',
      env: { PATH: process.env.PATH, BASE: base, RUNNER_TEMP: mkdtempSync(join(tmpdir(), 'rt-')) } });
    let r = run(repo.base);
    assert.notEqual(r.status, 0, `${file}: ${r.stdout}`);
    assert.match(r.stdout, /base rules/);
    // Without a base commit (a new branch), main's copy; without any, this commit's.
    repo.sh('git update-ref refs/remotes/origin/main main');
    r = run('0'.repeat(40));
    assert.match(r.stdout, /base rules/, file);
    repo.sh('git update-ref -d refs/remotes/origin/main');
    r = run('');
    assert.equal(r.status, 0, file);
    assert.match(r.stdout, /^ok$/m, file);
  }
});

test('deploy-db applies migrations only after both test workflows passed on a push to main', () => {
  const s = read('deploy-db.yml');
  assert.match(s, /^name: Deploy database$/m);
  const on = /^on:\n([\s\S]*?)^\S/m.exec(s)[1];
  assert.match(on, /workflows: \['Build & release'\]/);
  assert.doesNotMatch(on, /^\s{2}(push|pull_request):/m);
  const cond = jobIf(s, 'deploy');
  assert.match(cond, /github\.event\.workflow_run\.conclusion == 'success'/);
  assert.match(cond, /github\.event\.workflow_run\.event == 'push'/);
  assert.match(cond, /github\.event\.workflow_run\.head_repository\.full_name == github\.repository/);
  assert.match(cond, /github\.event\.workflow_run\.head_branch == 'main'/);
  assert.match(cond, /github\.event_name == 'workflow_dispatch' && github\.ref == 'refs\/heads\/main'/);
  const job = jobBlock(s, 'deploy');
  assert.match(job, /environment:\n\s+name: production/);
  // Waits for web.yml's run on the same commit, up to an hour, every 30 s.
  const wait = stepRun(s, 'Wait for "Website tests" on the same commit');
  assert.match(wait, /actions\/workflows\/web\.yml\/runs\?head_sha=\$SHA&event=push/);
  assert.match(wait, /SECONDS \+ 3600/);
  assert.match(wait, /sleep 30/);
  assert.match(wait, /"completed success"\) echo "go=true" >> "\$GITHUB_OUTPUT"; exit 0/);
  // The checked-out commit is the tested one.
  assert.match(s, /SHA: \$\{\{ github\.event\.workflow_run\.head_sha \|\| github\.sha \}\}/);
  assert.match(s, /ref: \$\{\{ env\.SHA \}\}/);
  // Dry run until the owner flips the one-line switch.
  assert.match(s, /^  APPLY: 'false'$/m);
  const push = stepRun(s, 'Push the migrations');
  assert.match(push, /supabase db push --dry-run --db-url "\$PROD_DB_URL"/);
  assert.match(push, /if \[ "\$APPLY" = true \]; then\n\s+supabase --yes db push --db-url "\$PROD_DB_URL"/);
  assert.match(s, /^  SUPABASE_CLI_VERSION: '\d+\.\d+\.\d+'$/m);
  assert.match(s, /version: \$\{\{ env\.SUPABASE_CLI_VERSION \}\}/);
});

test('deploy-db runs only for main, and only runs that may deploy join its concurrency group', () => {
  const s = read('deploy-db.yml');
  const on = /^on:\n([\s\S]*?)^\S/m.exec(s)[1];
  assert.match(on, /^    workflows: \['Build & release'\]\n    types: \[completed\]\n    branches: \[main\]$/m);
  // No workflow-level group: a skipped pull-request run must never replace a waiting deploy.
  assert.doesNotMatch(s, /^concurrency:/m);
  const job = jobBlock(s, 'deploy');
  assert.match(job, /^    concurrency:\n      group: deploy-db\n      cancel-in-progress: false$/m);
  const steps = ['- uses: actions/checkout@', '- uses: supabase/setup-cli@', '- name: Push the migrations'];
  for (const st of steps) {
    const at = s.indexOf(st);
    assert.match(s.slice(at, at + 200), /if: steps\.secret\.outputs\.configured == 'true' && steps\.wait\.outputs\.go == 'true'/, st);
  }
});

// A fake `gh` (and `supabase`) on PATH: compare answers $COMPARE (or fails
// when it is "error"), the runs query answers $STATE.
async function fakeTools() {
  const { mkdtempSync, writeFileSync, chmodSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const dir = mkdtempSync(join(tmpdir(), 'gv-gh-'));
  writeFileSync(join(dir, 'gh'), `#!/bin/bash
echo "$*" >> "$CALLS"
case "$*" in
  *compare/*) [ "$COMPARE" = error ] && exit 1; echo "$COMPARE" ;;
  *commits/*) [ "$HEAD" = error ] && exit 1; echo "\${HEAD:-def456}" ;;
  *web.yml/runs*) echo "$STATE" ;;
  *release.yml/runs*) [ "$RELEASE" = error ] && exit 1; echo "$RELEASE" ;;
  *) exit 2 ;;
esac
`);
  writeFileSync(join(dir, 'supabase'), '#!/bin/bash\necho "supabase $*" >> "$CALLS"\n');
  chmodSync(join(dir, 'gh'), 0o755);
  chmodSync(join(dir, 'supabase'), 0o755);
  return dir;
}

test('deploy-db deploys only main\'s newest commit, and a superseded run succeeds with a notice', async () => {
  const { readFileSync: readFile, rmSync } = await import('node:fs');
  const { join } = await import('node:path');
  const dir = await fakeTools();
  const s = read('deploy-db.yml');
  const wait = stepRun(s, 'Wait for "Website tests" on the same commit');
  const push = stepRun(s, 'Push the migrations');
  const run = async (script, env) => {
    const out = join(dir, `out-${Math.random()}`);
    const calls = join(dir, `calls-${Math.random()}`);
    const r = await bash(script, { PATH: `${dir}:${process.env.PATH}`, GITHUB_OUTPUT: out, CALLS: calls,
                                   GITHUB_REPOSITORY: 'o/r', SHA: 'abc', APPLY: 'false', ...env });
    const read_ = (f) => { try { return readFile(f, 'utf8'); } catch { return ''; } };
    return { ...r, output: read_(out), calls: read_(calls) };
  };
  try {
    let r = await run(wait, { COMPARE: 'identical', STATE: 'completed success' });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.match(r.output, /^go=true$/m);
    r = await run(wait, { COMPARE: 'identical', STATE: 'completed failure' });
    assert.equal(r.status, 1);
    assert.match(r.stdout, /::error::Website tests did not pass/);
    // Main moved on: no wait, no error email, nothing applied.
    r = await run(wait, { COMPARE: 'ahead', STATE: 'in_progress ' });
    assert.equal(r.status, 0);
    assert.match(r.output, /^go=false$/m);
    assert.match(r.stdout, /::notice::main has moved past abc \(ahead\)/);
    assert.doesNotMatch(r.calls, /web\.yml\/runs/);
    r = await run(wait, { COMPARE: 'diverged', STATE: 'completed cancelled' });
    assert.equal(r.status, 0);
    assert.match(r.output, /^go=false$/m);
    // The comparison itself failing never passes quietly.
    r = await run(wait, { COMPARE: 'error', STATE: 'completed success' });
    assert.equal(r.status, 1);
    assert.doesNotMatch(r.output, /go=true/);
    // Right before the push, main is checked again.
    r = await run(push, { COMPARE: 'ahead' });
    assert.equal(r.status, 0);
    assert.match(r.stdout, /::notice::main has moved past abc/);
    assert.doesNotMatch(r.calls, /supabase/);
    r = await run(push, { COMPARE: 'identical' });
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.calls, /supabase db push --dry-run --db-url/);
    r = await run(push, { COMPARE: 'error' });
    assert.equal(r.status, 1);
    assert.doesNotMatch(r.calls, /supabase/);
    // Run by hand: "Build & release" must have passed for the commit too.
    r = await run(wait, { EVENT: 'workflow_dispatch', RELEASE: 'completed success', COMPARE: 'identical',
                          STATE: 'completed success' });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.match(r.output, /^go=true$/m);
    assert.match(r.calls, /release\.yml\/runs\?head_sha=abc&event=push/);
    for (const rel of ['completed failure', 'in_progress ', 'missing', 'error']) {
      r = await run(wait, { EVENT: 'workflow_dispatch', RELEASE: rel, COMPARE: 'identical', STATE: 'completed success' });
      assert.equal(r.status, 1, rel);
      assert.doesNotMatch(r.output, /go=true/, rel);
    }
    // After a workflow_run the condition already checked it: no extra call.
    r = await run(wait, { EVENT: 'workflow_run', RELEASE: 'missing', COMPARE: 'identical', STATE: 'completed success' });
    assert.equal(r.status, 0);
    assert.doesNotMatch(r.calls, /release\.yml/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('deploy-db and health succeed with a notice when their secret is missing', async () => {
  const d = await bash(stepRun(read('deploy-db.yml'), 'Is there a database to deploy to?'),
                       { PROD_DB_URL: '', GITHUB_OUTPUT: '/dev/null' });
  assert.equal(d.status, 0, d.stderr);
  assert.match(d.stdout, /::notice::PROD_DB_URL is not set/);
  const s = read('deploy-db.yml');
  for (const step of ['Wait for "Website tests" on the same commit', 'Push the migrations']) {
    const at = s.indexOf(`- name: ${step}\n`);
    assert.match(s.slice(at, at + 200), /if: steps\.secret\.outputs\.configured == 'true'/, step);
  }
  assert.equal((s.match(/if: steps\.secret\.outputs\.configured == 'true'/g) || []).length, 4);

  const h = await bash(stepRun(read('health.yml'), 'Read the health report'), { HEALTH_DB_URL: '' });
  assert.equal(h.status, 0, h.stderr);
  assert.match(h.stdout, /::notice::HEALTH_DB_URL is not set/);
});

test('health checks production every 30 minutes as gigvanta_health and fails on any safety count', () => {
  const s = read('health.yml');
  const cron = /cron: '([^']+)'/.exec(s)[1].split(' ');
  const minutes = cron[0].split(',').map(Number);
  assert.equal(minutes.length, 2);
  assert.equal(Math.abs(minutes[1] - minutes[0]), 30);
  assert.deepEqual(cron.slice(1), ['*', '*', '*', '*']);
  // Its own environment: 48 runs a day stay out of production's deployments.
  assert.match(jobBlock(s, 'health'), /environment:\n\s+name: production-health\n/);
  const run = stepRun(s, 'Read the health report');
  assert.match(run, /psql "\$HEALTH_DB_URL" [^\n]*-v ON_ERROR_STOP=1 -c 'select private\.health_report\(\)' > report\.json/);
  assert.match(run, /python3 supabase\/tools\/health_check\.py report\.json/);
});

test('the health parser fails the run on any non-zero safety count', async () => {
  const { spawnSync } = await import('node:child_process');
  const script = fileURLToPath(new URL('../../../supabase/tools/health_check.py', import.meta.url));
  const keys = ['minors_public', 'employers_unconfirmed_open_jobs', 'reported_reviews_visible', 'youth_jobs_outside_hours',
                'health_role_exposed'];
  const sample = (over = {}) => JSON.stringify({
    version: 1, safety: { ...Object.fromEntries(keys.map((k) => [k, 0])), ...over },
    watch: { youth_jobs_without_times: 3 }, net_queue_readable: false, notes: {} });
  const run = (input) => spawnSync('python3', [script], { input, encoding: 'utf8' });
  const clean = run(sample());
  assert.equal(clean.status, 0, clean.stdout);
  assert.match(clean.stdout, /::warning::youth_jobs_without_times: 3/);
  for (const k of keys) {
    const r = run(sample({ [k]: 1 }));
    assert.equal(r.status, 1, k);
    assert.match(r.stdout, new RegExp(`::error::${k}: 1`));
  }
  assert.equal(run('').status, 1);
  assert.equal(run('{"version": 1}').status, 1);
});

test('the workflows that reach production pin every action to a full commit and the CLI to a version', () => {
  for (const f of ['deploy-db.yml', 'health.yml']) {
    const all = uses(read(f));
    assert.ok(all.length >= 1, f);
    for (const u of all) assert.match(u, /^[\w.-]+\/[\w.-]+@[0-9a-f]{40}$/, `${f}: ${u}`);
  }
  assert.ok(uses(read('deploy-db.yml')).some((u) => u.startsWith('supabase/setup-cli@')));
});

test('pages still deploys only pushes to main or master and release tags', () => {
  const cond = jobIf(read('pages.yml'), 'deploy');
  assert.match(cond, /github\.event\.workflow_run\.name == 'Website tests' && \(github\.event\.workflow_run\.head_branch == 'main' \|\| github\.event\.workflow_run\.head_branch == 'master'\)/);
  assert.match(cond, /github\.event\.workflow_run\.name == 'Build & release' && startsWith\(github\.event\.workflow_run\.head_branch, 'v'\)/);
  assert.equal(cond, jobIf(read('pages.yml'), 'check-page'));
});

test('no workflow writes a secret or a password into the repository', () => {
  for (const f of ['deploy-db.yml', 'health.yml', 'web.yml', 'release.yml']) {
    const s = read(f);
    assert.doesNotMatch(s, /postgres(ql)?:\/\/[^\s"'$]+:[^\s"'@$]+@/i, f);
    assert.doesNotMatch(s, /password\s*[:=]\s*['"][^'"$]+['"]/i, f);
  }
});

test('pages: only the deploy job joins the concurrency group, and a running deploy is never cancelled', () => {
  const s = read('pages.yml');
  // A workflow-level group would let any pull request's skipped run cancel a deploy.
  assert.doesNotMatch(s, /^concurrency:/m);
  assert.doesNotMatch(s, /cancel-in-progress: true/);
  assert.match(jobBlock(s, 'deploy'), /^    concurrency:\n      group: pages\n      cancel-in-progress: false$/m);
  assert.doesNotMatch(jobBlock(s, 'check-page'), /concurrency:/);
});

test('website tests: every push runs the whole suite; a pull request compares with its base, never with itself', async () => {
  const { mkdtempSync, writeFileSync, mkdirSync, readFileSync: readFile, rmSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const { spawnSync } = await import('node:child_process');
  const script = stepRun(read('web.yml'), 'What changed');
  const dir = mkdtempSync(join(tmpdir(), 'gv-web-'));
  const git = (...a) => {
    const r = spawnSync('git', ['-C', dir, ...a], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  try {
    git('init', '-q', '-b', 'main');
    git('config', 'user.email', 'test@example.com');
    git('config', 'user.name', 'Test');
    git('config', 'commit.gpgsign', 'false');
    writeFileSync(join(dir, 'README.md'), 'x\n');
    git('add', '-A'); git('commit', '-q', '-m', 'one');
    mkdirSync(join(dir, 'website'));
    writeFileSync(join(dir, 'website', 'index.html'), '<p>\n');
    git('add', '-A'); git('commit', '-q', '-m', 'two');
    // origin/main is the pushed commit itself, as in a push's checkout.
    git('update-ref', 'refs/remotes/origin/main', 'HEAD');
    const run = (env) => {
      const out = join(dir, `out-${Math.random()}`);
      const r = spawnSync('bash', ['-e', '-c', `cd "${dir}"\n${script}`],
                          { env: { PATH: process.env.PATH, GITHUB_OUTPUT: out, ...env }, encoding: 'utf8' });
      assert.equal(r.status, 0, r.stdout + r.stderr);
      return readFile(out, 'utf8');
    };
    // A pull request whose base is gone, or is the commit itself: compared with HEAD^, website/ changed.
    assert.match(run({ EVENT: 'pull_request', BASE: '1234567890abcdef1234567890abcdef12345678' }), /^web=true$/m);
    assert.match(run({ EVENT: 'pull_request', BASE: '0'.repeat(40) }), /^web=true$/m);
    // A change the suite doesn't cover: a pull request skips the browser suite.
    writeFileSync(join(dir, 'README.md'), 'y\n');
    const before = git('rev-parse', 'HEAD');
    git('add', '-A'); git('commit', '-q', '-m', 'three');
    git('update-ref', 'refs/remotes/origin/main', 'HEAD');
    assert.match(run({ EVENT: 'pull_request', BASE: before }), /^web=false$/m);
    // A push never does: Pages publishes the pushed commit, with every earlier
    // push's website/ in it, whose own run may still be going (or fail later).
    assert.match(run({ EVENT: 'push', BASE: before }), /^web=true$/m);
    assert.doesNotMatch(run({ EVENT: 'push', BASE: before }), /web=false/);
    assert.match(run({ EVENT: 'workflow_dispatch', BASE: '' }), /^web=true$/m);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('pages publishes only main\'s newest commit after "Website tests"; an older run succeeds with a notice', async () => {
  const { readFileSync: readFile, rmSync } = await import('node:fs');
  const { join } = await import('node:path');
  const s = read('pages.yml');
  for (const job of ['check-page', 'deploy']) {
    const block = jobBlock(s, job);
    const steps = block.split('\n      - ').slice(1);
    assert.match(steps[0], /^name: Main's newest commit\n\s+id: newest\n/, job);
    for (const st of steps.slice(1)) {
      assert.match(st, /\n\s+if: steps\.newest\.outputs\.go == 'true'\n/, `${job}: ${st.split('\n')[0]}`);
    }
  }
  const dir = await fakeTools();
  const script = stepRun(s, "Main's newest commit");
  const run = async (env) => {
    const out = join(dir, `out-${Math.random()}`);
    const calls = join(dir, `calls-${Math.random()}`);
    const r = await bash(script, { PATH: `${dir}:${process.env.PATH}`, GITHUB_OUTPUT: out, CALLS: calls,
                                   GITHUB_REPOSITORY: 'o/r', EVENT: 'workflow_run', RUN_NAME: 'Website tests',
                                   SHA: 'abc', BRANCH: 'main', ...env });
    const read_ = (f) => { try { return readFile(f, 'utf8'); } catch { return ''; } };
    return { ...r, output: read_(out), calls: read_(calls) };
  };
  try {
    let r = await run({ COMPARE: 'identical' });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.match(r.output, /^go=true$/m);
    assert.match(r.output, /^ref=abc$/m);
    assert.match(r.calls, /compare\/abc\.\.\.main/);
    // A newer push is on main: its run publishes; this one rolls nothing back.
    r = await run({ COMPARE: 'ahead' });
    assert.equal(r.status, 0);
    assert.match(r.output, /^go=false$/m);
    assert.match(r.stdout, /::notice::main has moved past abc \(ahead\)/);
    r = await run({ COMPARE: 'error' });
    assert.equal(r.status, 1);
    assert.doesNotMatch(r.output, /go=true/);
    // A run by hand publishes the default branch, as before.
    r = await run({ COMPARE: 'error', EVENT: 'workflow_dispatch', RUN_NAME: '' });
    assert.equal(r.status, 0);
    assert.match(r.output, /^go=true$/m);
    assert.doesNotMatch(r.output, /^ref=/m);
    assert.equal(r.calls, '');
    // A release tag publishes the default branch's head, and only once its push's
    // "Website tests" passed: a failed or unfinished run publishes nothing.
    const release = { RUN_NAME: 'Build & release', BRANCH: 'v1.4.0', SHA: 'tagged', DEFAULT_BRANCH: 'main',
                      COMPARE: 'error' };
    r = await run({ ...release, STATE: 'completed success' });
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.match(r.output, /^go=true$/m);
    assert.match(r.output, /^ref=def456$/m);
    assert.match(r.calls, /repos\/o\/r\/commits\/main/);
    assert.match(r.calls, /workflows\/web\.yml\/runs\?head_sha=def456&event=push/);
    for (const state of ['completed failure', 'in_progress ', 'missing']) {
      r = await run({ ...release, STATE: state });
      assert.equal(r.status, 0, state);
      assert.match(r.output, /^go=false$/m, state);
      assert.doesNotMatch(r.output, /go=true/, state);
      assert.match(r.stdout, /::notice::Website tests for main's head def456/, state);
    }
    r = await run({ ...release, HEAD: 'error', STATE: 'completed success' });
    assert.equal(r.status, 1);
    assert.doesNotMatch(r.output, /go=true/);
    // Both jobs check out the commit this step chose.
    for (const job of ['check-page', 'deploy']) {
      assert.match(jobBlock(s, job), /uses: actions\/checkout@v4\n\s+if: steps\.newest\.outputs\.go == 'true'\n\s+with:\n\s+ref: \$\{\{ steps\.newest\.outputs\.ref \}\}\n/, job);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
