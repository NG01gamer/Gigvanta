// Reviews that can be reported, hidden and removed; an employer's review that waits
// for the worker's confirmation; work that starts on the job's first day; and work
// under way that either side cancels (20261224200000_review_safety.sql).
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, reviewApi, confirmApi, restAs,
  serviceRest, makeModerator, makeAdmin, reportThriceApi, blockApi } from './fixtures.mjs';

const toastText = (page, text) => page.locator('.toast').filter({ hasText: text });

/** A worker (16 unless given) the employer reviewed (after she confirmed the job), with the review. */
async function reviewed(tag, comment, age = 16) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age, name: `Lucie ${tag}` });
  const job = await newJobApi(employer, { title: `Úklid ${tag}` });
  const app = await applyApi(worker, job);
  for (const s of ['accepted', 'in_progress', 'completed']) await setStatusApi(employer, app.id, s);
  await confirmApi(worker, app);
  const review = await reviewApi(employer, job, worker, 1, comment);
  return { employer, worker, job, app, review };
}

async function started(tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Pekárna ${tag}` });
  const name = `Tomáš ${tag}`;
  const worker = await signUpApi({ role: 'worker', age: 19, name });
  const job = await newJobApi(employer, { title: `Pečení ${tag}` });
  const app = await applyApi(worker, job);
  for (const s of ['accepted', 'in_progress']) await setStatusApi(employer, app.id, s);
  return { employer, worker, name, job, app };
}

test('anyone signed in reports a review, the person it is about too; three reports hide it', async ({ page, tag }) => {
  // An adult: a member with nothing to do with someone under 18 doesn't see their profile
  // (20261228000100_profile_visibility.sql).
  const { worker, review } = await reviewed(tag, `Líná ${tag}`, 19);
  const viewer = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });

  await signInPage(page, viewer);
  await page.goto(`/#/profile/${worker.id}`);
  await page.getByRole('button', { name: 'Reviews (1)' }).click();
  const item = page.locator('.review-item').filter({ hasText: `Líná ${tag}` });
  await item.getByRole('button', { name: `More actions: review by Firma ${tag}` }).click();
  await page.getByRole('button', { name: `Report the review by Firma ${tag}` }).click();
  const dlg = page.getByRole('dialog', { name: `Report the review by Firma ${tag}` });
  await expect(dlg).toContainText('When three different people report a review, it is hidden from everyone but whoever wrote it');
  await dlg.getByText('Inappropriate or offensive').click();
  await dlg.getByRole('button', { name: 'Send report' }).click();
  await expect(toastText(page, "Thanks. Your report went to Gigvanta's moderators.")).toBeVisible();
  const [mine] = await restAs(viewer, 'GET', `reports?select=target_kind,target_id&reporter_id=eq.${viewer.id}`);
  expect(mine).toEqual({ target_kind: 'review', target_id: review.id });

  // The person it is about reports it from her own profile.
  await signInPage(page, worker);
  await page.goto('/#/me');
  const own = page.locator('.review-item').filter({ hasText: `Líná ${tag}` });
  await own.getByRole('button', { name: `More actions: review by Firma ${tag}` }).click();
  await page.getByRole('button', { name: `Report the review by Firma ${tag}` }).click();
  const dlg2 = page.getByRole('dialog', { name: `Report the review by Firma ${tag}` });
  await dlg2.getByText('Unsafe or unsuitable for young people').click();
  await dlg2.getByRole('button', { name: 'Send report' }).click();
  await expect(toastText(page, "Thanks. Your report went to Gigvanta's moderators.")).toBeVisible();

  // A third report hides it: gone from her profile, its rating no longer counted.
  const third = await signUpApi({ role: 'worker', age: 20, name: `Eva ${tag}` });
  await restAs(third, 'POST', 'reports', { target_kind: 'review', target_id: review.id, reason: 'Something else' });
  await page.goto(`/#/profile/${worker.id}`);
  await expect(page.getByRole('list', { name: 'Statistics' })).toContainText('No ratings yet');
  await expect(page.getByRole('button', { name: 'Reviews (0)' })).toBeVisible();
});

