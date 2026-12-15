// Signed out: Find work, the job page and a public profile.
import { test, expect, signUpApi, signInPage, newJobApi, dbScalar } from './fixtures.mjs';

const NNBSP = ' ';
const cards = (page, tag) => page.getByRole('article').filter({ hasText: tag });
const cardTitles = (page, tag) => cards(page, tag).getByRole('heading').allInnerTexts();

/** Lists that show the newest few of all open jobs on the shared stack lose this test's jobs
 *  when tests running at the same time post jobs after them: the page sees only this test's. */
async function onlyOwnJobs(page, tag) {
  await page.route(/\/rest\/v1\/public_jobs\?/, async (route) => {
    const res = await route.fetch();
    const rows = await res.json();
    await route.fulfill({ response: res, json: Array.isArray(rows) ? rows.filter((j) => j.title.includes(tag)) : rows });
  });
}

async function openFilters(page) {
  const b = page.getByRole('button', { name: 'Filters' });
  if ((await b.getAttribute('aria-expanded')) === 'false') await b.click();
}

async function seed(tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const dog = await newJobApi(employer, { title: `Hlídání psa ${tag}`, category: 'Pet sitting', location: 'Praha 7',
                                          payment_type: 'hourly', payment: 180, remote: false });
  const maths = await newJobApi(employer, { title: `Doučování matiky ${tag}`, category: 'Tutoring', location: 'Praha 2',
                                            payment_type: 'hourly', payment: 300, remote: true });
  const garden = await newJobApi(employer, { title: `Úklid zahrady ${tag}`, category: 'Gardening', location: 'Praha 10',
                                             payment_type: 'fixed', payment: 1200, remote: false });
  return { employer, dog, maths, garden };
}

test('find work filters, sorts and keeps filters in the link', async ({ page, tag }) => {
  await seed(tag);
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1, name: 'Find work' })).toBeVisible();
  const search = page.getByRole('searchbox', { name: 'Search jobs' });

  await search.fill(`hlidani ${tag}`);
  await expect(cards(page, tag)).toHaveCount(1);
  await expect(cards(page, tag).getByRole('heading')).toHaveText(`Hlídání psa ${tag}`);

  await search.fill(tag);
  await expect(cards(page, tag)).toHaveCount(3);
  await openFilters(page);
  await page.getByRole('checkbox', { name: 'Remote only' }).check();
  await expect(cards(page, tag)).toHaveCount(1);
  await expect(cards(page, tag).getByRole('heading')).toHaveText(`Doučování matiky ${tag}`);
  expect(page.url()).toContain('remote=1');
  expect(page.url()).toContain(`q=${tag}`);

  await page.reload();
  await expect(cards(page, tag)).toHaveCount(1);
  await expect(page.getByRole('searchbox', { name: 'Search jobs' })).toHaveValue(tag);
  await openFilters(page);
  await expect(page.getByRole('checkbox', { name: 'Remote only' })).toBeChecked();

  await page.getByRole('checkbox', { name: 'Remote only' }).uncheck();
  await expect(cards(page, tag)).toHaveCount(3);
  await page.getByLabel('Sort').selectOption({ label: 'Highest pay' });
  await expect.poll(() => cardTitles(page, tag)).toEqual([
    `Doučování matiky ${tag}`, `Hlídání psa ${tag}`, `Úklid zahrady ${tag}`]);
  await expect(page.getByText('Hourly rates first, then fixed prices')).toBeVisible();
  for (const card of await cards(page, tag).all()) {
    await expect(card.getByText('Not verified yet', { exact: true })).toBeVisible();
    await expect(card.getByText(/Posted just now/)).toBeVisible();
  }
  // The badge adds no Tab stop of its own; its explanation goes with the job link.
  const first = cards(page, tag).first();
  await expect(first.locator('.badge-unverified')).not.toHaveAttribute('tabindex', /.*/);
  expect(await first.locator('[tabindex="0"]').count()).toBe(0);
  await expect(first.locator('.job-link')).toHaveAccessibleDescription("Not verified yet. Gigvanta hasn't checked who this employer is yet.");
});

