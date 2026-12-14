// Marketing (#/marketing): admins only. An ad the generator stored (service key)
// is previewed from the private bucket, approved, scheduled, and shows in the
// calendar and the log; the emergency stop asks first; a sign-up from a
// campaign link, or from a post without a campaign, is counted per day and
// nothing else of it is kept; the publisher's codes read as sentences.
import { readFileSync } from 'node:fs';
import { test, expect, signUpApi, signInPage, makeModerator, makeAdmin, serviceRest, stackEnv, uniqueEmail, pragueYear,
  PASSWORD, dbScalar, stubThirdParties, axeCheck } from './fixtures.mjs';

const VIDEO = readFileSync(new URL('./data/ad-preview.mp4', import.meta.url));
const POSTER = readFileSync(new URL('./data/ad-poster.jpg', import.meta.url));
const SECTIONS = [['Overview', 'Emergency stop'], ['Queue', /Waiting for review/], ['Calendar', 'Next 30 days'],
  ['Campaigns', 'Campaigns'], ['Accounts', 'Social accounts'], ['Analytics', 'Results'], ['Brand', 'Colours'],
  ['Log', /What happened|Nothing has happened yet/]];

const pragueDay = (d = new Date()) => new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Prague' }).format(d);
const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

async function admin(tag) {
  return makeAdmin(await signUpApi({ role: 'worker', age: 30, name: `Admin ${tag}` }));
}

