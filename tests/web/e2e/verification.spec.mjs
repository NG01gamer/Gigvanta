// Verification (#/verification): a company or a private person asks to be verified,
// the ID files, and the badges that come from the server once a moderator decides.
import { test, expect, signUpApi, signInPage, newJobApi, serviceRest, restAs, PASSWORD, axeCheck, stubThirdParties,
  idFolderApi, uploadIdApi, removeIdApi } from './fixtures.mjs';

const FILE_TEXT = 'Use a JPEG, PNG or PDF file up to 8 MB.';
const JPEG = Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]);
const PNG = Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]);
const RENAMED_READY = "Your new files are with a moderator. You can still replace them until a moderator decides, and you'll get a notification when they do.";
const BADGE_WARNING = 'Changing your name removes your Verified person badge until a moderator checks a new photo of your ID.';
const COMPANY_DROPS = 'Your uploaded ID files are only for a private person\'s check. Sending as a company deletes them.';
const RENAMED_NOTICE = 'After a change of name there is no Send step:';
const SAFETY_TIP = "This employer isn't verified yet. Meet in public, never pay anything to apply, and tell a parent or another adult you trust where you're going.";

/** The files in someone's ID folder, named by slot and type ("document.jpg"), read with the service key. */
const folder = (user) => idFolderApi(user);

const ownRow = async (user) => (await serviceRest('GET',
  `employer_verifications?select=state,kind,company_name,ico,website,legal_name&user_id=eq.${user.id}`))[0] || null;

/** A moderator (made with the service key) approves the employer's waiting request. */
async function approve(employer, extra = {}) {
  const mod = await signUpApi({ role: 'worker', age: 30, name: 'Test Moderator' });
  await serviceRest('POST', 'moderators', { user_id: mod.id, note: 'website test' });
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: employer.id, p_decision: 'verify', ...extra });
}

async function verifiedCompany(tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await restAs(employer, 'POST', 'rpc/request_verification', { p_kind: 'company', p_company_name: 'Firma Test s.r.o.',
                                                               p_ico: '25596641', p_business_email: 'jana@firmatest.cz' });
  // A company's approval names how the link to it was confirmed and its registered name
  // (20261229000400_listing_support_checks.sql).
  await approve(employer, { p_link: 'business_email', p_registered_name: 'Firma Test s.r.o.' });
  return employer;
}

async function openPerson(page, employer) {
  await signInPage(page, employer);
  await page.goto('/#/verification');
  await expect(page.getByRole('heading', { level: 1, name: 'Verification' })).toBeVisible();
  await page.getByLabel('A private person').check();
}

test('company request shows waiting', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/verification');
  await expect(page.getByRole('heading', { level: 1, name: 'Verification' })).toBeVisible();
  await expect(page.locator('.verify-status')).toContainText('Not verified');

  await page.getByLabel('A company').check();
  await page.getByLabel('Company name').fill('Firma Test s.r.o.');
  await page.getByLabel('IČO', { exact: true }).fill('25596642');
  await page.getByLabel('Website (optional)').fill('firma.cz');
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.getByText("That IČO isn't valid. It has 8 digits; check it in the business register.")).toBeVisible();
  await expect(page.getByText('Enter the full address, starting with https://')).toBeVisible();
  await expect(page.getByLabel('IČO', { exact: true })).toBeFocused();
  expect(await ownRow(employer)).toBeNull();

  await page.getByLabel('IČO', { exact: true }).fill('25596641');
  await page.getByLabel('Website (optional)').fill('https://firma.cz');
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');
  await expect(page.getByRole('button', { name: 'Send for verification' })).toHaveCount(0);
  expect(await ownRow(employer)).toMatchObject({ state: 'pending', kind: 'company', company_name: 'Firma Test s.r.o.',
                                                  ico: '25596641', website: 'https://firma.cz' });

  // My jobs and Settings say so too, with a way to the verification screen.
  await page.goto('/#/my-jobs');
  const line = page.locator('.verify-line');
  await expect(line).toContainText('Waiting for a moderator');
  await line.getByRole('link').click();
  await expect(page).toHaveURL(/#\/verification$/);
  await page.goto('/#/settings');
  await expect(page.locator('.settings-verification')).toContainText('Waiting for a moderator');
});

