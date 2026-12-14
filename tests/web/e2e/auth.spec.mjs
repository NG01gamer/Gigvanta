// Sign in, create account, forgot password, email links and the bot check.
import { test, expect, signUpApi, signInPage, newJobApi, uniqueEmail, pragueYear, stackEnv, PASSWORD,
         TURNSTILE_TEST_KEY } from './fixtures.mjs';

const YEAR = pragueYear();
const visible = (loc) => loc.filter({ visible: true });
const signInLink = (page) => visible(page.getByRole('link', { name: 'Sign in', exact: true })).first();
const accountButton = (page, name) => page.getByRole('button', { name, exact: true });
const stored = (page, key) => page.evaluate((k) => localStorage.getItem(k), key);

/** A real GoTrue session for this user (grant_type=password), as GoTrue sends it. */
async function passwordSession(user) {
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=password`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: user.email, password: user.password }),
  });
  expect(r.ok).toBe(true);
  return r.json();
}

async function fillSignUp(page, { role = 'Find work', name = 'Eva Testová', email, password = PASSWORD, year } = {}) {
  await page.getByRole('radio', { name: role }).check();
  await page.getByLabel(role === 'Find work' ? 'Full name' : 'Name or organisation').fill(name);
  await page.getByLabel('Email').fill(email || uniqueEmail());
  await page.getByLabel('Password').fill(password);
  if (year !== undefined) await page.getByLabel('Year of birth').fill(String(year));
}

test('worker signs up, signs out and signs in', async ({ page }) => {
  const email = uniqueEmail();
  await page.goto('/#/sign-up');
  await expect(page.getByRole('heading', { level: 1, name: 'Create your account' })).toBeVisible();
  // 16 by the year: the profile starts private, so the header shows "Eva T.".
  await fillSignUp(page, { email, year: YEAR - 17 });
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page).toHaveURL(/#\/jobs$/);
  await expect(accountButton(page, 'Eva T.')).toBeVisible();

  await accountButton(page, 'Eva T.').click();
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(signInLink(page)).toBeVisible();
  expect(await stored(page, 'gv.session')).toBe(null);

  await signInLink(page).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Sign in' })).toBeVisible();
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(accountButton(page, 'Eva T.')).toBeVisible();
  await expect(page).toHaveURL(/#\/jobs$/);
});

test("under-15 can't sign up", async ({ page }) => {
  const signups = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/signup')) signups.push(r.url()); });
  await page.goto('/#/sign-up');
  await fillSignUp(page, { year: YEAR - 14 });
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page.getByText('You need to be at least 15 to join Gigvanta as a worker.')).toBeVisible();
  await expect(page.getByLabel('Year of birth')).toBeFocused();
  await expect(page.getByLabel('Year of birth')).toHaveAttribute('aria-invalid', 'true');
  expect(signups).toEqual([]);
});

test('the year of birth note and the name label follow the role', async ({ page }) => {
  await page.goto('/#/sign-up');
  await page.getByRole('radio', { name: 'Hire people' }).check();
  await expect(page.getByLabel('Name or organisation')).toBeVisible();
  // Employers give a year of birth too: they must be 18 or over.
  await expect(page.getByLabel('Year of birth')).toBeVisible();
  await expect(page.getByText('Employers must be 18 or over (Czech law).', { exact: false })).toBeVisible();
  // The example year is one an employer may give (30), not a 17-year-old's.
  await expect(page.getByText(`Four digits, for example ${YEAR - 30}`)).toBeVisible();
  await expect(page.getByText(/open jobs/)).toBeVisible();
  await expect(page.getByText('New profiles start private', { exact: false })).toBeHidden();
  await page.getByRole('radio', { name: 'Find work' }).check();
  await expect(page.getByLabel('Full name')).toBeVisible();
  await expect(page.getByLabel('Year of birth')).toBeVisible();
  await expect(page.getByText('Workers must be at least 15.', { exact: false })).toBeVisible();
  await expect(page.getByText(`Four digits, for example ${YEAR - 18}`)).toBeVisible();
  // New workers' profiles start private; under 18 it stays private and off the website.
  await expect(page.getByText('Under 18, your profile stays private', { exact: false })).toBeVisible();
  await expect(page.getByText('New profiles start private: people see only your first name and initial', { exact: false }))
    .toBeVisible();
  await expect(page.getByRole('link', { name: 'How we handle your data' })).toHaveAttribute('href', '#/privacy');
  await expect(page.getByText("Gigvanta doesn't handle payments. Each job shows whether its employer is verified.")).toBeVisible();
});

test("an employer under 18 can't sign up, and one of 18 can", async ({ page }) => {
  const signups = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/signup')) signups.push(r.postDataJSON()); });
  await page.goto('/#/sign-up');
  await fillSignUp(page, { role: 'Hire people', name: 'Kavárna Mladá' });
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page.getByText('Enter the year you were born, e.g. 1990.')).toBeVisible();
  await expect(page.getByLabel('Year of birth')).toBeFocused();
  await page.getByLabel('Year of birth').fill(String(YEAR - 18));   // 17
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page.getByText('Employers on Gigvanta must be 18 or over.')).toBeVisible();
  await expect(page.getByLabel('Year of birth')).toHaveAttribute('aria-invalid', 'true');
  expect(signups).toEqual([]);

  await page.getByLabel('Year of birth').fill(String(YEAR - 19));   // 18
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page).toHaveURL(/#\/jobs$/);
  await expect(accountButton(page, 'Kavárna Mladá')).toBeVisible();
  expect(signups.map((b) => b.data)).toEqual([{ full_name: 'Kavárna Mladá', role: 'employer', birth_year: YEAR - 19 }]);
});

test('wrong password is explained', async ({ page }) => {
  const user = await signUpApi({ role: 'worker' });
  await page.goto('/#/sign-in');
  await page.getByLabel('Email').fill(user.email);
  await page.getByLabel('Password').fill('not-the-password');
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(page.getByText("That email and password don't match an account.")).toBeVisible();
  expect(await stored(page, 'gv.session')).toBe(null);
});

test('sign in goes back to where it was asked for', async ({ page }) => {
  const user = await signUpApi({ role: 'worker' });
  await page.goto(`/#/sign-in?next=${encodeURIComponent('#/guide')}`);
  await page.getByLabel('Email').fill(user.email);
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(page).toHaveURL(/#\/guide$/);
});

