// People under 18 stay off the public website, employers are 18 or over, and
// the completed jobs on a profile are the server's count
// (20261224100000_minor_privacy.sql).
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, postApi,
         forgetBirthYear, pragueYear, stackEnv, stubThirdParties, axeCheck } from './fixtures.mjs';

const YEAR = pragueYear();
const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

async function makePublic(user) {
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/rest/v1/profiles?id=eq.${user.id}`, {
    method: 'PATCH',
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${user.token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ private_profile: false }),
  });
  expect(r.ok).toBe(true);
}

test('signed out, someone under 18 is never shown, even with a public profile', async ({ page, tag }) => {
  const kid = await signUpApi({ role: 'worker', age: 16, name: `Ema ${tag}` });
  await makePublic(kid);
  await postApi(kid, `Hledám brigádu ${tag}`);
  const adult = await signUpApi({ role: 'worker', age: 25, name: `Adam ${tag}` });
  await postApi(adult, `Dospělý příspěvek ${tag}`);

  await page.goto(`/#/profile/${kid.id}`);
  await expect(page.getByRole('heading', { level: 1, name: "This profile isn't available" })).toBeVisible();
  await expect(page.getByText(`Ema ${tag}`)).toHaveCount(0);
  await page.goto('/#/community');
  await expect(page.getByText(`Dospělý příspěvek ${tag}`)).toBeVisible();
  await expect(page.getByText(`Hledám brigádu ${tag}`)).toHaveCount(0);

  // Signed in, the public profile shows the full name.
  const viewer = await signUpApi({ role: 'worker', age: 30, name: `Vera ${tag}` });
  await signInPage(page, viewer);
  await page.goto(`/#/profile/${kid.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Ema ${tag}` })).toBeVisible();
});

test('a worker under 18 starts private, and Settings says who sees what', async ({ page, tag }) => {
  const kid = await signUpApi({ role: 'worker', age: 16, name: `Ema ${tag} Malá` });
  await signInPage(page, kid);
  await page.goto('/#/settings');
  const sec = page.getByRole('region', { name: 'Private profile' });
  await expect(sec.getByRole('checkbox', { name: 'Private profile' })).toBeChecked();
  await expect(sec).toContainText('signed-in members see your full name, profile text, skills, location, experience, reviews and posts');
  await expect(sec).toContainText("People who aren't signed in never see the profile of anyone under 18, whatever this setting says.");
  await expect(sec).toContainText("You're under 18, so people who aren't signed in never see your profile");
  await expect(page.locator('.account-btn')).toContainText('Ema M.');
});

test('an adult worker sees the same explanation without the under-18 note', async ({ page, tag }) => {
  const w = await signUpApi({ role: 'worker', age: 30, name: `Olga ${tag}` });
  await signInPage(page, w);
  await page.goto('/#/settings');
  const sec = page.getByRole('region', { name: 'Private profile' });
  await expect(sec.getByRole('checkbox', { name: 'Private profile' })).not.toBeChecked();
  await expect(sec).toContainText("never see the profile of anyone under 18");
  await expect(sec).not.toContainText("You're under 18");
});

