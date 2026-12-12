// Hardening: user text stays text, nothing scrolls sideways at 360 px, no
// serious accessibility problems, and the CSP really is enforced.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, setStatusApi, axeCheck, stubThirdParties, saveJobApi,
         conversationApi, messageApi, postApi, commentApi, makeModerator, uploadIdApi, reportThriceApi, restAs }
  from './fixtures.mjs';

/** Every screen the checks below visit. `:job` and `:employer` are filled in with
 *  seeded ids. New screens are added here. */
export const SCREENS_TO_CHECK = [
  '#/', '#/jobs', '#/job/:job', '#/profile/:employer', '#/guide', '#/privacy', '#/download',
  '#/sign-in', '#/sign-up', '#/forgot',
  // Signed out these lead to sign-in; signed in the worker has an accepted
  // application (a timeline) and its notification.
  '#/applications', '#/notifications', '#/saved',
  // The worker's chat with the employer about the job (an adult–minor chat with
  // a contact warning), and the inbox.
  '#/messages', '#/messages/:conv',
  // Your own profile, the worker's public profile and Settings.
  '#/me', '#/profile/:worker', '#/settings',
  // The Community feed and one post with a comment (open on its own page).
  '#/community', '#/community/:post',
];

/** The employer's screens: signed out they lead to sign-in and for the worker they
 *  say they are for employers; they are also checked signed in as the employer,
 *  whose job has the worker's accepted application. */
export const EMPLOYER_SCREENS = ['#/post-job', '#/post-job/:job', '#/my-jobs', '#/my-jobs/:job', '#/verification'];
SCREENS_TO_CHECK.push(...EMPLOYER_SCREENS);

/** The moderator page's sections: "page not found" signed out and for the worker,
 *  and checked signed in as a moderator with requests, reports and a log to show. */
export const MODERATOR_SCREENS = ['#/moderation', '#/moderation/reports', '#/moderation/log'];
SCREENS_TO_CHECK.push(...MODERATOR_SCREENS);

/** Who each check signs in as, and which screens they visit. */
const VISITS = [['signed out', null, SCREENS_TO_CHECK], ['signed in', 'worker', SCREENS_TO_CHECK],
                ['employer', 'employer', EMPLOYER_SCREENS], ['moderator', 'moderator', MODERATOR_SCREENS]];

const JPEG = Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01]);
const PNG = Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]);

/** A moderator with something in each section: a person's and a company's request
 *  waiting, a post by the worker hidden after reports, and a log with a look at ID
 *  files and a rejected request. `text(n)` gives the seeded strings. */
async function moderatorCase(worker, text) {
  const mod = await makeModerator(await signUpApi({ role: 'worker', age: 30, name: text(100, 'mod') }));
  const person = await signUpApi({ role: 'employer', age: 30, name: text(100, 'person') });
  await uploadIdApi(person, 'document.jpg', JPEG, 'image/jpeg');
  await uploadIdApi(person, 'selfie.png', PNG, 'image/png');
  await restAs(person, 'POST', 'rpc/request_verification', { p_kind: 'person', p_legal_name: person.name });
  await restAs(mod, 'POST', 'rpc/mod_open_document', { p_user: person.id });
  for (const decide of [false, true]) {
    const firm = await signUpApi({ role: 'employer', age: null, name: text(100, 'firm') });
    await restAs(firm, 'POST', 'rpc/request_verification', {
      p_kind: 'company', p_company_name: text(200, 'company'), p_ico: '25596641',
      p_business_email: `${'kontakt'.repeat(8)}.${firm.id}@example.com`,
      p_website: `https://www.${'dlouhaadresa'.repeat(12)}.cz/${firm.id}` });
    if (decide) {
      await restAs(mod, 'POST', 'rpc/mod_decide_verification', { p_user: firm.id, p_decision: 'reject',
                                                                p_reason: text(500, 'reason') });
    }
  }
  const post = await postApi(worker, text(1000, 'reported'));
  await reportThriceApi('post', post.id, `Something else: ${text(400, 'why')}`);
  return mod;
}

/** The worker's accepted application, so My applications and the notifications
 *  have rows, and the job saved, so Saved jobs has one. */
async function acceptedApplication(employer, worker, job, text = 'Zavolejte mi na 777 123 456') {
  const app = await applyApi(worker, job);
  await setStatusApi(employer, app.id, 'accepted');
  await saveJobApi(worker, job);
  const conv = await conversationApi(employer, worker, job);
  await messageApi(employer, conv, text);
  return conv;
}

