// "Try again" on a screen that couldn't load draws the screen again, without a
// reload, and puts focus on the new screen's heading.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, conversationApi, messageApi } from './fixtures.mjs';

const RETRY_TITLE = "This page couldn't be loaded. Please try again.";
const down = (page, pattern) => page.route(pattern,
  (r) => r.fulfill({ status: 503, contentType: 'application/json', body: '{}' }));

for (const [hash, pattern, title] of [
  ['#/notifications', '**/rest/v1/notifications**', 'Notifications'],
  ['#/applications', '**/rest/v1/applications**', 'My applications'],
  ['#/settings', '**/rest/v1/private_details**', 'Settings'],
  ['#/me', '**/rest/v1/private_details**', null],
]) {
  test(`Try again on ${hash} loads it once the server is back`, async ({ page, tag }) => {
    const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
    // Down from the start, so the signed-in profile isn't loaded either for #/settings and #/me.
    await down(page, pattern);
    await signInPage(page, worker);
    await page.goto('/#/jobs');
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    await page.evaluate((h) => { location.hash = h; }, hash);
    await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
    await page.unroute(pattern);
    await page.locator('main').getByRole('link', { name: 'Try again' }).click();
    const h1 = page.getByRole('heading', { level: 1, name: title || `Petr ${tag}` });
    await expect(h1).toBeVisible();
    await expect(h1).toBeFocused();
    await expect(page).toHaveURL(new RegExp(`${hash}$`));
  });
}

test('Try again while still down shows the message again, with focus on it', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  let tries = 0;
  await page.route('**/rest/v1/notifications**', (r) => {
    tries += 1;
    return r.fulfill({ status: 503, contentType: 'application/json', body: '{}' });
  });
  await page.evaluate(() => { location.hash = '#/notifications'; });
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  const before = tries;
  await page.locator('main').getByRole('link', { name: 'Try again' }).click();
  await expect.poll(() => tries).toBeGreaterThan(before);
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeFocused();
});

test('a Ctrl-click on Try again is left to the browser', async ({ page, context, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await down(page, '**/rest/v1/notifications**');
  await page.evaluate(() => { location.hash = '#/notifications'; });
  const link = page.locator('main').getByRole('link', { name: 'Try again' });
  await expect(link).toBeVisible();
  const opened = context.waitForEvent('page');
  await link.click({ modifiers: ['ControlOrMeta'] });
  const tab = await opened;
  await expect(tab).toHaveURL(/#\/notifications$/);
  await tab.close();
});

test("the profile's Try again button puts focus on the screen it draws", async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
  await down(page, '**/rest/v1/private_details**');
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await page.evaluate(() => { location.hash = '#/saved'; });
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  // Still down: the message comes back and is focused, so the failure is heard.
  await page.locator('main').getByRole('button', { name: 'Try again' }).click();
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeFocused();
  await page.unroute('**/rest/v1/private_details**');
  await page.locator('main').getByRole('button', { name: 'Try again' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Saved jobs' })).toBeFocused();
});

test('Try again on the inbox beside an open chat keeps the chat open @desktop', async ({ page, tag }, testInfo) => {
  test.skip(testInfo.project.name !== 'desktop', 'the inbox shows beside a chat only on wide screens');
  const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const conv = await conversationApi(worker, employer);
  await messageApi(employer, conv, `Ahoj ${tag}`);
  await signInPage(page, worker);
  // Only the inbox list fails, not the open chat.
  const inboxList = (url) => url.pathname.endsWith('/rest/v1/conversations') && url.search.includes('last_message_at');
  await down(page, inboxList);
  await page.goto(`/#/messages/${conv.id}`);
  await expect(page.getByText(`Ahoj ${tag}`)).toBeVisible();
  const retry = page.locator('main').getByRole('link', { name: 'Try again' });
  await expect(retry).toHaveAttribute('href', `#/messages/${conv.id}`);
  await page.unroute(inboxList);
  await retry.click();
  await expect(page).toHaveURL(new RegExp(`#/messages/${conv.id}$`));
  await expect(page.getByText(`Ahoj ${tag}`)).toBeVisible();
  await expect(page.getByRole('link', { name: new RegExp(`Rodina ${tag}`) }).first()).toBeVisible();
});

test('Try again on My applications keeps the chosen status', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const job = await newJobApi(employer, { title: `Leták ${tag}` });
  const app = await applyApi(worker, job, 'Ahoj');
  await setStatusApi(employer, app.id, 'accepted');
  await down(page, '**/rest/v1/applications**');
  await signInPage(page, worker);
  await page.goto('/#/applications?status=accepted');
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  const retry = page.locator('main').getByRole('link', { name: 'Try again' });
  await expect(retry).toHaveAttribute('href', '#/applications?status=accepted');
  await page.unroute('**/rest/v1/applications**');
  await retry.click();
  await expect(page.getByRole('heading', { level: 1, name: 'My applications' })).toBeVisible();
  await expect(page).toHaveURL(/#\/applications\?status=accepted$/);
  await expect(page.locator('main [aria-pressed="true"]')).toHaveText(/Accepted/);
});
