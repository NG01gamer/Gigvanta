// Admins: Edit as moderator and Delete job on someone else's job, deleting
// posts and comments on Community, and Moderation → Admin (finding a person,
// limiting their messaging, naming moderators), with the log in words, in both
// languages, at phone width and with a keyboard.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, postApi, commentApi, makeModerator,
  makeAdmin, restAs, serviceRest, stubThirdParties, axeCheck, reportThriceApi } from './fixtures.mjs';

async function admin(tag, extra = '') {
  return makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Admin ${extra}${tag}` }));
}

async function notes(user, kind) {
  return (await restAs(user, 'GET', `notifications?kind=eq.${kind}&select=title,body,link_id&order=created_at.asc`));
}

const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

test('an admin edits someone else\'s job, and the employer is told why', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Venčení psa ${tag}`, description: 'Volejte 777 123 456' });
  await signInPage(page, await admin(tag));
  await page.goto(`/#/job/${job.id}`);
  const tools = page.getByRole('region', { name: 'Moderation' });
  await expect(tools).toContainText('The employer is told about each change');
  await tools.getByRole('link', { name: 'Edit as moderator' }).click();

  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Edit as moderator');
  await expect(page.getByText(`This job is Firma ${tag}'s.`)).toBeVisible();
  await expect(page.getByLabel('Title')).toHaveValue(`Venčení psa ${tag}`);
  await page.getByLabel('Description').fill('Pište přes Gigvantu.');
  await page.getByLabel('Reason for the employer (optional)').fill('Telefonní číslo smazáno.');
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByText('Saved. The employer was told.')).toBeVisible();
  await expect(page).toHaveURL(new RegExp(`#/job/${job.id}$`));
  await expect(page.getByText('Pište přes Gigvantu.')).toBeVisible();

  const [row] = await serviceRest('GET', `jobs?id=eq.${job.id}&select=description,employer_id`);
  expect(row).toEqual({ description: 'Pište přes Gigvantu.', employer_id: employer.id });
  expect(await notes(employer, 'moderation')).toEqual([{
    title: 'Job edited by a moderator', link_id: job.id,
    body: `A Gigvanta moderator edited your job "Venčení psa ${tag}". Reason: Telefonní číslo smazáno.` }]);

  // The employer reads it in their language, with the reason, and it opens the job in My jobs.
  await signInPage(page, employer);
  await page.goto('/#/notifications');
  const item = page.locator('.notif').filter({ hasText: 'Job edited by a moderator' });
  await expect(item).toContainText(`A Gigvanta moderator edited your job “Venčení psa ${tag}”. Reason: Telefonní číslo smazáno.`);
  await expect(item.getByRole('link')).toHaveAttribute('href', `#/my-jobs/${job.id}`);
});

test('the rules for jobs hold for an admin\'s edit', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Sklad ${tag}`, payment: 200 });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await signInPage(page, await admin(tag));
  await page.goto(`/#/moderate-job/${job.id}`);
  await page.getByLabel('Pay per hour (Kč)').fill('100');
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByText("Someone is accepted for this job, so its pay can't go down")).toBeVisible();
  const [row] = await serviceRest('GET', `jobs?id=eq.${job.id}&select=payment`);
  expect(Number(row.payment)).toBe(200);
  expect(await notes(employer, 'moderation')).toEqual([]);
  // Saving nothing changes nothing and tells nobody.
  await page.getByLabel('Pay per hour (Kč)').fill('200');
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByText('Nothing was changed.')).toBeVisible();
  expect(await notes(employer, 'moderation')).toEqual([]);
});

