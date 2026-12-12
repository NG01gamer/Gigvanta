// A tab left open across a deploy: a screen whose module can't be imported
// loads the page again, once, and then opens; when it still can't, the screen
// says so (with Try again) and the page isn't loaded again and again.
import { test, expect } from './fixtures.mjs';

const RETRY_TITLE = "This page couldn't be loaded. Please try again.";

test('a screen whose import fails once reloads the page and opens', async ({ page }) => {
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  let failed = 0;
  await page.route('**/js/screens/guide.js*', (route) => {
    if (failed++ === 0) return route.fulfill({ status: 503, contentType: 'text/plain', body: 'deploying' });
    return route.continue();
  });
  let reloads = 0;
  page.on('load', () => { reloads += 1; });
  await page.evaluate(() => { location.hash = '#/guide'; });
  await expect(page.getByRole('heading', { level: 1, name: 'Working at 15–17' })).toBeVisible();
  expect(failed).toBe(2);
  expect(reloads).toBe(1);
  expect(await page.evaluate(() => sessionStorage.getItem('gv.importReload'))).toBe(null);
});

test('a screen that still fails after the reload shows Try again, without reloading again', async ({ page }) => {
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  let tries = 0;
  await page.route('**/js/screens/guide.js*', (route) => {
    tries += 1;
    return route.fulfill({ status: 503, contentType: 'text/plain', body: 'deploying' });
  });
  let reloads = 0;
  page.on('load', () => { reloads += 1; });
  await page.evaluate(() => { location.hash = '#/guide'; });
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  await page.waitForTimeout(500);
  expect(reloads).toBe(1);
  expect(tries).toBe(2);
  // Back up: Try again loads the page again (the browser keeps a failed import
  // for the page), the screen opens, and the note goes, so a later deploy may
  // reload once again.
  await page.unroute('**/js/screens/guide.js*');
  await page.locator('main').getByRole('link', { name: 'Try again' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Working at 15–17' })).toBeVisible();
  expect(reloads).toBe(2);
  expect(await page.evaluate(() => sessionStorage.getItem('gv.importReload'))).toBe(null);
});

test('offline, a screen whose import fails says so and the page stays', async ({ page, context }) => {
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  let reloads = 0;
  page.on('load', () => { reloads += 1; });
  await context.setOffline(true);
  await page.evaluate(() => { location.hash = '#/guide'; });
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  expect(reloads).toBe(0);
  await context.setOffline(false);
});
