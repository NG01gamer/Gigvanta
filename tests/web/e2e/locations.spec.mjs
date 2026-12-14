// Locations: Prague, outside Prague and Online, in Find work, on the job page
// and in the Post a job form.
import { test, expect, signUpApi, signInPage, newJobApi, serviceRest, axeCheck, GOOD_DESCRIPTION } from './fixtures.mjs';

const cards = (page, tag) => page.getByRole('article').filter({ hasText: tag });
const titles = (page, tag) => cards(page, tag).getByRole('heading').allInnerTexts();

async function openFilters(page) {
  const b = page.getByRole('button', { name: /^(Filters|Filtry)$/ });
  if ((await b.getAttribute('aria-expanded')) === 'false') await b.click();
}

async function seed(tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = (title, location, remote = false) => newJobApi(employer, {
    title: `${title} ${tag}`, category: 'Tutoring', location, remote, payment_type: 'hourly', payment: 200 });
  return {
    employer,
    prague: await job('Doučování Letná', 'Praha 7'),
    brno: await job('Doučování Brno', 'Brno'),
    plzen: await job('Doučování Plzeň', 'Plzeň', true),
    elsewhere: await job('Doučování Písek', 'Jinde v ČR'),
    // Sent without remote: the server ticks it.
    online: await job('Doučování přes video', 'Online'),
  };
}

test('find work: the location groups, the areas and their links', async ({ page, tag }) => {
  await seed(tag);
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(cards(page, tag)).toHaveCount(5);
  await openFilters(page);
  const loc = page.getByLabel('Location');

  // Three groups in order, each with its places.
  expect(await loc.locator('optgroup').evaluateAll((gs) => gs.map((g) => g.label))).toEqual(
    ['Prague', 'Outside Prague', 'Online']);
  expect(await loc.locator('optgroup').evaluateAll((gs) => gs.map((g) => [...g.children].map((o) => o.textContent))))
    .toEqual([
      ['All of Prague', ...Array.from({ length: 10 }, (_, i) => `Praha ${i + 1}`)],
      ['Anywhere outside Prague', 'Brno', 'Ostrava', 'Plzeň', 'Liberec', 'Olomouc', 'České Budějovice',
       'Hradec Králové', 'Ústí nad Labem', 'Pardubice', 'Zlín', 'Jihlava', 'Karlovy Vary', 'Kladno',
       'Elsewhere in Czechia'],
      ['Online']]);
  await expect(loc.locator('option').first()).toHaveText('Any location');

  await loc.selectOption({ label: 'All of Prague' });
  await expect.poll(() => titles(page, tag)).toEqual([`Doučování Letná ${tag}`]);
  expect(page.url()).toContain('loc=prague');
  await expect(page.locator('.results-summary')).toContainText('All of Prague');

  await loc.selectOption({ label: 'Anywhere outside Prague' });
  await expect(cards(page, tag)).toHaveCount(3);
  expect(page.url()).toContain('loc=outside');

  await loc.selectOption({ label: 'Plzeň' });
  await expect.poll(() => titles(page, tag)).toEqual([`Doučování Plzeň ${tag}`]);
  expect(page.url()).toContain('loc=plzen');

  await loc.selectOption({ label: 'Elsewhere in Czechia' });
  await expect.poll(() => titles(page, tag)).toEqual([`Doučování Písek ${tag}`]);
  expect(page.url()).toContain('loc=elsewhere');
  await expect(cards(page, tag).locator('.job-meta')).toHaveText(/^Elsewhere in Czechia · /);

  await loc.selectOption({ label: 'Online' });
  await expect.poll(() => titles(page, tag)).toEqual([`Doučování přes video ${tag}`]);
  expect(page.url()).toContain('loc=online');
  // An Online job reads just "Online", not "Online · Remote possible".
  await expect(cards(page, tag).locator('.job-meta')).toHaveText(/^Online · /);
  await expect(cards(page, tag).locator('.job-meta')).not.toContainText('Remote possible');

  // "Remote only" includes the Online job.
  await loc.selectOption({ label: 'Any location' });
  await page.getByRole('checkbox', { name: 'Remote only' }).check();
  await expect.poll(async () => (await titles(page, tag)).sort()).toEqual(
    [`Doučování Plzeň ${tag}`, `Doučování přes video ${tag}`].sort());
  await expect(cards(page, tag).filter({ hasText: 'Plzeň' }).locator('.job-meta')).toHaveText(/^Plzeň · Remote possible · /);
});

test('find work: older links with loc=1..10 still pick Praha N', async ({ page, tag }) => {
  await seed(tag);
  await page.goto(`/#/jobs?q=${tag}&loc=7`);
  await expect.poll(() => titles(page, tag)).toEqual([`Doučování Letná ${tag}`]);
  await openFilters(page);
  await expect(page.getByLabel('Location')).toHaveValue('Praha 7');
  await page.goto(`/#/jobs?q=${tag}&loc=brno`);
  await expect.poll(() => titles(page, tag)).toEqual([`Doučování Brno ${tag}`]);
  await expect(page.getByLabel('Location')).toHaveValue('Brno');
  // Something unknown is no filter at all.
  await page.goto(`/#/jobs?q=${tag}&loc=11`);
  await expect(cards(page, tag)).toHaveCount(5);
  await expect(page.getByLabel('Location')).toHaveValue('');
});

