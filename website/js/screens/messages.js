// Messages (#/messages and #/messages/<id>, signed in, ui-reference §5.14): the inbox with
// search, and one conversation with its header (name, "About <job>", badge,
// Report, Block), the youth-safety note, the contact-detail warnings, a Report
// on each of the other person's messages, and the composer. Polls every 20 s
// while open (and the page is visible). On a wide screen the inbox stays
// beside the open conversation.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, navigate, routeAvailable } from '../core/router.js';
import { relativeTime, dateTimeText } from '../core/format.js';
import { fold } from '../core/jobFilter.js';
import { errorMessage } from '../core/refusals.js';
import { startPoll } from '../core/poll.js';
import { getMe, loadMe, refreshCounts } from '../core/store.js';
import { hasContactDetails, safetyNoteKey, contactWarningKey } from '../core/safety.js';
import { getSession } from '../api/auth.js';
import { readDraft, writeDraft } from '../core/drafts.js';
import * as api from '../api/messages.js';
import { myReportedIds } from '../api/reports.js';
import { invalidateJobs } from '../api/jobs.js';
import { avatar } from '../ui/avatar.js';
import { verificationBadge } from '../ui/badges.js';
import { openReportDialog } from '../ui/reportDialog.js';
import { openBlockDialog } from '../ui/blockDialog.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

const POLL_MS = 20000;
const PAGE = 20;
const MAX_LEN = 4000;
const PREVIEW = 120;
let seq = 0;

const nameOf = (p) => (p && p.display_name) || t('notif.formerMember');
const clip = (s, n) => {
  const chars = [...String(s || '')];
  return chars.length > n ? `${chars.slice(0, n).join('')}…` : chars.join('');
};
const quiet = (p, fallback) => p.catch((err) => { if (err && err.name === 'AbortError') throw err; return fallback; });

function stopOnLeave(signal, stop) {
  if (!signal) return;
  if (signal.aborted) stop();
  else signal.addEventListener('abort', stop, { once: true });
}

function wide() {
  try { return window.matchMedia('(min-width: 900px)').matches; } catch { return false; }
}

// ---------------------------------------------------------------------------
// The inbox
// ---------------------------------------------------------------------------

/**
 * inboxPane({openId, signal, level}) -> {node, ready: Promise, markedRead(conversationId)}
 * markedRead: the open conversation beside it was just marked read, so its row drops
 * the unread count now instead of at the next poll.
 */
