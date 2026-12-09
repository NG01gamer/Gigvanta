// Find work (#/jobs?…filters): search, filters, sort and the job cards, 20 at a time.
// The filters live in the address, so a link or a reload keeps them. Workers can
// save the filters as a search; opening one (…&saved=<id>) marks it as seen.
import { el, clear, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, replaceQuietly, routeAvailable } from '../core/router.js';
import {
  CATEGORIES, DURATION_KINDS, EXPERIENCE_LEVELS, LOCATION_GROUPS, categoryLabel, locationGroupLabel, locationLabel,
  payText,
} from '../core/format.js';
import { filterJobs, sortJobs, filtersFromQuery, filtersToQuery, filterSummary, skillItems, WHEN } from '../core/jobFilter.js';
import { errorMessage } from '../core/refusals.js';
import { listOpenJobs } from '../api/jobs.js';
import { createSearch, markSearchSeen, MAX_FILTER_LENGTH as SEARCH_MAX } from '../api/searches.js';
import { getSession } from '../api/auth.js';
import { openSaveSearchDialog } from './saved.js';
import { jobCard } from '../ui/jobCard.js';
import { cardContext } from '../ui/jobActions.js';
import { empty } from '../ui/empty.js';
import { optionNodes } from '../ui/field.js';
import { toast } from '../ui/toast.js';

const PAGE = 20;
const SORTS = ['newest', 'pay_desc', 'pay_asc'];
const AGE_KEY = 'gv.ageFilter';
const AGES = [15, 16, 17, 18];
const SLIDER = { hourly: { max: 600, step: 50 }, fixed: { max: 6000, step: 250 } };

function storedAge() {
  try {
    const v = Number(localStorage.getItem(AGE_KEY));
    return AGES.includes(v) ? v : null;
  } catch { return null; }
}
function storeAge(v) {
  try {
    if (v) localStorage.setItem(AGE_KEY, String(v)); else localStorage.removeItem(AGE_KEY);
  } catch { /* the site works without storage */ }
}

/**
 * True when the filters ask about times (When, or Fits my week): many jobs
 * don't list times yet, so an empty list says so and offers all jobs.
 */
export function noTimesEmpty(f = {}) {
  return !!((Array.isArray(f.when) && f.when.length) || f.fit);
}

let seq = 0;
function select(id, label, options, value, onChange) {
  const s = el('select', { class: 'input', attrs: { id } }, ...optionNodes(options));
  s.value = String(value ?? '');
  if (s.selectedIndex < 0) s.selectedIndex = 0;
  s.addEventListener('change', () => onChange(s.value));
  return el('div', { class: 'field' }, el('label', { class: 'field-label', attrs: { for: id } }, label), s);
}

function checkbox(id, label, checked, onChange) {
  const input = el('input', { attrs: { type: 'checkbox', id, checked: !!checked } });
  input.addEventListener('change', () => onChange(input.checked));
  return el('label', { class: 'switch', attrs: { for: id } }, input, el('span', {}, label));
}

// Any location; then Prague (all of it, Praha 1-10), outside Prague (anywhere
// outside it, each place) and Online, each an <optgroup>.
function locationChoices() {
  const area = { prague: [['prague', t('jobs.loc.prague')]], outside: [['outside', t('jobs.loc.outside')]], online: [] };
  return [['', t('jobs.anyLocation')], ...LOCATION_GROUPS.map((g) => ({
    group: locationGroupLabel(g.key),
    options: [...area[g.key], ...g.places.map((p) => [p, locationLabel(p)])],
  }))];
}

