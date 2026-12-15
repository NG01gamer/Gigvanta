// When the work is: posting and editing a job's schedule, the under-18 rules in
// the form, the When line, the "Under 18?" box and Find work's When filters.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, serviceRest, dbScalar, axeCheck, GOOD_DESCRIPTION }
  from './fixtures.mjs';

const TEXT = {
  en: {
    title: 'Title', description: 'Description', category: 'Category', pet: 'Pet sitting', location: 'Location',
    pay: 'Pay per hour (Kč)', weekly: 'Every week', once: 'One day', sat: 'Sat', starts: 'Starts', ends: 'Ends',
    date: 'Date', schedule: 'Schedule details', minAge: 'Minimum age', publish: 'Publish job', save: 'Save changes',
    every: 'Every Saturday, 9:00–13:00',
  },
  cs: {
    title: 'Název', description: 'Popis', category: 'Kategorie', pet: 'Hlídání zvířat', location: 'Místo',
    pay: 'Odměna za hodinu (Kč)', weekly: 'Každý týden', once: 'Jeden den', sat: 'so', starts: 'Začátek', ends: 'Konec',
    date: 'Datum', schedule: 'Rozvrh', minAge: 'Minimální věk', publish: 'Zveřejnit nabídku', save: 'Uložit změny',
    every: 'Každou sobotu, 9:00–13:00',
  },
};

const pragueDate = (d = new Date()) => new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Prague', year: 'numeric', month: '2-digit', day: '2-digit' }).format(d);
const inDays = (n) => pragueDate(new Date(Date.now() + n * 864e5));

async function employerOn(page, lang, tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  await page.goto('/');
  await page.evaluate((l) => localStorage.setItem('gv.lang', l), lang);
  await signInPage(page, employer);
  return employer;
}

async function fillBasics(page, w, title) {
  await page.getByLabel(w.title, { exact: true }).fill(title);
  await page.getByLabel(w.description).fill(`Venčení psa v Letenských sadech, vždy dopoledne. ${GOOD_DESCRIPTION}`);
  await page.getByLabel(w.category).selectOption({ label: w.pet });
  await page.getByLabel(w.location).selectOption({ label: 'Praha 7' });
  await page.getByLabel(w.pay).fill('180');
}

const jobsOf = (employer) => serviceRest('GET', `jobs?select=*&employer_id=eq.${employer.id}`);

