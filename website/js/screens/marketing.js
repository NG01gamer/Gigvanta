// Marketing (#/marketing[/queue|calendar|campaigns|accounts|analytics|brand|log], Gigvanta's
// admins only): the controls and the approval queue of the advertisement
// generator (marketing/, run with the service key on a schedule).
//
//   Overview   automation on or off, the emergency stop (its own danger button,
//              asked first), the generator's limits, the counts, this month's
//              optional Claude API spend against its budget; paid advertising
//              is off and isn't a setting.
//   Queue      ads waiting for review: the video (downloaded with the admin's
//              own session and played from a blob: URL), poster, caption,
//              hashtags, link, the site facts used and the check report, with
//              Approve and Reject; approved ads: Schedule per platform, Withdraw.
//   Calendar   scheduled and published ads of the next and last 30 days.
//   Campaigns, Accounts, Analytics (plain tables and CSS bars), Brand, Log.
//
// The server checks every call (rpc/marketing_*); this page only shows what it
// allows. No polling: a Refresh button. Every blob URL is revoked when its
// preview is hidden, the panel is drawn again or the page is left.
import { el, mount } from '../core/dom.js';
import { t, hasText, getLang } from '../core/i18n.js';
import { href } from '../core/router.js';
import { dateTimeText, longDate, relativeTime } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import * as mk from '../api/marketing.js';
import { openDialog } from '../ui/dialog.js';
import { field } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

export const SECTIONS = ['overview', 'queue', 'calendar', 'campaigns', 'accounts', 'analytics', 'brand', 'log'];

// The GitHub Actions secrets each connection needs: the names the publisher and
// the statistics read (.github/workflows/marketing.yml, marketing/README.md "Secrets").
export const SECRETS = {
  tiktok: ['TIKTOK_CLIENT_KEY', 'TIKTOK_CLIENT_SECRET', 'TIKTOK_REFRESH_TOKEN'],
  instagram: ['META_ACCESS_TOKEN', 'INSTAGRAM_USER_ID'],
  youtube: ['YOUTUBE_CLIENT_ID', 'YOUTUBE_CLIENT_SECRET', 'YOUTUBE_REFRESH_TOKEN'],
  facebook: ['META_ACCESS_TOKEN', 'FACEBOOK_PAGE_ID'],
};
export const SHARED_SECRETS = ['SUPABASE_SERVICE_KEY', 'ANTHROPIC_API_KEY', 'ELEVENLABS_API_KEY', 'ELEVENLABS_VOICE_ID'];

const BRAND_COLOURS = [
  ['ink', '#111310'], ['lime', '#C5F653'], ['surface', '#292D27'], ['text', '#F2F3EC'], ['muted', '#ABB1A4'],
  ['olive', '#4A6400'], ['paper', '#F5F5EF'],
];

let seq = 0;
const isAbort = (err) => err && err.name === 'AbortError';
const sectionHref = (s) => (s === 'overview' ? href('marketing') : href('marketing', { section: s }));

/** A refusal in words. */
export function refusalText(err) {
  const m = errorMessage(err, 'marketing');
  return t(m.key, m.params);
}

const word = (prefix, v) => (hasText(`${prefix}.${v}`) ? t(`${prefix}.${v}`) : String(v ?? ''));
const usd = (n) => new Intl.NumberFormat(getLang() === 'cs' ? 'cs-CZ' : 'en-US', { style: 'currency', currency: 'USD' })
  .format(Number(n) || 0);
const num = (n) => (n === null || n === undefined ? '–' : new Intl.NumberFormat(getLang() === 'cs' ? 'cs-CZ' : 'en-GB')
  .format(Number(n)));

/** "30-second ad · Czech · 9:16 vertical · Version A"; a picture ad names its shape only ("1:1 square"). */
export function adTitle(ad) {
  const part = (prefix, v) => (v && hasText(`${prefix}.${v}`) ? t(`${prefix}.${v}`) : String(v || ''));
  const format = ad.template === 'static' && hasText(`mkt.formatShape.${ad.format}`) ? t(`mkt.formatShape.${ad.format}`)
    : part('mkt.format', ad.format);
  return [part('mkt.template', ad.template), part('mkt.lang', ad.lang), format,
    ad.variant ? t('mkt.variant', { variant: String(ad.variant) }) : ''].filter(Boolean).join(' · ');
}

/** What happened in the log, in words. */
export function eventText(e) {
  const key = `mkt.event.${e && e.kind}`;
  return hasText(key) ? t(key) : String((e && e.kind) || '');
}

// The publisher's codes that have a sentence of their own, mkt.why.<code>
// (marketing/worker/publish.mjs PUBLISH_CODES; platform_error has none: the
// platform's own message is shown).
export const WHY_CODES = ['not_scheduled', 'unknown_platform', 'not_connected', 'video_only', 'too_long', 'tiktok_unaudited',
  'no_post_id'];

/** A worker's code in words, or '' for a code without its own sentence. */
export function whyText(code, platform) {
  if (typeof code !== 'string' || !WHY_CODES.includes(code)) return '';
  return t(`mkt.why.${code}`, { platform: word('mkt.platform', typeof platform === 'string' ? platform : '') });
}

/** A note the publisher stored that starts with its code ("video_only: …") in words; any other text as it is. */
export function codedText(text, platform) {
  if (typeof text !== 'string') return '';
  const m = /^([a-z_]{1,40}):\s/.exec(text);
  return (m && whyText(m[1], platform)) || text;
}

/**
 * What an event's details add, in words ('' for nothing): the ad it was about
 * (template, language, format, version), the platform, the generator's counts,
 * the reason as a sentence for each known code (details.code; marketing/worker
 * publish_refused, publish_skipped, publish_failed), else the reason a worker
 * stored (older events, unknown codes), and the error the worker stored when no
 * sentence says it already (marketing/worker: ad_created, render_failed,
 * check_failed, generate_done, files_removed, metrics_collected, publish_*).
 */
export function eventDetail(e) {
  const d = e && e.details && typeof e.details === 'object' && !Array.isArray(e.details) ? e.details : null;
  if (!d) return '';
  const count = (v) => num(Number(v) || 0);
  const parts = [];
  if (typeof d.template === 'string') parts.push(adTitle({ template: d.template, lang: d.lang, format: d.format, variant: d.variant }));
  if (typeof d.platform === 'string') parts.push(word('mkt.platform', d.platform));
  if (e.kind === 'generate_done') parts.push(t('mkt.log.made', { made: count(d.made), failed: count(d.failed) }));
  if (e.kind === 'check_failed' && Array.isArray(d.fails)) parts.push(t('mkt.log.fails', { count: count(d.fails.length) }));
  if (e.kind === 'files_removed') parts.push(t('mkt.log.files', { count: count(d.files) }));
  if (e.kind === 'metrics_collected') parts.push(t('mkt.log.rows', { count: count(d.rows) }));
  // Older publisher events have no code; a skip's reason was its code (not_connected).
  const why = d.code !== undefined ? whyText(d.code, d.platform) : whyText(d.reason, d.platform);
  if (why) parts.push(why);
  // An admin's reason (unscheduled: emergency_stop) is in the event's own words already.
  else if (typeof d.reason === 'string' && d.reason && e.source !== 'admin') parts.push(d.reason);
  if (typeof d.error === 'string' && d.error && !why) parts.push(d.error);
  return parts.join(' · ');
}

