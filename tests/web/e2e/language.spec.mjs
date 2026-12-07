import { readFileSync } from 'node:fs';
import { test, expect } from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const cs = strings('cs');
const en = strings('en');

const navLink = (page, name) => page.getByRole('link', { name, exact: true }).filter({ visible: true }).first();

test.describe('czech browser', () => {
  test.use({ locale: 'cs-CZ' });

  test('czech browser gets czech and the switch is remembered @desktop', async ({ page }) => {
    await page.goto('/');
    await expect(page.locator('html')).toHaveAttribute('lang', 'cs');
    expect(cs['nav.findWork']).toBe('Najít práci');
    await expect(navLink(page, cs['nav.findWork'])).toBeVisible();

    await page.getByRole('button', { name: cs['app.langSwitch'], exact: true }).click();
    await expect(page.locator('html')).toHaveAttribute('lang', 'en');
    await expect(navLink(page, 'Find work')).toBeVisible();
    expect(await page.evaluate(() => localStorage.getItem('gv.lang'))).toBe('en');

    await page.reload();
    await expect(page.locator('html')).toHaveAttribute('lang', 'en');
    await expect(navLink(page, en['nav.findWork'])).toBeVisible();
    await expect(page.getByRole('button', { name: en['app.langSwitch'], exact: true })).toBeVisible();
  });
});

test('english browser with empty storage gets english', async ({ browser }) => {
  const context = await browser.newContext({ locale: 'en-US', viewport: { width: 360, height: 740 } });
  const page = await context.newPage();
  await page.goto('/');
  await expect(page.locator('html')).toHaveAttribute('lang', 'en');
  await expect(navLink(page, 'Find work')).toBeVisible();
  await context.close();
});

test.describe('slovak browser', () => {
  test.use({ locale: 'sk-SK' });
  test('slovak browser gets czech', async ({ page }) => {
    await page.goto('/');
    await expect(page.locator('html')).toHaveAttribute('lang', 'cs');
    await expect(page.getByRole('link', { name: cs['app.skip'] })).toBeAttached();
  });
});