test('a company is the first choice, needs no ID photos, and its IČO is checked as it is typed', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await signInPage(page, employer);
  await page.goto('/#/verification');
  await expect(page.getByLabel('A company')).toBeChecked();
  // ARES, then an answer from the business email is needed (no code: none is sent).
  await expect(page.locator('main')).toContainText('No ID photos needed: a moderator looks the IČO up in the public '
    + "business register (ARES) and writes to the business email you give, on the company's own domain; the company "
    + 'is verified once you answer from that address.');
  await expect(page.locator('input[type=file]').filter({ visible: true })).toHaveCount(0);
  // The business email says what it is for, and a free mailbox is pointed out as it is typed.
  const email = page.getByLabel("Business email on the company's own domain");
  await expect(email).toHaveAccessibleDescription(/A moderator writes to you at this address, and the company is verified once you answer from it/);
  const free = page.getByText('This is a free mailbox, not the company\'s own domain, so', { exact: false });
  await expect(free).toBeHidden();
  await email.fill('firma.test@seznam.cz');
  await expect(free).toBeVisible();
  await email.fill('jana@firmatest.cz');
  await expect(free).toBeHidden();
  const bad = "That IČO isn't valid. It has 8 digits; check it in the business register.";
  const ico = page.getByLabel('IČO', { exact: true });
  await ico.fill('2559664');
  await expect(page.getByText(bad)).toHaveCount(0);
  await ico.pressSequentially('2');
  await expect(page.getByText(bad)).toBeVisible();
  await ico.fill('25596641');
  await expect(page.getByText(bad)).toHaveCount(0);
});

test('the server\'s refusal is told in words', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await signInPage(page, employer);
  await page.route('**/rest/v1/rpc/request_verification', (route) => route.fulfill({
    status: 429, contentType: 'application/json',
    body: JSON.stringify({ code: 'PT429', hint: 'rate_limit', details: 'verification', message: 'slow down' }) }));
  await page.goto('/#/verification');
  await page.getByLabel('A company').check();
  await page.getByLabel('Company name').fill('Firma Test s.r.o.');
  await page.getByLabel('IČO', { exact: true }).fill('25596641');
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.getByRole('alert').filter({ hasText: "You're sending a lot in a short time. Wait a little and try again." }))
    .toBeVisible();
  // What was typed stays.
  await expect(page.getByLabel('Company name')).toHaveValue('Firma Test s.r.o.');
});

