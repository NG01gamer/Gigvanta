// While verification is closed (the server's rpc/verification_is_open, else
// VERIFICATION_OPEN in website/js/config.js), the website offers no way
// to send a verification request or upload ID files: My jobs, Settings and
// #/verification say that verification opens soon. Badges and the moderator page
// keep working. The test server's gigvanta:verification-open tag turns it on for
// every other test; these set it to 0, which closes it whatever the server or VERIFICATION_OPEN says.
import { test, expect, signUpApi, signInPage, newJobApi, serviceRest, restAs, makeModerator, uploadIdApi, removeIdApi }
  from './fixtures.mjs';
import { readFileSync } from 'node:fs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const cs = strings('cs');

const SOON = 'Verification opens soon. Until then your jobs and messages work as usual.';
const JPEG = Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]);
const PNG = Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]);
const RENAMED = 'You changed your name, so your badge is off until a moderator checks it again.';

/** Serves index.html with the test server's gigvanta:verification-open tag set to 0. */
async function closeVerification(page) {
  // Chromium treats a page a test fulfilled as public, so it needs leave to reach the local stack.
  await page.context().grantPermissions(['local-network-access']);
  await page.route(/\/(index\.html)?(\?.*)?$/, async (route) => {
    const res = await route.fetch();
    const tag = '<meta name="gigvanta:verification-open" content="1">';
    const html = await res.text();
    if (!html.includes(tag)) throw new Error('the test server sent no gigvanta:verification-open tag');
    const text = html.replace(tag, '<meta name="gigvanta:verification-open" content="0">');
    await route.fulfill({ response: res, body: text });
  });
}

test('closed verification shows no request form or file upload', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana ${tag}` });
  await closeVerification(page);
  await signInPage(page, employer);

  await page.goto('/#/my-jobs');
  const line = page.locator('.verify-line');
  await expect(line).toHaveText(/^Verification:\s*Opens soon$/);
  await expect(line.getByRole('link')).toHaveCount(0);

  await page.goto('/#/settings');
  const section = page.locator('.settings-verification');
  await expect(section).toContainText(SOON);
  await expect(section.getByRole('link')).toHaveCount(0);

  await page.goto('/#/verification');
  await expect(page.getByRole('heading', { level: 1, name: 'Verification' })).toBeVisible();
  await expect(page.locator('main')).toContainText(SOON);
  await expect(page.locator('input[type=file]')).toHaveCount(0);
  await expect(page.getByLabel('A private person')).toHaveCount(0);
  await expect(page.getByLabel('A company')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Send for verification' })).toHaveCount(0);
});

test.describe('in Czech', () => {
  test.use({ locale: 'cs-CZ' });
  test('closed verification says so in Czech', async ({ page, tag }) => {
    const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana ${tag}` });
    await closeVerification(page);
    await signInPage(page, employer);
    await page.goto('/#/verification');
    await expect(page.locator('main')).toContainText(cs['verify.closed']);
    await expect(page.locator('input[type=file]')).toHaveCount(0);
    await page.goto('/#/my-jobs');
    await expect(page.locator('.verify-line')).toContainText(cs['verify.closedShort']);
  });
});

