// When I'm free: the grid in Settings, "Fits my week" and "Matches my skills"
// on Find work, and the privacy page's paragraph about it.
import { test, expect, signUpApi, signInPage, newJobApi, restAs, serviceRest, axeCheck } from './fixtures.mjs';

const SATURDAY = { schedule_kind: 'weekly', weekdays: [6] };
const MORNING = { ...SATURDAY, start_time: '09:00', end_time: '13:00' };
const EVENING = { ...SATURDAY, start_time: '18:00', end_time: '21:00' };

async function openFilters(page, name = 'Filters') {
  const filters = page.getByRole('button', { name, exact: true });
  if ((await filters.getAttribute('aria-expanded')) === 'false') await filters.click();
}

// Every word of every column header stays on one line and inside its column.
const splitHeaderWords = (page) => page.evaluate(() => {
  const split = [];
  for (const th of document.querySelectorAll('.availability-grid th[scope="col"]')) {
    if (th.scrollWidth > th.clientWidth) split.push(`${th.textContent} is wider than its column`);
    const walker = document.createTreeWalker(th, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      for (const m of node.data.matchAll(/\S+/g)) {
        const range = document.createRange();
        range.setStart(node, m.index);
        range.setEnd(node, m.index + m[0].length);
        const lines = new Set([...range.getClientRects()].map((r) => Math.round(r.top)));
        if (lines.size > 1) split.push(m[0]);
      }
    }
  }
  return split;
});

// Marks the toasts on screen, then waits for a new "Saved." one.
async function tapAndWaitForSaved(page, button) {
  await page.evaluate(() => { for (const t of document.querySelectorAll('.toast')) t.dataset.seen = '1'; });
  await button.click();
  await expect(page.locator('.toast:not([data-seen])').filter({ hasText: 'Saved.' })).toBeVisible();
}

const availabilityOf = async (user) => (await serviceRest('GET', `private_details?select=availability&user_id=eq.${user.id}`))[0]
  .availability;

