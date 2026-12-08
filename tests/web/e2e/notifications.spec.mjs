// The bell, the notifications list in the reader's language, and Mark all read.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest } from './fixtures.mjs';

test.describe('in czech', () => {
  test.use({ locale: 'cs-CZ' });

  test('bell counts, list is localised and mark all read clears', async ({ page, tag }) => {
    const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
    const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
    const job = await newJobApi(employer, { title: `Hlídání psa ${tag}` });
    const app = await applyApi(worker, job);
    await setStatusApi(employer, app.id, 'accepted');

    await signInPage(page, worker);
    const bell = page.getByRole('link', { name: /^Oznámení, \d+ nepřečten/ });
    await expect(bell).toHaveAccessibleName(/^Oznámení, 1 nepřečtené$/);

    await bell.click();
    await expect(page).toHaveURL(/#\/notifications$/);
    await expect(page.getByRole('heading', { level: 1, name: 'Oznámení' })).toBeFocused();
    const rows = page.locator('.notif-list > li');
    await expect(rows).toHaveCount(1);
    await expect(rows.first()).toContainText(`Hlídání psa ${tag}`);
    await expect(rows.first()).toContainText('přijata');
    await expect(rows.first()).not.toContainText('Application accepted');
    await expect(page.getByText('1 nepřečtené', { exact: true })).toBeVisible();

    await page.getByRole('button', { name: 'Označit vše jako přečtené' }).click();
    await expect(page.getByText('Všechno máte přečtené.')).toBeVisible();
    await expect(bell).toHaveAccessibleName(/^Oznámení, 0 nepřečtených$/);
    await page.reload();
    await expect(page.getByRole('link', { name: /^Oznámení, 0 nepřečtených$/ })).toBeVisible();
  });
});

test('a worker has the signed-in bottom bar and the Me menu', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Jana ${tag}` });
  await signInPage(page, worker);
  const bar = page.getByRole('navigation', { name: 'Main' }).filter({ visible: true });
  await expect(bar.getByRole('link', { name: 'Find work' })).toBeVisible();
  await bar.getByRole('button', { name: 'Me' }).click();
  await expect(page.getByRole('button', { name: 'Sign out' }).filter({ visible: true })).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(bar.getByRole('button', { name: 'Me' })).toBeFocused();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(overflow).toBe(0);
});

test('an employer has no worker links', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await signInPage(page, employer);
  await expect(page.getByRole('link', { name: /^Notifications, 0 unread$/ })).toBeVisible();
  await expect(page.getByRole('link', { name: 'My applications' })).toHaveCount(0);
});

test.describe('counters poll', () => {
  test.use({ clock: true });

  test('a new notification shows on the bell within a minute', async ({ page, tag }) => {
    const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
    const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
    const job = await newJobApi(employer, { title: `Úklid ${tag}` });
    await signInPage(page, employer);
    const bell = page.getByRole('link', { name: /^Notifications, \d+ unread$/ });
    await expect(bell).toHaveAccessibleName('Notifications, 0 unread');
    await applyApi(worker, job);
    await page.clock.fastForward('01:01');
    await expect(bell).toHaveAccessibleName('Notifications, 1 unread');
  });
});

test('a notification opens at once on a slow network and is marked read meanwhile', async ({ page, context, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Pomalé ${tag}` });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await setStatusApi(employer, app.id, 'completed');
  await signInPage(page, worker);
  let release;
  const held = new Promise((r) => { release = r; });
  let marked = 0;
  await context.route('**/rest/v1/notifications**', async (route) => {
    if (route.request().method() !== 'PATCH') return route.continue();
    await held; // a hung network
    marked += 1;
    return route.continue();
  });
  await page.goto('/#/notifications');
  const links = page.locator('.notif-list > li a');
  await expect(links).toHaveCount(2);

  // A Ctrl/Cmd-click opens the target in a new tab and leaves this one here.
  const opened = context.waitForEvent('page');
  await links.nth(1).click({ modifiers: ['ControlOrMeta'] });
  const tab = await opened;
  await expect(tab).toHaveURL(new RegExp(`#/job/${job.id}$`));
  await expect(page).toHaveURL(/#\/notifications$/);
  await tab.close();

  // A plain tap goes at once, whatever the PATCH is doing.
  await links.first().click();
  await expect(page).toHaveURL(new RegExp(`#/job/${job.id}$`));
  await expect(page.getByRole('heading', { level: 1, name: `Pomalé ${tag}` })).toBeVisible();
  // A tap elsewhere is never overtaken once the PATCH settles.
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  release();
  await expect.poll(() => marked).toBe(2);
  await page.waitForTimeout(500);
  await expect(page).toHaveURL(/#\/jobs$/);
  expect(await serviceRest('GET', `notifications?select=read&user_id=eq.${worker.id}`))
    .toEqual([{ read: true }, { read: true }]);
});

