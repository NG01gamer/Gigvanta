// Emails from Gigvanta: Settings → Emails.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, serviceRest, dbScalar, axeCheck } from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const en = strings('en');

test('Settings → Emails: Messages off stays off after a reload, in English and Czech', async ({ page, tag }) => {
  const w = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  dbScalar(`update auth.users set email = 't-${tag}@testy.gigvanta.eu', confirmation_sent_at = now() where id = '${w.id}'`);
  await signInPage(page, w);
  await page.goto('/#/settings/emails');
  const box = page.getByRole('region', { name: 'Emails' });
  await expect(box).toBeInViewport();
  await expect(box).toContainText(`We send them to t-${tag}@testy.gigvanta.eu.`);
  await expect(box).toContainText(en['settings.notifyEmails.applicationsWorker']);
  await box.getByRole('checkbox', { name: /^Messages you haven't opened/ }).uncheck();
  await expect(page.getByText('Saved.', { exact: true })).toBeVisible();
  await expect.poll(() => serviceRest('GET', `email_settings?select=messages&user_id=eq.${w.id}`)).toEqual([{ messages: 'off' }]);
  await page.reload();
  await expect(box.getByRole('checkbox', { name: /^Messages/ })).not.toBeChecked();
  await expect(box.getByRole('checkbox', { name: /^Applications/ })).toBeChecked();
  await expect(box.getByRole('checkbox', { name: /^Your account/ })).toBeChecked();
  await page.getByRole('button', { name: en['app.langSwitch'], exact: true }).click();
  await expect(page.getByRole('region', { name: 'E-maily' }).getByRole('checkbox', { name: /^Zprávy/ })).not.toBeChecked();
});

test('an address never confirmed, and a reserved one, say why no emails come', async ({ page, tag }) => {
  const e = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });   // @example.com: reserved
  dbScalar(`update auth.users set email = 'f-${tag}@testy.gigvanta.eu' where id = '${e.id}'`);
  await signInPage(page, e);
  await page.goto('/#/settings');
  const box = page.getByRole('region', { name: 'Emails' });
  await expect(box).toContainText(`We don't send these emails to f-${tag}@testy.gigvanta.eu, because this address was never confirmed.`);
  await expect(box.getByRole('checkbox')).toHaveCount(0);
  expect(await axeCheck(page)).toEqual([]);
  await page.setViewportSize({ width: 360, height: 740 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  const r = await signUpApi({ role: 'worker', age: 20, name: `Rez ${tag}` });
  dbScalar(`update auth.users set confirmation_sent_at = now() where id = '${r.id}'`);
  await signInPage(page, r);
  await page.goto('/#/settings/emails');
  await expect(page.getByRole('region', { name: 'Emails' })).toContainText(`We can't send emails to ${r.email}.`);
  await expect(page.getByRole('region', { name: 'Emails' }).getByRole('checkbox')).toHaveCount(0);
});

test('an employer reads the employer sentence for applications', async ({ page, tag }) => {
  const e = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  dbScalar(`update auth.users set email = 'e-${tag}@testy.gigvanta.eu', confirmation_sent_at = now() where id = '${e.id}'`);
  await signInPage(page, e);
  await page.goto('/#/settings/emails');
  const box = page.getByRole('region', { name: 'Emails' });
  await expect(box.getByRole('checkbox', { name: en['settings.notifyEmails.applicationsEmployer'] })).toBeChecked();
});
