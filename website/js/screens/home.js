// The front page (#/): search and the newest jobs, who Gigvanta is for, what the
// app does, questions and the download section. The old page's anchors (#live,
// #what, #faq, #top) still land here through the router's legacyRedirect.
import { el, icon } from '../core/dom.js';
import { t, tList } from '../core/i18n.js';
import { href, navigate } from '../core/router.js';
import { listOpenJobs } from '../api/jobs.js';
import { jobCard } from '../ui/jobCard.js';
import { cardContext, visibleJobs } from '../ui/jobActions.js';
import { renderDownloadSection } from './download.js';
import { getSession } from '../api/auth.js';
import { computerKind } from '../api/releases.js';

const NEWEST = 6;
const CHEV = 'M5 6l6 6-6 6M12 6l6 6-6 6';
const DL = 'M12 3v12m0 0-5-5m5 5 5-5M4 20h16';
const CROSS = 'M6 6l12 12M18 6 6 18';
const PROMO_HIDDEN = 'gv.appPromoHidden';
const SEARCH = 'M10.5 17a6.5 6.5 0 1 0 0-13 6.5 6.5 0 0 0 0 13Zm4.75-1.75L20 20';
let seq = 0;

/** A link that scrolls to a section of this page without changing the address. */
function inPageLink(target, label, cls) {
  const a = el('a', { class: cls, attrs: { href: `#${target}` } }, label);
  a.addEventListener('click', (e) => {
    const sec = document.getElementById(target);
    if (!sec) return; // the router's legacy redirect takes over
    e.preventDefault();
    let reduce = false;
    try { reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches; } catch { /* keep smooth */ }
    sec.scrollIntoView({ behavior: reduce ? 'auto' : 'smooth' });
    const h = sec.querySelector('h2');
    if (h) {
      if (!h.hasAttribute('tabindex')) h.setAttribute('tabindex', '-1');
      h.focus({ preventScroll: true });
    }
  });
  return a;
}

function points(keys) {
  return el('ul', { class: 'points' },
    ...keys.map((k) => el('li', {}, icon(CHEV, 'icon chev'), el('span', {}, t(k)))));
}

function section(id, marker, title, lede, ...body) {
  const hId = `home-${id}-title`;
  return el('section', { class: 'sec', attrs: { id, 'aria-labelledby': hId } },
    el('div', { class: 'wrap' },
      el('div', { class: 'sec-head' },
        marker ? el('p', { class: 'marker' }, icon(CHEV, 'icon chev'), marker) : null,
        el('h2', { attrs: { id: hId } }, title),
        lede ? el('p', { class: 'lede' }, lede) : null),
      ...body));
}

function hero() {
  const n = ++seq;
  const input = el('input', { class: 'input search-input', attrs: {
    type: 'search', id: `home-${n}-q`, name: 'q', placeholder: t('jobs.searchPlaceholder'),
    autocomplete: 'off', enterkeyhint: 'search' } });
  const form = el('form', { class: 'hero-search', attrs: { role: 'search', 'aria-label': t('jobs.search') } },
    el('label', { class: 'visually-hidden', attrs: { for: input.id } }, t('jobs.search')),
    input,
    el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } },
      icon(SEARCH), el('span', {}, t('home.searchButton'))));
  form.addEventListener('submit', (e) => {
    e.preventDefault();
    const q = input.value.trim();
    navigate(href('jobs', {}, q ? { q } : undefined));
  });
  // On wide screens the app's Find work screen fills the right half; narrower
  // screens leave it out (the same app shows further down the page).
  return el('section', { class: 'hero', attrs: { id: 'hero', 'aria-labelledby': 'home-hero-title' } },
    el('div', { class: 'wrap hero-inner' },
      el('div', { class: 'hero-text' },
        el('h1', { attrs: { id: 'home-hero-title', tabindex: '-1' } },
          el('span', {}, t('home.heroStart')), ' ', el('span', { class: 'go' }, t('home.heroGo'))),
        el('p', { class: 'lede' }, t('home.lede')),
        form,
        el('p', { class: 'cta' },
          el('a', { class: 'btn btn-primary btn-lg', attrs: { href: href('jobs') } }, t('home.findWork')),
          el('a', { class: 'btn btn-primary btn-lg', attrs: { href: href('postJob') } }, t('home.postJob'))),
        el('p', { class: 'hero-hire' }, inPageLink('what', t('home.howItWorks')))),
      shot('find.webp', 'lightfind.webp', t('home.heroShotAlt'), 'hero-shot')));
}

