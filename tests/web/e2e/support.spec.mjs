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
import { test, expect, signUpApi, signInPage, makeAdmin, makeModerator, restAs, dbScalar, uniqueEmail, axeCheck,
  suspendApi } from './fixtures.mjs';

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
  // From a shared mailbox, never staff's own.
  await expect(card).toContainText('Reply from Gigvanta\'s shared support mailbox, never from your own');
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

test('a moderator answers a signed-in adult\'s question, and the reply arrives as a notice', async ({ page, tag }) => {
  const person = await signUpApi({ role: 'worker', age: 30, name: `Klára ${tag}` });
  await signInPage(page, person);
  await page.goto('/#/support?topic=account');
  await expect(page.getByLabel('Your email address')).toHaveCount(0);
  await page.getByLabel('Your message').fill(`${MESSAGE} ${tag}`);
  await page.getByRole('button', { name: 'Send', exact: true }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Message sent' })).toBeVisible();
  await expect(page.getByRole('heading', { level: 2, name: 'Your messages' })).toBeVisible();
  await expect(page.locator('.support-item').filter({ hasText: tag })).toContainText('No reply yet.');

  // A moderator sees an adult's question that isn't about safety (a name the message doesn't
  // contain: a request that names the moderator never reaches them). Safety questions and anything
  // from someone who may be under 18 are for admins only.
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: 'Moderátor Testovací' }));
  await signInPage(page, mod);
  await page.goto('/#/moderation/support');
  const card = page.getByRole('article').filter({ hasText: tag });
  await expect(card).toContainText('Klára');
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

test('past 200 open requests, staff see how many there are and page on to the rest', async ({ page, tag }) => {
  // 20261229000600_review_followups.sql: mod_support_queue gives queue_total and pages by p_offset,
  // so a request past the first 200 is never silently out of reach. The extra requests are dated
  // later than any other open one, so they sort last and push nobody else's off the first page.
  dbScalar(`insert into private.support_requests (topic, message, email, bot_state, created_at)
            select 'other', 'Request number ' || g || ' ${tag}', 'p' || g || '@example.com', 'unchecked',
                   now() + interval '1 hour' + g * interval '1 second' from generate_series(1, 205) g;`);
  try {
    const admin = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Správce ${tag}` }));
    await signInPage(page, admin);
    await page.goto('/#/moderation/support');
    await expect(page.locator('main .note').filter({ hasText: /Requests 1–200 of \d+ are shown/ })).toBeVisible();
    await expect(page.getByRole('link', { name: 'Previous requests' })).toHaveCount(0);
    await page.getByRole('link', { name: 'Next requests' }).click();
    await expect(page).toHaveURL(/#\/moderation\/support\?from=200$/);
    await expect(page.getByRole('article').filter({ hasText: `Request number 205 ${tag}` })).toBeVisible();
    await expect(page.getByRole('link', { name: 'Previous requests' })).toBeVisible();
    await axeCheck(page);
  } finally {
    dbScalar(`update private.support_requests set state = 'done', done_at = now() where message like '%${tag}';`);
  }
});

test('a suspended adult\'s request is marked, and the reply goes to them in full by email', async ({ page, tag }) => {
  // A suspended account can't sign in to read a reply: an adult's email carries all of it
  // (mod_support_reply, by_email 'full'). A moderator may answer an adult's request that isn't
  // about safety, without seeing the address.
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Firma ${tag}` });
  await restAs(employer, 'POST', 'rpc/submit_support_request',
    { p_topic: 'account', p_message: `Proč mi zmizela nabídka? Prosím o vysvětlení. ${tag}` });
  const admin = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Správce ${tag}` }));
  await suspendApi(admin, employer, 'Opakované porušování pravidel');
  await signInPage(page, admin);
  await page.goto('/#/moderation/support');
  const card = page.getByRole('article').filter({ hasText: tag });
  await expect(card).toContainText('Account suspended');
  await expect(card).toContainText('the reply goes to its email address in full');
  // The email goes by itself: no address, no mailto.
  await expect(card.getByRole('link', { name: 'Reply by email' })).toHaveCount(0);

  await signInPage(page, await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` })));
  await page.goto('/#/moderation/support');
  const modCard = page.getByRole('article').filter({ hasText: tag });
  await expect(modCard).toContainText('Account suspended');
  await expect(modCard).not.toContainText(employer.email);
  await expect(modCard.getByRole('link', { name: 'Reply by email' })).toHaveCount(0);
  const reply = modCard.getByLabel('Reply');
  await expect(reply).toBeVisible();
  await expect(modCard).toContainText('the reply goes in full to its email address');
  await reply.fill('Dobrý den, nabídku jsme skryli, protože porušovala pravidla.');
  await modCard.getByRole('button', { name: 'Send reply' }).click();
  await expect(page.getByText('Reply sent.')).toBeVisible();
  await modCard.getByRole('button', { name: 'Mark resolved' }).click();
  await expect(modCard).toHaveCount(0);
});

test('a suspended teen\'s request is for admins only, and the email says an admin will write', async ({ page, tag }) => {
  const teen = await signUpApi({ role: 'worker', age: 16, name: `Teen ${tag}` });
  await restAs(teen, 'POST', 'rpc/submit_support_request',
    { p_topic: 'account', p_message: `Proč mi zablokovali účet? Prosím o vysvětlení. ${tag}` });
  const admin = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Správce ${tag}` }));
  await suspendApi(admin, teen, 'Opakované porušování pravidel');
  await signInPage(page, admin);
  await page.goto('/#/moderation/support');
  const card = page.getByRole('article').filter({ hasText: tag });
  await expect(card).toContainText('Account suspended');
  await expect(card).toContainText('may be under 18. The email carries no text of the reply');
  await expect(card.getByRole('link', { name: 'Reply by email' }))
    .toHaveAttribute('href', `mailto:${teen.email}?subject=Gigvanta%20support`);
  await expect(card.getByLabel('Reply')).toBeVisible();
  await card.getByRole('button', { name: 'Mark resolved' }).click();
  await expect(card).toHaveCount(0);

  // A moderator doesn't get it at all.
  await signInPage(page, await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` })));
  await page.goto('/#/moderation/support?state=done');
  await expect(page.getByRole('heading', { name: 'Support requests' })).toBeVisible();
  await expect(page.getByRole('article').filter({ hasText: tag })).toHaveCount(0);
});
