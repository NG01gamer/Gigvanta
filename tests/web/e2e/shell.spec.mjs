import { test, expect, signUpApi, signInPage, newJobApi, applyApi, conversationApi, messageApi } from './fixtures.mjs';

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

test('signed in on a wide screen, the header links to the person\'s own screens @desktop', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Header job ${tag}` });
  await applyApi(worker, job);
  const conv = await conversationApi(employer, worker, job);
  await messageApi(employer, conv, 'Dobrý den');

  await page.setViewportSize({ width: 1280, height: 800 });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  const nav = page.getByRole('navigation', { name: 'Main' }).filter({ visible: true });
  await expect(nav).toHaveCount(1);
  await expect(nav.getByRole('link', { name: 'Find work' })).toBeVisible();
  await expect(nav.getByRole('link', { name: 'Messages, 1 unread' })).toBeVisible();
  await expect(nav.locator('.count-badge')).toHaveAttribute('data-count', '1');
  await expect(nav.locator('.count-badge')).toBeVisible();

  await nav.getByRole('link', { name: 'My applications' }).click();
  await expect(page).toHaveURL(/#\/applications$/);
  await expect(nav.getByRole('link', { name: 'My applications' })).toHaveAttribute('aria-current', 'page');

  await nav.getByRole('link', { name: 'Messages, 1 unread' }).click();
  await expect(page).toHaveURL(/#\/messages$/);
  await expect(page.getByRole('heading', { level: 1, name: 'Messages' })).toBeFocused();

  await nav.getByRole('link', { name: 'Community' }).click();
  await expect(page).toHaveURL(/#\/community$/);
  await expect(nav.getByRole('link', { name: 'Community' })).toHaveAttribute('aria-current', 'page');

  // An employer has no My applications, and has Post a job next to My jobs.
  await signInPage(page, employer);
  await expect(nav.getByRole('link', { name: /^Messages/ })).toBeVisible();
  await expect(nav.getByRole('link')).toHaveText(['Find work', 'My jobs', 'Post a job', /^Messages/, 'Community']);
  await nav.getByRole('link', { name: 'Post a job' }).click();
  await expect(page).toHaveURL(/#\/post-job$/);
  await expect(nav.getByRole('link', { name: 'Post a job' })).toHaveAttribute('aria-current', 'page');
  await expect(nav.getByRole('link', { name: 'Community' })).toBeVisible();
  await expect(nav.getByRole('link', { name: 'My applications' })).toHaveCount(0);
});

/** Every header nav link and button label sits on one line (no "Kom / unita"). */
async function wrappedHeaderLabels(page) {
  return page.evaluate(() => {
    const bad = [];
    for (const node of document.querySelectorAll('header .site-nav a, header .header-tools a, header .header-tools button')) {
      if (!node.checkVisibility()) continue;
      const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
      for (let tn = walker.nextNode(); tn; tn = walker.nextNode()) {
        if (!tn.textContent.trim() || !tn.parentElement.checkVisibility()) continue;
        const r = document.createRange();
        r.selectNodeContents(tn);
        const lines = new Set([...r.getClientRects()].map((x) => Math.round(x.top)));
        if (lines.size > 1) bad.push(tn.textContent.trim());
      }
    }
    return bad;
  });
}

/**
 * Where the header's controls sit in its row, inside the page's side padding:
 * `over` is how far the rightmost control reaches past the row's content edge
 * (0 when it fits) and `spare` the free room left between the nav and the
 * tools. A header that only just fits here can overflow on another computer,
 * where the same fonts come out a few pixels wider, so where nothing in it can
 * give way (the account shows its avatar only) the tests ask for room to spare.
 */
async function headerRoom(page) {
  return page.evaluate(() => {
    const row = document.querySelector('.header-row');
    const style = getComputedStyle(row);
    const edge = row.getBoundingClientRect().right - parseFloat(style.paddingRight);
    const controls = [...row.querySelectorAll('.header-tools a, .header-tools button')]
      .filter((c) => c.checkVisibility())
      .map((c) => c.getBoundingClientRect());
    const nav = row.querySelector('.site-nav');
    const before = (nav && nav.checkVisibility() ? nav : row.querySelector('.brand')).getBoundingClientRect().right;
    return {
      over: Math.max(0, Math.round(Math.max(...controls.map((r) => r.right)) - edge)),
      spare: Math.round(Math.min(...controls.map((r) => r.left)) - before - (parseFloat(style.columnGap) || 0)),
    };
  });
}

test('the header fits from 760 px up, in Czech and English with a long name @desktop', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Bartoloměj Svatopluk Novotný-Křižanovský ${tag}` });
  const words = {
    cs: { main: 'Hlavní', download: 'Stáhnout aplikaci', signIn: 'Přihlásit se',
          own: ['Najít práci', 'Moje přihlášky', 'Zprávy', 'Komunita'], public: ['Najít práci', 'Zadat nabídku', 'Stáhnout'], roomy: 'Průvodce' },
    en: { main: 'Main', download: 'Download app', signIn: 'Sign in',
          own: ['Find work', 'My applications', 'Messages', 'Community'], public: ['Find work', 'Post a job', 'Download'], roomy: 'Guide' },
  };
  await page.goto('/');
  for (const lang of ['cs', 'en']) {
    await page.evaluate((l) => localStorage.setItem('gv.lang', l), lang);
    for (const signedIn of [false, true]) {
      if (signedIn) await signInPage(page, worker);
      else {
        await page.evaluate(() => { for (const k of Object.keys(localStorage)) if (k !== 'gv.lang') localStorage.removeItem(k); });
        await page.reload();
      }
      for (const width of [760, 800, 900, 1024, 1100, 1280, 1440]) {
        await page.setViewportSize({ width, height: 800 });
        const nav = page.getByRole('navigation', { name: words[lang].main }).filter({ visible: true });
        for (const name of signedIn ? words[lang].own : words[lang].public) {
          await expect(nav.getByRole('link', { name })).toBeInViewport({ ratio: 1 });
        }
        // Signed out, the Guide gives Post a job room below 1100 px.
        if (!signedIn && width >= 1100) await expect(nav.getByRole('link', { name: words[lang].roomy })).toBeInViewport({ ratio: 1 });
        if (signedIn) await expect(page.getByRole('button', { name: /Bartoloměj/ })).toBeInViewport({ ratio: 1 });
        if (signedIn) await expect(page.locator('header').getByRole('link', { name: words[lang].download })).toBeInViewport({ ratio: 1 });
        else await expect(page.getByRole('link', { name: words[lang].signIn })).toBeInViewport({ ratio: 1 });
        const where = `${signedIn ? 'signed in' : 'signed out'} at ${width} px in ${lang}`;
        expect(await wrappedHeaderLabels(page), `wrapped labels ${where}`).toEqual([]);
        const room = await headerRoom(page);
        expect(room.over, `header past its edge ${where}`).toBe(0);
        if (!signedIn || width < 1100) expect(room.spare, `room to spare ${where}`).toBeGreaterThanOrEqual(8);
        const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
        expect(overflow, `sideways scroll ${where}`).toBe(0);
      }
    }
  }
});

