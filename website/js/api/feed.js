// The Community feed (ui-reference §5.21): posts from public_feed, newest first, plus the
// person's own posts hidden after reports (only they see those, flagged), their
// likes, comments with names, and writing, deleting and liking. Deleting is a
// soft delete the server makes final; likes are one row per post and person.
// Every write goes out as the account that was signed in when it started
// (asUser), never as one another tab signed in meanwhile.
import { rest, rpc, ApiError } from './http.js';
import { getSession } from './auth.js';

const PAGE = 20;
const POST_COLUMNS = 'id,author_id,body,hidden,created_at,updated_at';
const COMMENT_COLUMNS = 'id,post_id,author_id,body,hidden,created_at';
const PEOPLE_COLUMNS = 'id,role,display_name,avatar_color';

const rows = (r) => (r && Array.isArray(r.data) ? r.data : []);
const myId = () => { const s = getSession(); return s ? s.user.id : null; };

function me() {
  const id = myId();
  if (!id) throw new ApiError({ status: 401, message: 'signed out' });
  return id;
}

/** A PATCH that RLS let through to no row changed nothing: say so. */
function changed(r) {
  if (!rows(r)[0]) throw new ApiError({ status: 403, message: 'not changed' });
}

/** people(ids) -> Map id -> {role, display_name, avatar_color} (profiles the viewer may read). */
async function people(ids, signal) {
  const list = [...new Set(ids.filter(Boolean))];
  if (!list.length) return new Map();
  const r = await rest('GET', 'profiles', { query: { select: PEOPLE_COLUMNS, id: `in.(${list.join(',')})` }, signal });
  return new Map(rows(r).map((p) => [p.id, p]));
}

/** My own posts hidden after reports, between two times (either may be missing). */
async function myHiddenPosts({ from, before, signal }) {
  const query = { select: POST_COLUMNS, author_id: `eq.${myId()}`, hidden: 'is.true', deleted: 'is.false',
                  order: 'created_at.desc,id.desc' };
  const created = [from ? `gte.${from}` : null, before ? `lt.${before}` : null].filter(Boolean);
  if (created.length === 1) query.created_at = created[0];
  // Two bounds on one column: PostgREST takes them through `and`.
  if (created.length === 2) query.and = `(created_at.gte.${from},created_at.lt.${before})`;
  return rows(await rest('GET', 'posts', { query, signal }));
}

async function myLikes(postIds, signal) {
  if (!postIds.length) return new Set();
  const r = await rest('GET', 'post_likes', {
    query: { select: 'post_id', user_id: `eq.${myId()}`, post_id: `in.(${postIds.join(',')})`, deleted: 'is.false' },
    signal,
  });
  return new Set(rows(r).map((l) => l.post_id));
}

/** Adds author_role, liked and hidden, and fills in my name on my own hidden rows. */
async function decorate(list, signal) {
  const [who, liked] = await Promise.all([
    people(list.map((p) => p.author_id), signal),
    myId() ? myLikes(list.map((p) => p.id), signal) : new Set(),
  ]);
  return list.map((p) => {
    const a = who.get(p.author_id) || {};
    return {
      ...p,
      author_name: p.author_name ?? a.display_name ?? '',
      author_avatar_color: p.author_avatar_color ?? a.avatar_color ?? null,
      author_role: a.role || null,
      like_count: Number(p.like_count) || 0,
      comment_count: Number(p.comment_count) || 0,
      hidden: !!p.hidden,
      liked: liked.has(p.id),
    };
  });
}

const newestFirst = (a, b) => (a.created_at < b.created_at ? 1 : a.created_at > b.created_at ? -1
  : a.id < b.id ? 1 : a.id > b.id ? -1 : 0);

/**
 * posts({before?, limit = 20}) -> FeedPost[], newest first: public_feed rows plus,
 * signed in, my own hidden posts from the same stretch of time (flagged hidden).
 * FeedPost: {id, author_id, author_name, author_avatar_color, author_role, body,
 * created_at, like_count, comment_count, liked, hidden}. `hasMore` is set on the
 * array when the server had a full page.
 */
