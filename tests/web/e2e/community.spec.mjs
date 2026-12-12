// The Community feed (docs/web/ui-reference.md §5.21): posts, comments, likes, reports,
// deleting your own, blocking an author, and the read-only view signed out.
import { test, expect, signUpApi, signInPage, postApi, commentApi, newJobApi, serviceRest, stubThirdParties }
  from './fixtures.mjs';

const postCard = (page, text) => page.getByRole('article').filter({ has: page.locator('.post-body', { hasText: text }) });

/** A second person in their own browser context. */
async function otherPage(browser, user) {
  const context = await browser.newContext({ viewport: { width: 360, height: 740 }, locale: 'en-US' });
  await stubThirdParties(context);
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await signInPage(page, user);
  return { page, context, errors };
}

test.describe('the author waits for the bell', () => {
  test.use({ clock: true });

  test('post, comment, like and report', async ({ page, browser, tag }) => {
    const author = await signUpApi({ role: 'worker', age: 17, name: `Eva ${tag}` });
    const reader = await signUpApi({ role: 'employer', age: null, name: `Firma ${tag}` });
    const text = `Mám volno o víkendu ${tag}`;

    await signInPage(page, author);
    await page.goto('/#/community');
    await expect(page.getByRole('heading', { level: 1, name: 'Community' })).toBeVisible();
    const box = page.getByRole('textbox', { name: 'Write a post' });
    await expect(box).toHaveAttribute('placeholder', "Say when you're free, ask a question or share a tip");
    await box.fill(text);
    await page.getByRole('button', { name: 'Post', exact: true }).click();
    await expect(page.locator('.toast', { hasText: 'Posted to Community' })).toBeVisible();
    await expect(box).toHaveValue('');
    await expect(postCard(page, text)).toBeVisible();
    await expect(postCard(page, text)).toContainText('Worker ·');
    const bell = page.getByRole('link', { name: /^Notifications, \d+ unread$/ });
    await expect(bell).toHaveAccessibleName('Notifications, 0 unread');

    // The second person likes, comments on and reports the post.
    const other = await otherPage(browser, reader);
    await other.page.goto('/#/community');
    const card = postCard(other.page, text);
    await expect(card).toBeVisible();
    await expect(other.page.getByRole('textbox', { name: 'Write a post' }))
      .toHaveAttribute('placeholder', 'Announce upcoming work, thank your helpers or share news');
    await expect(card.getByRole('button', { name: 'Like', exact: true })).toHaveAttribute('aria-pressed', 'false');
    await card.getByRole('button', { name: 'Like', exact: true }).click();
    // One fixed name with a pressed state, so a screen reader hears "Like, pressed" (never "Unlike, pressed").
    await expect(card.getByRole('button', { name: 'Like', exact: true })).toHaveAttribute('aria-pressed', 'true');
    await expect(card.getByRole('button', { name: /unlike/i })).toHaveCount(0);
    await expect(card.locator('.like-count')).toHaveText('1 like');

    await card.getByRole('button', { name: /^Show comments/ }).click();
    await expect(card.getByText('No comments yet.')).toBeVisible();
    await card.getByRole('textbox', { name: 'Write a comment' }).fill('Super');
    await card.getByRole('button', { name: 'Reply' }).click();
    await expect(other.page.locator('.toast', { hasText: 'Comment added' })).toBeVisible();
    await expect(card.locator('.comment-list')).toContainText('Super');
    await expect(card.locator('.comment-list')).toContainText(`Firma ${tag}`);

    await card.getByRole('button', { name: 'More actions' }).click();
    await card.getByRole('button', { name: 'Report', exact: true }).click();
    // Under 18, the author's profile is private: others see "Eva T.".
    const dialog = other.page.getByRole('dialog', { name: 'Report the post by Eva T.' });
    await dialog.getByText('Inappropriate or offensive').click();
    await dialog.getByRole('button', { name: 'Send report' }).click();
    await expect(dialog).toBeHidden();
    await expect(other.page.locator('.toast', { hasText: "Your report went to Gigvanta's moderators" })).toBeVisible();
    await card.getByRole('button', { name: 'More actions' }).click();
    await expect(card.getByRole('button', { name: 'Reported', exact: true })).toBeVisible();
    // Reloaded, the report, the like and the comment count are remembered.
    await other.page.reload();
    await expect(card.getByRole('button', { name: 'Like', exact: true })).toHaveAttribute('aria-pressed', 'true');
    await expect(card.getByRole('button', { name: /^Show comments \(1\)$/ })).toBeVisible();
    await card.getByRole('button', { name: 'More actions' }).click();
    await expect(card.getByRole('button', { name: 'Reported', exact: true })).toBeVisible();
    expect(other.errors).toEqual([]);
    await other.context.close();

    // The author's bell counts the comment within a minute.
    await page.clock.fastForward('01:01');
    await expect(bell).toHaveAccessibleName('Notifications, 1 unread');

    // Too long a post stays in the box with the reason.
    await box.fill('x'.repeat(1001));
    await page.getByRole('button', { name: 'Post', exact: true }).click();
    await expect(page.getByText('Posts can be up to 1000 characters.')).toBeVisible();
    await expect(box).toHaveAttribute('aria-invalid', 'true');
    await expect(box).toHaveValue('x'.repeat(1001));
  });
});

