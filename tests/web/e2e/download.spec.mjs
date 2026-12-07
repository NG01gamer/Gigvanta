// The download section (#/download and the front page) with each file's real version.
import { readFileSync } from 'node:fs';
import { test, expect } from './fixtures.mjs';

const RELEASES = 'https://github.com/NG01gamer/Gigvanta/releases';
const WIN_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const MAC_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const fixture = (name) => readFileSync(new URL(`./data/${name}`, import.meta.url), 'utf8');

async function github(page, name, seen = []) {
  await page.route('https://api.github.com/repos/**', (route) => {
    seen.push(route.request().url());
    return route.fulfill({ status: 200, contentType: 'application/json', body: fixture(name),
                           headers: { 'access-control-allow-origin': '*' } });
  });
  return seen;
}

test.describe('on a Windows computer', () => {
  test.use({ userAgent: WIN_UA, viewport: { width: 1280, height: 800 }, hasTouch: false });

  test('download buttons show the real version of each file', async ({ page }) => {
    const seen = await github(page, 'releases-gigvanta.json');
    await page.goto('/#/download');
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('Get Gigvanta for your computer');
    const primary = page.locator('[data-download="primary"]');
    await expect(primary).toHaveAttribute('href', /\/v1\.1\.0\/Gigvanta-Setup\.exe$/);
    await expect(primary).toContainText('Download for Windows');
    await expect(primary).toContainText('1.1.0');
    await expect(primary).toContainText('Version 1.1.0 · 50 MB');
    await expect(page.locator('[data-download="dmg"]')).toHaveAttribute('href', /\/v1\.1\.0\/Gigvanta-macOS\.dmg$/);
    await expect(page.locator('[data-download="portable"]')).toHaveAttribute('href', /\/v1\.1\.0\/Gigvanta-Portable\.zip$/);
    await expect(page.locator('[data-download="sums"]')).toHaveAttribute('href', /\/v1\.1\.0\/SHA256SUMS\.txt$/);
    await expect(page.locator('#os-windows')).toHaveClass(/is-yours/);
    expect(seen[0]).toBe('https://api.github.com/repos/NG01gamer/Gigvanta/releases?per_page=10');
    const text = await page.locator('main').innerText();
    expect(text).not.toMatch(/MicroWork/i);

    // Cached for this tab: going home asks GitHub no more.
    await page.goto('/#/');
    await expect(page.locator('#download [data-download="primary"]')).toHaveAttribute('href', /Gigvanta-Setup\.exe$/);
    expect(seen.length).toBe(1);
  });

  test('before 1.1.0 they fall back to the releases page', async ({ page }) => {
    await github(page, 'releases-1.0-only.json');
    await page.goto('/#/download');
    const buttons = page.locator('[data-download]');
    await expect(page.locator('[data-download="primary"]')).toContainText('See all versions');
    expect(await buttons.count()).toBeGreaterThanOrEqual(4);
    for (const b of await buttons.all()) await expect(b).toHaveAttribute('href', RELEASES);
  });

  test('github out of reach still leads somewhere', async ({ page }) => {
    await page.route('https://api.github.com/repos/**', (route) => route.abort());
    await page.goto('/#/download');
    await expect(page.locator('[data-download="primary"]')).toHaveAttribute('href', RELEASES);
    await expect(page.getByRole('link', { name: 'See all versions' }).first()).toBeVisible();
  });
});

test.describe('on a Mac', () => {
  test.use({ userAgent: MAC_UA, viewport: { width: 1280, height: 800 }, hasTouch: false });
  test('the Mac file comes first', async ({ page }) => {
    await github(page, 'releases-gigvanta.json');
    await page.goto('/#/download');
    const primary = page.locator('[data-download="primary"]');
    await expect(primary).toHaveAttribute('href', /Gigvanta-macOS\.dmg$/);
    await expect(primary).toContainText('Download for macOS');
    await expect(page.locator('#os-mac')).toHaveClass(/is-yours/);
  });
});

test('on a phone it points to the web version', async ({ page }) => {
  await github(page, 'releases-gigvanta.json');
  await page.goto('/#/download');
  await expect(page.getByText("You're already in the web version")).toBeVisible();
  await expect(page.locator('main').getByRole('link', { name: 'Find work' }).first()).toHaveAttribute('href', '#/jobs');
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBe(0);
});