/** A file in the private bucket, put there with the service key as the generator does. */
async function storeFile(path, body, type) {
  const { SUPABASE_URL, SUPABASE_SERVICE_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/storage/v1/object/marketing/${path}`, {
    method: 'POST', headers: { apikey: SUPABASE_SERVICE_KEY, Authorization: `Bearer ${SUPABASE_SERVICE_KEY}`, 'Content-Type': type },
    body,
  });
  if (!r.ok) throw new Error(`store ${path} -> ${r.status} ${await r.text()}`);
}

async function campaignApi(tag, fields = {}) {
  const [c] = await serviceRest('POST', 'marketing_campaigns', {
    name: `Kampaň ${tag}`, objective: 'worker_signups', audience: 'workers', languages: ['cs', 'en'],
    platforms: ['tiktok'], status: 'active', utm_campaign: `e2e-${tag}`, ...fields });
  return c;
}

/**
 * A 30-second ad's concept and check report as the generator stores them
 * (marketing/worker/generate.mjs adRow and conceptRecord, marketing/src/story.mjs
 * buildConcept, marketing/check): the hook with its facts and lines, each line
 * with its slot and fact, facts_used, and {passed, failed, ok, fails}.
 */
function generatorConcept(utm) {
  const line = (slot, fact, text, accent = '') => ({ slot, fact, text, accent });
  return {
    version: 1, template: 'ad30', objective: 'worker_signups', audience: 'workers', lang: 'cs', variant: 'B', feature: null,
    hook: { id: 'first-job-15', source: 'library', facts: ['ages-15'],
            lines: [{ text: 'Brigáda', accent: '' }, { text: 'už od 15 let?', accent: '15 let?' }] },
    lines: [
      line('home', 'small-jobs', 'Drobné brigády v Praze i jinde v Česku', 'Drobné brigády'),
      line('free', 'free', 'Zdarma. Bez poplatků.', 'Zdarma.'),
      line('slogan1', 'slogan', 'Začněte v malém.'),
      line('slogan2', 'slogan', 'Dojděte dál.'),
      line('cta', 'cta-find-work', 'Najít práci'),
      line('sample', 'sample-data', 'Ukázka s vymyšlenými daty'),
    ],
    screens: ['home', 'jobs'], url: 'gigvanta.eu', utm_campaign: utm, platforms: ['tiktok'],
    storyboard: [{ from: 0, until: 66, slots: ['hook'], text: 'Brigáda už od 15 let?' }],
    format: 'vertical', facts_used: ['ages-15', 'small-jobs', 'free', 'slogan', 'cta-find-work', 'sample-data'],
  };
}
const GENERATOR_REPORT = {
  passed: 3, failed: 0, fails: [], checked_at: '2026-12-12T05:20:00.000Z',
  ok: ['concept: known template (ad30)', 'hook first-job-15: is the library hook, word for word',
       'free: "Zdarma. Bez poplatků." is a phrasing of free'],
};

/** An ad as the generator adds it: its video and poster in the bucket, waiting for review. */
async function adApi(tag, campaign) {
  const id = crypto.randomUUID();
  const day = pragueDay();
  const utm = campaign ? campaign.utm_campaign : 'organic-2026-12';
  await storeFile(`ads/${day}/${id}.mp4`, VIDEO, 'video/mp4');
  await storeFile(`ads/${day}/${id}.jpg`, POSTER, 'image/jpeg');
  const [ad] = await serviceRest('POST', 'marketing_ads', {
    id, campaign_id: campaign ? campaign.id : null, template: 'ad30', lang: 'cs', format: 'vertical', variant: 'B',
    concept: generatorConcept(utm), check_report: GENERATOR_REPORT,
    video_path: `ads/${day}/${id}.mp4`, poster_path: `ads/${day}/${id}.jpg`,
    caption: `Brigáda od 15 let, zdarma. ${tag}`, hashtags: ['#gigvanta', '#brigada'],
    link: `https://gigvanta.eu/?utm_campaign=${utm}&utm_source=tiktok`, created_by: 'generator' });
  await serviceRest('POST', 'marketing_events', { source: 'generator', kind: 'ad_created', ad_id: id,
    details: { template: 'ad30', lang: 'cs', format: 'vertical', variant: 'B', hook: 'first-job-15' } });
  return ad;
}

const settingsApi = async () => (await serviceRest('GET', 'marketing_settings?id=eq.1'))[0];
async function setSettings(fields) {
  // Both on is refused: switch the stop before automation.
  if (fields.emergency_stop === true || fields.automation_enabled === false) {
    await serviceRest('PATCH', 'marketing_settings?id=eq.1', { automation_enabled: false });
  }
  if ('emergency_stop' in fields) await serviceRest('PATCH', 'marketing_settings?id=eq.1', { emergency_stop: fields.emergency_stop });
  if ('automation_enabled' in fields) {
    await serviceRest('PATCH', 'marketing_settings?id=eq.1', { automation_enabled: fields.automation_enabled });
  }
}

test('anyone but an admin gets "Page not found", and no link to it', async ({ page }) => {
  await page.goto('/#/marketing');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Page not found');
  for (const user of [await signUpApi({ role: 'worker' }), await makeModerator(await signUpApi({ role: 'worker', age: 30 }))]) {
    await signInPage(page, user);
    await page.goto('/#/marketing/queue');
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('Page not found');
    const bar = page.locator('nav.bottom-bar');
    await bar.getByRole('button', { name: 'Me' }).click();
    await expect(bar.getByRole('link', { name: 'Settings' })).toBeVisible();
    await expect(bar.getByRole('link', { name: 'Marketing' })).toHaveCount(0);
  }
});

test('an admin opens Marketing from the menu and from Moderation, and sees every tab', async ({ page, tag }) => {
  await signInPage(page, await admin(tag));
  const bar = page.locator('nav.bottom-bar');
  // The bar is drawn again once the account (and that it is an admin's) has loaded, closing a menu opened before.
  await expect(async () => {
    if (!(await bar.getByRole('link', { name: 'Marketing' }).isVisible())) await bar.getByRole('button', { name: 'Me' }).click();
    await expect(bar.getByRole('link', { name: 'Marketing' })).toBeVisible({ timeout: 2000 });
  }).toPass();
  await bar.getByRole('link', { name: 'Marketing' }).click();
  await expect(page).toHaveURL(/#\/marketing$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Marketing');
  await expect(page.getByText('Paid advertising is off: Gigvanta spends no money on ads.')).toBeVisible();

  const tabs = page.getByRole('navigation', { name: 'Marketing sections' });
  for (const [tab, heading] of SECTIONS) {
    await tabs.getByRole('link', { name: tab, exact: true }).click();
    await expect(tabs.getByRole('link', { name: tab, exact: true })).toHaveAttribute('aria-current', 'page');
    await expect(page.getByRole('heading', { level: 2, name: heading }).first()).toBeVisible();
    expect(await noOverflow(page), tab).toBeLessThanOrEqual(0);
  }
  await tabs.getByRole('link', { name: 'Accounts', exact: true }).click();
  // The names the publisher reads (.github/workflows/marketing.yml), under each platform.
  const secretsOf = (name) => page.locator('article').filter({ has: page.getByRole('heading', { name, exact: true }) })
    .locator('.mkt-secrets code');
  await expect(secretsOf('TikTok')).toHaveText(['TIKTOK_CLIENT_KEY', 'TIKTOK_CLIENT_SECRET', 'TIKTOK_REFRESH_TOKEN']);
  await expect(secretsOf('Instagram')).toHaveText(['META_ACCESS_TOKEN', 'INSTAGRAM_USER_ID']);
  await expect(secretsOf('YouTube')).toHaveText(['YOUTUBE_CLIENT_ID', 'YOUTUBE_CLIENT_SECRET', 'YOUTUBE_REFRESH_TOKEN']);
  await expect(secretsOf('Facebook')).toHaveText(['META_ACCESS_TOKEN', 'FACEBOOK_PAGE_ID']);
  for (const secret of ['SUPABASE_SERVICE_KEY', 'ANTHROPIC_API_KEY', 'ELEVENLABS_API_KEY', 'ELEVENLABS_VOICE_ID']) {
    await expect(page.getByText(secret, { exact: true }).first()).toBeVisible();
  }

  await page.goto('/#/moderation/admin');
  await page.getByRole('link', { name: 'Open Marketing' }).click();
  await expect(page).toHaveURL(/#\/marketing$/);
});

test('an admin previews an ad from the private bucket, approves it and schedules it; the calendar and the log show it',
  async ({ page, tag }) => {
    const campaign = await campaignApi(tag);
    const ad = await adApi(tag, campaign);
    const me = await admin(tag);
    await signInPage(page, me);
    await page.goto('/#/marketing/queue');
    const card = page.locator('article').filter({ hasText: `Brigáda od 15 let, zdarma. ${tag}` });
    await expect(card.getByRole('heading', { level: 3 })).toHaveText('30-second ad · Czech · 9:16 vertical · Version B');
    await expect(card).toContainText('All checks passed (3)');
    await expect(card).toContainText('#gigvanta #brigada');
    await expect(card).toContainText(`https://gigvanta.eu/?utm_campaign=e2e-${tag}&utm_source=tiktok`);
    await expect(card).toContainText(`Kampaň ${tag}`);
    // The generator's concept: its opening, its lines, and each fact with the words that come from it.
    const detail = (label) => card.locator('dt', { hasText: label }).locator('xpath=following-sibling::dd[1]');
    await expect(detail('Opening line')).toHaveText('Brigáda už od 15 let?');
    await expect(detail('Lines').locator('li')).toHaveText(['Drobné brigády v Praze i jinde v Česku', 'Zdarma. Bez poplatků.',
      'Začněte v malém.', 'Dojděte dál.', 'Najít práci', 'Ukázka s vymyšlenými daty']);
    const facts = detail('Facts used').locator('li');
    await expect(facts).toHaveCount(6);
    await expect(facts.nth(0)).toHaveText('ages-15 Brigáda už od 15 let?');
    await expect(facts.nth(0).locator('code')).toHaveText('ages-15');
    await expect(facts.nth(3).locator('q')).toHaveText(['Začněte v malém.', 'Dojděte dál.']);
    await card.getByText('Every check').click();
    await expect(card.locator('.mkt-check-list li')).toHaveText(GENERATOR_REPORT.ok.map((x) => `OK ${x}`));

    // The video comes down with the admin's own session and plays from a blob: URL.
    const downloads = [];
    page.on('request', (r) => { if (r.method() === 'GET' && r.url().includes('/storage/v1/object/')) downloads.push(r.url()); });
    await card.getByRole('button', { name: /^Show the preview/ }).click();
    const video = card.locator('video');
    await expect(video).toBeVisible();
    await expect(video).toHaveAttribute('controls', '');
    expect(await video.evaluate((v) => v.src)).toMatch(/^blob:/);
    expect(await video.evaluate((v) => v.poster)).toMatch(/^blob:/);
    await expect.poll(() => video.evaluate((v) => v.readyState)).toBeGreaterThanOrEqual(1);
    expect(await video.evaluate((v) => v.duration)).toBeGreaterThan(0.5);
    expect(downloads.every((u) => u.includes('/storage/v1/object/authenticated/marketing/ads/'))).toBe(true);
    expect(downloads).toHaveLength(2);
    await card.getByRole('button', { name: /^Hide the preview/ }).click();
    await expect(card.locator('video')).toHaveCount(0);

    await card.getByLabel('Note (optional)').fill('Dobrý úvod.');
    await card.getByRole('button', { name: /^Approve/ }).click();
    await expect(page.getByText('Approved: 30-second ad · Czech · 9:16 vertical · Version B. Schedule it below.')).toBeVisible();
    const approved = page.locator('article').filter({ hasText: `Brigáda od 15 let, zdarma. ${tag}` });
    await expect(approved.getByRole('heading', { level: 3 })).toBeFocused();
    await expect(approved).toContainText('Approved');

    // Tomorrow at 18:30 on YouTube.
    const tomorrow = new Date(Date.now() + 24 * 3600 * 1000);
    const date = `${tomorrow.getFullYear()}-${String(tomorrow.getMonth() + 1).padStart(2, '0')}-${String(tomorrow.getDate()).padStart(2, '0')}`;
    await approved.getByLabel('Platform').selectOption('youtube');
    await approved.getByLabel('Date').fill(date);
    await approved.getByLabel('Time').fill('18:30');
    await approved.getByRole('button', { name: /^Schedule/ }).click();
    await expect(page.locator('.toast', { hasText: /^Scheduled for YouTube, / })).toBeVisible();
    const [row] = await serviceRest('GET', `marketing_ads?id=eq.${ad.id}&select=status,platform,scheduled_for,reviewed_by,review_note`);
    expect(row).toMatchObject({ status: 'scheduled', platform: 'youtube', reviewed_by: me.id, review_note: 'Dobrý úvod.' });
    expect(await page.evaluate((iso) => { const d = new Date(iso); return [d.getHours(), d.getMinutes()]; }, row.scheduled_for))
      .toEqual([18, 30]);

    await page.getByRole('navigation', { name: 'Marketing sections' }).getByRole('link', { name: 'Calendar' }).click();
    const next = page.getByRole('region', { name: 'Next 30 days' });
    await expect(next).toContainText('Days and times are Prague time.');
    // 18:30 on the admin's clock, shown on Prague's.
    const prague = new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/Prague', hour: '2-digit', minute: '2-digit' })
      .format(new Date(row.scheduled_for));
    await expect(next.locator('.mkt-day-ads li').filter({ hasText: `Kampaň ${tag}` }))
      .toContainText(`${prague} YouTube · 30-second ad · Czech · 9:16 vertical · Version B`);

    await page.getByRole('navigation', { name: 'Marketing sections' }).getByRole('link', { name: 'Log' }).click();
    const mine = page.locator('.mod-log-row').filter({ hasText: `Admin ${tag}` });
    await expect(mine.filter({ hasText: 'Ad scheduled' })).toContainText('YouTube');
    await expect(mine.filter({ hasText: 'Ad approved' })).toContainText('Note: Dobrý úvod.');
    // The generator's own event, in words.
    const made = page.locator('.mod-log-row').filter({ hasText: 'Ad made, waiting for review' })
      .filter({ hasText: `Ad ${ad.id.slice(0, 8)}` });
    await expect(made).toContainText('30-second ad · Czech · 9:16 vertical · Version B');
    await expect(made).toContainText('Generator');
  });

test('an admin rejects an ad, and it leaves the queue', async ({ page, tag }) => {
  const ad = await adApi(tag, null);
  await signInPage(page, await admin(tag));
  await page.goto('/#/marketing/queue');
  const card = page.locator('article').filter({ hasText: `Brigáda od 15 let, zdarma. ${tag}` });
  await card.getByRole('button', { name: /^Reject/ }).click();
  await expect(page.getByText('Rejected: 30-second ad · Czech · 9:16 vertical · Version B.')).toBeVisible();
  await expect(card).toHaveCount(0);
  expect((await serviceRest('GET', `marketing_ads?id=eq.${ad.id}&select=status`))[0].status).toBe('rejected');
});

test('the emergency stop asks first, stops everything, and only its own button lifts it', async ({ page, tag }) => {
  const before = await settingsApi();
  try {
    await setSettings({ emergency_stop: false, automation_enabled: true });
    await signInPage(page, await admin(tag));
    await page.goto('/#/marketing');
    const auto = page.getByRole('switch', { name: 'Make new ads every day' });
    await expect(auto).toBeChecked();
    await expect(page.getByText('Paid advertising is off: Gigvanta spends no money on ads.')).toBeVisible();

    await page.getByRole('button', { name: 'Emergency stop' }).click();
    const dialog = page.getByRole('dialog', { name: 'Stop all marketing now?' });
    await expect(dialog).toContainText('every scheduled ad goes back to Approved');
    await dialog.getByRole('button', { name: 'Cancel' }).click();
    await expect(page.getByRole('button', { name: 'Emergency stop' })).toBeFocused();
    expect((await settingsApi()).emergency_stop).toBe(false);

    await page.getByRole('button', { name: 'Emergency stop' }).click();
    await page.getByRole('dialog', { name: 'Stop all marketing now?' }).getByRole('button', { name: 'Stop everything' }).click();
    await expect(page.getByText(/^Everything is stopped\./)).toBeVisible();
    await expect(page.getByText('The emergency stop is on. Nothing is generated or published.')).toBeVisible();
    await expect(page.getByRole('switch', { name: 'Make new ads every day' })).toBeDisabled();
    await expect(page.getByRole('switch', { name: 'Make new ads every day' })).not.toBeChecked();
    expect(await settingsApi()).toMatchObject({ emergency_stop: true, automation_enabled: false });

    await page.getByRole('button', { name: 'Lift the emergency stop' }).click();
    const lift = page.getByRole('dialog', { name: 'Lift the emergency stop?' });
    await expect(lift).toContainText('Automation stays off until you switch it on.');
    await lift.getByRole('button', { name: 'Lift the stop' }).click();
    await expect(page.getByText('The emergency stop is lifted. Automation is still off.')).toBeVisible();
    expect(await settingsApi()).toMatchObject({ emergency_stop: false, automation_enabled: false });
    await page.getByRole('switch', { name: 'Make new ads every day' }).check();
    await expect(page.getByText('Automation is on.')).toBeVisible();
    expect((await settingsApi()).automation_enabled).toBe(true);
  } finally {
    await setSettings({ emergency_stop: before.emergency_stop, automation_enabled: before.automation_enabled });
  }
});

test('a sign-up from a campaign link is counted for the day, and nothing else of the link is kept', async ({ page, tag }) => {
  const campaign = await campaignApi(tag);
  const email = uniqueEmail();
  await page.goto(`/?utm_campaign=${campaign.utm_campaign}&utm_source=tiktok&utm_medium=video#/`);
  expect(await page.evaluate(() => sessionStorage.getItem('gv.utm')))
    .toBe(JSON.stringify({ utm_campaign: campaign.utm_campaign, utm_source: 'tiktok' }));
  // Moving around the site (the address loses the query) keeps it until sign-up.
  await page.goto('/#/sign-up');
  await page.getByRole('radio', { name: 'Find work' }).check();
  await page.getByLabel('Full name').fill(`Eva ${tag}`);
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByLabel('Year of birth').fill(String(pragueYear() - 18));
  const sent = page.waitForRequest((r) => r.url().includes('/auth/v1/signup'));
  await page.getByRole('button', { name: 'Create account' }).click();
  const data = (await sent).postDataJSON().data;
  expect(data).toEqual({ full_name: `Eva ${tag}`, role: 'worker', birth_year: pragueYear() - 18,
                         utm_campaign: campaign.utm_campaign, utm_source: 'tiktok' });
  await expect(page).toHaveURL(/#\/jobs$/);

  expect(await serviceRest('GET', `marketing_signups?utm_campaign=eq.${campaign.utm_campaign}&select=day,utm_source,role,count`))
    .toEqual([{ day: pragueDay(), utm_source: 'tiktok', role: 'worker', count: 1 }]);
  // The tab forgot the link, and the account never kept it.
  expect(await page.evaluate(() => sessionStorage.getItem('gv.utm'))).toBe(null);
  expect(await page.evaluate(() => Object.keys(localStorage).filter((k) => /utm/i.test(`${k}=${localStorage.getItem(k)}`))))
    .toEqual([]);
  const meta = dbScalar(`select raw_user_meta_data::text from auth.users where email = '${email}'`);
  expect(meta).toContain(`Eva ${tag}`);
  expect(meta).not.toContain('utm');
  // Auth copies the sign-up details into the account's identity too: that copy never holds the link either.
  const identity = dbScalar('select string_agg(i.identity_data::text, \' \') from auth.identities i '
    + `join auth.users u on u.id = i.user_id where u.email = '${email}'`);
  expect(identity).toContain(`Eva ${tag}`);
  expect(identity).not.toContain('utm');
  expect(dbScalar("select count(*) from auth.identities where identity_data ? 'utm_campaign' or identity_data ? 'utm_source'"))
    .toBe('0');
});

test('a sign-up from a post without a campaign counts for its month, and the publisher\'s codes read as sentences',
  async ({ page, tag }) => {
    // An ad without a campaign links with organic-YYYY-MM (marketing/src/concepts.mjs); this month's counts.
    const month = pragueDay().slice(0, 7);
    const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
    const r = await fetch(`${SUPABASE_URL}/auth/v1/signup`, {
      method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: uniqueEmail(), password: PASSWORD, data: { full_name: `Ola ${tag}`, role: 'employer',
        birth_year: pragueYear() - 35, utm_campaign: `organic-${month}`, utm_source: 'facebook' } }) });
    expect(r.ok).toBe(true);
    // A failure as the publisher logs it (marketing/worker/publish.mjs): its code, and its English for older readers.
    const ad = await adApi(tag, null);
    await serviceRest('POST', 'marketing_events', { source: 'publisher', kind: 'publish_failed', ad_id: ad.id,
      details: { code: 'video_only', platform: 'youtube', error: `YouTube takes videos only ${tag}` } });
    await signInPage(page, await admin(tag));
    await page.goto('/#/marketing/analytics');
    const monthName = new Intl.DateTimeFormat('en-GB', { month: 'long', year: 'numeric', timeZone: 'UTC' })
      .format(new Date(`${month}-01T12:00:00Z`));
    const row = page.locator('tr').filter({ hasText: `Posts without a campaign, ${monthName}` }).filter({ hasText: 'facebook' });
    await expect(row).toHaveCount(1);
    await expect(row.locator('td').nth(2)).not.toHaveText('0');   // source, looking for work, employers
    await page.goto('/#/marketing/log');
    const item = page.locator('.mod-log-row').filter({ hasText: `Ad ${ad.id.slice(0, 8)}` }).filter({ hasText: 'couldn\'t be published' });
    await expect(item).toContainText('YouTube takes videos only. Schedule a picture ad on Instagram or Facebook.');
    await expect(item).not.toContainText(tag);
  });

test('an admin adds and edits a campaign, saves the limits and names an account', async ({ page, tag }) => {
  const before = await settingsApi();
  try {
    await signInPage(page, await admin(tag));
    await page.goto('/#/marketing/campaigns');
    await page.getByRole('button', { name: 'New campaign' }).click();
    const form = page.getByRole('form', { name: 'New campaign' });
    await expect(form.getByLabel('Name', { exact: true })).toBeFocused();
    await form.getByLabel('Name', { exact: true }).fill(`Jaro ${tag}`);
    await form.getByLabel('Who it is for').selectOption('parents');
    await form.getByRole('checkbox', { name: 'TikTok' }).check();
    await form.getByLabel('Link name').fill('Jaro 2027');
    await form.getByRole('button', { name: 'Save campaign' }).click();
    await expect(form.getByText('3 to 40 small letters, digits or dashes, like jaro-2027.', { exact: true })).toBeVisible();
    await expect(form.getByLabel('Link name')).toBeFocused();
    await form.getByLabel('Link name').fill(`jaro-${tag}`);
    await form.getByLabel('State').selectOption('active');
    await form.getByRole('button', { name: 'Save campaign' }).click();
    await expect(page.getByText(`Saved: Jaro ${tag}.`)).toBeVisible();
    const card = page.locator('article').filter({ hasText: `Jaro ${tag}` });
    await expect(card).toContainText(`https://gigvanta.eu/?utm_campaign=jaro-${tag}&utm_source=tiktok`);
    await expect(card).toContainText('Running');
    await expect(card).toContainText('Parents');

    await card.getByRole('button', { name: `Edit Jaro ${tag}` }).click();
    const edit = page.getByRole('form', { name: 'Edit campaign' });
    // A running campaign keeps its link name: sign-ups are counted under it.
    await expect(edit.getByLabel('Link name')).toHaveAttribute('readonly', '');
    await edit.getByLabel('Notes (optional)').fill('Pro rodiče studentů.');
    await edit.getByRole('button', { name: 'Save campaign' }).click();
    await expect(page.locator('article').filter({ hasText: `Jaro ${tag}` })).toContainText('Pro rodiče studentů.');
    const [row] = await serviceRest('GET', `marketing_campaigns?utm_campaign=eq.jaro-${tag}&select=audience,platforms,status,notes`);
    expect(row).toEqual({ audience: 'parents', platforms: ['tiktok'], status: 'active', notes: 'Pro rodiče studentů.' });

    await page.goto('/#/marketing');
    await page.getByLabel('Ideas a day').fill('12');
    await page.getByRole('button', { name: 'Save limits' }).click();
    await expect(page.getByText('Ideas a day: a whole number from 0 to 10.')).toBeVisible();
    await page.getByLabel('Ideas a day').fill('3');
    await page.getByRole('checkbox', { name: '1:1 square' }).check();
    await page.getByLabel('Monthly budget for the Claude API (USD)').fill('7.5');
    await page.getByRole('button', { name: 'Save limits' }).click();
    await expect(page.getByText('Limits saved.')).toBeVisible();
    expect(await settingsApi()).toMatchObject({ concepts_per_day: 3, ai_monthly_budget_usd: 7.5, paid_ads_budget_czk: 0 });
    expect((await settingsApi()).formats).toContain('square');

    await page.goto('/#/marketing/accounts');
    const yt = page.locator('article').filter({ has: page.getByRole('heading', { name: 'YouTube' }) });
    await yt.getByLabel('Account on this platform').fill(`@gv${tag}`);
    await yt.getByRole('button', { name: 'Save the account on YouTube' }).click();
    await expect(page.getByText('Saved: YouTube.')).toBeVisible();
    expect((await serviceRest('GET', 'marketing_accounts?platform=eq.youtube&select=handle'))[0].handle).toBe(`@gv${tag}`);
  } finally {
    await serviceRest('PATCH', 'marketing_settings?id=eq.1', { concepts_per_day: before.concepts_per_day, formats: before.formats,
      ai_monthly_budget_usd: before.ai_monthly_budget_usd });
  }
});

test('every Marketing tab is accessible and fits a phone, in both languages, light and dark', async ({ browser, tag }) => {
  test.setTimeout(240000);
  const campaign = await campaignApi(tag, { name: `Kampaň s velmi dlouhým názvem pro kontrolu šířky ${tag}` });
  await adApi(tag, campaign);
  const me = await admin(tag);
  for (const theme of ['light', 'dark']) {
    for (const locale of ['en-US', 'cs-CZ']) {
      const context = await browser.newContext({ bypassCSP: true, viewport: { width: 390, height: 844 }, locale });
      await stubThirdParties(context);
      await context.addInitScript((th) => { try { localStorage.setItem('gv.theme', th); } catch {} }, theme);
      const page = await context.newPage();
      await signInPage(page, me);
      for (const s of ['', '/queue', '/calendar', '/campaigns', '/accounts', '/analytics', '/brand', '/log']) {
        await page.goto(`/#/marketing${s}`);
        await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
        await expect(page.locator('.mkt-panel > *').first()).toBeVisible();
        if (s === '/queue') {
          await page.locator('article').filter({ hasText: tag }).locator('.mkt-preview button').click();
          await expect(page.locator('article').filter({ hasText: tag }).locator('video')).toBeVisible();
        }
        if (s === '/campaigns') await page.getByRole('button', { name: /^(New campaign|Nová kampaň)$/ }).click();
        expect(await noOverflow(page), `${theme} ${locale} ${s}`).toBeLessThanOrEqual(0);
        const problems = (await axeCheck(page)).map((v) => `${theme} ${locale} ${s}: ${v.id} at ${v.nodes.map((nd) => nd.target.join(' ')).join(', ')}`);
        expect(problems).toEqual([]);
      }
      await context.close();
    }
  }
});
