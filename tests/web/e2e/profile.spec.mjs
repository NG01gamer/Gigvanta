// Profiles: your own profile at #/me with Edit profile, and someone
// else's with stats, reviews, Report, Block and Copy link.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, reviewApi, confirmApi,
         blockApi } from './fixtures.mjs';

test('own profile edit', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  await signInPage(page, worker);
  const bar = page.getByRole('navigation', { name: 'Main' }).filter({ visible: true });
  await bar.getByRole('button', { name: 'Me' }).click();
  await page.getByRole('link', { name: 'Profile' }).filter({ visible: true }).click();
  await expect(page).toHaveURL(/#\/me$/);
  // Under 18, the profile starts private: the name others see is "Eva T.".
  await expect(page.getByRole('heading', { level: 1, name: 'Eva T.' })).toBeFocused();
  const about = page.getByRole('region', { name: 'About' });
  await expect(about).toContainText('Add a short bio so employers know what you\'re good at.');
  await expect(page.getByRole('region', { name: 'Reviews' })).toContainText('Finish a job to receive your first rating from an employer.');
  const details = page.getByRole('region', { name: 'Details' });
  await expect(details).toContainText(worker.email);
  await expect(details).toContainText('Your email and phone are not shown on your public profile.');

  await page.getByRole('button', { name: 'Edit profile' }).click();
  const dlg = page.getByRole('dialog', { name: 'Edit profile' });
  await expect(dlg).toContainText('Shown to employers when you apply.');
  await expect(dlg.getByLabel('Full name')).toHaveValue(`Eva ${tag}`);
  await dlg.getByLabel('Bio').fill('Studuji gymnázium');
  await dlg.getByLabel('Skills').fill('matika, angličtina, Matika');
  await dlg.getByLabel('Location').fill('Praha 2');
  await dlg.getByLabel('Phone').fill('+420 777 123 456');
  await dlg.getByRole('button', { name: 'Save' }).click();
  await expect(dlg).toHaveCount(0);
  await expect(page.getByRole('status').filter({ hasText: 'Profile saved.' })).toBeVisible();
  await expect(about).toContainText('Studuji gymnázium');
  await expect(page.getByRole('region', { name: 'Skills' }).getByRole('listitem')).toHaveText(['matika', 'angličtina']);
  await expect(details).toContainText('+420 777 123 456');
  expect(await serviceRest('GET', `profiles?select=bio,skills,location&id=eq.${worker.id}`))
    .toEqual([{ bio: 'Studuji gymnázium', skills: 'matika, angličtina', location: 'Praha 2' }]);

  // A full name over 80 characters is refused before anything is sent.
  await page.getByRole('button', { name: 'Edit profile' }).click();
  await dlg.getByLabel('Full name').fill('E'.repeat(81));
  await dlg.getByRole('button', { name: 'Save' }).click();
  await expect(dlg.getByText('Keep your name to 80 characters or fewer (1 over).')).toBeVisible();
  await expect(dlg.getByLabel('Full name')).toHaveAttribute('aria-invalid', 'true');
  await expect(dlg.getByLabel('Full name')).toBeFocused();

  // A new name shows in the header and on the page, as others see it (private: first name and initial).
  await dlg.getByLabel('Full name').fill(`Eva Nová ${tag}`);
  await dlg.getByRole('button', { name: 'Save' }).click();
  await expect(dlg).toHaveCount(0);
  await expect(page.getByRole('heading', { level: 1, name: 'Eva T.' })).toBeVisible();
  await expect(page.locator('.account-btn')).toContainText('Eva T.');
  expect((await serviceRest('GET', `private_details?select=full_name&user_id=eq.${worker.id}`))[0].full_name)
    .toBe(`Eva Nová ${tag}`);
});

