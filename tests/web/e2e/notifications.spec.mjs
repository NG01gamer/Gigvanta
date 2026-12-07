// The bell, the notifications list in the reader's language, and Mark all read.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi } from './fixtures.mjs';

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

test('a tap elsewhere while a notification is being marked read wins', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Pomalé ${tag}` });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await signInPage(page, worker);
  let release;
  const held = new Promise((r) => { release = r; });
  let marked = false;
  await page.route('**/rest/v1/notifications**', async (route) => {
    if (route.request().method() !== 'PATCH') return route.continue();
    await held; // a slow network
    marked = true;
    return route.continue();
  });
  await page.goto('/#/notifications');
  await page.locator('.notif-list > li a').first().click();
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  release();
  await expect.poll(() => marked).toBe(true);
  await page.waitForTimeout(500);
  await expect(page).toHaveURL(/#\/jobs$/);
});

