// Screens for employers: Post a job (new and edit) and My jobs.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, stubThirdParties,
  stackEnv, restAs, confirmApi } from './fixtures.mjs';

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
  await expect(page.getByText('Workers see the title, pay and place first, so make those specific. You can save a draft and publish it later.')).toBeVisible();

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
  await page.getByRole('radio', { name: 'Flexible, no set times' }).check();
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
  await expect(nav(page).getByRole('link', { name: 'My jobs' })).toHaveAttribute('aria-current', 'page');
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

test('Enter in a one-line field saves like the main button; in the description it starts a new line', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Kavárna ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/post-job');
  await expect(page.getByRole('heading', { level: 1, name: 'Post a job' })).toBeVisible();

  // Nothing filled in: Enter runs the same checks as Publish job.
  await page.getByLabel('Schedule details').press('Enter');
  await expect(page.getByText('Enter a title.', { exact: true })).toBeVisible();
  await expect(page.getByText('Describe the job.', { exact: true })).toBeVisible();
  await expect(page.getByLabel('Title', { exact: true })).toBeFocused();

  const title = `Venčení psa ${tag}`;
  await page.getByLabel('Title', { exact: true }).fill(title);
  const desc = page.getByLabel('Description');
  await desc.fill('První řádek');
  await desc.press('Enter');
  await desc.pressSequentially('druhý řádek');
  await expect(desc).toHaveValue('První řádek\ndruhý řádek');
  await expect(page).toHaveURL(/#\/post-job$/);
  expect(await serviceRest('GET', `jobs?select=id&employer_id=eq.${employer.id}`)).toHaveLength(0);

  await page.getByLabel('Category').selectOption({ label: 'Pet sitting' });
  await page.getByLabel('Location').selectOption({ label: 'Praha 7' });
  await page.getByLabel('Pay per hour (Kč)').fill('180');
  await page.getByRole('radio', { name: 'Flexible, no set times' }).check();
  await page.getByLabel('How long is the job?').selectOption({ label: 'A few hours' });
  await page.getByLabel('Schedule details').fill('Sobota dopoledne');
  await page.getByLabel('Schedule details').press('Enter');
  await expect(page.getByText('Job published')).toBeVisible();
  await expect(page).not.toHaveURL(/#\/post-job$/);
  const jobs = await serviceRest('GET', `jobs?select=*&employer_id=eq.${employer.id}`);
  expect(jobs).toHaveLength(1);
  expect(jobs[0]).toMatchObject({ title, status: 'open', description: 'První řádek\ndruhý řádek' });

  // Edit job: Enter saves the changes.
  await page.goto(`/#/post-job/${jobs[0].id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'Edit job' })).toBeVisible();
  await page.getByLabel('Pay per hour (Kč)').fill('200');
  await page.getByLabel('Pay per hour (Kč)').press('Enter');
  await expect(page.getByText('Changes saved', { exact: false })).toBeVisible();
  expect((await serviceRest('GET', `jobs?select=payment&id=eq.${jobs[0].id}`))[0].payment).toBe(200);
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

test('editing a 17+ or 21+ job shows its own minimum age and other changes keep it', async ({ page, tag }) => {
  const e = await signUpApi({ role: 'employer', age: null });
  await signInPage(page, e);
  for (const age of [17, 21]) {
    const job = await newJobApi(e, { title: `Bar ${age} ${tag}`, min_age: age });
    await page.goto(`/#/post-job/${job.id}`);
    await expect(page.getByLabel('Minimum age')).toHaveValue(String(age));
    await page.getByLabel('Title', { exact: true }).fill(`Bar ${age} renamed ${tag}`);
    const req = page.waitForRequest((r) => r.method() === 'PATCH' && r.url().includes('/jobs'));
    await page.getByRole('button', { name: 'Save changes' }).click();
    expect(JSON.parse((await req).postData())).not.toHaveProperty('min_age');
    await expect.poll(async () => (await restAs(e, 'GET', `jobs?id=eq.${job.id}&select=min_age,title`))[0])
      .toEqual({ min_age: age, title: `Bar ${age} renamed ${tag}` });
  }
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
  await page.getByRole('radio', { name: 'Flexible, no set times' }).check();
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

/** A report of a job by `user`, as the Report dialog sends it. */
async function reportJobApi(user, job) {
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/rest/v1/reports`, {
    method: 'POST',
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${user.token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ target_kind: 'job', target_id: job.id, reason: 'Unsafe or unsuitable for young people' }),
  });
  expect(r.status).toBe(201);
}

test('my jobs groups, close, reopen and delete', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const walk = await newJobApi(employer, { title: `Venčení ${tag}` });
  await newJobApi(employer, { title: `Koncept ${tag}`, status: 'draft' });
  const closed = await newJobApi(employer, { title: `Uzavřená ${tag}` });
  await serviceRest('PATCH', `jobs?id=eq.${closed.id}`, { status: 'closed' });
  const spare = await newJobApi(employer, { title: `Navíc ${tag}` });
  const done = await newJobApi(employer, { title: `Hotovo ${tag}`, payment_type: 'fixed', payment: 500 });
  const hidden = await newJobApi(employer, { title: `Skrytá ${tag}` });
  const w1 = await signUpApi({ role: 'worker', age: 17 });
  const w2 = await signUpApi({ role: 'worker', age: 19 });
  await applyApi(w1, walk);
  await setStatusApi(employer, (await applyApi(w2, walk)).id, 'accepted');
  const doneApp = await applyApi(w1, done);
  for (let i = 0; i < 3; i++) await reportJobApi(await signUpApi({ role: 'worker', age: 20 }), hidden);

  await signInPage(page, employer);
  await nav(page).getByRole('link', { name: 'My jobs' }).click();
  await expect(page).toHaveURL(/#\/my-jobs$/);
  await expect(page.getByRole('heading', { level: 1, name: 'My jobs' })).toBeFocused();
  await expect(page.locator('main').getByRole('link', { name: 'Post a job' })).toHaveAttribute('href', '#/post-job');

  // The summary and the three groups.
  const summary = page.getByRole('list', { name: 'Summary' }).getByRole('listitem');
  await expect(summary).toHaveText(['4 open', '1 draft', '2 waiting on you', '1 accepted or under way']);
  const open = page.getByRole('region', { name: 'Open' });
  const drafts = page.getByRole('region', { name: 'Drafts' });
  const closedGroup = page.getByRole('region', { name: 'Closed' });
  await expect(open).toContainText('Visible to workers and taking applications.');
  await expect(drafts).toContainText('Only you can see these until you publish them.');
  await expect(closedGroup).toContainText('Hidden from Find work. Reopen a job to take new applications.');
  const row = (title) => page.getByRole('article', { name: title });
  await expect(open.getByRole('article', { name: `Venčení ${tag}` })).toContainText('2 applicants');
  await expect(row(`Venčení ${tag}`)).toContainText('1 new');
  await expect(row(`Venčení ${tag}`)).toContainText(/Posted /);
  await expect(drafts.getByRole('article', { name: `Koncept ${tag}` })).toContainText('Publish this job to start receiving applications.');
  await expect(row(`Koncept ${tag}`)).toContainText(/Draft created /);
  await expect(closedGroup.getByRole('article', { name: `Uzavřená ${tag}` })).toContainText('No applicants yet');
  await expect(row(`Skrytá ${tag}`)).toContainText('Hidden after reports');
  await expect(row(`Venčení ${tag}`).getByRole('link', { name: `Venčení ${tag}`, exact: true })).toHaveAttribute('href', `#/job/${walk.id}`);
  await expect(row(`Venčení ${tag}`).getByRole('link', { name: `Edit Venčení ${tag}` })).toHaveAttribute('href', `#/post-job/${walk.id}`);

  // Close, then reopen.
  await row(`Venčení ${tag}`).getByRole('button', { name: `Close Venčení ${tag}` }).click();
  await expect(page.getByText('Job closed. It no longer takes applications.')).toBeVisible();
  await expect(closedGroup.getByRole('article', { name: `Venčení ${tag}` })).toBeVisible();
  await expect(row(`Venčení ${tag}`).getByRole('button', { name: `Reopen Venčení ${tag}` })).toBeFocused();
  expect((await serviceRest('GET', `jobs?select=status&id=eq.${walk.id}`))[0].status).toBe('closed');
  await row(`Venčení ${tag}`).getByRole('button', { name: `Reopen Venčení ${tag}` }).click();
  await expect(page.getByText('Job reopened')).toBeVisible();
  await expect(open.getByRole('article', { name: `Venčení ${tag}` })).toBeVisible();

  // A draft is published from here.
  await row(`Koncept ${tag}`).getByRole('button', { name: `Publish Koncept ${tag}` }).click();
  await expect(page.getByText('Job published')).toBeVisible();
  await expect(open.getByRole('article', { name: `Koncept ${tag}` })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Drafts' })).toHaveCount(0);

  // A job nobody applied to is deleted.
  await row(`Navíc ${tag}`).getByRole('button', { name: `Delete Navíc ${tag}` }).click();
  let dlg = page.getByRole('dialog', { name: `Delete “Navíc ${tag}”?` });
  await expect(dlg).toContainText('Conversations about it are kept, except with anyone you already have a conversation with that isn\'t about a job. This can\'t be undone.');
  await dlg.getByRole('button', { name: 'Delete job' }).click();
  await expect(page.getByText('Job deleted')).toBeVisible();
  await expect(row(`Navíc ${tag}`)).toHaveCount(0);
  expect(await serviceRest('GET', `jobs?select=id&id=eq.${spare.id}`)).toEqual([]);

  // Work finished since the list was drawn: the server keeps the job (200, nothing deleted), and the dialog says why.
  for (const s of ['accepted', 'in_progress', 'completed']) await setStatusApi(employer, doneApp.id, s);
  await row(`Hotovo ${tag}`).getByRole('button', { name: `Delete Hotovo ${tag}` }).click();
  dlg = page.getByRole('dialog', { name: `Delete “Hotovo ${tag}”?` });
  await expect(dlg).toContainText('This also removes its application.');
  const answer = page.waitForResponse((r) => r.request().method() === 'DELETE' && r.url().includes(`/rest/v1/jobs?id=eq.${done.id}`));
  await dlg.getByRole('button', { name: 'Delete job' }).click();
  expect((await answer).status()).toBe(200);
  await expect(dlg.getByRole('alert')).toHaveText('This job has work under way or finished, so it can\'t be deleted. Close it instead.');
  await dlg.getByRole('button', { name: 'Cancel' }).click();
  await expect(open.getByRole('article', { name: `Hotovo ${tag}` })).toBeVisible();
  await expect(row(`Hotovo ${tag}`).getByRole('button', { name: `Delete Hotovo ${tag}` })).toHaveCount(0);
  expect(await serviceRest('GET', `jobs?select=id&id=eq.${done.id}`)).toHaveLength(1);

  // A job hidden after reports can't be deleted until a moderator has looked at it.
  await row(`Skrytá ${tag}`).getByRole('button', { name: `Delete Skrytá ${tag}` }).click();
  dlg = page.getByRole('dialog', { name: `Delete “Skrytá ${tag}”?` });
  await dlg.getByRole('button', { name: 'Delete job' }).click();
  await expect(dlg.getByRole('alert')).toHaveText('This job was hidden after reports. It can\'t be edited or deleted until a moderator has reviewed it, but you can close it.');
  await dlg.getByRole('button', { name: 'Cancel' }).click();
  expect(await serviceRest('GET', `jobs?select=id&id=eq.${hidden.id}`)).toHaveLength(1);
});

test('no jobs yet points to Post a job', async ({ page }) => {
  await signInPage(page, await signUpApi({ role: 'employer', age: null }));
  await page.goto('/#/my-jobs');
  await expect(page.getByRole('heading', { name: 'You haven\'t posted any jobs yet' })).toBeVisible();
  await expect(page.getByText('Post a job and the applications will show up here.')).toBeVisible();
  await expect(page.getByRole('list', { name: 'Summary' })).toHaveCount(0);
  await expect(page.locator('main').getByRole('link', { name: 'Post a job' })).toHaveCount(1);
});

test('deleting the last job leaves one Post a job on the screen', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null });
  await newJobApi(employer, { title: `Jediná nabídka ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  const main = page.locator('main');
  await expect(main.getByRole('link', { name: 'Post a job' })).toHaveCount(1);
  await main.getByRole('button', { name: `Delete Jediná nabídka ${tag}` }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Delete job' }).click();
  await expect(page.getByRole('heading', { name: 'You haven\'t posted any jobs yet' })).toBeVisible();
  await expect(main.getByRole('link', { name: 'Post a job' })).toHaveCount(1);
});

// ---------------------------------------------------------------------------
// Applicants (#/my-jobs/<id>)
// ---------------------------------------------------------------------------

const applicant = (page, name) => page.getByRole('article', { name });
const toastText = (page, text) => page.locator('.toast').filter({ hasText: text });

test('hourly job completed with hours records the payment', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Kavárna ${tag}` });
  const job = await newJobApi(employer, { title: `Doučování ${tag}`, payment_type: 'hourly', payment: 180 });
  const name = `Petr ${tag}`;
  const worker = await signUpApi({ role: 'worker', age: 19, name });
  const app = await applyApi(worker, job, 'Matiku mám rád');

  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  await page.getByRole('article', { name: `Doučování ${tag}` }).getByRole('link', { name: '1 applicant' }).click();
  await expect(page).toHaveURL(new RegExp(`#/my-jobs/${job.id}$`));
  await expect(page.getByRole('heading', { level: 1, name: `Doučování ${tag}` })).toBeFocused();
  await expect(page.getByRole('navigation', { name: 'Main' }).filter({ visible: true })
    .getByRole('link', { name: 'My jobs' })).toHaveAttribute('aria-current', 'page');
  await expect(page.getByRole('link', { name: 'My jobs', exact: true }).first()).toBeVisible();
  const row = applicant(page, name);
  await expect(row).toContainText('Pending');
  await expect(row).toContainText('Matiku mám rád');
  await expect(row).toContainText(/Updated /);
  await expect(row.getByRole('link', { name })).toHaveAttribute('href', `#/profile/${worker.id}`);

  // Accept, then start: one step at a time, and each says what happened.
  await row.getByRole('button', { name: `Accept ${name}` }).click();
  await expect(toastText(page, `Accepted ${name}. They'll be told.`)).toBeVisible();
  await expect(row).toContainText('Accepted');
  await expect(row.getByRole('button', { name: `Accept ${name}` })).toHaveCount(0);
  // Focus goes to the name, not to Start job, which starts at once: a second Enter does nothing.
  await expect(row.getByRole('link', { name })).toBeFocused();
  await expect(row.getByRole('button', { name: `Message ${name}` })).toBeVisible();
  await row.getByRole('button', { name: `Start job with ${name}` }).click();
  await expect(toastText(page, `Job started with ${name}.`)).toBeVisible();
  await expect(row.getByRole('button', { name: `Confirm completion for ${name}` })).toBeFocused();
  await expect(row).toContainText('In progress');
  await expect(row.getByRole('button', { name: `Reject ${name}` })).toHaveCount(0);

  // Complete: the hours are checked, and the payment is worked out as they're typed.
  await row.getByRole('button', { name: `Confirm completion for ${name}` }).click();
  const dlg = page.getByRole('dialog', { name: 'Confirm the job is complete?' });
  await expect(dlg).toContainText(`Enter the hours ${name} worked on “Doučování ${tag}”. The payment recorded is 180 Kč/h × hours.`);
  const hours = dlg.getByLabel('Hours worked');
  await expect(hours).toHaveAttribute('placeholder', 'e.g. 3.5');
  await dlg.getByRole('button', { name: 'Confirm completion' }).click();
  await expect(dlg.getByText('Enter hours up to 1000, with at most 2 decimals, like 3.5.')).toBeVisible();
  await expect(hours).toBeFocused();
  await expect(hours).toHaveAccessibleDescription(/Enter hours up to 1000, with at most 2 decimals, like 3\.5\./);
  await hours.fill('3.5');
  await expect(dlg.locator('.payment-total')).toHaveText('Payment: 630 Kč');
  await hours.fill('2,25');
  await expect(dlg.locator('.payment-total')).toHaveText('Payment: 405 Kč');
  await hours.fill('3.5');
  await dlg.getByRole('button', { name: 'Confirm completion' }).click();
  await expect(toastText(page, 'Completion confirmed and the payment recorded.')).toBeVisible();
  await expect(dlg).toHaveCount(0);
  await expect(row).toContainText('Completed');
  // The worker is reviewed only once they confirm the job happened.
  await expect(row.getByRole('button', { name: `Review ${name}` })).toHaveCount(0);
  await expect(row).toContainText(`You can review ${name} once they confirm the job happened.`);

  const [tx] = await restAs(worker, 'GET', `transactions?select=amount&application_id=eq.${app.id}`);
  expect(Number(tx.amount)).toBe(630);
  expect(Number((await serviceRest('GET', `applications?select=hours&id=eq.${app.id}`))[0].hours)).toBe(3.5);

  // Reviewing the worker from here, once they confirmed.
  await confirmApi(worker, app);
  await page.reload();
  await row.getByRole('button', { name: `Review ${name}` }).click();
  const rev = page.getByRole('dialog', { name: `Review ${name}` });
  await rev.locator('label.star').nth(4).click();
  await rev.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev).toHaveCount(0);
  await expect(row).toContainText('Reviewed');
  await expect(row.getByRole('button', { name: `Review ${name}` })).toHaveCount(0);
});

