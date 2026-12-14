// Stage 1 of the safety plan on the website: a job with work under way offers
// "Close job instead" when its delete is refused, someone under 18 has no
// public-profile switch and is told why, the review form asks whether the job
// happened with nothing chosen, and a refusal the website doesn't know shows the
// general sentence. The new screens pass axe, light and dark, Czech and English.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, serviceRest, stubThirdParties,
  axeCheck } from './fixtures.mjs';

const strings = (lang) => JSON.parse(readFileSync(new URL(`../../../website/i18n/${lang}.json`, import.meta.url), 'utf8'));
const S = { en: strings('en'), cs: strings('cs') };
const fill = (text, params) => text.replace(/\{(\w+)\}/g, (_, k) => params[k]);

test('Delete on a job whose applicant is now at work gives the reason and a Close that works', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Stěhování ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  const row = page.getByRole('article', { name: `Stěhování ${tag}` });
  await expect(row.getByRole('button', { name: `Delete Stěhování ${tag}` })).toBeVisible();
  // The work starts while the list is open.
  await setStatusApi(employer, app.id, 'in_progress');

  await row.getByRole('button', { name: `Delete Stěhování ${tag}` }).click();
  const dlg = page.getByRole('dialog', { name: `Delete “Stěhování ${tag}”?` });
  await expect(dlg).toContainText('All conversations about it are kept.');
  await expect(dlg.getByRole('button', { name: 'Close job instead' })).toHaveCount(0);
  await dlg.getByRole('button', { name: 'Delete job' }).click();
  await expect(dlg.getByRole('alert')).toHaveText("This job has work under way or finished, so it can't be deleted. Close it instead.");
  await dlg.getByRole('button', { name: 'Close job instead' }).click();
  await expect(dlg).toHaveCount(0);
  await expect(page.getByText('Job closed. It no longer takes applications.')).toBeVisible();
  const closed = page.getByRole('region', { name: 'Closed' });
  await expect(closed.getByRole('article', { name: `Stěhování ${tag}` })).toBeVisible();
  await expect(closed.getByRole('button', { name: `Reopen Stěhování ${tag}` })).toBeFocused();
  await expect(closed.getByRole('button', { name: `Delete Stěhování ${tag}` })).toHaveCount(0);
  expect(await serviceRest('GET', `jobs?select=status&id=eq.${job.id}`)).toEqual([{ status: 'closed' }]);
});

test('a 16-year-old\'s Settings has no public-profile switch and says why', async ({ page, tag }) => {
  const kid = await signUpApi({ role: 'worker', age: 16, name: `Ema ${tag}` });
  await signInPage(page, kid);
  await page.goto('/#/settings');
  const sec = page.getByRole('region', { name: 'Private profile' });
  await expect(sec).toContainText('Private profile: on');
  await expect(sec).toContainText("You're under 18, so your profile is always private: only people you've applied to, chatted with or reviewed see it.");
  await expect(sec.getByRole('checkbox')).toHaveCount(0);
  await expect(page.getByRole('checkbox', { name: 'Private profile' })).toHaveCount(0);
  // The server keeps it private whatever is sent.
  expect(await serviceRest('GET', `profiles?select=private_profile&id=eq.${kid.id}`)).toEqual([{ private_profile: true }]);
});

test('the review form starts with neither Yes nor No, and can\'t be sent until one is chosen', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  const job = await newJobApi(employer, { title: `Úklid ${tag}`, payment_type: 'fixed', payment: 500 });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'completed');
  const sent = [];
  page.on('request', (r) => { if (r.method() === 'POST' && /\/rest\/v1\/reviews/.test(r.url())) sent.push(r.url()); });
  await signInPage(page, worker);
  await page.goto('/#/applications');
  const row = page.getByRole('article', { name: `Úklid ${tag}` });
  await row.getByRole('button', { name: 'Leave review' }).click();
  const rev = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  const happened = rev.getByRole('group', { name: 'Did this job happen?' });
  const yes = happened.getByRole('radio', { name: 'Yes, it happened' });
  const no = happened.getByRole('radio', { name: "No, it didn't happen" });
  await expect(yes).not.toBeChecked();
  await expect(no).not.toBeChecked();
  await rev.getByRole('radio', { name: /^4 stars/ }).check();
  await rev.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev.getByRole('alert')).toHaveText('Choose whether this job happened.');
  await expect(yes).toBeFocused();
  expect(sent).toEqual([]);
  await yes.check();
  await rev.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev).toHaveCount(0);
  await expect(row.locator('.timeline-confirmed')).toHaveClass(/timeline-done/);
  expect(sent.length).toBe(1);
  await expect.poll(async () => (await serviceRest('GET', `applications?select=worker_confirmed_at&id=eq.${app.id}`))[0]
    .worker_confirmed_at).not.toBeNull();
});

