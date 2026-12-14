// The shortlist and the worker's confirmation: the employer shortlists from the
// applicants, the worker sees it in My applications, confirms a completed job,
// and reviews of a confirmed job say "Confirmed by both sides".
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, reviewApi, serviceRest, restAs,
         axeCheck } from './fixtures.mjs';

const toastText = (page, text) => page.locator('.toast').filter({ hasText: text });

async function complete(employer, app) {
  for (const s of ['accepted', 'in_progress', 'completed']) await setStatusApi(employer, app.id, s);
}

test('the employer shortlists; the worker sees it and confirms the job; reviews are marked', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  const other = await signUpApi({ role: 'worker', age: 20, name: `Jan ${tag}` });
  const job = await newJobApi(employer, { title: `Hlídání psa ${tag}`, payment_type: 'fixed', payment: 500 });
  const app = await applyApi(worker, job);
  await applyApi(other, job);

  // The employer puts Eva on the shortlist.
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  const waiting = page.getByRole('region', { name: /^Waiting on you/ });
  // Under 18, so private from the start: the employer sees "Eva T.".
  const eva = waiting.getByRole('article', { name: 'Eva T.' });
  const jan = waiting.getByRole('article', { name: `Jan ${tag}` });
  await expect(waiting.getByRole('button', { name: 'All', exact: true })).toHaveCount(0);
  await eva.getByRole('button', { name: 'Shortlist', exact: true }).click();
  await expect(eva.getByRole('button', { name: 'Remove from shortlist' })).toBeFocused();
  await expect(eva.getByRole('button', { name: 'Remove from shortlist' })).toHaveAccessibleDescription('Eva T.');
  await expect(eva.getByText('Shortlisted', { exact: true })).toBeVisible();
  const [stored] = await serviceRest('GET', `applications?select=shortlisted_at&id=eq.${app.id}`);
  expect(stored.shortlisted_at).not.toBeNull();

  // All and Shortlisted: the second keeps Eva only.
  await expect(waiting.getByRole('button', { name: 'All', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await waiting.getByRole('button', { name: 'Shortlisted', exact: true }).click();
  await expect(waiting.getByRole('button', { name: 'Shortlisted', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(waiting.getByRole('button', { name: 'Shortlisted', exact: true })).toBeFocused();
  await expect(jan).toHaveCount(0);
  await expect(eva).toBeVisible();
  expect(await axeCheck(page)).toEqual([]);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  await waiting.getByRole('button', { name: 'All', exact: true }).click();
  await expect(jan).toBeVisible();

  // Eva is told once, in her language's words.
  const notes = await restAs(worker, 'GET', `notifications?select=kind,title,body&kind=eq.application_status`);
  expect(notes).toEqual([{ kind: 'application_status', title: 'Shortlisted', body: `"Hlídání psa ${tag}": shortlisted` }]);

  // Eva's timeline shows the shortlist as done.
  await signInPage(page, worker);
  await page.goto('/#/applications');
  const row = page.getByRole('article', { name: `Hlídání psa ${tag}` });
  await expect(row.locator('.timeline-shortlisted')).toHaveClass(/timeline-done/);
  await expect(row.locator('[aria-current="step"]')).toContainText('Accepted');
  await page.goto('/#/notifications');
  await expect(page.getByText(`The employer shortlisted you for “Hlídání psa ${tag}”.`)).toBeVisible();

  // The employer completes the job: Eva is asked whether it happened.
  await complete(employer, app);
  await page.goto('/#/applications');
  await expect(row.locator('.timeline-shortlisted')).toHaveCount(0);
  const ask = row.getByRole('group', { name: 'Did this job happen?' });
  await expect(ask).toBeVisible();
  await expect(row.locator('[aria-current="step"]')).toContainText('Confirmed');
  expect(await axeCheck(page)).toEqual([]);

  // "Something went wrong" opens the report form about the employer.
  await ask.getByRole('button', { name: 'Something went wrong' }).click();
  const report = page.getByRole('dialog', { name: `Report Firma ${tag}` });
  await expect(report).toBeVisible();
  await report.getByRole('button', { name: 'Cancel' }).click();
  await expect(report).toHaveCount(0);
  await expect(ask.getByRole('button', { name: 'Something went wrong' })).toBeFocused();

  // Yes: the job is confirmed.
  await ask.getByRole('button', { name: 'Yes, it happened' }).click();
  await expect(toastText(page, 'Confirmed')).toBeVisible();
  await expect(ask).toHaveCount(0);
  await expect(row.locator('.timeline-confirmed')).toHaveClass(/timeline-done/);
  await expect(row.locator('[aria-current="step"]')).toHaveCount(0);
  const [confirmed] = await serviceRest('GET', `applications?select=worker_confirmed_at&id=eq.${app.id}`);
  expect(confirmed.worker_confirmed_at).not.toBeNull();
  await page.reload();
  await expect(row.locator('.timeline-confirmed')).toHaveClass(/timeline-done/);

  // Her review of the employer, and the employer's of her, read "Confirmed by both sides".
  await row.getByRole('button', { name: 'Leave review' }).click();
  const rev = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  await expect(rev.getByRole('checkbox')).toHaveCount(0);
  await rev.getByRole('radio', { name: /^5 stars/ }).check();
  await rev.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev).toHaveCount(0);
  await reviewApi(employer, job, worker, 4, `Spolehlivá ${tag}`);
  await page.goto(`/#/profile/${employer.id}`);
  await page.getByRole('group', { name: 'Show on this profile' }).getByRole('button', { name: 'Reviews (1)' }).click();
  await expect(page.locator('.review-item').filter({ hasText: 'Eva T.' })).toContainText('Confirmed by both sides');
  await page.goto(`/#/profile/${worker.id}`);
  await expect(page.locator('.review-item').filter({ hasText: `Spolehlivá ${tag}` })).toContainText('Confirmed by both sides');
});

test('the review form confirms the job when Yes is chosen; with No, it doesn\'t', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  const yes = await newJobApi(employer, { title: `Stěhování ${tag}`, payment_type: 'fixed', payment: 900 });
  const no = await newJobApi(employer, { title: `Úklid ${tag}`, payment_type: 'fixed', payment: 400 });
  const a1 = await applyApi(worker, yes);
  const a2 = await applyApi(worker, no);
  await complete(employer, a1);
  await complete(employer, a2);
  // The employer reviews her only once she confirmed the job happened.
  await expect(reviewApi(employer, yes, worker, 5, `Výborně ${tag}`)).rejects.toMatchObject({ status: 403 });

  await signInPage(page, worker);
  await page.goto('/#/applications');
  const first = page.getByRole('article', { name: `Stěhování ${tag}` });
  await first.getByRole('button', { name: 'Leave review' }).click();
  const rev = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  const happened = rev.getByRole('group', { name: 'Did this job happen?' });
  await expect(happened.getByRole('radio', { name: 'Yes, it happened' })).not.toBeChecked();
  expect(await axeCheck(page)).toEqual([]);
  await rev.getByRole('radio', { name: /^4 stars/ }).check();
  await happened.getByRole('radio', { name: 'Yes, it happened' }).check();
  await rev.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev).toHaveCount(0);
  await expect(first.locator('.timeline-confirmed')).toHaveClass(/timeline-done/);
  await expect(first.getByRole('group', { name: 'Did this job happen?' })).toHaveCount(0);

  const second = page.getByRole('article', { name: `Úklid ${tag}` });
  await second.getByRole('button', { name: 'Leave review' }).click();
  const rev2 = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  await rev2.getByRole('radio', { name: "No, it didn't happen" }).check();
  await rev2.getByRole('radio', { name: /^3 stars/ }).check();
  await rev2.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev2).toHaveCount(0);
  await expect(second.getByRole('group', { name: 'Did this job happen?' })).toBeVisible();

  // Confirmed: the employer's review goes in, marked; not confirmed: it is still refused.
  await reviewApi(employer, yes, worker, 5, `Výborně ${tag}`);
  await expect(reviewApi(employer, no, worker, 3, `Dobře ${tag}`)).rejects.toMatchObject({ status: 403 });
  const marks = await serviceRest('GET', `reviews?select=job_id,reviewer_id,confirmed_job&or=(reviewer_id.eq.${worker.id},target_id.eq.${worker.id})`);
  expect(marks.filter((r) => r.job_id === yes.id).map((r) => r.confirmed_job)).toEqual([true, true]);
  expect(marks.filter((r) => r.job_id === no.id).map((r) => [r.reviewer_id, r.confirmed_job])).toEqual([[worker.id, false]]);
  await page.goto(`/#/profile/${worker.id}`);
  await expect(page.locator('.review-item').filter({ hasText: `Výborně ${tag}` })).toContainText('Confirmed by both sides');
  await expect(page.locator('.review-item').filter({ hasText: `Dobře ${tag}` })).toHaveCount(0);
});
