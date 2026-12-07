// Saved jobs (#/saved, workers, ui-reference §5.11): the jobs this person starred, newest
// save first. The star takes a job off the list. A job that closed or was hidden
// stays here as "No longer listed" until it is removed, so nothing vanishes
// without a word.
import { el, icon, mount, clear } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { errorMessage } from '../core/refusals.js';
import { savedJobs } from '../api/saved.js';
import { jobCard } from '../ui/jobCard.js';
import { cardContext } from '../ui/jobActions.js';
import { empty } from '../ui/empty.js';

const PAGE = 20;
const STAR = 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.3-4.1 5.9-.9L12 3.5Z';
let seq = 0;

export async function render({ signal }) {
  let jobs;
  let ctx;
  try {
    [jobs, ctx] = await Promise.all([savedJobs({ signal }), cardContext({ signal, onChange: () => draw() })]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: href('saved'), retry: true } }));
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
      try { await unsave(job); } catch { star.disabled = false; }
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
  return el('section', { class: 'wrap screen saved-screen' }, h1, count, hint, list, more);
}