test('an admin deletes a job; the employer and the applicants are told', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const title = `Podezřelá brigáda ${tag}`;
  const job = await newJobApi(employer, { title });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  await applyApi(worker, job);
  await signInPage(page, await admin(tag));
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: 'Delete job' }).click();
  const dialog = page.getByRole('dialog', { name: 'Delete this job?' });
  await dialog.getByLabel('Reason (optional)').fill('Chce zálohu předem.');
  // Enter in the reason confirms, as in any dialog with a text field.
  await dialog.getByLabel('Reason (optional)').press('Enter');
  await expect(page.getByText('Job deleted. The employer and the people waiting on it were told.')).toBeVisible();
  await expect(page).toHaveURL(/#\/jobs$/);
  expect(await serviceRest('GET', `jobs?id=eq.${job.id}&select=id`)).toEqual([]);
  expect(await notes(employer, 'moderation')).toEqual([{ title: 'Job removed by a moderator', link_id: null,
    body: `A Gigvanta moderator removed your job "${title}". Reason: Chce zálohu předem.` }]);
  expect(await notes(worker, 'job_removed')).toEqual([{ title: 'Job removed by a moderator', link_id: null,
    body: `"${title}" was removed by a Gigvanta moderator, so your application was closed.` }]);
});

test('a job with work under way is not deleted, and the dialog says why', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Rozjetá práce ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await setStatusApi(employer, app.id, 'in_progress');
  await signInPage(page, await admin(tag));
  await page.goto(`/#/job/${job.id}`);
  await page.getByRole('button', { name: 'Delete job' }).click();
  const dialog = page.getByRole('dialog', { name: 'Delete this job?' });
  await dialog.getByRole('button', { name: 'Delete job' }).click();
  await expect(dialog.getByRole('alert')).toHaveText(
    "Work on this job is under way or done, so it can't be deleted. You can close it instead.");
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await expect(page.getByRole('button', { name: 'Delete job' })).toBeFocused();
  expect(await serviceRest('GET', `jobs?id=eq.${job.id}&select=id`)).toEqual([{ id: job.id }]);
});