test('sign-up asks to check email when confirmation is on', async ({ page }) => {
  const email = uniqueEmail();
  await page.route('**/auth/v1/signup*', (route) => route.fulfill({
    status: 200, contentType: 'application/json',
    body: JSON.stringify({ id: '3f2504e0-4f89-11d3-9a0c-0305e82c3301', email, aud: 'authenticated',
                           confirmation_sent_at: new Date().toISOString(), user_metadata: {} }),
  }));
  await page.goto('/#/sign-up');
  await fillSignUp(page, { email, year: YEAR - 18 });
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page.getByText(`Almost done: open the link we sent to ${email}, then sign in.`)).toBeVisible();
  await expect(page.getByRole('button', { name: 'Eva Testová' })).toHaveCount(0);
  expect(await stored(page, 'gv.session')).toBe(null);
  expect(JSON.parse(await stored(page, 'gv.pkce')).email).toBe(email);
});

test('confirm link signs in', async ({ page }) => {
  const user = await signUpApi({ role: 'worker', name: 'Linda Odkazová' });
  const session = await passwordSession(user);
  const verifier = 'v'.repeat(43);
  let body = null;
  await page.route('**/auth/v1/token?grant_type=pkce', async (route) => {
    body = route.request().postDataJSON();
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(session) });
  });
  await page.goto('/#/guide');
  await page.evaluate(([v, e]) => localStorage.setItem('gv.pkce', JSON.stringify({ verifier: v, email: e, until: Date.now() + 3600e3 })),
    [verifier, user.email]);
  await page.goto('/?code=test-code');
  await expect(page.getByText("Email confirmed. You're signed in.")).toBeVisible();
  await expect(accountButton(page, 'Linda Odkazová')).toBeVisible();
  expect(new URL(page.url()).search).toBe('');
  expect(new URL(page.url()).hash).toBe('#/');
  expect(body).toEqual({ auth_code: 'test-code', code_verifier: verifier });
  expect(await stored(page, 'gv.pkce')).toBe(null);
});

