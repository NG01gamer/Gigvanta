// The moderator page reads ARES, the public Czech business register, for a company's
// IČO (website/js/api/ares.js). ARES is routed here: never the real register.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, makeModerator, restAs, serviceRest, newJobBody } from './fixtures.mjs';

const SAMPLE = JSON.parse(readFileSync(new URL('../unit/ares-27074358.json', import.meta.url), 'utf8'));
const ARES = /^https:\/\/ares\.gov\.cz\/ekonomicke-subjekty-v-be\/rest\/ekonomicke-subjekty\/(\d{8})$/;

async function moderator(tag) {
  return makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` }));
}

async function companyRequest(tag, ico = '25596641') {
  const firm = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await restAs(firm, 'POST', 'rpc/request_verification', {
    p_kind: 'company', p_company_name: `Kavárna U Mostu ${tag} s.r.o.`, p_ico: ico, p_business_email: 'info@kavarnaumostu.cz' });
  return firm;
}

/** Answers ARES with `answer(ico)` ({status, body}) and records what was asked. */
async function routeAres(page, answer) {
  const asked = [];
  await page.route(ARES, async (route) => {
    const ico = ARES.exec(route.request().url())[1];
    asked.push({ ico, cookie: route.request().headers().cookie, referer: route.request().headers().referer });
    const a = answer(ico);
    if (a === 'fail') { await route.abort('connectionrefused'); return; }
    await route.fulfill({ status: a.status, contentType: 'application/json', body: JSON.stringify(a.body),
                          headers: { 'access-control-allow-origin': '*' } });
  });
  return asked;
}

test('a company request shows the register record next to the name the employer gave', async ({ page, tag }) => {
  const firm = await companyRequest(tag);
  const asked = await routeAres(page, (ico) => ({ status: 200, body: {
    ...SAMPLE, ico, obchodniJmeno: `Kavárna u mostu ${tag}, s.r.o.`, pravniForma: '112',
    sidlo: { ...SAMPLE.sidlo, textovaAdresa: 'Mostecká 1, 11800 Praha 1' } } }));
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation');
  const card = page.getByRole('article', { name: firm.name });
  const panel = card.getByRole('region', { name: 'Business register (ARES)' });
  // The register shows the company exists, not that the person acts for it.
  await expect(panel).toContainText("It doesn't show that the person asking acts for it");
  // Nothing is asked before the moderator presses the button.
  expect(asked).toEqual([]);
  await panel.getByRole('button', { name: 'Look up in ARES' }).click();
  await expect(panel).toContainText(`Kavárna u mostu ${tag}, s.r.o.`);
  await expect(panel).toContainText('Mostecká 1, 11800 Praha 1');
  await expect(panel).toContainText('Limited liability company (s.r.o.)');
  await expect(panel).toContainText('6 August 2003');
  await expect(panel.locator('.badge')).toHaveText('Active');
  await expect(panel).toContainText('The registered name matches the name the employer gave.');
  await expect(panel).toContainText("That alone doesn't prove the person acts for the company.");
  await expect(panel.getByRole('button', { name: 'Look up in ARES' })).toHaveCount(0);
  await expect(panel.getByRole('link', { name: 'Check in ARES' })).toHaveAttribute('href', 'https://ares.gov.cz/ekonomicke-subjekty?ico=25596641');
  expect(asked.map((a) => a.ico)).toEqual(['25596641']);
  expect(asked[0].cookie).toBeUndefined();
  expect(asked[0].referer).toBeUndefined();
  // Approved with no ID files, once the moderator says how the link to the company was confirmed
  // (20261229000400_listing_support_checks.sql). The register's name fills in for the badge.
  const registered = card.getByLabel('Name in the business register');
  await expect(registered).toHaveValue(`Kavárna u mostu ${tag}, s.r.o.`);
  await card.getByRole('button', { name: `Approve ${firm.name}` }).click();
  await expect(card.getByText('Choose how you confirmed that this person acts for the company.')).toBeVisible();
  await card.getByLabel('How you confirmed that this person acts for the company').selectOption('business_email');
  await card.getByRole('button', { name: `Approve ${firm.name}` }).click();
  await expect(card).toHaveCount(0);
  const p = await serviceRest('GET', `profiles?select=verification,verified_company_name&id=eq.${firm.id}`);
  expect(p).toEqual([{ verification: 'company', verified_company_name: `Kavárna u mostu ${tag}, s.r.o.` }]);
});

test('an ended business, a different name, an unknown IČO and an unreachable register', async ({ page, tag }) => {
  const ended = await companyRequest(`${tag}a`, '25596641');
  const unknown = await companyRequest(`${tag}b`, '27074358');
  let reachable = false;
  await routeAres(page, (ico) => {
    if (ico === '27074358') return { status: 404, body: { kod: 'NENALEZENO' } };
    if (!reachable) return 'fail';
    return { status: 200, body: { ...SAMPLE, ico, obchodniJmeno: 'Úplně jiná firma a.s.', datumZaniku: '2024-05-31',
                                  pravniForma: '999' } };
  });
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation');

  const unknownPanel = page.getByRole('article', { name: unknown.name }).getByRole('region', { name: 'Business register (ARES)' });
  await unknownPanel.getByRole('button', { name: 'Look up in ARES' }).click();
  await expect(unknownPanel).toContainText('ARES has no business with this IČO.');
  await expect(unknownPanel.getByRole('link', { name: 'Check in ARES' })).toBeVisible();

  const panel = page.getByRole('article', { name: ended.name }).getByRole('region', { name: 'Business register (ARES)' });
  const look = panel.getByRole('button', { name: 'Look up in ARES' });
  await look.click();
  await expect(panel).toContainText("ARES couldn't be read just now.");
  await expect(panel.getByRole('link', { name: 'Check in ARES' })).toHaveAttribute('href', 'https://ares.gov.cz/ekonomicke-subjekty?ico=25596641');
  // The button stays for another try.
  reachable = true;
  await look.click();
  await expect(panel.locator('.badge')).toHaveText('Ended on 31 May 2024');
  await expect(panel).toContainText('code 999');
  await expect(panel).toContainText('differs from the name the employer gave');
});

test('a new employer\'s listing shows the register panel when they asked as a company', async ({ page, tag }) => {
  const firm = await companyRequest(tag);
  // Held as a new employer's first job is (the review is off on the test stack; listing-review.spec.mjs).
  const [job] = await serviceRest('POST', 'jobs', { ...newJobBody({ title: `Pomoc v kavárně ${tag}` }), employer_id: firm.id,
                                                    status: 'open', review_state: 'pending' });
  await routeAres(page, (ico) => ({ status: 200, body: { ...SAMPLE, ico, obchodniJmeno: `Kavárna U Mostu ${tag} s.r.o.` } }));
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation/listings');
  const card = page.getByRole('article', { name: `Pomoc v kavárně ${tag}` });
  const panel = card.getByRole('region', { name: 'Business register (ARES)' });
  await panel.getByRole('button', { name: 'Look up in ARES' }).click();
  await expect(panel).toContainText('The registered name matches the name the employer gave.');
  await serviceRest('DELETE', `jobs?id=eq.${job.id}`);
});