const fill = (hash, ids) => hash.replace(':job', ids.job).replace(':employer', ids.employer).replace(':conv', ids.conv)
  .replace(':worker', ids.worker).replace(':post', ids.post);

/** A Community post by the worker with a comment from the employer. */
async function postWithComment(worker, employer, body, comment) {
  const post = await postApi(worker, body);
  await commentApi(employer, post, comment);
  return post;
}

/** Waits for the screen to settle: its h1 is drawn and nothing says "Loading".
 *  A new hash on the same page only swaps what is in <main>, so the screen
 *  before is marked first: the wait is for the new screen's h1, not the old one's. */
async function openScreen(page, hash) {
  await page.evaluate(() => {
    for (const c of document.querySelectorAll('main > *')) c.setAttribute('data-stale', '');
  });
  await page.goto('/' + hash);
  await expect(page.locator('main > :not([data-stale])').locator('h1').first()).toBeVisible();
  await expect(page.locator('[aria-busy="true"]')).toHaveCount(0);
}

test('user text is never markup', async ({ page, tag }) => {
  const dialogs = [];
  page.on('dialog', (d) => { dialogs.push(d.message()); d.dismiss(); });
  const employer = await signUpApi({ role: 'employer', age: null, name: `<b>Boss</b> ${tag}` });
  const title = `<img src=x onerror=alert(1)>Test ${tag}`;
  const description = `<script>alert(2)</script> ${tag}`;
  const job = await newJobApi(employer, { title, description });

  await page.goto(`/#/job/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
  await expect(page.getByText(description)).toBeVisible();
  await expect(page.getByText(`<b>Boss</b> ${tag}`).first()).toBeVisible();

  await page.goto(`/#/jobs?q=${tag}`);
  await expect(page.getByRole('article').filter({ hasText: tag }).getByRole('heading', { name: title })).toBeVisible();

  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `<b>Boss</b> ${tag}` })).toBeVisible();
  expect(await page.evaluate(() => document.querySelectorAll('img[src="x"], main b, main script').length)).toBe(0);

  // The worker's applications and notifications carry the same text.
  const worker = await signUpApi({ role: 'worker', age: 17, name: `<i>Eva</i> ${tag}` });
  await acceptedApplication(employer, worker, job, `<b>Ahoj</b><img src=x onerror=alert(3)> ${tag}`);
  await signInPage(page, worker);
  await page.goto('/#/applications');
  await expect(page.getByRole('article', { name: title })).toContainText(`<b>Boss</b> ${tag}`);
  await page.goto('/#/notifications');
  await expect(page.locator('.notif-list')).toContainText(title);
  await page.goto('/#/saved');
  await expect(page.getByRole('article', { name: title })).toContainText(`<b>Boss</b> ${tag}`);
  await page.goto('/#/messages');
  await expect(page.locator('.inbox-list')).toContainText(`<b>Boss</b> ${tag}`);
  await expect(page.locator('.inbox-list')).toContainText(`<b>Ahoj</b><img src=x onerror=alert(3)> ${tag}`);
  await page.locator('.inbox-list a').first().click();
  await expect(page.getByRole('heading', { level: 1, name: `<b>Boss</b> ${tag}` })).toBeVisible();
  await expect(page.locator('.thread-list')).toContainText(`<b>Ahoj</b><img src=x onerror=alert(3)> ${tag}`);
  await expect(page.locator('.thread-about')).toContainText(title);
  await page.goto('/#/me');
  // Under 18, so private from the start: "<i>Eva</i> T.", still as text.
  await expect(page.getByRole('heading', { level: 1, name: '<i>Eva</i> T.' })).toBeVisible();
  await page.goto(`/#/profile/${employer.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `<b>Boss</b> ${tag}` })).toBeVisible();

  // Community posts and comments stay text too.
  const postText = `<img src=x onerror=alert(4)><b>Post</b> ${tag}`;
  const commentText = `<script>alert(5)</script><i>Komentář</i> ${tag}`;
  const post = await postWithComment(worker, employer, postText, commentText);
  await page.goto('/#/community');
  await expect(page.getByText(postText)).toBeVisible();
  await page.goto(`/#/community/${post.id}`);
  await expect(page.getByRole('heading', { level: 1, name: 'Post by <i>Eva</i> T.' })).toBeVisible();
  await expect(page.getByText(postText)).toBeVisible();
  await expect(page.locator('.comment-list')).toContainText(commentText);

  // The employer's list of applicants shows the worker's name and cover message as text.
  const cover = `<b>Ahoj</b><script>alert(6)</script> ${tag}`;
  const other = await signUpApi({ role: 'worker', age: 18, name: `<img src=x onerror=alert(7)>Jan ${tag}` });
  await applyApi(other, job, cover);
  await signInPage(page, employer);
  await page.goto(`/#/my-jobs/${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
  await expect(page.getByRole('article', { name: `<img src=x onerror=alert(7)>Jan ${tag}` })).toContainText(cover);
  await expect(page.getByRole('article', { name: '<i>Eva</i> T.' })).toBeVisible();

  // The moderator page shows reported text, reasons and names as text too.
  await reportThriceApi('post', post.id, `<b>Důvod</b><img src=x onerror=alert(8)> ${tag}`);
  const firm = await signUpApi({ role: 'employer', age: null, name: `<i>Firma</i> ${tag}` });
  await restAs(firm, 'POST', 'rpc/request_verification', { p_kind: 'company', p_company_name: `<b>Firma</b> ${tag}`,
                                                           p_ico: '25596641', p_website: `https://x.cz/<script>${tag}` });
  await signInPage(page, await makeModerator(await signUpApi({ role: 'worker', age: 30, name: `Mod ${tag}` })));
  await page.goto('/#/moderation');
  const request = page.getByRole('article', { name: `<i>Firma</i> ${tag}` });
  await expect(request).toContainText(`<b>Firma</b> ${tag}`);
  await expect(request.getByRole('link', { name: `https://x.cz/<script>${tag}` })).toBeVisible();
  await page.goto('/#/moderation/reports');
  const reported = page.getByRole('article').filter({ hasText: postText });
  await expect(reported).toContainText(`<b>Důvod</b><img src=x onerror=alert(8)> ${tag}`);

  expect(await page.evaluate(() => document.querySelectorAll('img[src="x"], main b, main script').length)).toBe(0);
  expect(dialogs).toEqual([]);
});