test('a worker keeps Saturday free and Fits my week finds the Saturday morning job', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  await newJobApi(employer, { title: `Ráno ${tag}`, ...MORNING, duration: 'Every Saturday, 9:00–13:00' });
  await newJobApi(employer, { title: `Večer ${tag}`, ...EVENING, duration: 'Every Saturday, 18:00–21:00' });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Eva ${tag}` });
  await signInPage(page, worker);

  await page.goto('/#/settings');
  const grid = page.getByRole('region', { name: "When I'm free" });
  await expect(grid).toContainText('Only you can see this. Gigvanta uses it only to filter jobs for you.');
  await expect(grid.getByRole('columnheader', { name: 'Mornings 6–12' })).toBeVisible();
  await expect(grid.getByRole('rowheader', { name: 'Saturday' })).toBeVisible();
  expect(await splitHeaderWords(page)).toEqual([]);
  await grid.getByRole('button', { name: 'Saturday, Mornings 6–12' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved.' })).toBeVisible();
  await grid.getByRole('button', { name: 'Saturday, Afternoons 12–17' }).click();
  await expect.poll(() => availabilityOf(worker)).toEqual(['sat-am', 'sat-pm']);
  await page.reload();
  await expect(grid.getByRole('button', { name: 'Saturday, Mornings 6–12' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('button', { name: 'Saturday, Afternoons 12–17' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('button', { name: 'Saturday, Evenings 17–22' })).toHaveAttribute('aria-pressed', 'false');
  await expect(grid.getByRole('button', { name: 'Sunday, Mornings 6–12' })).toHaveAttribute('aria-pressed', 'false');

  await page.goto(`/#/jobs?q=${tag}`);
  const morning = page.getByRole('article', { name: `Ráno ${tag}` });
  const evening = page.getByRole('article', { name: `Večer ${tag}` });
  await expect(morning).toBeVisible();
  await expect(evening).toBeVisible();
  await openFilters(page);
  await page.getByRole('button', { name: 'Fits my week', exact: true }).click();
  await expect(page.getByRole('button', { name: 'Fits my week', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(page).toHaveURL(/fit=1/);
  await expect(morning).toBeVisible();
  await expect(evening).toHaveCount(0);
  await expect(page.locator('.results-summary')).toContainText('Fits my week');

  // Nothing fits: many jobs don't list times yet.
  await page.goto(`/#/jobs?q=${encodeURIComponent(`Večer ${tag}`)}&fit=1`);
  await expect(page.getByText("Many jobs don't list times yet.")).toBeVisible();
  await page.getByRole('button', { name: 'Show all jobs' }).click();
  await expect(evening).toBeVisible();
  await expect(page).not.toHaveURL(/fit=/);
});

test('ticking several parts of the week leaves one Saved. message, not a pile over the grid', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Lenka ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/settings');
  const grid = page.getByRole('region', { name: "When I'm free" });
  for (const name of ['Monday, Mornings 6–12', 'Tuesday, Mornings 6–12', 'Wednesday, Mornings 6–12',
    'Monday, Evenings 17–22']) {
    await tapAndWaitForSaved(page, grid.getByRole('button', { name }));
  }
  await expect.poll(() => availabilityOf(worker)).toEqual(['mon-am', 'mon-eve', 'tue-am', 'wed-am']);
  // Counted at once: each toast leaves on its own after 4 s.
  expect(await page.locator('.toast').count()).toBe(1);
});

test('when a queued save fails after one went through, Find work still knows the saved week', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Ota ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/settings');
  const grid = page.getByRole('region', { name: "When I'm free" });
  let release;
  const held = new Promise((resolve) => { release = resolve; });
  let patches = 0;
  await page.route('**/rest/v1/private_details*', async (route) => {
    if (route.request().method() !== 'PATCH') return route.continue();
    patches += 1;
    if (patches === 1) { await held; return route.continue(); }
    return route.fulfill({ status: 500, contentType: 'application/json', body: '{"message":"down"}' });
  });
  await grid.getByRole('button', { name: 'Saturday, Mornings 6–12' }).click();
  await expect.poll(() => patches).toBe(1);
  await grid.getByRole('button', { name: 'Sunday, Mornings 6–12' }).click();
  release();
  await expect.poll(() => patches).toBe(2);
  await expect(page.locator('.toast-danger')).toBeVisible();
  await expect(grid.getByRole('button', { name: 'Saturday, Mornings 6–12' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('button', { name: 'Sunday, Mornings 6–12' })).toHaveAttribute('aria-pressed', 'false');
  expect(await availabilityOf(worker)).toEqual(['sat-am']);
  await page.unroute('**/rest/v1/private_details*');
  // Without a reload, Find work offers Fits my week, as the server has a week.
  await page.evaluate(() => { location.hash = '#/jobs'; });
  await openFilters(page);
  await expect(page.getByRole('button', { name: 'Fits my week', exact: true })).toBeVisible();
});

test('a worker who never said when they are free gets a link to Settings', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  await signInPage(page, worker);
  await page.goto(`/#/jobs?q=${tag}&fit=1`);
  await openFilters(page);
  await expect(page.getByRole('button', { name: 'Fits my week' })).toHaveCount(0);
  await expect(page).not.toHaveURL(/fit=/);
  const link = page.getByRole('link', { name: "Set when you're free" });
  await expect(link).toHaveAttribute('href', '#/settings');
  await link.click();
  await expect(page.getByRole('region', { name: "When I'm free" })).toBeVisible();
  // No skills on the profile: no Matches my skills.
  await page.goto(`/#/jobs?q=${tag}`);
  await openFilters(page);
  await expect(page.getByRole('button', { name: 'Matches my skills' })).toHaveCount(0);
});

test('Matches my skills finds the job that names a skill from the profile', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await newJobApi(employer, { title: `IT podpora ${tag}`, skills: '' });
  await newJobApi(employer, { title: `Hlídání ${tag}`, skills: 'psi' });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Jana ${tag}` });
  await restAs(worker, 'PATCH', `profiles?id=eq.${worker.id}`, { skills: 'IT' });
  await signInPage(page, worker);
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('article', { name: `Hlídání ${tag}` })).toBeVisible();
  await openFilters(page);
  await page.getByRole('button', { name: 'Matches my skills', exact: true }).click();
  await expect(page).toHaveURL(/myskills=1/);
  await expect(page.getByRole('article', { name: `IT podpora ${tag}` })).toBeVisible();
  await expect(page.getByRole('article', { name: `Hlídání ${tag}` })).toHaveCount(0);
  // Employers and signed-out visitors see neither chip.
  await page.goto('/');
  await page.evaluate(() => localStorage.removeItem('gv.session'));
  await page.goto(`/#/jobs?q=${tag}&myskills=1&fit=1`);
  await openFilters(page);
  await expect(page.getByRole('article', { name: `Hlídání ${tag}` })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Matches my skills' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Fits my week' })).toHaveCount(0);
  await expect(page.getByRole('link', { name: "Set when you're free" })).toHaveCount(0);
});

test('the privacy page says who sees when you are free', async ({ page }) => {
  await page.goto('/#/privacy');
  await expect(page.locator('#privacy-availability h2')).toHaveText("When you're free");
  await expect(page.locator('#privacy-availability')).toContainText('employers never see it, not even for jobs you applied to');
});

test('in Czech at 360 px nothing scrolls sideways, and axe finds nothing in Settings', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  await restAs(worker, 'PATCH', `private_details?user_id=eq.${worker.id}`, { availability: ['sat-am'] });
  await restAs(worker, 'PATCH', `profiles?id=eq.${worker.id}`, { skills: 'Hlídání psa' });
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/');
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await signInPage(page, worker);
  await page.goto('/#/settings');
  const grid = page.getByRole('region', { name: 'Kdy mám volno' });
  await expect(grid).toContainText('Vidíte to jen vy.');
  await expect(grid.getByRole('button', { name: 'sobota, Dopoledne 6–12' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('columnheader', { name: 'Odpoledne 12–17' })).toBeVisible();
  await expect(grid.getByRole('rowheader', { name: 'sobota' })).toBeVisible();
  expect(await splitHeaderWords(page)).toEqual([]);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
  await page.goto(`/#/jobs?q=${tag}`);
  await openFilters(page, 'Filtry');
  await expect(page.getByRole('button', { name: 'Když mám volno', exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Podle mých dovedností', exact: true })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
});