test('an admin deletes a comment and a post on Community', async ({ page, tag }) => {
  const author = await signUpApi({ role: 'worker', age: 19, name: `Autorka ${tag}` });
  const commenter = await signUpApi({ role: 'worker', age: 19, name: `Komentující ${tag}` });
  const post = await postApi(author, `Prodám učebnice ${tag}`);
  const comment = await commentApi(commenter, post, `Napiš mi na Insta ${tag}`);
  await signInPage(page, await admin(tag));
  await page.goto(`/#/community/${post.id}`);
  const item = page.locator('.comment').filter({ hasText: `Napiš mi na Insta ${tag}` });
  await item.getByRole('button', { name: `Delete as moderator: comment by Komentující ${tag}` }).click();
  let dialog = page.getByRole('dialog', { name: 'Delete this comment?' });
  await dialog.getByLabel('Reason (optional)').fill('Žádné kontakty mimo Gigvantu.');
  await dialog.getByRole('button', { name: 'Delete' }).click();
  await expect(page.getByText('Comment deleted. Whoever wrote it was told.')).toBeVisible();
  await expect(item).toHaveCount(0);
  expect(await notes(commenter, 'moderation')).toEqual([{ title: 'Comment removed by a moderator', link_id: post.id,
    body: `A Gigvanta moderator removed your comment "Napiš mi na Insta ${tag}". Reason: Žádné kontakty mimo Gigvantu.` }]);

  await page.getByRole('button', { name: 'More actions' }).click();
  await page.getByRole('button', { name: `Delete as moderator: post by Autorka ${tag}` }).click();
  dialog = page.getByRole('dialog', { name: 'Delete this post?' });
  await dialog.getByRole('button', { name: 'Delete' }).click();
  await expect(page.getByText('Post deleted. Whoever wrote it was told.')).toBeVisible();
  await expect(page).toHaveURL(/#\/community$/);
  const [row] = await serviceRest('GET', `posts?id=eq.${post.id}&select=deleted,body`);
  expect(row).toEqual({ deleted: true, body: '[deleted]' });
  expect(await notes(author, 'moderation')).toEqual([{ title: 'Post removed by a moderator', link_id: null,
    body: `A Gigvanta moderator removed your post "Prodám učebnice ${tag}".` }]);
});

test('Admin: find a person, limit their messaging, make them a moderator', async ({ page, tag }) => {
  const person = await signUpApi({ role: 'employer', age: 40, name: `Hledaný Zaměstnavatel${tag}` });
  const me = await admin(tag);
  await signInPage(page, me);
  await page.goto('/#/moderation/admin');
  await expect(page.getByRole('navigation', { name: 'Moderation sections' }).getByRole('link', { name: 'Admin', exact: true }))
    .toHaveAttribute('aria-current', 'page');
  const search = page.getByRole('search', { name: 'Find a person' });
  await search.getByLabel('Name or account ID').fill('x');
  await search.getByRole('button', { name: 'Search' }).click();
  await expect(search.getByText('Type at least 2 characters of the name, or the account ID.')).toBeVisible();
  await expect(search.getByLabel('Name or account ID')).toBeFocused();
  // Accents and case don't matter.
  await search.getByLabel('Name or account ID').fill(`hledany zamestnavatel${tag}`);
  await search.getByLabel('Name or account ID').press('Enter');
  await expect(page.getByRole('status').filter({ hasText: 'Found: 1' })).toBeVisible();
  const card = page.getByRole('article', { name: `Hledaný Zaměstnavatel${tag}` });
  await expect(card).toContainText('Employer');
  await expect(card).not.toContainText(person.email);

  await card.getByRole('button', { name: `Limit messaging: Hledaný Zaměstnavatel${tag}` }).click();
  const limit = page.getByRole('dialog', { name: `Limit messaging: Hledaný Zaměstnavatel${tag}?` });
  await limit.getByLabel('Reason (optional)').fill('Chtěl fotky.');
  await limit.getByRole('button', { name: 'Limit messaging' }).click();
  await expect(card).toContainText("Can't message under-18s now");
  await expect(card.getByRole('button', { name: `Lift the limit: Hledaný Zaměstnavatel${tag}` })).toBeFocused();
  expect(await notes(person, 'account_restricted')).toEqual([{ title: 'Messaging limited', link_id: null,
    body: "A Gigvanta moderator limited your account, so you can't message anyone under 18 for now. Reason: Chtěl fotky." }]);

  // Lifting it again: the dialog says the reports are closed, as with Restore.
  await card.getByRole('button', { name: `Lift the limit: Hledaný Zaměstnavatel${tag}` }).click();
  const lift = page.getByRole('dialog', { name: `Lift the limit: Hledaný Zaměstnavatel${tag}?` });
  await expect(lift).toContainText('This account can message people under 18 again. The reports about it are closed, '
    + 'as with Restore under Reports, and the people who reported it are told.');
  await lift.getByLabel('Reason (optional)').fill('Vysvětleno.');
  await lift.getByRole('button', { name: 'Lift the limit' }).click();
  await expect(card).not.toContainText("Can't message under-18s now");
  await expect(card.getByRole('button', { name: `Limit messaging: Hledaný Zaměstnavatel${tag}` })).toBeFocused();

  await card.getByRole('button', { name: `Make moderator: Hledaný Zaměstnavatel${tag}` }).click();
  await page.getByRole('dialog', { name: `Make moderator: Hledaný Zaměstnavatel${tag}?` })
    .getByRole('button', { name: 'Make moderator' }).click();
  await expect(page.getByText(`Added to moderators: Hledaný Zaměstnavatel${tag}.`)).toBeVisible();
  const mods = page.getByRole('region', { name: 'Moderators and admins' });
  const entry = mods.getByRole('article', { name: `Hledaný Zaměstnavatel${tag}` });
  await expect(entry).toContainText('Moderator');
  await expect(mods.getByRole('article', { name: `Admin ${tag}` })).toContainText('This is you.');
  expect(await restAs(person, 'POST', 'rpc/am_i_moderator', {})).toBe(true);

  await entry.getByRole('button', { name: `Remove from moderators: Hledaný Zaměstnavatel${tag}` }).click();
  await page.getByRole('dialog', { name: `Remove from moderators: Hledaný Zaměstnavatel${tag}?` })
    .getByRole('button', { name: 'Remove from moderators' }).click();
  await expect(entry).toHaveCount(0);
  await expect(mods.getByRole('heading', { name: 'Moderators and admins' })).toBeFocused();
  expect(await restAs(person, 'POST', 'rpc/am_i_moderator', {})).toBe(false);

  // The log says it all in words.
  await page.goto('/#/moderation/log');
  const rows = page.locator('.mod-log li').filter({ hasText: `Hledaný Zaměstnavatel${tag}` });
  await expect(rows.filter({ hasText: 'Messaging limited' })).toContainText('Note: Chtěl fotky.');
  await expect(rows.filter({ hasText: 'Messaging limit lifted' })).toContainText('Note: Vysvětleno.');
  for (const what of ['Messaging limited', 'Messaging limit lifted', 'Added to moderators', 'Removed from moderators']) {
    await expect(rows.filter({ hasText: what })).toContainText(`Admin ${tag}`);
    // The name as the log kept it, right after what was done.
    await expect(rows.filter({ hasText: what }).locator('p').first()).toHaveText(`${what} · Hledaný Zaměstnavatel${tag}`);
  }
});

test('lifting a limit set by reports closes them, as Restore does', async ({ page, tag }) => {
  const person = await signUpApi({ role: 'employer', age: 40, name: `Nahlášený ${tag}` });
  await reportThriceApi('user', person.id);
  const me = await admin(tag);
  const queued = async () => (await restAs(me, 'POST', 'rpc/mod_report_queue', {})).filter((q) => q.target_id === person.id);
  expect(await queued()).toHaveLength(1);
  await signInPage(page, me);
  await page.goto('/#/moderation/admin');
  const search = page.getByRole('search', { name: 'Find a person' });
  await search.getByLabel('Name or account ID').fill(`Nahlášený ${tag}`);
  await search.getByLabel('Name or account ID').press('Enter');
  const card = page.getByRole('article', { name: `Nahlášený ${tag}` });
  await expect(card).toContainText("Can't message under-18s now");
  await card.getByRole('button', { name: `Lift the limit: Nahlášený ${tag}` }).click();
  await page.getByRole('dialog', { name: `Lift the limit: Nahlášený ${tag}?` }).getByRole('button', { name: 'Lift the limit' }).click();
  await expect(card).not.toContainText("Can't message under-18s now");
  // Nothing left under Reports, and a fourth report doesn't limit the account again.
  expect(await queued()).toEqual([]);
  await page.goto('/#/moderation/reports');
  await expect(page.getByRole('heading', { name: 'Open reports' })).toBeVisible();
  await expect(page.locator('main')).not.toContainText(`Nahlášený ${tag}`);
  const fourth = await signUpApi({ role: 'worker', age: 20, name: 'Reporter 4' });
  await restAs(fourth, 'POST', 'reports', { target_kind: 'user', target_id: person.id, reason: 'Something else' });
  expect((await restAs(me, 'POST', 'rpc/admin_find_users', { p_query: person.id }))[0].restricted).toBe(false);
  // The log has the restore, as a moderator's, and the lift.
  await page.goto('/#/moderation/log');
  const rows = page.locator('.mod-log li').filter({ hasText: `Nahlášený ${tag}` });
  await expect(rows.filter({ hasText: 'Reports: restored' })).toContainText('Account');
  await expect(rows.filter({ hasText: 'Messaging limit lifted' })).toContainText(`Admin ${tag}`);
});

test('the log names what an admin\'s edit changed', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Úklid ${tag}` });
  const me = await admin(tag);
  await restAs(me, 'POST', 'rpc/admin_update_job', { p_job: job.id, p_patch: { title: `Úklid kanceláře ${tag}`, payment: 180 },
                                                      p_reason: `Upřesněno ${tag}` });
  await signInPage(page, me);
  await page.goto('/#/moderation/log');
  const row = page.locator('.mod-log li').filter({ hasText: `Upřesněno ${tag}` });
  await expect(row).toContainText('Job edited');
  await expect(row).toContainText('Changed: title, pay');
  // Which job: its title as the edit saved it.
  await expect(row.locator('p').first()).toHaveText(`Job edited · “Úklid kanceláře ${tag}”`);
});

test('the log names each deleted item as it was, as plain text', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Sklad <b>${tag}</b>` });
  const author = await signUpApi({ role: 'worker', age: 20, name: `Autor ${tag}` });
  const post = await postApi(author, `<img src=x alt="pic"> Prodám učebnice ${tag}`);
  const comment = await commentApi(author, post, `Napište mi ${tag}`);
  const me = await admin(tag);
  await restAs(me, 'POST', 'rpc/admin_delete_job', { p_job: job.id, p_reason: `Smazáno ${tag}` });
  await restAs(me, 'POST', 'rpc/admin_delete_comment', { p_comment: comment.id, p_reason: `Komentář ${tag}` });
  await restAs(me, 'POST', 'rpc/admin_delete_post', { p_post: post.id, p_reason: `Příspěvek ${tag}` });
  for (const locale of ['en-US', 'cs-CZ']) {
    const context = await page.context().browser().newContext({ locale });
    await stubThirdParties(context);
    const tab = await context.newPage();
    await signInPage(tab, me);
    await tab.goto('/#/moderation/log');
    const head = (note) => tab.locator('.mod-log li').filter({ hasText: note }).locator('p').first();
    const [open, close] = locale === 'en-US' ? ['“', '”'] : ['„', '“'];
    const [jobDeleted, postDeleted, commentDeleted] = locale === 'en-US'
      ? ['Job deleted', 'Post deleted', 'Comment deleted'] : ['Nabídka smazána', 'Příspěvek smazán', 'Komentář smazán'];
    await expect(head(`Smazáno ${tag}`)).toHaveText(`${jobDeleted} · ${open}Sklad <b>${tag}</b>${close}`);
    await expect(head(`Příspěvek ${tag}`)).toHaveText(`${postDeleted} · ${open}<img src=x alt="pic"> Prodám učebnice ${tag}${close}`);
    await expect(head(`Komentář ${tag}`)).toHaveText(`${commentDeleted} · ${open}Napište mi ${tag}${close}`);
    // Shown as text, never as markup.
    await expect(tab.locator('.mod-log img, .mod-log b')).toHaveCount(0);
    await context.close();
  }
});