/** Problems with the width of the screen now open: sideways scroll, a button
 *  that sticks out of the viewport, or a squeezed header. */
function widthProblems(page) {
  return page.evaluate(() => {
    const out = [];
    const w = window.innerWidth;
    if (document.documentElement.scrollWidth > w) out.push(`page is ${document.documentElement.scrollWidth} px wide`);
    for (const b of document.querySelectorAll('button, [role="button"], a.button')) {
      const r = b.getBoundingClientRect();
      if (r.width === 0 || r.height === 0 || getComputedStyle(b).visibility === 'hidden') continue;
      if (r.left < -0.5 || r.right > w + 0.5) {
        const name = (b.textContent || b.getAttribute('aria-label') || '').trim().slice(0, 40);
        out.push(`button "${name}" spans ${Math.round(r.left)}–${Math.round(r.right)}`);
      }
    }
    // The header's controls stay on one line (a squeezed label wraps letter by letter).
    for (const b of document.querySelectorAll('.header-tools button, .header-tools a')) {
      const r = b.getBoundingClientRect();
      if (r.height > 48) out.push(`header control "${b.textContent.trim().slice(0, 20)}" is ${Math.round(r.height)} px tall`);
    }
    return out;
  });
}

test.describe('long Czech text on a phone', () => {
  test.use({ locale: 'cs-CZ', viewport: { width: 360, height: 740 } });

  test('no sideways scroll', async ({ page, tag }) => {
    const long = (n, word) => Array.from({ length: n }, (_, i) => word[i % word.length]).join('');
    const employer = await signUpApi({ role: 'employer', age: null, name: long(100, 'Žluťoučký') });
    const title = long(200 - tag.length, 'Příležitostnápráce') + tag;
    const job = await newJobApi(employer, { title, skills: long(80, 'dovednost'), description: long(400, 'Popisbezmezer') });
    const worker = await signUpApi({ role: 'worker', age: 16, name: long(100, 'Přemysloslav') });
    const conv = await acceptedApplication(employer, worker, job, `${long(300, 'Zprávabezmezer')} 777123456`);
    const post = await postWithComment(worker, employer, `${long(1000 - tag.length - 1, 'Příspěvekbezmezer')} ${tag}`,
                                       long(500, 'Komentářbezmezer'));
    const ids = { job: job.id, employer: employer.id, conv: conv.id, worker: worker.id, post: post.id };
    const moderator = await moderatorCase(worker, (n, what) => `${long(n - tag.length - 1, `Dlouhýtext${what}`)} ${tag}`);
    const users = { worker, employer, moderator };
    const problems = [];
    for (const [who, as, screens] of VISITS) {
      if (as) await signInPage(page, users[as]);
      for (const hash of screens.map((h) => fill(h, ids))) {
        // Find work is a global list that other tests add to: search for this test's job.
        await openScreen(page, hash === '#/jobs' ? `#/jobs?q=${tag}` : hash);
        if (as === 'moderator') await expect(page.locator('main .moderation')).toBeVisible();
        if (hash === '#/jobs') await expect(page.getByRole('heading', { name: title })).toBeVisible();
        for (const f of await widthProblems(page)) problems.push(`${who} ${hash}: ${f}`);
      }
    }
    expect(problems).toEqual([]);
  });
});

