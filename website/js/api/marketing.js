// The admins' Marketing page calls (docs/web/server-reference.md §4, rpc/marketing_*):
// the overview and settings, the approval queue, campaigns, accounts, analytics
// and the log. The server answers admins only and checks every value; nothing
// here decides who may do what. Paid advertising has no call at all.
//
// Files (the videos and posters the generator stored in the private bucket
// `marketing`) are downloaded with the admin's own token and typed only by
// their bytes (MP4, JPEG or PNG), never by the type they were stored with,
// because a blob URL runs with this site's origin. Anything else gets no URL.
//
// Nothing here touches document or window at import time (node --test imports it).
import { rpc, storageDownload } from './http.js';
import { getSession } from './auth.js';
import { sniffType } from '../core/fileCheck.js';

export const BUCKET = 'marketing';
export const STATUSES = ['pending_review', 'approved', 'scheduled', 'published', 'failed', 'rejected', 'withdrawn'];
export const PLATFORMS = ['tiktok', 'instagram', 'youtube', 'facebook'];
export const FORMATS = ['vertical', 'square', 'landscape', 'static-square', 'static-vertical'];
export const LANGS = ['cs', 'en'];
export const TEMPLATES = ['ad30', 'hire20', 'feature15', 'static'];
export const OBJECTIVES = ['awareness', 'worker_signups', 'employer_signups', 'feature'];
export const AUDIENCES = ['workers', 'employers', 'parents', 'all'];
export const CAMPAIGN_STATUSES = ['draft', 'active', 'paused', 'ended'];
export const UTM_NAME = /^[a-z0-9-]{3,40}$/;
// Link names of posts without a campaign (marketing/src/concepts.mjs organicCampaign); campaigns can't take
// one starting with organic- (20261227200000_marketing_organic.sql).
const ORGANIC = /^organic-\d{4}-(0[1-9]|1[0-2])$/;
export const LIMITS = { concepts: [0, 10], variants: [1, 4], aiBudget: [0, 50], note: 500, name: 80, notes: 2000,
                        handle: 100 };
/** The site the ads send people to. */
export const SITE = 'https://gigvanta.eu/';
const PATH = /^ads\/\d{4}-\d{2}-\d{2}\/[A-Za-z0-9_-]{1,64}\.(mp4|jpg|png)$/;

const asMe = () => {
  const s = getSession();
  return s ? { asUser: s.user.id } : {};
};
const call = (fn, args, signal) => rpc(fn, args, { ...asMe(), signal });
const list = (v) => (Array.isArray(v) ? v : []);

/** {settings, counts, accounts, events, ai_spend_month_usd, campaigns_active} */
export async function overview({ signal } = {}) {
  const d = await call('marketing_overview', {}, signal);
  return {
    settings: (d && d.settings) || {},
    counts: (d && d.counts) || {},
    accounts: list(d && d.accounts),
    events: list(d && d.events),
    aiSpend: Number(d && d.ai_spend_month_usd) || 0,
    campaignsActive: Number(d && d.campaigns_active) || 0,
  };
}

/** Ads newest first: one status, or all with null. */
export async function listAds(status = null, limit = 50, { signal } = {}) {
  return list(await call('marketing_list_ads', { p_status: status, p_limit: limit }, signal));
}

/** reviewAd(id, 'approve'|'reject', note) -> the ad as saved. */
export async function reviewAd(id, decision, note, { signal } = {}) {
  const n = String(note ?? '').trim();
  return call('marketing_review', { p_ad: id, p_decision: decision, p_note: n || null }, signal);
}

/** scheduleAd(id, platform, Date | ISO string) -> the ad as saved. */
export async function scheduleAd(id, platform, at, { signal } = {}) {
  const iso = at instanceof Date ? at.toISOString() : String(at);
  return call('marketing_schedule', { p_ad: id, p_platform: platform, p_at: iso }, signal);
}

export async function withdrawAd(id, { signal } = {}) {
  return call('marketing_withdraw', { p_ad: id }, signal);
}

/** saveCampaign({id?, name, ...}) -> the campaign's id. */
export async function saveCampaign(fields, { signal } = {}) {
  return call('marketing_save_campaign', { p: fields }, signal);
}

export async function listCampaigns({ signal } = {}) {
  return list(await call('marketing_list_campaigns', {}, signal));
}