async function live(signal) {
  const list = el('div', { class: 'job-list home-jobs' });
  const all = el('p', { class: 'home-more' },
    el('a', { class: 'btn', attrs: { href: href('jobs') } }, t('home.seeAll')));
  const sec = section('live', t('home.liveMarker'), t('home.liveTitle'), t('home.liveLede'), list, all);
  try {
    const [jobs, ctx] = await Promise.all([listOpenJobs({ signal }), cardContext({ signal })]);
    const shown = visibleJobs(jobs, ctx).slice(0, NEWEST);
    if (!shown.length) list.append(el('p', { class: 'muted' }, t('home.liveEmpty')));
    for (const job of shown) {
      list.append(jobCard(job, ctx));
    }
  } catch (err) {
    if (signal && signal.aborted) throw err;
    console.warn('could not load the newest jobs', err);
    list.append(el('p', { class: 'muted' }, t('home.liveFailed')));
  }
  return sec;
}

function audience(id, marker, title, lede, keys, ...extra) {
  return section(id, marker, title, lede, points(keys), ...extra);
}

/** A screenshot that follows the theme: the OS setting, or the site's own choice. */
function shot(dark, light, alt, cls = '') {
  const source = el('source', { attrs: { srcset: `img/${light}`, width: '1600', height: '1000' } });
  const img = el('img', { attrs: { src: `img/${dark}`, alt, width: '1600', height: '1000', loading: 'lazy', decoding: 'async' } });
  const sync = () => {
    const th = document.documentElement.dataset.theme;
    source.setAttribute('media', th === 'light' ? 'all' : th === 'dark' ? 'not all' : '(prefers-color-scheme: light)');
  };
  sync();
  shots.push(sync);
  return el('figure', { class: cls ? `shot ${cls}` : 'shot' }, el('picture', {}, source, img));
}
let shots = [];

function what() {
  const side = (title, keys, picture) => el('div', { class: 'use' },
    el('h3', {}, title), points(keys), picture);
  return section('what', t('home.whatMarker'), t('home.whatTitle'), t('home.whatLede'),
    el('div', { class: 'uses' },
      side(t('home.whatWorkTitle'), ['home.whatWork1', 'home.whatWork2', 'home.whatWork3'],
        shot('home.webp', 'lighthome.webp', t('home.whatWorkAlt'))),
      side(t('home.whatHireTitle'), ['home.whatHire1', 'home.whatHire2', 'home.whatHire3'],
        shot('ehome.webp', 'lightehome.webp', t('home.whatHireAlt')))));
}

const FAQ = [
  ['free'],
  ['browser', { href: '#/jobs', key: 'home.faq.browser.link' }],
  ['file', { href: '#/download', key: 'home.faq.file.link' }],
  ['warning'],
  ['update'],
  ['oldApp'],
  ['real'],
  ['employer'],
  ['data', { href: '#/privacy', key: 'home.faq.data.link' }],
];

function faq() {
  return section('faq', t('home.faqMarker'), t('home.faqTitle'), null,
    el('div', { class: 'faq' },
      ...FAQ.map(([k, link]) => el('details', {},
        el('summary', {}, t(`home.faq.${k}.q`)),
        el('div', { class: 'faq-a' },
          ...tList(`home.faq.${k}.a`).map((p) => el('p', {}, p)),
          link ? el('p', {}, el('a', { attrs: { href: link.href } }, t(link.key))) : null)))));
}