test('the notice of a profile made private reads in Czech and opens Settings', async ({ page, tag }) => {
  const w = await signUpApi({ role: 'worker', age: 20, name: `Lucie ${tag}` });
  // An operator's correction makes her 16.
  await serviceRest('PATCH', `private_details?user_id=eq.${w.id}`, { birth_year: YEAR - 17 });
  await signInPage(page, w);
  await page.goto('/#/notifications');
  const item = page.getByRole('listitem').filter({ hasText: 'Your profile is now private' });
  await expect(item).toContainText("People who aren't signed in never see the profile of anyone under 18.");
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  const cs = page.getByRole('listitem').filter({ hasText: 'Váš profil je teď soukromý' });
  await expect(cs).toContainText('Profil nikoho mladšího 18 let lidé bez přihlášení nikdy neuvidí.');
  await cs.getByRole('link').click();
  await expect(page).toHaveURL(/#\/settings$/);
});

test('an employer without a year of birth confirms it once, then publishes', async ({ page, tag }) => {
  const e = await signUpApi({ role: 'employer', name: `Stará Firma ${tag}` });
  const old = await newJobApi(e, { title: `Starý inzerát ${tag}` });
  forgetBirthYear(e);
  await signInPage(page, e);

  // My jobs: the prompt, and the jobs as they were.
  await page.goto('/#/my-jobs');
  const card = page.getByRole('region', { name: 'Confirm your year of birth' });
  await expect(card).toContainText("you can't publish jobs or start a chat with anyone under 18");
  await expect(page.getByText(`Starý inzerát ${tag}`)).toBeVisible();

  // Publishing is refused with the reason.
  await page.goto('/#/post-job');
  await expect(page.getByRole('region', { name: 'Confirm your year of birth' })).toBeVisible();

  // Settings: under 18 is refused before anything is sent; a good year is saved once.
  await page.goto('/#/settings');
  await expect(page.getByRole('heading', { level: 1, name: 'Settings' })).toBeFocused();
  const s = page.getByRole('region', { name: 'Confirm your year of birth' });
  const sent = [];
  page.on('request', (r) => { if (r.url().includes('/rpc/confirm_birth_year')) sent.push(r.postDataJSON()); });
  await s.getByLabel('Year of birth').fill(String(YEAR - 18));
  await expect(s.getByLabel('Year of birth')).toHaveValue(String(YEAR - 18));
  await s.getByRole('button', { name: 'Confirm' }).click();
  await expect(s.getByText('Employers on Gigvanta must be 18 or over.')).toBeVisible();
  await expect(s.getByLabel('Year of birth')).toHaveAttribute('aria-invalid', 'true');
  expect(sent).toEqual([]);
  await s.getByLabel('Year of birth').fill(String(YEAR - 41));
  await s.getByRole('button', { name: 'Confirm' }).click();
  await expect(s.getByRole('status')).toHaveText('Thank you. You can publish jobs and write to people again.');
  expect(sent).toEqual([{ p_birth_year: YEAR - 41 }]);
  expect(await serviceRest('GET', `private_details?select=birth_year&user_id=eq.${e.id}`)).toEqual([{ birth_year: YEAR - 41 }]);

  // Gone from the other screens, and the job list is unchanged.
  await page.goto('/#/my-jobs');
  await expect(page.getByRole('heading', { level: 1, name: 'My jobs' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Confirm your year of birth' })).toHaveCount(0);
  expect(await serviceRest('GET', `jobs?select=status&id=eq.${old.id}`)).toEqual([{ status: 'open' }]);
});

test('an employer without a year of birth is told why a draft can\'t be published', async ({ page, tag }) => {
  const e = forgetBirthYear(await signUpApi({ role: 'employer', name: `Firma Bez Roku ${tag}` }));
  // A draft can still be saved; publishing it is what waits for the year.
  await newJobApi(e, { title: `Koncept ${tag}`, status: 'draft' });
  await signInPage(page, e);
  await page.goto('/#/my-jobs');
  await page.getByRole('button', { name: `Publish Koncept ${tag}` }).click();
  await expect(page.getByText('Employers on Gigvanta must be 18 or over. Confirm your year of birth in Settings first.'))
    .toBeVisible();
  expect(await serviceRest('GET', `jobs?select=status&employer_id=eq.${e.id}`)).toEqual([{ status: 'draft' }]);
});

test('a stranger sees how many jobs someone completed', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 22, name: `Petr ${tag}` });
  for (const title of [`Stěhování ${tag}`, `Úklid ${tag}`]) {
    const job = await newJobApi(employer, { title });
    const app = await applyApi(worker, job);
    await setStatusApi(employer, app.id, 'completed');
  }
  const stranger = await signUpApi({ role: 'worker', age: 30, name: `Cizí ${tag}` });
  await signInPage(page, stranger);
  await page.goto(`/#/profile/${worker.id}`);
  await expect(page.getByRole('list', { name: 'Statistics' })).toContainText('2 completed jobs');
  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByRole('list', { name: 'Statistics' })).toContainText('2 completed jobs');
  // Signed out too, for a public adult.
  await page.evaluate(() => localStorage.removeItem('gv.session'));
  await page.goto(`/#/profile/${worker.id}`);
  await expect(page.getByRole('list', { name: 'Statistics' })).toContainText('2 completed jobs');
});

test('the new screens are accessible and fit a phone, light and dark', async ({ browser, tag }) => {
  test.setTimeout(240_000);   // four browsers (light, dark, English, Czech), six screens each
  const legacy = forgetBirthYear(await signUpApi({ role: 'employer', name: `Firma ${'Dlouhatánská'.repeat(4)} ${tag}` }));
  await newJobApi(legacy, { title: `Koncept ${tag}`, status: 'draft' });
  const kid = await signUpApi({ role: 'worker', age: 20, name: `Žluťoučká ${tag}` });
  await serviceRest('PATCH', `private_details?user_id=eq.${kid.id}`, { birth_year: YEAR - 17 });   // the notice
  for (const theme of ['light', 'dark']) {
    for (const locale of ['en-US', 'cs-CZ']) {
      const context = await browser.newContext({ bypassCSP: true, viewport: { width: 390, height: 844 }, locale });
      await stubThirdParties(context);
      await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
      const page = await context.newPage();
      const check = async (what) => {
        expect(await noOverflow(page), `${theme} ${locale} ${what}`).toBeLessThanOrEqual(0);
        const problems = (await axeCheck(page)).map((v) => `${theme} ${locale} ${what}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
        expect(problems).toEqual([]);
      };
      // Create account as an employer, with the year refused.
      await page.goto('/#/sign-up');
      await page.locator('#su-role-employer').check();
      await page.locator('#su-year').fill(String(YEAR - 18));
      await page.locator('form button[type="submit"]').click();
      await expect(page.locator('#su-year')).toHaveAttribute('aria-invalid', 'true');
      await check('#/sign-up');
      // The employer from before: the card on Settings, My jobs and Post a job.
      await signInPage(page, legacy);
      for (const hash of ['#/settings', '#/my-jobs', '#/post-job']) {
        await page.goto(`/${hash}`);
        await expect(page.locator('.adult-confirm')).toBeVisible();
        await check(hash);
      }
      await page.locator('.adult-confirm input').fill(String(YEAR - 18));
      await page.locator('.adult-confirm button[type="submit"]').click();
      await expect(page.locator('.adult-confirm input')).toHaveAttribute('aria-invalid', 'true');
      await check('#/post-job with the year refused');
      // Someone under 18: Settings and the notice.
      await signInPage(page, kid);
      for (const hash of ['#/settings', '#/notifications']) {
        await page.goto(`/${hash}`);
        await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
        await check(`${hash} under 18`);
      }
      await context.close();
    }
  }
});
