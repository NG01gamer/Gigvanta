// The moderator page (#/moderation): reports, refused decisions, files that are
// not what they say, and the moderator's own case.
import { test, expect, signUpApi, signInPage, newJobApi, postApi, makeModerator, idFolderApi, shortIdName, uploadIdApi,
  reportThriceApi, restAs, serviceRest, stackEnv } from './fixtures.mjs';

const JPEG = Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]);
const PNG = Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]);
const OWN_CASE = "You can't decide on your own verification, your own listing or reports about you. Another moderator has to.";

async function moderator(tag) {
  return makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` }));
}

/** A private person's request waiting for a moderator, with the two files. */
async function waitingPerson(tag, files = [['document.jpg', JPEG, 'image/jpeg'], ['selfie.png', PNG, 'image/png']]) {
  const name = `Jana Testová ${tag}`;
  const jana = await signUpApi({ role: 'employer', age: 30, name });
  for (const [file, bytes, type] of files) await uploadIdApi(jana, file, bytes, type);
  await restAs(jana, 'POST', 'rpc/request_verification', { p_kind: 'person', p_legal_name: name });
  return jana;
}

test('moderator restores a job hidden by reports', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const title = `Rozvoz letáků ${tag}`;
  const job = await newJobApi(employer, { title });
  await reportThriceApi('job', job.id, 'Pay or details are misleading');

  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.getByRole('article').filter({ hasText: title })).toHaveCount(0);

  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation/reports');
  const card = page.getByRole('article').filter({ hasText: title });
  await expect(card).toContainText('Job');
  await expect(card).toContainText('Reported by 3 people');
  await expect(card).toContainText('Pay or details are misleading');
  await expect(card).toContainText('Hidden now');
  await card.getByLabel('Note for the log (optional)').fill(`Looks fine ${tag}`);
  await card.getByRole('button', { name: 'Restore' }).click();
  await expect(card).toHaveCount(0);

  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('article').filter({ hasText: title })).toBeVisible();
  await page.goto('/#/moderation/log');
  const row = page.locator('.mod-log li').filter({ hasText: `Looks fine ${tag}` });
  await expect(row).toContainText('Reports: restored');
});

test('a refused decision deletes nothing', async ({ page, tag }) => {
  const jana = await waitingPerson(tag);
  await signInPage(page, await moderator(tag));
  const deletes = [];
  page.on('request', (r) => {
    if (r.method() === 'DELETE' && r.url().includes('/storage/v1/object/id-documents')) deletes.push(r.url());
  });
  await page.route('**/rest/v1/rpc/mod_decide_verification', (route) => route.fulfill({
    status: 403, contentType: 'application/json',
    body: JSON.stringify({ code: '42501', hint: 'not_pending', message: 'not pending' }) }));
  await page.goto('/#/moderation');
  const card = page.getByRole('article', { name: jana.name });
  await card.getByLabel('18 or over confirmed').check();
  await card.getByRole('button', { name: `Approve ${jana.name}` }).click();
  await expect(card.getByText('Someone already decided on this. Refresh the list.')).toBeVisible();
  await expect(card).toBeVisible();
  expect(deletes).toEqual([]);
  expect(await idFolderApi(jana)).toEqual(['document.jpg', 'selfie.png']);
});

test('the reason and the age check are asked for before anything is sent', async ({ page, tag }) => {
  const jana = await waitingPerson(tag);
  await signInPage(page, await moderator(tag));
  const decides = [];
  page.on('request', (r) => { if (r.url().includes('/rpc/mod_decide_verification')) decides.push(r.url()); });
  await page.goto('/#/moderation');
  const card = page.getByRole('article', { name: jana.name });
  await card.getByRole('button', { name: `Approve ${jana.name}` }).click();
  await expect(card.getByText('Confirm the person is 18 or over and enter their legal name as checked.')).toBeVisible();
  await card.getByRole('button', { name: `Reject ${jana.name}` }).click();
  await expect(card.getByText('Write a reason the employer will see.')).toBeVisible();
  await expect(card.getByLabel('Reason for rejecting (the employer sees it)')).toBeFocused();
  expect(decides).toEqual([]);

  // A reject with a reason goes through, and the person is told why.
  await card.getByLabel('Reason for rejecting (the employer sees it)').fill('Fotka je rozmazaná.');
  await card.getByRole('button', { name: `Reject ${jana.name}` }).click();
  await expect(card).toHaveCount(0);
  const row = await serviceRest('GET', `employer_verifications?select=state,reject_reason&user_id=eq.${jana.id}`);
  expect(row).toEqual([{ state: 'rejected', reject_reason: 'Fotka je rozmazaná.' }]);
  expect(await idFolderApi(jana)).toEqual([]);
});

test('a disguised file is not shown', async ({ page, tag }) => {
  // An HTML page named document.jpg and declared as a JPEG.
  const html = Buffer.from('<html><body><script>alert(1)</script><img src=x onerror=alert(2)></body></html>');
  const jana = await waitingPerson(tag, [['document.jpg', html, 'image/jpeg'], ['selfie.png', PNG, 'image/png']]);
  const dialogs = [];
  page.on('dialog', (d) => { dialogs.push(d.message()); d.dismiss(); });
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation');
  const card = page.getByRole('article', { name: jana.name });
  await card.getByRole('button', { name: 'Show documents' }).click();
  const docs = card.locator('.mod-docs');
  await expect(docs.getByText("This file isn't a JPEG, PNG or PDF, so it isn't shown.")).toBeVisible();
  // Only the real PNG is shown; nothing at all for the disguised file.
  await expect(docs.locator('img')).toHaveCount(1);
  await expect(docs.locator('a')).toHaveCount(0);
  await expect(docs.locator('.mod-doc').filter({ hasText: 'Photo of the ID' }).locator('img, a, iframe, object, embed'))
    .toHaveCount(0);
  expect(dialogs).toEqual([]);
});

test('a PDF is offered as a download, never opened on the site', async ({ page, tag }) => {
  const pdf = Buffer.from('%PDF-1.4\n%test\n');
  const jana = await waitingPerson(tag, [['document.pdf', pdf, 'application/pdf'], ['selfie.jpg', JPEG, 'image/jpeg']]);
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation');
  const card = page.getByRole('article', { name: jana.name });
  await card.getByRole('button', { name: 'Show documents' }).click();
  const link = card.locator('.mod-docs a');
  await expect(link).toHaveCount(1);
  await expect(link).toHaveAttribute('download', 'document.pdf');
  await expect(link).toHaveAttribute('rel', 'noopener noreferrer');
  expect((await link.getAttribute('href')).startsWith('blob:')).toBe(true);
  await expect(link).not.toHaveAttribute('target', /.+/);
});

test('a company request shows its details and the register link', async ({ page, tag }) => {
  const firm = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await restAs(firm, 'POST', 'rpc/request_verification', {
    p_kind: 'company', p_company_name: `Firma Test ${tag} s.r.o.`, p_ico: '25596641',
    p_business_email: 'info@firma.cz', p_website: 'https://firma.cz' });
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation');
  const card = page.getByRole('article', { name: firm.name });
  await expect(card).toContainText(`Firma Test ${tag} s.r.o.`);
  await expect(card).toContainText('info@firma.cz');
  const ares = card.getByRole('link', { name: 'Check in ARES' });
  await expect(ares).toHaveAttribute('href', 'https://ares.gov.cz/ekonomicke-subjekty?ico=25596641');
  await expect(ares).toHaveAttribute('rel', 'noopener noreferrer');
  await expect(card.getByRole('link', { name: 'https://firma.cz' })).toHaveAttribute('rel', 'noopener noreferrer');
  await expect(card.getByRole('button', { name: 'Show documents' })).toHaveCount(0);
  // How the link to the company was confirmed, and its name in the register, which the badge shows
  // (20261229000400_listing_support_checks.sql): firma.cz is the company's own domain.
  await card.getByLabel('How you confirmed that this person acts for the company').selectOption('business_email');
  await card.getByRole('button', { name: `Approve ${firm.name}` }).click();
  await expect(card.getByText("Enter the company's name as the business register (ARES) shows it.")).toBeVisible();
  await card.getByLabel('Name in the business register').fill(`Firma Test ${tag} s.r.o.`);
  await card.getByRole('button', { name: `Approve ${firm.name}` }).click();
  await expect(card).toHaveCount(0);
  const p = await serviceRest('GET', `profiles?select=verification,verified_company_name&id=eq.${firm.id}`);
  expect(p).toEqual([{ verification: 'company', verified_company_name: `Firma Test ${tag} s.r.o.` }]);
});

test('a renamed person waiting for new documents can\'t be approved yet', async ({ page, tag }) => {
  const name = `Jana Testová ${tag}`;
  const jana = await waitingPerson(tag);
  const mod = await moderator(tag);
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: jana.id, p_decision: 'verify', p_legal_name: name,
                                                            p_adult_confirmed: true });
  // As the moderator page does after deciding: list what the decision covered, delete it.
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const headers = { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${mod.token}`, 'Content-Type': 'application/json' };
  const listed = await (await fetch(`${SUPABASE_URL}/storage/v1/object/list/id-documents`, {
    method: 'POST', headers, body: JSON.stringify({ prefix: jana.id, limit: 100, offset: 0 }) })).json();
  expect(listed.map((o) => shortIdName(o.name)).sort()).toEqual(['document.jpg', 'selfie.png']);
  const del = await fetch(`${SUPABASE_URL}/storage/v1/object/id-documents`, {
    method: 'DELETE', headers, body: JSON.stringify({ prefixes: listed.map((o) => `${jana.id}/${o.name}`) }) });
  expect(del.status).toBe(200);
  expect(await idFolderApi(jana)).toEqual([]);
  await restAs(jana, 'PATCH', `private_details?user_id=eq.${jana.id}`, { full_name: `Jana Nová ${tag}` });

  await signInPage(page, mod);
  await page.goto('/#/moderation');
  // The account's name follows the new full name.
  const card = page.getByRole('article', { name: `Jana Nová ${tag}` });
  await expect(card).toContainText('Waiting for new documents');
  await expect(card).toContainText(`Name before the change: ${name}`);
  await expect(card.getByLabel('Legal name as checked')).toHaveValue(`Jana Nová ${tag}`);
  await expect(card.getByRole('button', { name: `Approve Jana Nová ${tag}` })).toBeDisabled();
  await expect(card.getByRole('button', { name: 'Show documents' })).toHaveCount(0);

  // One new file isn't enough for a look: the moderator sees them once both are there.
  await uploadIdApi(jana, 'document.jpg', JPEG, 'image/jpeg');
  await page.reload();
  await expect(card).toContainText('Waiting for new documents');
  await expect(card.getByRole('button', { name: 'Show documents' })).toHaveCount(0);
  const refused = await fetch(`${SUPABASE_URL}/rest/v1/rpc/mod_open_document`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${mod.token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_user: jana.id }) });
  expect(refused.status).toBe(403);
  expect((await refused.json()).hint).toBe('no_documents');

  await uploadIdApi(jana, 'selfie.png', PNG, 'image/png');
  await page.reload();
  await card.getByRole('button', { name: 'Show documents' }).click();
  await expect(card.locator('.mod-doc img')).toHaveCount(2);
  await expect(card.getByRole('button', { name: `Approve Jana Nová ${tag}` })).toBeEnabled();
});

