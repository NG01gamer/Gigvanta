// A new employer's first listing waits for a moderator
// (supabase/migrations/20261229000100_listing_review.sql): the employer sees
// "Waiting for review" in My jobs and on the job page, workers don't see the job,
// and a moderator approves it, or declines it with a reason the employer reads.
//
// The review is off on the test stack (fixtures.mjs: trusted_after 0), so the
// held job is written as a new employer's would be: with the service key,
// review_state 'pending'.
import { test, expect, signUpApi, signInPage, newJobBody, makeModerator, restAs, serviceRest } from './fixtures.mjs';

async function heldJob(tag, fields = {}) {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Nová firma ${tag}` });
  const title = `Pomoc na zahradě ${tag}`;
  const rows = await serviceRest('POST', 'jobs', { ...newJobBody({ title, ...fields }), employer_id: employer.id,
                                                   status: 'open', review_state: 'pending' });
  return { employer, job: rows[0], title };
}

async function moderator(tag) {
  return makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` }));
}

test('the employer sees a held job as waiting; nobody else finds it', async ({ page, tag }) => {
  // For adults: held only as a new employer's first job.
  const { employer, job, title } = await heldJob(tag, { min_age: 18 });

  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.getByRole('article').filter({ hasText: title })).toHaveCount(0);

  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  const row = page.getByRole('article').filter({ hasText: title });
  await expect(row).toContainText('Waiting for review');
  await expect(row).toContainText('checks a new employer\'s listings, and bigger changes to their first approved one');
  // The group doesn't say "visible to workers" while none of its jobs is approved.
  const open = page.getByRole('region', { name: /^Open/ });
  await expect(open).toContainText('Waiting for a moderator; nobody else sees them yet.');
  await expect(open).not.toContainText('Visible to workers');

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
  // Open to 15-year-olds with "2 h" as its own schedule details: marked for the moderator.
  await expect(card).toContainText('Under 18, schedule in own words');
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

// 20261229000600_review_followups.sql: a job for people under 18 whose schedule details are the
// employer's own words waits for a moderator whoever posts it. The employer is told that reason,
// not "a new employer's first job", and Post a job says so before Publish.
test('a held job for under-18s in the employer\'s own words gives that reason', async ({ page, tag }) => {
  const { employer, job, title } = await heldJob(tag, { schedule_kind: 'flexible', duration: 'Sobota dopoledne, asi 3 hodiny' });
  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  const row = page.getByRole('article').filter({ hasText: title });
  await expect(row).toContainText('checks every job for people under 18 whose schedule is described in your own words');
  await expect(row).not.toContainText('new employer\'s listings');
  await page.goto(`/#/job/${job.id}`);
  const status = page.getByRole('status').filter({ hasText: 'Waiting for review' });
  await expect(status).toContainText('every job for people under 18 whose schedule is described in your own words');

  // Post a job: the default age (15+) and Flexible show the note; 18+ hides it.
  await page.goto('/#/post-job');
  const note = page.locator('.review-note');
  await expect(note).toBeHidden();
  await page.getByLabel(/Flexible/).check();
  await page.getByLabel('Schedule details').fill('Sobota dopoledne, asi 3 hodiny');
  await expect(note).toBeVisible();
  await expect(note).toContainText('a Gigvanta moderator checks it before anyone else sees it');
  await page.getByLabel('Minimum age').selectOption('18');
  await expect(note).toBeHidden();
});

// Edit job says what a save does to a job a moderator hasn't approved, and to an approved listing
// whose bigger changes send it back (rpc/my_listing_change_rechecked,
// 20261229000600_review_followups.sql): not "Changes show up in Find work as soon as you save them".
test('edit job tells a held job and a first approved listing what a save does', async ({ page, tag }) => {
  const { employer, job } = await heldJob(tag, { min_age: 18 });
  await signInPage(page, employer);
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'Edit job' })).toBeVisible();
  await expect(page.locator('.post-job > .lede')).toHaveText('This job waits for a Gigvanta moderator, so nobody else sees it yet. '
    + 'Your changes are checked with it.');
  await expect(page.getByText('as soon as you save them')).toHaveCount(0);

  await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { review_state: 'declined', review_reason: 'Doplňte popis.' });
  await page.reload();
  await expect(page.locator('.post-job > .lede')).toContainText('Saving your changes sends it back for review.');

  // Approved: live at once, unless the server says a bigger change sends it back.
  await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { review_state: 'approved', review_reason: null });
  await page.reload();
  await expect(page.locator('.post-job > .lede')).toHaveText('Changes show up in Find work as soon as you save them.');
  await expect(page.locator('.change-note')).toHaveCount(0);
  await page.route('**/rest/v1/rpc/my_listing_change_rechecked', (route) =>
    route.fulfill({ status: 200, contentType: 'application/json', body: 'true' }));
  await page.reload();
  await expect(page.locator('.post-job > .lede')).toHaveText('Small fixes show up in Find work as soon as you save them.');
  await expect(page.locator('.change-note')).toHaveText(/^Until another of your approved listings is on Gigvanta, a bigger change/);
  await expect(page.locator('.change-note')).toContainText('Fixing a typo keeps it live.');
});
