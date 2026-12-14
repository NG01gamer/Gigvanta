// The privacy page (#/privacy) and the guide to working at 15–17 (#/guide).
import { readFileSync } from 'node:fs';
import { test, expect } from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));

for (const [locale, lang] of [['en-US', 'en'], ['cs-CZ', 'cs']]) {
  test.describe(`${lang}`, () => {
    test.use({ locale });
    const s = strings(lang);

    test(`privacy page in both languages is linked from sign-up and the footer (${lang}) @desktop`, async ({ page }) => {
      await page.goto('/');
      await page.locator('footer').getByRole('link', { name: s['nav.privacy'], exact: true }).click();
      await expect(page).toHaveURL(/#\/privacy$/);
      const h1 = page.getByRole('heading', { level: 1 });
      await expect(h1).toHaveText(s['privacy.title']);
      const text = await page.locator('main').innerText();
      expect(text).toMatch(lang === 'en' ? /year/ : /rok/);
      expect(text).toMatch(lang === 'en' ? /moderators/ : /moderátoři/);
      expect(text).toContain('gv.session');
      // The ID documents employers upload to be verified: who can open them and when they go.
      await expect(page.locator('#privacy-ids h2')).toHaveText(s['privacy.ids.title']);
      // Emails: which ones come, and that Resend sends them; the unwritten sentence stays off the page.
      await expect(page.locator('#privacy-emails h2')).toHaveText(s['privacy.emails.title']);
      expect(text).toContain(s['privacy.emails.body'][0]);
      expect(text).not.toContain('[[');
      expect(text).toContain(s['privacy.ids.body'][2]);
      // Questions go to the private support page, never to public GitHub issues.
      await expect(page.locator('main a[href="#/support?topic=privacy"]')).toHaveCount(1);
      await expect(page.locator('main a[href*="github.com"]')).toHaveCount(0);
      expect(text).not.toMatch(/@[a-z0-9-]+\.[a-z]{2,}/i); // no personal email address

      await page.goto('/#/sign-up');
      await page.getByRole('link', { name: s['auth.privacyLink'] }).click();
      await expect(page).toHaveURL(/#\/privacy$/);
      await expect(page.getByRole('heading', { level: 1 })).toHaveText(s['privacy.title']);
    });

    test(`guide shows the rules, sources and the labour office note (${lang}) @desktop`, async ({ page }) => {
      await page.goto('/#/guide');
      await expect(page.getByRole('heading', { level: 1 })).toHaveText(s['guide.title']);
      const text = await page.locator('main').innerText();
      expect(text).toContain('22:00');
      expect(text).toContain('8 h');
      expect(text).toMatch(/134[,.]40/);
      expect(text).toContain(lang === 'en' ? '7 December 2026' : '7. prosince 2026');
      const sources = page.locator('#guide-sources li a');
      expect(await sources.count()).toBeGreaterThanOrEqual(3);
      for (const a of await sources.all()) {
        await expect(a).toHaveAttribute('href', /^https:\/\//);
        await expect(a).toHaveAttribute('rel', /noopener/);
        await expect(a).not.toHaveAttribute('target', /./);
      }
      await expect(page.locator('#guide-sources a[href="https://www.uradprace.cz/"]')).toHaveCount(1);
      await expect(page.getByText(s['guide.check.body'][0])).toBeVisible();
      await expect(page.locator('nav [data-route="guide"][aria-current="page"]').first()).toBeAttached();
    });
  });
}

test('the front page links to the guide', async ({ page }) => {
  await page.goto('/');
  await page.locator('#young').getByRole('link', { name: 'Working at 15–17' }).click();
  await expect(page).toHaveURL(/#\/guide$/);
  await expect(page.getByRole('heading', { level: 1 })).toBeFocused();
});