test('other profile shows reviews and blocks', async ({ page, tag, context, baseURL }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  const viewer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const job = await newJobApi(employer, { title: `Stěhování ${tag}` });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'completed');
  await confirmApi(worker, app);
  await reviewApi(employer, job, worker, 4, `Spolehlivý ${tag}`);

  await signInPage(page, viewer);
  await page.goto(`/#/profile/${worker.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Petr ${tag}` })).toBeVisible();
  const stats = page.getByRole('list', { name: 'Statistics' });
  await expect(stats).toContainText('★ 4.0');
  await expect(stats).toContainText('1 review');

  // A worker's tabs: Reviews and Posts.
  const tabs = page.getByRole('group', { name: 'Show on this profile' });
  await expect(tabs.getByRole('button')).toHaveText(['Reviews (1)', 'Posts']);
  const review = page.getByRole('article').filter({ hasText: `Spolehlivý ${tag}` });
  await expect(review).toContainText(`Firma ${tag}`);
  await expect(review).toContainText(`For Stěhování ${tag}`);
  await expect(review.getByRole('img', { name: '4 out of 5 stars' })).toBeVisible();
  await tabs.getByRole('button', { name: 'Posts' }).click();
  await expect(page.getByText(`Petr ${tag} hasn't posted in Community.`)).toBeVisible();

  // Copy link gives the share link the app also writes.
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  await page.getByRole('button', { name: 'Copy link' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Link copied.' })).toBeVisible();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(`${baseURL}#profile-${worker.id}`);

  // Report, then the button says it was reported.
  await page.getByRole('button', { name: 'Report' }).click();
  const rep = page.getByRole('dialog', { name: `Report Petr ${tag}` });
  await rep.getByText('Something else').click();
  await rep.getByRole('button', { name: 'Send report' }).click();
  await expect(rep).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Reported' })).toBeVisible();

  // Block: the profile gives way to the blocked state, with Unblock.
  await page.getByRole('button', { name: 'Block' }).click();
  await page.getByRole('dialog', { name: `Block Petr ${tag}?` }).getByRole('button', { name: 'Block' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'This profile isn\'t available' })).toBeVisible();
  await expect(page.getByText(`You've blocked Petr ${tag}.`)).toBeVisible();
  expect(await serviceRest('GET', `blocked_users?select=deleted&blocker_id=eq.${viewer.id}&blocked_id=eq.${worker.id}`))
    .toEqual([{ deleted: false }]);
  await page.getByRole('button', { name: 'Unblock' }).click();
  await expect(page.getByRole('heading', { level: 1, name: `Petr ${tag}` })).toBeVisible();
  await expect(page.getByRole('heading', { level: 1, name: `Petr ${tag}` })).toBeFocused();
});

test('a profile whose owner blocked you, and an employer\'s tabs', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const viewer = await signUpApi({ role: 'worker', age: 20, name: `Jana ${tag}` });
  await newJobApi(employer, { title: `Venčení ${tag}` });

  await signInPage(page, viewer);
  await page.goto(`/#/profile/${employer.id}`);
  const tabs = page.getByRole('group', { name: 'Show on this profile' });
  await expect(tabs.getByRole('button')).toHaveText(['Open jobs (1)', 'Reviews (0)', 'Posts']);
  await expect(page.getByRole('article').filter({ hasText: `Venčení ${tag}` })).toBeVisible();
  await expect(page.getByRole('list', { name: 'Statistics' })).toContainText('No ratings yet');
  await tabs.getByRole('button', { name: 'Reviews (0)' }).click();
  await expect(page.getByText(`Firma ${tag} hasn't been reviewed yet.`)).toBeVisible();

  await blockApi(employer, viewer);
  await page.reload();
  await expect(page.getByRole('heading', { level: 1, name: 'This profile isn\'t available' })).toBeVisible();
  await expect(page.getByText('You can\'t view this person\'s profile.')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Unblock' })).toHaveCount(0);
});

test('own profile of an employer lists posted jobs', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await newJobApi(employer, { title: `Úklid ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/me');
  await expect(page.getByRole('region', { name: 'About' })).toContainText('Add a short description so workers know who you are.');
  await expect(page.getByRole('region', { name: 'Jobs you have posted' })).toContainText(`Úklid ${tag}`);
  await page.getByRole('button', { name: 'Edit profile' }).click();
  const dlg = page.getByRole('dialog', { name: 'Edit profile' });
  await expect(dlg).toContainText('Shown to workers who view your jobs and messages.');
  await expect(dlg.getByLabel('Name or organisation')).toHaveValue(`Firma ${tag}`);
  await dlg.getByRole('button', { name: 'Cancel' }).click();
});

test('signed out, #/me asks to sign in', async ({ page }) => {
  await page.goto('/#/me');
  await expect(page).toHaveURL(/#\/sign-in\?next=/);
});
