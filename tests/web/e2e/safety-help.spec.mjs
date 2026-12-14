// Where to get help at once (112, Linka bezpečí 116 111, the labour inspectorate)
// next to every report and block dialog, in the "Under 18?" box and the guide;
// a suspended account told so when it signs in, with the address to write to;
// 8-digit reset codes; and email-link sessions that are ended at once.
import { test, expect, signUpApi, signInPage, newJobApi, stubThirdParties, axeCheck, makeAdmin, stackEnv,
  useSuspensionContact, suspendApi, restAs, PASSWORD } from './fixtures.mjs';

const HELP = [['tel:112', '112'], ['tel:116111', '116 111'], ['https://www.suip.cz/', 'SÚIP']];

async function expectHelpLine(scope) {
  const box = scope.locator('[data-help-line]');
  await expect(box).toHaveCount(1);
  for (const [href, text] of HELP) await expect(box.locator(`a[href="${href}"]`)).toHaveText(text);
  return box;
}

const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

test('the report and block dialogs, the Under 18 box and the guide say where to get help at once', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, min_age: 15 });
  await signInPage(page, await signUpApi({ role: 'worker', age: 16 }));
  await page.goto(`/#/job/${job.id}`);

  const box = page.getByRole('region', { name: 'Under 18?' });
  const inBox = await expectHelpLine(box);
  await expect(inBox.getByRole('heading', { level: 3, name: 'Need help now?' })).toBeVisible();
  await expect(inBox).toContainText('In danger, call 112.');
  await expect(inBox).toContainText('Under 18 and need to talk to someone? Linka bezpečí: 116 111, free, day and night.');
  await expect(inBox.getByRole('link', { name: 'Call Linka bezpečí on 116 111' })).toHaveAttribute('href', 'tel:116111');
  await expect(inBox.getByRole('link', { name: /^SÚIP, the labour inspectorate/ })).toHaveAttribute('target', '_blank');

  await page.getByRole('button', { name: 'Report job' }).click();
  const report = page.getByRole('dialog', { name: `Report Sobota ${tag}` });
  await expectHelpLine(report);
  await expect(report.getByRole('link', { name: 'Call 112' })).toBeVisible();
  await report.getByRole('button', { name: 'Cancel' }).click();

  await page.getByRole('button', { name: 'Block employer' }).click();
  const block = page.getByRole('dialog', { name: `Block Zahrada ${tag}?` });
  await expectHelpLine(block);
  await block.getByRole('button', { name: 'Cancel' }).click();
  await expect(page.getByRole('button', { name: 'Block employer' })).toBeFocused();

  await page.goto('/#/guide');
  const guide = page.getByRole('region', { name: 'Need help now?' });
  await expectHelpLine(guide);
});

test('the "already reported" dialog says where to get help too, in both languages', async ({ browser, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, min_age: 15 });
  for (const [locale, button, title] of [['en-US', 'Reported', `You've already reported Sobota ${tag}`],
                                         ['cs-CZ', 'Nahlášeno', `Už jste nahlásili: Sobota ${tag}`]]) {
    // A fresh account for each language.
    const worker = await signUpApi({ role: 'worker', age: 16 });
    await restAs(worker, 'POST', 'reports', { target_kind: 'job', target_id: job.id, reason: 'Something else' });
    const context = await browser.newContext({ bypassCSP: true, locale });
    await stubThirdParties(context);
    const page = await context.newPage();
    await signInPage(page, worker);
    await page.goto(`/#/job/${job.id}`);
    await page.getByRole('button', { name: button, exact: true }).click();
    const dialog = page.getByRole('dialog', { name: title });
    await expect(dialog).toBeVisible();
    await expectHelpLine(dialog);
    await page.keyboard.press('Escape');
    await expect(page.locator('dialog[open]')).toHaveCount(0);
    await context.close();
  }
});

test('the help line is accessible and fits a phone, light and dark, in both languages', async ({ browser, tag }) => {
  test.setTimeout(180000);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, min_age: 15 });
  const young = await signUpApi({ role: 'worker', age: 16 });
  for (const theme of ['light', 'dark']) {
    for (const locale of ['en-US', 'cs-CZ']) {
      const context = await browser.newContext({ bypassCSP: true, viewport: { width: 360, height: 740 }, locale });
      await stubThirdParties(context);
      await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
      const page = await context.newPage();
      await signInPage(page, young);
      const check = async (where) => {
        expect(await noOverflow(page), `${theme} ${locale} ${where}`).toBeLessThanOrEqual(0);
        const problems = (await axeCheck(page)).map((v) => `${theme} ${locale} ${where}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
        expect(problems).toEqual([]);
      };
      await page.goto(`/#/job/${job.id}`);
      await expect(page.locator('.youth-box [data-help-line]')).toBeVisible();
      await check('job page');
      // The report dialog, then the block dialog.
      const names = locale === 'en-US' ? ['Report job', 'Block employer'] : ['Nahlásit nabídku', 'Zablokovat zaměstnavatele'];
      for (const name of names) {
        await page.getByRole('button', { name, exact: true }).click();
        await expect(page.locator('dialog[open] [data-help-line]')).toBeVisible();
        await check(`${name} dialog`);
        await page.keyboard.press('Escape');
        await expect(page.locator('dialog[open]')).toHaveCount(0);
      }
      await page.goto('/#/guide');
      await expect(page.locator('#guide-help [data-help-line]')).toBeVisible();
      await check('guide');
      await context.close();
    }
  }
});