test('signed out the feed is read-only, with one-post pages', async ({ page, tag }) => {
  const author = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const commenter = await signUpApi({ role: 'worker', age: 18, name: `Petr ${tag}` });
  const post = await postApi(author, `Hledáme pomoc na zahradě ${tag}`);
  await commentApi(commenter, post, `Rád pomůžu ${tag}`);

  await page.goto('/#/community');
  await expect(page.getByRole('heading', { level: 1, name: 'Community' })).toBeVisible();
  await expect(page.getByRole('textbox', { name: 'Write a post' })).toHaveCount(0);
  await expect(page.getByRole('link', { name: 'Sign in to post' })).toHaveAttribute('href', '#/sign-in?next=%23%2Fcommunity');
  await expect(page.getByRole('heading', { name: 'House rules' })).toBeVisible();
  // Signed out, this very post is readable, so the rules must not say "signed in only".
  await expect(page.getByText('Anyone can read what you post here, even without an account.', { exact: false })).toBeVisible();
  const card = postCard(page, tag);
  await expect(card).toContainText('Employer ·');
  await expect(card.getByRole('button', { name: /like/i })).toHaveCount(0);
  await expect(card.getByRole('button', { name: 'More actions' })).toHaveCount(0);

  // The time links to the post's own page, which shows its comments.
  await card.locator('.post-time a').click();
  await expect(page).toHaveURL(new RegExp(`#/community/${post.id}$`));
  await expect(page.getByRole('heading', { level: 1 })).toContainText(`Rodina ${tag}`);
  await expect(page.locator('.comment-list')).toContainText(`Rád pomůžu ${tag}`);
  await expect(page.getByRole('textbox', { name: 'Write a comment' })).toHaveCount(0);
  await expect(page.getByRole('link', { name: 'Back to Community' })).toBeVisible();

  await page.goto('/#/community/00000000-0000-4000-8000-000000000000');
  await expect(page.getByRole('heading', { level: 1, name: 'This post is no longer available' })).toBeVisible();
  await expect(page.getByText('The person who wrote it may have deleted it, or it has been hidden.')).toBeVisible();
});

test('delete your own post and comment, and unlike', async ({ page, tag }) => {
  const me = await signUpApi({ role: 'worker', age: 16, name: `Jana ${tag}` });
  const other = await signUpApi({ role: 'worker', age: 19, name: `Ota ${tag}` });
  const mine = await postApi(me, `Můj příspěvek ${tag}`);
  const theirs = await postApi(other, `Cizí příspěvek ${tag}`);
  await commentApi(me, theirs, `Můj komentář ${tag}`);
  await commentApi(other, theirs, `Jejich komentář ${tag}`);

  await signInPage(page, me);
  await page.goto(`/#/community/${theirs.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Post by Ota ${tag}` })).toBeVisible();
  const card = page.getByRole('article').first();
  await card.getByRole('button', { name: 'Like', exact: true }).click();
  await expect(card.locator('.like-count')).toHaveText('1 like');
  await card.getByRole('button', { name: 'Like', exact: true }).click();
  await expect(card.locator('.like-count')).toHaveText('0 likes');
  await expect(card.getByRole('button', { name: 'Like', exact: true })).toHaveAttribute('aria-pressed', 'false');
  await expect(card.getByRole('button', { name: 'Like', exact: true })).toBeFocused();

  // Own comment: Delete. Theirs: Report.
  const ownComment = page.locator('.comment').filter({ hasText: `Můj komentář ${tag}` });
  const theirComment = page.locator('.comment').filter({ hasText: `Jejich komentář ${tag}` });
  await expect(theirComment.getByRole('button', { name: 'Report', exact: false })).toBeVisible();
  await expect(theirComment.getByRole('button', { name: /Delete/ })).toHaveCount(0);
  await ownComment.getByRole('button', { name: /Delete/ }).click();
  const dlg = page.getByRole('dialog', { name: 'Delete this comment?' });
  await expect(dlg).toContainText('It will be removed from the post.');
  await dlg.getByRole('button', { name: 'Delete' }).click();
  await expect(page.locator('.comment').filter({ hasText: `Můj komentář ${tag}` })).toHaveCount(0);
  await expect(card.getByRole('button', { name: /^Hide comments/ })).toBeVisible();

  await page.goto(`/#/community/${mine.id}`);
  // Under 18, so private from the start: "Jana T.".
  await expect(page.getByRole('heading', { level: 1, name: 'Post by Jana T.' })).toBeFocused();
  const own = page.getByRole('article').first();
  await own.getByRole('button', { name: 'More actions' }).click();
  await expect(own.getByRole('button', { name: 'Report', exact: true })).toHaveCount(0);
  await own.getByRole('button', { name: 'Delete', exact: true }).click();
  const del = page.getByRole('dialog', { name: 'Delete this post?' });
  await expect(del).toContainText('It will be removed from the community feed.');
  await del.getByRole('button', { name: 'Delete' }).click();
  await expect(page).toHaveURL(/#\/community$/);
  await expect(page.locator('.toast', { hasText: 'Post deleted' })).toBeVisible();
  await expect(postCard(page, `Můj příspěvek ${tag}`)).toHaveCount(0);
  const rows = await serviceRest('GET', `posts?select=deleted,body&id=eq.${mine.id}`);
  expect(rows[0].deleted).toBe(true);
});

