// The signed-in person's profile (role, age) is used for role checks and the chat's
// youth-safety wording. It must always be the account signed in now: after a
// switch to another account whose profile can't be loaded, nothing may fall back to
// the previous account's, and a signed-in person is never sent to Sign in.
import { test, expect, signUpApi, signInPage, newJobApi, applyApi, conversationApi, messageApi,
         toStoredSession } from './fixtures.mjs';

const NOTE_ADULT = "You're chatting with someone under 18.";
const NOTE_MINOR = "You're chatting with an adult.";
const NOTE_UNKNOWN = 'One of you is under 18.';
const RETRY_TITLE = "This page couldn't be loaded. Please try again.";

async function minorChat(tag) {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const minor = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  const job = await newJobApi(employer, { title: `Hlidani ${tag}` });
  await applyApi(minor, job);
  const conv = await conversationApi(minor, employer, job);
  await messageApi(employer, conv, 'text me on +420 777 123 456');
  return { employer, minor, conv };
}

const detailsDown = (page) => page.route('**/rest/v1/private_details**',
  (r) => r.fulfill({ status: 503, contentType: 'application/json', body: '{}' }));

test("an account switched in another tab never gets the previous account's adult wording", async ({ page, tag }) => {
  const { minor, conv } = await minorChat(tag);
  const adult = await signUpApi({ role: 'worker', age: 30, name: `Adam ${tag}` });
  await signInPage(page, adult);
  await expect.poll(() => page.evaluate(() => window.__gv && window.__gv.seenUser)).toBe(adult.id);
  await detailsDown(page);
  // A second tab signs in as the 16-year-old.
  const other = await page.context().newPage();
  await other.goto('/#/privacy');
  await other.evaluate((v) => localStorage.setItem('gv.session', v), JSON.stringify(toStoredSession(minor.session)));
  await expect.poll(() => page.evaluate(() => window.__gv.seenUser)).toBe(minor.id);
  await page.evaluate((h) => { location.hash = h; }, `#/messages/${conv.id}`);
  await expect(page.getByText('text me on').first()).toBeVisible();
  await expect(page.getByText(NOTE_UNKNOWN)).toBeVisible();
  await expect(page.getByText(NOTE_ADULT)).toHaveCount(0);
  // Once the profile loads, the minor gets the minor's wording.
  await page.unroute('**/rest/v1/private_details**');
  await page.reload();
  await expect(page.getByText(NOTE_MINOR)).toBeVisible();
  await other.close();
});

test("after a switch, a role's screen never uses the previous account's role", async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
  const worker = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
  await signInPage(page, employer);
  await expect.poll(() => page.evaluate(() => window.__gv && window.__gv.seenUser)).toBe(employer.id);
  await detailsDown(page);
  await page.evaluate((v) => {
    localStorage.setItem('gv.session', v);
    window.dispatchEvent(new StorageEvent('storage', { key: 'gv.session' }));
  }, JSON.stringify(toStoredSession(worker.session)));
  await expect.poll(() => page.evaluate(() => window.__gv.seenUser)).toBe(worker.id);
  await page.evaluate(() => { location.hash = '#/saved'; });
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  await expect(page.getByText('This page is for people looking for work')).toHaveCount(0);
  await expect(page).toHaveURL(/#\/saved$/);
  // Try again loads the profile and shows the screen.
  await page.unroute('**/rest/v1/private_details**');
  await page.getByRole('button', { name: 'Try again' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Saved jobs' })).toBeVisible();
});

test("a signed-in person whose profile can't be loaded is not sent to Sign in", async ({ page, tag }) => {
  const { minor, conv } = await minorChat(tag);
  await detailsDown(page);
  await signInPage(page, minor);
  await page.goto(`/#/messages/${conv.id}`);
  await expect(page.getByText('text me on').first()).toBeVisible();
  await expect(page.getByText(NOTE_UNKNOWN)).toBeVisible();
  await expect(page.getByText(NOTE_ADULT)).toHaveCount(0);
  await expect(page).toHaveURL(new RegExp(`#/messages/${conv.id}$`));
  await page.evaluate(() => { location.hash = '#/applications'; });
  await expect(page.getByRole('heading', { level: 1, name: RETRY_TITLE })).toBeVisible();
  await expect(page).toHaveURL(/#\/applications$/);
});
