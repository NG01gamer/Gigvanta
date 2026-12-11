// The Community feed (#/community and #/community/<id>, ui-reference §5.21). Anyone can
// read it; signed in, people post, comment, like, report others' posts and
// comments, delete their own and block an author. A post hidden after reports
// stays visible to its author only, with a note. An admin can also delete other
// people's posts and comments, with a reason their author is told.
import { el, mount, clear } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, navigate } from '../core/router.js';
import { relativeTime } from '../core/format.js';
import { postBody, commentBody } from '../core/validate.js';
import { errorMessage } from '../core/refusals.js';
import { getMe } from '../core/store.js';
import { getSession } from '../api/auth.js';
import * as feed from '../api/feed.js';
import { myReportedIds } from '../api/reports.js';
import { avatar } from '../ui/avatar.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { openDialog } from '../ui/dialog.js';
import { openReportDialog } from '../ui/reportDialog.js';
import { openBlockDialog } from '../ui/blockDialog.js';
import { actionMenu } from '../ui/actionMenu.js';
import { confirmModeration } from '../ui/modDialog.js';
import { adminDeletePost, adminDeleteComment } from '../api/moderation.js';

const PAGE = 20;
let seq = 0;

const quiet = (p, fallback) => p.catch((err) => {
  if (err && err.name === 'AbortError') throw err;
  console.warn('could not load', err);
  return fallback;
});

const nameOf = (name) => name || t('feed.formerMember');
const refusal = (err, ctx) => { const m = errorMessage(err, ctx); return t(m.key, m.params); };

/** What every post card needs to know about the person looking. */
async function viewer(signal) {
  const s = getSession();
  const me = s ? getMe() : null;
  const [posts, comments] = s ? await Promise.all([
    quiet(myReportedIds('post', { signal }), new Set()),
    quiet(myReportedIds('comment', { signal }), new Set()),
  ]) : [new Set(), new Set()];
  return { signedIn: !!s, myId: s ? s.user.id : null, me, admin: !!(me && me.isAdmin),
           reported: { post: posts, comment: comments } };
}

/** The author line: avatar, name (a profile link when known), "Worker · 2 h ago" with a link to the post. */
function byline(item, { postLink } = {}) {
  const name = nameOf(item.author_name);
  const when = el('time', { attrs: { datetime: item.created_at } }, relativeTime(item.created_at));
  const role = item.author_role ? t(`feed.role.${item.author_role}`) : '';
  return el('div', { class: 'post-byline' },
    avatar(name, item.author_avatar_color, postLink ? 40 : 28),
    el('div', { class: 'post-who' },
      item.author_name
        ? el('a', { class: 'post-author', attrs: { href: href('profile', { id: item.author_id }) } }, name)
        : el('span', { class: 'post-author' }, name),
      el('p', { class: 'post-time muted small' },
        role ? `${role} · ` : '',
        postLink ? el('a', { attrs: { href: href('community', { id: item.id }) } }, when) : when)));
}

/**
 * postCard(post, view, {expanded, onRemoved(post, why), onBlocked(authorId)}) -> <article>
 * why is 'deleted'.
 */
