// Help and support (#/support, supabase/migrations/20261229000200_support.sql): the
// footer and the privacy page lead there, a signed-out visitor sends a question with
// an email address (the bot check is the stand-in from fixtures.mjs), a signed-in
// person sends one and later reads the reply, which an admin wrote in Moderation,
// Support and which arrived as a notice. A signed-out sender gets a mailto link, from an
// admin only: a moderator never sees a signed-out request (its sender's age is unknown).
//
// Every signed-out request from the browser comes from one address, so the per
// address limit is widened before each test (not put back after: the two projects run
// this file in two workers at once; test_support.py sets its own limits). The staff
// queue is cleared first: it lists the 200 oldest open requests, and the stack is
// never reset.
import { test, expect, signUpApi, signInPage, makeAdmin, makeModerator, restAs, dbScalar, uniqueEmail, axeCheck }
  from './fixtures.mjs';

test.describe.configure({ mode: 'serial' });

test.beforeAll(() => {
  dbScalar("update private.support_requests set state = 'done', done_at = now() where state = 'new';");
});

test.beforeEach(() => {
  dbScalar('update private.support_settings set anon_per_ip_hour = 1000, anon_per_hour = 100000 where id;');
});

const MESSAGE = 'Dobrý den, nemohu změnit e-mail ve svém účtu. Můžete mi prosím poradit?';