for (const lang of ['en', 'cs']) {
  test(`post every Saturday 9 to 13 and the job page shows it (${lang})`, async ({ page, tag }) => {
    const w = TEXT[lang];
    const employer = await employerOn(page, lang, tag);
    await page.goto('/#/post-job');
    await fillBasics(page, w, `Pes ${tag}`);
    await page.getByRole('radio', { name: w.weekly }).check();
    await page.getByRole('button', { name: w.sat, exact: true }).click();
    await expect(page.getByRole('button', { name: w.sat, exact: true })).toHaveAttribute('aria-pressed', 'true');
    await page.getByLabel(w.starts, { exact: true }).fill('09:00');
    await page.getByLabel(w.ends, { exact: true }).fill('13:00');
    await expect(page.getByLabel(w.schedule)).toHaveValue(w.every);
    await page.getByRole('button', { name: w.publish }).click();
    await expect(page).not.toHaveURL(/#\/post-job$/);
    const [job] = await jobsOf(employer);
    expect(job).toMatchObject({ schedule_kind: 'weekly', weekdays: [6], start_date: null, end_date: null,
                                start_time: '09:00:00', end_time: '13:00:00', duration: w.every,
                                duration_kind: 'ongoing', status: 'open' });
    await page.goto(`/#/job/${job.id}`);
    await expect(page.getByRole('main')).toContainText(w.every);
  });
}

test('a new job needs to say when the work is', async ({ page, tag }) => {
  await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  await fillBasics(page, TEXT.en, `Pes ${tag}`);
  await page.getByLabel('Schedule details').fill('Po domluvě');
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page.getByText('Choose the dates and times, or choose Flexible.')).toBeVisible();
  await expect(page).toHaveURL(/#\/post-job$/);
});

test('a 15+ job from 18:00 to 23:00 is blocked until it is 18+', async ({ page, tag }) => {
  const employer = await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  await fillBasics(page, TEXT.en, `Bar ${tag}`);
  await page.getByRole('radio', { name: 'One day' }).check();
  await page.getByLabel('Date', { exact: true }).fill(inDays(3));
  await page.getByLabel('Starts', { exact: true }).fill('18:00');
  await page.getByLabel('Ends', { exact: true }).fill('23:00');
  const rule = 'Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.';
  await expect(page.getByText(rule)).toBeVisible();
  const posts = [];
  page.on('request', (r) => { if (r.method() === 'POST' && r.url().includes('/rest/v1/jobs')) posts.push(r); });
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page).toHaveURL(/#\/post-job$/);
  expect(posts).toHaveLength(0);
  await page.getByRole('button', { name: 'Make it 18+' }).click();
  await expect(page.getByLabel('Minimum age')).toHaveValue('18');
  await expect(page.getByText(rule)).toHaveCount(0);
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page).not.toHaveURL(/#\/post-job$/);
  const [job] = await jobsOf(employer);
  expect(job).toMatchObject({ min_age: 18, schedule_kind: 'once', start_time: '18:00:00', end_time: '23:00:00' });
});

test('a 15+ flexible job whose description asks for 22:00-06:00 is blocked until it is 18+', async ({ page, tag }) => {
  const employer = await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  await fillBasics(page, TEXT.en, `Sklad ${tag}`);
  await page.getByLabel('Description').fill(`Rovnání zboží ve skladu, každý den od 22:00 do 6:00. ${GOOD_DESCRIPTION}`);
  await page.getByRole('radio', { name: 'Flexible, no set times' }).check();
  await page.getByLabel('How long is the job?').selectOption({ label: 'Ongoing' });
  await page.getByLabel('Schedule details').fill('Po domluvě');
  const rule = 'Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.';
  await expect(page.getByText(rule)).toBeVisible();
  const posts = [];
  page.on('request', (r) => { if (r.method() === 'POST' && r.url().includes('/rest/v1/jobs')) posts.push(r); });
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page).toHaveURL(/#\/post-job$/);
  expect(posts).toHaveLength(0);
  // Ordinary afternoon words don't trip it.
  await page.getByLabel('Description').fill(`Rovnání zboží ve skladu, odpoledne 14:00-18:00. ${GOOD_DESCRIPTION}`);
  await expect(page.getByText(rule)).toHaveCount(0);
  await page.getByLabel('Description').fill(`Rovnání zboží ve skladu, směna 22-6. ${GOOD_DESCRIPTION}`);
  await expect(page.getByText(rule)).toBeVisible();
  await page.getByRole('button', { name: 'Make it 18+' }).click();
  await expect(page.getByText(rule)).toHaveCount(0);
  await page.getByRole('button', { name: 'Publish job' }).click();
  await expect(page).not.toHaveURL(/#\/post-job$/);
  const [job] = await jobsOf(employer);
  expect(job).toMatchObject({ min_age: 18, schedule_kind: 'flexible' });
});

test('an under-18 job ending after 20:00 shows the note young applicants see', async ({ page, tag }) => {
  await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  await page.getByRole('radio', { name: 'One day' }).check();
  await page.getByLabel('Date', { exact: true }).fill(inDays(3));
  await page.getByLabel('Starts', { exact: true }).fill('16:00');
  await page.getByLabel('Ends', { exact: true }).fill('21:00');
  await expect(page.getByText('Applicants under 18 will see this note:')).toBeVisible();
  await expect(page.getByText('Ends after 20:00.', { exact: false })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Make it 18+' })).toHaveCount(0);
});

test('Make it 18+ on a job with an applicant warns first', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Večer ${tag}`, schedule_kind: 'once', start_date: inDays(4) });
  const worker = await signUpApi({ role: 'worker', age: 16 });
  await applyApi(worker, job);
  await signInPage(page, employer);
  await page.goto(`/#/post-job/${job.id}`);
  await page.getByLabel('Starts', { exact: true }).fill('18:00');
  await page.getByLabel('Ends', { exact: true }).fill('23:00');
  await page.getByRole('button', { name: 'Make it 18+' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Applicants under 18 will have their applications closed, and any place you gave them will be cancelled.');
  await dialog.getByRole('button', { name: 'Make it 18+' }).click();
  await expect(page.getByLabel('Minimum age')).toHaveValue('18');
});

test('editing only the title of a weekly job whose from-date has passed saves', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, schedule_kind: 'weekly', weekdays: [6],
                                          start_date: inDays(1), start_time: '09:00', end_time: '13:00',
                                          duration: 'Every Saturday, 9:00–13:00 · from 1 Jan' });
  dbScalar(`set session_replication_role = replica; update public.jobs set start_date = '${inDays(-20)}' where id = '${job.id}'`);
  await signInPage(page, employer);
  await page.goto(`/#/post-job/${job.id}`);
  await expect(page.getByRole('radio', { name: 'Every week' })).toBeChecked();
  await expect(page.getByLabel('From (optional)')).toHaveValue(inDays(-20));
  await page.getByLabel('Title', { exact: true }).fill(`Sobota nová ${tag}`);
  const patch = page.waitForRequest((r) => r.method() === 'PATCH' && r.url().includes('/rest/v1/jobs'));
  await page.getByRole('button', { name: 'Save changes' }).click();
  const body = (await patch).postDataJSON();
  expect(body.title).toBe(`Sobota nová ${tag}`);
  for (const k of ['schedule_kind', 'start_date', 'end_date', 'weekdays', 'start_time', 'end_time']) expect(body).not.toHaveProperty(k);
  await expect(page.getByText('Changes saved')).toBeVisible();
});

test('title-only edit of an old job saves', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  // As the 1.0-1.2 apps post it: no schedule columns at all.
  const [job] = await serviceRest('POST', 'jobs', { employer_id: employer.id, title: `Staré ${tag}`,
    description: GOOD_DESCRIPTION, category: 'Gardening', location: 'Praha 6', payment_type: 'fixed', payment: 900,
    duration: 'Sobota', duration_kind: 'day', remote: false, skills: '', status: 'open', min_age: 15 });
  expect(job.schedule_kind).toBeNull();
  await signInPage(page, employer);
  await page.goto(`/#/post-job/${job.id}`);
  for (const k of ['One day', 'From–to dates', 'Every week', 'Flexible, no set times']) {
    await expect(page.getByRole('radio', { name: k })).not.toBeChecked();
  }
  await page.getByLabel('Title', { exact: true }).fill(`Staré nové ${tag}`);
  const patch = page.waitForRequest((r) => r.method() === 'PATCH' && r.url().includes('/rest/v1/jobs'));
  const done = page.waitForResponse((r) => r.request().method() === 'PATCH' && r.url().includes('/rest/v1/jobs'));
  await page.getByRole('button', { name: 'Save changes' }).click();
  expect((await patch).postDataJSON()).toEqual({ title: `Staré nové ${tag}` });
  expect((await done).status()).toBe(200);
});

