// Saved (#/saved, workers, ui-reference §5.11), two tabs.
// Saved jobs: the jobs this person starred, newest save first. The star takes a
// job off the list. A job that closed or was hidden stays here as "No longer
// listed" until it is removed, so nothing vanishes without a word.
// Saved searches (#/saved?tab=searches): each search's name, its filters and how
// many open jobs matching it were posted since it was last opened; the daily
// email switch (paused once the search wasn't opened for 90 days), and a note when
// the account's address gets no emails (never confirmed, or reserved); rename, delete.
import { el, icon, mount, clear } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { errorMessage } from '../core/refusals.js';
import { savedJobs } from '../api/saved.js';
import { emailFacts } from '../api/auth.js';
import { isReservedAddress } from '../api/emailSettings.js';
import { listOpenJobs } from '../api/jobs.js';
import {
  listSearches, renameSearch, deleteSearch, newCount, searchSummary, searchHref, setAlert, alertPaused,
} from '../api/searches.js';
import { jobCard } from '../ui/jobCard.js';
import { cardContext } from '../ui/jobActions.js';
import { empty } from '../ui/empty.js';
import { field } from '../ui/field.js';
import { openDialog } from '../ui/dialog.js';
import { toast } from '../ui/toast.js';

const PAGE = 20;
const STAR = 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.3-4.1 5.9-.9L12 3.5Z';
let seq = 0;

const TABS = ['jobs', 'searches'];
const tabHref = (tab) => (tab === 'jobs' ? href('saved') : href('saved', {}, { tab }));

function tabs(tab) {
  return el('nav', { class: 'pills saved-tabs', attrs: { 'aria-label': t('saved.tabs') } },
    ...TABS.map((x) => el('a', {
      class: 'pill', attrs: { href: tabHref(x), ...(x === tab ? { 'aria-current': 'page' } : {}) },
    }, t(`saved.tab.${x}`))));
}

function failed(err, tab) {
  const m = errorMessage(err, 'generic');
  return el('section', { class: 'wrap screen' },
    empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
            action: { label: t('form.retry'), href: tabHref(tab), retry: true } }));
}

export async function render({ query, signal }) {
  const tab = query && query.get('tab') === 'searches' ? 'searches' : 'jobs';
  return tab === 'searches' ? renderSearches({ signal }) : renderJobs({ signal });
}

async function renderJobs({ signal }) {
  let jobs;
  let ctx;
  try {
    [jobs, ctx] = await Promise.all([savedJobs({ signal }), cardContext({ signal, onChange: () => draw() })]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return failed(err, 'jobs');
  }
  // Jobs in a hidden category, or that this person reported, are left out, as everywhere else.
  jobs = jobs.filter((j) => j.unlisted || (!ctx.hidden.has(j.category) && !ctx.reportedIds.has(j.id)));
  const n = ++seq;
  let shown = PAGE;

  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('saved.title'));
  const count = el('p', { class: 'saved-count', attrs: { 'aria-live': 'polite' } });
  const hint = el('p', { class: 'muted' }, t('saved.hint'));
  const list = el('div', { class: 'job-list saved-list' });
  const more = el('div', { class: 'list-more' });

  /** After a job leaves the list: draw again, then focus the star of the card now in its place. */
  function removed(job, index) {
    jobs = jobs.filter((j) => j.id !== job.id);
    draw();
    const stars = list.querySelectorAll('.save-star');
    const next = stars[Math.min(index, stars.length - 1)];
    if (next) next.focus();
    else {
      const heading = list.querySelector('h2');
      (heading || h1).setAttribute('tabindex', '-1');
      (heading || h1).focus();
    }
  }

  async function unsave(job) {
    const index = jobs.indexOf(job);
    await ctx.onToggleSave(job, false); // shows its own toast and throws on failure
    removed(job, index);
  }

  /**
   * A job that is no longer open: its title when known, the remove star, and why.
   * Without a title the heading already says why, so the tag is left out.
   */
  function goneCard(job) {
    const id = `sv-${n}-${job.id}`;
    const star = el('button', { class: 'icon-btn save-star', attrs: { type: 'button', 'aria-pressed': 'true',
      'aria-label': t('job.unsave'), title: t('job.unsave') } }, icon(STAR));
    star.addEventListener('click', async () => {
      if (star.disabled) return;
      star.disabled = true;
      try { await unsave(job); } catch { star.disabled = false; star.focus(); }
    });
    return el('article', { class: 'job-card saved-gone', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'job-card-head' },
        el('div', { class: 'job-card-titles' },
          el('h3', { attrs: { id } }, job.title
            ? el('a', { class: 'job-link', attrs: { href: href('job', { id: job.id }) } }, job.title)
            : el('span', { class: 'muted' }, t('applications.jobGone'))))),
      el('div', { class: 'job-card-foot' },
        job.title ? el('span', { class: 'status status-closed' },
          el('span', { class: 'status-dot', attrs: { 'aria-hidden': 'true' } }), t('saved.unlisted')) : null,
        el('div', { class: 'job-card-actions' }, star)));
  }

  function draw({ focusFrom = null } = {}) {
    if (!jobs.length) {
      count.textContent = '';
      hint.hidden = true;
      mount(list, empty({ title: t('saved.empty'), body: t('saved.emptyBody'),
                          action: { label: t('nav.findWork'), href: '#/jobs' } }));
      clear(more);
      return;
    }
    count.textContent = t('saved.count', { count: jobs.length });
    hint.hidden = false;
    const opts = { ...ctx, onToggleSave: async (job, next) => { if (!next) await unsave(job); } };
    const cards = jobs.slice(0, shown).map((j) => (j.unlisted ? goneCard(j) : jobCard(j, opts)));
    mount(list, cards);
    if (focusFrom !== null && cards[focusFrom]) {
      const a = cards[focusFrom].querySelector('.job-link, .save-star');
      if (a) a.focus();
    }
    clear(more);
    if (jobs.length > shown) {
      more.append(el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => {
        const from = shown;
        shown += PAGE;
        draw({ focusFrom: from });
      } } }, t('saved.more')));
    }
  }

  draw();
  return el('section', { class: 'wrap screen saved-screen' }, h1, tabs('jobs'), count, hint, list, more);
}