export async function render({ query, signal }) {
  const n = ++seq;
  let ctx;
  let jobs;
  let loadError = null;
  // A saved search being opened: what it finds from now on is no longer new.
  // Done before the list shows, so going back to Saved counts from here.
  const opened = query.get('saved');
  const seen = opened && getSession() && /^[0-9a-f-]{36}$/i.test(opened)
    ? markSearchSeen(opened, { signal }).catch(() => null) : null;
  try {
    [jobs, ctx] = await Promise.all([listOpenJobs({ signal }), cardContext({ signal, onChange: () => draw() }), seen]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    loadError = err;
    ctx = await cardContext({ signal, onChange: () => draw() });
    jobs = [];
  }

  // Signed in, the server already shows a worker only the jobs open to their age.
  const ageByServer = ctx.isWorker && ctx.me && Number.isFinite(ctx.me.age) ? ctx.me.age : null;
  // "Fits my week" (signed-in workers who said when they're free) and "Matches
  // my skills" (signed-in workers with skills on their profile).
  const availability = ctx.isWorker && ctx.me && Array.isArray(ctx.me.availability) ? new Set(ctx.me.availability) : null;
  const mySkills = ctx.isWorker && ctx.me ? ctx.me.skills || '' : '';
  const canSkills = skillItems(mySkills).length > 0;
  let f = filtersFromQuery(query);
  if (!availability) delete f.fit;
  if (!canSkills) delete f.mySkills;
  if (ctx.signedIn) delete f.maxAge;
  else if (!f.maxAge && storedAge()) f.maxAge = storedAge();
  let sort = SORTS.includes(query.get('sort')) ? query.get('sort') : 'newest';
  let shown = PAGE;

  const address = () => {
    const q = filtersToQuery(f);
    if (sort !== 'newest') q.set('sort', sort);
    return href('jobs', {}, q);
  };

  // --- filters ------------------------------------------------------------------
  const search = el('input', { class: 'input search-input', attrs: {
    type: 'search', id: `fw-${n}-q`, placeholder: t('jobs.searchPlaceholder'), autocomplete: 'off', enterkeyhint: 'search',
    maxlength: String(SEARCH_MAX) } });
  search.value = f.q || '';
  let typing = null;
  search.addEventListener('input', () => {
    clearTimeout(typing);
    typing = setTimeout(() => { f.q = search.value; changed(); }, 200);
  });
  search.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') { e.preventDefault(); clearTimeout(typing); f.q = search.value; changed(); }
  });

  const panelId = `fw-${n}-filters`;
  const panel = el('div', { class: 'filters-panel', attrs: { id: panelId } });
  const toggle = el('button', { class: 'btn filters-toggle', attrs: { type: 'button', 'aria-expanded': 'false', 'aria-controls': panelId } },
    t('jobs.filters'));
  const setOpen = (open) => { panel.hidden = !open; toggle.setAttribute('aria-expanded', String(open)); };
  toggle.addEventListener('click', () => setOpen(panel.hidden));
  let wide = false;
  try { wide = window.matchMedia('(min-width: 900px)').matches; } catch { /* keep closed */ }
  setOpen(wide);

  function drawFilters() {
    const cats = CATEGORIES.filter((c) => !ctx.hidden.has(c));
    const pill = (value, label) => el('button', {
      class: 'pill', attrs: { type: 'button', 'aria-pressed': String((f.category || null) === value) },
      on: { click: () => { if (value) f.category = value; else delete f.category; changed(true); } },
    }, label);
    const when = Array.isArray(f.when) ? f.when : [];
    const whenPill = (value) => el('button', {
      class: 'pill', attrs: { type: 'button', 'aria-pressed': String(when.includes(value)) },
      on: { click: () => {
        const next = when.includes(value) ? when.filter((w) => w !== value) : [...when, value];
        if (next.length) f.when = WHEN.filter((w) => next.includes(w)); else delete f.when;
        changed(true);
      } },
    }, t(`jobs.when.${value}`));
    const flagPill = (key, label) => el('button', {
      class: 'pill', attrs: { type: 'button', 'aria-pressed': String(!!f[key]) },
      on: { click: () => { if (f[key]) delete f[key]; else f[key] = true; changed(true); } },
    }, label);
    // Signed-in workers: Fits my week, or a link to say when they're free first.
    let fit = null;
    if (ctx.isWorker) {
      fit = availability ? flagPill('fit', t('jobs.fit'))
        : el('a', { class: 'pill', attrs: { href: href('settings') } }, t('settings.availability.set'));
    }
    const skills = canSkills ? el('fieldset', { class: 'choice-group filters-skills' },
      el('legend', { class: 'field-label' }, t('job.skills')),
      el('div', { class: 'pills' }, flagPill('mySkills', t('jobs.mySkills')))) : null;
    const payType = f.payType || '';
    const slider = SLIDER[payType];
    let sliderField = null;
    if (slider) {
      const id = `fw-${n}-min`;
      const out = el('output', { class: 'muted', attrs: { for: id } },
        payText(f.minPay || 0, payType === 'hourly' ? 'hourly' : 'fixed'));
      const range = el('input', { class: 'range', attrs: { type: 'range', id, min: '0', max: String(slider.max), step: String(slider.step) } });
      range.value = String(f.minPay || 0);
      range.addEventListener('input', () => {
        const v = Number(range.value);
        out.textContent = payText(v, payType === 'hourly' ? 'hourly' : 'fixed');
        if (v > 0) f.minPay = v; else delete f.minPay;
        changed();
      });
      sliderField = el('div', { class: 'field' },
        el('label', { class: 'field-label', attrs: { for: id } }, t(payType === 'hourly' ? 'jobs.minHourly' : 'jobs.minFixed')),
        range, out);
    }
    const setOrDrop = (key) => (v) => { if (v) f[key] = v; else delete f[key]; changed(true); };
    let age = null;
    if (ageByServer !== null) {
      age = el('div', { class: 'field' },
        el('span', { class: 'field-label' }, t('jobs.myAge')),
        el('p', {}, el('span', { class: 'chip chip-on' }, t('jobs.forAge', { age: ageByServer }))),
        el('p', { class: 'field-hint' }, t('jobs.forAgeNote')));
    } else if (!ctx.signedIn) {
      age = select(`fw-${n}-age`, t('jobs.myAge'),
        [['', t('jobs.anyAge')], ...AGES.map((a) => [String(a), a === 18 ? t('jobs.age18') : String(a)])],
        f.maxAge || '', (v) => { const a = Number(v) || null; storeAge(a); setOrDrop('maxAge')(a); });
    }
    mount(panel, el('div', { class: 'filters-grid' },
      el('fieldset', { class: 'choice-group filters-cats' },
        el('legend', { class: 'field-label' }, t('jobs.category')),
        el('div', { class: 'pills' }, pill(null, t('jobs.allCategories')), ...cats.map((c) => pill(c, categoryLabel(c))))),
      el('fieldset', { class: 'choice-group filters-when' },
        el('legend', { class: 'field-label' }, t('jobs.when.title')),
        el('div', { class: 'pills' }, ...WHEN.map(whenPill), fit)),
      skills,
      select(`fw-${n}-loc`, t('jobs.location'), locationChoices(), f.location, setOrDrop('location')),
      el('div', { class: 'field switches' },
        checkbox(`fw-${n}-remote`, t('jobs.remoteOnly'), f.remote, (v) => setOrDrop('remote')(v)),
        checkbox(`fw-${n}-oneoff`, t('jobs.oneOff'), f.oneOff, (v) => setOrDrop('oneOff')(v))),
      select(`fw-${n}-dur`, t('jobs.duration'), [['', t('jobs.anyDuration')], ...DURATION_KINDS.map((d) => [d, t(`duration.${d}`)])],
        f.duration, setOrDrop('duration')),
      select(`fw-${n}-exp`, t('jobs.experience'),
        [['', t('jobs.anyExperience')], ...EXPERIENCE_LEVELS.map((d) => [d, t(`experience.${d}`)])],
        f.experience, setOrDrop('experience')),
      select(`fw-${n}-pay`, t('jobs.pay'), [['', t('jobs.anyPay')], ['hourly', t('jobs.payHourly')], ['fixed', t('jobs.payFixed')]],
        payType, (v) => { delete f.minPay; setOrDrop('payType')(v); }),
      sliderField,
      age,
      el('div', { class: 'filters-reset' }, resetButton())));
  }

  // Times are asked for, but many jobs don't list them yet: all jobs again.
  function showAllButton() {
    return el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => {
      delete f.when;
      delete f.fit;
      changed(true);
    } } }, t('jobs.empty.showAll'));
  }

  function resetButton() {
    return el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => {
      f = {};
      storeAge(null);
      search.value = '';
      sort = 'newest';
      sortSelect.value = 'newest';
      changed(true);
    } } }, t('jobs.reset'));
  }

  // --- results -------------------------------------------------------------------
  const sortId = `fw-${n}-sort`;
  const sortSelect = el('select', { class: 'input', attrs: { id: sortId } },
    ...SORTS.map((s) => el('option', { attrs: { value: s } }, t(`jobs.sort.${s}`))));
  sortSelect.value = sort;
  const sortHint = el('p', { class: 'field-hint' }, t('jobs.sortHint'));
  sortSelect.addEventListener('change', () => { sort = sortSelect.value; changed(); });
  const count = el('h2', { class: 'results-count' });
  const summary = el('p', { class: 'muted results-summary' });
  // Signed-in workers keep their filters as a saved search (in Saved).
  const saveSearch = ctx.isWorker && routeAvailable('saved')
    ? el('button', { class: 'btn btn-sm save-search', attrs: { type: 'button' } }, t('saved.search.save')) : null;
  if (saveSearch) {
    saveSearch.addEventListener('click', async () => {
      const filters = Object.fromEntries(filtersToQuery(f));
      const done = await openSaveSearchDialog({ summary: filterSummary(f), onSave: (name) => createSearch(name, filters) });
      if (done) toast(t('saved.search.saved'), 'success');
      saveSearch.focus();
    });
  }
  const list = el('div', { class: 'job-list' });
  const more = el('div', { class: 'list-more' });
  const status = el('p', { class: 'visually-hidden', attrs: { role: 'status' } });

  function draw({ focusFrom = null } = {}) {
    if (saveSearch) saveSearch.hidden = !!loadError || filtersToQuery(f).toString() === '';
    if (loadError) {
      const m = errorMessage(loadError, 'generic');
      const key = loadError.status === 0 || loadError.code === 'offline_site' ? m.key : 'jobs.loadFailed';
      count.textContent = '';
      summary.textContent = '';
      mount(list, empty({ title: t(key), action: el('a', { class: 'btn', attrs: { href: address(), 'data-retry': '' } }, t('form.retry')) }));
      clear(more);
      return;
    }
    const filtered = sortJobs(filterJobs(jobs, f, {
      hiddenCategories: ctx.hidden, reportedJobIds: ctx.reportedIds, availability, mySkills }), sort);
    count.textContent = t('jobs.count', { count: filtered.length });
    summary.textContent = filterSummary(f);
    status.textContent = `${t('jobs.count', { count: filtered.length })}. ${filterSummary(f)}`;
    sortHint.hidden = sort === 'newest';
    if (!filtered.length) {
      const hiddenCat = f.category && ctx.hidden.has(f.category);
      const anyFilter = filtersToQuery(f).toString() !== '';
      mount(list, hiddenCat
        ? empty({ title: t('jobs.hiddenCat.title', { category: categoryLabel(f.category) }), body: t('jobs.hiddenCat.body'),
                  action: resetButton() })
        : noTimesEmpty(f)
          ? empty({ title: t('jobs.empty.title'), body: t('jobs.empty.noTimes'), action: showAllButton() })
          : anyFilter
          ? empty({ title: t('jobs.empty.title'), body: t('jobs.empty.body'), action: resetButton() })
          : empty({ title: t('jobs.none.title'), body: t('jobs.none.body') }));
      clear(more);
      return;
    }
    const opts = { ...ctx, onApply: ctx.onApply };
    const cards = filtered.slice(0, shown).map((j) => jobCard(j, opts));
    mount(list, cards);
    if (focusFrom !== null && cards[focusFrom]) {
      const a = cards[focusFrom].querySelector('.job-link');
      if (a) a.focus();
    }
    clear(more);
    if (filtered.length > PAGE) {
      more.append(el('p', { class: 'muted' }, t('jobs.showing', { shown: Math.min(shown, filtered.length), count: filtered.length })));
    }
    if (filtered.length > shown) {
      more.append(el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => {
        const from = shown;
        shown += PAGE;
        draw({ focusFrom: from });
      } } }, t('jobs.showMore')));
    }
  }

  function changed(redrawFilters = false) {
    shown = PAGE;
    replaceQuietly(address(), { signal });
    if (redrawFilters) {
      const active = document.activeElement;
      const activeId = active && panel.contains(active) ? active.id : null;
      const pressed = active && active.classList && active.classList.contains('pill') ? active.textContent : null;
      drawFilters();
      if (activeId) { const again = document.getElementById(activeId); if (again) again.focus(); }
      if (pressed) { const again = [...panel.querySelectorAll('.pill')].find((p) => p.textContent === pressed); if (again) again.focus(); }
    }
    draw();
  }

  drawFilters();
  draw();
  if (!loadError) replaceQuietly(address(), { signal });

  return el('section', { class: 'wrap screen find-work' },
    el('h1', { attrs: { tabindex: '-1' } }, t('jobs.title')),
    el('p', { class: 'muted lede-sm' }, t('jobs.lede')),
    el('div', { class: 'find-bar', attrs: { role: 'search' } },
      el('label', { class: 'visually-hidden', attrs: { for: search.id } }, t('jobs.search')),
      search, toggle),
    panel,
    el('div', { class: 'results-head' },
      el('div', {}, count, summary, saveSearch),
      el('div', { class: 'field sort-field' },
        el('label', { class: 'field-label', attrs: { for: sortId } }, t('jobs.sort')), sortSelect, sortHint)),
    status,
    list,
    more);
}
