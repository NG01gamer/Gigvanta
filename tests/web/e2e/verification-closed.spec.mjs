// While VERIFICATION_OPEN is false (website/js/config.js), the website offers no way
// to send a verification request or upload ID files: My jobs, Settings and
// #/verification say that verification opens soon. Badges and the moderator page
// keep working. The test server's gigvanta:verification-open tag turns it on for
// every other test; these remove the tag.
import { test, expect, signUpApi, signInPage, newJobApi, serviceRest, restAs, makeModerator } from './fixtures.mjs';
import { readFileSync } from 'node:fs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const cs = strings('cs');

const SOON = 'Verification opens soon. Until then your jobs and messages work as usual.';

/** Serves index.html without the test server's gigvanta:verification-open tag. */
async function closeVerification(page) {
  // Chromium treats a page a test fulfilled as public, so it needs leave to reach the local stack.
  await page.context().grantPermissions(['local-network-access']);
  await page.route(/\/(index\.html)?(\?.*)?$/, async (route) => {
    const res = await route.fetch();
    const text = (await res.text()).replace(/<meta name="gigvanta:verification-open" content="1">\n?/, '');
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
                                                               p_ico: '25596641' });
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` }));
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: employer.id, p_decision: 'verify' });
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