test('closed verification keeps badges and the moderator page', async ({ page, tag }) => {
  // A company verified while requests were open keeps its badge and its status.
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await restAs(employer, 'POST', 'rpc/request_verification', { p_kind: 'company', p_company_name: 'Firma Test s.r.o.',
                                                               p_ico: '25596641', p_business_email: 'jana@firmatest.cz' });
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` }));
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: employer.id, p_decision: 'verify',
                                                             p_link: 'business_email', p_registered_name: 'Firma Test s.r.o.' });
  const job = await newJobApi(employer, { title: `Úklid ${tag}` });
  expect((await serviceRest('GET', `profiles?select=verification&id=eq.${employer.id}`))[0].verification).toBe('company');

  await closeVerification(page);
  await signInPage(page, employer);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.locator('.job-employer-card').getByText('Verified company · Firma Test s.r.o.')).toBeVisible();
  await page.goto('/#/my-jobs');
  await expect(page.locator('.verify-line')).toContainText('Verified company · Firma Test s.r.o.');
  await page.goto('/#/verification');
  await expect(page.locator('.verify-status')).toContainText('Verified company · Firma Test s.r.o.');
  await expect(page.locator('main')).toContainText(SOON);
  await expect(page.getByRole('button', { name: 'Send for verification' })).toHaveCount(0);

  // A waiting company request still reaches the moderator page.
  const other = await signUpApi({ role: 'employer', age: null, name: `Jina firma ${tag}` });
  await restAs(other, 'POST', 'rpc/request_verification', { p_kind: 'company', p_company_name: `Jina ${tag} s.r.o.`,
                                                            p_ico: '25596641' });
  await signInPage(page, mod);
  await page.goto('/#/moderation/verifications');
  await expect(page.getByText(`Jina ${tag} s.r.o.`).first()).toBeVisible();
});

test('closed verification asks a renamed person for no files', async ({ page, tag }) => {
  // Verified as a private person while requests were open, then renamed.
  const name = `Jana Testová ${tag}`;
  const employer = await signUpApi({ role: 'employer', age: 30, name });
  await uploadIdApi(employer, 'document.jpg', JPEG, 'image/jpeg');
  await uploadIdApi(employer, 'selfie.png', PNG, 'image/png');
  await restAs(employer, 'POST', 'rpc/request_verification', { p_kind: 'person', p_legal_name: name });
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` }));
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: employer.id, p_decision: 'verify',
                                                             p_legal_name: name, p_adult_confirmed: true });
  await removeIdApi(employer, ['document.jpg', 'selfie.png']);
  await restAs(employer, 'PATCH', `private_details?user_id=eq.${employer.id}`, { full_name: `Jana Nová ${tag}` });

  await closeVerification(page);
  await signInPage(page, employer);
  const main = page.locator('main');

  await page.goto('/#/verification');
  await expect(page.locator('.verify-status')).toHaveText(RENAMED);
  await expect(main).toContainText(SOON);
  await expect(main).not.toContainText(/upload|new files/i);
  await expect(page.locator('input[type=file]')).toHaveCount(0);

  await page.goto('/#/settings');
  const section = page.locator('.settings-verification');
  await expect(section).toContainText(RENAMED);
  await expect(section).toContainText(SOON);
  await expect(section).not.toContainText(/upload/i);
  await expect(section.getByRole('link')).toHaveCount(0);

  await page.goto('/#/my-jobs');
  const line = page.locator('.verify-line');
  await expect(line).toContainText(RENAMED);
  await expect(line).toContainText('Opens soon');
  await expect(line).not.toContainText(/upload/i);
  await expect(line.getByRole('link')).toHaveCount(0);

  await page.goto('/#/me');
  const recheck = page.locator('.profile-recheck');
  await expect(recheck).toContainText('You changed your name, so your Verified person badge is off');
  await expect(recheck).toContainText(SOON);
  await expect(recheck).not.toContainText(/upload/i);
  await expect(recheck.getByRole('link')).toHaveCount(0);
});

test('closed verification still shows why a request was not approved', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await restAs(employer, 'POST', 'rpc/request_verification', { p_kind: 'company', p_company_name: `Firma ${tag} s.r.o.`,
                                                               p_ico: '25596641' });
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` }));
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: employer.id, p_decision: 'reject',
                                                             p_reason: `Wrong IČO ${tag}` });

  await closeVerification(page);
  await signInPage(page, employer);
  await page.goto('/#/settings');
  const section = page.locator('.settings-verification');
  await expect(section).toContainText(`Not approved: Wrong IČO ${tag}`);
  await expect(section).toContainText(SOON);
  await expect(section.getByRole('link')).toHaveCount(0);

  await page.goto('/#/my-jobs');
  const line = page.locator('.verify-line');
  await expect(line).toContainText(`Not approved: Wrong IČO ${tag}`);
  await expect(line).toContainText('Opens soon');
  await expect(line.getByRole('link')).toHaveCount(0);
});

/** Serves index.html without the test server's gigvanta:verification-open tag, so the page
 *  follows the server's rpc/verification_is_open, answered here with `open`. */
async function followServer(page, open) {
  await page.context().grantPermissions(['local-network-access']);
  await page.route(/\/(index\.html)?(\?.*)?$/, async (route) => {
    const res = await route.fetch();
    const tag = '<meta name="gigvanta:verification-open" content="1">';
    const html = await res.text();
    if (!html.includes(tag)) throw new Error('the test server sent no gigvanta:verification-open tag');
    await route.fulfill({ response: res, body: html.replace(tag, '') });
  });
  const asked = [];
  await page.route(/\/rest\/v1\/rpc\/verification_is_open$/, async (route) => {
    asked.push(route.request().method());
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(open) });
  });
  return asked;
}

test('without the test switch the website follows the server', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana ${tag}` });
  const asked = await followServer(page, false);
  await signInPage(page, employer);
  await page.goto('/#/verification');
  await expect(page.locator('main')).toContainText(SOON);
  await expect(page.getByLabel('A company')).toHaveCount(0);
  expect(asked.length).toBeGreaterThan(0);

  await page.unroute(/\/rest\/v1\/rpc\/verification_is_open$/);
  await page.route(/\/rest\/v1\/rpc\/verification_is_open$/, (route) =>
    route.fulfill({ status: 200, contentType: 'application/json', body: 'true' }));
  await page.reload();
  await expect(page.getByRole('heading', { level: 1, name: 'Verification' })).toBeVisible();
  await expect(page.getByLabel('A company')).toBeChecked();
  await expect(page.locator('main')).not.toContainText(SOON);
});