test('person upload is blocked until the notice is accepted', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana Testová ${tag}` });
  await openPerson(page, employer);
  // From here on, a refused file must not reach Storage at all.
  const storage = [];
  page.on('request', (r) => { if (r.url().includes('/storage/v1/')) storage.push(`${r.method()} ${r.url()}`); });

  // The legal name is the account's, and is changed in the profile (Me, Edit profile).
  const legal = page.getByLabel('Your legal name');
  await expect(legal).toHaveValue(`Jana Testová ${tag}`);
  await expect(legal).toHaveAttribute('readonly', '');
  await expect(page.getByText('To use another name, change it in your profile first.', { exact: false })).toBeVisible();
  await expect(page.locator('.verify-person').getByRole('link', { name: 'Open your profile' }))
    .toHaveAttribute('href', '#/me');
  await expect(page.getByText('Your ID photo and selfie go to a private store.', { exact: false })).toBeVisible();

  const photo = page.getByLabel('Photo of your ID', { exact: true });
  for (const name of ['Photo of your ID', 'Back of your ID (optional)', 'Selfie holding your ID']) {
    await expect(page.getByLabel(name, { exact: true })).toBeDisabled();
  }
  await page.getByLabel('I understand').check();
  for (const name of ['Photo of your ID', 'Back of your ID (optional)', 'Selfie holding your ID']) {
    await expect(page.getByLabel(name, { exact: true })).toBeEnabled();
  }

  await photo.setInputFiles({ name: 'photo.gif', mimeType: 'image/gif', buffer: Buffer.from('GIF89a\x01\x00\x01\x00') });
  await expect(page.getByText(FILE_TEXT)).toBeVisible();
  // An HTML page renamed photo.jpg, which the browser calls image/jpeg.
  await photo.setInputFiles({ name: 'photo.jpg', mimeType: 'image/jpeg',
                              buffer: Buffer.from('<html><body><script>alert(1)</script></body></html>') });
  await expect(page.getByText(FILE_TEXT)).toBeVisible();
  await expect(page.getByText('Uploaded', { exact: true })).toHaveCount(0);
  expect(storage).toEqual([]);

  // Sending without the two files is caught before anything is sent.
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.getByText('Upload a photo of your ID and a selfie holding it first.')).toBeVisible();
  expect(await ownRow(employer)).toBeNull();

  // Once both files are there, that message goes.
  await photo.setInputFiles({ name: 'id.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await page.getByLabel('Selfie holding your ID', { exact: true }).setInputFiles({ name: 'me.png', mimeType: 'image/png', buffer: PNG });
  await expect(page.locator('.id-slot').getByText('Uploaded', { exact: true })).toHaveCount(2);
  await expect(page.getByText('Upload a photo of your ID and a selfie holding it first.')).toHaveCount(0);
});

test('wrong photo can be replaced before sending', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana Testová ${tag}` });
  await openPerson(page, employer);
  await page.getByLabel('I understand').check();

  const slot = page.locator('.id-slot').filter({ hasText: 'Photo of your ID' });
  await page.getByLabel('Photo of your ID', { exact: true }).setInputFiles({ name: 'document.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await expect(slot.getByText('Uploaded', { exact: true })).toBeVisible();
  expect(await folder(employer)).toEqual(['document.jpg']);

  await page.getByRole('button', { name: 'Replace Photo of your ID' }).click();
  // A PNG the browser calls something else: the bytes decide.
  await page.getByLabel('Photo of your ID', { exact: true }).setInputFiles({ name: 'scan.jpeg', mimeType: 'application/octet-stream', buffer: PNG });
  await expect(slot.getByText('Uploaded', { exact: true })).toBeVisible();
  await expect.poll(() => folder(employer)).toEqual(['document.png']);

  // With the selfie the request can go; then the files are the moderator's and can't be changed.
  await page.getByLabel('Selfie holding your ID', { exact: true }).setInputFiles({ name: 'me.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await expect(page.locator('.id-slot').filter({ hasText: 'Selfie holding your ID' }).getByText('Uploaded', { exact: true }))
    .toBeVisible();
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');
  await expect(page.getByRole('button', { name: /^Replace/ })).toHaveCount(0);
  expect(await ownRow(employer)).toMatchObject({ state: 'pending', kind: 'person', legal_name: `Jana Testová ${tag}` });
  expect(await folder(employer)).toEqual(['document.png', 'selfie.jpg']);
});

test('ID files uploaded for a person are deleted when a company request is sent instead', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Vera Firma ${tag}` });
  await openPerson(page, employer);
  await page.getByLabel('I understand').check();
  await page.getByLabel('Photo of your ID', { exact: true }).setInputFiles({ name: 'id.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await page.getByLabel('Selfie holding your ID', { exact: true }).setInputFiles({ name: 'me.png', mimeType: 'image/png', buffer: PNG });
  await expect(page.locator('.id-slot').getByText('Uploaded', { exact: true })).toHaveCount(2);
  expect(await folder(employer)).toEqual(['document.jpg', 'selfie.png']);

  await page.getByLabel('A company').check();
  await expect(page.locator('.verify-company')).toContainText(COMPANY_DROPS);
  await page.getByLabel('Company name').fill('Firma Test s.r.o.');
  await page.getByLabel('IČO', { exact: true }).fill('25596641');
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');
  expect(await ownRow(employer)).toMatchObject({ state: 'pending', kind: 'company' });
  expect(await folder(employer)).toEqual([]);

  // Without files there, the moderator's card has nothing to show.
  const mod = await signUpApi({ role: 'worker', age: 30, name: `Moderator ${tag}` });
  await serviceRest('POST', 'moderators', { user_id: mod.id, note: 'website test' });
  const q = await restAs(mod, 'POST', 'rpc/mod_verification_queue', {});
  expect(q.requests.find((r) => r.user_id === employer.id).documents).toEqual([]);
});

test('verified employer\'s job hides the safety tip', async ({ page, tag }) => {
  const employer = await verifiedCompany(tag);
  const job = await newJobApi(employer, { title: `Úklid kanceláře ${tag}` });
  const other = await signUpApi({ role: 'employer', age: null, name: `Jiná firma ${tag}` });
  await newJobApi(other, { title: `Hlídání psa ${tag}` });

  const worker = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
  await signInPage(page, worker);
  await page.goto(`/#/jobs?q=${tag}`);
  const card = page.getByRole('article').filter({ hasText: `Úklid kanceláře ${tag}` });
  await expect(card.getByText('Verified company · Firma Test s.r.o.')).toBeVisible();
  await expect(card.getByText('Not verified yet', { exact: true })).toHaveCount(0);
  await card.getByRole('button', { name: `Apply for Úklid kanceláře ${tag}` }).click();
  const dialog = page.getByRole('dialog', { name: `Apply for Úklid kanceláře ${tag}` });
  await expect(dialog.getByLabel('Cover message')).toBeVisible();
  await expect(dialog.getByText(SAFETY_TIP)).toHaveCount(0);
  await dialog.getByRole('button', { name: 'Cancel' }).click();

  // The unverified employer's job still shows the tip.
  const plain = page.getByRole('article').filter({ hasText: `Hlídání psa ${tag}` });
  await expect(plain.getByText('Not verified yet', { exact: true })).toBeVisible();
  await plain.getByRole('button', { name: `Apply for Hlídání psa ${tag}` }).click();
  await expect(page.getByRole('dialog').getByText(SAFETY_TIP)).toBeVisible();
  await page.getByRole('dialog').getByRole('button', { name: 'Cancel' }).click();

  // The job page and the employer's profile show the badge too.
  await page.goto(`/#/job/${job.id}`);
  await expect(page.locator('.job-employer-card').getByText('Verified company · Firma Test s.r.o.')).toBeVisible();
  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByText('Verified company · Firma Test s.r.o.').first()).toBeVisible();
});

