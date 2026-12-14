// A new employer's first listing waits for a moderator
// (supabase/migrations/20261229000100_listing_review.sql): the employer sees
// "Waiting for review" in My jobs and on the job page, workers don't see the job,
// and a moderator approves it, or declines it with a reason the employer reads.
//
// The review is off on the test stack (fixtures.mjs: trusted_after 0), so the
// held job is written as a new employer's would be: with the service key,
// review_state 'pending'.
import { test, expect, signUpApi, signInPage, newJobBody, makeModerator, restAs, serviceRest } from './fixtures.mjs';

async function heldJob(tag) {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Nová firma ${tag}` });
  const title = `Pomoc na zahradě ${tag}`;
  const rows = await serviceRest('POST', 'jobs', { ...newJobBody({ title }), employer_id: employer.id, status: 'open',
                                                   review_state: 'pending' });
  return { employer, job: rows[0], title };
}

async function moderator(tag) {
  return makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` }));
}

test('the employer sees a held job as waiting; nobody else finds it', async ({ page, tag }) => {
  const { employer, job, title } = await heldJob(tag);

  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.getByRole('article').filter({ hasText: title })).toHaveCount(0);

  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  const row = page.getByRole('article').filter({ hasText: title });
  await expect(row).toContainText('Waiting for review');
  await expect(row).toContainText('checks a new employer\'s first job');

  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
  await expect(page.getByRole('status').filter({ hasText: 'Waiting for review' })).toBeVisible();
});

test('a moderator approves a held job and it goes live', async ({ page, tag }) => {
  const { employer, title } = await heldJob(tag);
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation/listings');
  await expect(page.getByRole('heading', { level: 2, name: 'New listings' })).toBeVisible();
  const card = page.getByRole('article').filter({ hasText: title });
  await expect(card).toContainText(`Nová firma ${tag}`);
  await expect(card).toContainText('Not verified');
  await expect(card).toContainText('Member since');
  await card.getByRole('button', { name: `Approve “${title}”` }).click();
  await expect(card).toHaveCount(0);

  await page.goto('/#/moderation/log');
  await expect(page.locator('.mod-log li').filter({ hasText: title }).first()).toContainText('Listing: approved');

  const notes = await restAs(employer, 'GET', 'notifications?kind=eq.listing_review&select=title');
  expect(notes.map((n) => n.title)).toEqual(['Listing approved']);

  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('article').filter({ hasText: title })).toBeVisible();
});

test('a job changed while the moderator reads it is shown again before the decision', async ({ page, tag }) => {
  const { employer, job, title } = await heldJob(tag);
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation/listings');
  const card = page.getByRole('article').filter({ hasText: title });
  await expect(card).toBeVisible();
  // Meanwhile the employer rewrites it (20261229000400_listing_support_checks.sql).
  const changed = `Jiná práce ${tag}`;
  await restAs(employer, 'PATCH', `jobs?id=eq.${job.id}`, { title: changed });
  await card.getByRole('button', { name: `Approve “${title}”` }).click();
  const fresh = page.getByRole('article').filter({ hasText: changed });
  await expect(fresh).toContainText('The employer changed this job while you were reading it.');
  await expect(page.getByRole('article').filter({ hasText: title })).toHaveCount(0);
  const [still] = await serviceRest('GET', `jobs?id=eq.${job.id}&select=review_state`);
  expect(still.review_state).toBe('pending');
  await fresh.getByRole('button', { name: `Approve “${changed}”` }).click();
  await expect(fresh).toHaveCount(0);
  const [now] = await serviceRest('GET', `jobs?id=eq.${job.id}&select=review_state`);
  expect(now.review_state).toBe('approved');
});

test('a decline needs a reason, and the employer reads it', async ({ page, tag }) => {
  const { employer, job, title } = await heldJob(tag);
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation/listings');
  const card = page.getByRole('article').filter({ hasText: title });
  await card.getByRole('button', { name: `Decline “${title}”` }).click();
  await expect(card.getByText('Write a reason the employer will see.')).toBeVisible();
  const reason = `Doplňte prosím, co přesně se bude dělat ${tag}.`;
  await card.getByLabel('Reason for declining').fill(reason);
  await card.getByRole('button', { name: `Decline “${title}”` }).click();
  await expect(card).toHaveCount(0);

  await signInPage(page, employer);
  await page.goto('/#/notifications');
  await expect(page.getByText(reason)).toBeVisible();
  await page.goto('/#/my-jobs');
  const row = page.getByRole('article').filter({ hasText: title });
  await expect(row).toContainText('Not approved');
  await expect(row).toContainText(reason);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('link', { name: 'Edit the job and send it for review again' })).toBeVisible();
});