test.describe('far from Prague', () => {
  test.use({ timezoneId: 'Pacific/Kiritimati' });

  test('date fields start at Prague\'s today', async ({ page, tag }) => {
    // 23:30 yesterday in Prague: already the next day's midday at UTC+14.
    const day = inDays(-1);
    const offset = new Date(`${day}T12:00:00Z`).toLocaleString('en-US', { timeZone: 'Europe/Prague', timeZoneName: 'shortOffset' })
      .match(/GMT([+-]\d+)/)[1];
    const at = new Date(`${day}T23:30:00${offset.startsWith('-') ? '-' : '+'}${String(Math.abs(Number(offset))).padStart(2, '0')}:00`);
    await employerOn(page, 'en', tag);
    await page.clock.setFixedTime(at);
    await page.goto('/#/post-job');
    expect(await page.evaluate(() => new Date().getDate())).not.toBe(Number(day.slice(8)));
    await page.getByRole('radio', { name: 'From–to dates' }).check();
    await expect(page.getByLabel('First day')).toHaveAttribute('min', day);
    await expect(page.getByLabel('Last day')).toHaveAttribute('min', day);
  });
});

test('the home page answers why an older app could not save a job', async ({ page }) => {
  await page.goto('/');
  await page.getByText("The app says my job couldn't be published or saved. Why?").click();
  await expect(page.getByText('Versions 1.2 and older of the app can\'t show the reason.', { exact: false })).toBeVisible();
});

