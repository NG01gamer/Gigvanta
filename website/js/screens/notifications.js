// Notifications (#/notifications, ui-reference §5.15): newest first, in the reader's
// language, unread rows tinted, "Mark all read", 20 at a time. Opening a row
// marks it read. Notifications from people I blocked are left out.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { hashAvailable, navigate } from '../core/router.js';
import { relativeTime, dateTimeText } from '../core/format.js';
import { notificationText } from '../core/notifText.js';
import { errorMessage } from '../core/refusals.js';
import { refreshCounts } from '../core/store.js';
import { list, loadFacts, markRead, markAllRead } from '../api/notifications.js';
import { blockedUsers } from '../api/blocks.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

const PAGE = 20;

/** The link of a notification, or null when this build has no such screen yet. */
function target(href) {
  if (!href) return null;
  if (hashAvailable(href)) return href;
  // My jobs comes with the employer screens; until then the job page.
  const m = /^#\/my-jobs\/(.+)$/.exec(href);
  if (m && hashAvailable(`#/job/${m[1]}`)) return `#/job/${m[1]}`;
  return null;
}

export async function render({ signal }) {
  let rows = [];
  let facts = new Map();
  let blocked = new Set();
  let more = false;

  const load = async (before) => {
    const page = await list({ limit: PAGE + 1, before, signal });
    more = page.length > PAGE;
    const shown = page.slice(0, PAGE);
    const f = await loadFacts(shown, { signal });
    for (const [k, v] of f) facts.set(k, v);
    return shown;
  };

  try {
    const [first, b] = await Promise.all([
      load(),
      blockedUsers({ signal }).catch((err) => { if (err && err.name === 'AbortError') throw err; return []; }),
    ]);
    rows = first;
    blocked = new Set(b);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: '#/notifications', retry: true } }));
  }

  const status = el('p', { class: 'notif-status muted', attrs: { role: 'status' } });
  const markAll = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } }, t('notif.markAll'));
  const listEl = el('ul', { class: 'notif-list' });
  const moreBtn = el('button', { class: 'btn', attrs: { type: 'button' } }, t('notif.more'));
  const moreWrap = el('div', { class: 'list-more' }, moreBtn);
  const body = el('div', { class: 'notif-body' });

  const visible = () => rows.filter((n) => !(n.actor_id && blocked.has(n.actor_id)));
  const unread = () => visible().filter((n) => !n.read).length;

  const shown = new WeakMap(); // notification -> its <li> on show

  function rowNode(n) {
    const text = notificationText(n, facts.get(n.id) || {});
    const href = target(text.href);
    const when = el('time', { class: 'muted small', attrs: { datetime: n.created_at, title: dateTimeText(n.created_at) } },
      relativeTime(n.created_at));
    const titleText = [!n.read ? el('span', { class: 'visually-hidden' }, `${t('notif.unreadMark')}: `) : null, text.title];
    const head = href
      ? el('a', { class: 'notif-link', attrs: { href },
                  on: { click: (e) => open(e, n, href), auxclick: (e) => { if (e.button === 1) open(e, n, href); } } },
           ...titleText)
      : el('span', { class: 'notif-title' }, ...titleText);
    const li = el('li', { class: `notif${n.read ? '' : ' notif-unread'}` },
      el('h2', { class: 'notif-head' }, head),
      text.body ? el('p', { class: 'notif-text' }, text.body) : null,
      when);
    shown.set(n, li);
    return li;
  }

  function drawCount() {
    const n = unread();
    status.textContent = n ? t('notif.unread', { count: n }) : t('notif.allRead');
    markAll.hidden = n === 0;
  }

  function draw() {
    const v = visible();
    drawCount();
    moreWrap.hidden = !more;
    if (!v.length && !more) {
      mount(body, empty({ title: t('notif.empty'), body: t('notif.emptyBody') }));
      return;
    }
    mount(listEl, v.map(rowNode));
    mount(body, [listEl, moreWrap]);
  }

  /**
   * Opening a row goes to its target at once and marks it read meanwhile, so a
   * slow network never holds the tap up. A click that opens a new tab or window
   * (Ctrl/Cmd, Shift, the middle button) is left to the browser; it marks the
   * row read too, and this list, which stays on show, says so at once (and
   * shows it unread again if the server said no).
   */
  function open(e, n, href) {
    const stays = e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey;
    if (!n.read) {
      n.read = true;
      if (stays) redrawRow(n);
      const before = allRead;
      markRead(n.id)
        .catch((err) => {
          // A Mark all read that went through meanwhile marked this one read too.
          if (allRead === before) { n.read = false; redrawRow(n); }
          console.warn('could not mark read', err);
        })
        .then(() => refreshCounts().catch(() => {}));
    }
    if (stays) return;
    e.preventDefault();
    navigate(href);
  }

  /** How many times Mark all read went through on this screen. */
  let allRead = 0;

  /** Draws one row again where it is (focus stays on its link) and the count above. */
  function redrawRow(n) {
    const row = shown.get(n);
    if (!row || !row.isConnected) return;
    const hadFocus = row.contains(document.activeElement);
    const fresh = rowNode(n);
    row.replaceWith(fresh);
    if (hadFocus) {
      const link = fresh.querySelector('a');
      if (link) link.focus();
    }
    drawCount();
  }

  markAll.addEventListener('click', async () => {
    markAll.disabled = true;
    try {
      await markAllRead();
      allRead += 1;
      for (const r of rows) r.read = true;
      draw();
      status.focus();
    } catch (err) {
      const m = errorMessage(err, 'generic');
      toast(t(err.status === 0 || err.status === 401 ? m.key : 'notif.markFailed'), 'danger');
    }
    markAll.disabled = false;
    refreshCounts().catch(() => {});
  });

  moreBtn.addEventListener('click', async () => {
    moreBtn.disabled = true;
    const before = rows.length ? rows[rows.length - 1].created_at : undefined;
    try {
      const next = await load(before);
      const firstNew = next.find((r) => !(r.actor_id && blocked.has(r.actor_id)));
      rows = rows.concat(next);
      draw();
      // Keep the place: focus the first new row.
      if (firstNew) {
        const items = listEl.querySelectorAll('.notif-head a, .notif-head span.notif-title');
        const i = visible().indexOf(firstNew);
        if (items[i]) {
          if (!items[i].matches('a')) items[i].setAttribute('tabindex', '-1');
          items[i].focus();
        }
      }
    } catch (err) {
      if (signal && signal.aborted) return;
      const m = errorMessage(err, 'generic');
      toast(t(m.key, m.params), 'danger');
    }
    moreBtn.disabled = false;
  });

  status.setAttribute('tabindex', '-1');
  draw();
  return el('section', { class: 'wrap screen notif-screen' },
    el('div', { class: 'screen-head' },
      el('h1', { attrs: { tabindex: '-1' } }, t('notif.title')),
      el('div', { class: 'screen-head-tools' }, status, markAll)),
    body);
}