test('the decision reaches the employer and the badge shows on their own screens', async ({ page, tag }) => {
  const employer = await verifiedCompany(tag);
  await signInPage(page, employer);
  await page.goto('/#/notifications');
  const item = page.getByRole('listitem').filter({ hasText: 'Verification approved' });
  await expect(item).toContainText('Your account now shows the “Verified company” badge.');
  await item.getByRole('link', { name: /Verification approved/ }).click();
  await expect(page).toHaveURL(/#\/verification$/);
  await expect(page.locator('.verify-status')).toContainText('Verified company · Firma Test s.r.o.');
});

test('a rejected request shows the reason and can be sent again', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await restAs(employer, 'POST', 'rpc/request_verification', { p_kind: 'company', p_company_name: 'Firma Test s.r.o.',
                                                               p_ico: '25596641' });
  const mod = await signUpApi({ role: 'worker', age: 30, name: 'Test Moderator' });
  await serviceRest('POST', 'moderators', { user_id: mod.id, note: 'website test' });
  await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: employer.id, p_decision: 'reject',
                                                            p_reason: 'IČO patří jiné firmě.' });
  await signInPage(page, employer);
  await page.goto('/#/verification');
  await expect(page.locator('.verify-status')).toContainText('Not approved: IČO patří jiné firmě.');
  // The form keeps what was sent, ready to correct.
  await expect(page.getByLabel('A company')).toBeChecked();
  await expect(page.getByLabel('Company name')).toHaveValue('Firma Test s.r.o.');
  await page.getByLabel('IČO', { exact: true }).fill('00000019');
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');
});

