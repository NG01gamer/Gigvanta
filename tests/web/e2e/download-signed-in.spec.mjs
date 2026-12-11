// Signed in, the desktop app stays easy to find: a Download app button in the
// header (wide screens), an entry in the Me sheet (phones) and a dismissible card
// on the front page.
import { test, expect, signUpApi, signInPage, axeCheck } from './fixtures.mjs';

const RELEASES = { status: 200, contentType: 'application/json', body: '[]',
                   headers: { 'access-control-allow-origin': '*' } };

test.beforeEach(async ({ page }) => {
  await page.route('https://api.github.com/repos/**', (route) => route.fulfill(RELEASES));
});

test('the header has a Download app button that collapses to its icon where space is tight @desktop', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await page.setViewportSize({ width: 1280, height: 800 });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  const button = page.locator('header').getByRole('link', { name: 'Download app' });
  await expect(button).toBeVisible();
  await expect(button).toHaveAttribute('href', '#/download');
  await expect(button.locator('.header-download-label')).toBeVisible();

  // A narrower screen keeps the icon, its name and a tooltip.
  await page.setViewportSize({ width: 1024, height: 800 });
  await expect(button).toBeInViewport({ ratio: 1 });
  expect((await button.locator('.header-download-label').boundingBox()).width).toBeLessThanOrEqual(1);
  await expect(button).toHaveAttribute('title', 'Download app');
  expect((await button.boundingBox()).width).toBeGreaterThanOrEqual(44);

  // Keyboard: it is a tab stop in the header and opens the download screen.
  await button.focus();
  await page.keyboard.press('Enter');
  await expect(page).toHaveURL(/#\/download$/);
  await expect(button).toHaveAttribute('aria-current', 'page');

  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  await page.setViewportSize({ width: 1280, height: 800 });
  await expect(page.locator('header').getByRole('link', { name: 'Stáhnout aplikaci' })).toBeVisible();

  // Signed out the header's nav already has Download, so the button is not repeated.
  await page.evaluate(() => localStorage.removeItem('gv.session'));
  await page.reload();
  await expect(page.locator('header .header-download')).toHaveCount(0);
});

test('the Me sheet links to the download screen', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await page.setViewportSize({ width: 390, height: 800 });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.locator('header .header-download')).toBeHidden();
  const me = page.locator('nav.bottom-bar').getByRole('button', { name: 'Me' });
  await me.click();
  const item = page.locator('#me-sheet').getByRole('link', { name: 'Download app' });
  await expect(item).toBeVisible();
  await item.click();
  await expect(page).toHaveURL(/#\/download$/);
  await expect(page.locator('#me-sheet')).toBeHidden();
});

test('signed in, the front page offers the desktop app in a card that stays hidden once closed @desktop', async ({ page, tag }) => {
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.goto('/');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.locator('.app-promo')).toHaveCount(0);

  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await signInPage(page, worker);
  const card = page.getByRole('region', { name: 'Gigvanta for your computer', exact: true });
  await expect(card).toBeVisible();
  await expect(card.getByRole('link', { name: 'Download app' })).toHaveAttribute('href', '#/download');
  await axeCheck(page);

  const close = card.getByRole('button', { name: 'Hide this' });
  await close.focus();
  await page.keyboard.press('Enter');
  await expect(card).toHaveCount(0);
  await expect(page.locator(':focus')).toHaveCount(1);
  await page.reload();
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.locator('.app-promo')).toHaveCount(0);
  // The header button is still there for later.
  await expect(page.locator('header').getByRole('link', { name: 'Download app' })).toBeVisible();
});

test('the card is in Czech too and leaves no sideways scroll on a narrow screen', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await page.setViewportSize({ width: 390, height: 800 });
  await page.goto('/');
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await signInPage(page, worker);
  const card = page.getByRole('region', { name: 'Gigvanta pro váš počítač', exact: true });
  await expect(card).toBeVisible();
  await expect(card.getByRole('link', { name: 'Stáhnout aplikaci' })).toBeVisible();
  await expect(card.getByRole('button', { name: 'Skrýt' })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBe(0);
});

test('on a phone the card is left out: the app is for computers', async ({ browser, tag }) => {
  const context = await browser.newContext({
    userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1',
    viewport: { width: 390, height: 800 }, hasTouch: true,
  });
  const page = await context.newPage();
  await page.route('https://api.github.com/repos/**', (route) => route.fulfill(RELEASES));
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await signInPage(page, worker);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.locator('.app-promo')).toHaveCount(0);
  await context.close();
});