test('at 360 px the signed-in bottom bar shows every label whole, in Czech and English', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await page.setViewportSize({ width: 360, height: 740 });
  await signInPage(page, worker);
  for (const lang of ['cs', 'en']) {
    await page.evaluate((l) => localStorage.setItem('gv.lang', l), lang);
    await page.reload();
    const bar = page.locator('nav.bottom-bar');
    await expect(bar).toBeVisible();
    await expect(bar.locator('.nav-link')).toHaveCount(5);
    const cut = await bar.evaluate((nav) => [...nav.querySelectorAll('.nav-link span:not(.count-badge)')]
      .filter((s) => s.scrollWidth > s.clientWidth || s.scrollHeight > s.clientHeight + 1)
      .map((s) => s.textContent));
    expect(cut, `cut labels in ${lang}`).toEqual([]);
  }
});

test('an employer\'s header fits from 760 px up in Czech and English, and the bottom bar shows every label whole @desktop', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodinná kavárna U Zlatého klíče ${tag}` });
  const words = {
    cs: { main: 'Hlavní', download: 'Stáhnout aplikaci', links: ['Najít práci', 'Moje nabídky', 'Zadat nabídku', 'Zprávy', 'Komunita'] },
    en: { main: 'Main', download: 'Download app', links: ['Find work', 'My jobs', 'Post a job', 'Messages', 'Community'] },
  };
  await page.goto('/');
  for (const lang of ['cs', 'en']) {
    await page.evaluate((l) => localStorage.setItem('gv.lang', l), lang);
    await signInPage(page, employer);
    const [findWork, ...rest] = words[lang].links;
    for (const width of [760, 800, 900, 1024, 1100, 1280, 1440]) {
      await page.setViewportSize({ width, height: 800 });
      const nav = page.getByRole('navigation', { name: words[lang].main }).filter({ visible: true });
      // Below 1024 px Find work gives its place to Post a job, as in the phone bar.
      const names = width >= 1024 ? [findWork, ...rest] : rest;
      if (width < 1024) await expect(nav.getByRole('link', { name: findWork })).toBeHidden();
      for (const name of names) {
        await expect(nav.getByRole('link', { name })).toBeInViewport({ ratio: 1 });
      }
      await expect(nav.getByRole('link').filter({ visible: true })).toHaveText(names);
      const account = page.getByRole('button', { name: /Rodinná kavárna/ });
      await expect(account).toBeInViewport({ ratio: 1 });
      await expect(page.locator('header').getByRole('link', { name: words[lang].download })).toBeInViewport({ ratio: 1 });
      expect((await account.boundingBox()).width, `account button at ${width} px`).toBeGreaterThanOrEqual(44);
      expect(await wrappedHeaderLabels(page), `wrapped labels at ${width} px in ${lang}`).toEqual([]);
      const room = await headerRoom(page);
      expect(room.over, `header past its edge at ${width} px in ${lang}`).toBe(0);
      if (width < 1100) expect(room.spare, `room to spare at ${width} px in ${lang}`).toBeGreaterThanOrEqual(8);
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      expect(overflow, `sideways scroll at ${width} px in ${lang}`).toBe(0);
    }
  }
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  await page.setViewportSize({ width: 360, height: 740 });
  const bar = page.locator('nav.bottom-bar');
  await expect(bar).toBeVisible();
  await expect(bar.locator('.nav-link span:not(.count-badge)')).toHaveText(['Moje nabídky', 'Zadat nabídku', 'Zprávy', 'Komunita', 'Já']);
  const cut = await bar.evaluate((nav) => [...nav.querySelectorAll('.nav-link span:not(.count-badge)')]
    .filter((s) => s.scrollWidth > s.clientWidth || s.scrollHeight > s.clientHeight + 1)
    .map((s) => s.textContent));
  expect(cut).toEqual([]);
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBe(0);
});
