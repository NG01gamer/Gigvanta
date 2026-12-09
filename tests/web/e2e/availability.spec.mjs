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
  await grid.getByRole('button', { name: 'Sat, Mornings 6–12' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Saved.' })).toBeVisible();
  await grid.getByRole('button', { name: 'Sat, Afternoons 12–17' }).click();
  await expect.poll(() => availabilityOf(worker)).toEqual(['sat-am', 'sat-pm']);
  await page.reload();
  await expect(grid.getByRole('button', { name: 'Sat, Mornings 6–12' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('button', { name: 'Sat, Afternoons 12–17' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('button', { name: 'Sat, Evenings 17–22' })).toHaveAttribute('aria-pressed', 'false');
  await expect(grid.getByRole('button', { name: 'Sun, Mornings 6–12' })).toHaveAttribute('aria-pressed', 'false');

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
  await expect(grid.getByRole('button', { name: 'so, Dopoledne 6–12' })).toHaveAttribute('aria-pressed', 'true');
  await expect(grid.getByRole('columnheader', { name: 'Odpoledne 12–17' })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
  await page.goto(`/#/jobs?q=${tag}`);
  await openFilters(page, 'Filtry');
  await expect(page.getByRole('button', { name: 'Když mám volno', exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Podle mých dovedností', exact: true })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
});
