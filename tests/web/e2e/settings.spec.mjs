// Settings: hidden categories, private profile, the data download,
// blocked people, password and email, language, theme and deleting the account.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, newJobApi, serviceRest, blockApi, PASSWORD } from './fixtures.mjs';

const signInLink = (page) => page.getByRole('link', { name: 'Sign in', exact: true }).filter({ visible: true }).first();

test('export, hidden categories, block and delete account', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const blocked = await signUpApi({ role: 'employer', age: null, name: `Otravný ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  await newJobApi(employer, { title: `Hlídání králíka ${tag}`, category: 'Pet sitting' });
  await blockApi(worker, blocked);

  await signInPage(page, worker);
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('article').filter({ hasText: `Hlídání králíka ${tag}` })).toBeVisible();

  // 1. Hide Pet sitting.
  await page.goto('/#/settings');
  await expect(page.getByRole('heading', { level: 1, name: 'Settings' })).toBeFocused();
  const hidden = page.getByRole('region', { name: 'Hidden categories' });
  await expect(hidden).toContainText('None hidden');
  await hidden.getByRole('button', { name: 'Hide Pet sitting' }).click();
  await expect(hidden.getByRole('button', { name: 'Hide Pet sitting' })).toHaveAttribute('aria-pressed', 'true');
  await expect(hidden).toContainText('1 hidden');
  await expect.poll(() => serviceRest('GET', `private_details?select=hidden_categories&user_id=eq.${worker.id}`))
    .toEqual([{ hidden_categories: ['Pet sitting'] }]);
  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.locator('[aria-busy="true"]')).toHaveCount(0);
  await expect(page.getByRole('article').filter({ hasText: tag })).toHaveCount(0);
  await page.goto('/#/jobs?cat=pet-sitting');
  await expect(page.getByText("You've hidden Pet sitting")).toBeVisible();

  // 2. Download my data.
  await page.goto('/#/settings');
  const data = page.getByRole('region', { name: 'Download my data' });
  const [download] = await Promise.all([
    page.waitForEvent('download'),
    data.getByRole('button', { name: 'Download' }).click(),
  ]);
  expect(download.suggestedFilename()).toMatch(/^gigvanta-data-\d{4}-\d{2}-\d{2}\.json$/);
  const exported = JSON.parse(readFileSync(await download.path(), 'utf8'));
  expect(exported.format).toBe('gigvanta-export-1');
  expect(exported.account.email).toBe(worker.email);

  // 3. Blocked users: listed, and Unblock removes them.
  const blocks = page.getByRole('region', { name: 'Blocked users' });
  await expect(blocks).toContainText(`Otravný ${tag}`);
  await blocks.getByRole('button', { name: `Unblock Otravný ${tag}` }).click();
  await expect(page.getByRole('status').filter({ hasText: `Unblocked Otravný ${tag}. You'll see their jobs and messages again.` }))
    .toBeVisible();
  await expect(blocks).toContainText('You haven\'t blocked anyone.');
  // The button that had focus is gone: focus lands on the section's heading, not on <body>.
  await expect(blocks.getByRole('heading', { name: 'Blocked users' })).toBeFocused();
  expect(await serviceRest('GET', `blocked_users?select=deleted&blocker_id=eq.${worker.id}`)).toEqual([{ deleted: true }]);

  // 4. Delete the account: a wrong password first, then the right one.
  await page.getByRole('region', { name: 'Delete account' }).getByRole('button', { name: 'Delete account' }).click();
  const dlg = page.getByRole('dialog', { name: 'Delete your account?' });
  await dlg.getByLabel('Your password').fill('not-the-password');
  await dlg.getByLabel('Type DELETE to confirm').fill('DELETE');
  await dlg.getByRole('button', { name: 'Delete account' }).click();
  await expect(dlg.getByText("That password isn't right.")).toBeVisible();
  await dlg.getByLabel('Your password').fill(PASSWORD);
  await dlg.getByLabel('Type DELETE to confirm').fill('delete');
  await dlg.getByRole('button', { name: 'Delete account' }).click();
  await expect(dlg).toHaveCount(0);
  await expect(page.getByText('Your account and everything in it has been deleted.')).toBeVisible();
  await expect(signInLink(page)).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem('gv.session'))).toBeNull();

  await page.goto('/#/sign-in');
  // The home page the deletion went to may still be on its way: wait for Sign in.
  await expect(page.getByRole('heading', { level: 1, name: 'Sign in' })).toBeVisible();
  await page.getByLabel('Email').fill(worker.email);
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(page.getByText("That email and password don't match an account.")).toBeVisible();
});