test('a suspended account is told so when it signs in, with the address to write to', async ({ browser, tag }) => {
  const contact = useSuspensionContact();
  const me = await makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Admin ${tag}` }));
  const user = await signUpApi({ role: 'worker', age: 20, name: `Pozastavená ${tag}` });
  await suspendApi(me, user, 'Spam');
  for (const [locale, text] of [
    ['en-US', `Your account is suspended. To ask about it, write to ${contact}.`],
    ['cs-CZ', `Váš účet je pozastavený. Pokud se chcete na cokoli zeptat, napište na ${contact}.`],
  ]) {
    const context = await browser.newContext({ locale, viewport: { width: 360, height: 740 } });
    await stubThirdParties(context);
    const page = await context.newPage();
    await page.goto('/#/sign-in');
    await page.locator('#si-email').fill(user.email);
    await page.locator('#si-password').fill(PASSWORD);
    await page.locator('form button[type="submit"]').click();
    await expect(page.getByRole('alert').filter({ hasText: text })).toBeVisible();
    await expect(page.locator('#si-password')).toBeFocused();
    expect(await page.evaluate(() => localStorage.getItem('gv.session'))).toBe(null);
    await context.close();
  }
});

test('a reset code of 8 digits signs in; anything but 6 to 10 digits is refused before it is sent', async ({ page }) => {
  const user = await signUpApi({ role: 'worker' });
  const verifies = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/verify')) verifies.push(r.postDataJSON()); });
  await page.goto('/#/forgot');
  await page.getByLabel('Email').fill(user.email);
  await page.getByRole('button', { name: 'Send code' }).click();
  const code = page.getByLabel('Code from the email');
  await expect(code).toBeFocused();
  await expect(code).toHaveAttribute('inputmode', 'numeric');
  await expect(code).toHaveAttribute('autocomplete', 'one-time-code');
  await page.getByLabel('New password', { exact: true }).fill('Nove-heslo-123');
  await page.getByLabel('New password again').fill('Nove-heslo-123');
  for (const bad of ['12345', '12345678901', 'abcdefgh']) {
    await code.fill(bad);
    await page.getByRole('button', { name: 'Set password and sign in' }).click();
    await expect(page.getByText('Enter the whole code from the email, digits only.')).toBeVisible();
  }
  expect(verifies).toEqual([]);

  // The code from the email, as the stack's Auth makes it: 8 digits (pasted with a space).
  const { SUPABASE_URL, SUPABASE_SERVICE_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/auth/v1/admin/generate_link`, {
    method: 'POST',
    headers: { apikey: SUPABASE_SERVICE_KEY, Authorization: `Bearer ${SUPABASE_SERVICE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ type: 'recovery', email: user.email }),
  });
  const link = await r.json();
  const otp = link.email_otp || (link.properties && link.properties.email_otp);
  expect(otp).toMatch(/^\d{8}$/);
  await code.fill(`${otp.slice(0, 4)} ${otp.slice(4)}`);
  await page.getByRole('button', { name: 'Set password and sign in' }).click();
  await expect(page.getByText("Password changed. You're signed in.")).toBeVisible();
  expect(verifies).toEqual([{ type: 'recovery', email: user.email, token: otp }]);
});

test('a session from an email link is ended at once, and its tokens leave the address bar', async ({ page }) => {
  const user = await signUpApi({ role: 'worker' });
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const signIn = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=password`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: user.email, password: user.password }),
  });
  const s = await signIn.json();
  const logouts = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/logout')) logouts.push(r.headers().authorization); });
  await page.goto('/');
  await page.goto(`/#access_token=${s.access_token}&expires_in=3600&refresh_token=${s.refresh_token}&token_type=bearer&type=recovery`);
  await expect(page.getByText('Email confirmed. Sign in to continue.')).toBeVisible();
  expect(new URL(page.url()).hash).toBe('#/');
  expect(logouts).toEqual([`Bearer ${s.access_token}`]);
  // Its refresh token, left in the browser's history, is worth nothing now.
  const again = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=refresh_token`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ refresh_token: s.refresh_token }),
  });
  expect(again.ok).toBe(false);
  expect(await page.evaluate(() => JSON.stringify(localStorage))).not.toContain(s.refresh_token);
});

test('an email link opened in a fresh tab ends its session on the first load, leaving no token in history', async ({ context }) => {
  const user = await signUpApi({ role: 'worker' });
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const signIn = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=password`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: user.email, password: user.password }),
  });
  const s = await signIn.json();
  // A new tab, as when the link is opened from the email: main.js runs from scratch
  // (takeAuthFragment), not the router's hashchange of an already open page.
  const page = await context.newPage();
  const logouts = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/logout')) logouts.push(r.headers().authorization); });
  await page.goto(`/#access_token=${s.access_token}&expires_in=3600&refresh_token=${s.refresh_token}&token_type=bearer&type=signup`);
  await expect(page.getByText('Email confirmed. Sign in to continue.')).toBeVisible();
  expect(new URL(page.url()).hash).toBe('#/');
  expect(page.url()).not.toContain('access_token');
  // The new tab's only other entry is its blank start: Back never brings the token back.
  expect(await page.evaluate(() => history.length)).toBeLessThanOrEqual(2);
  await expect.poll(() => logouts).toEqual([`Bearer ${s.access_token}`]);
  const again = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=refresh_token`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ refresh_token: s.refresh_token }),
  });
  expect(again.ok).toBe(false);
  expect(await page.evaluate(() => JSON.stringify(localStorage))).not.toContain(s.refresh_token);
  await page.goBack();
  expect(page.url()).not.toContain('access_token');
});