test('find work: category, place, pay, one-off and nothing found', async ({ page, tag }) => {
  await seed(tag);
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(cards(page, tag)).toHaveCount(3);
  await openFilters(page);
  await page.getByRole('button', { name: 'Gardening' }).click();
  await expect(cards(page, tag)).toHaveCount(1);
  expect(page.url()).toContain('cat=gardening');
  await page.getByRole('button', { name: 'All categories' }).click();
  await page.getByLabel('Location').selectOption('Praha 7');
  await expect(cards(page, tag)).toHaveCount(1);
  await page.getByLabel('Location').selectOption({ label: 'Any location' });
  await page.getByLabel('Pay', { exact: true }).selectOption({ label: 'Hourly rate' });
  await expect(cards(page, tag)).toHaveCount(2);
  await page.getByLabel('Minimum hourly rate').fill('200');
  await expect(cards(page, tag)).toHaveCount(1);
  await expect(page.getByText(`Hourly rate from 200${NNBSP}Kč/h`).first()).toBeVisible();
  await page.getByLabel('Experience').selectOption({ label: 'Experienced' });
  await expect(page.getByRole('heading', { name: 'No jobs match these filters' })).toBeVisible();
  await page.getByRole('button', { name: 'Reset filters' }).first().click();
  await expect(page.getByRole('searchbox', { name: 'Search jobs' })).toHaveValue('');
  expect(new URL(page.url()).hash).toBe('#/jobs');
});

test('find work with no open jobs at all says so, and offers Reset only with a filter', async ({ page }) => {
  await page.route('**/rest/v1/public_jobs?*', (route) => (route.request().method() === 'GET'
    ? route.fulfill({ status: 200, contentType: 'application/json', body: '[]' })
    : route.fallback()));
  const results = page.locator('.job-list');

  await page.goto('/#/jobs');
  await expect(results.getByRole('heading', { name: 'No open jobs right now' })).toBeVisible();
  await expect(results.getByText('No jobs match these filters')).toHaveCount(0);
  await expect(results.getByRole('button', { name: 'Reset filters' })).toHaveCount(0);

  await page.goto('/#/jobs?remote=1');
  await expect(results.getByRole('heading', { name: 'No jobs match these filters' })).toBeVisible();
  await results.getByRole('button', { name: 'Reset filters' }).click();
  await expect(results.getByRole('heading', { name: 'No open jobs right now' })).toBeVisible();
  await expect(results.getByRole('button', { name: 'Reset filters' })).toHaveCount(0);
  expect(new URL(page.url()).hash).toBe('#/jobs');
});

test.describe('czech: no open jobs', () => {
  test.use({ locale: 'cs-CZ' });
  test('find work with no open jobs at all says so in Czech', async ({ page }) => {
    await page.route('**/rest/v1/public_jobs?*', (route) => (route.request().method() === 'GET'
      ? route.fulfill({ status: 200, contentType: 'application/json', body: '[]' })
      : route.fallback()));
    const results = page.locator('.job-list');
    await page.goto('/#/jobs');
    await expect(results.getByRole('heading', { name: 'Teď nejsou vypsané žádné práce' })).toBeVisible();
    await expect(results.getByRole('button', { name: 'Zrušit filtry' })).toHaveCount(0);
    await page.goto('/#/jobs?remote=1');
    await expect(results.getByRole('heading', { name: 'Těmto filtrům nic neodpovídá' })).toBeVisible();
    await expect(results.getByRole('button', { name: 'Zrušit filtry' })).toBeVisible();
  });
});

test('signed out, my age is remembered and hides older jobs', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null });
  await newJobApi(employer, { title: `Bar ${tag}`, min_age: 18, category: 'Event assistance' });
  await newJobApi(employer, { title: `Kino ${tag}`, min_age: 15, category: 'Event assistance' });
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(cards(page, tag)).toHaveCount(2);
  await expect(cards(page, tag).filter({ hasText: `Bar ${tag}` }).getByText('Age 18+')).toBeVisible();
  await openFilters(page);
  await page.getByLabel('My age').selectOption('16');
  await expect(cards(page, tag)).toHaveCount(1);
  await page.goto(`/#/jobs?q=${tag}`);
  await page.reload();
  await expect(cards(page, tag)).toHaveCount(1);
  await expect(page.getByText('Suitable for age 16').first()).toBeVisible();
});

