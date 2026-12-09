// The shared filter cases (supabase/tests/fixtures/job_filter_cases.json): the
// same jobs, filters and answers are checked against the server's copy of the
// filter and the desktop app's.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { filterJobs, filtersFromQuery } from '../../../website/js/core/jobFilter.js';

const CASES = JSON.parse(readFileSync(new URL('../../../supabase/tests/fixtures/job_filter_cases.json', import.meta.url), 'utf8'));
const emptyCtx = { hiddenCategories: new Set(), reportedJobIds: new Set() };

test('the cases have unique names and both answers', () => {
  assert.equal(new Set(CASES.map((c) => c.name)).size, CASES.length);
  assert.ok(CASES.some((c) => c.match) && CASES.some((c) => !c.match));
});

for (const c of CASES) {
  test(c.name, () => {
    const f = filtersFromQuery(new URLSearchParams(c.filters));
    const me = { availability: c.me.availability ? new Set(c.me.availability) : null, mySkills: c.me.skills };
    assert.equal(filterJobs([c.job], f, { ...emptyCtx, ...me, today: c.today }).length, c.match ? 1 : 0);
  });
}
