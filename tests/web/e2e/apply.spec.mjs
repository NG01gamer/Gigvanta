// Applying for a job and saving it.
import { test, expect, signUpApi, signInPage, newJobApi, serviceRest, PASSWORD, applyApi, setStatusApi } from './fixtures.mjs';

async function seedJob(tag, fields = {}) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Hlídání psa ${tag}`, category: 'Pet sitting', location: 'Praha 7',
                                          payment_type: 'hourly', payment: 180, ...fields });
  return { employer, job };
}

test('worker applies from the job page', async ({ page, tag }) => {
  const { job } = await seedJob(tag);
  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  await signInPage(page, worker);
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: `Apply for Hlídání psa ${tag}` }).first().click();
  const dialog = page.getByRole('dialog', { name: `Apply for Hlídání psa ${tag}` });
  await expect(dialog.getByText("This employer isn't verified yet. Meet in public, never pay anything to apply, and tell a parent or another adult you trust where you're going.")).toBeVisible();
  await dialog.getByLabel('Cover message').fill('Ráda pomůžu');
  await dialog.getByRole('button', { name: 'Send application' }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Already applied' }).first()).toBeDisabled();
  // Focus stays with the apply control, not lost to <body>.
  await expect(page.getByRole('button', { name: 'Already applied' }).first()).toBeFocused();
  expect(await page.evaluate(() => !!document.activeElement.closest('.job-actions'))).toBe(true);
  const rows = await serviceRest('GET', `applications?select=status,cover_message&job_id=eq.${job.id}&worker_id=eq.${worker.id}`);
  expect(rows).toEqual([{ status: 'pending', cover_message: 'Ráda pomůžu' }]);

  // Find work marks it too.
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('article').filter({ hasText: tag }).getByText('Applied', { exact: true })).toBeVisible();
});

test('failed apply keeps the cover message', async ({ page, tag }) => {
  const { job } = await seedJob(tag);
  await signInPage(page, await signUpApi({ role: 'worker', age: 17 }));
  await page.route('**/rest/v1/applications*', (route) => {
    if (route.request().method() !== 'POST') return route.fallback();
    return route.fulfill({ status: 403, contentType: 'application/json',
      body: JSON.stringify({ code: '42501', message: 'new row violates row-level security policy for table "applications"' }) });
  });
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: `Apply for Hlídání psa ${tag}` }).first().click();
  const dialog = page.getByRole('dialog');
  await dialog.getByLabel('Cover message').fill('Mám ráda psy a mám čas o víkendu.');
  await dialog.getByRole('button', { name: 'Send application' }).click();
  await expect(dialog.getByText("Your application couldn't be sent. The job may no longer be available.")).toBeVisible();
  await expect(dialog.getByLabel('Cover message')).toHaveValue('Mám ráda psy a mám čas o víkendu.');
  await expect(dialog.getByText('row-level')).toHaveCount(0);
});

test('the daily limit on applications says so and keeps the cover message', async ({ page, tag }) => {
  const { job } = await seedJob(tag);
  await signInPage(page, await signUpApi({ role: 'worker', age: 17 }));
  await page.route('**/rest/v1/applications*', (route) => {
    if (route.request().method() !== 'POST') return route.fallback();
    return route.fulfill({ status: 429, contentType: 'application/json',
      body: JSON.stringify({ code: 'PT429', hint: 'rate_limit', details: 'application',
                             message: "You're sending a lot in a short time. Wait a little and it will go through." }) });
  });
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: `Apply for Hlídání psa ${tag}` }).first().click();
  const dialog = page.getByRole('dialog');
  await dialog.getByLabel('Cover message').fill('Ráda pomůžu, mám čas odpoledne.');
  await dialog.getByRole('button', { name: 'Send application' }).click();
  await expect(dialog.getByText("You've sent as many applications as one account can in 24 hours. Please try again later.")).toBeVisible();
  await expect(dialog.getByLabel('Cover message')).toHaveValue('Ráda pomůžu, mám čas odpoledne.');
  await expect(dialog.getByText('PT429')).toHaveCount(0);
});

test('signed out apply goes to sign in and back', async ({ page, tag }) => {
  const { job } = await seedJob(tag);
  const worker = await signUpApi({ role: 'worker', age: 18 });
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('link', { name: `Apply for Hlídání psa ${tag}` }).first().click();
  await expect(page).toHaveURL(/#\/sign-in\?next=/);
  await page.getByLabel('Email').fill(worker.email);
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(page).toHaveURL(new RegExp(`#/job/${job.id}$`));
  await expect(page.getByRole('button', { name: `Apply for Hlídání psa ${tag}` }).first()).toBeVisible();
});

