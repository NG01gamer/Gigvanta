import { test, expect } from './fixtures.mjs';

test('site loads without errors @desktop', async ({ page }) => {
  await page.goto('/');
  await expect(page).toHaveTitle(/Gigvanta/);
});

test("refused requests don't fail the fixture", async ({ page }) => {
  await page.route('**/rest/v1/public_jobs*', (route) =>
    route.fulfill({ status: 403, contentType: 'application/json', body: '[]' }));
  await page.goto('/');
  // A refused request of the page's own: Chromium logs "Failed to load resource".
  const status = await page.evaluate(() => fetch('/rest/v1/public_jobs?limit=1').then((r) => r.status));
  expect(status).toBe(403);
});

test('an app console error fails the fixture', async ({ page }) => {
  test.fail();
  await page.addInitScript(() => console.error('x'));
  await page.goto('/');
});