test('no serious accessibility problems', async ({ browser, tag }) => {
  test.setTimeout(240_000);
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const job = await newJobApi(employer, { title: `Hlídání psa ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eliška ${tag}` });
  const conv = await acceptedApplication(employer, worker, job);
  const post = await postWithComment(worker, employer, `Mám volno o víkendu ${tag}`, `Super ${tag}`);
  const ids = { job: job.id, employer: employer.id, conv: conv.id, worker: worker.id, post: post.id };
  const moderator = await moderatorCase(worker, (n, what) => `${what} ${tag}`);
  const users = { worker, employer, moderator };
  const problems = [];
  for (const theme of ['light', 'dark']) {
    const context = await browser.newContext({ bypassCSP: true, viewport: { width: 360, height: 740 }, locale: 'en-US' });
    await stubThirdParties(context);
    await context.addInitScript((t) => { try { localStorage.setItem('gv.theme', t); } catch {} }, theme);
    const page = await context.newPage();
    for (const [who, as, screens] of VISITS) {
      if (as) await signInPage(page, users[as]);
      for (const hash of screens.map((h) => fill(h, ids))) {
        await openScreen(page, hash);
        if (as === 'moderator') await expect(page.locator('main .moderation')).toBeVisible();
        await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
        for (const v of await axeCheck(page)) {
          const where = v.nodes.map((n) => n.target.join(' ')).slice(0, 3).join(', ');
          problems.push(`${theme}, ${who} ${hash}: ${v.id} (${v.impact}) at ${where}`);
        }
      }
    }
    await context.close();
  }
  expect(problems).toEqual([]);
});

// Its own context: the blocked attempts log CSP and Trusted Types errors on
// purpose, which the shared page fixture would count as failures.
test('csp is enforced', async ({ browser }) => {
  const context = await browser.newContext();
  await stubThirdParties(context);
  const page = await context.newPage();
  await page.addInitScript(() => document.addEventListener('securitypolicyviolation', (e) => {
    window.__violations = (window.__violations || []).concat(e.violatedDirective);
  }));
  await page.goto('/');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  // DevTools' own evaluate may run eval, so try it from a task of the page's own.
  const evalResult = await page.evaluate(() => new Promise((done) => setTimeout(() => {
    try { eval('1'); done('ran'); } catch { done('blocked'); }
  }, 0)));
  expect(evalResult).toBe('blocked');
  expect(await page.evaluate(() => new Promise((done) => setTimeout(() => {
    try { document.body.innerHTML = '<p>x</p>'; done('assigned'); } catch (e) { done(e.constructor.name); }
  }, 0)))).toBe('TypeError');
  // No script on the page can make its own Trusted Types policy, a 'default' one included.
  for (const name of ['default', 'anything']) {
    expect(await page.evaluate((n) => new Promise((done) => setTimeout(() => {
      try { trustedTypes.createPolicy(n, { createHTML: (x) => x }); done('created'); } catch (e) { done(e.constructor.name); }
    }, 0)), name)).toBe('TypeError');
  }
  // Both attempts were reported as policy violations, not silently ignored.
  const violations = await page.evaluate(() => window.__violations || []);
  expect(violations).toContain('require-trusted-types-for');
  expect(violations).toContain('trusted-types');
  await context.close();
});
