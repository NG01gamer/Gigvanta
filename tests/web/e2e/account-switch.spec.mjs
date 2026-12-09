// A dialog belongs to the account it was opened for. When another tab signs in
// as someone else (or signs out), an open dialog closes without doing anything,
// so nobody deletes, changes, blocks or reports as an account they didn't mean.
import { test, expect, signUpApi, signInPage, serviceRest, toStoredSession, stackEnv, PASSWORD } from './fixtures.mjs';

/** Another tab of the same browser signs in as `user` (or out, with null). */
async function switchInOtherTab(page, user) {
  const other = await page.context().newPage();
  await other.goto('/#/privacy');
  await other.evaluate((v) => {
    if (v === null) localStorage.removeItem('gv.session'); else localStorage.setItem('gv.session', v);
  }, user ? JSON.stringify(toStoredSession(user.session)) : null);
  await expect.poll(() => page.evaluate(() => window.__gv.seenUser)).toBe(user ? user.id : null);
  await other.close();
}

const exists = async (u) => (await serviceRest('GET', `profiles?select=id&id=eq.${u.id}`)).length === 1;

async function authEmail(u) {
  const { SUPABASE_URL, SUPABASE_SERVICE_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/auth/v1/admin/users/${u.id}`,
    { headers: { apikey: SUPABASE_SERVICE_KEY, Authorization: `Bearer ${SUPABASE_SERVICE_KEY}` } });
  const j = await r.json();
  return { email: j.email, newEmail: j.new_email || null };
}

test('Delete account opened for one account closes when another signs in elsewhere', async ({ page, tag }) => {
  // One person, two accounts with the same password: the likely case.
  const a = await signUpApi({ role: 'worker', age: 20, name: `Anna ${tag}` });
  const b = await signUpApi({ role: 'employer', age: null, name: `Bara ${tag}` });
  await signInPage(page, a);
  await page.goto('/#/settings');
  await page.getByRole('region', { name: 'Delete account' }).getByRole('button', { name: 'Delete account' }).click();
  const dlg = page.getByRole('dialog', { name: 'Delete your account?' });
  await dlg.getByLabel('Your password').fill(PASSWORD);
  await dlg.getByLabel('Type DELETE to confirm').fill('DELETE');

  await switchInOtherTab(page, b);
  await expect(dlg).toHaveCount(0);
  expect(await exists(a)).toBe(true);
  expect(await exists(b)).toBe(true);
});

test('Change email and Change password close on a switch; a sign-out closes them too', async ({ page, tag }) => {
  const a = await signUpApi({ role: 'worker', age: 20, name: `Anna ${tag}` });
  const b = await signUpApi({ role: 'worker', age: 22, name: `Bara ${tag}` });
  await signInPage(page, a);
  await page.goto('/#/settings');
  await page.getByRole('region', { name: 'Email', exact: true }).getByRole('button', { name: 'Change email' }).click();
  const em = page.getByRole('dialog', { name: 'Change email' });
  await em.getByLabel('New email').fill(`moved-${tag}@example.com`);
  await em.getByLabel('Your password').fill(PASSWORD);
  await switchInOtherTab(page, b);
  await expect(em).toHaveCount(0);
  expect(await authEmail(b)).toEqual({ email: b.email, newEmail: null });
  expect(await authEmail(a)).toEqual({ email: a.email, newEmail: null });

  await expect(page.getByRole('heading', { level: 1, name: 'Settings' })).toBeVisible();
  await page.getByRole('region', { name: 'Password' }).getByRole('button', { name: 'Change password' }).click();
  const pw = page.getByRole('dialog', { name: 'Change password' });
  await expect(pw).toBeVisible();
  await switchInOtherTab(page, null);
  await expect(pw).toHaveCount(0);
  await expect(page).toHaveURL(/#\/sign-in\?next=/);
});

test('a Block dialog opened for one account does nothing for the next one', async ({ page, tag }) => {
  const a = await signUpApi({ role: 'employer', age: null, name: `Anna ${tag}` });
  const b = await signUpApi({ role: 'employer', age: null, name: `Bara ${tag}` });
  const target = await signUpApi({ role: 'worker', age: 19, name: `Petr ${tag}` });
  await signInPage(page, a);
  await page.goto(`/#/profile/${target.id}`);
  await page.getByRole('button', { name: 'Block' }).click();
  const dlg = page.getByRole('dialog', { name: `Block Petr ${tag}?` });
  await expect(dlg).toBeVisible();
  await switchInOtherTab(page, b);
  await expect(dlg).toHaveCount(0);
  expect(await serviceRest('GET', `blocked_users?select=blocker_id&blocked_id=eq.${target.id}`)).toEqual([]);
});

test('Download my data started for one account saves nothing once another signs in meanwhile', async ({ page, tag }) => {
  const a = await signUpApi({ role: 'worker', age: 20, name: `Anna ${tag}` });
  const b = await signUpApi({ role: 'worker', age: 30, name: `Bara ${tag}` });
  await signInPage(page, a);
  await page.goto('/#/settings');
  let release;
  const held = new Promise((r) => { release = r; });
  let answered = false;
  await page.route('**/rest/v1/rpc/export_my_data', async (route) => {
    const response = await route.fetch();
    await held;
    await route.fulfill({ response });
    answered = true;
  });
  const downloads = [];
  page.on('download', (d) => downloads.push(d));
  await page.getByRole('region', { name: 'Download my data' }).getByRole('button', { name: 'Download', exact: true }).click();

  await switchInOtherTab(page, b);
  release();
  await expect.poll(() => answered).toBe(true);
  await page.waitForTimeout(500);
  expect(downloads).toHaveLength(0);
  await expect(page.getByText('Your data file was downloaded.')).toHaveCount(0);
});