test('a moderator\'s own case is left out of their queue; another moderator decides it', async ({ page, tag }) => {
  const mod = await moderator(tag);
  const text = `Prodám kolo ${tag}`;
  const post = await postApi(mod, text);
  await reportThriceApi('post', post.id);
  await signInPage(page, mod);
  await page.goto('/#/moderation/reports');
  // Reports about a moderator are left out of their own queue
  // (20261228000000_staff_checks.sql); another moderator decides them.
  await expect(page.getByRole('heading', { level: 2, name: 'Open reports' })).toBeVisible();
  await expect(page.getByRole('article').filter({ hasText: text })).toHaveCount(0);
  const other = await moderator(`${tag}b`);
  await signInPage(page, other);
  await page.goto('/#/moderation/reports');
  const card = page.getByRole('article').filter({ hasText: text });
  await expect(card.getByRole('button', { name: 'Restore' })).toBeEnabled();
  await expect(card.getByText(OWN_CASE)).toHaveCount(0);

  // Someone who isn't a moderator finds no such page.
  await signInPage(page, await signUpApi({ role: 'worker', age: 20 }));
  await page.goto('/#/moderation');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Page not found');
  await page.goto('/#/moderation/reports');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Page not found');
});

test('the queue shows a warning when ID files are overdue for deletion', async ({ page, tag }) => {
  const mod = await moderator(tag);
  await signInPage(page, mod);
  await page.route('**/rest/v1/rpc/mod_verification_queue', (route) => route.fulfill({
    status: 200, contentType: 'application/json', body: JSON.stringify({ requests: [], overdue_documents: 4 }) }));
  await page.goto('/#/moderation');
  await expect(page.getByRole('alert')).toHaveText(
    '4 ID files are past their deletion date. The automatic clean-up may have stopped; tell the site owner.');
  await expect(page.getByText('No verification requests are waiting.')).toBeVisible();
});