test('find work at 360 px: the longer location list fits', async ({ page, tag }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await seed(tag);
  await page.goto(`/#/jobs?q=${tag}&loc=outside`);
  await expect(cards(page, tag)).toHaveCount(3);
  await openFilters(page);
  const loc = page.getByLabel('Location');
  await expect(loc).toHaveValue('outside');
  await loc.selectOption({ label: 'Ústí nad Labem' });
  await expect(page.getByRole('heading', { name: 'No jobs match these filters' })).toBeVisible();
  const box = await loc.boundingBox();
  expect(box.x).toBeGreaterThanOrEqual(0);
  expect(box.x + box.width).toBeLessThanOrEqual(360);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  for (const t of await cards(page, tag).all()) {
    const b = await t.boundingBox();
    expect(b.x + b.width).toBeLessThanOrEqual(360);
  }
  await axeCheck(page);
});

test.describe('in Czech', () => {
  test.use({ locale: 'cs-CZ' });

  test('the groups and places read in Czech', async ({ page, tag }) => {
    await seed(tag);
    await page.goto(`/#/jobs?q=${tag}`);
    await expect(cards(page, tag)).toHaveCount(5);
    await openFilters(page);
    const loc = page.getByLabel('Místo');
    expect(await loc.locator('optgroup').evaluateAll((gs) => gs.map((g) => g.label))).toEqual(
      ['Praha', 'Mimo Prahu', 'Online']);
    await expect(loc.locator('option').first()).toHaveText('Kdekoli');
    await loc.selectOption({ label: 'Celá Praha' });
    await expect(cards(page, tag)).toHaveCount(1);
    await loc.selectOption({ label: 'Všude mimo Prahu' });
    await expect(cards(page, tag)).toHaveCount(3);
    await expect(cards(page, tag).filter({ hasText: 'Písek' }).locator('.job-meta')).toHaveText(/^Jinde v ČR · /);
  });
});

test('the job page shows the place, and an Online job is just Online', async ({ page, tag }) => {
  const { online, elsewhere, brno } = await seed(tag);
  expect(online.remote).toBe(true);
  await page.goto(`/#/job/${online.id}`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(`Doučování přes video ${tag}`);
  const main = page.locator('main');
  await expect(main.getByText('Online', { exact: true }).first()).toBeVisible();
  await expect(main.getByText(/Can be done remotely/)).toHaveCount(0);
  await page.goto(`/#/job/${elsewhere.id}`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(`Doučování Písek ${tag}`);
  await expect(main.getByText('Elsewhere in Czechia', { exact: true }).first()).toBeVisible();
  await page.goto(`/#/job/${brno.id}`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(`Doučování Brno ${tag}`);
  await expect(main.getByText('Brno', { exact: true }).first()).toBeVisible();
});

test('post a job: Online ticks and locks remote; another place gives the choice back', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Škola ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/post-job');
  await expect(page.getByRole('heading', { level: 1, name: 'Post a job' })).toBeVisible();
  const loc = page.getByLabel('Location');
  expect(await loc.locator('optgroup').evaluateAll((gs) => gs.map((g) => g.label))).toEqual(
    ['Prague', 'Outside Prague', 'Online']);
  const remote = page.getByRole('checkbox', { name: 'Can be done remotely' });
  const note = page.getByText('An online job is always done remotely.');
  await expect(remote).not.toBeChecked();
  await expect(remote).toBeEnabled();
  await expect(note).toBeHidden();

  await loc.selectOption({ label: 'Online' });
  await expect(remote).toBeChecked();
  await expect(remote).toBeDisabled();
  await expect(note).toBeVisible();
  await expect(remote).toHaveAccessibleDescription('An online job is always done remotely.');

  await loc.selectOption({ label: 'Brno' });
  await expect(remote).not.toBeChecked();
  await expect(remote).toBeEnabled();
  await expect(note).toBeHidden();

  // Ticked by hand, it stays ticked through Online and back.
  await remote.check();
  await loc.selectOption({ label: 'Online' });
  await loc.selectOption({ label: 'Elsewhere in Czechia' });
  await expect(remote).toBeChecked();
  await remote.uncheck();

  await loc.selectOption({ label: 'Online' });
  const title = `Doučování angličtiny ${tag}`;
  await page.getByLabel('Title', { exact: true }).fill(title);
  await page.getByLabel('Description').fill(`Hodina konverzace týdně přes video. ${GOOD_DESCRIPTION}`);
  await page.getByLabel('Category').selectOption({ label: 'Tutoring' });
  await page.getByLabel('Pay per hour (Kč)').fill('250');
  await page.getByRole('radio', { name: 'Flexible, no set times' }).check();
  await page.getByLabel('How long is the job?').selectOption({ label: 'Ongoing' });
  await page.getByLabel('Schedule details').fill('1 h týdně');
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page.getByText('Job published')).toBeVisible();
  const [job] = await serviceRest('GET', `jobs?select=id,location,remote&employer_id=eq.${employer.id}`);
  expect(job).toMatchObject({ location: 'Online', remote: true });

  // My jobs shows it; editing keeps the switch locked, and moving it to a city frees it.
  await page.goto('/#/my-jobs');
  await expect(page.getByRole('article').filter({ hasText: title }).getByText(/Online/)).toBeVisible();
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'Edit job' })).toBeVisible();
  await expect(loc).toHaveValue('Online');
  await expect(remote).toBeChecked();
  await expect(remote).toBeDisabled();
  await loc.selectOption({ label: 'Hradec Králové' });
  await expect(remote).toBeEnabled();
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByText('Changes saved')).toBeVisible();
  expect((await serviceRest('GET', `jobs?select=location,remote&id=eq.${job.id}`))[0])
    .toEqual({ location: 'Hradec Králové', remote: true });
});