/** updateSettings({key: value, ...}) -> the settings as saved. */
export async function updateSettings(changes, { signal } = {}) {
  return call('marketing_update_settings', { p: changes }, signal);
}

/** emergencyStop(true|false) -> {settings, unscheduled}. */
export async function emergencyStop(on, { signal } = {}) {
  const d = await call('marketing_emergency_stop', { p_on: !!on }, signal);
  return { settings: (d && d.settings) || {}, unscheduled: Number(d && d.unscheduled) || 0 };
}

export async function listEvents(limit = 100, { signal } = {}) {
  return list(await call('marketing_events_list', { p_limit: limit }, signal));
}

/** analytics(days) -> {days, since, ads, signups, variants} */
export async function analytics(days = 30, { signal } = {}) {
  const d = await call('marketing_analytics', { p_days: days }, signal);
  return { days: Number(d && d.days) || days, since: (d && d.since) || null, ads: list(d && d.ads),
           signups: list(d && d.signups), variants: list(d && d.variants) };
}

/** setAccount(platform, handle) -> the account as saved. */
export async function setAccount(platform, handle, { signal } = {}) {
  return call('marketing_set_account', { p_platform: platform, p_handle: String(handle ?? '').trim() }, signal);
}

// ---------------------------------------------------------------------------
// Files
// ---------------------------------------------------------------------------

/** True for the start of an MP4 file (an ISO media file: a "ftyp" box first). */
export function isMp4(bytes) {
  const b = bytes instanceof ArrayBuffer ? new Uint8Array(bytes) : bytes;
  return b instanceof Uint8Array && b.length >= 12 && b[4] === 0x66 && b[5] === 0x74 && b[6] === 0x79 && b[7] === 0x70;
}

/** 'video/mp4' | 'image/jpeg' | 'image/png' | null, from the file's first bytes. */
export function mediaType(bytes) {
  if (isMp4(bytes)) return 'video/mp4';
  const t = sniffType(bytes);
  return t === 'image/jpeg' || t === 'image/png' ? t : null;
}

/** True for an object key the generator writes (ads/<date>/<name>.<mp4|jpg|png>). */
export function mediaPath(path) {
  return typeof path === 'string' && PATH.test(path);
}

/**
 * loadMedia(path) -> {kind: 'video'|'image'|'refused', type?, url?}. The caller
 * revokes the URL when it is done with it. A path that isn't the generator's
 * is never fetched.
 */
export async function loadMedia(path, { signal, makeUrl = (b) => URL.createObjectURL(b) } = {}) {
  if (!mediaPath(path)) return { kind: 'refused' };
  const bytes = await storageDownload(BUCKET, path, { ...asMe(), signal });
  const type = mediaType(new Uint8Array(bytes, 0, Math.min(bytes.byteLength, 16)));
  if (!type) return { kind: 'refused' };
  return { kind: type === 'video/mp4' ? 'video' : 'image', type, url: makeUrl(new Blob([bytes], { type })) };
}

// ---------------------------------------------------------------------------
// Pure helpers the page uses (and the unit tests check)
// ---------------------------------------------------------------------------

/** The link an ad of a campaign points at: gigvanta.eu with its utm values. */
export function campaignLink(utm, source) {
  const q = new URLSearchParams();
  q.set('utm_campaign', utm);
  if (source) q.set('utm_source', source);
  return `${SITE}?${q.toString()}`;
}

/** A campaign's link on each of its platforms, or one without a source: [{platform, url}]. */
export function campaignLinks(campaign) {
  const c = campaign || {};
  const mine = [...new Set((Array.isArray(c.platforms) ? c.platforms : []).filter((p) => PLATFORMS.includes(p)))];
  return mine.length ? mine.map((p) => ({ platform: p, url: campaignLink(c.utm_campaign, p) }))
    : [{ platform: null, url: campaignLink(c.utm_campaign) }];
}

/**
 * What the generator's check report says, whatever its shape:
 * {state: 'passed'|'failed'|'unknown', passed: [text], failed: [text]}.
 * Understands {passed: [..], failed: [..]} (or ok / fails), {ok: true|false},
 * and {checks: [{name|label|text, ok|passed}]}.
 */