const SATURDAY = { schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' };

test('the Under 18 box shows for a 16-year-old, not for a 20-year-old', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, ...SATURDAY, duration: 'Every Saturday, 9:00–13:00' });
  const young = await signUpApi({ role: 'worker', age: 16 });
  await signInPage(page, young);
  await page.goto(`/#/job/${job.id}`);
  const box = page.getByRole('region', { name: 'Under 18?' });
  await expect(box).toBeVisible();
  await expect(box).toContainText('Outside the summer holidays.');
  await expect(box).toContainText('Under 18, the limits of 8 hours a day and 40 hours a week count all your jobs together.');
  await expect(box.getByRole('link', { name: 'Working at 15–17' })).toHaveAttribute('href', '#/guide');
  const adult = await signUpApi({ role: 'worker', age: 20 });
  await signInPage(page, adult);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Sobota ${tag}` })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Under 18?' })).toHaveCount(0);
});

test('the When line on the card and the job page, with the employer\'s own words under it', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, ...SATURDAY, duration: 'Every Saturday, 9:00–13:00' });
  const own = await newJobApi(employer, { title: `Vlastní ${tag}`, ...SATURDAY, duration: 'Sraz u brány v 8:45' });
  await page.goto(`/#/jobs?q=${tag}`);
  const card = page.getByRole('article', { name: `Sobota ${tag}` });
  await expect(card).toContainText('Every Saturday, 9:00–13:00');
  await page.goto(`/#/job/${job.id}`);
  const facts = page.getByRole('region', { name: 'Details' });
  await expect(facts).toContainText('When');
  await expect(facts).toContainText('Every Saturday, 9:00–13:00');
  await expect(facts).not.toContainText('Sraz');
  await page.goto(`/#/job/${own.id}`);
  await expect(facts).toContainText('Every Saturday, 9:00–13:00');
  await expect(facts).toContainText('Sraz u brány v 8:45');
});

const FIND = {
  en: { filters: 'Filters', weekend: 'Weekend', afterschool: 'After school', noTimes: 'Many jobs don\'t list times yet.',
        showAll: 'Show all jobs' },
  cs: { filters: 'Filtry', weekend: 'Víkend', afterschool: 'Po škole', noTimes: 'Řada nabídek zatím čas neuvádí.',
        showAll: 'Zobrazit všechny nabídky' },
};

for (const lang of ['en', 'cs']) {
  test(`Find work: every Saturday is found with Weekend, not with After school (${lang})`, async ({ page, tag }) => {
    const w = FIND[lang];
    const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
    await newJobApi(employer, { title: `Sobota ${tag}`, ...SATURDAY, duration: 'Every Saturday, 9:00–13:00' });
    await page.goto('/');
    await page.evaluate((l) => localStorage.setItem('gv.lang', l), lang);
    await page.reload();
    await page.goto(`/#/jobs?q=${tag}`);
    const card = page.getByRole('article', { name: `Sobota ${tag}` });
    await expect(card).toBeVisible();
    const filters = page.getByRole('button', { name: w.filters, exact: true });
    if ((await filters.getAttribute('aria-expanded')) === 'false') await filters.click();
    await page.getByRole('button', { name: w.weekend, exact: true }).click();
    await expect(page.getByRole('button', { name: w.weekend, exact: true })).toHaveAttribute('aria-pressed', 'true');
    await expect(page).toHaveURL(/when=weekend/);
    await expect(card).toBeVisible();
    await page.getByRole('button', { name: w.weekend, exact: true }).click();
    await page.getByRole('button', { name: w.afterschool, exact: true }).click();
    await expect(page).toHaveURL(/when=afterschool/);
    await expect(card).toHaveCount(0);
    await expect(page.getByText(w.noTimes)).toBeVisible();
    await page.getByRole('button', { name: w.showAll }).click();
    await expect(card).toBeVisible();
    await expect(page).not.toHaveURL(/when=/);
    await expect(page.getByRole('button', { name: w.afterschool, exact: true })).toHaveAttribute('aria-pressed', 'false');
  });
}