test('a second category tapped while the first is saving is saved too', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  await signInPage(page, worker);
  // Hold the first save until the second tap has happened.
  let release;
  const held = new Promise((r) => { release = r; });
  let patches = 0;
  await page.route('**/rest/v1/private_details*', async (route) => {
    if (route.request().method() === 'PATCH' && ++patches === 1) await held;
    await route.continue();
  });
  await page.goto('/#/settings');
  const hidden = page.getByRole('region', { name: 'Hidden categories' });
  await hidden.getByRole('button', { name: 'Hide Photography' }).click();
  await expect.poll(() => patches).toBe(1);
  await hidden.getByRole('button', { name: 'Hide Programming' }).click();
  await expect(hidden.getByRole('button', { name: 'Hide Programming' })).toHaveAttribute('aria-pressed', 'true');
  release();
  await expect(hidden).toContainText('2 hidden');
  await expect.poll(() => serviceRest('GET', `private_details?select=hidden_categories&user_id=eq.${worker.id}`))
    .toEqual([{ hidden_categories: ['Programming', 'Photography'] }]);
  // Tapping one back while nothing is saving still works, and a failed save puts the tag back.
  await page.unroute('**/rest/v1/private_details*');
  await page.route('**/rest/v1/private_details*', (route) => (route.request().method() === 'PATCH'
    ? route.fulfill({ status: 500, contentType: 'application/json', body: '{}' }) : route.continue()));
  await hidden.getByRole('button', { name: 'Hide Photography' }).click();
  await expect(page.locator('.toast-danger')).toBeVisible();
  await expect(hidden.getByRole('button', { name: 'Hide Photography' })).toHaveAttribute('aria-pressed', 'true');
  await expect(hidden).toContainText('2 hidden');
});

test('delete account needs DELETE typed', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Ota ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/settings');
  await page.getByRole('region', { name: 'Delete account' }).getByRole('button', { name: 'Delete account' }).click();
  const dlg = page.getByRole('dialog', { name: 'Delete your account?' });
  await dlg.getByLabel('Your password').fill(PASSWORD);
  await dlg.getByLabel('Type DELETE to confirm').fill('smazat');
  await dlg.getByRole('button', { name: 'Delete account' }).click();
  await expect(dlg.getByText('Type DELETE to confirm.')).toBeVisible();
  await dlg.getByRole('button', { name: 'Cancel' }).click();
  expect(await serviceRest('GET', `profiles?select=id&id=eq.${worker.id}`)).toEqual([{ id: worker.id }]);
});