export function checkSummary(report) {
  const out = { state: 'unknown', passed: [], failed: [] };
  if (!report || typeof report !== 'object' || Array.isArray(report)) return out;
  const words = (v) => (Array.isArray(v) ? v.map((x) => (typeof x === 'string' ? x
    : x && typeof x === 'object' ? String(x.name || x.label || x.text || x.check || JSON.stringify(x)) : String(x)))
    : []);
  out.passed = words(Array.isArray(report.passed) ? report.passed : report.ok);
  out.failed = words(Array.isArray(report.failed) ? report.failed : report.fails);
  if (Array.isArray(report.checks)) {
    for (const c of report.checks) {
      if (!c || typeof c !== 'object') continue;
      const name = String(c.name || c.label || c.text || c.check || '');
      const good = c.ok === true || c.passed === true || c.pass === true;
      (good ? out.passed : out.failed).push(name);
    }
  }
  const flag = typeof report.passed === 'boolean' ? report.passed : typeof report.ok === 'boolean' ? report.ok : null;
  if (out.failed.length || flag === false) out.state = 'failed';
  else if (out.passed.length || flag === true) out.state = 'passed';
  return out;
}

// The generator's concept (marketing/src/story.mjs buildConcept, stored by
// marketing/worker/generate.mjs): hook {id, source, facts: [id], lines: [{text, accent}]},
// lines [{slot, fact, text, accent}] and facts_used [id]. A plain hook text,
// a list of lines and a facts list of ids are read too.
const isObject = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
const textOf = (v) => (typeof v === 'string' ? v : isObject(v) && typeof v.text === 'string' ? v.text : '');
const factId = (f) => (typeof f === 'string' ? f : isObject(f) && typeof f.id === 'string' ? f.id : '');

function hookParts(hook) {
  if (Array.isArray(hook)) return hook;
  if (isObject(hook) && Array.isArray(hook.lines)) return hook.lines;
  return [hook];
}

/** The concept's lines as text: its hook (opening) first, then each line. */
export function conceptLines(concept) {
  const c = isObject(concept) ? concept : {};
  const hook = hookParts(c.hook).map(textOf).filter(Boolean).join(' ').trim();
  const lines = (Array.isArray(c.lines) ? c.lines : []).map(textOf).filter(Boolean);
  return { hook, lines };
}

/** Each fact the concept's words come from, with those words, in order: [{id, words: [text]}]. */
function factUses(c) {
  const uses = new Map();
  const add = (id, text) => {
    if (!id) return;
    if (!uses.has(id)) uses.set(id, []);
    if (text && !uses.get(id).includes(text)) uses.get(id).push(text);
  };
  if (isObject(c.hook) && Array.isArray(c.hook.facts)) {
    const hook = conceptLines({ hook: c.hook }).hook;
    for (const f of c.hook.facts) add(factId(f), hook);
  }
  for (const l of Array.isArray(c.lines) ? c.lines : []) if (isObject(l)) add(factId(l.fact), textOf(l));
  return uses;
}

/**
 * The fact ids an ad's concept says it used: its facts_used and the facts of
 * its hook and lines (so none is left out of the review), else its facts list.
 * Each once, in order.
 */
export function conceptFacts(concept) {
  const c = isObject(concept) ? concept : {};
  let ids = [...(Array.isArray(c.facts_used) ? c.facts_used.map(factId) : []), ...factUses(c).keys()].filter(Boolean);
  if (!ids.length && Array.isArray(c.facts)) ids = c.facts.map(factId).filter(Boolean);
  return [...new Set(ids)];
}

/** The facts an ad used, each with the ad's words that come from it: [{id, words: [text]}]. */
export function conceptFactWords(concept) {
  const c = isObject(concept) ? concept : {};
  const uses = factUses(c);
  return conceptFacts(c).map((id) => ({ id, words: uses.get(id) || [] }));
}

/** The calendar day in Prague of an instant: '2026-12-12'. */
export function pragueDay(iso) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Prague', year: 'numeric', month: '2-digit',
                                             day: '2-digit' }).format(d);
}

/** The time of day in Prague of an instant: '18:30' ('' for no instant). */
export function pragueTime(iso, lang = 'en') {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return new Intl.DateTimeFormat(lang === 'cs' ? 'cs-CZ' : 'en-GB', { timeZone: 'Europe/Prague', hour: '2-digit',
                                                                      minute: '2-digit' }).format(d);
}