test('Find work: the longest schedule text fits a 360 px phone in Czech', async ({ page, tag }) => {
  const today = pragueDate();
  const year = Number(today.slice(0, 4)) + (today.slice(5) > '12-28' ? 1 : 0);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const long = '28. 12. – 3. 1., po, st, pá, 20:00–2:00 (do dalšího dne)';
  const job = await newJobApi(employer, { title: `Noční ${tag}`, schedule_kind: 'dates', start_date: `${year}-12-28`,
                                          end_date: `${year + 1}-01-03`, weekdays: [1, 3, 5], start_time: '20:00',
                                          end_time: '02:00', min_age: 18, duration: long });
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/');
  await page.evaluate(() => localStorage.setItem('gv.lang', 'cs'));
  await page.reload();
  await page.goto(`/#/jobs?q=${tag}`);
  const card = page.getByRole('article', { name: `Noční ${tag}` });
  await expect(card).toContainText('28. 12. – 3. 1., po, st, pá, 20:00–2:00 (do dalšího dne)');
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('region', { name: 'Podrobnosti' })).toContainText('20:00–2:00 (do dalšího dne)');
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(360);
});

test('Find work: axe finds nothing on the When chips, the empty state and the Under 18 box', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Sobota ${tag}`, ...SATURDAY, duration: 'Every Saturday, 9:00–13:00' });
  await page.goto(`/#/jobs?q=${tag}&when=weekend`);
  const filters = page.getByRole('button', { name: 'Filters', exact: true });
  if ((await filters.getAttribute('aria-expanded')) === 'false') await filters.click();
  await expect(page.getByRole('button', { name: 'Weekend', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('article', { name: `Sobota ${tag}` })).toBeVisible();
  expect(await axeCheck(page)).toEqual([]);
  await page.goto(`/#/jobs?q=${tag}&when=afterschool`);
  await expect(page.getByText('Many jobs don\'t list times yet.')).toBeVisible();
  expect(await axeCheck(page)).toEqual([]);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('region', { name: 'Under 18?' })).toBeVisible();
  expect(await axeCheck(page)).toEqual([]);
  await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  await page.getByRole('radio', { name: 'Every week' }).check();
  await page.getByRole('button', { name: 'Sat', exact: true }).click();
  await page.getByLabel('Starts', { exact: true }).fill('16:00');
  await page.getByLabel('Ends', { exact: true }).fill('21:00');
  await expect(page.getByText('Applicants under 18 will see this note:')).toBeVisible();
  expect(await axeCheck(page)).toEqual([]);
});

const EN_DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const EN_MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const enDate = (iso) => {
  const d = new Date(`${iso}T12:00:00Z`);
  return `${EN_DAYS[d.getUTCDay()]} ${d.getUTCDate()} ${EN_MONTHS[d.getUTCMonth()]}`;
};

test('Schedule details follow the schedule from every Saturday to one day', async ({ page, tag }) => {
  await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  const details = page.getByLabel('Schedule details');
  const own = page.getByText('You wrote your own schedule details. Check they still match.');
  await page.getByRole('radio', { name: 'Every week' }).check();
  await page.getByRole('button', { name: 'Sat', exact: true }).click();
  await page.getByLabel('Starts', { exact: true }).fill('09:00');
  await page.getByLabel('Ends', { exact: true }).fill('13:00');
  await expect(details).toHaveValue('Every Saturday, 9:00–13:00');
  await page.getByRole('radio', { name: 'One day' }).check();
  const day = inDays(3);
  await page.getByLabel('Date', { exact: true }).fill(day);
  await expect(details).toHaveValue(`${enDate(day)}, 9:00–13:00`);
  await expect(own).toBeHidden();
});