/** Why an approved ad hasn't gone out, in words ('' for nothing): the publisher's note or error. */
export function adProblem(ad) {
  if (!ad || !['scheduled', 'failed'].includes(ad.status) || typeof ad.error !== 'string' || !ad.error) return '';
  // The publisher leaves an ad scheduled, with this note, while its platform has no secrets.
  if (/^not_connected\b/.test(ad.error)) return t('mkt.ad.notConnected', { platform: word('mkt.platform', ad.platform) });
  // Its other notes start with their code; a platform's own message is shown as it is.
  return codedText(ad.error, ad.platform);
}

const pad = (n) => String(n).padStart(2, '0');

/** A bar for a table cell: decorative, the number next to it says it. */
function bar(share) {
  const fill = el('span', { class: 'mkt-bar-fill' });
  fill.style.width = `${share}%`;
  return el('span', { class: 'mkt-bar', attrs: { 'aria-hidden': 'true' } }, fill);
}

function table({ caption, head, rows, numeric = [] }) {
  return el('div', { class: 'mkt-table-wrap', attrs: { tabindex: '0', role: 'region', 'aria-label': caption } },
    el('table', { class: 'mkt-table' },
      el('caption', {}, caption),
      el('thead', {}, el('tr', {}, ...head.map((h, i) => el('th', {
        class: numeric.includes(i) ? 'num' : null, attrs: { scope: 'col' } }, h)))),
      el('tbody', {}, ...rows.map((r) => el('tr', {}, ...r.map((c, i) => (i === 0
        ? el('th', { attrs: { scope: 'row' } }, c)
        : el('td', { class: numeric.includes(i) ? 'num' : null }, c))))))));
}

function checkboxGroup({ id, legend, options, checked, hint }) {
  const boxes = options.map(([value, label]) => {
    const input = el('input', { attrs: { type: 'checkbox', id: `${id}-${value}`, value, name: id } });
    input.checked = checked.includes(value);
    return { value, input, node: el('label', { class: 'choice', attrs: { for: input.id } }, input, el('span', {}, label)) };
  });
  const err = el('p', { class: 'field-error', attrs: { id: `${id}-error` }, hidden: true });
  const hintEl = hint ? el('p', { class: 'field-hint', attrs: { id: `${id}-hint` } }, hint) : null;
  const root = el('fieldset', { class: 'choice-group', attrs: { id, ...(hint ? { 'aria-describedby': `${id}-hint` } : {}) } },
    el('legend', { class: 'field-label' }, legend), hintEl,
    el('div', { class: 'choice-row' }, ...boxes.map((b) => b.node)), err);
  return {
    root,
    get values() { return boxes.filter((b) => b.input.checked).map((b) => b.value); },
    focus() { boxes[0].input.focus(); },
    setError(text) {
      err.textContent = text || '';
      err.hidden = !text;
      root.setAttribute('aria-describedby', [hint ? `${id}-hint` : null, text ? err.id : null].filter(Boolean).join(' '));
      if (!text && !hint) root.removeAttribute('aria-describedby');
    },
  };
}

function switchInput(id, label, checked) {
  const input = el('input', { attrs: { type: 'checkbox', id, role: 'switch' } });
  input.checked = !!checked;
  return { input, node: el('label', { class: 'switch', attrs: { for: id } }, input, el('span', {}, label)) };
}

