import { test, expect, signUpApi, signInPage } from './fixtures.mjs';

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

test('a click elsewhere while Find work finishes loading is not lost', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  // The moment Find work's last answer has been read, before the screen is drawn, the person
  // goes to Messages: that hashchange is still queued when Find work writes its address.
  await page.addInitScript(() => {
    const real = window.fetch;
    window.fetch = async (...a) => {
      const r = await real(...a);
      const u = String((a[0] && a[0].url) || a[0]);
      if (window.__armed && /\/rest\/v1\/reports\?/.test(u)) {
        const text = r.text.bind(r);
        r.text = async () => { const body = await text(); window.__armed = false; location.hash = '#/messages'; return body; };
      }
      return r;
    };
  });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.locator('[aria-busy="true"]')).toHaveCount(0);
  // Make sure the reports answer is the last one Find work waits for.
  await page.route('**/rest/v1/reports?*', async (route) => {
    await new Promise((r) => setTimeout(r, 300));
    await route.continue().catch(() => {});
  });
  await page.evaluate(() => { window.__armed = true; location.hash = '#/jobs?q=zzz'; });
  await expect.poll(() => page.evaluate(() => window.__armed)).toBe(false);
  await expect(page.getByRole('heading', { level: 1, name: 'Messages' })).toBeVisible();
  await expect(page).toHaveURL(/#\/messages$/);
});

test('Find work that finishes loading after the next screen is drawn leaves its address alone', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  // The person goes to Messages while Find work's last answer is being read, and Messages is
  // drawn before Find work gets that answer: its late render must not write ?q=zzz back.
  await page.addInitScript(() => {
    const real = window.fetch;
    window.fetch = async (...a) => {
      const r = await real(...a);
      const u = String((a[0] && a[0].url) || a[0]);
      if (window.__armed && /\/rest\/v1\/reports\?/.test(u)) {
        const text = r.text.bind(r);
        r.text = async () => {
          const body = await text();
          window.__armed = false;
          location.hash = '#/messages';
          await new Promise((done) => setTimeout(done, 300));
          window.__late = true;
          return body;
        };
      }
      return r;
    };
  });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.locator('[aria-busy="true"]')).toHaveCount(0);
  await page.route('**/rest/v1/reports?*', async (route) => {
    await new Promise((r) => setTimeout(r, 300));
    await route.continue().catch(() => {});
  });
  await page.evaluate(() => { window.__armed = true; location.hash = '#/jobs?q=zzz'; });
  await expect.poll(() => page.evaluate(() => window.__late === true)).toBe(true);
  await expect(page.getByRole('heading', { level: 1, name: 'Messages' })).toBeVisible();
  await page.waitForTimeout(200);
  await expect(page).toHaveURL(/#\/messages$/);
});