test('From–to dates without dates yet give no schedule text', async ({ page, tag }) => {
  await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  const details = page.getByLabel('Schedule details');
  await page.getByRole('radio', { name: 'From–to dates' }).check();
  await page.getByLabel('Starts', { exact: true }).fill('09:00');
  await page.getByLabel('Ends', { exact: true }).fill('13:00');
  await page.getByRole('button', { name: 'Sat', exact: true }).click();
  await expect(details).toHaveValue('');
  const first = inDays(3);
  await page.getByLabel('First day', { exact: true }).fill(first);
  await expect(details).toHaveValue(new RegExp(`^${first.slice(8).replace(/^0/, '')} `));
});

test('the under-18 note is not rebuilt while it says the same', async ({ page, tag }) => {
  await employerOn(page, 'en', tag);
  await page.goto('/#/post-job');
  await page.getByRole('radio', { name: 'One day' }).check();
  await page.getByLabel('Date', { exact: true }).fill(inDays(3));
  await page.getByLabel('Starts', { exact: true }).fill('16:00');
  await page.getByLabel('Ends', { exact: true }).fill('21:00');
  await expect(page.getByText('Applicants under 18 will see this note:')).toBeVisible();
  await page.evaluate(() => {
    window.youthChanges = 0;
    new MutationObserver((list) => { window.youthChanges += list.length; })
      .observe(document.querySelector('.youth-check'), { childList: true, subtree: true, characterData: true });
  });
  await page.getByLabel('Starts', { exact: true }).fill('16:30');
  await page.getByLabel('Date', { exact: true }).fill(inDays(4));
  expect(await page.evaluate(() => window.youthChanges)).toBe(0);
  await page.getByLabel('Ends', { exact: true }).fill('19:00');
  await expect(page.getByText('Applicants under 18 will see this note:')).toBeHidden();
  await page.getByLabel('Ends', { exact: true }).fill('23:00');
  await expect(page.getByText('Applicants under 18 will see this note:')).toBeHidden();
  await expect(page.getByRole('button', { name: 'Make it 18+' })).toBeVisible();
});

test('the Duration on the job page follows the schedule', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Týden ${tag}`, schedule_kind: 'dates', start_date: inDays(7),
                                          end_date: inDays(13), weekdays: [1, 3, 5], start_time: '09:00',
                                          end_time: '13:00', duration_kind: 'hours' });
  await page.goto(`/#/job/${job.id}`);
  const facts = page.getByRole('region', { name: 'Details' });
  await expect(facts).toContainText('Several days');
  await expect(facts).not.toContainText('A few hours');
});

test('a job whose last day has passed is not on the home page, the profile or similar jobs', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const now = await newJobApi(employer, { title: `Teď ${tag}`, ...SATURDAY, duration: 'Every Saturday, 9:00–13:00' });
  const gone = await newJobApi(employer, { title: `Minulá ${tag}`, schedule_kind: 'once', start_date: inDays(3) });
  dbScalar(`set session_replication_role = replica; update public.jobs set start_date = '${inDays(-3)}' where id = '${gone.id}'`);
  await page.goto('/');
  await expect(page.locator('.home-jobs .job-card').first()).toBeVisible();
  await expect(page.getByRole('article', { name: `Minulá ${tag}` })).toHaveCount(0);
  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByRole('article', { name: `Teď ${tag}` })).toBeVisible();
  await expect(page.getByRole('article', { name: `Minulá ${tag}` })).toHaveCount(0);
  await page.goto(`/#/job/${now.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Teď ${tag}` })).toBeVisible();
  await expect(page.getByRole('article', { name: `Minulá ${tag}` })).toHaveCount(0);
});

