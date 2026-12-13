// Moderation (#/moderation[/verifications|reports|log|admin], Gigvanta's moderators only):
// verification requests with a logged look at the ID files, the open reports
// with Restore and Uphold, and the log of recent decisions; for admins also
// Admin: finding an account to limit its messaging to under-18s (or lift that),
// the moderators, to add and remove, and a link to Marketing (#/marketing). The server checks every call; this page
// only shows what it allows.
//
// No polling here: the lists change when someone acts, so there is a Refresh
// button. ID files load only when "Show documents" is pressed (that look is what
// is recorded); images show only as <img>, a PDF only as a download link, and
// their URLs are revoked when the documents are hidden, the list is refreshed,
// the card goes or the page is left.
import { el, mount } from '../core/dom.js';
import { t, hasText } from '../core/i18n.js';
import { href } from '../core/router.js';
import { relativeTime, dateTimeText, memberSince, ageFromBirthYear } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { verificationQueue, openDocuments, decideVerification, reportQueue, resolveReport, recentLog, logNames,
  aresLink, safeWebsite, adminModerators, adminFindUsers, adminSetRestricted, adminAddModerator, adminRemoveModerator,
  FIND_MIN } from '../api/moderation.js';
import { getMe } from '../core/store.js';
import { openDialog } from '../ui/dialog.js';
import { confirmModeration, modRefusal } from '../ui/modDialog.js';
import { field } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { reasonParts } from '../api/reports.js';

const SECTIONS = ['verifications', 'reports', 'log', 'admin'];
const ACCOUNT_KINDS = new Set(['user', 'message']);
// The columns an admin's edit can change, named in the log by what they are.
const FIELD_GROUPS = [
  ['title', ['title']], ['description', ['description']], ['category', ['category']],
  ['place', ['location', 'remote']], ['pay', ['payment', 'payment_type']],
  ['when', ['schedule_kind', 'start_date', 'end_date', 'weekdays', 'start_time', 'end_time']],
  ['length', ['duration', 'duration_kind']], ['experience', ['experience_level']], ['skills', ['skills']],
  ['age', ['min_age']], ['status', ['status']],
];
let seq = 0;

const isAbort = (err) => err && err.name === 'AbortError';
const sectionHref = (s) => (s === 'verifications' ? href('moderation') : href('moderation', { section: s }));

/** A refusal in words; the page's own fallback when the server gave no reason. */
function refusalText(err, fallback) {
  const m = errorMessage(err, 'moderation');
  return t(m.key === 'error.moderation' && fallback ? fallback : m.key, m.params);
}

/** "title, pay": what an admin's edit changed, from the log row's details. */
export function changedFields(details) {
  const cols = new Set(details && Array.isArray(details.fields) ? details.fields : []);
  return FIELD_GROUPS.filter(([, c]) => c.some((x) => cols.has(x))).map(([k]) => t(`mod.field.${k}`)).join(', ');
}

/**
 * Which item an admin's log row is about, as it was then (the server keeps it in
 * details): a job's title or the start of a post or comment, in quotes, or an
 * account's name. '' when the row doesn't say (other rows, and admin rows from
 * before the server kept it).
 */
export function logItem(r) {
  const d = r && r.action === 'admin' && r.details && typeof r.details === 'object' ? r.details : {};
  const text = (v) => (typeof v === 'string' ? v.trim() : '');
  const quoted = text(d.title) || text(d.excerpt);
  return quoted ? t('mod.log.item', { text: quoted }) : text(d.name);
}

/** What one log row says was done, in words. */
export function logAction(r) {
  if (r.action === 'admin') {
    const key = r.decision === 'delete' ? `mod.log.admin.delete.${r.target_kind}` : `mod.log.admin.${r.decision}`;
    return hasText(key) ? t(key) : String(r.decision || '');
  }
  const known = ['verify', 'reject', 'opened', 'restore', 'uphold'].includes(r.decision);
  return known ? t(`mod.log.${r.decision}`) : String(r.decision || '');
}

