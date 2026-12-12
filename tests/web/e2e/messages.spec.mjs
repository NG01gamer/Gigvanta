// Messages with the app's youth-safety rules (docs/web/ui-reference.md §5.14).
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, serviceRest, conversationApi, messageApi,
         stubThirdParties } from './fixtures.mjs';

const MINOR_CONTACT = 'To keep young people safe, adults can only start a chat with someone under 18 who applied to one of their jobs or wrote to them first.';
const RESTRICTED = "Several people reported this account, so it can't message anyone under 18 until a Gigvanta moderator has reviewed the reports.";
const RATE_LIMIT = "You're sending a lot in a short time. Wait a little and try again.";
const NOTE_MINOR = "You're chatting with an adult. Keep it about the job and on Gigvanta: don't share your address, photos or other apps, never pay anything, meet only in public, and tell a parent or another adult you trust. If anything feels wrong, use Report or Block above.";
const NOTE_ADULT = "You're chatting with someone under 18. Keep it about the job and on Gigvanta, and don't ask for their phone, address, photos or other apps. An account several people report can't message anyone under 18.";
const RECEIVED_MINOR = 'This message has contact details or a link. Keep talking here on Gigvanta, and report it if someone asks you to move to another app or meet alone.';
const COMPOSER_ADULT = 'Careful: this has a phone number, email or link. Please keep chats with people under 18 on Gigvanta.';

const composer = (page) => page.getByRole('textbox', { name: 'Write a message' });

test("adult can't start a chat with a minor who didn't apply", async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const minor = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  await signInPage(page, employer);
  await page.goto(`/#/profile/${minor.id}`);
  // Under 18, so private from the start: "Eva T.".
  await expect(page.getByRole('heading', { level: 1, name: 'Eva T.' })).toBeVisible();
  await page.getByRole('button', { name: 'Message', exact: true }).click();
  await expect(page.locator('.toast-danger')).toHaveText(MINOR_CONTACT);
  await expect(page).toHaveURL(new RegExp(`#/profile/${minor.id}$`));
  const [a, b] = [employer.id, minor.id].sort();
  expect(await serviceRest('GET', `conversations?select=id&user_a=eq.${a}&user_b=eq.${b}`)).toEqual([]);
});

test('refused new chat asks contact_check for the reason', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  await signInPage(page, employer);
  let checks = 0;
  await page.route('**/rest/v1/rpc/contact_check', (route) => {
    checks += 1;
    route.fulfill({ status: 200, contentType: 'application/json',
                    body: JSON.stringify({ refusal: checks === 1 ? null : 'restricted' }) });
  });
  await page.route('**/rest/v1/conversations', (route) => (route.request().method() === 'POST'
    ? route.fulfill({ status: 403, contentType: 'application/json', body: '[]' })
    : route.continue()));
  await page.goto(`/#/profile/${worker.id}`);
  await page.getByRole('button', { name: 'Message', exact: true }).click();
  await expect(page.locator('.toast-danger')).toHaveText(RESTRICTED);
  expect(checks).toBe(2);
  await expect(page.locator('.toast-danger')).not.toContainText('[]');
});

test('refused message stays in the composer', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  const conv = await conversationApi(worker, employer);
  await signInPage(page, worker);
  await page.route('**/rest/v1/messages', (route) => (route.request().method() === 'POST'
    ? route.fulfill({ status: 429, contentType: 'application/json',
                      body: JSON.stringify({ code: 'PT429', hint: 'rate_limit', message: "You're sending a lot in a short time. Wait a little and it will go through.", details: 'message' }) })
    : route.continue()));
  await page.goto(`/#/messages/${conv.id}`);
  await composer(page).fill('Ahoj');
  await page.getByRole('button', { name: 'Send' }).click();
  await expect(page.getByText(RATE_LIMIT)).toBeVisible();
  await expect(composer(page)).toHaveValue('Ahoj');
  await page.reload();
  await expect(composer(page)).toHaveValue('Ahoj');
  expect(await serviceRest('GET', `messages?select=id&conversation_id=eq.${conv.id}`)).toEqual([]);
});