test('the footer and the privacy page lead to the support page @desktop', async ({ page }) => {
  await page.goto('/');
  await page.locator('footer').getByRole('link', { name: 'Help and support', exact: true }).click();
  await expect(page).toHaveURL(/#\/support$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Help and support');
  await expect(page.getByLabel('Your email address')).toBeVisible();
  await axeCheck(page);

  await page.goto('/#/privacy');
  await page.getByRole('link', { name: 'Write to Gigvanta support' }).click();
  await expect(page).toHaveURL(/#\/support\?topic=privacy$/);
  await expect(page.getByLabel('What is it about?')).toHaveValue('privacy');
  await expect(page.locator('main a[href*="github.com"][href$="/issues"]')).toHaveCount(1); // only for code bugs
});

test('a signed-out visitor sends a question; an admin gets a mailto link to answer it', async ({ page, tag }) => {
  await page.goto('/#/support');
  const send = page.getByRole('button', { name: 'Send', exact: true });
  await send.click();
  await expect(page.getByText('Choose what your question is about.')).toBeVisible();
  await page.getByLabel('What is it about?').selectOption('account');
  await page.getByLabel('Your message').fill('Krátce');
  await send.click();
  await expect(page.getByText('Write at least 20 characters, so we know how to help.')).toBeVisible();
  await page.getByLabel('Your message').fill(`${MESSAGE} ${tag}`);
  const email = uniqueEmail();
  await page.getByLabel('Your email address').fill(email);
  await send.click();
  await expect(page.getByRole('status').filter({ hasText: 'Message sent' })).toContainText(email);

  const admin = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Správce ${tag}` }));
  await signInPage(page, admin);
  await page.goto('/#/moderation/support');
  const card = page.getByRole('article').filter({ hasText: tag });
  await expect(card).toContainText('Not signed in');
  await expect(card).toContainText(email);
  await expect(card).toContainText('Bot check not done');
  await expect(card).toContainText('only admins see this request');
  await expect(card).not.toContainText('may be under 18');
  await expect(card.getByRole('link', { name: 'Reply by email' }))
    .toHaveAttribute('href', `mailto:${email}?subject=Gigvanta%20support`);
  await card.getByRole('button', { name: 'Mark resolved' }).click();
  await expect(card).toHaveCount(0);
  await page.goto('/#/moderation/log');
  await expect(page.locator('.mod-log li').filter({ hasText: 'Support: resolved' }).first()).toBeVisible();
});

test('a signed-out safety request from a teen\'s address reaches admins only, marked as maybe under 18', async ({ page, tag }) => {
  const teen = await signUpApi({ role: 'worker', age: 15, name: `Ema ${tag}` });
  await page.goto('/#/support?topic=safety');
  await page.getByLabel('Your message').fill(`Zaměstnavatel chce, abych za ním přišla. ${tag}`);
  await page.getByLabel('Your email address').fill(teen.email);
  await page.getByRole('button', { name: 'Send', exact: true }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Message sent' }))
    .toContainText(`Gigvanta's admins will reply by email to ${teen.email}`);

  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: 'Moderátor Testovací' }));
  await signInPage(page, mod);
  await page.goto('/#/moderation/support');
  await expect(page.getByRole('heading', { level: 2, name: 'Support requests' })).toBeVisible();
  await expect(page.getByRole('article').filter({ hasText: tag })).toHaveCount(0);
  await expect(page.locator('main')).not.toContainText(teen.email);

  const admin = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Správce ${tag}` }));
  await signInPage(page, admin);
  await page.goto('/#/moderation/support');
  const card = page.getByRole('article').filter({ hasText: tag });
  await expect(card).toContainText(teen.email);
  await expect(card.getByRole('note')).toContainText('may be under 18');
  await expect(card.getByRole('link', { name: 'Reply by email' })).toBeVisible();
  await card.getByRole('button', { name: 'Mark resolved' }).click();
  await expect(card).toHaveCount(0);
});

test('when too many signed-out requests arrive at once, the page gives an address to write to', async ({ page, tag }) => {
  // The shared cap (20261229000400_listing_support_checks.sql), answered here as the server would.
  await page.route('**/rest/v1/rpc/submit_support_request', (route) => route.fulfill({
    status: 429, contentType: 'application/json',
    body: JSON.stringify({ code: 'PT429', hint: 'support_busy', details: 'support', message: 'Many requests' }) }));
  await page.route('**/rest/v1/rpc/suspension_contact', (route) => route.fulfill({
    status: 200, contentType: 'application/json', body: JSON.stringify('pomoc@example.org') }));
  await page.goto('/#/support?topic=privacy');
  await page.getByLabel('Your message').fill(`${MESSAGE} ${tag}`);
  await page.getByLabel('Your email address').fill(uniqueEmail());
  await page.getByRole('button', { name: 'Send', exact: true }).click();
  await expect(page.getByRole('alert').filter({ hasText: 'Many requests are arriving right now' }))
    .toContainText('write to us at pomoc@example.org');
});

test('a moderator answers a signed-in person\'s safety question, and the reply arrives as a notice', async ({ page, tag }) => {
  const person = await signUpApi({ role: 'worker', age: 17, name: `Klára ${tag}` });
  await signInPage(page, person);
  await page.goto('/#/support?topic=safety');
  await expect(page.getByLabel('Your email address')).toHaveCount(0);
  await page.getByLabel('Your message').fill(`${MESSAGE} ${tag}`);
  await page.getByRole('button', { name: 'Send', exact: true }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Message sent' })).toBeVisible();
  await expect(page.getByRole('heading', { level: 2, name: 'Your messages' })).toBeVisible();
  await expect(page.locator('.support-item').filter({ hasText: tag })).toContainText('No reply yet.');

  // A moderator sees safety questions (a name the message doesn't contain: a request that names
  // the moderator never reaches them).
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: 'Moderátor Testovací' }));
  await signInPage(page, mod);
  await page.goto('/#/moderation/support');
  const card = page.getByRole('article').filter({ hasText: tag });
  await expect(card).toContainText('Klára T.'); // under 18: the private profile's name
  await card.getByLabel('Reply').fill('Dobrý den, e-mail změníte v Nastavení. Ozvěte se, kdyby to nešlo.');
  await card.getByRole('button', { name: 'Send reply' }).click();
  await expect(card.locator('.support-replies')).toContainText('v Nastavení');

  const notes = await restAs(person, 'GET', 'notifications?kind=eq.support&select=title,body');
  expect(notes).toEqual([{ title: 'Reply from Gigvanta support',
                           body: 'Dobrý den, e-mail změníte v Nastavení. Ozvěte se, kdyby to nešlo.' }]);

  await signInPage(page, person);
  await page.goto('/#/notifications');
  const note = page.getByRole('link', { name: /Reply from Gigvanta support/ }).first();
  await note.click();
  await expect(page).toHaveURL(/#\/support$/);
  await expect(page.locator('.support-item').filter({ hasText: tag })).toContainText('v Nastavení');
});