export async function render({ params, signal }) {
  const section = SECTIONS.includes(params && params.section) ? params.section : 'verifications';
  const me = getMe();
  const isAdmin = !!(me && me.isAdmin);
  const n = ++seq;
  const fid = (x) => `mod-${n}-${x}`;

  // Every blob URL this page made, revoked when it is left.
  const urls = new Set();
  const revoke = (list) => { for (const u of list) { URL.revokeObjectURL(u); urls.delete(u); } };
  if (signal) signal.addEventListener('abort', () => revoke([...urls]), { once: true });

  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('mod.title'));
  const tabs = el('nav', { class: 'pills mod-tabs', attrs: { 'aria-label': t('mod.tabs') } },
    ...SECTIONS.filter((s) => s !== 'admin' || isAdmin).map((s) => el('a', {
      class: 'pill', attrs: { href: sectionHref(s), ...(s === section ? { 'aria-current': 'page' } : {}) },
    }, t(`mod.tab.${s}`))));
  const refresh = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } }, t('mod.refresh'));
  const panel = el('div', { class: 'mod-panel' });
  const root = el('section', { class: 'wrap screen moderation' },
    h1, el('p', { class: 'lede' }, t('mod.lede')), tabs,
    el('div', { class: 'mod-toolbar' }, refresh),
    panel);

  const LOADERS = { verifications: loadVerifications, reports: loadReports, log: loadLog, admin: loadAdmin };

  /**
   * Loads the section into the panel. A failure shows a sentence, the Refresh
   * button stays. Only the first load hands a left page's abort on to the router.
   */
  async function load({ first = false } = {}) {
    revoke([...urls]);
    try {
      mount(panel, await LOADERS[section]());
    } catch (err) {
      if (signal && signal.aborted) {
        if (first) throw err;
        return;
      }
      if (isAbort(err)) return;
      const m = errorMessage(err, 'generic');
      mount(panel, empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'mod.err.load') }));
    }
  }

  // Not disabled while it works, so focus stays on it.
  let refreshing = false;
  refresh.addEventListener('click', async () => {
    if (refreshing) return;
    refreshing = true;
    refresh.setAttribute('aria-busy', 'true');
    try { await load(); } finally {
      refreshing = false;
      refresh.removeAttribute('aria-busy');
    }
  });

  /** After a card goes: focus the next card's heading, else the page's. */
  function cardGone(card) {
    const item = card.closest('li') || card;
    const list = item.parentElement;
    const next = item.nextElementSibling || item.previousElementSibling;
    item.remove();
    const h = next && next.querySelector('h3');
    if (h) {
      h.focus();
      return;
    }
    if (list && !list.children.length) {
      list.replaceWith(empty({ title: t(section === 'reports' ? 'mod.report.empty' : 'mod.verify.empty'), level: 3 }));
    }
    h1.focus();
  }

  // ---- verification requests -------------------------------------------------------

  async function loadVerifications() {
    const { requests, overdueDocuments } = await verificationQueue({ signal });
    return [
      overdueDocuments > 0
        ? el('p', { class: 'note note-warning mod-overdue', attrs: { role: 'alert' } }, t('mod.overdue', { count: overdueDocuments }))
        : null,
      el('h2', {}, t('mod.verify.title')),
      requests.length
        ? el('ul', { class: 'mod-list' }, ...requests.map((r) => el('li', {}, requestCard(r))))
        : empty({ title: t('mod.verify.empty'), level: 3 }),
    ];
  }

  function details(rows) {
    const items = rows.filter(([, v]) => v !== null && v !== undefined && v !== '');
    return el('dl', { class: 'verify-details mod-details' },
      ...items.flatMap(([label, value]) => [el('dt', {}, label), el('dd', { class: 'wrap-anywhere' }, value)]));
  }

  function requestCard(r) {
    const name = r.display_name || r.full_name || t('notif.formerMember');
    const person = r.kind === 'person';
    const waiting = person && r.waiting_for_documents === true;
    const id = fid(`req-${r.user_id}`);
    const error = formError();
    const status = el('div', { attrs: { 'aria-live': 'polite' } });

    const birth = r.birth_year
      ? t('mod.verify.birthYearValue', { year: String(r.birth_year), age: String(ageFromBirthYear(Number(r.birth_year))) })
      : t('mod.verify.noBirthYear');
    const ares = aresLink(r.ico);
    const site = safeWebsite(r.website);
    const companyRows = person ? [] : [
      [t('mod.verify.companyName'), r.company_name],
      [t('mod.verify.ico'), r.ico ? [r.ico, ares ? [' ', el('a', {
        attrs: { href: ares, target: '_blank', rel: 'noopener noreferrer' } }, t('mod.verify.ares'))] : null] : null],
      [t('mod.verify.businessEmail'), r.business_email],
      [t('mod.verify.website'), r.website
        ? (site ? el('a', { attrs: { href: site, target: '_blank', rel: 'noopener noreferrer' } }, r.website) : r.website)
        : null],
    ];

    // ---- the documents (loaded only on request) ----
    const docs = el('div', { class: 'mod-docs', attrs: { 'aria-live': 'polite' } });
    let shown = [];
    const show = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-expanded': 'false' } }, t('mod.verify.show'));
    function hideDocs() {
      revoke(shown);
      shown = [];
      mount(docs, null);
      show.textContent = t('mod.verify.show');
      show.setAttribute('aria-expanded', 'false');
    }
    show.addEventListener('click', async () => {
      if (show.getAttribute('aria-expanded') === 'true') { hideDocs(); return; }
      error.clear();
      show.disabled = true;
      show.setAttribute('aria-busy', 'true');
      try {
        const files = await openDocuments(r.user_id, { signal });
        for (const f of files) if (f.url) { urls.add(f.url); shown.push(f.url); }
        if (!card.isConnected) { revoke(shown); shown = []; return; }
        mount(docs, files.map(docNode));
        show.textContent = t('mod.verify.hide');
        show.setAttribute('aria-expanded', 'true');
      } catch (err) {
        if (isAbort(err) || (signal && signal.aborted)) return;
        error.show(refusalText(err, 'mod.err.docs'));
      } finally {
        show.disabled = false;
        show.removeAttribute('aria-busy');
      }
    });

    // ---- the decision ----
    const legal = person ? field({ id: `${id}-legal`, label: t('mod.verify.legalName'), hint: t('mod.verify.legalNameHint'),
                                   maxLength: 100, autocomplete: 'off', value: r.full_name || '' }) : null;
    const adult = person ? el('input', { attrs: { type: 'checkbox', id: `${id}-adult` } }) : null;
    const reason = field({ id: `${id}-reason`, label: t('mod.verify.reason'), type: 'textarea', maxLength: 500 });
    const approve = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'button', 'aria-label': t('mod.verify.approveLabel', { name }) } },
      t('mod.verify.approve'));
    const reject = el('button', { class: 'btn btn-danger btn-sm', attrs: { type: 'button', 'aria-label': t('mod.verify.rejectLabel', { name }) } },
      t('mod.verify.reject'));
    approve.disabled = waiting;

    function busy(on) {
      approve.disabled = on || waiting;
      reject.disabled = on;
      card.setAttribute('aria-busy', String(on));
      if (!on) card.removeAttribute('aria-busy');
    }

    async function decide(decision) {
      error.clear();
      reason.setError(null);
      const opts = {};
      if (decision === 'verify' && person) {
        opts.legalName = legal.input.value;
        opts.adultConfirmed = adult.checked;
        if (!opts.legalName.trim() || !opts.adultConfirmed) {
          error.show(t('refusal.reason_needed_person'));
          (opts.legalName.trim() ? adult : legal.input).focus();
          return;
        }
      }
      if (decision === 'reject') {
        opts.reason = reason.input.value;
        if (!opts.reason.trim()) {
          reason.setError(t('refusal.reason_needed'));
          reason.input.focus();
          return;
        }
      }
      busy(true);
      let result;
      try {
        result = await decideVerification(r.user_id, decision, opts);
      } catch (err) {
        if (!card.isConnected) return;
        busy(false);
        const m = errorMessage(err, 'moderation');
        error.show(m.key === 'refusal.reason_needed' && decision === 'verify' ? t('refusal.reason_needed_person') : t(m.key, m.params));
        return;
      }
      hideDocs();
      const done = t(decision === 'verify' ? 'mod.verify.approved' : 'mod.verify.rejected', { name });
      if (result.documentsDeleted) {
        toast(done, 'success');
        if (card.isConnected) cardGone(card);
        return;
      }
      // The decision stands; the files go with the daily clean-up.
      if (!card.isConnected) return;
      mount(actions, null);
      mount(status, el('p', { class: 'note note-warning' }, `${done} ${t('refusal.documents_remain')}`));
    }
    approve.addEventListener('click', () => decide('verify'));
    reject.addEventListener('click', () => decide('reject'));

    const actions = el('div', { class: 'stack mod-decide' },
      legal ? legal.root : null,
      adult ? el('label', { class: 'switch', attrs: { for: adult.id } }, adult, el('span', {}, t('mod.verify.adult'))) : null,
      el('div', { class: 'mod-actions' }, approve),
      reason.root,
      el('div', { class: 'mod-actions' }, reject),
      error.node);

    const card = el('article', { class: 'card mod-card', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id, tabindex: '-1' } }, name),
        el('span', { class: 'badge' }, t(person ? 'mod.verify.kind.person' : 'mod.verify.kind.company'))),
      el('p', { class: 'muted small' }, t('mod.verify.requested', { ago: relativeTime(r.requested_at) }),
        ' · ', memberSince(r.created_at)),
      details([
        [t('mod.verify.fullName'), r.full_name],
        [t('mod.verify.birthYear'), birth],
        ...companyRows,
      ]),
      person && r.name_changed_from ? el('p', { class: 'wrap-anywhere' }, t('mod.verify.nameBefore', { name: r.name_changed_from })) : null,
      waiting ? el('div', { class: 'note note-warning' },
        el('p', { class: 'mod-waiting' }, el('strong', {}, t('mod.verify.waitingDocs'))),
        el('p', {}, t('mod.verify.waitingDocsBody'))) : null,
      Array.isArray(r.documents) && r.documents.length
        ? el('div', { class: 'mod-docs-box' }, show, el('p', { class: 'muted small' }, t('mod.verify.showNote')), docs)
        : null,
      actions, status);
    return card;
  }

  function docNode(f) {
    const label = t(`mod.verify.slot.${f.slot}`);
    let body;
    if (f.kind === 'image') body = el('img', { attrs: { src: f.url, alt: label } });
    else if (f.kind === 'pdf') {
      const a = el('a', { class: 'btn btn-sm', attrs: { href: f.url, rel: 'noopener noreferrer' } }, t('mod.verify.download', { name: `${f.slot}.pdf` }));
      a.download = `${f.slot}.pdf`;
      body = a;
    } else body = el('p', { class: 'note note-warning' }, t('mod.verify.refusedFile'));
    return el('figure', { class: 'mod-doc' }, el('figcaption', { class: 'field-label' }, label), body);
  }

  // ---- reports ---------------------------------------------------------------------

  async function loadReports() {
    const rows = await reportQueue({ signal });
    return [
      el('h2', {}, t('mod.report.title')),
      rows.length
        ? el('ul', { class: 'mod-list' }, ...rows.map((r) => el('li', {}, reportCard(r))))
        : empty({ title: t('mod.report.empty'), level: 3 }),
    ];
  }

  // A known reason in this page's language, with the reporter's own words as written.
  function reasonText(stored) {
    const parts = reasonParts(stored);
    if (!parts) return stored;
    const label = t(`report.reason.${parts.key}`);
    return parts.details ? `${label}: ${parts.details}` : label;
  }

  function reasonList(reasons) {
    const counts = new Map();
    for (const x of Array.isArray(reasons) ? reasons : []) {
      const k = reasonText(String(x || '').trim());
      if (k) counts.set(k, (counts.get(k) || 0) + 1);
    }
    return el('ul', { class: 'mod-reasons' },
      ...[...counts].map(([text, c]) => el('li', { class: 'wrap-anywhere' }, c > 1 ? `${text} (${c}×)` : text)));
  }

  function reportCard(r) {
    const kind = String(r.target_kind || '');
    const account = ACCOUNT_KINDS.has(kind);
    const own = r.own_case === true;
    const id = fid(`rep-${kind}-${r.target_id}`);
    const helpId = `${id}-help`;
    const error = formError();
    const note = field({ id: `${id}-note`, label: t('mod.report.note'), maxLength: 500, autocomplete: 'off' });
    const button = (decision, cls) => el('button', {
      class: `btn btn-sm ${cls}`, attrs: { type: 'button', 'aria-describedby': helpId },
    }, t(`mod.report.${decision}`));
    const restore = button('restore', '');
    const uphold = button('uphold', 'btn-danger');
    if (own) {
      for (const b of [restore, uphold]) b.disabled = true;
      note.input.disabled = true;
    }

    async function resolve(decision) {
      error.clear();
      for (const b of [restore, uphold]) b.disabled = true;
      try {
        await resolveReport(kind, r.target_id, decision, note.input.value);
      } catch (err) {
        if (!card.isConnected) return;
        for (const b of [restore, uphold]) b.disabled = false;
        error.show(t(errorMessage(err, 'moderation').key));
        return;
      }
      toast(t(decision === 'restore' ? 'mod.report.restored' : 'mod.report.upheld'), 'success');
      if (card.isConnected) cardGone(card);
    }
    restore.addEventListener('click', () => resolve('restore'));
    uphold.addEventListener('click', () => resolve('uphold'));

    const content = String(r.content || '').trim();
    const card = el('article', { class: 'card mod-card', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id, tabindex: '-1' } }, t(`mod.kind.${kind}`)),
        r.acted_on ? el('span', { class: 'badge badge-unverified' }, t(account ? 'mod.report.limited' : 'mod.report.hidden')) : null),
      el('p', { class: 'muted small' }, t('mod.report.reporters', { count: Number(r.reporters) || 0 }),
        ' · ', t('mod.report.last', { ago: relativeTime(r.last_reported) })),
      el('h4', {}, t('mod.report.reasons')),
      reasonList(r.reasons),
      el('h4', {}, t('mod.report.content')),
      content ? el('p', { class: 'prewrap wrap-anywhere mod-content' }, content) : el('p', { class: 'muted' }, t('mod.report.noContent')),
      r.account_id ? el('p', {}, el('a', { attrs: { href: href('profile', { id: r.account_id }) } }, t('mod.report.account'))) : null,
      // A review: whom it is about (someone under 18, maybe).
      r.about_id ? el('p', {}, el('a', { attrs: { href: href('profile', { id: r.about_id }) } }, t('mod.report.about'))) : null,
      own ? el('p', { class: 'note note-warning' }, t('refusal.own_case')) : null,
      el('p', { class: 'muted small', attrs: { id: helpId } }, t(account ? 'mod.report.help.account' : 'mod.report.help.content')),
      note.root,
      el('div', { class: 'mod-actions' }, restore, uphold),
      error.node);
    return card;
  }

  // ---- the log ---------------------------------------------------------------------

  async function loadLog() {
    const rows = await recentLog({ signal });
    let names = new Map();
    try { names = await logNames(rows, { signal }); } catch (err) { if (isAbort(err)) throw err; }
    return [
      el('h2', {}, t('mod.log.title')),
      rows.length
        ? el('ul', { class: 'mod-log' }, ...rows.map((r) => logRow(r, names)))
        : empty({ title: t('mod.log.empty'), level: 3 }),
    ];
  }

  function logRow(r, names) {
    const admin = r.action === 'admin';
    // An admin's row names what was done ("Job deleted") and the item as it was then (its title, the start
    // of the post, the person's name); other rows, and older admin rows, the person's name now.
    const kind = admin || r.target_kind === 'verification' ? null : t(`mod.kind.${r.target_kind}`);
    const who = logItem(r) || names.get(r.target_id);
    const fields = admin ? changedFields(r.details) : '';
    return el('li', { class: 'mod-log-row' },
      el('p', {}, el('strong', {}, logAction(r)),
        kind ? [' · ', kind] : null,
        who ? [' · ', el('span', { class: 'wrap-anywhere' }, who)] : null),
      fields ? el('p', { class: 'small' }, t('mod.log.fields', { fields })) : null,
      el('p', { class: 'muted small' }, t('mod.log.by', {
        name: r.moderator_name || t('mod.log.formerModerator'), when: dateTimeText(r.created_at) })),
      r.note ? el('p', { class: 'prewrap wrap-anywhere' }, t('mod.log.note', { note: r.note })) : null);
  }

  // ---- admin: people and moderators ------------------------------------------------

  async function loadAdmin() {
    if (!isAdmin) return empty({ title: t('mod.admin.only'), level: 2 });
    const list = await adminModerators({ signal });
    drawModerators(list);
    return [findBlock(), moderatorsBlock, marketingBlock()];
  }

  /** The admins' Marketing page: the advertisements waiting for review and their controls. */
  function marketingBlock() {
    return el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('mkt-h') } },
      el('h2', { attrs: { id: fid('mkt-h') } }, t('mod.admin.marketingTitle')),
      el('p', { class: 'muted' }, t('mod.admin.marketingLede')),
      el('p', {}, el('a', { class: 'btn btn-sm', attrs: { href: href('marketing') } }, t('mod.admin.marketingOpen'))));
  }

  const modsHeading = el('h2', { attrs: { id: fid('mods-h'), tabindex: '-1' } }, t('mod.admin.modsTitle'));
  const modList = el('ul', { class: 'mod-list mod-people' });
  const moderatorsBlock = el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('mods-h') } },
    modsHeading, el('p', { class: 'muted' }, t('mod.admin.modsLede')), modList);

  function drawModerators(list) {
    mount(modList, list.length ? list.map((m) => el('li', {}, moderatorCard(m)))
      : el('li', {}, empty({ title: t('mod.admin.modsEmpty'), level: 3 })));
  }

  async function reloadModerators() {
    try {
      drawModerators(await adminModerators({ signal }));
    } catch (err) {
      if (!isAbort(err)) console.warn('could not load the moderators', err);
    }
  }

  function badges(p) {
    return [
      p.is_admin ? el('span', { class: 'badge badge-new' }, t('mod.admin.badge.admin')) : null,
      !p.is_admin && p.is_moderator ? el('span', { class: 'badge' }, t('mod.admin.badge.moderator')) : null,
      p.restricted ? el('span', { class: 'badge badge-unverified' }, t('mod.report.limited')) : null,
    ];
  }

  function nameLink(id, name) {
    return el('a', { class: 'wrap-anywhere', attrs: { href: href('profile', { id }) } }, name);
  }

  /** Add or remove a moderator, asked first; answers whether it was done. */
  async function changeModerator(userId, name, add) {
    let answer = null;
    const done = await openDialog({
      title: t(add ? 'mod.admin.addTitle' : 'mod.admin.removeTitle', { name }),
      body: t(add ? 'mod.admin.addBody' : 'mod.admin.removeBody'),
      confirmLabel: t(add ? 'mod.admin.add' : 'mod.admin.remove'),
      danger: !add,
      onConfirm: async () => {
        try {
          answer = add ? await adminAddModerator(userId) : await adminRemoveModerator(userId);
          return null;
        } catch (err) {
          return modRefusal(err);
        }
      },
    });
    if (!done) return null;
    toast(t(answer === 'admin' ? 'mod.admin.isAdmin' : add ? 'mod.admin.added' : 'mod.admin.removed', { name }), 'success');
    return answer;
  }

  function moderatorCard(m) {
    const name = m.display_name || t('notif.formerMember');
    const id = fid(`mod-${m.user_id}`);
    const self = me && me.id === m.user_id;
    let remove = null;
    if (!m.is_admin && !self) {
      remove = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-label': t('mod.admin.removeName', { name }) } },
        t('mod.admin.remove'));
      remove.addEventListener('click', async () => {
        if (!(await changeModerator(m.user_id, name, false))) { if (remove.isConnected) remove.focus(); return; }
        await reloadModerators();
        modsHeading.focus();
      });
    }
    return el('article', { class: 'card mod-card mod-person', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id } }, nameLink(m.user_id, name)),
        el('span', { class: 'mod-badges' }, ...badges({ ...m, is_moderator: !m.is_admin }))),
      el('p', { class: 'muted small' }, m.role ? `${t(`feed.role.${m.role}`)} · ` : '',
        t('mod.admin.since', { date: dateTimeText(m.created_at) })),
      m.note ? el('p', { class: 'prewrap wrap-anywhere' }, t('mod.log.note', { note: m.note })) : null,
      self ? el('p', { class: 'muted small' }, t('mod.admin.you')) : null,
      remove ? el('div', { class: 'mod-actions' }, remove) : null);
  }

  function findBlock() {
    const headId = fid('find-h');
    const inputId = fid('find');
    const hintId = fid('find-hint');
    const errId = fid('find-err');
    const input = el('input', { class: 'input', attrs: { id: inputId, type: 'search', autocomplete: 'off', maxlength: '100',
      'aria-describedby': hintId } });
    const err = el('p', { class: 'field-error', attrs: { id: errId }, hidden: true });
    const go = el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } }, t('mod.admin.search'));
    const status = el('p', { class: 'muted small mod-find-status', attrs: { role: 'status' } });
    const results = el('ul', { class: 'mod-list mod-people' });
    const setErr = (text) => {
      err.textContent = text || '';
      err.hidden = !text;
      if (text) {
        input.setAttribute('aria-invalid', 'true');
        input.setAttribute('aria-describedby', `${hintId} ${errId}`);
      } else {
        input.removeAttribute('aria-invalid');
        input.setAttribute('aria-describedby', hintId);
      }
    };
    let busy = false;
    const form = el('form', { class: 'mod-search', attrs: { role: 'search', 'aria-labelledby': headId, novalidate: true },
      on: { submit: async (e) => {
        e.preventDefault();
        if (busy) return;
        const q = input.value.trim();
        if (q.length < FIND_MIN) { setErr(t('refusal.query_short')); input.focus(); return; }
        setErr(null);
        busy = true;
        go.setAttribute('aria-busy', 'true');
        status.textContent = t('mod.admin.searching');
        try {
          const people = await adminFindUsers(q, { signal });
          mount(results, people.map((p) => el('li', {}, personCard(p))));
          status.textContent = !people.length ? t('mod.admin.none')
            : t(people.length >= 20 ? 'mod.admin.foundMore' : 'mod.admin.found', { count: people.length });
        } catch (ex) {
          if (isAbort(ex) || (signal && signal.aborted)) return;
          status.textContent = '';
          setErr(modRefusal(ex));
        } finally {
          busy = false;
          go.removeAttribute('aria-busy');
        }
      } } },
      el('label', { class: 'field-label', attrs: { for: inputId } }, t('mod.admin.findLabel')),
      el('p', { class: 'field-hint', attrs: { id: hintId } }, t('mod.admin.findHint')),
      el('div', { class: 'composer-row' }, input, go),
      err);
    return el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': headId } },
      el('h2', { attrs: { id: headId } }, t('mod.admin.findTitle')),
      el('p', { class: 'muted' }, t('mod.admin.findLede')),
      form, status, results);
  }

  function personCard(p) {
    const state = { ...p };
    const name = p.display_name || t('notif.formerMember');
    const id = fid(`person-${p.id}`);
    const self = me && me.id === p.id;
    const badgeBox = el('span', { class: 'mod-badges' });
    const limit = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } });
    const moderator = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } });
    function draw() {
      mount(badgeBox, badges(state));
      limit.textContent = t(state.restricted ? 'mod.admin.lift' : 'mod.admin.limit');
      limit.setAttribute('aria-label', t(state.restricted ? 'mod.admin.liftName' : 'mod.admin.limitName', { name }));
      limit.classList.toggle('btn-danger', !state.restricted);
      moderator.hidden = !!state.is_admin;
      moderator.textContent = t(state.is_moderator ? 'mod.admin.remove' : 'mod.admin.add');
      moderator.setAttribute('aria-label', t(state.is_moderator ? 'mod.admin.removeName' : 'mod.admin.addName', { name }));
    }
    limit.addEventListener('click', async () => {
      const on = !state.restricted;
      const done = await confirmModeration({
        title: t(on ? 'mod.admin.limitTitle' : 'mod.admin.liftTitle', { name }),
        body: t(on ? 'mod.admin.limitBody' : 'mod.admin.liftBody'),
        confirmLabel: t(on ? 'mod.admin.limit' : 'mod.admin.lift'),
        hint: t(on ? 'mod.reason.toPerson' : 'mod.reason.logOnly'),
        danger: on,
        run: async (reason) => { state.restricted = await adminSetRestricted(p.id, on, reason); },
      });
      draw();
      if (limit.isConnected) limit.focus();
      if (done) toast(t(on ? 'mod.admin.limited' : 'mod.admin.lifted', { name }), 'success');
    });
    moderator.addEventListener('click', async () => {
      const add = !state.is_moderator;
      const answer = await changeModerator(p.id, name, add);
      if (answer) {
        if (answer === 'admin') state.is_admin = true;
        else state.is_moderator = add;
        draw();
        await reloadModerators();
      }
      if (moderator.isConnected && !moderator.hidden) moderator.focus();
      else if (limit.isConnected) limit.focus();
    });
    draw();
    return el('article', { class: 'card mod-card mod-person', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id } }, nameLink(p.id, name)),
        badgeBox),
      el('p', { class: 'muted small' }, p.role ? `${t(`feed.role.${p.role}`)} · ` : '', memberSince(p.created_at)),
      self ? el('p', { class: 'muted small' }, t('mod.admin.you'))
        : el('div', { class: 'mod-actions' }, limit, moderator));
  }

  await load({ first: true });
  return root;
}