test("links to the page you are on leave what you typed alone", async ({ page, tag }) => {
  const me = await signUpApi({ role: 'worker', age: 20, name: `Anna ${tag}` });
  const author = await signUpApi({ role: 'employer', age: null, name: `Bara ${tag}` });
  const post = await postApi(author, `Hledám pomoc ${tag}`);
  await commentApi(author, post, `První komentář ${tag}`);

  await signInPage(page, me);
  await page.goto(`/#/community/${post.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Post by Bara ${tag}` })).toBeVisible();
  const box = page.getByRole('textbox', { name: 'Write a comment' });
  await box.fill('My half-written comment');
  // The post's time links to this very page.
  const time = page.locator(`main .post-time a[href="#/community/${post.id}"]`);
  await time.click();
  await expect(page).toHaveURL(new RegExp(`#/community/${post.id}$`));
  await page.waitForTimeout(300);
  await expect(box).toHaveValue('My half-written comment');
  await expect(box).toBeAttached();

  // On the employer's profile, the name on each of their job cards links to that
  // same profile: nothing is drawn again and focus stays on the link.
  await newJobApi(author);
  await page.goto(`/#/profile/${author.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Bara ${tag}` })).toBeVisible();
  const self = page.locator(`main .job-card a[href="#/profile/${author.id}"]`).first();
  await expect(self).toBeVisible();
  await self.focus();
  await self.click();
  await page.waitForTimeout(300);
  await expect(self).toBeFocused();
});

test('blocking an author hides their posts, and your own hidden post is flagged', async ({ page, tag }) => {
  const me = await signUpApi({ role: 'worker', age: 17, name: `Klára ${tag}` });
  const pest = await signUpApi({ role: 'worker', age: 20, name: `Otravný ${tag}` });
  await postApi(pest, `Otravný příspěvek ${tag}`);
  const hidden = await postApi(me, `Skrytý příspěvek ${tag}`);
  await serviceRest('PATCH', `posts?id=eq.${hidden.id}`, { hidden: true });

  await signInPage(page, me);
  await page.goto('/#/community');
  await expect(page.getByRole('heading', { level: 1, name: 'Community' })).toBeVisible();
  const mine = postCard(page, `Skrytý příspěvek ${tag}`);
  await expect(mine).toContainText('Hidden after reports. Only you can see it until a moderator has reviewed it.');

  const card = postCard(page, `Otravný příspěvek ${tag}`);
  await card.getByRole('button', { name: 'More actions' }).click();
  await card.getByRole('button', { name: `Block Otravný ${tag}` }).click();
  const dlg = page.getByRole('dialog', { name: `Block Otravný ${tag}?` });
  await expect(dlg).toContainText("You won't see their posts, jobs or messages");
  await dlg.getByRole('button', { name: 'Block' }).click();
  await expect(page.locator('.toast', { hasText: `Blocked Otravný ${tag}.` })).toBeVisible();
  await expect(postCard(page, `Otravný příspěvek ${tag}`)).toHaveCount(0);
  await page.reload();
  await expect(postCard(page, `Skrytý příspěvek ${tag}`)).toBeVisible();
  await expect(postCard(page, `Otravný příspěvek ${tag}`)).toHaveCount(0);
});

test.describe('in czech', () => {
  test.use({ locale: 'cs-CZ' });

  test('the feed speaks czech', async ({ page, tag }) => {
    const me = await signUpApi({ role: 'worker', age: 16, name: `Eva ${tag}` });
    await postApi(me, `Ahoj ${tag}`);
    await signInPage(page, me);
    await page.goto('/#/community');
    await expect(page.getByRole('heading', { level: 1, name: 'Komunita' })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Pravidla' })).toBeVisible();
    await expect(postCard(page, `Ahoj ${tag}`)).toContainText('Brigádník ·');
  });
});
