// api/feed.js: the Community feed, comments, likes and your own rows.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { posts, getPost, comments, createPost, deletePost, comment, deleteComment, setLike }
  from '../../../website/js/api/feed.js';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '33333333-3333-4333-8333-333333333333';
const P1 = '44444444-4444-4444-8444-444444444444';
const P2 = '55555555-5555-4555-8555-555555555555';
const P3 = '66666666-6666-4666-8666-666666666666';
const C1 = '77777777-7777-4777-8777-777777777777';

let calls = [];
let routes = [];
const on = (method, prefix, status, body) => routes.push({ method, prefix, status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));
const sent = (method, prefix) => calls.filter((c) => c.method === method && path(c).startsWith(prefix));

function signIn() {
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
}

beforeEach(async () => {
  calls = [];
  routes = [];
  globalThis.fetch = async (url, init = {}) => {
    const c = { url: String(url), method: init.method || 'GET', headers: init.headers || {},
                body: init.body ? JSON.parse(init.body) : undefined };
    calls.push(c);
    const r = routes.find((x) => x.method === c.method && path(c).startsWith(x.prefix));
    if (!r) return new Response('[]', { status: 200 });
    const body = typeof r.body === 'function' ? r.body(c) : r.body;
    return new Response(body === undefined ? '' : JSON.stringify(body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
});

const feedRow = (id, author, at, extra = {}) => ({ id, author_id: author, author_name: `N-${author.slice(0, 2)}`,
  author_avatar_color: '#123456', body: `b-${id.slice(0, 2)}`, created_at: at, updated_at: at,
  like_count: 0, comment_count: 0, ...extra });

test('signed out: the newest 20 from public_feed, with the authors\' roles', async () => {
  on('GET', '/rest/v1/public_feed', 200, [feedRow(P1, OTHER, '2026-12-07T10:00:00Z')]);
  on('GET', '/rest/v1/profiles', 200, [{ id: OTHER, role: 'employer' }]);
  const list = await posts();
  assert.equal(path(sent('GET', '/rest/v1/public_feed')[0]),
    '/rest/v1/public_feed?select=*&order=created_at.desc,id.desc&limit=20');
  assert.equal(path(sent('GET', '/rest/v1/profiles')[0]), `/rest/v1/profiles?select=id,role,display_name,avatar_color&id=in.(${OTHER})`);
  assert.equal(list.length, 1);
  assert.equal(list[0].author_role, 'employer');
  assert.equal(list[0].liked, false);
  assert.equal(list[0].hidden, false);
  // No own rows or likes are asked for signed out.
  assert.equal(sent('GET', '/rest/v1/posts').length, 0);
  assert.equal(sent('GET', '/rest/v1/post_likes').length, 0);
});

test('signed in: my likes, and my own hidden posts merged in by time, flagged', async () => {
  signIn();
  on('GET', '/rest/v1/public_feed', 200, [
    feedRow(P1, OTHER, '2026-12-07T10:00:00Z', { like_count: 2 }),
    feedRow(P3, OTHER, '2026-12-07T08:00:00Z'),
  ]);
  on('GET', '/rest/v1/posts', 200, [{ id: P2, author_id: ME, body: 'mine', created_at: '2026-12-07T09:00:00Z',
                                      updated_at: '2026-12-07T09:00:00Z', hidden: true }]);
  on('GET', '/rest/v1/post_likes', 200, [{ post_id: P1 }]);
  on('GET', '/rest/v1/profiles', 200, [{ id: OTHER, role: 'worker' }, { id: ME, role: 'worker',
                                        display_name: 'Já', avatar_color: '#abcdef' }]);
  const list = await posts({ limit: 2 });
  assert.deepEqual(list.map((p) => p.id), [P1, P2, P3]);
  assert.equal(list[0].liked, true);
  assert.equal(list[2].liked, false);
  assert.equal(list[1].hidden, true);
  assert.equal(list[1].author_name, 'Já');
  assert.equal(list[1].like_count, 0);
  // Own hidden posts only within the page's time window.
  const own = path(sent('GET', '/rest/v1/posts')[0]);
  assert.match(own, new RegExp(`author_id=eq\\.${ME}`));
  assert.match(own, /hidden=is\.true/);
  assert.match(own, /deleted=is\.false/);
  assert.match(own, /created_at=gte\.2026-12-07T08:00:00Z/);
  assert.match(path(sent('GET', '/rest/v1/post_likes')[0]), new RegExp(`user_id=eq\\.${ME}.*deleted=is\\.false`));
});

test('the next page asks for posts older than the last one', async () => {
  on('GET', '/rest/v1/public_feed', 200, []);
  await posts({ before: '2026-12-07T08:00:00Z' });
  assert.match(path(sent('GET', '/rest/v1/public_feed')[0]), /created_at=lt\.2026-12-07T08:00:00Z/);
});

test('getPost: from public_feed, else my own hidden post, else null', async () => {
  signIn();
  on('GET', '/rest/v1/public_feed', 200, []);
  on('GET', '/rest/v1/posts', 200, []);
  assert.equal(await getPost(P1), null);
  routes = [];
  on('GET', '/rest/v1/public_feed', 200, [feedRow(P1, OTHER, '2026-12-07T10:00:00Z')]);
  on('GET', '/rest/v1/profiles', 200, [{ id: OTHER, role: 'worker' }]);
  assert.equal((await getPost(P1)).id, P1);
});

test('comments: oldest first with names, my hidden ones flagged', async () => {
  signIn();
  on('GET', '/rest/v1/post_comments', 200, [
    { id: C1, post_id: P1, author_id: OTHER, body: 'Super', created_at: '2026-12-07T10:00:00Z', hidden: false },
    { id: P2, post_id: P1, author_id: ME, body: 'Mine', created_at: '2026-12-07T11:00:00Z', hidden: true },
  ]);
  on('GET', '/rest/v1/profiles', 200, [{ id: OTHER, display_name: 'Ota', avatar_color: '#111111', role: 'worker' }]);
  const list = await comments(P1);
  const q = path(sent('GET', '/rest/v1/post_comments')[0]);
  assert.match(q, new RegExp(`post_id=eq\\.${P1}`));
  assert.match(q, /deleted=is\.false/);
  assert.match(q, /order=created_at\.asc/);
  assert.equal(list[0].author_name, 'Ota');
  assert.equal(list[1].hidden, true);
  // A name that can't be read stays empty (the screen says "Former member").
  assert.equal(list[1].author_name, '');
});

test('a comment author whose profile is hidden keeps a name through rpc/comment_authors', async () => {
  signIn();
  on('GET', '/rest/v1/post_comments', 200, [
    { id: C1, post_id: P1, author_id: OTHER, body: 'Hi', created_at: '2026-12-07T10:00:00Z', hidden: false },
    { id: P2, post_id: P1, author_id: P3, body: 'Ja', created_at: '2026-12-07T11:00:00Z', hidden: false },
  ]);
  on('GET', '/rest/v1/profiles', 200, [{ id: OTHER, display_name: 'Ota', avatar_color: '#111111', role: 'worker' }]);
  on('POST', '/rest/v1/rpc/comment_authors', 200, [{ id: P3, display_name: 'Cyril K.', avatar_color: '#222222' },
                                                   { id: OTHER, display_name: 'Jiny', avatar_color: '#333333' }]);
  const list = await comments(P1);
  assert.deepEqual(sent('POST', '/rest/v1/rpc/comment_authors')[0].body, { p_post: P1 });
  assert.equal(list[0].author_name, 'Ota');
  assert.equal(list[0].author_role, 'worker');
  assert.equal(list[1].author_name, 'Cyril K.');
  assert.equal(list[1].author_avatar_color, '#222222');
  assert.equal(list[1].author_role, null);
});

test('createPost, comment, delete and like send the right rows', async () => {
  signIn();
  on('POST', '/rest/v1/posts', 201, [{ id: P1, body: 'Ahoj', author_id: ME, created_at: 'x' }]);
  on('POST', '/rest/v1/post_comments', 201, [{ id: C1, post_id: P1, body: 'Super' }]);
  on('PATCH', '/rest/v1/posts', 200, [{ id: P1 }]);
  on('PATCH', '/rest/v1/post_comments', 200, [{ id: C1 }]);
  assert.equal((await createPost('Ahoj')).id, P1);
  assert.deepEqual(sent('POST', '/rest/v1/posts')[0].body, { body: 'Ahoj' });
  assert.equal((await comment(P1, 'Super')).id, C1);
  assert.deepEqual(sent('POST', '/rest/v1/post_comments')[0].body, { post_id: P1, body: 'Super' });
  await deletePost(P1);
  const dp = sent('PATCH', '/rest/v1/posts')[0];
  assert.equal(path(dp), `/rest/v1/posts?id=eq.${P1}`);
  assert.deepEqual(dp.body, { deleted: true });
  await deleteComment(C1);
  assert.deepEqual(sent('PATCH', '/rest/v1/post_comments')[0].body, { deleted: true });
  await setLike(P1, true);
  await setLike(P1, false);
  const likes = sent('POST', '/rest/v1/post_likes');
  assert.equal(path(likes[0]), '/rest/v1/post_likes?on_conflict=post_id,user_id');
  assert.deepEqual(likes[0].body, { post_id: P1, user_id: ME, deleted: false });
  assert.deepEqual(likes[1].body, { post_id: P1, user_id: ME, deleted: true });
  assert.match(likes[0].headers.Prefer || likes[0].headers.prefer, /resolution=merge-duplicates/);
});

test('a delete that changed no row is an error', async () => {
  signIn();
  on('PATCH', '/rest/v1/posts', 200, []);
  await assert.rejects(deletePost(P1), (e) => e.status === 403);
});

test('writing needs a session', async () => {
  await assert.rejects(createPost('x'), (e) => e.status === 401);
  await assert.rejects(setLike(P1, true), (e) => e.status === 401);
});