test('private profile, language and theme', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Eva ${tag} Nováková`, private: true });
  await signInPage(page, worker);
  await page.goto('/#/settings');
  await expect(page.getByRole('region', { name: 'Online account' })).toContainText(`Signed in as ${worker.email}.`);

  // A new profile starts private; an adult may make it public (to signed-in members) and private again.
  const priv = page.getByRole('checkbox', { name: 'Private profile' });
  await expect(priv).toBeChecked();
  await expect(page.locator('.account-btn')).toContainText('Eva N.');
  await priv.uncheck();
  await expect(page.getByRole('status').filter({ hasText: 'Your profile is now public.' })).toBeVisible();
  await expect.poll(async () => (await serviceRest('GET', `profiles?select=display_name,private_profile&id=eq.${worker.id}`))[0])
    .toEqual({ display_name: `Eva ${tag} Nováková`, private_profile: false });
  await priv.check();
  await expect(page.getByRole('status').filter({ hasText: 'Your profile is now private.' })).toBeVisible();
  await expect.poll(async () => (await serviceRest('GET', `profiles?select=display_name,private_profile&id=eq.${worker.id}`))[0])
    .toEqual({ display_name: 'Eva N.', private_profile: true });
  await expect(page.locator('.account-btn')).toContainText('Eva N.');

  // Theme: Dark sticks and the header's theme menu agrees.
  await page.getByRole('region', { name: 'Appearance' }).getByLabel('Dark').check();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  expect(await page.evaluate(() => localStorage.getItem('gv.theme'))).toBe('dark');

  // Language: Čeština switches the page. The page is drawn again in the new language, so the
  // radio that was clicked is replaced and its section renamed: click, then check the new page
  // (check() would look for the old radio again under the old section name).
  await page.getByRole('region', { name: 'Language' }).getByLabel('Čeština').click();
  await expect(page.getByRole('heading', { level: 1, name: 'Nastavení' })).toBeVisible();
  await expect(page.locator('html')).toHaveAttribute('lang', 'cs');
  await expect(page.getByRole('region', { name: 'Jazyk' }).getByLabel('Čeština')).toBeChecked();
  await page.getByRole('region', { name: 'Jazyk' }).getByLabel('English').click();
  await expect(page.getByRole('heading', { level: 1, name: 'Settings' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Language' }).getByLabel('English')).toBeChecked();
});

test.describe('czech settings', () => {
  test.use({ locale: 'cs-CZ' });
  test('the Appearance card does not say the same heading twice', async ({ page, tag }) => {
    const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
    await signInPage(page, worker);
    await page.goto('/#/settings');
    const card = page.getByRole('region', { name: 'Vzhled' });
    await expect(card.getByRole('heading', { level: 2 })).toHaveText('Vzhled');
    const names = await card.getByRole('heading').allInnerTexts();
    expect(new Set(names).size).toBe(names.length);
    await expect(card.getByRole('heading', { level: 3 })).toHaveText('Barevný motiv');
    await expect(card.getByRole('group', { name: 'Barevný motiv' })).toBeVisible();
  });
});

test('change password and email', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Ota ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/settings');

  const pw = page.getByRole('region', { name: 'Password' });
  await pw.getByRole('button', { name: 'Change password' }).click();
  const dlg = page.getByRole('dialog', { name: 'Change password' });
  await dlg.getByLabel('Current password').fill('wrong-password-1');
  await dlg.getByLabel('New password', { exact: true }).fill('Nove-heslo-456');
  await dlg.getByLabel('New password again').fill('Nove-heslo-457');
  await dlg.getByRole('button', { name: 'Change password' }).click();
  await expect(dlg.getByText("The two new passwords aren't the same.")).toBeVisible();
  await dlg.getByLabel('New password again').fill('Nove-heslo-456');
  await dlg.getByRole('button', { name: 'Change password' }).click();
  await expect(dlg.getByText("Your current password isn't right.")).toBeVisible();
  await dlg.getByLabel('Current password').fill(PASSWORD);
  await dlg.getByRole('button', { name: 'Change password' }).click();
  await expect(dlg).toHaveCount(0);
  await expect(page.getByText('Password changed. Other computers signed in to your account have to sign in again with the new one.'))
    .toBeVisible();
  // Still signed in, as the same person.
  expect(await page.evaluate(() => window.__gv.whoami())).toBe(worker.id);

  const mail = page.getByRole('region', { name: 'Email', exact: true });
  await expect(mail).toContainText(`You sign in with ${worker.email}.`);
  await mail.getByRole('button', { name: 'Change email' }).click();
  const em = page.getByRole('dialog', { name: 'Change email' });
  await em.getByLabel('New email').fill(worker.email.toUpperCase());
  await em.getByLabel('Your password').fill('Nove-heslo-456');
  await em.getByRole('button', { name: 'Change email' }).click();
  await expect(em.getByText("That's the email you have now.")).toBeVisible();
  const other = await signUpApi({ role: 'employer', age: null, name: `Jiný ${tag}` });
  await em.getByLabel('New email').fill(other.email);
  await em.getByRole('button', { name: 'Change email' }).click();
  await expect(em.getByText("There's already an account with that email.")).toBeVisible();
  const next = `new-${worker.email}`;
  await em.getByLabel('New email').fill(next);
  await em.getByLabel('Your password').fill('wrong-password-2');
  await em.getByRole('button', { name: 'Change email' }).click();
  await expect(em.getByText("Your password isn't right.")).toBeVisible();
  await em.getByLabel('Your password').fill('Nove-heslo-456');
  await em.getByRole('button', { name: 'Change email' }).click();
  await expect(em).toHaveCount(0);
  // The local stack, like production, confirms a new address by email first.
  await expect(page.getByText(`Almost done: open the link we sent to ${next}`)).toBeVisible();
  await expect(mail).toContainText(`You sign in with ${worker.email}.`);
  await expect(mail.getByRole('button', { name: 'Change email' })).toBeFocused();
});

test('changing the password or email sends a new bot check token each try', async ({ page, tag }) => {
  // With Turnstile on in Auth, the password sign-in these dialogs make is refused without a token.
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Ota ${tag}` });
  await signInPage(page, worker);
  const sent = [];
  page.on('request', (r) => {
    if (/\/auth\/v1\/token\?grant_type=password/.test(r.url())) sent.push(r.postDataJSON().gotrue_meta_security);
  });
  await page.goto('/#/settings');
  await page.getByRole('region', { name: 'Password' }).getByRole('button', { name: 'Change password' }).click();
  const dlg = page.getByRole('dialog', { name: 'Change password' });
  await expect(dlg.getByRole('group', { name: "Check that you're not a bot" })).toBeVisible();
  await dlg.getByLabel('Current password').fill('wrong-password-1');
  await dlg.getByLabel('New password', { exact: true }).fill('Nove-heslo-456');
  await dlg.getByLabel('New password again').fill('Nove-heslo-456');
  await dlg.getByRole('button', { name: 'Change password' }).click();
  await expect(dlg.getByText("Your current password isn't right.")).toBeVisible();
  await dlg.getByLabel('Current password').fill(PASSWORD);
  await dlg.getByRole('button', { name: 'Change password' }).click();
  await expect(dlg).toHaveCount(0);

  await page.getByRole('region', { name: 'Email', exact: true }).getByRole('button', { name: 'Change email' }).click();
  const em = page.getByRole('dialog', { name: 'Change email' });
  await expect(em.getByRole('group', { name: "Check that you're not a bot" })).toBeVisible();
  await em.getByLabel('New email').fill(`new-${worker.email}`);
  await em.getByLabel('Your password').fill('Nove-heslo-456');
  await em.getByRole('button', { name: 'Change email' }).click();
  await expect(em).toHaveCount(0);

  expect(sent).toHaveLength(3);
  for (const s of sent) expect(s).toEqual({ captcha_token: expect.stringMatching(/^stub-token-\d+$/) });
  expect(new Set(sent.map((s) => s.captcha_token)).size).toBe(3);
});

test('employers see no worker-only sections, signed out goes to sign-in', async ({ page, tag }) => {
  await page.goto('/#/settings');
  await expect(page).toHaveURL(/#\/sign-in\?next=/);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/settings');
  await expect(page.getByRole('heading', { level: 1, name: 'Settings' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Blocked users' })).toContainText('You haven\'t blocked anyone.');
  await expect(page.getByRole('region', { name: 'Hidden categories' })).toHaveCount(0);
  await expect(page.getByRole('checkbox', { name: 'Private profile' })).toHaveCount(0);
});
