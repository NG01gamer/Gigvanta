// Moderation (#/moderation[/verifications|reports|log], Gigvanta's moderators only):
// verification requests with a logged look at the ID files, the open reports
// with Restore and Uphold, and the log of recent decisions. The server checks
// every call; this page only shows what it allows.
//
// No polling here: the lists change when someone acts, so there is a Refresh
// button. ID files load only when "Show documents" is pressed (that look is what
// is recorded); images show only as <img>, a PDF only as a download link, and
// their URLs are revoked when the documents are hidden, the list is refreshed,
// the card goes or the page is left.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { relativeTime, dateTimeText, memberSince, ageFromBirthYear } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { verificationQueue, openDocuments, decideVerification, reportQueue, resolveReport, recentLog, logNames,
  aresLink, safeWebsite } from '../api/moderation.js';
import { field } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { reasonParts } from '../api/reports.js';

const SECTIONS = ['verifications', 'reports', 'log'];
const ACCOUNT_KINDS = new Set(['user', 'message']);
let seq = 0;

const isAbort = (err) => err && err.name === 'AbortError';
const sectionHref = (s) => (s === 'verifications' ? href('moderation') : href('moderation', { section: s }));

/** A refusal in words; the page's own fallback when the server gave no reason. */
function refusalText(err, fallback) {
  const m = errorMessage(err, 'moderation');
  return t(m.key === 'error.moderation' && fallback ? fallback : m.key, m.params);
}

export async function render({ params, signal }) {
  const section = SECTIONS.includes(params && params.section) ? params.section : 'verifications';
  const n = ++seq;
  const fid = (x) => `mod-${n}-${x}`;

  // Every blob URL this page made, revoked when it is left.
  const urls = new Set();
  const revoke = (list) => { for (const u of list) { URL.revokeObjectURL(u); urls.delete(u); } };
  if (signal) signal.addEventListener('abort', () => revoke([...urls]), { once: true });

  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('mod.title'));
  const tabs = el('nav', { class: 'pills mod-tabs', attrs: { 'aria-label': t('mod.tabs') } },
    ...SECTIONS.map((s) => el('a', {
      class: 'pill', attrs: { href: sectionHref(s), ...(s === section ? { 'aria-current': 'page' } : {}) },
    }, t(`mod.tab.${s}`))));
  const refresh = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } }, t('mod.refresh'));
  const panel = el('div', { class: 'mod-panel' });
  const root = el('section', { class: 'wrap screen moderation' },
    h1, el('p', { class: 'lede' }, t('mod.lede')), tabs,
    el('div', { class: 'mod-toolbar' }, refresh),
    panel);

  const LOADERS = { verifications: loadVerifications, reports: loadReports, log: loadLog };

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
    const known = ['verify', 'reject', 'opened', 'restore', 'uphold'].includes(r.decision);
    const what = known ? t(`mod.log.${r.decision}`) : String(r.decision || '');
    const kind = r.target_kind === 'verification' ? null : t(`mod.kind.${r.target_kind}`);
    const who = names.get(r.target_id);
    return el('li', { class: 'mod-log-row' },
      el('p', {}, el('strong', {}, what),
        kind ? [' · ', kind] : null,
        who ? [' · ', el('span', { class: 'wrap-anywhere' }, who)] : null),
      el('p', { class: 'muted small' }, t('mod.log.by', {
        name: r.moderator_name || t('mod.log.formerModerator'), when: dateTimeText(r.created_at) })),
      r.note ? el('p', { class: 'prewrap wrap-anywhere' }, t('mod.log.note', { note: r.note })) : null);
  }

  await load({ first: true });
  return root;
}