test('an unsent draft never reaches the next account in the same tab', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const minor = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  const job = await newJobApi(employer, { title: `Draft job ${tag}` });
  await applyApi(minor, job);
  const conv = await conversationApi(minor, employer, job);
  const secret = 'my home address is Secret Street 5, call me 777123456';
  await signInPage(page, minor);
  await page.goto(`/#/messages/${conv.id}`);
  await composer(page).fill(secret);
  await page.reload();
  await expect(composer(page)).toHaveValue(secret); // kept for the same person
  await page.goto('/#/settings');
  await page.getByRole('button', { name: 'Sign out', exact: true }).click();
  await expect(page).not.toHaveURL(/#\/settings/);
  expect(await page.evaluate(() => Object.keys(sessionStorage).filter((k) => k.startsWith('gv.draft.')))).toEqual([]);
  await signInPage(page, employer);
  await page.goto(`/#/messages/${conv.id}`);
  await expect(composer(page)).toBeVisible();
  await expect(composer(page)).toHaveValue('');
});

test('signing out in one tab forgets the drafts in the other open tabs', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  const conv = await conversationApi(worker, employer);
  await signInPage(page, worker);
  await page.goto(`/#/messages/${conv.id}`);
  await composer(page).fill('my home address is Secret Street 5');
  const drafts = (p) => p.evaluate(() => Object.keys(sessionStorage).filter((k) => k.startsWith('gv.draft.')));
  expect(await drafts(page)).toHaveLength(1);

  const other = await page.context().newPage();
  await other.goto('/#/settings');
  await other.getByRole('button', { name: 'Sign out', exact: true }).click();
  await expect(other).not.toHaveURL(/#\/settings/);
  await expect.poll(() => drafts(page)).toEqual([]);
  await expect(page).toHaveURL(/#\/sign-in/);
  await other.close();
});

test('a tab that was on another site during a sign-out elsewhere forgets its drafts when it comes back', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  const conv = await conversationApi(worker, employer);
  await signInPage(page, worker);
  await page.goto(`/#/messages/${conv.id}`);
  await composer(page).fill('secret draft text');
  const drafts = (p) => p.evaluate(() => Object.keys(sessionStorage).filter((k) => k.startsWith('gv.draft.')));
  expect(await drafts(page)).toHaveLength(1);
  // Another site: this tab hears nothing from the sign-out below.
  await page.goto(page.url().replace('127.0.0.1', 'localhost'));
  const other = await page.context().newPage();
  await other.goto('/#/settings');
  await other.getByRole('button', { name: 'Sign out', exact: true }).click();
  await expect(other).not.toHaveURL(/#\/settings/);
  await page.goBack();
  await expect(page).toHaveURL(/127\.0\.0\.1/);
  await expect.poll(() => drafts(page)).toEqual([]);
  await expect(page).toHaveURL(/#\/sign-in/); // signed out here too: the chat and its box are gone
  // The same person signing in again finds no draft either.
  await signInPage(page, worker);
  await page.goto(`/#/messages/${conv.id}`);
  await expect(composer(page)).toHaveValue('');
  await other.close();
});

test('a draft left by an expired session stays with its own account', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  const conv = await conversationApi(worker, employer);
  await signInPage(page, worker);
  await page.goto(`/#/messages/${conv.id}`);
  await composer(page).fill('Ahoj, mam cas v sobotu');
  // The session disappears without a sign-out (for example a refused refresh).
  await page.evaluate(() => localStorage.removeItem('gv.session'));
  await signInPage(page, employer);
  await page.goto(`/#/messages/${conv.id}`);
  await expect(composer(page)).toBeVisible();
  await expect(composer(page)).toHaveValue('');
  await signInPage(page, worker);
  await page.goto(`/#/messages/${conv.id}`);
  await expect(composer(page)).toHaveValue('Ahoj, mam cas v sobotu');
});

test.describe('the minor is watched with a fake clock', () => {
  test.use({ clock: true });

  test('safety note and contact warning in an adult–minor chat', async ({ page, browser, tag, baseURL }) => {
    const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
    const minor = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
    const job = await newJobApi(employer, { title: `Hlídání psa ${tag}` });
    await applyApi(minor, job);

    // The employer starts the chat from the minor's profile (she applied, so it's allowed).
    const ctx = await browser.newContext({ viewport: { width: 360, height: 740 }, baseURL });
    await stubThirdParties(ctx);
    const boss = await ctx.newPage();
    await signInPage(boss, employer);
    await boss.goto(`/#/profile/${minor.id}`);
    await boss.getByRole('button', { name: 'Message', exact: true }).click();
    await expect(boss).toHaveURL(/#\/messages\/[0-9a-f-]{36}$/);
    const convId = boss.url().split('/').pop();
    await expect(boss.getByRole('note')).toHaveText(NOTE_ADULT);

    // The minor opens the (empty) thread first.
    await signInPage(page, minor);
    await page.goto(`/#/messages/${convId}`);
    await expect(page.getByRole('note')).toHaveText(NOTE_MINOR);
    await expect(page.getByText('No messages yet')).toBeVisible();

    // The adult types a phone number: the composer warns before it is sent.
    await composer(boss).fill('zavolej mi 777123456');
    await expect(boss.getByText(COMPOSER_ADULT)).toBeVisible();
    await boss.getByRole('button', { name: 'Send' }).click();
    await expect(composer(boss)).toHaveValue('');
    await expect(boss.getByText('Message sent')).toBeAttached();
    await expect(boss.getByRole('listitem').filter({ hasText: 'zavolej mi 777123456' })).toBeVisible();
    // Their own message has no Report and no warning.
    await expect(boss.getByRole('button', { name: /^Report message/ })).toHaveCount(0);
    await ctx.close();

    // Polling picks it up on the minor's side, with the warning under it.
    await page.clock.fastForward('00:21');
    const msg = page.getByRole('listitem').filter({ hasText: 'zavolej mi 777123456' });
    await expect(msg).toBeVisible();
    await expect(msg).toContainText(RECEIVED_MINOR);
    await expect(msg.getByRole('button', { name: `Report message from Firma ${tag}: zavolej mi 777123456` })).toBeVisible();
  });
});

test('inbox lists chats with unread counts, search and reading clears them', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const other = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Sekání trávy ${tag}` });
  await applyApi(worker, job);
  const c1 = await conversationApi(employer, worker, job);
  await messageApi(employer, c1, `Dobrý den ${tag}`);
  await messageApi(employer, c1, 'Můžete v sobotu?');
  const c2 = await conversationApi(worker, other);
  await messageApi(worker, c2, 'Ahoj');

  await signInPage(page, worker);
  const bar = page.getByRole('navigation', { name: 'Main' }).filter({ visible: true });
  await expect(bar.getByRole('link', { name: 'Messages, 2 unread' })).toBeVisible();
  await bar.getByRole('link', { name: 'Messages, 2 unread' }).click();
  await expect(page).toHaveURL(/#\/messages$/);
  await expect(page.getByRole('heading', { level: 1, name: 'Messages' })).toBeFocused();
  const rows = page.locator('.inbox-list > li');
  await expect(rows).toHaveCount(2);
  await expect(rows.nth(0)).toContainText(`Rodina ${tag}`); // newest first
  await expect(rows.nth(1)).toContainText(`Firma ${tag}`);
  await expect(rows.nth(1)).toContainText(`About Sekání trávy ${tag}`);
  await expect(rows.nth(1)).toContainText('Můžete v sobotu?');
  await expect(rows.nth(1)).toContainText('2 unread');

  const search = page.getByRole('searchbox', { name: 'Search conversations' });
  await search.fill('nikdo-takovy');
  await expect(page.getByText('No conversations match “nikdo-takovy”.')).toBeVisible();
  await search.fill(`Sekání`);
  await expect(rows).toHaveCount(1);

  await rows.nth(0).getByRole('link').click();
  await expect(page).toHaveURL(new RegExp(`#/messages/${c1.id}$`));
  await expect(page.getByRole('link', { name: `Firma ${tag}` })).toHaveAttribute('href', `#/profile/${employer.id}`);
  await expect(page.getByRole('link', { name: `Sekání trávy ${tag}` })).toHaveAttribute('href', `#/job/${job.id}`);
  await expect(page.getByRole('list', { name: `Conversation with Firma ${tag}` }).getByRole('listitem')).toHaveCount(2);
  await expect(page.getByRole('note')).toHaveCount(0); // two adults: no safety note
  await expect(bar.getByRole('link', { name: 'Messages' })).toBeVisible();
  await expect(bar.getByRole('link', { name: /unread/ })).toHaveCount(0);
  expect(await serviceRest('GET', `messages?select=read&conversation_id=eq.${c1.id}&read=eq.false`)).toEqual([]);

  // Back to the inbox: no unread badge on that row any more.
  await page.getByRole('link', { name: 'Back to the inbox' }).click();
  await expect(rows.filter({ hasText: `Firma ${tag}` })).not.toContainText('unread');
});

test('reporting a message hides it, and a worker can message the employer from the job page', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Mytí oken ${tag}` });
  await signInPage(page, worker);
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: 'Message employer' }).click();
  await expect(page).toHaveURL(/#\/messages\/[0-9a-f-]{36}$/);
  const convId = page.url().split('/').pop();
  expect(await serviceRest('GET', `conversations?select=job_id&id=eq.${convId}`)).toEqual([{ job_id: job.id }]);

  await messageApi(employer, { id: convId }, `Pošlete zálohu ${tag}`);
  await page.reload();
  const msg = page.getByRole('listitem').filter({ hasText: `Pošlete zálohu ${tag}` });
  await msg.getByRole('button', { name: /^Report message from/ }).click();
  const dlg = page.getByRole('dialog', { name: 'Report this message' });
  await dlg.getByRole('radio', { name: 'Scam, or asks me to pay money' }).check();
  await dlg.getByRole('button', { name: 'Send report' }).click();
  await expect(msg).toHaveCount(0);
  await page.reload();
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.getByText(`Pošlete zálohu ${tag}`)).toHaveCount(0);
});

test('messages need sign-in', async ({ page }) => {
  await page.goto('/#/messages');
  await expect(page).toHaveURL(/#\/sign-in\?next=/);
});

test('on a wide screen the inbox stays beside the conversation, and Enter sends @desktop', async ({ page, tag }, info) => {
  test.skip(info.project.name !== 'desktop', 'two panes need a wide screen');
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  const conv = await conversationApi(employer, worker);
  await messageApi(employer, conv, `Dobrý den ${tag}`);
  await signInPage(page, worker);
  await page.goto('/#/messages');
  await expect(page.getByRole('heading', { name: 'No conversation open' })).toBeVisible();
  await page.locator('.inbox-list a').filter({ hasText: `Firma ${tag}` }).click();
  await expect(page.getByRole('heading', { level: 1, name: `Firma ${tag}` })).toBeVisible();
  await expect(page.getByRole('heading', { level: 2, name: 'Inbox' })).toBeVisible();
  await expect(page.locator('.inbox-list a[aria-current="page"]')).toContainText(`Firma ${tag}`);
  await composer(page).fill(`Dobrý den, mám čas ${tag}`);
  await composer(page).press('Enter');
  await expect(composer(page)).toHaveValue('');
  await expect(page.getByRole('list', { name: `Conversation with Firma ${tag}` }).getByRole('listitem')).toHaveCount(2);
  // Shift+Enter is a new line, not a send.
  await composer(page).press('Shift+Enter');
  await expect(composer(page)).toHaveValue('\n');
  expect(await serviceRest('GET', `messages?select=body&conversation_id=eq.${conv.id}&sender_id=eq.${worker.id}`))
    .toEqual([{ body: `Dobrý den, mám čas ${tag}` }]);
});

test('opening an unread chat beside the inbox clears its row at once @desktop', async ({ page, tag }, info) => {
  test.skip(info.project.name !== 'desktop', 'two panes need a wide screen');
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  const conv = await conversationApi(employer, worker);
  await messageApi(employer, conv, `Dobrý den ${tag}`);
  await signInPage(page, worker);
  // Marking it read answers after the inbox has loaded (still with the unread count).
  await page.route('**/rest/v1/messages?*', async (route) => {
    if (route.request().method() === 'PATCH') await new Promise((r) => setTimeout(r, 800));
    await route.continue().catch(() => {});
  });
  await page.goto(`/#/messages/${conv.id}`);
  const row = page.locator('.inbox-list a[aria-current="page"]');
  await expect(row).toContainText(`Firma ${tag}`);
  await expect.poll(() => serviceRest('GET', `messages?select=read&conversation_id=eq.${conv.id}`)).toEqual([{ read: true }]);
  // Well before the next inbox poll (20 s), the open chat's row is no longer unread.
  await expect(row).not.toContainText('unread', { timeout: 3000 });
  await expect(row).not.toHaveClass(/inbox-unread/);
  await expect(row.locator('.count-badge')).toHaveCount(0);
});