test('accepting a worker who is now under age is explained', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null });
  const job = await newJobApi(employer, { title: `Bar ${tag}`, min_age: 18 });
  const name = `Ota ${tag}`;
  const worker = await signUpApi({ role: 'worker', age: 19, name });
  const app = await applyApi(worker, job);
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  await page.route('**/rest/v1/applications?**', (route) => (route.request().method() === 'PATCH'
    ? route.fulfill({ status: 403, contentType: 'application/json',
                      body: JSON.stringify({ code: '42501', message: 'this worker is under the job\'s minimum age of 18' }) })
    : route.fallback()));
  const row = applicant(page, name);
  await row.getByRole('button', { name: `Accept ${name}` }).click();
  await expect(row.getByRole('alert')).toHaveText('This job is only open to people aged 18 or over, so this change wasn\'t saved.');
  await expect(row).toContainText('Pending');
  await expect(row.getByRole('button', { name: `Accept ${name}` })).toBeFocused();
  expect((await serviceRest('GET', `applications?select=status&id=eq.${app.id}`))[0].status).toBe('pending');
});

test('declining, a fixed price, a change made elsewhere and the message button', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const job = await newJobApi(employer, { title: `Stěhování ${tag}`, payment_type: 'fixed', payment: 1500 });
  const [eva, jan, ida, ola] = await Promise.all(['Eva', 'Jan', 'Ida', 'Ola'].map((n) =>
    signUpApi({ role: 'worker', age: 18, name: `${n} ${tag}` })));
  const aEva = await applyApi(eva, job);
  const aJan = await applyApi(jan, job);
  await setStatusApi(employer, aJan.id, 'accepted');
  const aIda = await applyApi(ida, job);
  for (const s of ['accepted', 'in_progress']) await setStatusApi(employer, aIda.id, s);
  const aOla = await applyApi(ola, job);
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);

  // The groups.
  await expect(page.getByRole('region', { name: 'Waiting on you' }).getByRole('article')).toHaveCount(2);
  await expect(page.getByRole('region', { name: 'Accepted or under way' }).getByRole('article')).toHaveCount(2);

  // Declining a new application.
  await applicant(page, `Eva ${tag}`).getByRole('button', { name: `Reject Eva ${tag}` }).click();
  let dlg = page.getByRole('dialog', { name: `Decline Eva ${tag}?` });
  await expect(dlg).toContainText(`Eva ${tag} will be told their application for “Stěhování ${tag}” was declined. This can't be undone.`);
  await dlg.getByRole('button', { name: 'Decline' }).click();
  await expect(toastText(page, `Declined Eva ${tag}. They'll be told.`)).toBeVisible();
  await expect(page.getByRole('region', { name: 'Finished' }).getByRole('article', { name: `Eva ${tag}` })).toContainText('Rejected');
  expect((await serviceRest('GET', `applications?select=status&id=eq.${aEva.id}`))[0].status).toBe('rejected');

  // Cancelling an accepted place says so.
  await applicant(page, `Jan ${tag}`).getByRole('button', { name: `Reject Jan ${tag}` }).click();
  dlg = page.getByRole('dialog', { name: `Decline Jan ${tag}?` });
  await expect(dlg).toContainText(`Jan ${tag} was accepted for “Stěhování ${tag}”. They will be told you cancelled their place. This can't be undone.`);
  await dlg.getByRole('button', { name: 'Cancel' }).click();
  expect((await serviceRest('GET', `applications?select=status&id=eq.${aJan.id}`))[0].status).toBe('accepted');

  // A fixed price is shown, not asked for.
  await applicant(page, `Ida ${tag}`).getByRole('button', { name: `Confirm completion for Ida ${tag}` }).click();
  dlg = page.getByRole('dialog', { name: 'Confirm the job is complete?' });
  await expect(dlg).toContainText(`This records the payment of 1 500 Kč for “Stěhování ${tag}”. It can't be undone.`);
  await expect(dlg.getByLabel('Hours worked')).toHaveCount(0);
  await dlg.getByRole('button', { name: 'Confirm completion' }).click();
  await expect(toastText(page, 'Completion confirmed and the payment recorded.')).toBeVisible();
  const [tx] = await serviceRest('GET', `transactions?select=amount&application_id=eq.${aIda.id}`);
  expect(Number(tx.amount)).toBe(1500);

  // Ola withdrew after the list was drawn: nothing is changed, and the list shows where it is now.
  await setStatusApi(ola, aOla.id, 'withdrawn');
  await applicant(page, `Ola ${tag}`).getByRole('button', { name: `Accept Ola ${tag}` }).click();
  await expect(toastText(page, 'This application changed in the meantime. The list now shows where it is.')).toBeVisible();
  await expect(applicant(page, `Ola ${tag}`)).toContainText('Withdrawn');
  await expect(applicant(page, `Ola ${tag}`).getByRole('button')).toHaveCount(0);
  expect((await serviceRest('GET', `applications?select=status&id=eq.${aOla.id}`))[0].status).toBe('withdrawn');

  // Message opens the chat about this job.
  await applicant(page, `Jan ${tag}`).getByRole('button', { name: `Message Jan ${tag}` }).click();
  await expect(page).toHaveURL(/#\/messages\/[0-9a-f-]{36}$/);
  await expect(page.getByRole('heading', { level: 1, name: `Jan ${tag}` })).toBeVisible();
});

test('applicants of a job that isn\'t yours, and of a job nobody applied to', async ({ page, tag }) => {
  const owner = await signUpApi({ role: 'employer', age: null });
  const theirs = await newJobApi(owner, { title: `Cizí ${tag}` });
  const employer = await signUpApi({ role: 'employer', age: null });
  const mine = await newJobApi(employer, { title: `Moje ${tag}` });
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${theirs.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'This job isn\'t one of yours' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Back to My jobs' })).toHaveAttribute('href', '#/my-jobs');
  await page.goto(`/#/my-jobs/${mine.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Moje ${tag}` })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'No applicants yet' })).toBeVisible();
  await expect(page.getByRole('link', { name: `Edit Moje ${tag}` })).toHaveAttribute('href', `#/post-job/${mine.id}`);
});