export async function render({ params, signal }) {
  const section = SECTIONS.includes(params && params.section) ? params.section : 'overview';
  const n = ++seq;
  const fid = (x) => `mkt-${n}-${x}`;

  const urls = new Set();
  const revoke = (list) => { for (const u of list) { URL.revokeObjectURL(u); urls.delete(u); } };
  if (signal) signal.addEventListener('abort', () => revoke([...urls]), { once: true });

  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('mkt.title'));
  const tabs = el('nav', { class: 'pills mod-tabs mkt-tabs', attrs: { 'aria-label': t('mkt.tabs') } },
    ...SECTIONS.map((s) => el('a', {
      class: 'pill', attrs: { href: sectionHref(s), ...(s === section ? { 'aria-current': 'page' } : {}) },
    }, t(`mkt.tab.${s}`))));
  const refresh = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } }, t('mkt.refresh'));
  const panel = el('div', { class: 'mod-panel mkt-panel' });
  const root = el('section', { class: 'wrap screen moderation marketing' },
    h1, el('p', { class: 'lede' }, t('mkt.lede')), tabs,
    section === 'brand' ? null : el('div', { class: 'mod-toolbar' }, refresh),
    panel);

  const LOADERS = { overview: loadOverview, queue: loadQueue, calendar: loadCalendar, campaigns: loadCampaigns,
                    accounts: loadAccounts, analytics: loadAnalytics, brand: loadBrand, log: loadLog };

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
      mount(panel, empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'mkt.err.load') }));
    }
  }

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

  // ---- overview --------------------------------------------------------------------

  async function loadOverview() {
    const ov = await mk.overview({ signal });
    const s = ov.settings;
    const stopped = !!s.emergency_stop;

    // Automation
    const auto = switchInput(fid('auto'), t('mkt.auto.label'), s.automation_enabled);
    auto.input.disabled = stopped;
    const autoErr = formError();
    auto.input.addEventListener('change', async () => {
      autoErr.clear();
      const on = auto.input.checked;
      auto.input.disabled = true;
      try {
        await mk.updateSettings({ automation_enabled: on }, { signal });
        toast(t(on ? 'mkt.auto.on' : 'mkt.auto.off'), 'success');
      } catch (err) {
        if (signal && signal.aborted) return;
        auto.input.checked = !on;
        autoErr.show(refusalText(err));
      } finally {
        auto.input.disabled = false;
      }
    });
    const automation = el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('auto-h') } },
      el('h2', { attrs: { id: fid('auto-h') } }, t('mkt.auto.title')),
      el('p', { class: 'muted' }, t('mkt.auto.lede')),
      auto.node,
      stopped ? el('p', { class: 'muted small' }, t('mkt.auto.stopped')) : null,
      autoErr.node);

    // The emergency stop: its own block, a danger button, asked first.
    const stopBtn = el('button', { class: `btn ${stopped ? '' : 'btn-danger'} mkt-stop-btn`, attrs: { type: 'button' } },
      t(stopped ? 'mkt.stop.lift' : 'mkt.stop.button'));
    stopBtn.addEventListener('click', async () => {
      let out = null;
      const done = await openDialog({
        title: t(stopped ? 'mkt.stop.liftTitle' : 'mkt.stop.title'),
        body: t(stopped ? 'mkt.stop.liftBody' : 'mkt.stop.body'),
        confirmLabel: t(stopped ? 'mkt.stop.liftConfirm' : 'mkt.stop.confirm'),
        danger: !stopped,
        onConfirm: async () => {
          try {
            out = await mk.emergencyStop(!stopped);
            return null;
          } catch (err) {
            return refusalText(err);
          }
        },
      });
      if (!done) { if (stopBtn.isConnected) stopBtn.focus(); return; }
      toast(stopped ? t('mkt.stop.lifted')
        : t('mkt.stop.done', { count: out ? out.unscheduled : 0 }), stopped ? 'success' : 'danger');
      await load();
      const again = panel.querySelector('.mkt-stop-btn');
      if (again) again.focus();
    });
    const stop = el('section', { class: `mod-admin-block mkt-stop${stopped ? ' is-on' : ''}`,
                                 attrs: { 'aria-labelledby': fid('stop-h') } },
      el('h2', { attrs: { id: fid('stop-h') } }, t('mkt.stop.heading')),
      stopped ? el('p', { class: 'note note-warning', attrs: { role: 'status' } }, el('strong', {}, t('mkt.stop.isOn')))
        : el('p', { class: 'muted' }, t('mkt.stop.lede')),
      el('div', { class: 'mod-actions' }, stopBtn));

    // Counts
    const counts = el('ul', { class: 'mkt-counts' }, ...mk.STATUSES.map((st) => el('li', {},
      el('a', { attrs: { href: ['pending_review', 'approved', 'failed'].includes(st) ? sectionHref('queue')
        : ['scheduled', 'published'].includes(st) ? sectionHref('calendar') : sectionHref('log') } },
      el('span', { class: 'mkt-count' }, num(ov.counts[st] || 0)), el('span', {}, t(`mkt.status.${st}`))))));
    const countsBlock = el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('counts-h') } },
      el('h2', { attrs: { id: fid('counts-h') } }, t('mkt.counts.title')),
      counts,
      el('p', { class: 'muted small' }, t('mkt.counts.campaigns', { count: ov.campaignsActive })));

    // Money: the optional Claude API, and paid advertising (off)
    const budget = Number(s.ai_monthly_budget_usd) || 0;
    const share = mk.barShare(ov.aiSpend, budget);
    const money = el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('money-h') } },
      el('h2', { attrs: { id: fid('money-h') } }, t('mkt.money.title')),
      el('p', {}, el('strong', {}, t('mkt.money.ai', { spent: usd(ov.aiSpend), budget: usd(budget) }))),
      budget > 0 ? bar(share) : null,
      el('p', { class: 'muted small' }, t(s.ai_enabled ? 'mkt.money.aiOn' : 'mkt.money.aiOff')),
      el('p', { class: 'note' }, t('mkt.money.paidOff')));

    return [stop, automation, countsBlock, money, limitsForm(s)];
  }

  function limitsForm(s) {
    const concepts = field({ id: fid('concepts'), label: t('mkt.limits.concepts'), type: 'number',
                             hint: t('mkt.limits.conceptsHint'), value: s.concepts_per_day });
    concepts.input.setAttribute('min', '0');
    concepts.input.setAttribute('max', '10');
    const variants = field({ id: fid('variants'), label: t('mkt.limits.variants'), type: 'number',
                             hint: t('mkt.limits.variantsHint'), value: s.variants_per_concept });
    variants.input.setAttribute('min', '1');
    variants.input.setAttribute('max', '4');
    const formats = checkboxGroup({ id: fid('formats'), legend: t('mkt.limits.formats'),
      options: mk.FORMATS.map((f) => [f, t(`mkt.format.${f}`)]), checked: s.formats || [] });
    const langs = checkboxGroup({ id: fid('langs'), legend: t('mkt.limits.languages'),
      options: mk.LANGS.map((l) => [l, t(`mkt.lang.${l}`)]), checked: s.languages || [] });
    const ai = switchInput(fid('ai'), t('mkt.limits.ai'), s.ai_enabled);
    const budget = field({ id: fid('budget'), label: t('mkt.limits.budget'), type: 'number',
                           hint: t('mkt.limits.budgetHint'), value: Number(s.ai_monthly_budget_usd || 0) });
    budget.input.setAttribute('min', '0');
    budget.input.setAttribute('max', '50');
    budget.input.setAttribute('step', '0.01');
    budget.input.setAttribute('inputmode', 'decimal');
    const error = formError();
    const save = el('button', { class: 'btn btn-primary', attrs: { type: 'submit' } }, t('mkt.limits.save'));
    let busy = false;
    const fields = { concepts_per_day: concepts, variants_per_concept: variants, formats, languages: langs,
                     ai_monthly_budget_usd: budget };
    const formEl = el('form', { class: 'stack mkt-form', attrs: { novalidate: true, 'aria-labelledby': fid('limits-h') },
      on: { submit: async (e) => {
        e.preventDefault();
        if (busy) return;
        error.clear();
        const res = mk.checkSettings({ concepts_per_day: concepts.input.value.trim(),
          variants_per_concept: variants.input.value.trim(), formats: formats.values, languages: langs.values,
          ai_enabled: ai.input.checked, ai_monthly_budget_usd: budget.input.value.trim().replace(',', '.') });
        for (const [k, f] of Object.entries(fields)) f.setError(res.errors[k] ? t(res.errors[k]) : null);
        if (!res.ok) {
          const first = Object.keys(fields).find((k) => res.errors[k]);
          if (fields[first].input) fields[first].input.focus(); else fields[first].focus();
          return;
        }
        busy = true;
        save.setAttribute('aria-busy', 'true');
        try {
          await mk.updateSettings(res.changes, { signal });
          toast(t('mkt.limits.saved'), 'success');
        } catch (err) {
          if (signal && signal.aborted) return;
          error.show(refusalText(err));
        } finally {
          busy = false;
          save.removeAttribute('aria-busy');
        }
      } } },
      el('h2', { attrs: { id: fid('limits-h') } }, t('mkt.limits.title')),
      el('p', { class: 'muted' }, t('mkt.limits.lede')),
      el('div', { class: 'mkt-two' }, concepts.root, variants.root),
      formats.root, langs.root,
      el('div', { class: 'stack mkt-ai' }, ai.node, el('p', { class: 'muted small' }, t('mkt.limits.aiNote')), budget.root),
      error.node,
      el('div', { class: 'mod-actions' }, save));
    return el('section', { class: 'mod-admin-block' }, formEl);
  }

  // ---- the queue -------------------------------------------------------------------

  async function loadQueue() {
    const [pending, approved, scheduled, failed] = await Promise.all([
      mk.listAds('pending_review', 50, { signal }), mk.listAds('approved', 50, { signal }),
      mk.listAds('scheduled', 50, { signal }), mk.listAds('failed', 50, { signal })]);
    const later = [...failed, ...approved, ...scheduled];
    return [
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('pending-h') } },
        el('h2', { attrs: { id: fid('pending-h') } }, t('mkt.queue.pending', { count: pending.length })),
        el('p', { class: 'muted' }, t('mkt.queue.pendingLede')),
        pending.length ? el('ul', { class: 'mod-list' }, ...pending.map((a) => el('li', {}, adCard(a))))
          : empty({ title: t('mkt.queue.pendingEmpty'), level: 3 })),
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('approved-h') } },
        el('h2', { attrs: { id: fid('approved-h') } }, t('mkt.queue.approved')),
        el('p', { class: 'muted' }, t('mkt.queue.approvedLede')),
        later.length ? el('ul', { class: 'mod-list' }, ...later.map((a) => el('li', {}, adCard(a))))
          : empty({ title: t('mkt.queue.approvedEmpty'), level: 3 })),
    ];
  }

  function previewBlock(ad, title) {
    const box = el('div', { class: 'mkt-media', attrs: { 'aria-live': 'polite' } });
    const status = el('p', { class: 'muted small' });
    const show = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-expanded': 'false',
      'aria-label': t('mkt.preview.showFor', { name: title }) } }, t('mkt.preview.show'));
    let mine = [];
    const hide = () => {
      revoke(mine);
      mine = [];
      mount(box, null);
      show.textContent = t('mkt.preview.show');
      show.setAttribute('aria-label', t('mkt.preview.showFor', { name: title }));
      show.setAttribute('aria-expanded', 'false');
    };
    show.addEventListener('click', async () => {
      if (show.getAttribute('aria-expanded') === 'true') { hide(); return; }
      if (show.getAttribute('aria-busy') === 'true') return;
      show.setAttribute('aria-busy', 'true');
      status.textContent = t('mkt.preview.loading');
      try {
        const poster = ad.poster_path ? await mk.loadMedia(ad.poster_path, { signal }) : null;
        const video = ad.video_path ? await mk.loadMedia(ad.video_path, { signal }) : null;
        for (const m of [poster, video]) if (m && m.url) { urls.add(m.url); mine.push(m.url); }
        if (!box.isConnected) { revoke(mine); mine = []; return; }
        const nodes = [];
        if (video && video.kind === 'video') {
          const v = el('video', { class: 'mkt-video', attrs: { controls: true, preload: 'metadata', playsinline: true,
            'aria-label': t('mkt.preview.video', { name: title }) } });
          if (poster && poster.kind === 'image') v.setAttribute('poster', poster.url);
          v.src = video.url;
          nodes.push(v);
        } else if (poster && poster.kind === 'image') {
          nodes.push(el('img', { class: 'mkt-poster', attrs: { src: poster.url, alt: t('mkt.preview.poster', { name: title }) } }));
        }
        if ((video && video.kind === 'refused') || (poster && poster.kind === 'refused')) {
          nodes.push(el('p', { class: 'note note-warning' }, t('mkt.preview.refused')));
        }
        if (!nodes.length) nodes.push(el('p', { class: 'muted' }, t('mkt.preview.none')));
        mount(box, nodes);
        status.textContent = '';
        show.textContent = t('mkt.preview.hide');
        show.setAttribute('aria-label', t('mkt.preview.hideFor', { name: title }));
        show.setAttribute('aria-expanded', 'true');
      } catch (err) {
        if (isAbort(err) || (signal && signal.aborted)) return;
        status.textContent = t('mkt.preview.failed');
      } finally {
        show.removeAttribute('aria-busy');
      }
    });
    return el('div', { class: 'mkt-preview' }, el('div', { class: 'mod-actions' }, show), status, box);
  }

  // Each fact id (marketing/src/facts.json) with the ad's words that come from it.
  function factsList(ad) {
    const facts = mk.conceptFactWords(ad.concept);
    if (!facts.length) return el('span', { class: 'muted' }, t('mkt.ad.noFacts'));
    return el('ul', { class: 'mkt-facts' }, ...facts.map((f) => el('li', {},
      el('code', {}, f.id), ...f.words.map((w) => [' ', el('q', {}, w)]))));
  }

  function checkBlock(ad) {
    const c = mk.checkSummary(ad.check_report);
    const head = c.state === 'passed' ? t('mkt.check.passed', { count: c.passed.length })
      : c.state === 'failed' ? t('mkt.check.failed', { count: c.failed.length, total: c.failed.length + c.passed.length })
        : t('mkt.check.unknown');
    const items = [...c.failed.map((x) => [x, false]), ...c.passed.map((x) => [x, true])];
    return el('div', { class: `mkt-check mkt-check-${c.state}` },
      el('p', {}, el('strong', {}, head)),
      items.length ? el('details', {},
        el('summary', {}, t('mkt.check.details')),
        el('ul', { class: 'mkt-check-list' }, ...items.map(([text, good]) => el('li', {},
          el('span', { class: good ? 'success' : 'form-error' }, t(good ? 'mkt.check.ok' : 'mkt.check.fail')), ' ', text))))
        : null);
  }

  function statusLine(ad) {
    if (ad.status === 'scheduled') {
      return t('mkt.ad.scheduledFor', { platform: word('mkt.platform', ad.platform), when: dateTimeText(ad.scheduled_for) });
    }
    if (ad.status === 'published') {
      return t('mkt.ad.publishedOn', { platform: word('mkt.platform', ad.platform), when: dateTimeText(ad.published_at) });
    }
    if (ad.status === 'approved' && ad.reviewed_at) return t('mkt.ad.approvedAt', { when: dateTimeText(ad.reviewed_at) });
    return t(`mkt.status.${ad.status}`);
  }

  function adCard(ad) {
    const title = adTitle(ad);
    const id = fid(`ad-${ad.id}`);
    const { hook, lines } = mk.conceptLines(ad.concept);
    const rows = [
      [t('mkt.ad.hook'), hook || null],
      [t('mkt.ad.lines'), lines.length ? el('ul', { class: 'mkt-lines' }, ...lines.map((l) => el('li', {}, l))) : null],
      [t('mkt.ad.caption'), ad.caption ? el('span', { class: 'prewrap' }, ad.caption) : null],
      [t('mkt.ad.hashtags'), Array.isArray(ad.hashtags) && ad.hashtags.length
        ? ad.hashtags.map((h) => `#${String(h).replace(/^#/, '')}`).join(' ') : null],
      [t('mkt.ad.link'), ad.link ? el('a', { attrs: { href: ad.link, target: '_blank', rel: 'noopener noreferrer' } }, ad.link) : null],
      [t('mkt.ad.campaign'), ad.campaign_name || null],
      [t('mkt.ad.facts'), factsList(ad)],
      [t('mkt.ad.check'), checkBlock(ad)],
      [t('mkt.ad.note'), ad.review_note || null],
      [t(ad.status === 'failed' ? 'mkt.ad.error' : 'mkt.ad.notYet'), adProblem(ad) || null],
    ].filter(([, v]) => v !== null && v !== undefined && v !== '');
    const card = el('article', { class: 'card mod-card mkt-ad', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id, tabindex: '-1' } }, title),
        el('span', { class: `badge mkt-badge-${ad.status}` }, t(`mkt.status.${ad.status}`))),
      el('p', { class: 'muted small' }, statusLine(ad), ' · ', t('mkt.ad.made', { ago: relativeTime(ad.created_at) })),
      previewBlock(ad, title),
      el('dl', { class: 'verify-details mod-details mkt-details' },
        ...rows.flatMap(([label, value]) => [el('dt', {}, label), el('dd', { class: 'wrap-anywhere' }, value)])),
      ad.status === 'pending_review' ? reviewForm(ad, title)
        : ['approved', 'scheduled', 'failed'].includes(ad.status) ? scheduleForm(ad, title) : null);
    return card;
  }

  function reviewForm(ad, title) {
    const note = field({ id: fid(`note-${ad.id}`), label: t('mkt.review.note'), type: 'textarea',
                         hint: t('mkt.review.noteHint'), maxLength: mk.LIMITS.note });
    const error = formError();
    const approve = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'button',
      'aria-label': t('mkt.review.approveFor', { name: title }) } }, t('mkt.review.approve'));
    const reject = el('button', { class: 'btn btn-sm', attrs: { type: 'button',
      'aria-label': t('mkt.review.rejectFor', { name: title }) } }, t('mkt.review.reject'));
    const box = el('div', { class: 'stack mod-decide mkt-review' }, note.root,
      el('div', { class: 'mod-actions' }, approve, reject), error.node);
    async function decide(decision) {
      error.clear();
      note.setError(null);
      if (note.input.value.trim().length > mk.LIMITS.note) {
        note.setError(t('refusal.note_long'));
        note.input.focus();
        return;
      }
      approve.disabled = true;
      reject.disabled = true;
      try {
        const saved = await mk.reviewAd(ad.id, decision, note.input.value, { signal });
        toast(t(decision === 'approve' ? 'mkt.review.approved' : 'mkt.review.rejected', { name: title }), 'success');
        const card = box.closest('article');
        box.remove();
        countPending();
        if (decision === 'approve' && card) {
          // It moves to "Approved and scheduled", ready to schedule.
          const fresh = adCard(saved);
          card.replaceWith(fresh);
          const h = fresh.querySelector('h3');
          if (h) h.focus();
        } else if (card) {
          cardGone(card);
        }
      } catch (err) {
        if (signal && signal.aborted) return;
        approve.disabled = false;
        reject.disabled = false;
        error.show(refusalText(err));
      }
    }
    approve.addEventListener('click', () => decide('approve'));
    reject.addEventListener('click', () => decide('reject'));
    return box;
  }

  /** "Waiting for review (n)" follows the cards still waiting. */
  function countPending() {
    const h = document.getElementById(fid('pending-h'));
    if (h) h.textContent = t('mkt.queue.pending', { count: h.closest('section').querySelectorAll('.mkt-review').length });
  }

  function defaultWhen() {
    const d = new Date(Date.now() + 60 * 60 * 1000);
    d.setMinutes(0, 0, 0);
    return { date: `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`, time: `${pad(d.getHours())}:00` };
  }

  function scheduleForm(ad, title) {
    const when = ad.status === 'scheduled' && ad.scheduled_for ? new Date(ad.scheduled_for) : null;
    const def = when && !Number.isNaN(when.getTime())
      ? { date: `${when.getFullYear()}-${pad(when.getMonth() + 1)}-${pad(when.getDate())}`,
          time: `${pad(when.getHours())}:${pad(when.getMinutes())}` }
      : defaultWhen();
    const platform = field({ id: fid(`platform-${ad.id}`), label: t('mkt.schedule.platform'), type: 'select',
      options: mk.PLATFORMS.map((p) => [p, t(`mkt.platform.${p}`)]), value: ad.platform || 'tiktok' });
    const date = field({ id: fid(`date-${ad.id}`), label: t('mkt.schedule.date'), type: 'date', value: def.date });
    const time = field({ id: fid(`time-${ad.id}`), label: t('mkt.schedule.time'), type: 'time', value: def.time,
                         hint: t('mkt.schedule.timeHint') });
    const error = formError();
    const go = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'submit',
      'aria-label': t('mkt.schedule.buttonFor', { name: title }) } }, t('mkt.schedule.button'));
    const withdraw = el('button', { class: 'btn btn-danger btn-sm', attrs: { type: 'button',
      'aria-label': t('mkt.withdraw.buttonFor', { name: title }) } }, t('mkt.withdraw.button'));
    let busy = false;
    const formEl = el('form', { class: 'stack mod-decide mkt-schedule', attrs: { novalidate: true },
      on: { submit: async (e) => {
        e.preventDefault();
        if (busy) return;
        error.clear();
        date.setError(null);
        const at = mk.localDateTime(date.input.value, time.input.value);
        if (!at || at.getTime() < Date.now() - 5 * 60 * 1000) {
          date.setError(t('refusal.bad_time'));
          date.input.focus();
          return;
        }
        busy = true;
        go.setAttribute('aria-busy', 'true');
        try {
          const saved = await mk.scheduleAd(ad.id, platform.input.value, at, { signal });
          toast(t('mkt.schedule.done', { platform: word('mkt.platform', saved.platform), when: dateTimeText(saved.scheduled_for) }),
            'success');
          const card = formEl.closest('article');
          if (card) {
            const fresh = adCard(saved);
            card.replaceWith(fresh);
            const h = fresh.querySelector('h3');
            if (h) h.focus();
          }
        } catch (err) {
          if (signal && signal.aborted) return;
          error.show(refusalText(err));
        } finally {
          busy = false;
          go.removeAttribute('aria-busy');
        }
      } } },
      el('h4', {}, t(ad.status === 'scheduled' ? 'mkt.schedule.move' : 'mkt.schedule.title')),
      el('div', { class: 'mkt-three' }, platform.root, date.root, time.root),
      error.node,
      el('div', { class: 'mod-actions' }, go, withdraw));
    withdraw.addEventListener('click', async () => {
      const done = await openDialog({
        title: t('mkt.withdraw.title'),
        body: t('mkt.withdraw.body'),
        confirmLabel: t('mkt.withdraw.confirm'),
        danger: true,
        onConfirm: async () => {
          try { await mk.withdrawAd(ad.id, { signal }); return null; } catch (err) { return refusalText(err); }
        },
      });
      if (!done) { if (withdraw.isConnected) withdraw.focus(); return; }
      toast(t('mkt.withdraw.done', { name: title }), 'success');
      const card = formEl.closest('article');
      if (card) cardGone(card);
    });
    return formEl;
  }

  /** After a card goes: focus the next card's heading, else the section's. */
  function cardGone(card) {
    const item = card.closest('li') || card;
    const list = item.parentElement;
    const next = item.nextElementSibling || item.previousElementSibling;
    const block = item.closest('section');
    item.remove();
    const h = next && next.querySelector('h3');
    if (h) { h.focus(); return; }
    if (list && !list.children.length) list.replaceWith(empty({ title: t('mkt.queue.nothingLeft'), level: 3 }));
    const h2 = block && block.querySelector('h2');
    if (h2) { h2.setAttribute('tabindex', '-1'); h2.focus(); } else h1.focus();
  }

  // ---- calendar --------------------------------------------------------------------

  async function loadCalendar() {
    const [scheduled, published] = await Promise.all([mk.listAds('scheduled', 200, { signal }),
      mk.listAds('published', 200, { signal })]);
    const { next, last } = mk.calendarDays([...scheduled, ...published]);
    const now = new Date();
    // Days and times are Prague's, whatever the computer's clock says.
    const dayList = (days, at) => el('ol', { class: 'mkt-days' }, ...days.map((d) => el('li', {},
      el('h3', {}, longDate(d.day)),
      el('ul', { class: 'mkt-day-ads' }, ...d.ads.map((a) => el('li', {},
        el('span', { class: 'mkt-time' }, mk.pragueTime(a[at], getLang())),
        ' ', el('strong', {}, word('mkt.platform', a.platform)), ' · ', adTitle(a),
        a.campaign_name ? [' · ', a.campaign_name] : null,
        mk.isOverdue(a, now) ? [' · ', el('span', { class: 'mkt-late' }, adProblem(a) || t('mkt.calendar.late'))] : null,
        a.status === 'published' && a.post_url && /^https:\/\//.test(a.post_url)
          ? [' · ', el('a', { attrs: { href: a.post_url, target: '_blank', rel: 'noopener noreferrer',
            'aria-label': t('mkt.calendar.openFor', { name: adTitle(a), platform: word('mkt.platform', a.platform) }) } },
          t('mkt.calendar.open'))]
          : null))))));
    return [
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('next-h') } },
        el('h2', { attrs: { id: fid('next-h') } }, t('mkt.calendar.next')),
        el('p', { class: 'muted small' }, t('mkt.calendar.prague')),
        next.length ? dayList(next, 'scheduled_for') : empty({ title: t('mkt.calendar.nextEmpty'), level: 3 })),
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('last-h') } },
        el('h2', { attrs: { id: fid('last-h') } }, t('mkt.calendar.last')),
        last.length ? dayList(last, 'published_at') : empty({ title: t('mkt.calendar.lastEmpty'), level: 3 })),
    ];
  }

  // ---- campaigns -------------------------------------------------------------------

  async function loadCampaigns() {
    const list = await mk.listCampaigns({ signal });
    const formSlot = el('div', {});
    const add = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'button' } }, t('mkt.campaign.new'));
    add.addEventListener('click', () => {
      mount(formSlot, campaignForm(null, () => { mount(formSlot, null); add.focus(); }));
      formSlot.querySelector('input').focus();
    });
    return [
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('camp-h') } },
        el('h2', { attrs: { id: fid('camp-h') } }, t('mkt.campaign.title')),
        el('p', { class: 'muted' }, t('mkt.campaign.lede')),
        el('div', { class: 'mod-actions' }, add),
        formSlot,
        list.length ? el('ul', { class: 'mod-list' }, ...list.map((c) => el('li', {}, campaignCard(c))))
          : empty({ title: t('mkt.campaign.empty'), level: 3 })),
    ];
  }

  function campaignCard(c) {
    const id = fid(`camp-${c.id}`);
    const edit = el('button', { class: 'btn btn-sm', attrs: { type: 'button', 'aria-label': t('mkt.campaign.editFor', { name: c.name }) } },
      t('mkt.campaign.edit'));
    const slot = el('div', {});
    const card = el('article', { class: 'card mod-card', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id, tabindex: '-1' } }, c.name),
        el('span', { class: 'badge' }, word('mkt.campaignStatus', c.status))),
      el('dl', { class: 'verify-details mod-details' },
        el('dt', {}, t('mkt.campaign.objective')), el('dd', {}, word('mkt.objective', c.objective)),
        el('dt', {}, t('mkt.campaign.audience')), el('dd', {}, word('mkt.audience', c.audience)),
        el('dt', {}, t('mkt.campaign.languages')), el('dd', {}, (c.languages || []).map((l) => word('mkt.lang', l)).join(', ')),
        el('dt', {}, t('mkt.campaign.platforms')), el('dd', {}, (c.platforms || []).length
          ? c.platforms.map((p) => word('mkt.platform', p)).join(', ') : t('mkt.campaign.noPlatforms')),
        el('dt', {}, t('mkt.campaign.link')), el('dd', { class: 'wrap-anywhere' }, el('ul', { class: 'mkt-links' },
          ...mk.campaignLinks(c).map((l) => el('li', {}, l.platform ? [word('mkt.platform', l.platform), ': '] : null,
            el('code', {}, l.url))))),
        el('dt', {}, t('mkt.campaign.dates')), el('dd', {}, c.starts_on || c.ends_on
          ? `${c.starts_on ? longDate(c.starts_on) : '…'} – ${c.ends_on ? longDate(c.ends_on) : '…'}` : t('mkt.campaign.noDates')),
        el('dt', {}, t('mkt.campaign.results')), el('dd', {}, t('mkt.campaign.resultsValue', { ads: num(c.ads), signups: num(c.signups) })),
        c.notes ? [el('dt', {}, t('mkt.campaign.notes')), el('dd', { class: 'prewrap' }, c.notes)] : null),
      el('div', { class: 'mod-actions' }, edit),
      slot);
    edit.addEventListener('click', () => {
      mount(slot, campaignForm(c, () => { mount(slot, null); edit.focus(); }));
      slot.querySelector('input').focus();
    });
    return card;
  }

  function campaignForm(c, close) {
    const k = c ? c.id : 'new';
    const v = c || { languages: ['cs', 'en'], platforms: [], status: 'draft', objective: 'worker_signups', audience: 'workers' };
    const name = field({ id: fid(`cn-${k}`), label: t('mkt.campaign.name'), maxLength: mk.LIMITS.name, value: v.name || '' });
    const objective = field({ id: fid(`co-${k}`), label: t('mkt.campaign.objective'), type: 'select',
      options: mk.OBJECTIVES.map((o) => [o, t(`mkt.objective.${o}`)]), value: v.objective });
    const audience = field({ id: fid(`ca-${k}`), label: t('mkt.campaign.audience'), type: 'select',
      options: mk.AUDIENCES.map((o) => [o, t(`mkt.audience.${o}`)]), value: v.audience });
    const langs = checkboxGroup({ id: fid(`cl-${k}`), legend: t('mkt.campaign.languages'),
      options: mk.LANGS.map((l) => [l, t(`mkt.lang.${l}`)]), checked: v.languages || [] });
    const platforms = checkboxGroup({ id: fid(`cp-${k}`), legend: t('mkt.campaign.platforms'),
      options: mk.PLATFORMS.map((p) => [p, t(`mkt.platform.${p}`)]), checked: v.platforms || [] });
    const locked = !!c && c.status !== 'draft';
    const utm = field({ id: fid(`cu-${k}`), label: t('mkt.campaign.utm'), maxLength: 40, value: v.utm_campaign || '',
      hint: t(locked ? 'mkt.campaign.utmLocked' : 'mkt.campaign.utmHint'), autocomplete: 'off' });
    utm.input.readOnly = locked;
    const starts = field({ id: fid(`cs-${k}`), label: t('mkt.campaign.starts'), type: 'date', value: v.starts_on || '' });
    const ends = field({ id: fid(`ce-${k}`), label: t('mkt.campaign.ends'), type: 'date', value: v.ends_on || '' });
    const status = field({ id: fid(`cst-${k}`), label: t('mkt.campaign.status'), type: 'select',
      options: mk.CAMPAIGN_STATUSES.map((s) => [s, t(`mkt.campaignStatus.${s}`)]), value: v.status });
    const notes = field({ id: fid(`cno-${k}`), label: t('mkt.campaign.notes'), type: 'textarea', maxLength: mk.LIMITS.notes,
      counter: true, value: v.notes || '' });
    const error = formError();
    const save = el('button', { class: 'btn btn-primary btn-sm', attrs: { type: 'submit' } }, t('mkt.campaign.save'));
    const cancel = el('button', { class: 'btn btn-sm', attrs: { type: 'button' } }, t('form.cancel'));
    cancel.addEventListener('click', close);
    const fields = { name, objective, audience, languages: langs, status, utm_campaign: utm, ends_on: ends, notes };
    let busy = false;
    return el('form', { class: 'card stack mkt-form', attrs: { novalidate: true, 'aria-label': t(c ? 'mkt.campaign.editTitle' : 'mkt.campaign.newTitle') },
      on: { submit: async (e) => {
        e.preventDefault();
        if (busy) return;
        error.clear();
        const res = mk.checkCampaign({ id: c ? c.id : undefined, current_utm: c ? c.utm_campaign : undefined,
          name: name.input.value, objective: objective.input.value, audience: audience.input.value, languages: langs.values,
          platforms: platforms.values, status: status.input.value, utm_campaign: utm.input.value, starts_on: starts.input.value,
          ends_on: ends.input.value, notes: notes.input.value });
        for (const [key, f] of Object.entries(fields)) f.setError(res.errors[key] ? t(res.errors[key]) : null);
        if (!res.ok) {
          const first = Object.keys(fields).find((key) => res.errors[key]);
          if (fields[first].input) fields[first].input.focus(); else fields[first].focus();
          return;
        }
        busy = true;
        save.setAttribute('aria-busy', 'true');
        try {
          await mk.saveCampaign(res.fields, { signal });
          toast(t('mkt.campaign.saved', { name: res.fields.name }), 'success');
          await load();
          const h = panel.querySelector('h2');
          if (h) { h.setAttribute('tabindex', '-1'); h.focus(); }
        } catch (err) {
          if (signal && signal.aborted) return;
          error.show(refusalText(err));
        } finally {
          busy = false;
          save.removeAttribute('aria-busy');
        }
      } } },
      el('h3', {}, t(c ? 'mkt.campaign.editTitle' : 'mkt.campaign.newTitle')),
      name.root, el('div', { class: 'mkt-two' }, objective.root, audience.root),
      langs.root, platforms.root, utm.root,
      el('div', { class: 'mkt-two' }, starts.root, ends.root),
      status.root, notes.root, error.node,
      el('div', { class: 'mod-actions' }, save, cancel));
  }

  // ---- accounts --------------------------------------------------------------------

  async function loadAccounts() {
    const ov = await mk.overview({ signal });
    return [
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('acc-h') } },
        el('h2', { attrs: { id: fid('acc-h') } }, t('mkt.accounts.title')),
        el('p', { class: 'muted' }, t('mkt.accounts.lede')),
        el('ul', { class: 'mod-list' }, ...ov.accounts.map((a) => el('li', {}, accountCard(a))))),
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('sec-h') } },
        el('h2', { attrs: { id: fid('sec-h') } }, t('mkt.accounts.sharedTitle')),
        el('p', {}, t('mkt.accounts.sharedLede')),
        el('ul', { class: 'mkt-secrets' }, ...SHARED_SECRETS.map((s) => el('li', {}, el('code', {}, s), ' ',
          el('span', { class: 'muted' }, t(`mkt.accounts.secret.${s}`))))),
        el('p', { class: 'muted small' }, t('mkt.accounts.never'))),
    ];
  }

  function accountCard(a) {
    const name = word('mkt.platform', a.platform);
    const id = fid(`acc-${a.platform}`);
    const handle = field({ id: fid(`h-${a.platform}`), label: t('mkt.accounts.handle'), maxLength: mk.LIMITS.handle,
                           value: a.handle || '', autocomplete: 'off', hint: t('mkt.accounts.handleHint') });
    const save = el('button', { class: 'btn btn-sm', attrs: { type: 'submit', 'aria-label': t('mkt.accounts.saveFor', { name }) } },
      t('mkt.accounts.save'));
    const error = formError();
    let busy = false;
    const form = el('form', { class: 'stack', attrs: { novalidate: true }, on: { submit: async (e) => {
      e.preventDefault();
      if (busy) return;
      error.clear();
      busy = true;
      save.setAttribute('aria-busy', 'true');
      try {
        await mk.setAccount(a.platform, handle.input.value, { signal });
        toast(t('mkt.accounts.saved', { name }), 'success');
      } catch (err) {
        if (signal && signal.aborted) return;
        error.show(refusalText(err));
      } finally {
        busy = false;
        save.removeAttribute('aria-busy');
      }
    } } }, el('div', { class: 'composer-row mkt-handle' }, handle.root, save), error.node);
    return el('article', { class: 'card mod-card', attrs: { 'aria-labelledby': id } },
      el('div', { class: 'mod-card-head' },
        el('h3', { attrs: { id } }, name),
        el('span', { class: `badge mkt-acc-${a.status}` }, word('mkt.accStatus', a.status))),
      a.last_checked_at ? el('p', { class: 'muted small' }, t('mkt.accounts.checked', { when: dateTimeText(a.last_checked_at) })) : null,
      a.status === 'error' && a.last_error ? el('p', { class: 'note note-warning wrap-anywhere' }, codedText(a.last_error, a.platform)) : null,
      form,
      el('p', { class: 'small' }, t('mkt.accounts.secretsFor', { name })),
      el('ul', { class: 'mkt-secrets' }, ...SECRETS[a.platform].map((s) => el('li', {}, el('code', {}, s)))));
  }

  // ---- analytics -------------------------------------------------------------------

  async function loadAnalytics() {
    const out = el('div', { class: 'stack' });
    const pick = field({ id: fid('days'), label: t('mkt.analytics.period'), type: 'select',
      options: [7, 30, 90].map((d) => [d, t('mkt.analytics.days', { count: d })]), value: 30 });
    const status = el('p', { class: 'visually-hidden', attrs: { role: 'status' } });
    async function draw(days) {
      const a = await mk.analytics(days, { signal });
      mount(out, analyticsTables(a));
      status.textContent = t('mkt.analytics.shown', { count: a.days });
    }
    pick.input.addEventListener('change', async () => {
      try { await draw(Number(pick.input.value)); } catch (err) {
        if (!isAbort(err)) status.textContent = t('mkt.err.load');
      }
    });
    await draw(30);
    return [
      el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid('an-h') } },
        el('h2', { attrs: { id: fid('an-h') } }, t('mkt.analytics.title')),
        el('p', { class: 'muted' }, t('mkt.analytics.lede')),
        el('div', { class: 'mkt-period' }, pick.root), status, out),
    ];
  }

  function analyticsTables(a) {
    const maxViews = Math.max(0, ...a.ads.map((x) => Number(x.views) || 0));
    const ads = a.ads.length ? table({
      caption: t('mkt.analytics.adsCaption'),
      head: [t('mkt.analytics.ad'), t('mkt.analytics.platform'), t('mkt.analytics.views'), t('mkt.analytics.likes'),
        t('mkt.analytics.comments'), t('mkt.analytics.shares'), t('mkt.analytics.clicks')],
      numeric: [2, 3, 4, 5, 6],
      rows: a.ads.map((x) => [
        [adTitle(x), x.campaign_name ? el('span', { class: 'muted small mkt-sub' }, x.campaign_name) : null],
        word('mkt.platform', x.platform),
        [num(x.views), bar(mk.barShare(x.views, maxViews))], num(x.likes), num(x.comments), num(x.shares), num(x.clicks)]),
    }) : empty({ title: t('mkt.analytics.adsEmpty'), level: 3 });

    const bySource = mk.signupsBySource(a.signups);
    const maxSource = Math.max(0, ...bySource.map((x) => x.total));
    const signups = bySource.length ? table({
      caption: t('mkt.analytics.signupsCaption'),
      head: [t('mkt.analytics.campaign'), t('mkt.analytics.source'), t('mkt.analytics.workers'), t('mkt.analytics.employers'),
        t('mkt.analytics.unknown'), t('mkt.analytics.total')],
      numeric: [2, 3, 4, 5],
      // Sign-ups from posts without a campaign are a row of their own per month, never a campaign's.
      rows: bySource.map((x) => [x.organic ? t('mkt.analytics.organicRow', { month: mk.monthLabel(x.month, getLang()) })
        : x.campaign_name || x.utm_campaign, x.utm_source === 'unknown' ? t('mkt.analytics.noSource') : x.utm_source,
        num(x.worker), num(x.employer), num(x.unknown), [num(x.total), bar(mk.barShare(x.total, maxSource))]]),
    }) : empty({ title: t('mkt.analytics.signupsEmpty'), level: 3 });

    const byDay = mk.signupsByDay(a.signups);
    const maxDay = Math.max(0, ...byDay.map((x) => x.total));
    const days = byDay.length ? table({
      caption: t('mkt.analytics.daysCaption'),
      head: [t('mkt.analytics.day'), t('mkt.analytics.total')],
      numeric: [1],
      rows: byDay.map((x) => [longDate(x.day), [num(x.total), bar(mk.barShare(x.total, maxDay))]]),
    }) : null;

    const perAd = (x) => (x.ads ? Math.round((Number(x.views) || 0) / x.ads) : 0);
    const maxPer = Math.max(0, ...a.variants.map(perAd));
    const ab = a.variants.length ? table({
      caption: t('mkt.analytics.abCaption'),
      head: [t('mkt.analytics.template'), t('mkt.analytics.variant'), t('mkt.analytics.adsCount'), t('mkt.analytics.views'),
        t('mkt.analytics.likes'), t('mkt.analytics.shares'), t('mkt.analytics.clicks'), t('mkt.analytics.perAd')],
      numeric: [2, 3, 4, 5, 6, 7],
      rows: a.variants.map((x) => [word('mkt.template', x.template), x.variant, num(x.ads), num(x.views), num(x.likes),
        num(x.shares), num(x.clicks), [num(perAd(x)), bar(mk.barShare(perAd(x), maxPer))]]),
    }) : empty({ title: t('mkt.analytics.abEmpty'), level: 3 });

    return [
      el('h3', {}, t('mkt.analytics.adsTitle')), ads,
      el('h3', {}, t('mkt.analytics.signupsTitle')),
      el('p', { class: 'muted small' }, t('mkt.analytics.signupsNote')), signups, days,
      el('h3', {}, t('mkt.analytics.abTitle')),
      el('p', { class: 'muted small' }, t('mkt.analytics.abNote')), ab,
    ];
  }

  // ---- brand -----------------------------------------------------------------------

  async function loadBrand() {
    const swatches = el('ul', { class: 'mkt-swatches' }, ...BRAND_COLOURS.map(([key, hex]) => el('li', {},
      el('span', { class: `mkt-swatch mkt-swatch-${key}`, attrs: { 'aria-hidden': 'true' } }),
      el('span', {}, el('strong', {}, t(`mkt.brand.colour.${key}`)), el('br'), el('code', {}, hex)))));
    const block = (id, title, ...body) => el('section', { class: 'mod-admin-block', attrs: { 'aria-labelledby': fid(id) } },
      el('h2', { attrs: { id: fid(id) } }, title), ...body);
    return [
      block('colours', t('mkt.brand.colours'), el('p', { class: 'muted' }, t('mkt.brand.coloursLede')), swatches),
      block('type', t('mkt.brand.type'),
        el('p', { class: 'mkt-font-display' }, t('mkt.brand.sampleDisplay')),
        el('p', { class: 'muted small' }, t('mkt.brand.display')),
        el('p', { class: 'mkt-font-body' }, t('mkt.brand.sampleBody')),
        el('p', { class: 'muted small' }, t('mkt.brand.body'))),
      block('logo', t('mkt.brand.logo'),
        el('div', { class: 'mkt-logo' }, el('img', { attrs: { src: 'img/logo.svg', alt: t('mkt.brand.logoAlt'), width: '96', height: '96' } })),
        el('p', { class: 'muted' }, t('mkt.brand.logoLede'))),
      block('music', t('mkt.brand.music'), el('p', {}, t('mkt.brand.musicLede'))),
      block('rules', t('mkt.brand.rules'),
        el('ul', { class: 'mkt-rules' }, ...['real', 'facts', 'noFake', 'cta', 'approval', 'noPaid'].map((r) =>
          el('li', {}, t(`mkt.brand.rule.${r}`))))),
    ];
  }

  // ---- log -------------------------------------------------------------------------

  async function loadLog() {
    const rows = await mk.listEvents(100, { signal });
    if (!rows.length) return empty({ title: t('mkt.log.empty'), level: 2 });
    return [
      el('h2', {}, t('mkt.log.title')),
      el('ol', { class: 'mod-log' }, ...rows.map((e) => el('li', { class: 'mod-log-row' },
        el('p', {}, el('strong', {}, eventText(e)),
          eventDetail(e) ? [' · ', el('span', { class: 'wrap-anywhere' }, eventDetail(e))] : null,
          e.details && e.details.name ? [' · ', el('span', { class: 'wrap-anywhere' }, e.details.name)] : null),
        el('p', { class: 'muted small' }, t('mkt.log.by', {
          who: e.actor ? (e.actor_name || t('mod.log.formerModerator')) : word('mkt.source', e.source),
          when: dateTimeText(e.at) })),
        e.details && e.details.note ? el('p', { class: 'prewrap wrap-anywhere' }, t('mod.log.note', { note: e.details.note })) : null,
        e.ad_id ? el('p', { class: 'muted small' }, t('mkt.log.ad', { id: String(e.ad_id).slice(0, 8) })) : null))),
    ];
  }

  await load({ first: true });
  return root;
}