function inboxPane({ openId = null, signal, headingLevel = 2, poll = true }) {
  const n = ++seq;
  let rows = null;
  let loads = 0;
  const readAt = new Map(); // conversation id -> how many loads had started when it was marked read
  let hiddenByBlocks = 0;
  let loadError = null;
  let q = '';
  let shown = PAGE;
  const searchId = `inbox-${n}-q`;
  const search = el('input', { class: 'input', attrs: { id: searchId, type: 'search', autocomplete: 'off',
                                                       placeholder: t('msg.search') } });
  const list = el('div', { class: 'inbox-body' });
  const status = el('p', { class: 'visually-hidden', attrs: { role: 'status' } });

  function matches(r) {
    if (!q) return true;
    const hay = fold([nameOf(r.other), r.job ? r.job.title : '', r.last ? r.last.body : ''].join(' '));
    return hay.includes(fold(q));
  }

  function row(r) {
    const c = r.conversation;
    const name = nameOf(r.other);
    const myId = getSession() ? getSession().user.id : null;
    const preview = r.last
      ? `${r.last.sender_id === myId ? `${t('msg.youPrefix')} ` : ''}${clip(r.last.body, PREVIEW)}` : t('msg.noMessages');
    const when = r.last ? r.last.created_at : c.last_message_at;
    return el('li', {},
      el('a', { class: `inbox-row${r.unread ? ' inbox-unread' : ''}`,
                attrs: { href: href('messages', { id: c.id }), 'aria-current': c.id === openId ? 'page' : null } },
        avatar(name, r.other ? r.other.avatar_color : null, 40),
        el('span', { class: 'inbox-text' },
          el('span', { class: 'inbox-name' }, name),
          r.job ? el('span', { class: 'inbox-about muted small' }, t('msg.about', { job: r.job.title }))
            : c.former_job_id ? el('span', { class: 'inbox-about muted small' }, t('msg.aboutDeleted')) : null,
          el('span', { class: `inbox-preview${r.last ? '' : ' muted'}` }, preview)),
        el('span', { class: 'inbox-side' },
          when ? el('time', { class: 'muted small', attrs: { datetime: when, title: dateTimeText(when) } }, relativeTime(when)) : null,
          r.unread ? [el('span', { class: 'count-badge', attrs: { 'aria-hidden': 'true' } }, String(r.unread)),
                      el('span', { class: 'visually-hidden' }, `, ${t('msg.unread', { count: r.unread })}`)] : null)));
  }

  function draw({ focusFrom = null } = {}) {
    if (loadError) {
      const m = errorMessage(loadError, 'generic');
      mount(list, empty({ title: t(loadError.status === 0 || loadError.status === 401 ? m.key : 'msg.loadFailed'),
                          level: headingLevel + 1,
                          // The current address, so an open chat stays open when the screen is drawn again.
                          action: { label: t('form.retry'), href: href('messages', openId ? { id: openId } : undefined),
                                    retry: true } }));
      return;
    }
    if (!rows) { mount(list, el('p', { class: 'muted', attrs: { 'aria-busy': 'true' } }, t('msg.loading'))); return; }
    if (!rows.length) {
      if (hiddenByBlocks) {
        mount(list, empty({ title: t('msg.allBlocked'), body: t('msg.allBlockedBody'), level: headingLevel + 1,
                            action: routeAvailable('settings') ? { label: t('msg.blockedLink'), href: '#/settings' } : null }));
      } else {
        mount(list, empty({ title: t('msg.empty'), body: t('msg.emptyBody'), level: headingLevel + 1 }));
      }
      return;
    }
    const found = rows.filter(matches);
    if (!found.length) {
      mount(list, el('p', { class: 'muted inbox-nomatch' }, t('msg.noMatch', { q })));
      status.textContent = t('msg.found', { count: 0 });
      return;
    }
    status.textContent = q ? t('msg.found', { count: found.length }) : '';
    const items = found.slice(0, shown).map(row);
    const parts = [el('ul', { class: 'inbox-list' }, ...items)];
    if (found.length > shown) {
      parts.push(el('div', { class: 'list-more' }, el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => {
        const from = shown;
        shown += PAGE;
        draw({ focusFrom: from });
      } } }, t('msg.more'))));
    }
    mount(list, parts);
    if (focusFrom !== null && items[focusFrom]) items[focusFrom].querySelector('a').focus();
  }

  search.addEventListener('input', () => { q = search.value.trim(); shown = PAGE; draw(); });

  function clearRead(list, startedAs) {
    for (const r of list) {
      // A load that started before the chat was marked read may still count it as unread.
      if (r.unread && readAt.has(r.conversation.id) && startedAs <= readAt.get(r.conversation.id)) r.unread = 0;
    }
  }

  async function load() {
    const mine = ++loads;
    try {
      const next = await api.inbox({ signal });
      if (signal && signal.aborted) return;
      clearRead(next, mine);
      rows = next;
      hiddenByBlocks = next.hiddenByMyBlocks || 0;
      loadError = null;
    } catch (err) {
      if (signal && signal.aborted) return;
      if (rows) throw err; // keep what is shown; polling backs off
      loadError = err;
    }
    redraw();
  }

  /** Draws again without taking focus from the search box or a row. */
  function redraw() {
    const active = document.activeElement;
    const keep = active && list.contains(active) && active.getAttribute('href');
    draw();
    if (keep) {
      const again = list.querySelector(`a[href="${keep}"]`);
      if (again) again.focus();
    }
  }

  const ready = load();
  if (poll) {
    ready.then(() => {
      const stop = startPoll(load, POLL_MS, { immediate: false });
      stopOnLeave(signal, stop);
    });
  }
  const Heading = `h${headingLevel}`;
  const node = el('section', { class: 'inbox-pane', attrs: { 'aria-labelledby': `inbox-${n}-h` } },
    el(Heading, { class: headingLevel === 1 ? '' : 'inbox-title', attrs: { id: `inbox-${n}-h`, tabindex: headingLevel === 1 ? '-1' : null } },
      headingLevel === 1 ? t('msg.title') : t('msg.inbox')),
    el('label', { class: 'visually-hidden', attrs: { for: searchId } }, t('msg.search')),
    search, status, list);
  draw();
  return {
    node,
    ready,
    markedRead(conversationId) {
      readAt.set(conversationId, loads);
      if (!rows) return;
      clearRead(rows, loads);
      redraw();
    },
  };
}

