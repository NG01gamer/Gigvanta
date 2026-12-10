// Saved searches: "Save this search" on Find work, the Saved searches tab with
// how many jobs are new, the daily email switch, rename and delete, the limit
// of 10, the stop link of the alert emails, and the privacy page's paragraphs
// about them.
import { test, expect, signUpApi, signInPage, newJobApi, restAs, serviceRest, dbScalar, axeCheck } from './fixtures.mjs';

const SATURDAY = { schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00',
  duration: 'Every Saturday, 9:00–13:00' };
const MONDAY = { schedule_kind: 'weekly', weekdays: [1], start_time: '09:00', end_time: '13:00',
  duration: 'Every Monday, 9:00–13:00' };

const row = (page, name) => page.locator('.search-rows > li').filter({
  has: page.getByRole('heading', { name, exact: true }) });

async function saveSearch(page, name) {
  await page.getByRole('button', { name: 'Save this search', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Save this search' });
  const field = dialog.getByRole('textbox', { name: 'Name' });
  if (name !== undefined) await field.fill(name);
  await dialog.getByRole('button', { name: 'Save this search', exact: true }).click();
  return dialog;
}

test('a worker saves a Weekend search and sees the new job it finds', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Eva ${tag}` });
  await signInPage(page, worker);
  await page.goto(`/#/jobs?q=${tag}&when=weekend`);
  const dialog = await saveSearch(page);
  await expect(dialog).toHaveCount(0);
  await expect(page.locator('.toast').filter({ hasText: 'Search saved.' })).toBeVisible();
  const [kept] = await restAs(worker, 'GET', 'saved_searches?select=name,filters');
  expect(kept.filters).toEqual({ q: tag, when: 'weekend' });
  expect(kept.name).toContain('Weekend');
  // The name it was given is the filters' summary; call it Weekend.
  await restAs(worker, 'PATCH', `saved_searches?user_id=eq.${worker.id}`, { name: 'Weekend' });

  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  await newJobApi(employer, { title: `Sobota ${tag}`, ...SATURDAY });
  await newJobApi(employer, { title: `Pondeli ${tag}`, ...MONDAY });

  // Find work keeps the open jobs it loaded for a minute: load them afresh.
  await page.goto('/#/saved?tab=searches');
  await page.reload();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Saved searches');
  await expect(page.locator('.saved-tabs').getByRole('link', { name: 'Saved searches' }))
    .toHaveAttribute('aria-current', 'page');
  const weekend = row(page, 'Weekend');
  await expect(weekend.locator('.search-summary')).toContainText('Weekend');
  await expect(weekend.locator('.badge-new')).toHaveText('1 new');

  // In Czech
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  await expect(weekend.locator('.search-summary')).toContainText('Víkend');
  await expect(weekend.locator('.badge-new')).toHaveText('1 nová');
  await page.evaluate(() => localStorage.setItem('gv.lang', 'en'));
  await page.reload();

  // Opening it shows the job; back on the tab nothing is new any more.
  await weekend.getByRole('link', { name: 'Weekend' }).click();
  await expect(page).toHaveURL(new RegExp(`q=${tag}`));
  await expect(page.getByRole('article', { name: `Sobota ${tag}` })).toBeVisible();
  await expect(page.getByRole('article', { name: `Pondeli ${tag}` })).toHaveCount(0);
  await page.goto('/#/saved?tab=searches');
  await expect(weekend.getByRole('link', { name: 'Weekend' })).toBeVisible();
  await expect(weekend.locator('.badge-new')).toHaveCount(0);

  // Rename
  await weekend.getByRole('button', { name: 'Rename' }).click();
  const rename = page.getByRole('dialog', { name: 'Rename' });
  await expect(rename.getByRole('textbox', { name: 'Name' })).toHaveValue('Weekend');
  await rename.getByRole('textbox', { name: 'Name' }).fill('   ');
  await rename.getByRole('button', { name: 'Rename' }).click();
  await expect(rename.locator('.dialog-error')).toHaveText('Enter a name.');
  await rename.getByRole('textbox', { name: 'Name' }).fill('Soboty');
  await rename.getByRole('button', { name: 'Rename' }).click();
  await expect(rename).toHaveCount(0);
  const soboty = row(page, 'Soboty');
  await expect(soboty).toBeVisible();
  await expect(weekend).toHaveCount(0);
  expect((await restAs(worker, 'GET', 'saved_searches?select=name')).map((s) => s.name)).toEqual(['Soboty']);

  // Delete
  await soboty.getByRole('button', { name: 'Delete' }).click();
  await expect(soboty).toHaveCount(0);
  await expect(page.getByText('No saved searches yet. On Find work, choose filters and press Save this search.'))
    .toBeVisible();
  expect(await restAs(worker, 'GET', 'saved_searches?select=id')).toEqual([]);
});

test('Enter in the name field saves or renames the search', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Ema ${tag}` });
  await signInPage(page, worker);
  await page.goto(`/#/jobs?q=${tag}&when=weekend`);
  await page.getByRole('button', { name: 'Save this search', exact: true }).click();
  const save = page.getByRole('dialog', { name: 'Save this search' });
  await expect(save.getByRole('textbox', { name: 'Name' })).toBeFocused();
  await save.getByRole('textbox', { name: 'Name' }).fill('Weekend');
  await page.keyboard.press('Enter');
  await expect(save).toHaveCount(0);
  await expect(page.locator('.toast').filter({ hasText: 'Search saved.' })).toBeVisible();
  expect((await restAs(worker, 'GET', 'saved_searches?select=name')).map((s) => s.name)).toEqual(['Weekend']);

  await page.goto('/#/saved?tab=searches');
  await row(page, 'Weekend').getByRole('button', { name: 'Rename' }).click();
  const rename = page.getByRole('dialog', { name: 'Rename' });
  const field = rename.getByRole('textbox', { name: 'Name' });
  await field.fill('');
  await field.press('Enter');
  await expect(rename.locator('.dialog-error')).toHaveText('Enter a name.');
  await expect(field).toBeFocused();
  await field.fill('Nove jmeno');
  await field.press('Enter');
  await expect(rename).toHaveCount(0);
  await expect(row(page, 'Nove jmeno')).toBeVisible();
  expect((await restAs(worker, 'GET', 'saved_searches?select=name')).map((s) => s.name)).toEqual(['Nove jmeno']);
});