test('a message over 4000 characters is refused before sending', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  const conv = await conversationApi(worker, employer);
  await signInPage(page, worker);
  await page.goto(`/#/messages/${conv.id}`);
  await composer(page).fill('a'.repeat(4003));
  await expect(page.getByText('Messages can be up to 4000 characters (3 over).')).toBeVisible();
  await page.getByRole('button', { name: 'Send' }).click();
  await expect(composer(page)).toHaveValue('a'.repeat(4003));
  await composer(page).fill('');
  await page.getByRole('button', { name: 'Send' }).click();
  await expect(page.getByText('Write a message first.')).toBeVisible();
  expect(await serviceRest('GET', `messages?select=id&conversation_id=eq.${conv.id}`)).toEqual([]);
});

test('an accepted application has Message employer, which reopens the same chat', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 17 });
  const job = await newJobApi(employer, { title: `Roznáška letáků ${tag}` });
  const app = await applyApi(worker, job);
  await serviceRest('PATCH', `applications?id=eq.${app.id}`, { status: 'accepted' });
  await signInPage(page, worker);
  await page.goto('/#/applications');
  const row = page.getByRole('article', { name: `Roznáška letáků ${tag}` });
  await row.getByRole('button', { name: 'Message employer' }).click();
  await expect(page).toHaveURL(/#\/messages\/[0-9a-f-]{36}$/);
  const first = page.url();
  await expect(page.getByRole('note')).toHaveText(NOTE_MINOR);
  await page.goBack();
  await row.getByRole('button', { name: 'Message employer' }).click();
  await expect(page).toHaveURL(first);
  const [a, b] = [employer.id, worker.id].sort();
  expect(await serviceRest('GET', `conversations?select=job_id&user_a=eq.${a}&user_b=eq.${b}`)).toEqual([{ job_id: job.id }]);
});

test('a tap elsewhere while a chat is being opened wins', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  await signInPage(page, employer);
  let release;
  const held = new Promise((r) => { release = r; });
  let checked = false;
  await page.route('**/rest/v1/rpc/contact_check', async (route) => {
    await held; // a slow network
    checked = true;
    return route.continue();
  });
  await page.goto(`/#/profile/${worker.id}`);
  await page.getByRole('button', { name: 'Message', exact: true }).click();
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  release();
  await expect.poll(() => checked).toBe(true);
  await page.waitForTimeout(800);
  await expect(page).toHaveURL(/#\/jobs$/);
});