/** True for a scheduled ad whose time has come and that hasn't gone out yet. */
export function isOverdue(ad, now = new Date()) {
  if (!ad || ad.status !== 'scheduled') return false;
  const at = new Date(ad.scheduled_for);
  return !Number.isNaN(at.getTime()) && at.getTime() <= now.getTime();
}

const addDays = (day, n) => {
  const d = new Date(`${day}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};

/**
 * The calendar: scheduled ads of the next `span` days (by scheduled_for) and
 * published ads of the last `span` days (by published_at), grouped by Prague day.
 * -> {next: [{day, ads}], last: [{day, ads}]}; next earliest first, last latest first.
 */
export function calendarDays(ads, now = new Date(), span = 30) {
  const today = pragueDay(now);
  const until = addDays(today, span);
  const since = addDays(today, -span);
  const group = (items, at, order) => {
    const days = new Map();
    for (const a of items) {
      const day = pragueDay(a[at]);
      if (!days.has(day)) days.set(day, []);
      days.get(day).push(a);
    }
    const out = [...days].map(([day, list]) => ({
      day, ads: list.sort((x, y) => (new Date(x[at]) - new Date(y[at])) * order) }));
    return out.sort((x, y) => (x.day < y.day ? -1 : x.day > y.day ? 1 : 0) * order);
  };
  const next = list(ads).filter((a) => a && a.status === 'scheduled' && a.scheduled_for
    && pragueDay(a.scheduled_for) <= until && pragueDay(a.scheduled_for) >= since);
  const last = list(ads).filter((a) => a && a.status === 'published' && a.published_at
    && pragueDay(a.published_at) >= since && pragueDay(a.published_at) <= today);
  return { next: group(next, 'scheduled_for', 1), last: group(last, 'published_at', -1) };
}

/** A share 0..100 of `value` against `max`, for a bar; 0 when there is nothing to compare. */
export function barShare(value, max) {
  const v = Number(value) || 0;
  const m = Number(max) || 0;
  if (v <= 0 || m <= 0) return 0;
  return Math.max(1, Math.min(100, Math.round((v / m) * 100)));
}

/** True for an organic post's link name (organic-YYYY-MM: an ad without a campaign, by the month it was made). */
export function isOrganic(utm) {
  return typeof utm === 'string' && ORGANIC.test(utm);
}

/** 'December 2026' / 'prosinec 2026' for '2026-12' ('' for anything else). */
export function monthLabel(month, lang = 'en') {
  if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(String(month || ''))) return '';
  return new Intl.DateTimeFormat(lang === 'cs' ? 'cs-CZ' : 'en-GB', { month: 'long', year: 'numeric', timeZone: 'UTC' })
    .format(new Date(`${month}-01T12:00:00Z`));
}

/**
 * Sign-ups per campaign and source, from the per-day rows:
 * [{utm_campaign, campaign_name, utm_source, organic, month, worker, employer, unknown, total}], most first.
 * An organic post's rows (organic true from the server, or an organic-YYYY-MM
 * name) are their month's (month 'YYYY-MM') and never carry a campaign's name.
 */
export function signupsBySource(rows) {
  const map = new Map();
  for (const r of list(rows)) {
    const key = `${r.utm_campaign}\u0000${r.utm_source}`;
    if (!map.has(key)) {
      const organic = r.organic === true || isOrganic(r.utm_campaign);
      map.set(key, { utm_campaign: r.utm_campaign, campaign_name: organic ? null : r.campaign_name || null,
                     utm_source: r.utm_source, organic, month: organic ? String(r.utm_campaign).slice(8) : null,
                     worker: 0, employer: 0, unknown: 0, total: 0 });
    }
    const m = map.get(key);
    const n = Number(r.count) || 0;
    const role = ['worker', 'employer'].includes(r.role) ? r.role : 'unknown';
    m[role] += n;
    m.total += n;
  }
  return [...map.values()].sort((a, b) => b.total - a.total
    || String(a.utm_campaign).localeCompare(String(b.utm_campaign))
    || String(a.utm_source).localeCompare(String(b.utm_source)));
}

/** Sign-ups per day: [{day, total}], the latest first. */
export function signupsByDay(rows) {
  const map = new Map();
  for (const r of list(rows)) map.set(r.day, (map.get(r.day) || 0) + (Number(r.count) || 0));
  return [...map].map(([day, total]) => ({ day, total })).sort((a, b) => (a.day < b.day ? 1 : -1));
}

/**
 * The date and time an admin typed (their own clock) as a Date, or null:
 * localDateTime('2026-12-24', '18:30').
 */
export function localDateTime(date, time) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(date || '')) || !/^\d{2}:\d{2}$/.test(String(time || ''))) return null;
  const d = new Date(`${date}T${time}:00`);
  return Number.isNaN(d.getTime()) ? null : d;
}

/** The settings form's values checked as the server checks them: {ok, changes, errors: {field: key}}. */
export function checkSettings(v) {
  const errors = {};
  const whole = (x, [lo, hi]) => Number.isInteger(x) && x >= lo && x <= hi;
  const concepts = Number(v.concepts_per_day);
  const variants = Number(v.variants_per_concept);
  const budget = Number(v.ai_monthly_budget_usd);
  if (String(v.concepts_per_day).trim() === '' || !whole(concepts, LIMITS.concepts)) errors.concepts_per_day = 'mkt.err.concepts';
  if (String(v.variants_per_concept).trim() === '' || !whole(variants, LIMITS.variants)) errors.variants_per_concept = 'mkt.err.variants';
  if (!Array.isArray(v.formats) || !v.formats.length) errors.formats = 'mkt.err.formats';
  if (!Array.isArray(v.languages) || !v.languages.length) errors.languages = 'mkt.err.languages';
  if (String(v.ai_monthly_budget_usd).trim() === '' || !Number.isFinite(budget) || budget < 0 || budget > 50
      || Math.round(budget * 100) !== budget * 100) errors.ai_monthly_budget_usd = 'mkt.err.aiBudget';
  const ok = Object.keys(errors).length === 0;
  return {
    ok,
    errors,
    changes: ok ? {
      concepts_per_day: concepts, variants_per_concept: variants,
      formats: FORMATS.filter((f) => v.formats.includes(f)), languages: LANGS.filter((l) => v.languages.includes(l)),
      ai_enabled: !!v.ai_enabled, ai_monthly_budget_usd: budget,
    } : null,
  };
}

/**
 * The campaign form's values checked as the server checks them: {ok, fields, errors: {field: key}}.
 * current_utm: the saved campaign's link name, which it keeps even if it starts with organic-.
 */
export function checkCampaign(v) {
  const errors = {};
  const name = String(v.name ?? '').replace(/\s+/g, ' ').trim();
  if (!name || name.length > LIMITS.name) errors.name = 'mkt.err.campaignName';
  if (!OBJECTIVES.includes(v.objective)) errors.objective = 'mkt.err.campaignObjective';
  if (!AUDIENCES.includes(v.audience)) errors.audience = 'mkt.err.campaignAudience';
  if (!Array.isArray(v.languages) || !v.languages.length) errors.languages = 'mkt.err.languages';
  if (!CAMPAIGN_STATUSES.includes(v.status)) errors.status = 'mkt.err.campaignStatus';
  const utm = String(v.utm_campaign ?? '').trim();
  if (!UTM_NAME.test(utm)) errors.utm_campaign = 'mkt.err.campaignUtm';
  else if (utm.startsWith('organic-') && !(v.id && utm === v.current_utm)) errors.utm_campaign = 'mkt.err.campaignUtmOrganic';
  const date = (x) => (x ? (/^\d{4}-\d{2}-\d{2}$/.test(x) ? x : false) : null);
  const starts = date(v.starts_on);
  const ends = date(v.ends_on);
  if (starts === false || ends === false || (starts && ends && ends < starts)) errors.ends_on = 'mkt.err.campaignDates';
  const notes = String(v.notes ?? '').trim();
  if (notes.length > LIMITS.notes) errors.notes = 'mkt.err.campaignNotes';
  const ok = Object.keys(errors).length === 0;
  return {
    ok,
    errors,
    fields: ok ? {
      ...(v.id ? { id: v.id } : {}),
      name, objective: v.objective, audience: v.audience,
      languages: LANGS.filter((l) => v.languages.includes(l)),
      platforms: PLATFORMS.filter((p) => (v.platforms || []).includes(p)),
      status: v.status, utm_campaign: utm, starts_on: starts || null, ends_on: ends || null, notes: notes || null,
    } : null,
  };
}