/** A dialog with one name field; resolves true once onSave(name) went through. */
function nameDialog({ title, confirmLabel, value, onSave }) {
  const f = field({ id: `sv-${++seq}-name`, label: t('saved.search.name'), value, maxLength: 60,
                    autocomplete: 'off' });
  return openDialog({
    title, body: f.root, confirmLabel,
    onConfirm: async () => {
      const name = f.input.value.trim();
      if (!name) { f.input.focus(); return t('saved.search.err.name'); }
      try {
        await onSave(name);
        return null;
      } catch (err) {
        const m = errorMessage(err, 'search');
        return t(m.key, m.params);
      }
    },
  });
}

/** Find work's "Save this search": the name starts as the filters' summary. */
export function openSaveSearchDialog({ summary, onSave }) {
  return nameDialog({ title: t('saved.search.save'), confirmLabel: t('saved.search.save'),
                      value: [...summary].slice(0, 60).join(''), onSave });
}

async function renderSearches({ signal }) {
  let searches;
  let jobs;
  let ctx;
  let facts = null; // the account's address, null when it couldn't be read
  try {
    [searches, jobs, ctx] = await Promise.all([
      listSearches({ signal }), listOpenJobs({ signal }), cardContext({ signal }),
      emailFacts({ signal }).then((f) => { facts = f; }, (err) => { if (signal && signal.aborted) throw err; })]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return failed(err, 'searches');
  }
  // Counted as Find work would show them to this person.
  const me = ctx.me;
  const filterCtx = {
    hiddenCategories: ctx.hidden, reportedJobIds: ctx.reportedIds,
    availability: ctx.isWorker && me && Array.isArray(me.availability) ? new Set(me.availability) : null,
    mySkills: ctx.isWorker && me ? me.skills || '' : '',
  };
  const n = ++seq;
  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('saved.tab.searches'));
  const list = el('div', { class: 'saved-searches' });
  // No alert email reaches an address that was never confirmed, or a reserved one: said once, above the searches.
  const reserved = !!facts && isReservedAddress(facts.email);
  const noAddress = !!facts && (reserved || !facts.proven) ? el('p', { class: 'note search-noaddress', attrs: { id: `ss-${n}-noaddress` } },
    t(reserved ? 'saved.search.reserved' : 'saved.search.unproven', { email: facts.email }), ' ',
    el('a', { attrs: { href: href('settings', { section: 'emails' }) } }, t('saved.search.emailSettings'))) : null;

  function row(search) {
    const id = `ss-${n}-${search.id}`;
    const fresh = newCount(search, jobs, filterCtx);
    // Each control names its search, for screen readers listing buttons and fields.
    const rename = el('button', { class: 'btn btn-sm search-rename', attrs: { type: 'button',
      'aria-label': t('saved.search.renameLabel', { name: search.name }) } }, t('saved.search.rename'));
    const remove = el('button', { class: 'btn btn-sm btn-danger-quiet', attrs: { type: 'button',
      'aria-label': t('saved.search.deleteLabel', { name: search.name }) } }, t('saved.search.delete'));
    rename.addEventListener('click', async () => {
      const done = await nameDialog({
        title: t('saved.search.rename'), confirmLabel: t('saved.search.rename'), value: search.name,
        onSave: async (name) => { await renameSearch(search.id, name); search.name = name; },
      });
      if (!done) return;
      draw();
      const again = list.querySelector(`[data-search="${search.id}"] .search-rename`);
      if (again) again.focus();
    });
    remove.addEventListener('click', async () => {
      if (remove.disabled) return;
      remove.disabled = true;
      const index = searches.indexOf(search);
      try {
        await deleteSearch(search.id);
      } catch (err) {
        remove.disabled = false;
        remove.focus();
        const m = errorMessage(err, 'search');
        toast(m.key === 'error.search' ? t('saved.search.err.delete') : t(m.key, m.params), 'danger');
        return;
      }
      searches = searches.filter((x) => x !== search);
      draw();
      const links = list.querySelectorAll('.search-link');
      const next = links[Math.min(index, links.length - 1)];
      if (next) next.focus(); else h1.focus();
    });
    return el('li', { attrs: { 'data-search': search.id } },
      el('article', { class: 'job-row card search-row', attrs: { 'aria-labelledby': id } },
        el('div', { class: 'job-row-head' },
          el('div', { class: 'job-row-titles' },
            el('h2', { attrs: { id } },
              el('a', { class: 'job-row-link search-link', attrs: { href: searchHref(search) } }, search.name)),
            el('p', { class: 'muted search-summary' }, searchSummary(search))),
          fresh ? el('span', { class: 'badge badge-new' }, t('saved.search.new', { count: fresh })) : null),
        alertSwitch(search, id),
        el('div', { class: 'job-row-actions' }, rename, remove)));
  }

  /** "Email me new jobs once a day", and why none come while the search goes unopened. */
  function alertSwitch(search, id) {
    const boxId = `${id}-alert`;
    const paused = el('p', { class: 'note search-paused', attrs: { id: `${boxId}-paused` } }, t('saved.search.paused'));
    const box = el('input', { attrs: { type: 'checkbox', id: boxId,
      'aria-label': t('saved.search.alertLabel', { name: search.name }) } });
    const show = () => {
      box.checked = search.alert === 'daily';
      paused.hidden = !alertPaused(search);
      const ids = [noAddress ? noAddress.id : null, paused.hidden ? null : paused.id].filter(Boolean);
      if (ids.length) box.setAttribute('aria-describedby', ids.join(' '));
      else box.removeAttribute('aria-describedby');
    };
    box.addEventListener('change', async () => {
      const want = box.checked;
      box.disabled = true;
      try {
        await setAlert(search.id, want);
        search.alert = want ? 'daily' : 'off';
        if (want && noAddress) toast(t('saved.search.alertOnNoAddress', { email: facts.email }));
        else toast(t(want ? 'saved.search.alertOn' : 'saved.search.alertOff'), 'success');
      } catch (err) {
        const m = errorMessage(err, 'search');
        toast(t(m.key, m.params), 'danger');
      }
      show();
      box.disabled = false;
      box.focus();
    });
    show();
    return el('div', { class: 'search-alert' },
      el('label', { class: 'switch', attrs: { for: boxId } }, box, el('span', {}, t('saved.search.alert'))), paused);
  }

  function draw() {
    if (noAddress) noAddress.hidden = !searches.length;
    if (!searches.length) {
      mount(list, el('div', { class: 'empty' }, el('p', { class: 'muted' }, t('saved.search.empty')),
        el('div', { class: 'empty-action' }, el('a', { class: 'btn', attrs: { href: href('jobs') } }, t('nav.findWork')))));
      return;
    }
    mount(list, el('ul', { class: 'job-rows search-rows' }, ...searches.map(row)));
  }

  draw();
  return el('section', { class: 'wrap screen saved-screen', attrs: { 'data-screen-title': t('saved.tab.searches') } },
    h1, tabs('searches'), noAddress, list);
}
