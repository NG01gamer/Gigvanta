// For employers (#/employers): the page, its Post a job button to the employer
// sign-up, and the links to it from the home page and the footer (the header has
// no room for another link; shell.spec.mjs checks that it fits).
import { readFileSync } from 'node:fs';
import { test, expect, axeCheck } from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));

test('the home page leads to the employers page, whose Post a job opens the employer sign-up', async ({ page }) => {
  await page.goto('/');
  const section = page.locator('section').filter({ has: page.getByRole('heading', { name: 'For employers', exact: true }) });
  await section.getByRole('link', { name: 'For employers' }).click();
  await expect(page).toHaveURL(/#\/employers$/);
  await expect(page.getByRole('heading', { level: 1, name: 'Hire students and young people in Prague' })).toBeFocused();
  await expect(page).toHaveTitle(/Hire students and young people in Prague/);
  const main = page.getByRole('main');
  for (const h of ['How it works', 'What it costs', 'Rules for jobs open to under-18s', 'Verification', 'Questions']) {
    await expect(main.getByRole('heading', { level: 2, name: h })).toBeVisible();
  }
  await expect(main).toContainText('A moderator checks your first listing.');
  // A company: no ID photos, ARES, and verified once it answers the moderator from its business email
  // (no data box and no code: neither exists).
  await expect(main).toContainText('A company is verified by its IČO, with no ID photos');
  await expect(main).toContainText("writes to the business email the person gave, on the company's own domain; the "
    + 'company is verified once they answer from that address.');
  await expect(main).not.toContainText(/may write/i);
  await expect(main).toContainText('While one of your approved listings is on Gigvanta, new jobs for adults go live straight away.');
  // Every job open to under-18s waits for a moderator, whoever posts it (20261229000600_review_followups.sql).
  await expect(main).toContainText('Every job open to people under 18 is always checked by a moderator first');
  await expect(main).toContainText('Fixing a typo keeps a listing for adults that a moderator approved live');
  await expect(main).not.toContainText(/data box|datov|\bcode\b/i);
  await expect(main).toContainText('between 06:00 and 22:00, at most 8 hours a shift and at most 40 hours in any 7 days');
  // Honest copy: no figures about other employers or users, no quotes.
  await expect(main).not.toContainText(/\d+\s*(employers|companies|users|students)\b/i);
  await expect(main.locator('blockquote')).toHaveCount(0);
  await expect(main.getByRole('link', { name: 'support page.' })).toHaveAttribute('href', '#/support?topic=verification');

  await main.getByRole('link', { name: 'Post a job' }).first().click();
  await expect(page).toHaveURL(/#\/sign-up\?role=employer/);
});

test('the footer links the employers page on every screen size', async ({ page }) => {
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await page.getByRole('contentinfo').getByRole('link', { name: 'For employers' }).click();
  await expect(page).toHaveURL(/#\/employers$/);
  await expect(page.getByRole('heading', { level: 1, name: 'Hire students and young people in Prague' })).toBeVisible();
});

test('the employers page in Czech, with no accessibility problems in either language', async ({ page }) => {
  const cs = strings('cs');
  await page.goto('/#/employers');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  expect(await axeCheck(page)).toEqual([]);
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  await expect(page.getByRole('heading', { level: 1, name: cs['employers.title'] })).toBeVisible();
  await expect(page.getByRole('main').getByRole('link', { name: cs['employers.post'] }).first()).toHaveAttribute('href', '#/post-job');
  expect(await axeCheck(page)).toEqual([]);
});
