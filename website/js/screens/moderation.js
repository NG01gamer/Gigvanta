// Moderation (#/moderation[/verifications|listings|support|reports|log|admin|users], Gigvanta's moderators only):
// verification requests with a logged look at the ID files, new employers' first
// listings waiting for review (approve, or decline with a reason), the private
// support requests (admins all of them; moderators only those from signed-in adults that
// aren't about safety: reply to a signed-in sender, a mailto link for a signed-out one, mark
// resolved), the open reports
// with Restore and Uphold, and the log of recent decisions; for admins also
// Admin: finding an account to limit its messaging to under-18s (or lift that),
// the moderators, to add and remove, and a link to Marketing (#/marketing); and
// Users (#/moderation/users[?user=<id>]): an account's suspension status and
// history, suspending it with a reason and an optional end date, lifting it, and
// the accounts suspended now. A report about an account links there. The server
// checks every call; this page only shows what it allows.
//
// No polling here: the lists change when someone acts, so there is a Refresh
// button. ID files load only when "Show documents" is pressed (that look is what
// is recorded); images show only as <img>, a PDF only as a download link, and
// their URLs are revoked when the documents are hidden, the list is refreshed,
// the card goes or the page is left.
import { el, mount } from '../core/dom.js';
import { t, tList, hasText, getLang } from '../core/i18n.js';
import { href } from '../core/router.js';
import { relativeTime, dateTimeText, memberSince, ageFromBirthYear, longDate } from '../core/format.js';
import { aresLookup, legalFormName, namesMatch } from '../api/ares.js';
import { errorMessage } from '../core/refusals.js';
import { verificationQueue, openDocuments, decideVerification, reportQueue, resolveReport, recentLog, logNames,
  aresLink, safeWebsite, adminModerators, adminFindUsers, adminSetRestricted, adminAddModerator, adminRemoveModerator,
  FIND_MIN, adminSuspend, adminLiftSuspension, adminSuspension, adminSuspensions, suspensionEnd, SUSPEND_MAX_DAYS,
  SUSPEND_REASON_MAX, listingQueue, decideListing, LISTING_REASON_MAX } from '../api/moderation.js';
import { payText, placeText, categoryLabel } from '../core/format.js';
import { scheduleText } from '../core/scheduleText.js';
import { pragueToday, addDays } from '../core/schedule.js';
import { suspensionContact } from '../api/http.js';
import { getMe } from '../core/store.js';
import { openDialog } from '../ui/dialog.js';
import { confirmModeration, modRefusal } from '../ui/modDialog.js';
import { field } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { reasonParts } from '../api/reports.js';
import { supportQueue, replySupport, markSupportDone, mailtoFor, SUPPORT_MAX, SUPPORT_PAGE } from '../api/support.js';

const SECTIONS = ['verifications', 'listings', 'support', 'reports', 'log', 'admin', 'users'];
const ADMIN_SECTIONS = new Set(['admin', 'users']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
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
  const d = r && (r.action === 'admin' || r.action === 'listing') && r.details && typeof r.details === 'object' ? r.details : {};
  const text = (v) => (typeof v === 'string' ? v.trim() : '');
  const quoted = text(d.title) || text(d.excerpt);
  if (quoted) return t('mod.log.item', { text: quoted });
  // A deleted job's review keeps no title (unless the job was reported).
  if (r && r.action === 'listing' && d.deleted === true) return t('mod.log.deletedJob');
  return text(d.name);
}

const SUSPENSION_DECISIONS = ['suspend', 'lift_suspension', 'suspension_ended'];

/** "2 jobs, 1 post, 0 comments": what a suspension hid or brought back ({jobs, posts, comments}). */
export function hiddenText(h) {
  const n = (k) => Math.max(0, Number(h && h[k]) || 0);
  return [t('mod.users.count.jobs', { count: n('jobs') }), t('mod.users.count.posts', { count: n('posts') }),
    t('mod.users.count.comments', { count: n('comments') })].join(', ');
}

/** Until when a suspension holds, in words: until lifted, or until a time (Prague's clock). */
export function untilText(until) {
  return until ? t('mod.users.until', { when: dateTimeText(until) }) : t('mod.users.untilLifted');
}

/** A refused suspend or lift in words: the suspension's own sentences for an admin or one's own account. */
export function suspendRefusal(err) {
  const hint = err && err.hint;
  if (hint === 'is_admin') return t('mod.users.err.isAdmin');
  if (hint === 'own_case') return t('mod.users.err.own');
  return modRefusal(err);
}