test('save toggles', async ({ page, tag }) => {
  const { job } = await seedJob(tag);
  await signInPage(page, await signUpApi({ role: 'worker', age: 16 }));
  await page.goto(`/#/jobs?q=${tag}`);
  const card = page.getByRole('article').filter({ hasText: tag });
  await card.getByRole('button', { name: 'Save job' }).click();
  await expect(card.getByRole('button', { name: 'Remove from saved jobs' })).toBeVisible();
  await page.reload();
  await expect(card.getByRole('button', { name: 'Remove from saved jobs' })).toBeVisible();
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('button', { name: 'Saved', exact: true }).first()).toHaveAttribute('aria-pressed', 'true');
  await page.getByRole('button', { name: 'Saved', exact: true }).first().click();
  await expect(page.getByRole('button', { name: 'Save', exact: true }).first()).toHaveAttribute('aria-pressed', 'false');
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(card.getByRole('button', { name: 'Save job' })).toBeVisible();
});

test('employers see no apply button', async ({ page, tag }) => {
  const { job } = await seedJob(tag);
  await signInPage(page, await signUpApi({ role: 'employer', age: null }));
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Hlídání psa ${tag}` })).toBeVisible();
  await expect(page.getByRole('button', { name: /^Apply/ })).toHaveCount(0);
  await expect(page.getByRole('link', { name: /^Apply/ })).toHaveCount(0);
});

test('report and block from the job page', async ({ page, tag }) => {
  const { job, employer } = await seedJob(tag);
  const worker = await signUpApi({ role: 'worker', age: 19 });
  await signInPage(page, worker);
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: 'Report job' }).click();
  const dialog = page.getByRole('dialog', { name: `Report Hlídání psa ${tag}` });
  await dialog.getByRole('button', { name: 'Send report' }).click();
  await expect(dialog.getByText('Choose a reason for the report.')).toBeVisible();
  await dialog.getByRole('radio', { name: 'Scam, or asks me to pay money' }).check();
  await dialog.getByLabel('Details (optional)').fill('Chce zálohu');
  await dialog.getByRole('button', { name: 'Send report' }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Reported' })).toBeVisible();
  const reports = await serviceRest('GET', `reports?select=reason&reporter_id=eq.${worker.id}&target_id=eq.${job.id}`);
  expect(reports).toEqual([{ reason: 'Scam, or asks me to pay money: Chce zálohu' }]);

  // A reported job leaves Find work.
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('heading', { name: 'No jobs match these filters' })).toBeVisible();

  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: 'Block employer' }).click();
  const block = page.getByRole('dialog', { name: `Block Firma ${tag}?` });
  await block.getByRole('button', { name: 'Block' }).click();
  await expect(page).toHaveURL(/#\/jobs$/);
  const rows = await serviceRest('GET', `blocked_users?select=deleted&blocker_id=eq.${worker.id}&blocked_id=eq.${employer.id}`);
  expect(rows).toEqual([{ deleted: false }]);
});

test('a minor under the job\'s minimum age sees the age notice instead of Apply', async ({ page, tag }) => {
  const { job } = await seedJob(tag, { min_age: 15 });
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  // She applied and withdrew; then the employer raised the minimum age to 17. She
  // can still open the job (she applied), but can't apply again.
  const app = await applyApi(worker, job);
  await setStatusApi(worker, app.id, 'withdrawn');
  await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { min_age: 17 });

  await signInPage(page, worker);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Hlídání psa ${tag}` })).toBeVisible();
  await expect(page.getByText('This job is only open to people aged 17 or over.').first()).toBeVisible();
  await expect(page.getByRole('button', { name: `Apply for Hlídání psa ${tag}` })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Apply', exact: true })).toHaveCount(0);

  // Raised to 18, her old application no longer opens a job for adults (policy
  // jobs_select_auth, supabase/migrations/20261229000600_review_followups.sql):
  // she never reads the words it has for adults now.
  await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { min_age: 18 });
  await page.goto('/#/jobs');
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'This job isn\'t available' })).toBeVisible();
  await expect(page.getByText(/It may have an age limit/)).toBeVisible();
  await expect(page.getByRole('button', { name: `Apply for Hlídání psa ${tag}` })).toHaveCount(0);
});