test('find work shows 20 at a time', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null });
  // A new employer may post 10 jobs an hour (20261229000600_review_followups.sql,
  // rate limit `job`): the limit is cleared before each of these 23.
  for (let i = 0; i < 23; i += 1) {
    dbScalar(`delete from private.rate_events where user_id = '${employer.id}' and kind = 'job'`);
    await newJobApi(employer, { title: `Leták ${i} ${tag}` });
  }
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(cards(page, tag)).toHaveCount(20);
  await expect(page.getByText('Showing 20 of 23 jobs')).toBeVisible();
  await page.getByRole('button', { name: 'Show more jobs' }).click();
  await expect(cards(page, tag)).toHaveCount(23);
  await expect(page.getByRole('button', { name: 'Show more jobs' })).toHaveCount(0);
});

test('job detail shows facts, share and similar jobs', async ({ page, tag }) => {
  const { dog, employer } = await seed(tag);
  await newJobApi(employer, { title: `Venčení feny ${tag}`, category: 'Pet sitting', location: 'Praha 3' });
  // Similar jobs are the newest few of the same kind among all open jobs.
  await onlyOwnJobs(page, tag);
  await page.goto(`/#/jobs?q=${tag}`);
  await cards(page, tag).getByRole('link', { name: `Hlídání psa ${tag}`, exact: true }).click();
  await expect(page).toHaveURL(new RegExp(`#/job/${dog.id}$`));
  const h1 = page.getByRole('heading', { level: 1 });
  await expect(h1).toHaveText(`Hlídání psa ${tag}`);
  await expect(h1).toBeFocused();
  await expect(page).toHaveTitle(`Hlídání psa ${tag} · Gigvanta`);
  const main = page.locator('main');
  await expect(main.getByText(`180${NNBSP}Kč/h`).first()).toBeVisible();
  await expect(main.getByText('Praha 7').first()).toBeVisible();
  await expect(page.getByRole('link', { name: `Apply for Hlídání psa ${tag}` })).toHaveCount(2);
  await expect(page.getByRole('button', { name: 'Copy link' })).toBeVisible();
  const wa = page.getByRole('link', { name: 'Share on WhatsApp' });
  await expect(wa).toHaveAttribute('href', /^https:\/\/wa\.me\/\?text=/);
  expect(decodeURIComponent(await wa.getAttribute('href'))).toContain(`#job-${dog.id}`);
  const employerCard = page.getByRole('complementary');
  await expect(employerCard.getByText('Not verified yet')).toBeVisible();
  await expect(employerCard.getByText("Gigvanta hasn't checked who this employer is yet.")).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Similar jobs' })).toBeVisible();
  await expect(cards(page, tag).filter({ hasText: `Venčení feny ${tag}` })).toHaveCount(1);
  await expect(page.getByRole('link', { name: `Rodina ${tag}` }).first()).toHaveAttribute('href', `#/profile/${employer.id}`);
});

test('copy link copies the old share form @desktop', async ({ page, context, tag, baseURL }, testInfo) => {
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  const { dog } = await seed(tag);
  await page.goto(`/#/job/${dog.id}`);
  await page.getByRole('button', { name: 'Copy link' }).click();
  await expect(page.getByText('Link copied. Paste it anywhere to share this job.')).toBeVisible();
  const text = await page.evaluate(() => navigator.clipboard.readText());
  expect(text).toBe(`${baseURL}#job-${dog.id}`);
  // The app is for Windows and macOS; the desktop project's browser says it is Windows.
  if (testInfo.project.name === 'desktop') {
    await expect(page.getByRole('link', { name: 'Open in Gigvanta' })).toHaveAttribute('href', `gigvanta://job/${dog.id}`);
  }
});

test('a missing job says so and offers jobs', async ({ page }) => {
  await page.goto('/#/job/3f2504e0-4f89-11d3-9a0c-0305e82c3301');
  await expect(page.getByRole('heading', { level: 1, name: "This job isn't available" })).toBeVisible();
  await expect(page.getByText('It may have been filled, removed, or made private.')).toBeVisible();
  await expect(page.getByRole('link', { name: 'Browse jobs' })).toHaveAttribute('href', '#/jobs');
});