export async function posts({ before, limit = PAGE, signal } = {}) {
  const query = { select: '*', order: 'created_at.desc,id.desc', limit: String(limit) };
  if (before) query.created_at = `lt.${before}`;
  const page = rows(await rest('GET', 'public_feed', { query, signal }));
  const full = page.length >= limit;
  let list = page;
  if (myId()) {
    const from = full ? page[page.length - 1].created_at : null;
    const own = await myHiddenPosts({ from, before, signal });
    const seen = new Set(page.map((p) => p.id));
    list = page.concat(own.filter((p) => !seen.has(p.id))).sort(newestFirst);
  }
  const out = await decorate(list, signal);
  out.hasMore = full;
  return out;
}

/** getPost(id) -> FeedPost | null (deleted, hidden from me, blocked or missing). */
export async function getPost(id, { signal } = {}) {
  let row = rows(await rest('GET', 'public_feed', { query: { select: '*', id: `eq.${id}` }, signal }))[0];
  if (!row && myId()) {
    row = rows(await rest('GET', 'posts', {
      query: { select: POST_COLUMNS, id: `eq.${id}`, author_id: `eq.${myId()}`, deleted: 'is.false' }, signal }))[0];
  }
  if (!row) return null;
  return (await decorate([row], signal))[0];
}

/**
 * comments(postId) -> [{id, post_id, author_id, author_name ('' when unreadable),
 * author_avatar_color, author_role, body, hidden, created_at}], oldest first.
 */
export async function comments(postId, { signal } = {}) {
  const list = rows(await rest('GET', 'post_comments', {
    query: { select: COMMENT_COLUMNS, post_id: `eq.${postId}`, deleted: 'is.false', order: 'created_at.asc,id.asc' },
    signal,
  }));
  const who = await people(list.map((c) => c.author_id), signal);
  // A profile the caller can't read (someone under 18) still has a name and
  // colour on their comments (rpc/comment_authors, 20261228000600_abuse_followups.sql).
  if (list.some((c) => c.author_id && !who.has(c.author_id))) {
    let named = [];
    try { named = await rpc('comment_authors', { p_post: postId }, { signal }); } catch (err) {
      if (err && err.name === 'AbortError') throw err;
    }
    for (const n of Array.isArray(named) ? named : []) {
      if (n && n.id && !who.has(n.id)) who.set(n.id, { display_name: n.display_name, avatar_color: n.avatar_color });
    }
  }
  return list.map((c) => {
    const a = who.get(c.author_id) || {};
    return { ...c, author_name: a.display_name || '', author_avatar_color: a.avatar_color || null,
             author_role: a.role || null, hidden: !!c.hidden };
  });
}

/** createPost(body) -> the new posts row. */
export async function createPost(body) {
  const id = me();
  return rows(await rest('POST', 'posts', { body: { body }, prefer: 'return=representation', asUser: id }))[0] || null;
}

/** deletePost(id): a soft delete (the server scrubs the text). */
export async function deletePost(id) {
  const asUser = me();
  changed(await rest('PATCH', 'posts', {
    query: { id: `eq.${id}` }, body: { deleted: true }, prefer: 'return=representation', asUser }));
}

/** comment(postId, body) -> the new post_comments row. */
export async function comment(postId, body) {
  const asUser = me();
  return rows(await rest('POST', 'post_comments', {
    body: { post_id: postId, body }, prefer: 'return=representation', asUser }))[0] || null;
}

/** deleteComment(id): a soft delete. */
export async function deleteComment(id) {
  const asUser = me();
  changed(await rest('PATCH', 'post_comments', {
    query: { id: `eq.${id}` }, body: { deleted: true }, prefer: 'return=representation', asUser }));
}

/** setLike(postId, liked): one row per post and person; `deleted` is the switch. */
export async function setLike(postId, liked) {
  const id = me();
  await rest('POST', 'post_likes?on_conflict=post_id,user_id', {
    body: { post_id: postId, user_id: id, deleted: !liked }, prefer: 'resolution=merge-duplicates,return=minimal', asUser: id,
  });
}