/** What one log row says was done, in words. */
export function logAction(r) {
  if (r.action === 'admin' && SUSPENSION_DECISIONS.includes(r.decision)) return t(`mod.log.admin.${r.decision}`);
  if (r.action === 'admin') {
    const key = r.decision === 'delete' ? `mod.log.admin.delete.${r.target_kind}` : `mod.log.admin.${r.decision}`;
    return hasText(key) ? t(key) : String(r.decision || '');
  }
  if (r.action === 'listing') {
    return ['approve', 'decline'].includes(r.decision) ? t(`mod.log.listing.${r.decision}`) : String(r.decision || '');
  }
  if (r.action === 'support') {
    return ['reply', 'done', 'reopen'].includes(r.decision) ? t(`mod.log.support.${r.decision}`) : String(r.decision || '');
  }
  const known = ['verify', 'reject', 'opened', 'restore', 'uphold'].includes(r.decision);
  return known ? t(`mod.log.${r.decision}`) : String(r.decision || '');
}

export async function render({ params, query, signal }) {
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
    ...SECTIONS.filter((s) => !ADMIN_SECTIONS.has(s) || isAdmin).map((s) => el('a', {
      class: 'pill', attrs: { href: sectionHref(s), ...(s === section ? { 'aria-current': 'page' } : {}) },
    }, t(`mod.tab.${s}`))));
  const refresh = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } }, t('mod.refresh'));
  const panel = el('div', { class: 'mod-panel' });
  const root = el('section', { class: 'wrap screen moderation' },
    h1, el('p', { class: 'lede' }, t('mod.lede')), tabs,
    el('div', { class: 'mod-toolbar' }, refresh),
    panel);

  const LOADERS = { verifications: loadVerifications, listings: loadListings, support: loadSupport, reports: loadReports,
    log: loadLog, admin: loadAdmin, users: loadUsers };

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
      const emptyKey = { reports: 'mod.report.empty', listings: 'mod.listings.empty', support: 'mod.support.empty' }[section]
        || 'mod.verify.empty';
      list.replaceWith(empty({ title: t(emptyKey), level: 3 }));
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

  /**
   * The business register's record for a company's IČO, looked up in this browser when the
   * moderator asks (api/ares.js): registered name, seat, legal form, founding and whether it
   * is active, beside the name the employer gave. If the register can't be read, the plain
   * link to its page stays.
   */
  function aresPanel(ico, givenName, idBase, onFound = null) {
    const link = aresLink(ico);
    if (!link) return null;
    const out = el('div', { class: 'mod-ares-result', attrs: { 'aria-live': 'polite' } });
    const ask = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-controls': `${idBase}-ares` } },
      t('mod.ares.check'));
    out.id = `${idBase}-ares`;
    const linkNode = () => el('a', { attrs: { href: link, target: '_blank', rel: 'noopener noreferrer' } }, t('mod.verify.ares'));
    ask.addEventListener('click', async () => {
      ask.disabled = true;
      ask.setAttribute('aria-busy', 'true');
      mount(out, el('p', { class: 'muted small' }, t('mod.ares.checking')));
      let answer;
      try {
        answer = await aresLookup(ico, { signal });
      } catch (err) {
        if (isAbort(err) || (signal && signal.aborted)) return;
        console.warn('could not read ARES', err);
        mount(out, el('p', { class: 'note note-warning' }, t('mod.ares.failed'), ' ', linkNode()));
        ask.disabled = false;
        ask.removeAttribute('aria-busy');
        return;
      }
      ask.removeAttribute('aria-busy');
      ask.remove();
      if (!answer.found) {
        mount(out, el('p', { class: 'note note-warning' }, t('mod.ares.notFound'), ' ', linkNode()));
        return;
      }
      const e = answer.entity;
      if (onFound) onFound(e);
      const lang = getLang();
      const form = e.legalForm ? (legalFormName(e.legalForm, lang) || t('mod.ares.formCode', { code: e.legalForm })) : null;
      const match = givenName ? namesMatch(givenName, e.name) : null;
      mount(out, [
        details([
          [t('mod.ares.name'), e.name],
          [t('mod.ares.address'), e.address],
          [t('mod.ares.form'), form],
          [t('mod.ares.founded'), e.founded ? longDate(e.founded, lang) : null],
          [t('mod.ares.status'), e.active
            ? el('span', { class: 'badge badge-verified' }, t('mod.ares.active'))
            : el('span', { class: 'badge badge-unverified' },
              e.ended ? t('mod.ares.ended', { date: longDate(e.ended, lang) }) : t('mod.ares.endedNoDate'))],
        ]),
        match === null ? null : el('p', { class: match ? 'note mod-ares-match' : 'note note-warning mod-ares-match' },
          match ? t('mod.ares.match') : t('mod.ares.mismatch', { name: givenName })),
        e.legalForm === '101' ? el('p', { class: 'muted small' }, t('mod.ares.homeAddress')) : null,
        el('p', { class: 'muted small' }, t('mod.ares.note'), ' ', linkNode()),
      ]);
    });
    return el('section', { class: 'mod-ares', attrs: { 'aria-label': t('mod.ares.title') } },
      el('h4', {}, t('mod.ares.title')),
      el('p', { class: 'muted small' }, t('mod.ares.lede')),
      ask, out);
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
    // A company: how the moderator confirmed that this person acts for it, and its name in the
    // register, which the badge shows (20261229000400_listing_support_checks.sql). The business email
    // code is the only way (20261229000600_review_followups.sql).
    const link = person ? null : field({ id: `${id}-link`, label: t('mod.verify.link'), hint: t('mod.verify.linkHint'),
      type: 'select', placeholder: t('mod.verify.linkChoose'),
      options: [['business_email', t('mod.verify.link.business_email')]] });
    const registered = person ? null : field({ id: `${id}-registered`, label: t('mod.verify.registeredName'),
      hint: t('mod.verify.registeredNameHint'), maxLength: 200, autocomplete: 'off' });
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
      if (decision === 'verify' && !person) {
        link.setError(null);
        registered.setError(null);
        opts.link = link.input.value;
        opts.registeredName = registered.input.value;
        if (!opts.link) {
          link.setError(t('refusal.company_link_needed'));
          link.input.focus();
          return;
        }
        if (!opts.registeredName.trim()) {
          registered.setError(t('refusal.registered_name_needed'));
          registered.input.focus();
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
      link ? link.root : null,
      registered ? registered.root : null,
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
      person ? null : aresPanel(r.ico, r.company_name, id, (e) => {
        // The register's name, for the badge, unless the moderator wrote one already.
        if (registered && !registered.input.value.trim()) registered.input.value = e.name;
      }),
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

  // ---- new listings ------------------------------------------------------------------

  async function loadListings() {
    const rows = await listingQueue({ signal });
    // The server sends at most 200, taken in turn from each employer; queue_total counts them all.
    const total = rows.length ? Number(rows[0].queue_total) || rows.length : 0;
    return [
      el('h2', {}, t('mod.listings.title')),
      el('p', { class: 'muted' }, t('mod.listings.lede')),
      total > rows.length ? el('p', { class: 'note' }, t('mod.listings.more', { shown: rows.length, total })) : null,
      rows.length
        ? el('ul', { class: 'mod-list' }, ...rows.map((r) => el('li', {}, listingCard(r))))
        : empty({ title: t('mod.listings.empty'), level: 3 }),
    ];
  }

  /** The employer's verification in words: a badge they have, or where their request stands. */
  function verificationWords(r) {
    if (r.employer_verification === 'company' || r.employer_verification === 'person') {
      return t(`mod.listings.verified.${r.employer_verification}`);
    }
    if (r.verification_state === 'pending') return t('mod.listings.verifyPending');
    if (r.verification_state === 'rejected') return t('mod.listings.verifyRejected');
    return t('mod.listings.unverified');
  }

  /**
   * A listing's card. `changed`: the employer changed the job while the moderator had it open
   * (hint listing_changed); the card is drawn again from the queue and says so.
   */
  function listingCard(r, changed = false) {
    const title = String(r.title || '');
    const id = fid(`job-${r.id}`);
    const error = formError();
    const name = r.employer_name || t('notif.formerMember');
    const ares = r.verification_kind === 'company' ? aresLink(r.ico) : null;
    const when = r.schedule_kind ? scheduleText(r, getLang()) : '';
    const reason = field({ id: `${id}-reason`, label: t('mod.listings.reason'), hint: t('mod.listings.reasonHint'),
                           type: 'textarea', maxLength: LISTING_REASON_MAX });
    const approve = el('button', { class: 'btn btn-primary btn-sm',
      attrs: { type: 'button', 'aria-label': t('mod.listings.approveLabel', { title }) } }, t('mod.listings.approve'));
    const decline = el('button', { class: 'btn btn-danger btn-sm',
      attrs: { type: 'button', 'aria-label': t('mod.listings.declineLabel', { title }) } }, t('mod.listings.decline'));

    async function decide(decision) {
      error.clear();
      reason.setError(null);
      const text = reason.input.value;
      if (decision === 'decline' && !text.trim()) {
        reason.setError(t('refusal.reason_needed'));
        reason.input.focus();
        return;
      }
      approve.disabled = true;
      decline.disabled = true;
      card.setAttribute('aria-busy', 'true');
      try {
        await decideListing(r.id, decision, decision === 'decline' ? text : null, r.version);
      } catch (err) {
        if (!card.isConnected) return;
        if (err && err.hint === 'listing_changed') {
          await reloadListing(card, r.id);
          return;
        }
        approve.disabled = false;
        decline.disabled = false;
        card.removeAttribute('aria-busy');
        error.show(modRefusal(err));
        return;
      }
      toast(t(decision === 'approve' ? 'mod.listings.approved' : 'mod.listings.declined', { title }), 'success');
      if (card.isConnected) cardGone(card);
    }
    approve.addEventListener('click', () => decide('approve'));
    decline.addEventListener('click', () => decide('decline'));

    const flags = [
      r.resubmitted ? el('span', { class: 'badge' }, t('mod.listings.resubmitted')) : null,
      // Schedule details in the employer's own words on a job open to under-18s (20261229000600_review_followups.sql).
      r.youth_details ? el('span', { class: 'badge badge-warning' }, t('mod.listings.youthDetails')) : null,
      r.suspended ? el('span', { class: 'badge badge-unverified' }, t('mod.listings.suspended')) : null,
      r.restricted ? el('span', { class: 'badge badge-unverified' }, t('mod.listings.restricted')) : null,
    ].filter(Boolean);
    const card = el('article', { class: 'card mod-card', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { class: 'wrap-anywhere', attrs: { id, tabindex: '-1' } }, title),
        ...flags),
      el('p', { class: 'muted small' }, t('mod.listings.posted', { ago: relativeTime(r.created_at) })),
      details([
        [t('mod.listings.employer'), el('a', { attrs: { href: href('profile', { id: r.employer_id }) } }, name)],
        [t('mod.listings.account'), memberSince(r.employer_created_at)],
        [t('mod.listings.verification'), verificationWords(r)],
        [t('mod.verify.companyName'), r.verification_kind === 'company' ? r.company_name : null],
        [t('mod.verify.ico'), r.verification_kind === 'company' && r.ico ? [r.ico, ares ? [' ', el('a', {
          attrs: { href: ares, target: '_blank', rel: 'noopener noreferrer' } }, t('mod.verify.ares'))] : null] : null],
        [t('mod.verify.fullName'), r.full_name],
        [t('mod.listings.otherJobs'), String(Math.max(0, Number(r.other_jobs) || 0))],
      ]),
      r.verification_kind === 'company' ? aresPanel(r.ico, r.company_name, id) : null,
      el('h4', {}, t('mod.listings.job')),
      details([
        [t('mod.listings.category'), r.category ? categoryLabel(r.category) : null],
        [t('mod.listings.place'), placeText(r, { long: true })],
        [t('mod.listings.pay'), payText(r.payment, r.payment_type)],
        [t('mod.listings.when'), when || null],
        [t('mod.listings.details'), r.duration],
        [t('mod.listings.minAge'), r.min_age != null ? String(r.min_age) : null],
        [t('mod.listings.skills'), r.skills],
      ]),
      el('p', { class: 'prewrap wrap-anywhere mod-content' }, String(r.description || '')),
      // Open to people under 18: every such job waits for a moderator, who checks it against the
      // youth rules (20261229000600_review_followups.sql); the text checks only refuse early.
      r.youth ? el('div', { class: 'notice-warning youth-checklist', attrs: { role: 'note' } },
        el('p', {}, el('strong', {}, t('mod.listings.youthTitle'))),
        el('ul', {}, ...tList('mod.listings.youthRules').map((x) => el('li', {}, x)))) : null,
      el('div', { class: 'stack mod-decide' },
        el('div', { class: 'mod-actions' }, approve),
        reason.root,
        el('div', { class: 'mod-actions' }, decline),
        error.node));
    if (changed) error.show(t('refusal.listing_changed'));
    return card;
  }

  /** Draws a listing's card again as the queue has it now, or takes it away once it left the queue. */
  async function reloadListing(card, jobId) {
    let fresh = null;
    try {
      fresh = (await listingQueue({ signal })).find((x) => x.id === jobId) || null;
    } catch (err) {
      if (isAbort(err) || (signal && signal.aborted)) return;
    }
    if (!card.isConnected) return;
    if (!fresh) {
      toast(t('mod.listings.gone'), 'info');
      cardGone(card);
      return;
    }
    const next = listingCard(fresh, true);
    card.replaceWith(next);
    const h = next.querySelector('h3');
    if (h) h.focus();
  }

  // ---- support requests --------------------------------------------------------------

  async function loadSupport() {
    const done = query && typeof query.get === 'function' && query.get('state') === 'done';
    const offset = Math.max(0, Math.floor(Number(query && typeof query.get === 'function' && query.get('from')) || 0));
    const rows = await supportQueue(done ? 'done' : 'new', { signal, offset });
    const filter = el('nav', { class: 'pills', attrs: { 'aria-label': t('mod.support.filter') } },
      ...[['new', 'mod.support.showNew'], ['done', 'mod.support.showDone']].map(([v, k]) => el('a', {
        class: 'pill', attrs: { href: v === 'done' ? `${sectionHref('support')}?state=done` : sectionHref('support'),
                                ...((v === 'done') === done ? { 'aria-current': 'page' } : {}) },
      }, t(k))));
    // The server sends SUPPORT_PAGE at a time; queue_total counts every request the caller may open,
    // so a request past the first page is never silently out of reach.
    const total = rows.length ? Number(rows[0].queue_total) || rows.length : 0;
    const pageHref = (from) => {
      const q = [done ? 'state=done' : null, from > 0 ? `from=${from}` : null].filter(Boolean).join('&');
      return q ? `${sectionHref('support')}?${q}` : sectionHref('support');
    };
    const paging = total > rows.length
      ? el('div', { class: 'stack' },
          el('p', { class: 'note' }, t('mod.support.more', { first: offset + 1, last: offset + rows.length, total })),
          el('p', { class: 'mod-actions' },
            offset > 0 ? el('a', { class: 'btn btn-sm', attrs: { href: pageHref(Math.max(0, offset - SUPPORT_PAGE)) } },
                            t('mod.support.prevPage')) : null,
            offset + rows.length < total
              ? el('a', { class: 'btn btn-sm', attrs: { href: pageHref(offset + SUPPORT_PAGE) } }, t('mod.support.nextPage'))
              : null))
      : null;
    return [
      el('h2', {}, t('mod.support.title')),
      el('p', { class: 'muted' }, t(isAdmin ? 'mod.support.lede' : 'mod.support.ledeModerator')),
      filter,
      paging,
      rows.length
        ? el('ul', { class: 'mod-list' }, ...rows.map((r) => el('li', {}, supportCard(r))))
        : empty({ title: t(done ? 'mod.support.emptyDone' : 'mod.support.empty'), level: 3 }),
    ];
  }

  function supportCard(r) {
    const id = fid(`support-${r.id}`);
    const error = formError();
    const topic = t(`support.topic.${r.topic}`);
    const replies = Array.isArray(r.replies) ? r.replies : [];
    const repliesList = el('ul', { class: 'support-replies' }, ...replies.map(replyItem));
    repliesList.hidden = !replies.length;
    const actions = el('div', { class: 'stack mod-decide' });
    const doneBtn = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } },
      t(r.state === 'done' ? 'mod.support.reopen' : 'mod.support.done'));

    function replyItem(x) {
      return el('li', {},
        el('p', { class: 'small muted' }, t('mod.support.repliedBy', {
          name: x.staff_name || t('mod.support.formerStaff'), when: dateTimeText(x.created_at) })),
        el('p', { class: 'prewrap wrap-anywhere' }, String(x.body || '')));
    }

    let from;
    if (r.user_id) {
      from = el('a', { attrs: { href: href('profile', { id: r.user_id }) } }, r.display_name || t('notif.formerMember'));
    } else if (r.email) {
      from = [t('mod.support.signedOut'), ' · ', el('span', { class: 'wrap-anywhere' }, r.email)];
    } else if (!r.signed_in) {
      from = t('mod.support.signedOut');
    } else {
      from = t('mod.support.accountGone');
    }

    if (r.state !== 'done' && r.user_id) {
      // A suspended account can't sign in to read a reply: an adult's email carries the whole
      // reply; to someone who may be under 18 (admins only) it has no text and says an admin will
      // write to the account's address, which the admin then does (mod_support_reply, by_email).
      if (r.possible_minor) actions.append(el('p', { class: 'notice-warning', attrs: { role: 'note' } }, t('mod.support.possibleMinor')));
      if (r.suspended && r.possible_minor) {
        actions.append(el('p', { class: 'muted small' }, t('mod.support.suspendedMinor')));
        if (isAdmin && r.email) {
          actions.append(el('p', { class: 'wrap-anywhere' }, r.email),
            el('div', { class: 'mod-actions' }, el('a', { class: 'btn btn-sm',
              attrs: { href: mailtoFor(r.email, t('mod.support.mailSubject')) } }, t('mod.support.mailto'))));
        }
      } else if (r.suspended) {
        actions.append(el('p', { class: 'muted small' }, t('mod.support.suspendedFull')));
      }
      const text = field({ id: `${id}-reply`, label: t('mod.support.reply'),
                           hint: t(r.suspended && !r.possible_minor ? 'mod.support.replyHintEmail' : 'mod.support.replyHint'),
                           type: 'textarea', maxLength: SUPPORT_MAX, counter: true });
      const send = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'button' } }, t('mod.support.send'));
      send.addEventListener('click', async () => {
        error.clear();
        text.setError(null);
        const body = text.input.value.trim();
        if (!body) {
          text.setError(t('refusal.support_reply_empty'));
          text.input.focus();
          return;
        }
        send.disabled = true;
        try {
          await replySupport(r.id, body);
        } catch (err) {
          send.disabled = false;
          error.show(modRefusal(err));
          return;
        }
        send.disabled = false;
        repliesList.append(replyItem({ body, created_at: new Date().toISOString(), staff_name: getMe() && getMe().displayName }));
        repliesList.hidden = false;
        text.input.value = '';
        text.input.dispatchEvent(new Event('input'));
        toast(t('mod.support.sentToast'), 'success');
      });
      actions.append(text.root, el('div', { class: 'mod-actions' }, send));
    } else if (r.state !== 'done' && r.email && isAdmin) {
      // Signed out: only admins see these (mod_support_queue), as the sender's age is unknown.
      if (r.possible_minor) actions.append(el('p', { class: 'notice-warning', attrs: { role: 'note' } }, t('mod.support.possibleMinor')));
      actions.append(el('p', { class: 'muted small' }, t('mod.support.mailtoHint')),
        el('div', { class: 'mod-actions' }, el('a', { class: 'btn btn-primary btn-sm',
          attrs: { href: mailtoFor(r.email, t('mod.support.mailSubject')) } }, t('mod.support.mailto'))));
    } else if (r.state !== 'done' && !r.signed_in) {
      actions.append(el('p', { class: 'muted small' }, t('mod.support.adminAnswers')));
    } else if (r.state !== 'done') {
      actions.append(el('p', { class: 'muted small' }, t('mod.support.noWay')));
    }

    doneBtn.addEventListener('click', async () => {
      error.clear();
      doneBtn.disabled = true;
      const toDone = r.state !== 'done';
      try {
        await markSupportDone(r.id, toDone);
      } catch (err) {
        doneBtn.disabled = false;
        error.show(modRefusal(err));
        return;
      }
      toast(t(toDone ? 'mod.support.doneToast' : 'mod.support.reopenToast'), 'success');
      if (card.isConnected) cardGone(card);
    });
    actions.append(el('div', { class: 'mod-actions' }, doneBtn), error.node);

    const card = el('article', { class: 'card mod-card', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id, tabindex: '-1' } }, topic),
        r.bot_state === 'unchecked' ? el('span', { class: 'badge badge-warning' }, t('mod.support.unchecked')) : null,
        r.suspended ? el('span', { class: 'badge badge-warning' }, t('mod.support.suspended')) : null),
      el('p', { class: 'muted small' }, t('mod.support.sent', { ago: relativeTime(r.created_at) })),
      details([
        [t('mod.support.from'), from],
        [t('mod.support.account'), r.user_id && r.account_created_at ? memberSince(r.account_created_at) : null],
        [t('mod.support.lang'), r.lang ? r.lang.toUpperCase() : null],
      ]),
      el('p', { class: 'prewrap wrap-anywhere mod-content' }, String(r.message || '')),
      repliesList,
      actions);
    return card;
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
        error.show(modRefusal(err));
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
      // Admins: the account's suspension status, to suspend it from here.
      r.account_id && isAdmin ? el('p', {}, el('a', {
        attrs: { href: href('moderation', { section: 'users' }, { user: r.account_id }) } }, t('mod.report.suspension'))) : null,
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
    return [findBlock({ lede: t('mod.admin.findLede'), card: personCard }), moderatorsBlock, marketingBlock()];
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
      p.suspended ? el('span', { class: 'badge badge-unverified' }, t('mod.users.badge')) : null,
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

  /** Finding an account by name or id; each one found is drawn with `card`. */
  function findBlock({ lede, card }) {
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
          mount(results, people.map((p) => el('li', {}, card(p))));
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
      el('p', { class: 'muted' }, lede),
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

  // ---- admin: suspensions ----------------------------------------------------------

  const statusBox = el('div', { class: 'mod-status' });
  const suspendedHeading = el('h2', { attrs: { id: fid('sus-h'), tabindex: '-1' } }, t('mod.users.listTitle'));
  const suspendedList = el('ul', { class: 'mod-list mod-people' });
  const suspendedBlock = el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('sus-h') } },
    suspendedHeading, el('p', { class: 'muted' }, t('mod.users.listLede')), suspendedList);

  async function loadUsers() {
    if (!isAdmin) return empty({ title: t('mod.admin.only'), level: 2 });
    const asked = query && query.get('user');
    drawSuspended(await adminSuspensions({ signal }));
    if (asked && UUID_RE.test(asked)) await openStatus(asked.toLowerCase(), { focus: false });
    return [statusBox, findBlock({ lede: t('mod.users.findLede'), card: userCard }), suspendedBlock];
  }

  function drawSuspended(list) {
    mount(suspendedList, list.length ? list.map((x) => el('li', {}, suspendedCard(x)))
      : el('li', {}, empty({ title: t('mod.users.listEmpty'), level: 3 })));
  }

  async function reloadSuspended() {
    try {
      drawSuspended(await adminSuspensions({ signal }));
    } catch (err) {
      if (!isAbort(err)) console.warn('could not load the suspended accounts', err);
    }
  }

  /** "Show status" on an account found or listed: its status opens at the top, with focus on its heading. */
  function openButton(userId, name) {
    const b = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-label': t('mod.users.openName', { name }) } },
      t('mod.users.open'));
    b.addEventListener('click', () => openStatus(userId));
    return b;
  }

  function userCard(p) {
    const name = p.display_name || t('notif.formerMember');
    const id = fid(`user-${p.id}`);
    return el('article', { class: 'card mod-card mod-person', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id } }, nameLink(p.id, name)),
        el('span', { class: 'mod-badges' }, ...badges(p))),
      el('p', { class: 'muted small' }, p.role ? `${t(`feed.role.${p.role}`)} · ` : '', memberSince(p.created_at)),
      p.suspended ? el('p', { class: 'small' }, untilText(p.suspended_until)) : null,
      el('div', { class: 'mod-actions' }, openButton(p.id, name)));
  }

  function suspendedCard(x) {
    const name = x.display_name || t('notif.formerMember');
    const id = fid(`sus-${x.user_id}`);
    return el('article', { class: 'card mod-card mod-person', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id } }, nameLink(x.user_id, name)),
        el('span', { class: 'mod-badges' }, el('span', { class: 'badge badge-unverified' }, t('mod.users.badge')))),
      el('p', { class: 'muted small' }, x.role ? `${t(`feed.role.${x.role}`)} · ` : '',
        t('mod.users.sinceShort', { when: dateTimeText(x.created_at) }), ' · ', untilText(x.until)),
      x.reason ? el('p', { class: 'prewrap wrap-anywhere' }, t('mod.users.reasonIs', { reason: x.reason })) : null,
      el('div', { class: 'mod-actions' }, openButton(x.user_id, name)));
  }

  /** Loads an account's status into the box at the top; focus goes to its heading (or the refusal). */
  async function openStatus(userId, { focus = true } = {}) {
    let s;
    try {
      s = await adminSuspension(userId, { signal });
    } catch (err) {
      if (isAbort(err) || (signal && signal.aborted)) throw err;
      const note = el('p', { class: 'note note-warning', attrs: { role: 'alert', tabindex: '-1' } }, suspendRefusal(err));
      mount(statusBox, note);
      if (focus) note.focus();
      return;
    }
    const section = statusSection(s);
    mount(statusBox, section);
    if (focus) section.querySelector('h2').focus();
  }

  function historyRow(h) {
    const ended = h.ended === 'lifted' ? t('mod.users.history.lifted', { when: dateTimeText(h.lifted_at) })
      : h.ended === 'ended' ? t('mod.users.history.ended', { when: dateTimeText(h.lifted_at || h.until) })
        : t('mod.users.history.open');
    return el('li', { class: 'mod-log-row' },
      el('p', {}, el('strong', {}, t('mod.users.history.from', { when: dateTimeText(h.created_at) })), ' · ', untilText(h.until)),
      h.reason ? el('p', { class: 'prewrap wrap-anywhere' }, t('mod.users.reasonIs', { reason: h.reason })) : null,
      el('p', { class: 'muted small' }, ended),
      h.lift_reason ? el('p', { class: 'prewrap wrap-anywhere small' }, t('mod.users.liftReasonIs', { reason: h.lift_reason })) : null);
  }

  function statusSection(s) {
    const name = s.display_name || t('notif.formerMember');
    const headId = fid(`status-${s.user_id}`);
    const self = me && me.id === s.user_id;
    const cur = s.suspended && s.current ? s.current : null;
    const head = el('h2', { attrs: { id: headId, tabindex: '-1' } }, t('mod.users.statusTitle', { name }));
    let action = null;
    let note = null;
    if (cur) {
      action = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-label': t('mod.users.liftName', { name }) } },
        t('mod.users.lift'));
      action.addEventListener('click', () => lift(s, name, action));
    } else if (self) {
      note = t('mod.users.selfNote');
    } else if (s.is_admin) {
      note = t('mod.users.adminNote');
    } else {
      action = el('button', { class: 'btn btn-danger btn-sm', attrs: { type: 'button', 'aria-label': t('mod.users.suspendName', { name }) } },
        t('mod.users.suspend'));
      action.addEventListener('click', () => suspend(s, name, action));
    }
    const history = s.history.filter((h) => !cur || h.id !== cur.id);
    return el('section', { class: 'mod-admin-block card mod-card mod-status-card', attrs: { 'aria-labelledby': headId } },
      head,
      el('div', { class: 'mod-card-head' },
        el('p', { class: 'muted small' }, s.role ? t(`feed.role.${s.role}`) : '', ' ',
          el('a', { attrs: { href: href('profile', { id: s.user_id }) } }, t('mod.users.profile'))),
        el('span', { class: 'mod-badges' }, ...badges({ ...s, suspended: !!cur }))),
      cur
        ? el('div', { class: 'note note-warning' },
          el('p', {}, el('strong', {}, t('mod.users.suspendedNow')), ' ', untilText(cur.until)),
          details([
            [t('mod.users.reason'), cur.reason],
            [t('mod.users.since'), dateTimeText(cur.created_at)],
            [t('mod.users.by'), cur.suspended_by_name || t('mod.log.formerModerator')],
            [t('mod.users.hidden'), hiddenText(cur.hidden)],
          ]),
          cur.signed_out === false ? el('p', {}, t('mod.users.notSignedOut')) : null)
        : el('p', {}, t('mod.users.notSuspended')),
      note ? el('p', { class: 'muted' }, note) : null,
      action ? el('div', { class: 'mod-actions' }, action) : null,
      el('h3', {}, t('mod.users.historyTitle')),
      history.length ? el('ul', { class: 'mod-log' }, ...history.map(historyRow))
        : el('p', { class: 'muted' }, t('mod.users.historyEmpty')));
  }

  /** Suspend: a reason (required) and an optional last day, then the status again. */
  async function suspend(s, name, button) {
    const k = ++seq;
    const reason = field({ id: `sus-${k}-reason`, label: t('mod.users.reasonLabel'), hint: t('mod.users.reasonHint'),
                           type: 'textarea', maxLength: SUSPEND_REASON_MAX, counter: true, required: true });
    const end = field({ id: `sus-${k}-end`, label: t('mod.users.endLabel'), hint: t('mod.users.endHint'), type: 'date' });
    end.input.min = addDays(pragueToday(), 1);
    end.input.max = addDays(pragueToday(), SUSPEND_MAX_DAYS);
    let result = null;
    // Without the owner's contact address the account is sent to the website's contact
    // details (a public page today): say so before suspending (supabase/README.md, item 44).
    const contact = await suspensionContact();
    const done = await openDialog({
      title: t('mod.users.suspendTitle', { name }),
      body: el('div', { class: 'stack mod-dialog' }, el('p', {}, t('mod.users.suspendBody')),
        contact ? null : el('p', { class: 'note note-warning' }, t('mod.users.noContact')), reason.root, end.root),
      confirmLabel: t('mod.users.suspend'),
      danger: true,
      onConfirm: async () => {
        const why = reason.input.value.trim();
        if (!why) { reason.input.focus(); return t('refusal.reason_required'); }
        const day = end.input.value;
        let until = null;
        if (day) {
          until = suspensionEnd(day, pragueToday(), addDays(pragueToday(), SUSPEND_MAX_DAYS));
          if (!until) { end.input.focus(); return t('refusal.bad_until'); }
        }
        try {
          result = await adminSuspend(s.user_id, why, until);
          return null;
        } catch (err) {
          return suspendRefusal(err);
        }
      },
    });
    if (!done) { if (button.isConnected) button.focus(); return; }
    toast(t(result && result.signed_out === false ? 'mod.users.suspendedNotSignedOut' : 'mod.users.suspended',
      { name, hidden: hiddenText(result && result.hidden) }), 'success');
    await reloadSuspended();
    await openStatus(s.user_id);
  }

  /** Lift: an optional reason for the log, then the status again. */
  async function lift(s, name, button) {
    let result = null;
    const done = await confirmModeration({
      title: t('mod.users.liftTitle', { name }),
      body: t('mod.users.liftBody'),
      confirmLabel: t('mod.users.lift'),
      hint: t('mod.reason.logOnly'),
      danger: false,
      run: async (reason) => { result = await adminLiftSuspension(s.user_id, reason); },
    });
    if (!done) { if (button.isConnected) button.focus(); return; }
    if (result && result.lifted) {
      const kept = Math.max(0, Number(result.kept_hidden) || 0);
      toast(`${t('mod.users.lifted', { name, restored: hiddenText(result.restored) })}${kept
        ? ` ${t('mod.users.keptHidden', { count: kept })}` : ''}`, 'success');
    } else {
      toast(t('mod.users.notSuspendedAny', { name }), 'info');
    }
    await reloadSuspended();
    await openStatus(s.user_id);
  }

  await load({ first: true });
  return root;
}