test('an unread count asked for before a row was marked read never replaces the one after', async ({ page, context, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Pozdní počet ${tag}` });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await setStatusApi(employer, app.id, 'completed');
  // The counts the page asks for on the way in are read at once (2 unread) but answered
  // only later, as on a busy network: they come back after the row was marked read.
  const COUNT = /\/rest\/v1\/notifications\?[^#]*limit=0/;
  let early = true;
  let held = 0;
  let release;
  const late = new Promise((r) => { release = r; });
  await page.route(COUNT, async (route) => {
    if (!early) { await route.continue(); return; }
    held += 1;
    const res = await route.fetch();
    await late;
    const headers = res.headers();
    await route.fulfill({ response: res, headers: { ...headers, 'x-late-count': '1',
      'access-control-expose-headers': [headers['access-control-expose-headers'], 'x-late-count'].filter(Boolean).join(', ') } });
  });
  // The page counts the late answers it has read, and the count requests (notifications
  // and messages) it has not read yet. A refresh of the counts goes on once both of its
  // answers are read; what the site then does (the count, then the bell) happens before
  // the page runs anything else.
  await page.addInitScript(() => {
    window.lateCountsRead = 0;
    window.countsUnread = 0;
    const isCount = /\/rest\/v1\/(notifications|messages)\?[^#]*limit=0/;
    const fetch0 = window.fetch;
    window.fetch = async (...args) => {
      if (!isCount.test(String(args[0] instanceof Request ? args[0].url : args[0]))) return fetch0(...args);
      window.countsUnread += 1;
      let res;
      try { res = await fetch0(...args); } catch (e) { window.countsUnread -= 1; throw e; }
      const late = !!res.headers.get('x-late-count');
      const text0 = res.text.bind(res);
      res.text = async () => {
        try { return await text0(); } finally {
          window.countsUnread -= 1;
          if (late) window.lateCountsRead += 1;
        }
      };
      return res;
    };
  });
  await signInPage(page, worker);
  await page.goto('/#/notifications');
  const links = page.locator('.notif-list > li a');
  await expect(links).toHaveCount(2);
  await expect.poll(() => held).toBeGreaterThan(0);
  early = false;
  const opened = context.waitForEvent('page');
  await links.nth(1).click({ modifiers: ['ControlOrMeta'] });
  (await opened).close();
  const bell = page.getByRole('link', { name: /^Notifications, \d+ unread$/ });
  await expect(bell).toHaveAccessibleName('Notifications, 1 unread');
  // Now the old answers arrive; the bell keeps the newer count.
  release();
  await expect.poll(() => page.evaluate(() => [window.lateCountsRead, window.countsUnread])).toEqual([held, 0]);
  await expect(bell).toHaveAccessibleName('Notifications, 1 unread');
});

test('a notification opened in a new tab shows as read here too, or unread again if that failed', async ({ page, context, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Nová karta ${tag}` });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await setStatusApi(employer, app.id, 'completed');
  await signInPage(page, worker);
  await page.goto('/#/notifications');
  const rows = page.locator('.notif-list > li');
  const links = page.locator('.notif-list > li a');
  await expect(links).toHaveCount(2);
  await expect(page.locator('.notif-unread')).toHaveCount(2);
  await expect(page.getByText('2 unread', { exact: true })).toBeVisible();

  const opened = context.waitForEvent('page');
  await links.nth(1).click({ modifiers: ['ControlOrMeta'] });
  (await opened).close();
  await expect(page).toHaveURL(/#\/notifications$/);
  await expect(rows.nth(1)).not.toHaveClass(/notif-unread/);
  await expect(links.nth(1)).not.toContainText('Unread:');
  await expect(links.nth(1)).toBeFocused();
  await expect(page.getByText('1 unread', { exact: true })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Notifications, 1 unread' })).toBeVisible();

  // The server says no: the row shows as unread again.
  await context.route('**/rest/v1/notifications**', (route) => (route.request().method() === 'PATCH'
    ? route.fulfill({ status: 503, contentType: 'application/json', body: '{}' }) : route.continue()));
  const again = context.waitForEvent('page');
  await links.first().click({ modifiers: ['ControlOrMeta'] });
  (await again).close();
  await expect(rows.first()).toHaveClass(/notif-unread/);
  await expect(links.first()).toContainText('Unread:');
  await expect(links.first()).toBeFocused();
  await expect(page.getByText('1 unread', { exact: true })).toBeVisible();
});

test('a failed mark-read that ends after Mark all read does not show the row unread again', async ({ page, context, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Pozdě ${tag}` });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await setStatusApi(employer, app.id, 'completed');
  await signInPage(page, worker);
  await page.goto('/#/notifications');
  const rows = page.locator('.notif-list > li');
  const links = page.locator('.notif-list > li a');
  await expect(page.locator('.notif-unread')).toHaveCount(2);

  // Marking one row read is held, then fails; Mark all read goes through meanwhile.
  let fail;
  const held = new Promise((r) => { fail = r; });
  let failed = false;
  await context.route((url) => url.pathname.endsWith('/rest/v1/notifications') && url.searchParams.has('id'),
    async (route) => {
      if (route.request().method() !== 'PATCH') return route.continue();
      await held;
      await route.fulfill({ status: 503, contentType: 'application/json', body: '{}' });
      failed = true;
    });
  const opened = context.waitForEvent('page');
  await links.first().click({ modifiers: ['ControlOrMeta'] });
  (await opened).close();
  await expect(rows.first()).not.toHaveClass(/notif-unread/);

  await page.getByRole('button', { name: 'Mark all read' }).click();
  await expect(page.locator('.notif-unread')).toHaveCount(0);
  fail();
  await expect.poll(() => failed).toBe(true);
  await page.waitForTimeout(300);
  await expect(page.locator('.notif-unread')).toHaveCount(0);
  await expect(page.getByRole('link', { name: 'Notifications, 0 unread' })).toBeVisible();
});
