// The whole way to a badge: a private person who employs teenagers asks to be
// verified on a phone in Czech, a moderator on a computer in English looks at
// the ID files and approves, the files are deleted, and everyone sees the badge.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, newJobApi, makeModerator, storageListApi, stubThirdParties }
  from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const CS = strings('cs');
const EN = strings('en');

// Small but real image headers: the screen and the moderator page check the first bytes.
const JPEG = Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01]);
const PNG = Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52]);

test.use({ clock: true, locale: 'cs-CZ', viewport: { width: 360, height: 740 }, hasTouch: true });

test('verification request → moderator approves → badge shows @desktop', async ({ page, browser, tag, baseURL }) => {
  test.setTimeout(120_000);
  // 1. A private person who employs posts a job; someone else is a moderator.
  const name = `Jana Testová ${tag}`;
  const jana = await signUpApi({ role: 'employer', age: 30, name });
  const title = `Doučování angličtiny ${tag}`;
  const job = await newJobApi(jana, { title });
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 35, name: `Moderátor ${tag}` }));

  // 2. Jana asks to be verified, on a phone in Czech.
  await signInPage(page, jana);
  await page.goto('/#/verification');
  await expect(page.getByRole('heading', { level: 1, name: CS['verify.title'] })).toBeVisible();
  await page.getByLabel(CS['verify.kind.person']).check();
  await expect(page.getByLabel(CS['verify.field.legalName'])).toHaveValue(name);
  await page.getByLabel(CS['verify.understand']).check();
  await page.getByLabel(CS['verify.slot.document'], { exact: true })
    .setInputFiles({ name: 'document.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await page.getByLabel(CS['verify.slot.selfie'], { exact: true })
    .setInputFiles({ name: 'selfie.png', mimeType: 'image/png', buffer: PNG });
  await expect(page.locator('.id-slot').getByText(CS['verify.uploaded'], { exact: true })).toHaveCount(2);
  await page.getByRole('button', { name: CS['verify.send'] }).click();
  await expect(page.locator('.verify-status')).toContainText(CS['verify.status.pending']);
  expect(await storageListApi('id-documents', `${jana.id}/`)).toEqual(['document.jpg', 'selfie.png']);

  // 3. The moderator, on a computer in English.
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 }, locale: 'en-US', baseURL });
  await stubThirdParties(ctx);
  const mp = await ctx.newPage();
  await signInPage(mp, mod);
  await mp.getByRole('button', { name: `Moderátor ${tag}`, exact: true }).click();
  await mp.getByRole('link', { name: EN['nav.moderation'] }).click();
  await expect(mp.getByRole('heading', { level: 1, name: EN['mod.title'] })).toBeVisible();
  const card = mp.getByRole('article', { name });
  await expect(card).toContainText(EN['mod.verify.kind.person']);
  await card.getByRole('button', { name: EN['mod.verify.show'] }).click();
  const images = card.locator('.mod-docs img');
  await expect(images).toHaveCount(2);
  for (const src of await images.evaluateAll((list) => list.map((i) => i.getAttribute('src')))) {
    expect(src.startsWith('blob:')).toBe(true);
  }
  await expect(card.getByLabel(EN['mod.verify.legalName'])).toHaveValue(name);
  await card.getByLabel(EN['mod.verify.adult']).check();
  await card.getByRole('button', { name: `Approve ${name}` }).click();
  await expect(card).toHaveCount(0);
  await expect(mp.locator('.toast').filter({ hasText: `Approved ${name}.` })).toBeVisible();

  // The log: the decision, and the look at the documents before it.
  await mp.getByRole('link', { name: EN['mod.tab.log'] }).click();
  const rows = mp.locator('.mod-log li').filter({ hasText: name });
  await expect(rows).toHaveCount(2);
  await expect(rows.nth(0)).toContainText(EN['mod.log.verify']);
  await expect(rows.nth(1)).toContainText(EN['mod.log.opened']);
  await ctx.close();

  // 4. The ID files are gone.
  expect(await storageListApi('id-documents', `${jana.id}/`)).toEqual([]);

  // 5. Signed out, anyone sees the badge on the job and on its card.
  const anon = await browser.newContext({ locale: 'en-US', baseURL });
  await stubThirdParties(anon);
  const ap = await anon.newPage();
  await ap.goto(`/#/job/${job.id}`);
  await expect(ap.getByRole('heading', { level: 1, name: title })).toBeVisible();
  await expect(ap.locator('main').getByText(EN['verify.badge.person'], { exact: true }).first()).toBeVisible();
  await ap.goto(`/#/jobs?q=${tag}`);
  const jobCard = ap.getByRole('article').filter({ hasText: title });
  await expect(jobCard.getByText(EN['verify.badge.person'], { exact: true })).toBeVisible();
  await anon.close();

  // 6. Jana's bell picks the decision up, and the notification is in Czech.
  await page.clock.fastForward('01:01');
  const bell = page.getByRole('link', { name: new RegExp(`^${CS['nav.notificationsUnread'].few.split('{count}')[0]}`) });
  await expect(async () => {
    const n = Number((await bell.first().getAttribute('aria-label')).match(/\d+/)[0]);
    expect(n).toBeGreaterThanOrEqual(1);
  }).toPass();
  await page.goto('/#/notifications');
  await expect(page.locator('.notif-list')).toContainText(CS['notif.verification.approved.title']);
  await expect(page.locator('.notif-list')).not.toContainText('Verification approved');
});
