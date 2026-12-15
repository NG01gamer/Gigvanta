// Listing quality on Post a job (core/listingQuality.js, the server's
// 20261229000000_listing_quality.sql): the description's live count and what
// to write about, the minimum wage beside hourly pay, the marks on a publish
// that falls short, a draft that saves anyway, and the server's refusal shown
// at its field. The server's rules are off for the e2e tests (fixtures.mjs);
// its refusal is played here.
import { test, expect, signUpApi, signInPage, serviceRest, GOOD_DESCRIPTION } from './fixtures.mjs';

async function postJobAs(page, tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/post-job');
  await expect(page.getByRole('heading', { level: 1, name: 'Post a job' })).toBeVisible();
  return employer;
}

async function fillRest(page) {
  await page.getByLabel('Category').selectOption({ label: 'Gardening' });
  await page.getByLabel('Location').selectOption({ label: 'Praha 7' });
  await page.getByRole('radio', { name: 'Flexible, no set times' }).check();
  await page.getByLabel('How long is the job?').selectOption({ label: 'A few hours' });
  await page.getByLabel('Schedule details').fill('Sobota dopoledne, asi 3 hodiny');
}

test('the description counts letters, digits and words as the server does, and says what to write about', async ({ page, tag }) => {
  await postJobAs(page, tag);
  const desc = page.getByLabel('Description');
  const count = page.locator('.desc-count');
  await expect(count).toHaveText('0 letters and digits, 0 words (at least 120 letters and digits and 20 words; spaces count, punctuation doesn\'t)');
  // The count is read with the field.
  const described = await desc.getAttribute('aria-describedby');
  expect(described.split(' ')).toContain(await count.getAttribute('id'));
  await desc.fill('Hrabání listí na zahradě.');
  await expect(count).toHaveText('24 letters and digits, 4 words (at least 120 letters and digits and 20 words; spaces count, punctuation doesn\'t)');
  await expect(count).not.toHaveClass(/is-enough/);
  await desc.fill(GOOD_DESCRIPTION);
  // Words of 2 letters or more (20261229000400_listing_support_checks.sql): "a" and the like don't count.
  await expect(count).toHaveText(/^174 letters and digits, 29 words/);
  await expect(count).toHaveClass(/is-enough/);
  await expect(page.getByText('The description is long enough.')).toBeAttached();
  // The count is the server's (private.listing_text_chars): 131 characters, but punctuation doesn't count.
  await desc.fill('Help us rake leaves, trim hedges, and sweep paths -- at our garden in Letna; no experience needed, '
    + 'tools provided... bring gloves!!');
  await expect(count).toHaveText(/^119 letters and digits, 21 words/);
  await expect(count).not.toHaveClass(/is-enough/);
  await desc.fill(GOOD_DESCRIPTION);
  await expect(page.getByText('What makes a good description')).toBeVisible();
  for (const tip of ['The tasks: what exactly needs doing.', 'The place: where the work is and how to get there.',
    'What to bring, and what you provide.']) {
    await expect(page.getByText(tip)).toBeVisible();
  }
});

test('the minimum wage shows beside hourly pay only', async ({ page, tag }) => {
  await postJobAs(page, tag);
  const hint = page.locator('.pay-hint');
  await expect(hint).toBeVisible();
  await expect(hint).toHaveText(/^The Czech minimum wage is \d+ Kč an hour/);
  await page.getByRole('radio', { name: 'Fixed' }).check();
  await expect(hint).toBeHidden();
  await page.getByRole('radio', { name: 'Hourly' }).check();
  await expect(hint).toBeVisible();
});

test('a short job is marked on publish, and saves as a draft', async ({ page, tag }) => {
  const employer = await postJobAs(page, tag);
  await page.getByLabel('Title', { exact: true }).fill('Pes');
  await page.getByLabel('Description').fill('Venčení psa.');
  await page.getByLabel('Pay per hour (Kč)').fill('100');
  await fillRest(page);
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page.getByText('Use at least 8 characters and 2 words that say what the work is', { exact: false })).toBeVisible();
  await expect(page.getByText("Write at least 120 letters and digits (spaces count, punctuation doesn't) and 20 words", { exact: false })).toBeVisible();
  await expect(page.getByText(/Hourly pay must be at least \d+ Kč/)).toBeVisible();
  await expect(page.getByLabel('Title', { exact: true })).toBeFocused();
  expect(await serviceRest('GET', `jobs?select=id&employer_id=eq.${employer.id}`)).toHaveLength(0);

  // Fixed as it is typed.
  await page.getByLabel('Title', { exact: true }).fill(`Venčení psa ${tag}`);
  await expect(page.getByText('Use at least 8 characters', { exact: false })).toHaveCount(0);

  await page.getByRole('button', { name: 'Save as draft' }).click();
  await expect(page.getByText('Draft saved. You can publish it from My jobs.')).toBeVisible();
  const [draft] = await serviceRest('GET', `jobs?select=status,description&employer_id=eq.${employer.id}`);
  expect(draft).toEqual({ status: 'draft', description: 'Venčení psa.' });
});

test('the server\'s refusal shows at its field', async ({ page, tag }) => {
  await postJobAs(page, tag);
  await page.getByLabel('Title', { exact: true }).fill(`Venčení psa ${tag}`);
  await page.getByLabel('Description').fill(GOOD_DESCRIPTION);
  await page.getByLabel('Pay per hour (Kč)').fill('200');
  await fillRest(page);
  await page.route('**/rest/v1/jobs', (route) => (route.request().method() === 'POST'
    ? route.fulfill({ status: 400, contentType: 'application/json',
                      body: JSON.stringify({ code: '23514', message: 'The description repeats itself or the title.',
                                             hint: 'job_description_repetitive' }) })
    : route.fallback()));
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page.getByText('The description repeats itself or the title. Describe the tasks, the place, who the job suits and what to bring.')).toBeVisible();
  await expect(page.getByLabel('Description')).toBeFocused();
  await expect(page).toHaveURL(/#\/post-job$/);
});