test('Refresh shows what came in since the list was opened', async ({ page, tag }) => {
  await signInPage(page, await moderator(tag));
  await page.goto('/#/moderation');
  await expect(page.getByRole('heading', { level: 2, name: 'Verification requests' })).toBeVisible();
  const jana = await waitingPerson(tag);
  await expect(page.getByRole('article', { name: jana.name })).toHaveCount(0);
  await page.getByRole('button', { name: 'Refresh' }).click();
  await expect(page.getByRole('article', { name: jana.name })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Refresh' })).toBeFocused();
});

test.describe('in Czech', () => {
  test.use({ locale: 'cs-CZ' });

  test('report reasons are shown in Czech, with the reporter\'s own words as written', async ({ page, tag }) => {
    const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
    const title = `Brigáda se zálohou ${tag}`;
    const job = await newJobApi(employer, { title });
    await reportThriceApi('job', job.id, 'Scam, or asks me to pay money: chce zálohu 500 Kč');

    await signInPage(page, await moderator(tag));
    await page.goto('/#/moderation/reports');
    const card = page.getByRole('article').filter({ hasText: title });
    await expect(card).toContainText('Podvod nebo po mně chce peníze: chce zálohu 500 Kč (3×)');
    await expect(card).not.toContainText('Scam, or asks me to pay money');
  });
});