// A job whose last day has passed (the night has not closed it yet, or it is closed).
async function endedJob(employer, title, status = 'open') {
  // With times, so the schedule is complete (the listing rules) and only its date is out.
  const job = await newJobApi(employer, { title, schedule_kind: 'once', start_date: inDays(3), start_time: '09:00',
                                          end_time: '12:00' });
  dbScalar(`set session_replication_role = replica; update public.jobs set start_date = '${inDays(-2)}', `
           + `status = '${status}' where id = '${job.id}'`);
  return job;
}

test('a pending application on a job whose last day has passed says the job has ended', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await newJobApi(employer, { title: `Úklid ${tag}`, schedule_kind: 'once', start_date: inDays(3) });
  const worker = await signUpApi({ role: 'worker', age: 20 });
  await applyApi(worker, job);
  dbScalar(`set session_replication_role = replica; update public.jobs set start_date = '${inDays(-2)}' where id = '${job.id}'`);
  await signInPage(page, worker);
  await page.goto('/#/applications');
  const row = page.getByRole('article', { name: `Úklid ${tag}` });
  await expect(row).toContainText('This job has ended');
  await expect(row).not.toContainText('Job closed');
  expect(await axeCheck(page)).toEqual([]);
});

test('the page of an open job whose last day has passed takes no applications', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await endedJob(employer, `Minulá ${tag}`);
  const worker = await signUpApi({ role: 'worker', age: 20 });
  await signInPage(page, worker);
  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Minulá ${tag}` })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Not taking applications' }).first()).toBeVisible();
  await expect(page.getByRole('button', { name: `Apply for Minulá ${tag}` })).toHaveCount(0);
});

test('Reopen of a closed job whose last day has passed points at its dates', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await endedJob(employer, `Minulá ${tag}`, 'closed');
  const text = "This job's last day has passed. Change the dates before you open it again.";
  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  await page.getByRole('button', { name: `Reopen Minulá ${tag}` }).click();
  await expect(page.getByText(text).first()).toBeVisible();
  const edit = page.getByRole('link', { name: `Edit Minulá ${tag}` });
  await expect(edit).toBeFocused();
  const [row] = await serviceRest('GET', `jobs?select=status&id=eq.${job.id}`);
  expect(row.status).toBe('closed');
  await edit.click();
  const note = page.locator('.when-block .ended-note');
  await expect(note).toHaveText(text);
  // Above the dates.
  const order = await page.evaluate(() => {
    const n = document.querySelector('.when-block .ended-note');
    const kinds = document.querySelector('.when-block .when-kinds');
    return Boolean(n.compareDocumentPosition(kinds) & Node.DOCUMENT_POSITION_FOLLOWING);
  });
  expect(order).toBe(true);
  expect(await axeCheck(page)).toEqual([]);
});

test('a draft whose last day has passed says to change the dates before publishing, at the date', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Zahrada ${tag}` });
  const job = await endedJob(employer, `Koncept ${tag}`, 'draft');
  const text = "This draft's last day has passed. Change the dates before you publish it.";
  await signInPage(page, employer);
  await page.goto('/#/my-jobs');
  await page.getByRole('button', { name: `Publish Koncept ${tag}` }).click();
  await expect(page.getByText(text).first()).toBeVisible();
  await expect(page.getByText('before you open it again')).toHaveCount(0);
  await page.getByRole('link', { name: `Edit Koncept ${tag}` }).click();
  const note = page.locator('.when-block .ended-note');
  await expect(note).toHaveText(text);
  // Publishing as it is marks the date and goes there.
  await page.getByRole('button', { name: 'Publish job' }).click();
  const date = page.getByLabel('Date', { exact: true });
  await expect(date).toBeFocused();
  await expect(date).toHaveAttribute('aria-invalid', 'true');
  expect(await axeCheck(page)).toEqual([]);
  // A date ahead hides the note again.
  await date.fill(inDays(4));
  await expect(note).toBeHidden();
  const [row] = await serviceRest('GET', `jobs?select=status&id=eq.${job.id}`);
  expect(row.status).toBe('draft');
});
