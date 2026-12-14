// Admins: Edit as moderator and Delete job on someone else's job, deleting
// posts and comments on Community, Moderation → Admin (finding a person,
// limiting their messaging, naming moderators) and Moderation → Users
// (suspending an account and lifting it), with the log in words, in both
// languages, at phone width and with a keyboard.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, postApi, commentApi, makeModerator,
  makeAdmin, restAs, serviceRest, stubThirdParties, axeCheck, reportThriceApi, dbScalar, useSuspensionContact,
  suspendApi, pragueDate } from './fixtures.mjs';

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
  // Four pages and a dialog checked with axe in four contexts: more than the default 30 s when two workers share the stack.
  test.setTimeout(240000);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${'Dlouhatánská'.repeat(4)} ${tag}` });
  const job = await newJobApi(employer, { title: `Velmi dlouhý název nabídky pro kontrolu šířky ${tag}` });
  const me = await admin(tag, 'Přemysloslavová ');
  await signUpApi({ role: 'worker', age: 30, name: `Žluťoučká${'Přemysloslavová'.repeat(3)} ${tag}` });
  // Users: one account suspended (with an earlier suspension in its history), one not.
  const suspended = await signUpApi({ role: 'employer', age: null, name: `Pozastavená ${'Dlouhatánská'.repeat(3)} ${tag}` });
  await newJobApi(suspended, { title: `Skrytá ${tag}` });
  await suspendApi(me, suspended, 'První pozastavení');
  await restAs(me, 'POST', 'rpc/admin_lift_suspension', { p_user: suspended.id, p_reason: 'Vyřešeno' });
  await suspendApi(me, suspended, `Podvodné nabídky ${'a'.repeat(150)}`, new Date(Date.now() + 9 * 864e5).toISOString());
  const free = await signUpApi({ role: 'worker', age: 30, name: `Nepozastavený ${tag}` });
  for (const theme of ['light', 'dark']) {
    for (const locale of ['en-US', 'cs-CZ']) {
      const context = await browser.newContext({ bypassCSP: true, viewport: { width: 390, height: 844 }, locale });
      await stubThirdParties(context);
      await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
      const page = await context.newPage();
      await signInPage(page, me);
      for (const hash of [`#/job/${job.id}`, `#/moderate-job/${job.id}`, '#/moderation/admin',
        `#/moderation/users?user=${suspended.id}`, `#/moderation/users?user=${free.id}`]) {
        await page.goto(`/${hash}`);
        await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
        if (hash === '#/moderation/admin') {
          await page.locator('.mod-search input').fill(`Žluťoučká`);
          await page.locator('.mod-search input').press('Enter');
          await expect(page.locator('.mod-people article').first()).toBeVisible();
        }
        if (hash.includes(free.id)) {
          // The suspend dialog, with its reason and end date.
          await page.locator('.mod-status-card .btn-danger').click();
          await expect(page.getByRole('dialog')).toBeVisible();
        } else if (hash.includes('users')) {
          await expect(page.locator('.mod-status-card')).toBeVisible();
        }
        expect(await noOverflow(page), `${theme} ${locale} ${hash}`).toBeLessThanOrEqual(0);
        const problems = (await axeCheck(page)).map((v) => `${theme} ${locale} ${hash}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
        expect(problems).toEqual([]);
        if (hash.includes(free.id)) await page.keyboard.press('Escape');
      }
      await context.close();
    }
  }
});

test('Users: an admin suspends an account with a reason and an end date, and lifts it; nothing is deleted', async ({ page, browser, tag }) => {
  test.setTimeout(90000);
  const contact = useSuspensionContact();
  const name = `Podezřelá firma ${tag}`;
  const employer = await signUpApi({ role: 'employer', age: null, name });
  const job = await newJobApi(employer, { title: `Záloha předem ${tag}` });
  const post = await postApi(employer, `Pište na WhatsApp ${tag}`);
  const reporter = await signUpApi({ role: 'worker', age: 20 });
  await restAs(reporter, 'POST', 'reports', { target_kind: 'user', target_id: employer.id,
    reason: `Something else: Píše mimo Gigvantu ${tag}` });

  // The employer is signed in somewhere else all along.
  const theirs = await browser.newContext({ locale: 'en-US', viewport: { width: 360, height: 740 } });
  await stubThirdParties(theirs);
  const them = await theirs.newPage();
  await signInPage(them, employer);

  // From the report, the admin opens the account's status on the Users tab.
  await signInPage(page, await admin(tag));
  await page.goto('/#/moderation/reports');
  await page.locator('.mod-card').filter({ hasText: `Píše mimo Gigvantu ${tag}` })
    .getByRole('link', { name: 'Suspension of this account' }).click();
  await expect(page).toHaveURL(new RegExp(`#/moderation/users\\?user=${employer.id}$`));
  await expect(page.getByRole('link', { name: 'Users' })).toHaveAttribute('aria-current', 'page');
  const status = page.getByRole('region', { name: `Suspension: ${name}` });
  await expect(status).toContainText("This account isn't suspended.");
  await expect(status).toContainText('None.');

  // Find it by name too.
  await page.getByRole('searchbox', { name: 'Name or account ID' }).fill(name);
  await page.getByRole('searchbox', { name: 'Name or account ID' }).press('Enter');
  await page.getByRole('button', { name: `Show status: ${name}` }).click();
  await expect(status.getByRole('heading', { level: 2 })).toBeFocused();

  // A reason is needed; the end date is a day in the future.
  await status.getByRole('button', { name: `Suspend account: ${name}` }).click();
  const dialog = page.getByRole('dialog', { name: `Suspend account: ${name}?` });
  await expect(dialog).toContainText('nothing is deleted');
  // The contact address is set, so there is nothing to warn about.
  await expect(dialog).not.toContainText('No contact address is set');
  await dialog.getByRole('button', { name: 'Suspend account' }).click();
  await expect(dialog.getByRole('alert')).toHaveText('Say why the account is suspended.');
  await expect(dialog.getByLabel('Reason')).toBeFocused();
  await dialog.getByLabel('Reason').fill(`Chce zálohu předem ${tag}`);
  const end = pragueDate(10);
  await dialog.getByLabel('Ends on (optional)').fill(end);
  await dialog.getByRole('button', { name: 'Suspend account' }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.locator('.toast', { hasText: `Suspended: ${name}. Hidden: 1 job, 1 post, 0 comments.` })).toBeVisible();
  await expect(status).toContainText(`Chce zálohu předem ${tag}`);
  await expect(status).toContainText('1 job, 1 post, 0 comments');
  await expect(status.getByRole('heading', { level: 2 })).toBeFocused();
  await expect(page.getByRole('region', { name: 'Suspended now' })).toContainText(name);

  // On the server: until the start of that day in Prague, banned at sign-in, nothing deleted, only hidden.
  const until = dbScalar(`select to_char(until at time zone 'Europe/Prague', 'YYYY-MM-DD HH24:MI') from private.suspensions `
    + `where user_id = '${employer.id}' and lifted_at is null`);
  expect(until).toBe(`${end} 00:00`);
  expect(dbScalar(`select banned_until is not null from auth.users where id = '${employer.id}'`)).toBe('t');
  expect(await serviceRest('GET', `jobs?id=eq.${job.id}&select=hidden,status`)).toEqual([{ hidden: true, status: 'open' }]);
  expect(await serviceRest('GET', `posts?id=eq.${post.id}&select=hidden,deleted`)).toEqual([{ hidden: true, deleted: false }]);

  // The suspended account's next action says so, with the address to write to.
  await them.goto('/#/community');
  await them.getByRole('textbox', { name: 'Write a post' }).fill(`Zase tady ${tag}`);
  await them.getByRole('button', { name: 'Post', exact: true }).click();
  await expect(them.getByText(`Your account is suspended, so you can't post, message, apply or change your profile. To ask about it, write to ${contact}.`))
    .toBeVisible();
  expect(await serviceRest('GET', `posts?author_id=eq.${employer.id}&select=id`)).toEqual([{ id: post.id }]);

  // Lifting it: an optional reason for the log; what it hid comes back.
  await status.getByRole('button', { name: `Lift suspension: ${name}` }).click();
  const liftDialog = page.getByRole('dialog', { name: `Lift suspension: ${name}?` });
  await liftDialog.getByLabel('Reason (optional)').fill('Vysvětleno');
  await liftDialog.getByRole('button', { name: 'Lift suspension' }).click();
  await expect(page.locator('.toast', { hasText: `Suspension lifted: ${name}. Shown again: 1 job, 1 post, 0 comments.` })).toBeVisible();
  await expect(status).toContainText("This account isn't suspended.");
  await expect(status.locator('.mod-log li')).toHaveCount(1);
  await expect(status.locator('.mod-log li')).toContainText('Reason for lifting: Vysvětleno');
  await expect(page.getByRole('region', { name: 'Suspended now' })).not.toContainText(name);
  expect(await serviceRest('GET', `jobs?id=eq.${job.id}&select=hidden`)).toEqual([{ hidden: false }]);
  expect(await serviceRest('GET', `posts?id=eq.${post.id}&select=hidden`)).toEqual([{ hidden: false }]);
  expect(dbScalar(`select banned_until is null from auth.users where id = '${employer.id}'`)).toBe('t');

  // The log says what was done.
  await page.goto('/#/moderation/log');
  await expect(page.locator('.mod-log li').filter({ hasText: `Chce zálohu předem ${tag}` }).locator('p').first())
    .toHaveText(`Account suspended · ${name}`);
  await expect(page.locator('.mod-log li').filter({ hasText: 'Vysvětleno' }).locator('p').first())
    .toHaveText(`Suspension lifted · ${name}`);
  await theirs.close();
});