function postCard(post, view, { expanded = false, onRemoved, onBlocked }) {
  const n = ++seq;
  const name = nameOf(post.author_name);
  const own = view.myId === post.author_id;
  const card = el('article', { class: 'post-card card', attrs: { 'aria-label': t('feed.postBy', { name }),
    'data-author': post.author_id } });

  // --- likes ---
  const likeCount = el('span', { class: 'like-count muted small' });
  const showLikes = () => { likeCount.textContent = t('feed.likes', { count: post.like_count }); };
  showLikes();
  let likeBtn = null;
  if (view.signedIn) {
    // One fixed label with a pressed state ("Like, pressed"), as the save star does.
    likeBtn = el('button', { class: 'btn btn-sm like-btn', attrs: { type: 'button' } }, t('feed.like'));
    const showLike = () => { likeBtn.setAttribute('aria-pressed', String(!!post.liked)); };
    showLike();
    likeBtn.addEventListener('click', async () => {
      if (likeBtn.getAttribute('aria-busy') === 'true') return;
      likeBtn.setAttribute('aria-busy', 'true');
      const next = !post.liked;
      try {
        await feed.setLike(post.id, next);
        post.liked = next;
        post.like_count = Math.max(0, post.like_count + (next ? 1 : -1));
        showLike();
        showLikes();
      } catch (err) {
        toast(refusal(err, 'generic'), 'danger');
      } finally {
        likeBtn.removeAttribute('aria-busy');
      }
    });
  }

  // --- comments ---
  const commentsId = `pc-${n}-comments`;
  const toggle = el('button', { class: 'btn btn-sm comments-toggle', attrs: { type: 'button', 'aria-expanded': 'false',
    'aria-controls': commentsId } });
  const section = el('div', { class: 'post-comments', attrs: { id: commentsId }, hidden: true });
  const list = el('ul', { class: 'comment-list plain-list' });
  const status = el('p', { class: 'muted small', attrs: { role: 'status' } });
  let loaded = null;
  let open = false;
  const showToggle = () => {
    toggle.textContent = t(open ? 'feed.hideComments' : 'feed.showComments', { count: post.comment_count });
    toggle.setAttribute('aria-expanded', String(open));
  };
  showToggle();

  /** The comment is gone from the list: counts, the list and a toast, then focus on the toggle. */
  function commentGone(c, message) {
    loaded = loaded.filter((x) => x.id !== c.id);
    post.comment_count = Math.max(0, post.comment_count - 1);
    drawComments();
    showToggle();
    toast(message, 'success');
    toggle.focus();
  }

  function commentItem(c) {
    const cname = nameOf(c.author_name);
    let action = null;
    let modAction = null;
    if (view.admin && view.signedIn && c.author_id !== view.myId) {
      modAction = el('button', { class: 'btn-link small', attrs: { type: 'button',
        'aria-label': t('feed.modDeleteCommentName', { name: cname }) } }, t('feed.modDelete'));
      modAction.addEventListener('click', async () => {
        const done = await confirmModeration({
          title: t('feed.modDeleteCommentTitle'), body: t('feed.modDeleteCommentBody'), confirmLabel: t('feed.delete'),
          hint: t('mod.reason.toPerson'), run: (reason) => adminDeleteComment(c.id, reason),
        });
        if (!done) { if (modAction.isConnected) modAction.focus(); return; }
        commentGone(c, t('feed.modCommentDeleted'));
      });
    }
    if (view.signedIn && c.author_id === view.myId) {
      action = el('button', { class: 'btn-link small', attrs: { type: 'button', 'aria-label': t('feed.deleteCommentName') } },
        t('feed.delete'));
      action.addEventListener('click', async () => {
        const yes = await openDialog({
          title: t('feed.deleteCommentTitle'), body: t('feed.deleteCommentBody'), confirmLabel: t('feed.delete'),
          danger: true,
          onConfirm: async () => {
            try { await feed.deleteComment(c.id); return null; } catch (err) { return refusal(err, 'comment'); }
          },
        });
        if (!yes) { action.focus(); return; }
        commentGone(c, t('feed.commentDeleted'));
      });
    } else if (view.signedIn) {
      const label = () => t(view.reported.comment.has(c.id) ? 'feed.reported' : 'feed.report');
      action = el('button', { class: 'btn-link small', attrs: { type: 'button' } }, label());
      action.setAttribute('aria-label', `${label()}: ${t('feed.commentBy', { name: cname })}`);
      action.addEventListener('click', async () => {
        const sent = await openReportDialog({ kind: 'comment', targetId: c.id, subject: t('feed.subjectComment', { name: cname }),
                                              alreadyReported: view.reported.comment.has(c.id) });
        if (sent) {
          view.reported.comment.add(c.id);
          action.textContent = label();
          action.setAttribute('aria-label', `${label()}: ${t('feed.commentBy', { name: cname })}`);
          toast(t('report.sent'), 'success');
        }
        action.focus();
      });
    }
    return el('li', { class: 'comment', attrs: { 'data-author': c.author_id } },
      byline(c),
      c.hidden ? el('p', { class: 'hidden-note small' }, t('feed.hiddenComment')) : null,
      el('p', { class: 'comment-body prewrap' }, c.body),
      action || modAction ? el('div', { class: 'comment-actions' }, action, modAction) : null);
  }

  function drawComments() {
    if (!loaded) return;
    if (!loaded.length) mount(list, el('li', { class: 'muted comment-none' }, t('feed.noComments')));
    else mount(list, loaded.map(commentItem));
  }

  // The comment box (signed in only).
  let form = null;
  if (view.signedIn) {
    const inputId = `pc-${n}-input`;
    const errId = `pc-${n}-err`;
    const input = el('textarea', { class: 'input comment-input', attrs: { id: inputId, rows: '2', 'aria-describedby': errId } });
    const err = el('p', { class: 'field-error', attrs: { id: errId } });
    const reply = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'submit' } }, t('feed.reply'));
    let busy = false;
    const setErr = (text) => {
      err.textContent = text || '';
      if (text) input.setAttribute('aria-invalid', 'true'); else input.removeAttribute('aria-invalid');
    };
    form = el('form', { class: 'comment-form', attrs: { novalidate: true }, on: { submit: async (e) => {
      e.preventDefault();
      if (busy) return;
      const problem = commentBody(input.value);
      if (problem) { setErr(t(problem.key, problem.params)); input.focus(); return; }
      busy = true;
      reply.disabled = true;
      setErr('');
      try {
        const row = await feed.comment(post.id, input.value.trim());
        input.value = '';
        const me = view.me || {};
        loaded = (loaded || []).concat({ ...row, author_id: view.myId, author_name: me.displayName || '',
          author_avatar_color: me.avatarColor || null, author_role: me.role || null, hidden: false,
          created_at: (row && row.created_at) || new Date().toISOString() });
        post.comment_count += 1;
        drawComments();
        showToggle();
        toast(t('feed.commentAdded'), 'success');
      } catch (ex) {
        setErr(refusal(ex, 'comment'));
      } finally {
        busy = false;
        reply.disabled = false;
        input.focus();
      }
    } } },
      el('label', { class: 'field-label', attrs: { for: inputId } }, t('feed.writeComment')),
      el('div', { class: 'composer-row' }, input, reply),
      err);
  }
  section.append(...[list, status, form].filter(Boolean));

  async function openComments() {
    open = true;
    section.hidden = false;
    showToggle();
    if (loaded) return;
    status.textContent = t('feed.loadingComments');
    try {
      loaded = await feed.comments(post.id);
      status.textContent = '';
      drawComments();
    } catch (err) {
      status.textContent = refusal(err, 'generic');
    }
  }
  toggle.addEventListener('click', () => {
    if (open) { open = false; section.hidden = true; showToggle(); } else openComments();
  });
  if (expanded) openComments();

  // --- more actions ---
  let menu = null;
  if (view.signedIn) {
    menu = actionMenu({ label: t('feed.moreActions'), items: () => (own
      ? [{ label: t('feed.delete'), danger: true, onSelect: async () => {
        const yes = await openDialog({
          title: t('feed.deletePostTitle'), body: t('feed.deletePostBody'), confirmLabel: t('feed.delete'), danger: true,
          onConfirm: async () => {
            try { await feed.deletePost(post.id); return null; } catch (err) { return refusal(err, 'post'); }
          },
        });
        if (yes) { toast(t('feed.postDeleted'), 'success'); onRemoved(post); }
      } }]
      : [
        { label: t(view.reported.post.has(post.id) ? 'feed.reported' : 'feed.report'), onSelect: async () => {
          const sent = await openReportDialog({ kind: 'post', targetId: post.id, subject: t('feed.subjectPost', { name }),
                                                alreadyReported: view.reported.post.has(post.id) });
          if (sent) { view.reported.post.add(post.id); toast(t('report.sent'), 'success'); }
        } },
        { label: t('feed.blockName', { name }), danger: true, onSelect: async () => {
          if (await openBlockDialog({ userId: post.author_id, name, context: 'feed' })) {
            toast(t('block.done', { name }), 'success');
            onBlocked(post.author_id);
          }
        } },
        view.admin ? { label: t('feed.modDelete'), ariaLabel: t('feed.modDeletePostName', { name }), danger: true,
          onSelect: async () => {
            const done = await confirmModeration({
              title: t('feed.modDeletePostTitle'), body: t('feed.modDeletePostBody'), confirmLabel: t('feed.delete'),
              hint: t('mod.reason.toPerson'), run: (reason) => adminDeletePost(post.id, reason),
            });
            if (done) { toast(t('feed.modPostDeleted'), 'success'); onRemoved(post); }
          } } : null,
      ].filter(Boolean)) });
  }

  card.append(...[
    el('div', { class: 'post-head' }, byline(post, { postLink: true }), menu ? menu.root : null),
    post.hidden ? el('p', { class: 'hidden-note small' }, t('feed.hiddenPost')) : null,
    el('p', { class: 'post-body prewrap' }, post.body),
    el('div', { class: 'post-foot' }, likeBtn, likeCount, toggle),
    section].filter(Boolean));
  return card;
}

