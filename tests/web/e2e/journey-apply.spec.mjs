// The whole way from a new account to a place: a 17-year-old signs up on a phone
// in Czech, finds a job, applies and writes to the employer; the employer, on a
// computer in English, accepts and answers; the worker sees both.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, newJobApi, stubThirdParties, uniqueEmail, pragueYear, PASSWORD }
  from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const CS = strings('cs');
const EN = strings('en');
const fill = (s, params) => s.replace(/\{(\w+)\}/g, (_, k) => params[k]);

test.use({ clock: true, locale: 'cs-CZ', viewport: { width: 360, height: 740 }, hasTouch: true });

test('sign up → apply → chat → employer accepts @desktop', async ({ page, browser, tag, baseURL }) => {
  test.setTimeout(120_000);
  // 1. An employer has posted a job.
  const employer = await signUpApi({ role: 'employer', age: null, name: `Kavárna Test ${tag}` });
  const title = `Hlídání psa v Letenských sadech ${tag}`;
  const job = await newJobApi(employer, { title, category: 'Pet sitting', location: 'Praha 7',
                                          payment_type: 'hourly', payment: 180 });

  // 2. The worker signs up on a phone, in Czech.
  const name = `Eliška ${tag}`;
  const email = uniqueEmail();
  await page.goto('/#/sign-up');
  await expect(page.getByRole('heading', { level: 1, name: CS['auth.signUp.title'] })).toBeVisible();
  await page.getByRole('radio', { name: CS['auth.role.worker'] }).check();
  await page.getByLabel(CS['auth.fullName']).fill(name);
  await page.getByLabel(CS['auth.email']).fill(email);
  await page.getByLabel(CS['auth.password']).fill(PASSWORD);
  await page.getByLabel(CS['auth.birthYear']).fill(String(pragueYear() - 17));
  await page.getByRole('button', { name: CS['auth.signUp.button'] }).click();
  await expect(page).toHaveURL(/#\/jobs$/);

  // Finds the job without the accents, opens it and sees the employer isn't verified.
  await page.getByRole('searchbox', { name: CS['jobs.search'] }).fill(`letenskych ${tag}`);
  await page.getByRole('article').filter({ hasText: tag }).getByRole('link', { name: title }).click();
  await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
  await expect(page.locator('main').getByText(CS['verify.badge.unverified'], { exact: true }).first()).toBeVisible();

  // Applies.
  const applyFor = fill(CS['job.applyFor'], { title });
  await page.getByRole('button', { name: applyFor }).first().click();
  const dialog = page.getByRole('dialog', { name: applyFor });
  await dialog.getByLabel(CS['apply.cover']).fill('Ráda pomůžu');
  await dialog.getByRole('button', { name: CS['apply.send'] }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.getByText(CS['job.applied'], { exact: true }).first()).toBeVisible();

  // Writes to the employer; the chat says how to stay safe.
  await page.getByRole('button', { name: CS['applications.message'] }).click();
  await expect(page).toHaveURL(/#\/messages\/[0-9a-f-]{36}$/);
  const convId = page.url().split('/').pop();
  const composer = page.getByRole('textbox', { name: CS['msg.write'] });
  await composer.fill('Dobrý den, kdy mohu začít?');
  await page.getByRole('button', { name: CS['msg.send'], exact: true }).click();
  await expect(composer).toHaveValue('');
  await expect(page.getByRole('listitem').filter({ hasText: 'Dobrý den, kdy mohu začít?' })).toBeVisible();
  await expect(page.getByRole('note')).toHaveText(CS['safety.note.minor']);

  // 3. The employer, on a computer in English.
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 }, locale: 'en-US',
                                         baseURL });
  await stubThirdParties(ctx);
  const boss = await ctx.newPage();
  await boss.goto('/#/sign-in');
  await boss.getByLabel('Email').fill(employer.email);
  await boss.getByLabel('Password').fill(employer.password);
  await boss.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(boss.getByRole('button', { name: `Kavárna Test ${tag}`, exact: true })).toBeVisible();
  // A new application and a new message.
  const bossBell = boss.getByRole('link', { name: /^Notifications, \d+ unread$/ });
  await expect(async () => {
    const n = Number((await bossBell.getAttribute('aria-label')).match(/\d+/)[0]);
    expect(n).toBeGreaterThanOrEqual(2);
  }).toPass();

  await boss.goto(`/#/my-jobs/${job.id}`);
  // She is 16, so her profile started private: the employer sees "Eliška T.".
  const shown = 'Eliška T.';
  const row = boss.getByRole('article', { name: shown });
  await expect(row).toContainText('Ráda pomůžu');
  await row.getByRole('button', { name: `Accept ${shown}` }).click();
  await expect(boss.locator('.toast').filter({ hasText: `Accepted ${shown}. They'll be told.` })).toBeVisible();
  await expect(row).toContainText(EN['app_status.accepted']);

  await boss.getByRole('navigation', { name: 'Main' }).filter({ visible: true }).getByRole('link', { name: /^Messages/ }).click();
  await boss.locator(`.inbox-list a[href="#/messages/${convId}"]`).click();
  await expect(boss.getByRole('listitem').filter({ hasText: 'Dobrý den, kdy mohu začít?' })).toBeVisible();
  await expect(boss.getByRole('note')).toHaveText(EN['safety.note.adult']);
  const bossComposer = boss.getByRole('textbox', { name: 'Write a message' });
  await bossComposer.fill('Zítra v 10.');
  await boss.getByRole('button', { name: 'Send', exact: true }).click();
  await expect(bossComposer).toHaveValue('');
  await expect(boss.getByRole('listitem').filter({ hasText: 'Zítra v 10.' })).toBeVisible();
  await ctx.close();

  // 4. The worker's open thread picks the answer up, then the bell the acceptance.
  await page.clock.fastForward('00:21');
  await expect(page.getByRole('listitem').filter({ hasText: 'Zítra v 10.' })).toBeVisible();
  await page.clock.fastForward('01:01');
  const bell = page.getByRole('link', { name: new RegExp(`^${CS['nav.notificationsUnread'].few.split('{count}')[0]}`) });
  await expect(async () => {
    const n = Number((await bell.first().getAttribute('aria-label')).match(/\d+/)[0]);
    expect(n).toBeGreaterThanOrEqual(1);
  }).toPass();

  // My applications: accepted, and starting is what comes next.
  await page.goto('/#/applications');
  const app = page.getByRole('article', { name: title });
  await expect(app.locator('.timeline-accepted')).toHaveClass(/timeline-done/);
  await expect(app.locator('.timeline-started')).toHaveAttribute('aria-current', 'step');

  // The notification is in Czech.
  await page.goto('/#/notifications');
  await expect(page.locator('.notif-list')).toContainText(CS['notif.application_status.accepted.title']);
  await expect(page.locator('.notif-list')).toContainText(fill(CS['notif.application_status.accepted.body'], { job: title }));
  await expect(page.locator('.notif-list')).not.toContainText('Application accepted');
});
