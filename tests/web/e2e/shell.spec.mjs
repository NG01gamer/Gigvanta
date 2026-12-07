import { test, expect } from './fixtures.mjs';

test('skip link is the first tab stop and theme choice is remembered @desktop', async ({ page }) => {
  await page.goto('/');
  await expect(page.locator('main#main')).toBeAttached();
  await page.keyboard.press('Tab');
  await expect(page.locator(':focus')).toHaveText(/Skip to content|Přeskočit na obsah/);
  await page.keyboard.press('Enter');
  await expect(page.locator('main#main')).toBeFocused();

  await page.getByRole('button', { name: /^(Theme|Vzhled)/ }).click();
  await page.getByRole('button', { name: /^(Light|Světlý)$/ }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');
  await page.reload();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');

  await page.getByRole('button', { name: /^(Theme|Vzhled)/ }).click();
  await page.getByRole('button', { name: /^(System|Podle systému)$/ }).click();
  await expect(page.locator('html')).not.toHaveAttribute('data-theme', /./);
});

test('framed page shows only a link to open it', async ({ page }) => {
  await page.goto('/__frame.html');
  const frame = page.frameLocator('iframe');
  const link = frame.getByRole('link');
  await expect(link).toHaveCount(1);
  await expect(link).toHaveText('Open Gigvanta in its own tab');
  await expect(link).toHaveAttribute('target', '_blank');
  await expect(link).toHaveAttribute('rel', 'noopener noreferrer');
  await expect(frame.locator('header, main, button')).toHaveCount(0);
});

test('phone layout has the bottom bar and no sideways scroll', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/');
  const bar = page.getByRole('navigation', { name: /^(Main|Hlavní)/ }).filter({ visible: true });
  await expect(bar.getByRole('link', { name: /^(Find work|Najít práci)$/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBe(0);
});

test('phone header leaves sign in to the bottom bar', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/');
  await expect(page.locator('header').getByRole('link', { name: /^(Sign in|Přihlásit se)$/ })).toBeHidden();
  await page.setViewportSize({ width: 1280, height: 800 });
  await expect(page.locator('header').getByRole('link', { name: /^(Sign in|Přihlásit se)$/ })).toBeVisible();
});