test('moderators and everyone else get no admin tools', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const job = await newJobApi(employer, { title: `Bez nástrojů ${tag}` });
  const post = await postApi(employer, `Příspěvek ${tag}`);
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` }));
  for (const user of [mod, await signUpApi({ role: 'worker', age: 20 })]) {
    await signInPage(page, user);
    await page.goto(`/#/job/${job.id}`);
    await expect(page.getByRole('heading', { level: 1 })).toHaveText(`Bez nástrojů ${tag}`);
    await expect(page.getByRole('region', { name: 'Moderation' })).toHaveCount(0);
    await page.goto(`/#/moderate-job/${job.id}`);
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('Page not found');
    await page.goto(`/#/community/${post.id}`);
    await page.getByRole('button', { name: 'More actions' }).click();
    await expect(page.getByRole('button', { name: /Delete as moderator/ })).toHaveCount(0);
  }
  await signInPage(page, mod);
  await page.goto('/#/moderation');
  await expect(page.getByRole('link', { name: 'Reports' })).toBeVisible();
  await expect(page.getByRole('navigation', { name: 'Moderation sections' }).getByRole('link', { name: 'Admin' })).toHaveCount(0);
  await page.goto('/#/moderation/admin');
  await expect(page.getByText("This part is for Gigvanta's admins.")).toBeVisible();
  // An admin's own job is edited in My jobs, not here.
  const boss = await makeAdmin(await signUpApi({ role: 'employer', age: 40, name: `Šéf ${tag}` }));
  const own = await newJobApi(boss, { title: `Moje ${tag}` });
  await signInPage(page, boss);
  await page.goto(`/#/job/${own.id}`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(`Moje ${tag}`);
  await expect(page.getByRole('region', { name: 'Moderation' })).toHaveCount(0);
  await page.goto(`/#/moderate-job/${own.id}`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('This is your own job');
});