test('a token link from elsewhere does not sign in', async ({ page }) => {
  const other = await passwordSession(await signUpApi({ role: 'worker' }));
  const link = `/#access_token=${other.access_token}&expires_in=3600&refresh_token=${other.refresh_token}&token_type=bearer&type=signup`;
  await page.goto('/');
  await page.goto(link);
  await expect(page.getByText('Email confirmed. Sign in to continue.')).toBeVisible();
  expect(new URL(page.url()).hash).toBe('#/');
  await expect(signInLink(page)).toBeVisible();
  expect(await stored(page, 'gv.session')).toBe(null);

  // Signed in as someone else, the link leaves that session alone.
  const me = await signUpApi({ role: 'worker', name: 'Petr Jinak' });
  await signInPage(page, me);
  await expect(accountButton(page, 'Petr Jinak')).toBeVisible();
  const before = await stored(page, 'gv.session');
  await page.goto(link);
  await expect(page.getByText('Email confirmed. Sign in to continue.')).toBeVisible();
  expect(await stored(page, 'gv.session')).toBe(before);
  await expect(accountButton(page, 'Petr Jinak')).toBeVisible();
});

test('sign-out in one tab signs out the other', async ({ page }) => {
  const user = await signUpApi({ role: 'employer', age: null, name: 'Kavárna Dvojka' });
  await signInPage(page, user);
  const page2 = await page.context().newPage();
  await page2.goto('/');
  await expect(accountButton(page, 'Kavárna Dvojka')).toBeVisible();
  await expect(accountButton(page2, 'Kavárna Dvojka')).toBeVisible();
  await accountButton(page, 'Kavárna Dvojka').click();
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(signInLink(page2)).toBeVisible({ timeout: 2000 });
  await expect(accountButton(page2, 'Kavárna Dvojka')).toHaveCount(0);
});

test('the header offers create account while sign-up is open @desktop', async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.goto('/');
  await page.locator('header').getByRole('link', { name: 'Create account' }).click();
  await expect(page).toHaveURL(/#\/sign-up$/);
  await expect(page.getByRole('heading', { level: 1, name: 'Create your account' })).toBeFocused();
});

test('sign-up closed hides create account @desktop', async ({ page, tag }) => {
  const job = await newJobApi(await signUpApi({ role: 'employer', age: null }), { title: `Kino ${tag}` });
  // The test server's gigvanta:signup-open tag set to "0" closes sign-up, as SIGNUP_OPEN = false does.
  // Chromium treats a page a test fulfilled as public, so it needs leave to reach the local stack.
  await page.context().grantPermissions(['local-network-access']);
  await page.route(/\/(index\.html)?(\?.*)?$/, async (route) => {
    const res = await route.fetch();
    const text = (await res.text()).replace('<meta name="gigvanta:signup-open" content="1">', '<meta name="gigvanta:signup-open" content="0">');
    await route.fulfill({ response: res, body: text });
  });
  await page.goto('/');
  await expect(signInLink(page)).toBeVisible();
  await expect(page.getByRole('link', { name: 'Create account' })).toHaveCount(0);
  await page.goto('/#/sign-in');
  await expect(page.getByRole('heading', { level: 1, name: 'Sign in' })).toBeVisible();
  await expect(page.getByRole('link', { name: /Create (account|one)/ })).toHaveCount(0);
  await page.goto('/#/sign-up');
  await expect(page.getByText('Creating accounts on the website opens soon. You can sign in if you already have an account.')).toBeVisible();
  await expect(page.locator('main').getByRole('link', { name: 'Sign in' })).toHaveAttribute('href', '#/sign-in');
  await expect(page.getByLabel('Email')).toHaveCount(0);
  // Apply while signed out leads to sign-in, which offers no new account either.
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('link', { name: `Apply for Kino ${tag}` }).first().click();
  await expect(page.getByRole('heading', { level: 1, name: 'Sign in' })).toBeVisible();
  await expect(page.getByRole('link', { name: /Create (account|one)/ })).toHaveCount(0);
});