test('each control of a saved search names the search', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Kim ${tag}` });
  await restAs(worker, 'POST', 'saved_searches', { name: 'Weekend', filters: { when: 'weekend' } });
  await restAs(worker, 'POST', 'saved_searches', { name: 'Summer', filters: { when: 'summer' } });
  await signInPage(page, worker);
  await page.goto('/#/saved?tab=searches');
  for (const name of ['Weekend', 'Summer']) {
    const r = row(page, name);
    await expect(r.locator('.search-rename')).toHaveAccessibleName(`Rename ${name}`);
    await expect(r.locator('.btn-danger-quiet')).toHaveAccessibleName(`Delete ${name}`);
    await expect(r.getByRole('checkbox')).toHaveAccessibleName(`Email me new jobs once a day for ${name}`);
  }
  // After a rename the controls carry the new name.
  await row(page, 'Weekend').getByRole('button', { name: 'Rename Weekend' }).click();
  const rename = page.getByRole('dialog', { name: 'Rename' });
  await rename.getByRole('textbox', { name: 'Name' }).fill('Soboty');
  await rename.getByRole('button', { name: 'Rename', exact: true }).click();
  await expect(rename).toHaveCount(0);
  await expect(row(page, 'Soboty').locator('.btn-danger-quiet')).toHaveAccessibleName('Delete Soboty');
  await expect(row(page, 'Soboty').locator('.search-rename')).toBeFocused();
  expect(await axeCheck(page)).toEqual([]);

  // In Czech
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  const summer = row(page, 'Summer');
  await expect(summer.locator('.search-rename')).toHaveAccessibleName('Přejmenovat: Summer');
  await expect(summer.locator('.btn-danger-quiet')).toHaveAccessibleName('Smazat: Summer');
  await expect(summer.getByRole('checkbox')).toHaveAccessibleName('Posílat mi nové nabídky e-mailem jednou denně: Summer');
  expect(await axeCheck(page)).toEqual([]);
});

test('the eleventh search is refused with the limit', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Ota ${tag}` });
  for (let i = 0; i < 10; i += 1) await restAs(worker, 'POST', 'saved_searches', { name: `S${i}`, filters: { q: `${tag}${i}` } });
  await signInPage(page, worker);
  await page.goto(`/#/jobs?when=summer`);
  const dialog = await saveSearch(page, 'Prazdniny');
  await expect(dialog.locator('.dialog-error')).toHaveText('You can keep up to 10 saved searches. Delete one first.');
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  expect((await restAs(worker, 'GET', 'saved_searches?select=id')).length).toBe(10);
});