test('a refusal with a hint the website doesn\'t know shows the general sentence', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  const job = await newJobApi(employer, { title: `Venčení ${tag}`, payment_type: 'fixed', payment: 300 });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'completed');
  await page.route(/\/rest\/v1\/reviews(\?|$)/, (route) => (route.request().method() === 'POST'
    ? route.fulfill({ status: 403, contentType: 'application/json',
                      body: JSON.stringify({ code: '42501', hint: 'a_reason_from_later', message: 'refused' }) })
    : route.fallback()));
  await signInPage(page, worker);
  await page.goto('/#/applications');
  await page.getByRole('article', { name: `Venčení ${tag}` }).getByRole('button', { name: 'Leave review' }).click();
  const rev = page.getByRole('dialog', { name: `Review Firma ${tag}` });
  await rev.getByRole('radio', { name: /^5 stars/ }).check();
  await rev.getByRole('radio', { name: "No, it didn't happen" }).check();
  await rev.getByRole('button', { name: 'Submit review' }).click();
  await expect(rev.getByRole('alert')).toHaveText("Your review couldn't be saved.");
  await expect(rev).not.toContainText('a_reason_from_later');
  await expect(rev).not.toContainText('refusal.');
});

test('the new screens pass axe, light and dark, in Czech and English', async ({ browser, tag }) => {
  test.setTimeout(240000);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const kid = await signUpApi({ role: 'worker', age: 16, name: `Ema ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  const job = await newJobApi(employer, { title: `Zahrada ${tag}`, payment_type: 'fixed', payment: 400 });
  await setStatusApi(employer, (await applyApi(worker, job)).id, 'completed');
  await newJobApi(employer, { title: `Pole ${tag}` });   // no work: it offers Delete
  for (const theme of ['light', 'dark']) {
    for (const [locale, lang] of [['en-US', 'en'], ['cs-CZ', 'cs']]) {
      const s = S[lang];
      const context = await browser.newContext({ bypassCSP: true, viewport: { width: 360, height: 740 }, locale });
      await stubThirdParties(context);
      await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
      const page = await context.newPage();
      const check = async (where) => {
        const problems = (await axeCheck(page)).map((v) => `${theme} ${lang} ${where}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
        expect(problems).toEqual([]);
      };

      // Settings of someone under 18.
      await signInPage(page, kid);
      await page.goto('/#/settings');
      await expect(page.getByText(s['settings.privateMinorLocked'])).toBeVisible();
      await check('settings, under 18');

      // The review form with its question.
      await signInPage(page, worker);
      await page.goto('/#/applications');
      await page.getByRole('article', { name: `Zahrada ${tag}` }).getByRole('button', { name: s['applications.leaveReview'] }).click();
      const rev = page.getByRole('dialog', { name: fill(s['review.title'], { name: `Firma ${tag}` }) });
      await expect(rev.getByRole('group', { name: s['review.happened.legend'] })).toBeVisible();
      await rev.getByRole('button', { name: s['review.submit'] }).click();
      await expect(rev.getByRole('alert')).toHaveText(s['review.err.rating']);
      await check('review dialog');
      await page.keyboard.press('Escape');
      await expect(page.locator('dialog[open]')).toHaveCount(0);

      // My jobs: a refused delete with its Close button (the refusal is answered here).
      await page.route(/\/rest\/v1\/jobs\?/, (route) => (route.request().method() === 'DELETE'
        ? route.fulfill({ status: 200, contentType: 'application/json', body: '[]' })
        : route.fallback()));
      await signInPage(page, employer);
      await page.goto('/#/my-jobs');
      await page.getByRole('button', { name: fill(s['my_jobs.deleteLabel'], { title: `Pole ${tag}` }) }).click();
      const dlg = page.locator('dialog[open]');
      await dlg.getByRole('button', { name: s['my_jobs.deleteConfirm'] }).click();
      await expect(dlg.getByRole('button', { name: s['my_jobs.closeInstead'] })).toBeVisible();
      await check('delete refused');
      await page.keyboard.press('Escape');
      await page.unroute(/\/rest\/v1\/jobs\?/);
      await context.close();
    }
  }
});
