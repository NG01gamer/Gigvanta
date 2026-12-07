// Screens for employers: Post a job (new and edit) and My jobs.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, stubThirdParties,
  stackEnv } from './fixtures.mjs';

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
});