/** The post box at the top of the feed, or "Sign in to post". */
function composer(view, onPosted) {
  if (!view.signedIn) {
    return el('div', { class: 'post-composer card' },
      el('p', {}, t('feed.signedOut')),
      el('a', { class: 'btn btn-primary', attrs: { href: href('signIn', {}, { next: '#/community' }) } }, t('feed.signInToPost')));
  }
  const n = ++seq;
  const inputId = `pf-${n}-input`;
  const errId = `pf-${n}-err`;
  const role = view.me && view.me.role === 'employer' ? 'employer' : 'worker';
  const input = el('textarea', { class: 'input post-input', attrs: { id: inputId, rows: '3',
    placeholder: t(`feed.placeholder.${role}`), 'aria-describedby': errId } });
  const err = el('p', { class: 'field-error', attrs: { id: errId } });
  const btn = el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } }, t('feed.post'));
  let busy = false;
  const setErr = (text) => {
    err.textContent = text || '';
    if (text) input.setAttribute('aria-invalid', 'true'); else input.removeAttribute('aria-invalid');
  };
  input.addEventListener('input', () => { if (err.textContent && !postBody(input.value)) setErr(''); });
  return el('form', { class: 'post-composer card', attrs: { novalidate: true }, on: { submit: async (e) => {
    e.preventDefault();
    if (busy) return;
    const problem = postBody(input.value);
    if (problem) { setErr(t(problem.key, problem.params)); input.focus(); return; }
    busy = true;
    btn.disabled = true;
    btn.textContent = t('form.wait');
    setErr('');
    try {
      const row = await feed.createPost(input.value.trim());
      input.value = '';
      toast(t('feed.posted'), 'success');
      onPosted(row);
    } catch (ex) {
      // The text stays in the box.
      setErr(refusal(ex, 'post'));
    } finally {
      busy = false;
      btn.disabled = false;
      btn.textContent = t('feed.post');
    }
  } } },
    el('label', { class: 'field-label', attrs: { for: inputId } }, t('feed.writePost')),
    input, err,
    el('div', { class: 'post-composer-foot' }, btn));
}