test('forgot password asks for the code', async ({ page }) => {
  const user = await signUpApi({ role: 'worker' });
  await page.goto('/#/sign-in');
  await page.getByRole('link', { name: 'Forgot your password?' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Reset your password' })).toBeVisible();
  await page.getByLabel('Email').fill(user.email);
  await page.getByRole('button', { name: 'Send code' }).click();
  await expect(page.getByText(new RegExp(`^If ${user.email.replace(/[.+]/g, '\\$&')} has a Gigvanta account`))).toBeVisible();
  await page.getByLabel('Code from the email').fill('000000');
  await page.getByLabel('New password', { exact: true }).fill('Another-pass-456');
  await page.getByLabel('New password again').fill('Another-pass-456');
  await page.getByRole('button', { name: 'Set password and sign in' }).click();
  await expect(page.getByText("That code isn't right or has expired. Ask for a new one.")).toBeVisible();
  expect(await stored(page, 'gv.session')).toBe(null);
});

test('the two new passwords must match', async ({ page }) => {
  const verifies = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/verify')) verifies.push(r.url()); });
  await page.goto('/#/forgot');
  await page.getByLabel('Email').fill(uniqueEmail());
  await page.getByRole('button', { name: 'Send code' }).click();
  await page.getByLabel('Code from the email').fill('123456');
  await page.getByLabel('New password', { exact: true }).fill('Another-pass-456');
  await page.getByLabel('New password again').fill('Another-pass-789');
  await page.getByRole('button', { name: 'Set password and sign in' }).click();
  await expect(page.getByText("The two passwords aren't the same.")).toBeVisible();
  await expect(page.getByLabel('New password again')).toBeFocused();
  expect(verifies).toEqual([]);
});

test('sign-up server failure is explained', async ({ page }) => {
  await page.route('**/auth/v1/signup*', (route) => route.fulfill({
    status: 500, contentType: 'application/json', body: JSON.stringify({ msg: 'Database error saving new user' }),
  }));
  await page.goto('/#/sign-up');
  await fillSignUp(page, { year: YEAR - 18 });
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page.getByText("Gigvanta couldn't create the account. Check your details and try again.")).toBeVisible();
  await expect(page.getByText('Database error')).toHaveCount(0);
});

/** Holds the Turnstile script back until release() is called, as a slow network or a busy
 *  computer does; a form filled in at once (a password manager) is sent before the check is done. */
async function holdBotCheck(page) {
  let release;
  const held = new Promise((r) => { release = r; });
  await page.context().route('https://challenges.cloudflare.com/**', async (route) => {
    await held;
    await route.fallback();
  });
  return release;
}

test('a form sent before the bot check is done waits for it, then goes', async ({ page }) => {
  const recovers = [];
  page.on('request', (r) => { if (r.url().includes('/auth/v1/recover')) recovers.push(r.postDataJSON()); });
  const release = await holdBotCheck(page);
  const user = await signUpApi({ role: 'worker' });
  await page.goto('/#/forgot');
  await page.getByLabel('Email').fill(user.email);
  await page.getByRole('button', { name: 'Send code' }).click();
  // Waiting for the check, not asking to try again; nothing is sent yet.
  await expect(page.getByRole('button', { name: 'Please wait…' })).toBeDisabled();
  await expect(page.getByRole('alert')).toHaveCount(0);
  expect(recovers).toEqual([]);
  release();
  await expect(page.getByText(new RegExp(`^If ${user.email.replace(/[.+]/g, '\\$&')} has a Gigvanta account`))).toBeVisible();
  expect(recovers).toEqual([expect.objectContaining({
    email: user.email, gotrue_meta_security: { captcha_token: expect.stringMatching(/^stub-token-\d+$/) } })]);
});

test.describe('a bot check that never finishes', () => {
  test.use({ clock: true });
  test('asks to wait after ten seconds, and sends nothing', async ({ page }) => {
    const tokens = [];
    page.on('request', (r) => { if (r.url().includes('/auth/v1/token')) tokens.push(r.url()); });
    await holdBotCheck(page);
    const user = await signUpApi({ role: 'worker' });
    await page.goto('/#/sign-in');
    await page.getByLabel('Email').fill(user.email);
    await page.getByLabel('Password').fill(user.password);
    await page.getByRole('button', { name: 'Sign in', exact: true }).click();
    await expect(page.getByRole('button', { name: 'Signing in…' })).toBeDisabled();
    await page.clock.runFor(10000);
    await expect(page.getByText("Wait a moment for the check that you're not a bot to finish, then try again.")).toBeVisible();
    await expect(page.getByRole('button', { name: 'Sign in', exact: true })).toBeEnabled();
    expect(tokens).toEqual([]);
  });
});

test('the bot check token goes with sign-in, sign-up and reset', async ({ page }) => {
  const sent = {};
  page.on('request', (r) => {
    const m = /\/auth\/v1\/(signup|token\?grant_type=password|recover)/.exec(r.url());
    if (m) sent[m[1].replace(/\?.*/, '')] = r.postDataJSON().gotrue_meta_security;
  });
  const user = await signUpApi({ role: 'worker' });
  await page.goto('/#/sign-in');
  await expect.poll(() => page.evaluate(() => window.__turnstile && window.__turnstile.renders.length)).toBe(1);
  expect(await page.evaluate(() => window.__turnstile.renders[0])).toEqual({ sitekey: TURNSTILE_TEST_KEY, language: 'en' });
  await page.getByLabel('Email').fill(user.email);
  await page.getByLabel('Password').fill('wrong-password');
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(page.getByText("That email and password don't match an account.")).toBeVisible();
  expect(sent.token).toEqual({ captcha_token: expect.stringMatching(/^stub-token-\d+$/) });

  // A token is used once: the next try sends a new one.
  const first = sent.token.captcha_token;
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect.poll(() => sent.token.captcha_token).not.toBe(first);

  const renders = await page.evaluate(() => window.__turnstile.renders.length);
  await page.goto('/#/forgot');
  // The form has its own bot check.
  await expect.poll(() => page.evaluate(() => window.__turnstile.renders.length)).toBeGreaterThan(renders);
  await page.getByLabel('Email').fill(user.email);
  await page.getByRole('button', { name: 'Send code' }).click();
  await expect(page.getByLabel('Code from the email')).toBeVisible();
  expect(sent.recover).toEqual({ captcha_token: expect.stringMatching(/^stub-token-\d+$/) });

  await page.goto('/#/sign-up');
  await fillSignUp(page, { year: YEAR - 20 });
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page).toHaveURL(/#\/jobs$/);
  expect(sent.signup).toEqual({ captcha_token: expect.stringMatching(/^stub-token-\d+$/) });
});

test('signed out, Post a job on the home page opens the employer sign-up, and its Sign in link keeps the way back', async ({ page }) => {
  await page.goto('/#/');
  await page.getByRole('main').getByRole('link', { name: 'Post a job' }).first().click();
  await expect(page).toHaveURL(/#\/sign-up\?role=employer&next=%23%2Fpost-job$/);
  await expect(page.getByRole('radio', { name: 'Hire people' })).toBeChecked();
  await expect(page.getByRole('radio', { name: 'Find work' })).not.toBeChecked();
  await page.locator('.auth-switch').getByRole('link', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/#\/sign-in\?next=%23%2Fpost-job$/);
  await page.getByRole('link', { name: 'Create one' }).click();
  await expect(page).toHaveURL(/#\/sign-up\?role=employer/);
  await expect(page.getByRole('radio', { name: 'Hire people' })).toBeChecked();
});
