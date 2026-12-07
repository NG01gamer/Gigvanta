import { test, expect } from './fixtures.mjs';

const ID = '3f2504e0-4f89-11d3-9a0c-0305e82c3301';

test('unknown address shows page not found with a way home', async ({ page }) => {
  await page.goto('/#/nope');
  await expect(page.getByRole('heading', { level: 1, name: 'Page not found' })).toBeVisible();
  await expect(page).toHaveTitle('Page not found · Gigvanta');
  await page.getByRole('link', { name: 'Go to the front page' }).click();
  await expect(page).toHaveURL(/#\/$/);
  await expect(page.locator('main h1')).toBeFocused();
});

test('old share links become new addresses', async ({ page }) => {
  await page.goto(`/#job-${ID.toUpperCase()}`);
  await expect(page).toHaveURL(new RegExp(`#/job/${ID}$`));
  await page.goto('/#install');
  await expect(page).toHaveURL(/#\/download$/);
});

test('email link fragments are cleaned and never stored', async ({ page }) => {
  await page.goto('/#access_token=abc&refresh_token=def&expires_in=3600&type=signup');
  await expect(page).toHaveURL(/\/#\/$/);
  await expect(page.locator('main h1')).toBeVisible();
  expect(await page.evaluate(() => JSON.stringify(localStorage))).not.toContain('abc');
  await page.goto('/?code=xyz#/');
  await expect(page).toHaveURL(/\/#\/$/);
  expect(page.url()).not.toContain('code=');
  // A confirm link that also names a screen lands on that screen.
  await page.goto('/?code=xyz#/jobs');
  await expect(page).toHaveURL(/\/#\/jobs$/);
  expect(page.url()).not.toContain('code=');
  await page.goto('/?code=xyz#/sign-in');
  await expect(page).toHaveURL(/\/#\/$/);
});

test('back restores the scroll position', async ({ page }) => {
  await page.goto('/#/nope');
  await page.goto('/#/');
  await expect(page.locator('main .hero')).toBeVisible();
  // The body stays across screens (only <main> is replaced), so the page stays tall.
  await page.evaluate(() => { document.body.style.paddingBottom = '3000px'; window.scrollTo(0, 400); });
  await page.evaluate(() => { location.hash = '#/nope'; });
  await expect(page.getByRole('heading', { level: 1, name: 'Page not found' })).toBeVisible();
  await expect.poll(() => page.evaluate(() => window.scrollY)).toBe(0);
  await page.goBack();
  await expect(page.locator('main .hero')).toBeVisible();
  await expect.poll(() => page.evaluate(() => window.scrollY)).toBe(400);
});
