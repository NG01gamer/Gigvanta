// Pieces both profile screens use: the figures, the reviews and the posts
// (each list shows 20 at a time with "Show more").
import { el, mount } from '../core/dom.js';
import { t, getLang } from '../core/i18n.js';
import { href, routeAvailable } from '../core/router.js';
import { relativeTime, dateTimeText } from '../core/format.js';

const PAGE = 20;

/** The rating as "4.0" / "4,0". */
export function ratingFigure(rating) {
  return new Intl.NumberFormat(getLang() === 'cs' ? 'cs-CZ' : 'en-GB', { minimumFractionDigits: 1, maximumFractionDigits: 1 })
    .format(Math.round(rating * 10) / 10);
}

/** statsList({rating, reviewCount, completed, openJobs}) -> <ul aria-label="Statistics"> */
export function statsList(stats) {
  const items = [
    stats.rating === null
      ? el('li', { class: 'muted' }, t('profile.noRatings'))
      : el('li', { class: 'stat-rating' },
        el('span', { attrs: { 'aria-hidden': 'true' } }, t('profile.rating', { rating: ratingFigure(stats.rating) })),
        el('span', { class: 'visually-hidden' }, t('profile.ratingLabel', { rating: ratingFigure(stats.rating) }))),
    el('li', {}, t('profile.reviewCount', { count: stats.reviewCount })),
    stats.completed === null || stats.completed === undefined ? null
      : el('li', {}, t('profile.completedCount', { count: stats.completed })),
    stats.openJobs === null || stats.openJobs === undefined ? null
      : el('li', {}, t('profile.openJobCount', { count: stats.openJobs })),
  ];
  return el('ul', { class: 'profile-stats', attrs: { 'aria-label': t('profile.statsLabel') } }, ...items);
}

/** A list that shows PAGE rows at a time, with a "Show more" button under it. */
export function pagedList(rows, renderRow, { className = 'plain-list' } = {}) {
  const list = el('ul', { class: className });
  const more = el('div', { class: 'list-more' });
  let shown = 0;
  function step() {
    const start = shown;
    shown = Math.min(rows.length, shown + PAGE);
    for (const r of rows.slice(start, shown)) list.append(el('li', {}, renderRow(r)));
    mount(more, shown < rows.length
      ? el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => {
        const first = shown;
        step();
        const next = list.children[first];
        const target = next && next.querySelector('h3, a, [tabindex]');
        if (target) { if (!target.hasAttribute('tabindex') && target.tagName === 'H3') target.setAttribute('tabindex', '-1'); target.focus(); }
      } } }, t('profile.showMore'))
      : null);
  }
  step();
  return el('div', { class: 'paged' }, list, more);
}

function starsLine(rating) {
  const n = Math.max(0, Math.min(5, Number(rating) || 0));
  return el('span', { class: 'review-stars', attrs: { role: 'img', 'aria-label': t('profile.stars', { count: n }) } },
    '★'.repeat(n), el('span', { class: 'review-stars-off' }, '★'.repeat(5 - n)));
}

/** One review: who, the stars, "For <job>", the comment and when. */
export function reviewItem(r) {
  const name = r.reviewer_name || t('profile.anonymous');
  const who = r.reviewer_name
    ? el('a', { attrs: { href: href('profile', { id: r.reviewer_id }) } }, name)
    : el('span', {}, name);
  return el('article', { class: 'review-item' },
    el('div', { class: 'review-head' }, el('h3', { class: 'review-who' }, who), starsLine(r.rating)),
    r.job_title ? el('p', { class: 'muted small' }, t('profile.reviewFor', { job: r.job_title })) : null,
    r.confirmed_job ? el('p', { class: 'success small review-confirmed' }, '✓ ', t('review.confirmed')) : null,
    r.comment ? el('p', { class: 'prewrap' }, r.comment) : null,
    r.created_at ? el('p', { class: 'muted small' },
      el('time', { attrs: { datetime: r.created_at, title: dateTimeText(r.created_at) } }, relativeTime(r.created_at))) : null);
}

/** reviewsBlock(reviews, {emptyTitle?, emptyBody}) -> the list, or the empty line. */
export function reviewsBlock(reviews, { emptyTitle, emptyBody }) {
  if (!reviews.length) {
    return el('div', { class: 'empty-inline' },
      emptyTitle ? el('h3', {}, emptyTitle) : null,
      el('p', { class: 'muted' }, emptyBody));
  }
  return pagedList(reviews, reviewItem, { className: 'plain-list review-list' });
}

/** postsBlock(posts, {emptyTitle, emptyBody}) -> the person's posts, newest first. */
export function postsBlock(posts, { emptyTitle, emptyBody }) {
  if (!posts.length) {
    return el('div', { class: 'empty-inline' }, el('h3', {}, emptyTitle), el('p', { class: 'muted' }, emptyBody));
  }
  const linked = routeAvailable('community');
  return pagedList(posts, (p) => el('article', { class: 'post-item card' },
    el('p', { class: 'prewrap' }, p.body),
    el('p', { class: 'muted small' },
      linked
        ? el('a', { attrs: { href: href('community', { id: p.id }) } },
          el('time', { attrs: { datetime: p.created_at } }, relativeTime(p.created_at)))
        : el('time', { attrs: { datetime: p.created_at } }, relativeTime(p.created_at)))), { className: 'plain-list post-list' });
}
