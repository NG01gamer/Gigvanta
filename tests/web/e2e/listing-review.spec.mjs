// A new employer's first listing waits for a moderator
// (supabase/migrations/20261229000100_listing_review.sql): the employer sees
// "Waiting for review" in My jobs and on the job page, workers don't see the job,
// and a moderator approves it, or declines it with a reason the employer reads.
//
// The review is off on the test stack (fixtures.mjs: trusted_after 0), so the
// held job is written as a new employer's would be: with the service key,
// review_state 'pending'.
import { test, expect, signUpApi, signInPage, newJobBody, makeModerator, restAs, serviceRest, applyApi, setStatusApi,
  dbScalar } from './fixtures.mjs';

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
  // Open to 15-year-olds: the youth rules as a checklist, and "2 h" as its own schedule details.
  const rules = card.locator('.youth-checklist');
  await expect(rules).toContainText('Open to people under 18: check that the job keeps these rules');
  await expect(rules.getByRole('listitem')).toHaveText(['No work between 22:00 and 06:00.', 'A shift is at most 8 hours.',
    'At most 40 hours in any 7 days.']);
  await expect(card).toContainText('Schedule in the employer\'s own words');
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

// 20261229000600_review_followups.sql: every job open to people under 18 waits for a moderator
// whoever posts it. The employer is told that reason, not "a new employer's first job", and Post a
// job says so before Publish.
test('a held job for under-18s gives that reason', async ({ page, tag }) => {
  const { employer, job, title } = await heldJob(tag, { schedule_kind: 'flexible', duration: 'Sobota dopoledne, asi 3 hodiny' });
  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  const row = page.getByRole('article').filter({ hasText: title });
  await expect(row).toContainText('checks every job open to people under 18 before it is shown in Find work');
  await expect(row).not.toContainText('new employer\'s listings');
  await page.goto(`/#/job/${job.id}`);
  const status = page.getByRole('status').filter({ hasText: 'Waiting for review' });
  await expect(status).toContainText('every job open to people under 18 before it is shown there');
  // Not "only you see this job": people who applied before still see it as it was last approved.
  await expect(status).toContainText('This job isn\'t in Find work for now.');
  await expect(status).not.toContainText('Only you');

  // Post a job: the default age (15+) shows the note whatever the schedule; 18+ hides it.
  await page.goto('/#/post-job');
  const note = page.locator('.review-note');
  await expect(note).toBeVisible();
  await expect(note).toContainText('a Gigvanta moderator checks it before anyone else sees it');
  await page.getByLabel(/Flexible/).check();
  await page.getByLabel('Schedule details').fill('Sobota dopoledne, asi 3 hodiny');
  await expect(note).toBeVisible();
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
  await expect(page.locator('.post-job > .lede')).toHaveText('This job waits for a Gigvanta moderator, so it isn\'t in Find work yet. '
    + 'Your changes are checked with it.');
  await expect(page.getByText('as soon as you save them')).toHaveCount(0);

  await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { review_state: 'declined', review_reason: 'Doplňte popis.' });
  await page.reload();
  await expect(page.locator('.post-job > .lede')).toHaveText('A Gigvanta moderator didn\'t approve this job, so it isn\'t in Find work. '
    + 'Saving your changes sends it back for review.');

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
  await expect(page.locator('.change-note')).toContainText('Fixing a typo keeps it live if a moderator approved it.');
});

// An approved job open to under-18s: any change to its words, schedule or age sends it back
// (rpc/my_listing_change_rechecked is true for it), and Edit job says so, not "small fixes".
test('edit job tells an approved job for under-18s that changes go back to a moderator', async ({ page, tag }) => {
  const { employer, job } = await heldJob(tag, { min_age: 15 });
  await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { review_state: 'approved', review_reason: null });
  await page.route('**/rest/v1/rpc/my_listing_change_rechecked', (route) =>
    route.fulfill({ status: 200, contentType: 'application/json', body: 'true' }));
  await signInPage(page, employer);
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'Edit job' })).toBeVisible();
  await expect(page.locator('.post-job > .lede')).toContainText('the note below says which go back to a Gigvanta moderator');
  await expect(page.locator('.change-note')).toHaveText(/^This job is open to people under 18, so any change to its words, schedule or age/);
  await expect(page.locator('.review-note')).toBeHidden();
});

test('a teen hired on a job keeps Message, Something went wrong and Leave review when an edit sends it back to review',
  async ({ page, tag }) => {
    // Approved by a moderator (private.job_approved keeps that version), then a 16-year-old is hired.
    const { employer, job, title } = await heldJob(tag);
    const mod = await moderator(tag);
    const seen = dbScalar(`select private.listing_version(j) from public.jobs j where j.id = '${job.id}'`);
    await restAs(mod, 'POST', 'rpc/mod_decide_listing', { p_job: job.id, p_decision: 'approve', p_reason: null,
                                                          p_seen: seen });
    const teen = await signUpApi({ role: 'worker', age: 16, name: `Teen ${tag}` });
    const app = await applyApi(teen, job);
    await setStatusApi(employer, app.id, 'accepted');
    await setStatusApi(employer, app.id, 'in_progress');
    // Another teen accepted, not started yet.
    const other = await signUpApi({ role: 'worker', age: 17, name: `Druha ${tag}` });
    const otherApp = await applyApi(other, job);
    await setStatusApi(employer, otherApp.id, 'accepted');
    // The employer adds a word; with the review on (production) the job goes back to a moderator.
    // The test stack runs with it off, so the service key holds it as the trigger would.
    await serviceRest('PATCH', `jobs?id=eq.${job.id}`, { description: `${job.description} Dekujeme ${tag}.`,
                                                          review_state: 'pending' });

    await signInPage(page, teen);
    await page.goto('/#/applications');
    const row = page.locator(`[data-app="${app.id}"]`);
    await expect(row.getByRole('link', { name: title })).toBeVisible();
    await expect(row).toContainText('You see the job as it was last approved.');
    await expect(row).not.toContainText('This job is no longer listed');
    await expect(row.getByRole('button', { name: 'Message employer' })).toBeVisible();

    await page.goto(`/#/job/${job.id}`);
    await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
    await expect(page.getByText('You see the job as it was last approved.')).toBeVisible();
    await expect(page.getByText(`Dekujeme ${tag}`)).toHaveCount(0);

    // The accepted teen keeps it too.
    await signInPage(page, other);
    await page.goto('/#/applications');
    const accepted = page.locator(`[data-app="${otherApp.id}"]`);
    await expect(accepted.getByRole('link', { name: title })).toBeVisible();
    await expect(accepted).toContainText('You see the job as it was last approved.');
    await expect(accepted.getByRole('button', { name: 'Message employer' })).toBeVisible();

    await setStatusApi(employer, app.id, 'completed', 2);
    await signInPage(page, teen);
    await page.goto('/#/applications');
    const done = page.locator(`[data-app="${app.id}"]`);
    await expect(done.getByRole('button', { name: 'Something went wrong' })).toBeVisible();
    await expect(done.getByRole('button', { name: 'Leave review' })).toBeVisible();
  });