test('the writer of a review has no Report on it, and signed out there is nothing to press', async ({ page, tag }) => {
  // An adult: signed-out visitors never see the profile of anyone under 18 (20261224100000_minor_privacy.sql).
  const { employer, worker } = await reviewed(tag, `Dobrá práce ${tag}`, 19);
  await page.goto(`/#/profile/${worker.id}`);
  await page.getByRole('button', { name: 'Reviews (1)' }).click();
  const item = page.locator('.review-item').filter({ hasText: `Dobrá práce ${tag}` });
  await expect(item).toBeVisible();
  await expect(item.getByRole('button')).toHaveCount(0);
  await signInPage(page, employer);
  await page.goto(`/#/profile/${worker.id}`);
  await page.getByRole('button', { name: 'Reviews (1)' }).click();
  await expect(page.locator('.review-item').filter({ hasText: `Dobrá práce ${tag}` }).getByRole('button')).toHaveCount(0);
});

test('a moderator sees a reported review, whom it is about, and upholds the reports', async ({ page, tag }) => {
  const { worker, review } = await reviewed(tag, `Hrozná ${tag}`);
  await reportThriceApi('review', review.id, 'Inappropriate or offensive');
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` }));
  await signInPage(page, mod);
  await page.goto('/#/moderation/reports');
  const card = page.getByRole('article').filter({ hasText: `Hrozná ${tag}` });
  await expect(card.getByRole('heading', { level: 3 })).toHaveText('Review');
  await expect(card).toContainText('1/5');
  await expect(card).toContainText('Hidden now');
  await expect(card.getByRole('link', { name: 'See whom it is about' })).toHaveAttribute('href', `#/profile/${worker.id}`);
  await card.getByRole('button', { name: 'Uphold' }).click();
  await expect(card).toHaveCount(0);
  const [row] = await serviceRest('GET', `reviews?select=hidden&id=eq.${review.id}`);
  expect(row.hidden).toBe(true);
  await page.goto('/#/moderation/log');
  await expect(page.locator('.mod-log li').filter({ hasText: 'Reports: upheld' }).first()).toContainText('Review');
});

