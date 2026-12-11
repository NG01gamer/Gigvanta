// Emails from Gigvanta: Settings → Emails, and the stop page every email links to.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, serviceRest, dbScalar, axeCheck, fakeResendRequests,
  withFakeResend } from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const en = strings('en');
const cs = strings('cs');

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
  await expect(box.getByRole('checkbox', { name: en['settings.notifyEmails.account'] })).toBeChecked();
  // Job alerts are switched per search; the section says where.
  await expect(box).toContainText(en['settings.notifyEmails.alerts']);
  await expect(box.getByRole('link', { name: 'Saved searches' })).toHaveAttribute('href', '#/saved?tab=searches');
  await page.getByRole('button', { name: en['app.langSwitch'], exact: true }).click();
  await expect(page.getByRole('region', { name: 'E-maily' }).getByRole('checkbox', { name: /^Zprávy/ })).not.toBeChecked();
  // "Your account" also covers what a moderator changes in your jobs, posts or comments.
  await expect(page.getByRole('region', { name: 'E-maily' }).getByRole('checkbox', { name: cs['settings.notifyEmails.account'] }))
    .toBeChecked();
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
  await expect(box.getByRole('checkbox', { name: en['settings.notifyEmails.account'] })).toBeChecked();
  await expect(box).not.toContainText(en['settings.notifyEmails.alerts']);
});

test('a stop link does nothing until pressed, then Settings shows Off', async ({ page, tag }) => {
  const w = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  dbScalar(`update auth.users set email = 'p-${tag}@testy.gigvanta.eu', confirmation_sent_at = now() where id = '${w.id}'`);
  const tok = dbScalar(`select private.email_stop_token('${w.id}')`);
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto(`/#/email-off?t=${tok}&g=messages`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Stop emails about messages?');
  await expect(page.getByRole('button', { name: 'Stop all emails from Gigvanta' })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await serviceRest('GET', `email_settings?user_id=eq.${w.id}`)).toEqual([]);
  await page.getByRole('button', { name: 'Stop these emails' }).click();
  await expect(page.locator('main').getByRole('status')).toHaveText(/^Done\. You won't get these emails any more\./);
  await expect(page.getByRole('button', { name: /^Stop / })).toHaveCount(0);
  expect(page.url()).not.toContain(tok);
  expect(page.url()).toContain('#/email-off?g=messages&done=1');
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
  expect(await serviceRest('GET', `email_settings?select=applications,messages,account&user_id=eq.${w.id}`))
    .toEqual([{ applications: 'on', messages: 'off', account: 'on' }]);
  // A reload of the address that is left shows the same answer and sends nothing.
  await page.reload();
  await expect(page.locator('main').getByRole('status')).toHaveText(/^Done\./);
  await signInPage(page, w);
  await page.goto('/#/settings/emails');
  await expect(page.getByRole('region', { name: 'Emails' }).getByRole('checkbox', { name: /^Messages/ })).not.toBeChecked();
});

test('stop all, in Czech, signed in as someone else', async ({ page, tag }) => {
  const w = await signUpApi({ role: 'worker', age: 16, name: `Jana ${tag}` });
  const other = await signUpApi({ role: 'employer', age: null, name: `Jiný ${tag}` });
  const tok = dbScalar(`select private.email_stop_token('${w.id}')`);
  await signInPage(page, other);
  await page.getByRole('button', { name: en['app.langSwitch'], exact: true }).click();
  await page.goto(`/#/email-off?t=${tok}&g=account`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Zrušit e-maily o vašem účtu?');
  await page.getByRole('button', { name: 'Zrušit všechny e-maily od Gigvanty' }).click();
  await expect(page.locator('main').getByRole('status')).toHaveText(/^Hotovo\./);
  expect(await serviceRest('GET', `email_settings?select=applications,messages,account&user_id=eq.${w.id}`))
    .toEqual([{ applications: 'off', messages: 'off', account: 'off' }]);
  expect(await serviceRest('GET', `email_settings?user_id=eq.${other.id}`)).toEqual([]);
});

test('a damaged stop link, or an unknown group, says so', async ({ page }) => {
  await page.goto('/#/email-off?t=' + 'A'.repeat(44) + '&g=account');
  await page.getByRole('button', { name: 'Stop these emails' }).click();
  await expect(page.getByText("This link doesn't work. Sign in and change your emails in Settings.")).toBeVisible();
  await expect(page.getByRole('button', { name: /^Stop / })).toHaveCount(0);
  for (const q of ['g=account', 't=&g=account', 't=' + 'A'.repeat(44) + '&g=weekly', 't=' + 'A'.repeat(44) + '&g=title',
    'g=weekly&done=1']) {
    await page.goto('/#/email-off?' + q);
    await expect(page.getByText("This link doesn't work.", { exact: false })).toBeVisible();
    await expect(page.getByRole('button', { name: /^Stop / })).toHaveCount(0);
  }
  expect(await axeCheck(page)).toEqual([]);
});

test('the stop link from a sent email works', async ({ page, tag }) => {
  const w = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  const to = `t-${tag}@testy.gigvanta.eu`;
  dbScalar(`update auth.users set email = '${to}', confirmation_sent_at = now() where id = '${w.id}'`);
  await withFakeResend(async () => {
    expect(dbScalar(`select private.email_send_test('${to}')->>'batch'`)).toMatch(/^[0-9a-f-]{36}$/);
    await expect.poll(async () => (await fakeResendRequests()).some((r) => r.body?.[0]?.to?.[0] === to)).toBe(true);
  });
  const req = (await fakeResendRequests()).findLast((r) => r.body?.[0]?.to?.[0] === to);
  const link = /href="https:\/\/gigvanta\.eu\/(#\/email-off\?[^"]+)"/.exec(req.body[1].html)[1].replaceAll('&amp;', '&');
  await page.goto(`/${link}`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Stop emails about messages?');
  await page.getByRole('button', { name: 'Stop these emails' }).click();
  await expect(page.locator('main').getByRole('status')).toContainText('Done.');
  expect(await serviceRest('GET', `email_settings?select=messages&user_id=eq.${w.id}`)).toEqual([{ messages: 'off' }]);
});