function closing() {
  return el('section', { class: 'sec closing-sec', attrs: { 'aria-labelledby': 'home-closing-title' } },
    el('div', { class: 'wrap closing' },
      el('div', {},
        el('h2', { attrs: { id: 'home-closing-title' } }, t('home.closingTitle')),
        el('p', { class: 'muted' }, t('home.closingBody'))),
      el('a', { class: 'btn btn-primary btn-lg', attrs: { href: href('jobs') } }, t('home.findWork'))));
}

function promoHidden() {
  try { return localStorage.getItem(PROMO_HIDDEN) === '1'; } catch { return false; }
}

function onHandheld() {
  try {
    return computerKind(navigator.userAgent || '', navigator.platform || '', navigator.maxTouchPoints || 0) === 'handheld';
  } catch { return false; }
}

/**
 * Signed in on a computer: a small card for the desktop app above the hero.
 * Closing it hides it in this browser for good (the header keeps its button).
 */
function appPromo() {
  if (!getSession() || promoHidden() || onHandheld()) return null;
  const hide = t('home.appPromo.hide');
  const card = el('section', { class: 'app-promo', attrs: { 'aria-labelledby': 'home-app-promo-title' } },
    el('span', { class: 'app-promo-mark' }, icon(DL)),
    el('div', { class: 'app-promo-text' },
      el('h2', { attrs: { id: 'home-app-promo-title' } }, t('home.appPromo.title')),
      el('p', {}, t('home.appPromo.body'))),
    el('a', { class: 'btn btn-primary app-promo-go', attrs: { href: href('download') } },
      icon(DL), el('span', {}, t('nav.downloadApp'))),
    el('button', { class: 'icon-btn app-promo-close', attrs: { type: 'button', title: hide },
      on: { click: () => {
        try { localStorage.setItem(PROMO_HIDDEN, '1'); } catch { /* hidden for this visit only */ }
        wrap.remove();
        const h1 = document.getElementById('home-hero-title');
        if (h1) h1.focus({ preventScroll: true });
      } } },
    icon(CROSS), el('span', { class: 'visually-hidden' }, hide)));
  const wrap = el('div', { class: 'wrap app-promo-wrap' }, card);
  return wrap;
}

/** The router's entry point. */
export async function render({ signal } = {}) {
  shots = [];
  const liveSec = await live(signal);
  const page = el('div', { class: 'home' },
    appPromo(),
    hero(),
    liveSec,
    audience('young', t('home.youngMarker'), t('home.youngTitle'), t('home.youngLede'),
      ['home.young1', 'home.young2', 'home.young3', 'home.young4'],
      el('p', {}, el('a', { class: 'btn', attrs: { href: href('guide') } }, t('home.guideLink')))),
    audience('employers', t('home.employersMarker'), t('home.employersTitle'), t('home.employersLede'),
      ['home.employers1', 'home.employers2', 'home.employers3'],
      el('p', { class: 'cta-row' }, el('a', { class: 'btn btn-primary', attrs: { href: href('postJob') } }, t('home.postJob')),
        ' ', el('a', { class: 'btn', attrs: { href: href('employers') } }, t('home.employersMore')))),
    audience('parents', t('home.parentsMarker'), t('home.parentsTitle'), t('home.parentsLede'),
      ['home.parents1', 'home.parents2', 'home.parents3', 'home.parents4'],
      el('p', {}, el('a', { class: 'btn', attrs: { href: href('guide') } }, t('home.guideLink')))),
    what(),
    faq(),
    renderDownloadSection({ signal }),
    closing());

  // The site's own theme choice changes which screenshots fit.
  const syncs = shots;
  const obs = new MutationObserver(() => { for (const s of syncs) s(); });
  obs.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
  if (signal) signal.addEventListener('abort', () => obs.disconnect(), { once: true });
  return page;
}
