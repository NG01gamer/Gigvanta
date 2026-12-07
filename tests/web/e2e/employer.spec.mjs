// Screens for employers: Post a job (new and edit) and My jobs.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, stubThirdParties }
  from './fixtures.mjs';

const nav = (page) => page.getByRole('navigation', { name: 'Main' }).filter({ visible: true });

/** Find work signed out, searched for `q`, in a context of its own. */
async function publicSearch(browser, q) {
  const ctx = await browser.newContext({ viewport: { width: 360, height: 740 } });
  await stubThirdParties(ctx);
  const p = await ctx.newPage();
  await p.goto(`/#/jobs?q=${encodeURIComponent(q)}`);
  await expect(p.getByRole('heading', { level: 1 })).toBeVisible();
  return { p, close: () => ctx.close() };
}

test('post a draft, publish, edit and close a job', async ({ page, browser, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Kavárna ${tag}` });
  await signInPage(page, employer);
  await nav(page).getByRole('link', { name: 'Post a job' }).click();
  await expect(page).toHaveURL(/#\/post-job$/);
  await expect(page.getByRole('heading', { level: 1, name: 'Post a job' })).toBeFocused();
  await expect(page.getByText('Workers see the title, pay and district first, so make those specific. You can save a draft and publish it later.')).toBeVisible();

  // 1. Nothing filled in: every required field says what it needs, and focus goes to Title.
  await page.getByRole('button', { name: 'Publish job' }).click();
  for (const msg of ['Enter a title.', 'Describe the job.', 'Choose a category.', 'Choose a location.',
    'Enter a payment greater than zero.', 'Choose how long the job takes.',
    'Enter the schedule, e.g. 2 h / week, Saturday morning.']) {
    await expect(page.getByText(msg, { exact: true })).toBeVisible();
  }
  await expect(page.getByLabel('Title', { exact: true })).toBeFocused();

  // 2. Filled in and saved as a draft: private until published.
  const title = `Hlídání psa ${tag}`;
  await page.getByLabel('Title', { exact: true }).fill(title);
  await expect(page.getByText('Enter a title.', { exact: true })).toHaveCount(0);
  await page.getByLabel('Description').fill('Dvakrát týdně procházka se psem v Letenských sadech.');
  await page.getByLabel('Category').selectOption({ label: 'Pet sitting' });
  await page.getByLabel('Location').selectOption({ label: 'Praha 7' });
  await page.getByLabel('Skills (optional, comma-separated)').fill('psi, trpělivost');
  await expect(page.getByRole('radio', { name: 'Hourly' })).toBeChecked();
  await page.getByLabel('Pay per hour (Kč)').fill('180');
  await page.getByLabel('How long is the job?').selectOption({ label: 'A few hours' });
  await page.getByLabel('Schedule details').fill('Út a čt odpoledne');
  await page.getByLabel('Minimum age').selectOption({ label: '15+ (anyone)' });
  await page.getByRole('button', { name: 'Save as draft' }).click();
  await expect(page.getByText('Draft saved. You can publish it from My jobs.')).toBeVisible();
  await expect(page).not.toHaveURL(/#\/post-job$/);
  const [job] = await serviceRest('GET', `jobs?select=*&employer_id=eq.${employer.id}`);
  expect(job).toMatchObject({ title, status: 'draft', category: 'Pet sitting', location: 'Praha 7', payment: 180,
                              payment_type: 'hourly', duration_kind: 'hours', experience_level: 'none',
                              duration: 'Út a čt odpoledne', skills: 'psi, trpělivost', min_age: 15, remote: false });
  let pub = await publicSearch(browser, tag);
  await expect(pub.p.getByRole('heading', { name: title })).toHaveCount(0);
  await pub.close();

  // 3. Published from the edit screen.
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'Edit job' })).toBeVisible();
  await expect(page.getByText('This draft stays private until you publish it.', { exact: false })).toBeVisible();
  await expect(page.getByLabel('Title', { exact: true })).toHaveValue(title);
  await expect(page.getByLabel('Pay per hour (Kč)')).toHaveValue('180');
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page.getByText('Job published')).toBeVisible();
  expect((await serviceRest('GET', `jobs?select=status&id=eq.${job.id}`))[0].status).toBe('open');
  pub = await publicSearch(browser, tag);
  await expect(pub.p.getByRole('heading', { name: title })).toBeVisible();
  await pub.close();

  // 4. With someone accepted the pay can only go up: lowering it is refused, and the pay stays.
  const adult = await signUpApi({ role: 'worker', age: 20, name: `Adam ${tag}` });
  const a1 = await applyApi(adult, job);
  await setStatusApi(employer, a1.id, 'accepted');
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByText('Changes show up in Find work as soon as you save them.')).toBeVisible();
  await expect(page.getByText('You\'ve accepted someone for this job, so the pay they agreed to can only go up. They\'ll be told about a raise.')).toBeVisible();
  await expect(page.getByRole('radio', { name: 'Fixed' })).toBeDisabled();
  await page.getByLabel('Pay per hour (Kč)').fill('150');
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByRole('alert').filter({ hasText: 'You\'ve accepted someone for this job, so its pay can\'t go down or change between hourly and fixed. You can still raise it.' })).toBeVisible();
  await expect(page.getByLabel('Pay per hour (Kč)')).toHaveValue('150');
  expect((await serviceRest('GET', `jobs?select=payment&id=eq.${job.id}`))[0].payment).toBe(180);

  // 5. A higher minimum age: the red note warns before saving, and the save says what it closed.
  const teen = await signUpApi({ role: 'worker', age: 16, name: `Tereza ${tag}` });
  const a2 = await applyApi(teen, job);
  await page.reload();
  const note = page.locator('.age-note');
  await expect(note).toBeHidden();
  await page.getByLabel('Minimum age').selectOption({ label: '18+ (alcohol, late evenings)' });
  await expect(note).toBeVisible();
  await expect(note).toHaveText('2 people have applied. Anyone younger than 18 loses their application or place when you save, and is told why.');
  await page.getByLabel('Minimum age').selectOption({ label: '16+' });
  await expect(note).toHaveText('2 people have applied. Anyone younger than 16 loses their application or place when you save, and is told why.');
  await page.getByLabel('Minimum age').selectOption({ label: '18+ (alcohol, late evenings)' });
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByText('Changes saved. 1 application was closed because of the new minimum age.')).toBeVisible();
  expect((await serviceRest('GET', `applications?select=status&id=eq.${a2.id}`))[0].status).toBe('rejected');
  expect((await serviceRest('GET', `applications?select=status&id=eq.${a1.id}`))[0].status).toBe('accepted');
  expect((await serviceRest('GET', `jobs?select=min_age&id=eq.${job.id}`))[0].min_age).toBe(18);
});

test('another employer\'s job can\'t be edited, and a worker is told the page is for employers', async ({ page, tag }) => {
  const owner = await signUpApi({ role: 'employer', age: null });
  const job = await newJobApi(owner, { title: `Cizí ${tag}` });
  await signInPage(page, await signUpApi({ role: 'employer', age: null }));
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'This job can\'t be edited' })).toBeVisible();
  await expect(page.getByLabel('Title', { exact: true })).toHaveCount(0);

  await signInPage(page, await signUpApi({ role: 'worker', age: 18 }));
  await page.goto('/#/post-job');
  await expect(page.getByRole('heading', { level: 1, name: 'This page is for employers' })).toBeVisible();
});

test('a job like one hidden after reports is refused with the reason, and the text stays', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null });
  await signInPage(page, employer);
  await page.goto('/#/post-job');
  await page.getByLabel('Title', { exact: true }).fill(`Barman ${tag}`);
  await page.getByLabel('Description').fill('Večerní směna');
  await page.getByLabel('Category').selectOption({ label: 'Event assistance' });
  await page.getByLabel('Location').selectOption({ label: 'Praha 1' });
  await page.getByRole('radio', { name: 'Fixed' }).check();
  await page.getByLabel('Pay for the whole job (Kč)').fill('1 500');
  await expect(page.getByText('Enter a payment greater than zero.', { exact: true })).toHaveCount(0);
  await page.getByLabel('How long is the job?').selectOption({ label: 'One day' });
  await page.getByLabel('Schedule details').fill('Sobota večer');
  await page.route('**/rest/v1/jobs', (route) => (route.request().method() === 'POST'
    ? route.fulfill({ status: 403, contentType: 'application/json',
                      body: JSON.stringify({ code: '42501', message: 'refused', hint: 'repost' }) })
    : route.fallback()));
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page.getByRole('alert').filter({ hasText: 'A job with this title or description was hidden after reports, so it can\'t be posted again until a moderator has reviewed it.' })).toBeVisible();
  await expect(page).toHaveURL(/#\/post-job$/);
  await expect(page.getByLabel('Title', { exact: true })).toHaveValue(`Barman ${tag}`);
  await expect(page.getByLabel('Pay for the whole job (Kč)')).toHaveValue('1 500');
});