function houseRules() {
  return el('aside', { class: 'house-rules card', attrs: { 'aria-labelledby': 'house-rules-h' } },
    el('h2', { attrs: { id: 'house-rules-h' } }, t('feed.rules.title')),
    el('ul', {}, ...['read', 'work', 'private', 'report'].map((k) => el('li', {}, t(`feed.rules.${k}`)))));
}

function loadError(err, again) {
  const m = errorMessage(err, 'generic');
  return el('section', { class: 'wrap screen' },
    empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
            action: { label: t('form.retry'), href: again, retry: true } }));
}

/** One post with its comments open. */
async function single(id, signal) {
  let post;
  let view;
  try {
    [post, view] = await Promise.all([feed.getPost(id, { signal }), viewer(signal)]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return loadError(err, href('community', { id }));
  }
  const back = el('p', { class: 'back-link' }, el('a', { attrs: { href: '#/community' } }, t('feed.back')));
  if (!post) {
    const node = el('section', { class: 'wrap screen' }, back,
      empty({ title: t('feed.missing.title'), body: t('feed.missing.body'), level: 1,
              action: { label: t('feed.toCommunity'), href: '#/community' } }));
    node.dataset.screenTitle = t('feed.missing.title');
    return node;
  }
  const name = nameOf(post.author_name);
  const done = () => navigate('#/community');
  const node = el('section', { class: 'wrap screen feed-screen feed-single' },
    back,
    el('h1', { attrs: { tabindex: '-1' } }, t('feed.postBy', { name })),
    postCard(post, view, { expanded: true, onRemoved: done, onBlocked: done }));
  node.dataset.screenTitle = t('feed.postBy', { name });
  return node;
}

async function list(signal) {
  let view;
  let posts;
  try {
    [view, posts] = await Promise.all([viewer(signal), feed.posts({ signal })]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return loadError(err, '#/community');
  }
  let hasMore = !!posts.hasMore;
  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('feed.title'));
  const listEl = el('div', { class: 'post-list' });
  const more = el('div', { class: 'list-more' });
  const cards = new Map();

  function card(p) {
    if (!cards.has(p.id)) {
      cards.set(p.id, postCard(p, view, {
        onRemoved: (gone) => removeWhere((x) => x.id === gone.id),
        onBlocked: (author) => {
          removeWhere((x) => x.author_id === author);
          for (const c of listEl.querySelectorAll('.comment')) if (c.dataset.author === author) c.remove();
        },
      }));
    }
    return cards.get(p.id);
  }

  /** Takes posts off the list, then puts focus on the card now in the first one's place. */
  function removeWhere(test) {
    const first = posts.findIndex(test);
    posts = posts.filter((p) => !test(p));
    for (const [id] of cards) if (!posts.some((p) => p.id === id)) cards.delete(id);
    draw();
    const next = listEl.querySelectorAll('.post-card')[Math.max(0, Math.min(first, posts.length - 1))];
    const target = next ? next.querySelector('.post-author, button') : h1;
    if (target) target.focus();
  }

  function draw() {
    if (!posts.length) {
      mount(listEl, empty({ title: t('feed.empty.title'), body: t('feed.empty.body'), level: 3 }));
    } else {
      mount(listEl, posts.map(card));
    }
    clear(more);
    if (hasMore) {
      const b = el('button', { class: 'btn', attrs: { type: 'button' } }, t('feed.more'));
      b.addEventListener('click', async () => {
        b.disabled = true;
        const from = posts.length;
        try {
          const next = await feed.posts({ before: posts[posts.length - 1].created_at });
          const seen = new Set(posts.map((p) => p.id));
          posts = posts.concat(next.filter((p) => !seen.has(p.id)));
          hasMore = !!next.hasMore;
          draw();
          const c = listEl.querySelectorAll('.post-card')[from];
          const a = c && c.querySelector('.post-author, button');
          if (a) a.focus();
        } catch (err) {
          b.disabled = false;
          toast(refusal(err, 'generic'), 'danger');
        }
      });
      more.append(b);
    }
  }

  const box = composer(view, (row) => {
    const me = view.me || {};
    posts.unshift({ ...row, author_id: view.myId, author_name: me.displayName || '', author_avatar_color: me.avatarColor || null,
                    author_role: me.role || null, like_count: 0, comment_count: 0, liked: false, hidden: false });
    draw();
  });
  draw();
  return el('section', { class: 'wrap screen feed-screen' },
    h1,
    el('div', { class: 'feed-layout' },
      el('div', { class: 'feed-main' },
        box,
        el('h2', { class: 'feed-latest' }, t('feed.latest')),
        listEl, more),
      houseRules()));
}

export async function render({ params, signal }) {
  return params && params.id ? single(params.id, signal) : list(signal);
}