test('Users: admins can\'t be suspended, nor your own account; moderators get no Users tab', async ({ page, tag }) => {
  const me = await admin(tag);
  const other = await admin(tag, 'Druhý ');
  await signInPage(page, me);
  await page.goto(`/#/moderation/users?user=${other.id}`);
  const status = page.locator('.mod-status-card');
  await expect(status).toContainText("Admins can't be suspended.");
  await expect(status.getByRole('button', { name: /^Suspend account/ })).toHaveCount(0);
  await page.goto(`/#/moderation/users?user=${me.id}`);
  await expect(page.locator('.mod-status-card')).toContainText('This is your own account.');
  await expect(page.locator('.mod-status-card').getByRole('button', { name: /^Suspend account/ })).toHaveCount(0);

  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Moderátor ${tag}` }));
  await signInPage(page, mod);
  await page.goto('/#/moderation');
  await expect(page.getByRole('link', { name: 'Reports' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Users' })).toHaveCount(0);
  await page.goto(`/#/moderation/users?user=${other.id}`);
  await expect(page.getByText("This part is for Gigvanta's admins.")).toBeVisible();
});

test('Users: the suspend dialog warns while no contact address is set', async ({ page, tag }) => {
  // The address is one setting for the whole stack, so this page is told there is none
  // (rpc/suspension_contact answers null, as on a fresh project) instead of clearing it.
  await page.route('**/rest/v1/rpc/suspension_contact', (route) => route.fulfill({
    status: 200, contentType: 'application/json', body: 'null' }));
  const name = `Bez kontaktu ${tag}`;
  const user = await signUpApi({ role: 'worker', age: 30, name });
  await signInPage(page, await admin(tag));
  await page.goto(`/#/moderation/users?user=${user.id}`);
  await page.getByRole('button', { name: `Suspend account: ${name}` }).click();
  const dialog = page.getByRole('dialog', { name: `Suspend account: ${name}?` });
  await expect(dialog.locator('.note-warning')).toHaveText(
    'No contact address is set for suspended accounts, so they are told to write through the private Help and support '
    + 'page (gigvanta.eu/#/support), which admins read under Support. You can still set an address (supabase/README.md, item 44).');
  await page.keyboard.press('Escape');
  await expect(dialog).toHaveCount(0);
  expect(dbScalar(`select private.is_suspended('${user.id}')`)).toBe('f');
});
