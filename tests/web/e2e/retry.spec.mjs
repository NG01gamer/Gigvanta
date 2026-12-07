// "Try again" on a screen that couldn't load draws the screen again, without a
// reload, and puts focus on the new screen's heading.
import { test, expect, signUpApi, signInPage } from './fixtures.mjs';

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
