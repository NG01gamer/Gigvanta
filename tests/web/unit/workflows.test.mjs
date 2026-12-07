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