test('delete account removes unsent ID files first', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana Testová ${tag}` });
  await openPerson(page, employer);
  await page.getByLabel('I understand').check();
  await page.getByLabel('Photo of your ID', { exact: true }).setInputFiles({ name: 'id.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await expect(page.locator('.id-slot').filter({ hasText: 'Photo of your ID' }).getByText('Uploaded', { exact: true }))
    .toBeVisible();
  expect(await folder(employer)).toEqual(['document.jpg']);

  await page.goto('/#/settings');
  await page.getByRole('button', { name: 'Delete account' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByText('Your ID documents are waiting for a moderator', { exact: false })).toHaveCount(0);
  await dialog.getByLabel('Your password').fill(PASSWORD);
  await dialog.getByLabel('Type DELETE to confirm').fill('DELETE');
  await dialog.getByRole('button', { name: 'Delete account' }).click();
  await expect(page.getByText('Your account and everything in it has been deleted.')).toBeVisible();
  expect(await folder(employer)).toEqual([]);
});

test('delete account while ID files wait for a moderator says when they go', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Jana Testová ${tag}` });
  await openPerson(page, employer);
  await page.getByLabel('I understand').check();
  await page.getByLabel('Photo of your ID', { exact: true }).setInputFiles({ name: 'id.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await page.getByLabel('Selfie holding your ID', { exact: true }).setInputFiles({ name: 'me.png', mimeType: 'image/png', buffer: PNG });
  await expect(page.locator('.id-slot').getByText('Uploaded', { exact: true })).toHaveCount(2);
  await page.getByRole('button', { name: 'Send for verification' }).click();
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');

  await page.goto('/#/settings');
  await page.getByRole('button', { name: 'Delete account' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByText('Your ID documents are waiting for a moderator; we delete them within two days after your account is deleted.'))
    .toBeVisible();
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  expect(await folder(employer)).toEqual(['document.jpg', 'selfie.png']);
});

/** Uploads a file into the user's own ID folder, as the screen does (tests only). */
const uploadApi = (user, name, buffer, type) => uploadIdApi(user, name, buffer, type);
const removeApi = (user, names) => removeIdApi(user, names);

async function verifiedPerson(name) {
  const employer = await signUpApi({ role: 'employer', age: 30, name });
  await uploadApi(employer, 'document.jpg', JPEG, 'image/jpeg');
  await uploadApi(employer, 'selfie.png', PNG, 'image/png');
  await restAs(employer, 'POST', 'rpc/request_verification', { p_kind: 'person', p_legal_name: name });
  await approve(employer, { p_legal_name: name, p_adult_confirmed: true });
  await removeApi(employer, ['document.jpg', 'selfie.png']); // as the moderator page does after deciding
  return employer;
}

test('a verified person who changes their name uploads new files for the re-check', async ({ page, tag }) => {
  const employer = await verifiedPerson(`Jana Testová ${tag}`);

  await signInPage(page, employer);
  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByText('Verified person').first()).toBeVisible();
  await page.goto('/#/verification');
  await expect(page.locator('.verify-status')).toContainText('Verified person');

  await restAs(employer, 'PATCH', `private_details?user_id=eq.${employer.id}`, { full_name: `Jana Nová ${tag}` });
  await page.reload();
  await expect(page.locator('.verify-status'))
    .toContainText('You changed your name, so a moderator has to check it again. Upload a photo of your ID and a new selfie.');
  await expect(page.getByRole('button', { name: 'Send for verification' })).toHaveCount(0);
  await expect(page.getByLabel('Photo of your ID', { exact: true })).toBeDisabled();
  // No Send step here, so the notice doesn't speak of one.
  await expect(page.locator('.verify-notice')).toContainText(RENAMED_NOTICE);
  await expect(page.locator('.verify-notice')).not.toContainText("files you upload but don't send");
  await page.getByLabel('I understand').check();
  await page.getByLabel('Photo of your ID', { exact: true }).setInputFiles({ name: 'id.pdf', mimeType: 'application/pdf',
                                                                             buffer: Buffer.from('%PDF-1.4\n%test\n') });
  await page.getByLabel('Selfie holding your ID', { exact: true }).setInputFiles({ name: 'me.jpg', mimeType: 'image/jpeg', buffer: JPEG });
  await expect(page.locator('.id-slot').getByText('Uploaded', { exact: true })).toHaveCount(2);
  expect(await folder(employer)).toEqual(['document.pdf', 'selfie.jpg']);
  // With both files there, the request waits for a moderator, and says so at once and after a reload.
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');
  await expect(page.getByText(RENAMED_READY)).toBeVisible();
  await page.reload();
  await expect(page.locator('.verify-status')).toContainText('Waiting for a moderator');
  await expect(page.getByText(RENAMED_READY)).toBeVisible();
  // Replacing a file waits for the notice to be accepted again.
  const replace = page.getByRole('button', { name: 'Replace Photo of your ID' });
  await expect(replace).toBeDisabled();
  await page.getByLabel('I understand').check();
  await expect(replace).toBeEnabled();
  await page.getByLabel('I understand').uncheck();
  await expect(replace).toBeDisabled();

  await page.goto('/#/my-jobs');
  await expect(page.locator('.verify-line')).toContainText('Waiting for a moderator');
  await page.goto('/#/settings');
  await expect(page.locator('.settings-verification')).toContainText('Waiting for a moderator');
});