test('an employer profile shows their open jobs', async ({ page, tag }) => {
  const { employer } = await seed(tag);
  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Rodina ${tag}` })).toBeVisible();
  await expect(page).toHaveTitle(`Rodina ${tag} · Gigvanta`);
  await expect(page.getByText(/^Member since /)).toBeVisible();
  await expect(page.locator('main header').getByText('Not verified yet')).toBeVisible();
  await expect(cards(page, tag)).toHaveCount(3);
});

test('a missing profile says so', async ({ page }) => {
  await page.goto('/#/profile/3f2504e0-4f89-11d3-9a0c-0305e82c3301');
  await expect(page.getByRole('heading', { level: 1, name: "This profile isn't available" })).toBeVisible();
  await expect(page.locator('main').getByRole('link', { name: 'Find work' })).toHaveAttribute('href', '#/jobs');
});

test('front page search and newest jobs @desktop', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  // Enough jobs for a full row of 6 even on a fresh stack.
  for (let i = 0; i < 4; i += 1) await newJobApi(employer, { title: `Leták ${i} ${tag}` });
  await newJobApi(employer, { title: `Úklid zahrady ${tag}`, category: 'Gardening' });
  await newJobApi(employer, { title: `Hlídání psa ${tag}`, category: 'Pet sitting' });
  // The front page shows the newest 6 open jobs.
  await onlyOwnJobs(page, tag);
  await page.goto('/');
  for (const id of ['hero', 'live', 'young', 'employers', 'parents', 'what', 'faq', 'download']) {
    await expect(page.locator(`main #${id}`)).toHaveCount(1);
  }
  const ids = await page.locator('main section[id]').evaluateAll((s) => s.map((x) => x.id));
  expect(ids.slice(0, 8)).toEqual(['hero', 'live', 'young', 'employers', 'parents', 'what', 'faq', 'download']);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(/Start small\.\s*Go further\./);

  const live = page.locator('#live');
  await expect(live.getByRole('article')).toHaveCount(6);
  const titles = await live.getByRole('article').getByRole('heading').allInnerTexts();
  const dog = titles.indexOf(`Hlídání psa ${tag}`);
  const garden = titles.indexOf(`Úklid zahrady ${tag}`);
  expect(dog).toBeGreaterThanOrEqual(0);
  expect(garden).toBeGreaterThan(dog);
  await expect(live.getByRole('link', { name: 'See all jobs' })).toHaveAttribute('href', '#/jobs');

  // Employers post on the website: the hero and the employer section lead there.
  await expect(page.locator('#hero').getByRole('link', { name: 'Post a job' })).toHaveAttribute('href', '#/post-job');
  await expect(page.locator('#employers').getByRole('link', { name: 'Post a job' })).toHaveAttribute('href', '#/post-job');
  await expect(page.getByText('To post a job, use the Gigvanta app for now.')).toHaveCount(0);

  const text = (await page.locator('body').innerText()).replaceAll('Not verified yet', '');
  expect(text).not.toMatch(/not verified|MicroWork|build it yourself/i);

  const search = page.locator('#hero').getByRole('searchbox', { name: 'Search jobs' });
  await search.fill(`zahrad ${tag}`);
  await search.press('Enter');
  await expect(page).toHaveURL(new RegExp(`#/jobs\\?q=zahrad\\+${tag}$`));
  await expect(cards(page, tag)).toHaveCount(1);
  await expect(cards(page, tag).getByRole('heading')).toHaveText(`Úklid zahrady ${tag}`);

  await page.goto('/#faq');
  await expect(page).toHaveURL(/#\/$/);
  await expect(page.locator('#faq')).toBeInViewport();
});