// ---------------------------------------------------------------------------
// One conversation
// ---------------------------------------------------------------------------

async function threadPane(id, { signal, onRead = () => {} }) {
  const [info, firstMessages, reportedMsgs, reportedUsers] = await Promise.all([
    api.conversation(id, { signal }),
    quiet(api.thread(id, { signal }), null),
    quiet(myReportedIds('message', { signal }), new Set()),
    quiet(myReportedIds('user', { signal }), new Set()),
  ]);
  if (!info || !firstMessages) {
    const node = el('section', { class: 'thread-pane' },
      el('p', {}, el('a', { class: 'back-link', attrs: { href: href('messages') } }, `← ${t('msg.back')}`)),
      empty({ title: t(info ? 'msg.loadFailed' : 'msg.unavailable'), body: info ? null : t('msg.unavailableBody'), level: 1,
              action: info ? { label: t('form.retry'), href: href('messages', { id }), retry: true } : null }));
    return { node, title: t('msg.unavailable') };
  }

  const n = ++seq;
  const myId = getSession().user.id;
  // The safety note depends on the viewer's age: make sure it is known, and that it
  // is this account's (never one signed in here before). If the profile can't be
  // loaded, the note and warnings use wording that fits either side.
  const loaded = getMe() || await loadMe().catch(() => null);
  const me = loaded && loaded.id === myId ? loaded : null;
  const conv = info.conversation;
  const other = info.other;
  const otherId = api.otherOf(conv, myId);
  const name = nameOf(other);
  let messages = firstMessages;
  const blocked = info.blocked;
  const noteKey = safetyNoteKey(conv, me);
  const threadLabel = t('msg.thread', { name });

  // --- header ----------------------------------------------------------------------
  const reportUserBtn = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } },
    t(reportedUsers.has(otherId) ? 'msg.reportedUser' : 'msg.report'));
  reportUserBtn.setAttribute('aria-label', t('msg.reportName', { name }));
  reportUserBtn.addEventListener('click', async () => {
    const sent = await openReportDialog({ kind: 'user', targetId: otherId, subject: name,
                                          alreadyReported: reportedUsers.has(otherId) });
    if (sent) {
      reportedUsers.add(otherId);
      reportUserBtn.textContent = t('msg.reportedUser');
      toast(t('report.sent'), 'success');
    }
    reportUserBtn.focus();
  });
  const blockBtn = el('button', { class: 'btn btn-sm btn-danger-quiet', attrs: { type: 'button', 'aria-label': t('msg.blockName', { name }) } },
    t('msg.block'));
  blockBtn.addEventListener('click', async () => {
    if (await openBlockDialog({ userId: otherId, name, context: 'chat' })) {
      api.forgetBlocks();
      invalidateJobs();
      toast(t('block.done', { name }), 'success');
      navigate(href('messages'));
    } else {
      blockBtn.focus();
    }
  });

  const head = el('header', { class: 'thread-head' },
    avatar(name, other ? other.avatar_color : null, 48),
    el('div', { class: 'thread-titles' },
      el('h1', { attrs: { tabindex: '-1' } },
        other ? el('a', { attrs: { href: href('profile', { id: otherId }) } }, name) : name),
      info.job ? el('p', { class: 'muted thread-about' }, t('msg.aboutPrefix'), ' ',
        el('a', { attrs: { href: href('job', { id: info.job.id }) } }, info.job.title))
        // A chat kept from a job since deleted (20261227000000_safety_highs.sql).
        : info.conversation.former_job_id ? el('p', { class: 'muted thread-about' }, t('msg.aboutDeleted')) : null,
      other && other.role === 'employer' ? verificationBadge(other.verification, other.verified_company_name, { explain: 'tooltip' }) : null),
    el('div', { class: 'thread-actions' }, other ? reportUserBtn : null, other ? blockBtn : null));

  const note = noteKey ? el('p', { class: 'safety-note', attrs: { role: 'note' } }, t(noteKey)) : null;
  const blockedNote = blocked ? el('p', { class: 'blocked-note muted' }, t('msg.blocked')) : null;

  // --- the messages ---------------------------------------------------------------
  const list = el('ol', { class: 'thread-list', attrs: { 'aria-label': threadLabel, tabindex: '0' } });
  const none = el('p', { class: 'muted thread-empty' }, t('msg.noMessages'));

  function bubble(m) {
    const mine = m.sender_id === myId;
    const when = m.created_at;
    const warn = !mine && conv.minor_adult && hasContactDetails(m.body)
      ? el('p', { class: 'contact-warning' }, t(contactWarningKey('received', me))) : null;
    let report = null;
    if (!mine) {
      report = el('button', { class: 'btn-link small', attrs: { type: 'button',
        'aria-label': t('msg.reportMessage', { name, text: clip(m.body, 40) }) } }, t('msg.report'));
      report.addEventListener('click', async () => {
        const sent = await openReportDialog({ kind: 'message', targetId: m.id, subject: t('msg.thisMessage') });
        if (sent) {
          reportedMsgs.add(m.id);
          drawMessages();
          toast(t('msg.reportedMessage'), 'success');
          input.focus();
        } else if (report.isConnected) report.focus();
      });
    }
    return el('li', { class: `msg ${mine ? 'msg-mine' : 'msg-theirs'}`, attrs: { 'data-id': m.id } },
      el('span', { class: 'visually-hidden' }, mine ? t('msg.youSaid') : t('msg.theySaid', { name })),
      el('p', { class: 'msg-bubble prewrap' }, m.body),
      warn,
      el('p', { class: 'msg-meta muted small' },
        el('time', { attrs: { datetime: when, title: dateTimeText(when) } }, relativeTime(when)),
        report));
  }

  function drawMessages({ toEnd = false } = {}) {
    const visible = messages.filter((m) => !reportedMsgs.has(m.id));
    const nearEnd = list.scrollHeight - list.scrollTop - list.clientHeight < 80;
    mount(list, visible.map(bubble));
    list.hidden = visible.length === 0;
    none.hidden = visible.length !== 0;
    if (toEnd || nearEnd) list.scrollTop = list.scrollHeight;
  }

  function merge(more) {
    const known = new Set(messages.map((m) => m.id));
    const fresh = more.filter((m) => !known.has(m.id));
    if (!fresh.length) return [];
    messages = [...messages, ...fresh].sort((a, b) => (a.created_at < b.created_at ? -1 : a.created_at > b.created_at ? 1 : 0));
    return fresh;
  }

  async function readTheirs() {
    if (!messages.some((m) => m.sender_id !== myId && !m.read)) return;
    try {
      await api.markRead(id);
      for (const m of messages) if (m.sender_id !== myId) m.read = true;
      onRead(id);
    } catch { /* the counter just stays; the next poll tries again */ }
    refreshCounts().catch(() => {});
  }

  // --- the composer ---------------------------------------------------------------
  const inputId = `msg-${n}-input`;
  const errId = `msg-${n}-err`;
  const input = el('textarea', { class: 'input composer-input', attrs: { id: inputId, rows: '2',
    placeholder: t('msg.write'), 'aria-describedby': errId } });
  input.value = readDraft(myId, id);
  const warnBox = el('p', { class: 'contact-warning composer-warning', attrs: { 'aria-live': 'polite' } });
  const err = el('p', { class: 'field-error', attrs: { id: errId, role: 'alert' } });
  const sentStatus = el('p', { class: 'visually-hidden', attrs: { role: 'status' } });
  const sendBtn = el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } }, t('msg.send'));
  let sending = false;

  function lengthError() {
    const len = [...input.value.trim()].length;
    return len > MAX_LEN ? t('msg.err.long', { count: len - MAX_LEN }) : '';
  }
  function checkComposer() {
    const warn = conv.minor_adult && hasContactDetails(input.value) ? t(contactWarningKey('composer', me)) : '';
    if (warnBox.textContent !== warn) warnBox.textContent = warn;
    const long = lengthError();
    if (long || err.dataset.kind === 'long' || err.dataset.kind === 'empty') {
      err.textContent = long;
      err.dataset.kind = long ? 'long' : '';
    }
    input.setAttribute('aria-invalid', String(!!long));
  }
  input.addEventListener('input', () => { writeDraft(myId, id, input.value); checkComposer(); });
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); form.requestSubmit(); }
  });

  async function submit(e) {
    e.preventDefault();
    if (sending) return;
    const text = input.value.trim();
    if (!text) { err.textContent = t('msg.err.empty'); err.dataset.kind = 'empty'; input.focus(); return; }
    const long = lengthError();
    if (long) { err.textContent = long; err.dataset.kind = 'long'; input.focus(); return; }
    sending = true;
    sendBtn.disabled = true;
    sendBtn.textContent = t('msg.sending');
    err.textContent = '';
    err.dataset.kind = '';
    try {
      const m = await api.send(id, text);
      // Only now does the text leave the box: a refused message stays.
      input.value = '';
      writeDraft(myId, id, '');
      checkComposer();
      if (m && m.id) merge([m]);
      drawMessages({ toEnd: true });
      sentStatus.textContent = '';
      sentStatus.textContent = t('msg.sent');
    } catch (ex) {
      const r = errorMessage(ex, 'message');
      err.textContent = t(r.key, r.params);
      err.dataset.kind = 'refused';
    } finally {
      sending = false;
      sendBtn.disabled = false;
      sendBtn.textContent = t('msg.send');
      if (signal && !signal.aborted) input.focus();
    }
  }
  const form = el('form', { class: 'composer', attrs: { novalidate: true }, on: { submit } },
    el('label', { class: 'visually-hidden', attrs: { for: inputId } }, t('msg.write')),
    warnBox,
    el('div', { class: 'composer-row' }, input, sendBtn),
    err, sentStatus);
  checkComposer();

  // --- polling --------------------------------------------------------------------
  async function pollThread() {
    const last = messages.length ? messages[messages.length - 1].created_at : null;
    const more = await api.thread(id, { after: last, signal });
    if (signal && signal.aborted) return;
    const fresh = merge(more);
    if (fresh.length) {
      drawMessages();
      if (fresh.some((m) => m.sender_id !== myId)) await readTheirs();
    }
  }
  const stop = startPoll(pollThread, POLL_MS, { immediate: false });
  stopOnLeave(signal, stop);

  drawMessages();
  readTheirs();
  // The newest message is at the end of the list's own scroll box.
  requestAnimationFrame(() => { list.scrollTop = list.scrollHeight; });

  const node = el('section', { class: 'thread-pane', attrs: { 'aria-label': threadLabel } },
    el('p', { class: 'back-row' }, el('a', { class: 'back-link', attrs: { href: href('messages') } }, `← ${t('msg.back')}`)),
    head, note, blockedNote, list, none, blocked ? null : form);
  return { node, title: name };
}

// ---------------------------------------------------------------------------

export async function render({ params, signal }) {
  if (!params.id) {
    const inbox = inboxPane({ signal, headingLevel: 1 });
    await inbox.ready;
    return el('section', { class: 'wrap screen messages-screen' },
      el('div', { class: 'msg-layout' },
        inbox.node,
        el('section', { class: 'thread-pane thread-placeholder', attrs: { 'aria-label': t('msg.noneOpen') } },
          empty({ title: t('msg.noneOpen'), body: t('msg.noneOpenBody') }))));
  }
  let thread;
  let side = null;
  try {
    thread = await threadPane(params.id, { signal, onRead: (id) => { if (side) side.markedRead(id); } });
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'msg.loadFailed'), level: 1,
              action: { label: t('form.retry'), href: href('messages', { id: params.id }), retry: true } }));
  }
  // Beside the conversation on a wide screen only; a phone shows one at a time.
  side = wide() ? inboxPane({ openId: params.id, signal, headingLevel: 2 }) : null;
  const page = el('section', { class: 'wrap screen messages-screen thread-open' },
    el('div', { class: 'msg-layout' }, side ? side.node : null, thread.node));
  page.dataset.screenTitle = thread.title;
  return page;
}
