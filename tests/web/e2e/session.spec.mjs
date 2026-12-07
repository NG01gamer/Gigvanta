import { test, expect, signUpApi, signInPage } from './fixtures.mjs';

const REFRESH = /\/auth\/v1\/token\?grant_type=refresh_token/;

test('two tabs share one refresh', async ({ page }) => {
  const user = await signUpApi({ role: 'worker' });
  await signInPage(page, user);
  await page.waitForFunction(() => window.__gv);

  const refreshes = [];
  page.on('request', (r) => { if (REFRESH.test(r.url())) refreshes.push('page1'); });
  // The access token has 30 s left, so the next request must refresh it first.
  await page.evaluate(() => {
    const s = JSON.parse(localStorage.getItem('gv.session'));
    s.expiresAt = Math.floor(Date.now() / 1000) + 30;
    localStorage.setItem('gv.session', JSON.stringify(s));
  });

  const page2 = await page.context().newPage();
  page2.on('request', (r) => { if (REFRESH.test(r.url())) refreshes.push('page2'); });
  await page2.goto('/');
  await page2.waitForFunction(() => window.__gv);

  const [a, b] = await Promise.all([
    page.evaluate(() => window.__gv.whoami()),
    page2.evaluate(() => window.__gv.whoami()),
  ]);
  expect(a).toBe(user.id);
  expect(b).toBe(user.id);
  expect(refreshes).toHaveLength(1);

  const s1 = await page.evaluate(() => localStorage.getItem('gv.session'));
  const s2 = await page2.evaluate(() => localStorage.getItem('gv.session'));
  expect(s1).toBe(s2);
  expect(JSON.parse(s1).expiresAt).toBeGreaterThan(Date.now() / 1000 + 600);

  // Both tabs keep working after the rotation.
  expect(await page.evaluate(() => window.__gv.whoami())).toBe(user.id);
  expect(await page2.evaluate(() => window.__gv.whoami())).toBe(user.id);

  // Signing out in one tab signs out the other.
  await page.evaluate(() => window.__gv.signOut());
  await expect.poll(() => page2.evaluate(() => window.__gv.seenUser), { timeout: 2000 }).toBe(null);
  expect(await page2.evaluate(() => window.__gv.whoami())).toBe(null);
  expect(await page2.evaluate(() => localStorage.getItem('gv.session'))).toBe(null);
});

test('a refused request shows a sentence, not a code', async ({ page }) => {
  const refused = async () => page.evaluate(async () => {
    const { rest } = await import('./js/api/http.js');
    const { errorMessage } = await import('./js/core/refusals.js');
    const { t } = await import('./js/core/i18n.js');
    try {
      await rest('POST', 'conversations', { body: {} });
      return 'no error';
    } catch (err) {
      return t(errorMessage(err, 'conversation').key);
    }
  });
  await page.goto('/');
  await page.waitForFunction(() => window.__gv);
  expect(await refused()).toBe('Sign in first to do this.');
  await signInPage(page, await signUpApi({ role: 'employer', age: null }));
  await page.waitForFunction(() => window.__gv);
  expect(await refused()).toBe("That conversation couldn't be started.");
});