test('front page hero shows the app beside the text on wide screens only @desktop', async ({ page }) => {
  await page.goto('/');
  const hero = page.locator('#hero');
  const shot = hero.locator('img');
  await expect(shot).toHaveCount(1);
  await expect(shot).toHaveAttribute('loading', 'lazy');
  await expect(shot).toHaveAttribute('width', '1600');
  await expect(shot).toHaveAttribute('height', '1000');
  await expect(shot).toHaveAttribute('alt', /^Find work in the Gigvanta app/);
  const width = page.viewportSize().width;
  const noSideways = await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
  expect(noSideways).toBe(true);
  if (width < 1024) {
    await expect(shot).toBeHidden();
    return;
  }
  await expect(shot).toBeVisible();
  await expect.poll(() => shot.evaluate((img) => img.complete && img.naturalWidth)).toBe(1600);
  const box = await shot.boundingBox();
  const h1 = await hero.getByRole('heading', { level: 1 }).boundingBox();
  expect(box.x).toBeGreaterThan(width / 2 - 40);
  expect(box.x + box.width).toBeLessThanOrEqual(width);
  expect(box.x).toBeGreaterThan(h1.x + h1.width);
  expect(Math.round(box.width / box.height * 10)).toBe(16);
  // The screenshot follows the theme, also the site's own choice.
  const current = () => shot.evaluate((img) => img.currentSrc.split('/').pop());
  await page.evaluate(() => { document.documentElement.dataset.theme = 'light'; });
  await expect.poll(current).toBe('lightfind.webp');
  await page.evaluate(() => { document.documentElement.dataset.theme = 'dark'; });
  await expect.poll(current).toBe('find.webp');
});

test.describe('czech: front page screenshot', () => {
  test.use({ locale: 'cs-CZ' });
  test('the hero screenshot has a Czech description', async ({ page }) => {
    await page.goto('/');
    await expect(page.locator('#hero img')).toHaveAttribute('alt', /^Hledání práce v aplikaci Gigvanta/);
  });
});

test('front page: how it works scrolls and the FAQ answers browser use', async ({ page }) => {
  await page.goto('/');
  await page.locator('#hero').getByRole('link', { name: 'How it works' }).click();
  await expect(page.locator('#what')).toBeInViewport();
  expect(new URL(page.url()).hash).not.toContain('what');
  const q = page.locator('#faq summary', { hasText: 'Can I use Gigvanta in a browser?' });
  await q.click();
  await expect(page.locator('#faq details[open]').getByText(/desktop app is optional/)).toBeVisible();
  await expect(page.locator('#faq summary', { hasText: 'How do I know who an employer is?' })).toHaveCount(1);
});

test('job cards have touch targets of at least 44 px', async ({ page, tag }) => {
  const { dog } = await seed(tag);
  await page.goto(`/#/jobs?q=${encodeURIComponent(`hlidani ${tag}`)}`);
  const card = cards(page, tag).first();
  await expect(card).toBeVisible();
  // The title link covers the whole card, so a tap anywhere on it opens the job.
  const box = await card.locator('.job-excerpt').boundingBox();
  const hit = await page.evaluate(([x, y]) => {
    const a = document.elementFromPoint(x, y).closest('a');
    return a && a.getAttribute('href');
  }, [box.x + box.width / 2, box.y + box.height / 2]);
  expect(hit).toBe(`#/job/${dog.id}`);
  // Everything a person can tap on the card is at least 44 px tall.
  const small = await card.evaluate((c) => [...c.querySelectorAll('a, button')]
    .filter((x) => !x.classList.contains('job-link'))
    .map((x) => [x.textContent.trim(), Math.round(x.getBoundingClientRect().height)])
    .filter(([, h]) => h < 44));
  expect(small).toEqual([]);
  // The employer link still wins over the card's own link.
  await card.getByRole('link', { name: `Rodina ${tag}` }).click();
  await expect(page).toHaveURL(/#\/profile\//);

  // Signed in, the Save star and the Apply button are big enough and open no job page.
  await signInPage(page, await signUpApi({ role: 'worker', age: 17 }));
  await page.goto(`/#/jobs?q=${encodeURIComponent(`hlidani ${tag}`)}`);
  await expect(card.getByRole('button', { name: /Save/ })).toBeVisible();
  expect(await card.evaluate((c) => [...c.querySelectorAll('a, button')]
    .filter((x) => !x.classList.contains('job-link'))
    .map((x) => [x.textContent.trim(), Math.round(x.getBoundingClientRect().height)])
    .filter(([, h]) => h < 44))).toEqual([]);
  await card.getByRole('button', { name: `Apply for Hlídání psa ${tag}` }).click();
  await expect(page.getByRole('dialog')).toBeVisible();
  await expect(page).toHaveURL(/#\/jobs/);
});