test('an admin deletes a review from the profile; its writer is told', async ({ page, tag }) => {
  const { employer, worker, review } = await reviewed(tag, `Urážka ${tag}`);
  const admin = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Admin ${tag}` }));
  await signInPage(page, admin);
  await page.goto(`/#/profile/${worker.id}`);
  await page.getByRole('button', { name: 'Reviews (1)' }).click();
  const item = page.locator('.review-item').filter({ hasText: `Urážka ${tag}` });
  await item.getByRole('button', { name: `More actions: review by Firma ${tag}` }).click();
  await page.getByRole('button', { name: `Delete as moderator: review by Firma ${tag}` }).click();
  const dlg = page.getByRole('dialog', { name: 'Delete this review?' });
  await dlg.getByRole('textbox').fill('Urážka mladistvé');
  await dlg.getByRole('button', { name: 'Delete' }).click();
  await expect(toastText(page, 'Review deleted. Whoever wrote it was told.')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Reviews (0)' })).toBeVisible();
  const [row] = await serviceRest('GET', `reviews?select=deleted&id=eq.${review.id}`);
  expect(row.deleted).toBe(true);

  await signInPage(page, employer);
  await page.goto('/#/notifications');
  await expect(page.getByText(`A Gigvanta moderator removed your review “Urážka ${tag}”. Reason: Urážka mladistvé`)).toBeVisible();
});

test('the worker cancels work under way with a reason; the employer reads it', async ({ page, tag }) => {
  const { employer, worker, name, job, app } = await started(tag);
  await signInPage(page, worker);
  await page.goto('/#/applications');
  const row = page.getByRole('article', { name: `Pečení ${tag}` });
  await row.getByRole('button', { name: 'Cancel work' }).click();
  const dlg = page.getByRole('dialog', { name: 'Cancel the work?' });
  await expect(dlg).toContainText(`You're cancelling the work on “Pečení ${tag}”. No payment is recorded`);
  await dlg.getByLabel('Reason (optional)').fill('Onemocněl jsem');
  await dlg.getByRole('button', { name: 'Cancel the work' }).click();
  await expect(toastText(page, 'The work is cancelled. The other side was told.')).toBeVisible();
  await expect(row).toContainText('Cancelled');
  await expect(row).toContainText('You cancelled this work. Reason: Onemocněl jsem');
  await expect(row.getByRole('button', { name: 'Cancel work' })).toHaveCount(0);
  expect(await restAs(worker, 'GET', `transactions?select=id&application_id=eq.${app.id}`)).toEqual([]);
  // The job's page says where the application stands.
  await page.goto(`/#/job/${job.id}`);
  await expect(page.locator('.apply-state').first()).toHaveText('Work cancelled');

  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  const ap = page.getByRole('article', { name });
  await expect(ap).toContainText('Cancelled by the worker. Reason: Onemocněl jsem');
  await expect(ap.getByRole('button', { name: `Review ${name}` })).toHaveCount(0);
  await page.goto('/#/notifications');
  await expect(page.getByText(`${name} cancelled the work on “Pečení ${tag}”. Reason: Onemocněl jsem`)).toBeVisible();
});

test('the employer cancels work under way; the worker is told', async ({ page, tag }) => {
  const { employer, worker, name, job } = await started(tag);
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  const ap = page.getByRole('article', { name });
  await ap.getByRole('button', { name: `Cancel work with ${name}` }).click();
  const dlg = page.getByRole('dialog', { name: 'Cancel the work?' });
  await expect(dlg).toContainText(`and ${name} is told`);
  await dlg.getByRole('button', { name: 'Keep it' }).click();
  await expect(ap).toContainText('In progress');
  await ap.getByRole('button', { name: `Cancel work with ${name}` }).click();
  await page.getByRole('dialog', { name: 'Cancel the work?' }).getByRole('button', { name: 'Cancel the work' }).click();
  await expect(toastText(page, 'The work is cancelled. The other side was told.')).toBeVisible();
  await expect(ap).toContainText('You cancelled this work.');

  await signInPage(page, worker);
  await page.goto('/#/notifications');
  await expect(page.getByText(`The employer cancelled the work on “Pečení ${tag}”.`)).toBeVisible();
});

test('a reason is refused across a block, and the work is cancelled without one', async ({ page, tag }) => {
  const { employer, worker, name, job, app } = await started(tag);
  await blockApi(worker, employer);
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  const ap = page.getByRole('article', { name });
  await ap.getByRole('button', { name: `Cancel work with ${name}` }).click();
  const dlg = page.getByRole('dialog', { name: 'Cancel the work?' });
  const reason = dlg.getByLabel('Reason (optional)');
  await reason.fill('Zavolej mi na 777 123 456');
  await dlg.getByRole('button', { name: 'Cancel the work' }).click();
  await expect(dlg).toContainText("You can't write to this person, so the work can only be cancelled without a reason.");
  await expect(reason).toBeFocused();
  expect((await serviceRest('GET', `applications?select=status&id=eq.${app.id}`))[0].status).toBe('in_progress');
  await reason.fill('');
  await dlg.getByRole('button', { name: 'Cancel the work' }).click();
  await expect(toastText(page, 'The work is cancelled. The other side was told.')).toBeVisible();
  const [row] = await serviceRest('GET', `applications?select=status,cancel_reason,cancelled_by&id=eq.${app.id}`);
  expect(row).toEqual({ status: 'cancelled', cancel_reason: null, cancelled_by: 'employer' });
});

test('before the job\'s first day there is no Start job, and the day is named', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const name = `Jan ${tag}`;
  const worker = await signUpApi({ role: 'worker', age: 20, name });
  const start = new Date(Date.now() + 5 * 864e5).toISOString().slice(0, 10);
  const job = await newJobApi(employer, { title: `Brigáda ${tag}`, schedule_kind: 'once', start_date: start });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  const ap = page.getByRole('article', { name });
  await expect(ap).toContainText(/The job starts on .+\. You can start it from that day\./);
  await expect(ap.getByRole('button', { name: `Start job with ${name}` })).toHaveCount(0);
  await expect(ap.getByRole('button', { name: `Reject ${name}` })).toBeVisible();
});