test.describe('in Czech', () => {
  test.use({ locale: 'cs-CZ' });

  test('the tools and the notices read in Czech', async ({ page, tag }) => {
    const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
    const job = await newJobApi(employer, { title: `Hlídání ${tag}` });
    await signInPage(page, await admin(tag));
    await page.goto(`/#/job/${job.id}`);
    const tools = page.getByRole('region', { name: 'Moderace' });
    await expect(tools.getByRole('link', { name: 'Upravit v rámci moderace' })).toBeVisible();
    await expect(tools.getByRole('button', { name: 'Smazat nabídku' })).toBeVisible();
    await tools.getByRole('link', { name: 'Upravit v rámci moderace' }).click();
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('Úprava nabídky v rámci moderace');
    await page.getByLabel('Uzavřená').check();
    await page.getByLabel('Důvod pro zaměstnavatele (nepovinné)').fill('Obsazeno jinde.');
    await page.getByRole('button', { name: 'Uložit změny' }).click();
    await expect(page.getByText('Uloženo a zaměstnavateli odešlo oznámení.')).toBeVisible();
    // Closed: no longer on Find work, so back there.
    await expect(page).toHaveURL(/#\/jobs$/);

    await signInPage(page, employer);
    await page.goto('/#/notifications');
    await expect(page.locator('.notif').filter({ hasText: 'Nabídku upravila moderace' }))
      .toContainText(`Moderace Gigvanty upravila vaši nabídku „Hlídání ${tag}“. Důvod: Obsazeno jinde.`);
  });
});

test('the admin screens are accessible and fit a phone, light and dark', async ({ browser, tag }) => {
  // Three pages checked with axe in four contexts: more than the default 30 s when two workers share the stack.
  test.setTimeout(120000);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${'Dlouhatánská'.repeat(4)} ${tag}` });
  const job = await newJobApi(employer, { title: `Velmi dlouhý název nabídky pro kontrolu šířky ${tag}` });
  const me = await admin(tag, 'Přemysloslavová ');
  await signUpApi({ role: 'worker', age: 30, name: `Žluťoučká${'Přemysloslavová'.repeat(3)} ${tag}` });
  for (const theme of ['light', 'dark']) {
    for (const locale of ['en-US', 'cs-CZ']) {
      const context = await browser.newContext({ bypassCSP: true, viewport: { width: 390, height: 844 }, locale });
      await stubThirdParties(context);
      await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
      const page = await context.newPage();
      await signInPage(page, me);
      for (const hash of [`#/job/${job.id}`, `#/moderate-job/${job.id}`, '#/moderation/admin']) {
        await page.goto(`/${hash}`);
        await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
        if (hash === '#/moderation/admin') {
          await page.locator('.mod-search input').fill(`Žluťoučká`);
          await page.locator('.mod-search input').press('Enter');
          await expect(page.locator('.mod-people article').first()).toBeVisible();
        }
        expect(await noOverflow(page), `${theme} ${locale} ${hash}`).toBeLessThanOrEqual(0);
        const problems = (await axeCheck(page)).map((v) => `${theme} ${locale} ${hash}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
        expect(problems).toEqual([]);
      }
      await context.close();
    }
  }
});