test('a long search text is saved within the limit', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Lea ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.locator('.search-input')).toHaveAttribute('maxlength', '200');
  const long = `${tag}${'a'.repeat(250)}`;
  await page.goto(`/#/jobs?q=${long}`);
  const dialog = await saveSearch(page, 'Dlouhé');
  await expect(dialog).toHaveCount(0);
  await expect(page.locator('.toast').filter({ hasText: 'Search saved.' })).toBeVisible();
  const [kept] = await restAs(worker, 'GET', 'saved_searches?select=filters');
  expect(kept.filters).toEqual({ q: long.slice(0, 200) });
});

test('a search that fails to save or delete says so', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Petr ${tag}` });
  await restAs(worker, 'POST', 'saved_searches', { name: 'Weekend', filters: { when: 'weekend' } });
  await signInPage(page, worker);
  await page.route('**/rest/v1/saved_searches*', (route) => {
    const method = route.request().method();
    if (!['POST', 'PATCH', 'DELETE'].includes(method)) return route.fallback();
    return route.fulfill({ status: method === 'POST' ? 400 : 500, contentType: 'application/json',
      body: JSON.stringify(method === 'POST'
        ? { code: '23514', hint: 'bad_filters', message: 'saved_searches.filters: at most 15 keys' }
        : { code: 'XX000', message: 'internal error' }) });
  });
  await page.goto('/#/jobs?when=summer');
  const dialog = await saveSearch(page, 'Prazdniny');
  await expect(dialog.locator('.dialog-error')).toHaveText("The search couldn't be saved. Please try again.");
  await dialog.getByRole('button', { name: 'Cancel' }).click();

  await page.goto('/#/saved?tab=searches');
  const weekend = row(page, 'Weekend');
  await weekend.getByRole('button', { name: 'Rename' }).click();
  const rename = page.getByRole('dialog', { name: 'Rename' });
  await rename.getByRole('textbox', { name: 'Name' }).fill('Soboty');
  await rename.getByRole('button', { name: 'Rename' }).click();
  await expect(rename.locator('.dialog-error')).toHaveText("The search couldn't be saved. Please try again.");
  await rename.getByRole('button', { name: 'Cancel' }).click();

  await weekend.getByRole('button', { name: 'Delete' }).focus();
  await page.keyboard.press('Enter');
  await expect(page.locator('.toast').filter({ hasText: "The search couldn't be deleted. Please try again." }))
    .toBeVisible();
  await expect(weekend).toBeVisible();
  // Focus stays on the button, so keyboard and screen reader users keep their place.
  await expect(weekend.getByRole('button', { name: 'Delete' })).toBeFocused();
  await expect(page.getByText("The job couldn't be saved.")).toHaveCount(0);
});

test('only workers can save a search, and only with a filter set', async ({ page, tag }) => {
  await page.goto(`/#/jobs?when=weekend`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Find work');
  await expect(page.getByRole('button', { name: 'Save this search' })).toHaveCount(0);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  await signInPage(page, employer);
  await page.goto(`/#/jobs?when=weekend`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Find work');
  await expect(page.getByRole('button', { name: 'Save this search' })).toHaveCount(0);
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Jana ${tag}` });
  await signInPage(page, worker);
  await page.goto('/#/jobs');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Find work');
  await expect(page.getByRole('button', { name: 'Save this search' })).toBeHidden();
  await page.goto('/#/jobs?when=weekend');
  await expect(page.getByRole('button', { name: 'Save this search' })).toBeVisible();
});

test('the privacy page says who sees saved searches and what their emails hold', async ({ page }) => {
  await page.goto('/#/privacy');
  await expect(page.locator('#privacy-searches h2')).toHaveText('Saved searches');
  await expect(page.locator('#privacy-searches')).toContainText('Your saved searches are visible only to you.');
  await expect(page.locator('#privacy-searches')).toContainText(
    'If you turn on emails for a search, we send at most one a day with the titles of new jobs');
  await expect(page.locator('#privacy-searches')).toContainText('under 18, the email gives only how many jobs are new');
});

test('daily emails for a search: the switch, the pause and the stop link', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Ivo ${tag}` });
  dbScalar(`update auth.users set email = 'i-${tag}@testy.gigvanta.eu', confirmation_sent_at = now() where id = '${worker.id}'`);
  const [search] = await restAs(worker, 'POST', 'saved_searches', { name: 'Weekend', filters: { when: 'weekend' } });
  const alertOf = async () => (await restAs(worker, 'GET', `saved_searches?select=alert&id=eq.${search.id}`))[0].alert;
  await signInPage(page, worker);
  await page.goto('/#/saved?tab=searches');
  const weekend = row(page, 'Weekend');
  const box = weekend.getByRole('checkbox', { name: 'Email me new jobs once a day' });
  await expect(box).not.toBeChecked();
  await expect(page.locator('.search-noaddress')).toHaveCount(0);
  await box.check();
  await expect(page.locator('.toast').filter({ hasText: 'Daily emails are on.' })).toBeVisible();
  await expect.poll(alertOf).toBe('daily');
  await page.reload();
  await expect(box).toBeChecked();
  await expect(weekend.locator('.search-paused')).toBeHidden();

  // Not opened for 91 days: no emails until it is opened again.
  await serviceRest('PATCH', `saved_searches?id=eq.${search.id}`,
    { last_seen_at: new Date(Date.now() - 91 * 864e5).toISOString() });
  await page.reload();
  await expect(weekend.locator('.search-paused')).toHaveText('Alerts paused: open this search to restart them.');
  await expect(box).toHaveAccessibleDescription('Alerts paused: open this search to restart them.');
  expect(await axeCheck(page)).toEqual([]);
  await box.uncheck();
  await expect.poll(alertOf).toBe('off');
  await expect(weekend.locator('.search-paused')).toBeHidden();

  // The stop link in an alert email turns them off for every search.
  await restAs(worker, 'PATCH', `saved_searches?id=eq.${search.id}`, { alert: 'daily' });
  await restAs(worker, 'POST', 'saved_searches', { name: 'Summer', filters: { when: 'summer' }, alert: 'daily' });
  const tok = dbScalar(`select private.email_stop_token('${worker.id}')`);
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto(`/#/email-off?t=${tok}&g=alerts`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Stop job alerts?');
  await page.getByRole('button', { name: 'Stop these emails' }).click();
  await expect(page.locator('main').getByRole('status')).toHaveText(/^Done\. You won't get job alerts any more\./);
  await expect(page.locator('main').getByRole('link', { name: 'Saved searches' })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
  expect((await restAs(worker, 'GET', 'saved_searches?select=alert')).map((s) => s.alert)).toEqual(['off', 'off']);
  expect(await serviceRest('GET', `email_settings?user_id=eq.${worker.id}`)).toEqual([]);

  // In Czech
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.goto(`/#/email-off?t=${tok}&g=alerts`);
  await page.reload();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Zrušit upozornění na nabídky?');
  await page.goto('/#/saved?tab=searches');
  await expect(row(page, 'Weekend').getByRole('checkbox', { name: 'Posílat mi nové nabídky e-mailem jednou denně' }))
    .not.toBeChecked();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
});

test('an address no alert can reach is named on Saved searches', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Ula ${tag}` });
  const address = `u-${tag}@testy.gigvanta.eu`;
  dbScalar(`update auth.users set email = '${address}', confirmation_sent_at = null where id = '${worker.id}'`);
  await restAs(worker, 'POST', 'saved_searches', { name: 'Weekend', filters: { when: 'weekend' } });
  await signInPage(page, worker);
  await page.goto('/#/saved?tab=searches');
  const note = page.locator('.search-noaddress');
  await expect(note).toContainText(`We don't send job alerts to ${address}, because this address was never confirmed.`);
  await expect(note.getByRole('link', { name: 'Email settings' })).toHaveAttribute('href', '#/settings/emails');
  const box = row(page, 'Weekend').getByRole('checkbox', { name: 'Email me new jobs once a day' });
  await expect(box).toHaveAccessibleDescription(new RegExp(`^We don't send job alerts to ${address}`));
  await box.check();
  await expect(page.locator('.toast').filter({ hasText: `Daily emails are on, but they can't reach ${address} yet.` }))
    .toBeVisible();
  await expect(page.locator('.toast').filter({ hasText: /^Daily emails are on\.$/ })).toHaveCount(0);
  expect(await axeCheck(page)).toEqual([]);

  // A reserved address, in Czech
  dbScalar(`update auth.users set email = 'u-${tag}@example.com', confirmation_sent_at = now() where id = '${worker.id}'`);
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  await expect(note).toContainText(`Na adresu u-${tag}@example.com upozornění na nabídky posílat nemůžeme.`);
  await expect(note.getByRole('link', { name: 'Nastavení e-mailů' })).toBeVisible();
  await page.setViewportSize({ width: 360, height: 740 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
});

test('stop all from an alert email says where each email goes back on, also after a reload', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 20, name: `Eva ${tag}` });
  await restAs(worker, 'POST', 'saved_searches', { name: 'Weekend', filters: { when: 'weekend' }, alert: 'daily' });
  const tok = dbScalar(`select private.email_stop_token('${worker.id}')`);
  await page.goto(`/#/email-off?t=${tok}&g=alerts`);
  await page.getByRole('button', { name: 'Stop all emails from Gigvanta' }).click();
  const status = page.locator('main').getByRole('status');
  const said = "Done. You won't get any emails from Gigvanta any more. You can turn them back on in Settings, "
    + 'and job alerts for each search in Saved searches.';
  await expect(status).toHaveText(said);
  expect(page.url()).not.toContain(tok);
  for (const again of [false, true]) {
    if (again) {
      await page.reload();
      await expect(status).toHaveText(said);
    }
    await expect(page.locator('main').getByRole('link', { name: 'Settings' })).toBeVisible();
    await expect(page.locator('main').getByRole('link', { name: 'Saved searches' })).toBeVisible();
  }
  expect(await axeCheck(page)).toEqual([]);
  expect((await restAs(worker, 'GET', 'saved_searches?select=alert')).map((s) => s.alert)).toEqual(['off']);
  expect(await serviceRest('GET', `email_settings?select=applications,messages,account&user_id=eq.${worker.id}`))
    .toEqual([{ applications: 'off', messages: 'off', account: 'off' }]);
});

test('in Czech at 360 px nothing scrolls sideways, and axe finds nothing', async ({ page, tag }) => {
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  await restAs(worker, 'POST', 'saved_searches', {
    name: 'Víkendy a prázdniny u Prahy, dlouhý název, který se zalomí',
    filters: { when: 'weekend,summer', remote: '1', q: tag },
  });
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/');
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await signInPage(page, worker);
  await page.goto('/#/saved?tab=searches');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Uložená hledání');
  await expect(page.locator('.search-summary')).toContainText('Víkend');
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
  await page.locator('.saved-tabs').getByRole('link', { name: 'Uložené nabídky', exact: true }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Uložené nabídky');
  expect(await axeCheck(page)).toEqual([]);

  await page.goto(`/#/jobs?q=${tag}&when=weekend`);
  await page.getByRole('button', { name: 'Uložit hledání', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Uložit hledání' });
  await expect(dialog.getByRole('textbox', { name: 'Název' })).toHaveValue(/Víkend/);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  expect(await axeCheck(page)).toEqual([]);
  await dialog.getByRole('button', { name: 'Zrušit' }).click();

  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/#/privacy');
  await expect(page.locator('#privacy-searches h2')).toHaveText('Uložená hledání');
});