test('a verified person is told before and after a rename that the badge waits for a new check', async ({ page, tag }) => {
  const employer = await verifiedPerson(`Jana Testová ${tag}`);
  await signInPage(page, employer);
  await page.goto('/#/me');
  await page.getByRole('button', { name: 'Edit profile' }).click();
  const dialog = page.getByRole('dialog', { name: 'Edit profile' });
  const name = dialog.getByLabel('Name or organisation');
  await expect(name).toHaveValue(`Jana Testová ${tag}`);
  await expect(dialog.getByText(BADGE_WARNING)).toBeHidden();
  await name.fill(`Jana Nová ${tag}`);
  await expect(dialog.getByText(BADGE_WARNING)).toBeVisible();
  // The same name in other letters or spacing is no change.
  await name.fill(`  jana   TESTOVÁ ${tag} `);
  await expect(dialog.getByText(BADGE_WARNING)).toBeHidden();
  await name.fill(`Jana Nová ${tag}`);
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toHaveCount(0);

  const note = page.locator('.profile-recheck');
  await expect(note).toContainText('You changed your name, so your Verified person badge is off until a moderator checks it again.');
  // It stays after a reload and when coming back, as long as the new files are missing.
  await page.reload();
  await expect(note).toContainText('You changed your name, so your Verified person badge is off until a moderator checks it again.');
  await note.getByRole('link', { name: 'Upload a new photo of your ID' }).click();
  await expect(page).toHaveURL(/#\/verification$/);
  await expect(page.locator('.verify-status'))
    .toContainText('You changed your name, so a moderator has to check it again.');
  await page.goto('/#/me');
  await expect(note).toBeVisible();
  // Once both new files are there, the profile has nothing more to ask.
  await uploadApi(employer, 'document.jpg', JPEG, 'image/jpeg');
  await uploadApi(employer, 'selfie.png', PNG, 'image/png');
  await page.reload();
  await expect(page.getByRole('heading', { level: 1, name: `Jana Nová ${tag}` })).toBeVisible();
  await expect(note).toHaveCount(0);
});

test('an employer who isn\'t verified as a person gets no badge warning', async ({ page, tag }) => {
  const employer = await verifiedCompany(tag);
  await signInPage(page, employer);
  await page.goto('/#/me');
  await page.getByRole('button', { name: 'Edit profile' }).click();
  const dialog = page.getByRole('dialog', { name: 'Edit profile' });
  await dialog.getByLabel('Name or organisation').fill(`Firma Nová ${tag}`);
  await expect(dialog.getByText(BADGE_WARNING)).toHaveCount(0);
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.locator('.profile-recheck')).toHaveCount(0);
});

test('the person view is accessible and fits a phone in Czech', async ({ browser, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: 30, name: `Žluťoučká${'Přemysloslavová'.repeat(5)} ${tag}` });
  for (const theme of ['light', 'dark']) {
    const context = await browser.newContext({ bypassCSP: true, viewport: { width: 360, height: 740 }, locale: 'cs-CZ' });
    await stubThirdParties(context);
    await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
    const page = await context.newPage();
    await signInPage(page, employer);
    await page.goto('/#/verification');
    await page.getByLabel('Soukromá osoba').check();
    await page.getByLabel('Rozumím').check();
    await page.getByLabel('Fotka dokladu totožnosti', { exact: true })
      .setInputFiles({ name: 'id.jpg', mimeType: 'image/jpeg', buffer: JPEG });
    await expect(page.locator('.id-slot').getByText('Nahráno', { exact: true })).toHaveCount(1);
    await page.getByLabel('Selfie s dokladem v ruce', { exact: true })
      .setInputFiles({ name: 'x.gif', mimeType: 'image/gif', buffer: Buffer.from('GIF89a') });
    await expect(page.getByText('Použijte soubor JPEG, PNG nebo PDF do 8 MB.')).toBeVisible();
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
    const problems = (await axeCheck(page)).map((v) => `${theme}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
    expect(problems).toEqual([]);
    await context.close();
  }
});

test('workers have no verification screen', async ({ page }) => {
  await signInPage(page, await signUpApi({ role: 'worker', age: 17 }));
  await page.goto('/#/verification');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('This page is for employers');
});
