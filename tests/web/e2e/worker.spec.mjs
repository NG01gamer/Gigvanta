// Screens for people looking for work: My applications and Saved jobs.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, saveJobApi } from './fixtures.mjs';

test('applications timeline, saved jobs, withdraw and review', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  const waiting = await newJobApi(employer, { title: `Hlídání psa ${tag}` });
  const done = await newJobApi(employer, { title: `Úklid garáže ${tag}`, payment_type: 'fixed', payment: 800 });
  const a1 = await applyApi(worker, waiting);
  const a2 = await applyApi(worker, done);
  for (const s of ['accepted', 'in_progress', 'completed']) await setStatusApi(employer, a2.id, s);

  await signInPage(page, worker);
  const bar = page.getByRole('navigation', { name: 'Main' }).filter({ visible: true });
  await bar.getByRole('link', { name: 'My applications' }).click();
  await expect(page).toHaveURL(/#\/applications$/);
  await expect(page.getByRole('heading', { level: 1, name: 'My applications' })).toBeFocused();

  // The tabs show the counts.
  const tabs = page.getByRole('group', { name: 'Show applications' });
  await expect(tabs.getByRole('button', { name: 'All (2)' })).toHaveAttribute('aria-pressed', 'true');
  await expect(tabs.getByRole('button', { name: 'Pending (1)' })).toBeVisible();
  await expect(tabs.getByRole('button', { name: 'Completed (1)' })).toBeVisible();
  await expect(tabs.getByRole('button', { name: 'Withdrawn (0)' })).toBeVisible();

  const active = page.getByRole('region', { name: 'Active' });
  const finished = page.getByRole('region', { name: 'Finished' });
  const pendingRow = page.getByRole('article', { name: `Hlídání psa ${tag}` });
  const doneRow = page.getByRole('article', { name: `Úklid garáže ${tag}` });
  await expect(active.getByRole('article', { name: `Hlídání psa ${tag}` })).toBeVisible();
  await expect(finished.getByRole('article', { name: `Úklid garáže ${tag}` })).toBeVisible();
  await expect(pendingRow).toContainText(`Firma ${tag}`);

  // The pending one waits on the employer: "Accepted" is the current step.
  await expect(pendingRow.locator('[aria-current="step"]')).toHaveCount(1);
  await expect(pendingRow.locator('[aria-current="step"]')).toContainText('Accepted');
  // The completed one waits on the worker's confirmation.
  await expect(doneRow.locator('[aria-current="step"]')).toContainText('Confirmed');

  // A filter tab narrows the list and is kept in the address.
  await tabs.getByRole('button', { name: 'Completed (1)' }).click();
  await expect(page).toHaveURL(/#\/applications\?status=completed$/);
  await expect(pendingRow).toHaveCount(0);
  await expect(doneRow).toBeVisible();
  await tabs.getByRole('button', { name: 'All (2)' }).click();

  // Withdraw the pending one through the danger dialog.
  await pendingRow.getByRole('button', { name: 'Withdraw' }).click();
  const dlg = page.getByRole('dialog', { name: 'Withdraw your application?' });
  await expect(dlg).toContainText(`The employer is told you withdrew from “Hlídání psa ${tag}”. You can apply again while the job is open.`);
  await dlg.getByRole('button', { name: 'Withdraw' }).click();
  await expect(dlg).toHaveCount(0);
  await expect(finished.getByRole('article', { name: `Hlídání psa ${tag}` })).toContainText('Withdrawn');
  await expect(active.getByRole('article')).toHaveCount(0);
  await expect(tabs.getByRole('button', { name: 'Withdrawn (1)' })).toBeVisible();
  expect(await serviceRest('GET', `applications?select=status&id=eq.${a1.id}`)).toEqual([{ status: 'withdrawn' }]);

  // Review the employer on the completed one.
  await doneRow.getByRole('button', { name: 'Leave review' }).click();
  const review = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  await expect(review).toContainText('Your rating and comment appear on their public profile.');
  await review.getByRole('radio', { name: /^4 stars/ }).check();
  await review.getByLabel('Comment (optional)').fill(`Férové jednání ${tag}`);
  await review.getByRole('radio', { name: 'Yes, it happened' }).check();
  await review.getByRole('button', { name: 'Submit review' }).click();
  await expect(page.getByText('Review posted. Thank you.')).toBeVisible();
  await expect(doneRow.getByText('Reviewed')).toBeVisible();
  await expect(doneRow.getByRole('button', { name: 'Leave review' })).toHaveCount(0);
  expect(await serviceRest('GET', `reviews?select=rating,comment&reviewer_id=eq.${worker.id}`))
    .toEqual([{ rating: 4, comment: `Férové jednání ${tag}` }]);

  // After a reload it still reads Reviewed.
  await page.reload();
  await expect(doneRow.getByText('Reviewed')).toBeVisible();
});

test('a review needs a rating, and an already reviewed job counts as done', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 19 });
  const job = await newJobApi(employer, { title: `Doučování ${tag}`, payment_type: 'fixed', payment: 400 });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'completed');
  await signInPage(page, worker);
  await page.goto('/#/applications');
  const row = page.getByRole('article', { name: `Doučování ${tag}` });
  await row.getByRole('button', { name: 'Leave review' }).click();
  const review = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  await review.getByRole('button', { name: 'Submit review' }).click();
  await expect(review.getByText('Choose a rating from 1 to 5 stars.')).toBeVisible();

  // Reviewed meanwhile (another tab): the 409 counts as done.
  await fetch(`${process.env.SUPABASE_URL || 'http://127.0.0.1:54321'}/rest/v1/reviews`, {
    method: 'POST',
    headers: { apikey: process.env.SUPABASE_ANON_KEY, Authorization: `Bearer ${worker.token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ job_id: job.id, target_id: employer.id, rating: 5 }),
  });
  await review.getByRole('radio', { name: /^5 stars/ }).check();
  // Whether the job happened is asked, with nothing chosen for the worker.
  await review.getByRole('button', { name: 'Submit review' }).click();
  await expect(review.getByText('Choose whether this job happened.')).toBeVisible();
  await review.getByRole('radio', { name: "No, it didn't happen" }).check();
  await review.getByRole('button', { name: 'Submit review' }).click();
  await expect(review).toHaveCount(0);
  await expect(row.getByText('Reviewed')).toBeVisible();
});

test('no applications shows how to start, and an empty status offers all', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 16 });
  await signInPage(page, worker);
  await page.goto('/#/applications');
  await expect(page.getByRole('heading', { name: 'No applications yet' })).toBeVisible();
  await expect(page.locator('main').getByRole('link', { name: 'Find work' })).toHaveAttribute('href', '#/jobs');
  const employer = await signUpApi({ role: 'employer', age: null });
  await applyApi(worker, await newJobApi(employer, { title: `Venčení ${tag}` }));
  await page.goto('/#/applications?status=rejected');
  await expect(page.getByRole('heading', { name: 'Nothing with this status' })).toBeVisible();
  await page.getByRole('button', { name: 'Show all' }).click();
  await expect(page).toHaveURL(/#\/applications$/);
});

test('employers are told the page is for people looking for work', async ({ page }) => {
  await signInPage(page, await signUpApi({ role: 'employer', age: null }));
  await page.goto('/#/applications');
  await expect(page.getByRole('heading', { level: 1, name: 'This page is for people looking for work' })).toBeVisible();
});

// --- Saved jobs -------------------------------------------------------------

test('saved jobs list and unsave', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 17 });
  const first = await newJobApi(employer, { title: `Venčení psa ${tag}` });
  const second = await newJobApi(employer, { title: `Doučování angličtiny ${tag}` });
  await saveJobApi(worker, first);
  await saveJobApi(worker, second);

  await signInPage(page, worker);
  await page.goto('/#/saved');
  await expect(page.getByRole('heading', { level: 1, name: 'Saved jobs' })).toBeVisible();
  await expect(page.getByText('2 saved jobs')).toBeVisible();
  await expect(page.getByText('Tap or click the star again to remove a job from this list.')).toBeVisible();
  const one = page.getByRole('article', { name: `Venčení psa ${tag}` });
  const two = page.getByRole('article', { name: `Doučování angličtiny ${tag}` });
  await expect(one).toBeVisible();
  await expect(two).toBeVisible();

  // The star takes a job off the list, and it stays off after a reload.
  await one.getByRole('button', { name: 'Remove from saved jobs' }).click();
  await expect(page.getByText('1 saved job', { exact: true })).toBeVisible();
  await expect(one).toHaveCount(0);
  expect(await serviceRest('GET', `saved_jobs?select=deleted&user_id=eq.${worker.id}&job_id=eq.${first.id}`))
    .toEqual([{ deleted: true }]);
  await page.reload();
  await expect(page.getByText('1 saved job', { exact: true })).toBeVisible();
  await expect(one).toHaveCount(0);

  // With all removed: the empty state leads to Find work.
  await two.getByRole('button', { name: 'Remove from saved jobs' }).click();
  await expect(page.getByRole('heading', { name: 'Nothing saved yet' })).toBeVisible();
  await expect(page.locator('main').getByRole('link', { name: 'Find work' })).toHaveAttribute('href', '#/jobs');
});

test('a saved job that closed shows as no longer listed and can be removed', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18 });
  const open = await newJobApi(employer, { title: `Sekání trávy ${tag}` });
  const closed = await newJobApi(employer, { title: `Hlídání koček ${tag}` });
  const appliedClosed = await newJobApi(employer, { title: `Úklid sklepa ${tag}` });
  await applyApi(worker, appliedClosed);
  for (const j of [open, closed, appliedClosed]) await saveJobApi(worker, j);
  for (const j of [closed, appliedClosed]) await serviceRest('PATCH', `jobs?id=eq.${j.id}`, { status: 'closed' });

  await signInPage(page, worker);
  await page.goto('/#/saved');
  await expect(page.getByText('3 saved jobs')).toBeVisible();
  await expect(page.getByRole('article', { name: `Sekání trávy ${tag}` })).toBeVisible();
  // Applied to it, so its title can still be read.
  const known = page.getByRole('article', { name: `Úklid sklepa ${tag}` });
  await expect(known).toContainText('No longer listed');
  // Not applied: the closed job can't be read any more, only that it was saved.
  const unknown = page.locator('article.saved-gone').filter({ hasNotText: `Úklid sklepa ${tag}` });
  await expect(unknown).toHaveCount(1);
  await expect(unknown).toContainText('This job is no longer listed');
  // Said once: no "No longer listed" tag repeating the heading.
  await expect(unknown.locator('.status-closed')).toHaveCount(0);
  await expect(known.locator('.status-closed')).toHaveText('No longer listed');
  // When removing fails, it says so and focus stays on the star.
  await page.route('**/rest/v1/saved_jobs*', (route) => (route.request().method() === 'GET' ? route.fallback()
    : route.fulfill({ status: 500, contentType: 'application/json', body: JSON.stringify({ code: 'XX000', message: 'internal error' }) })));
  await unknown.getByRole('button', { name: 'Remove from saved jobs' }).focus();
  await page.keyboard.press('Enter');
  await expect(page.locator('.toast').filter({ hasText: "The job couldn't be saved. Please try again." })).toBeVisible();
  await expect(unknown.getByRole('button', { name: 'Remove from saved jobs' })).toBeFocused();
  await expect(unknown.getByRole('button', { name: 'Remove from saved jobs' })).toBeEnabled();
  await page.unroute('**/rest/v1/saved_jobs*');
  await unknown.getByRole('button', { name: 'Remove from saved jobs' }).click();
  await expect(page.getByText('2 saved jobs')).toBeVisible();
  expect(await serviceRest('GET', `saved_jobs?select=deleted&user_id=eq.${worker.id}&job_id=eq.${closed.id}`))
    .toEqual([{ deleted: true }]);
});

test('employers are told saved jobs are for people looking for work', async ({ page }) => {
  await signInPage(page, await signUpApi({ role: 'employer', age: null }));
  await page.goto('/#/saved');
  await expect(page.getByRole('heading', { level: 1, name: 'This page is for people looking for work' })).toBeVisible();
});
