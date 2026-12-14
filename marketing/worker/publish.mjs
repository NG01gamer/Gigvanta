// The publisher: posts the advertisements a person approved and scheduled,
// once their time has come, through each platform's official API.
//
//   node worker/publish.mjs            (SUPABASE_URL, SUPABASE_SERVICE_KEY and the platform secrets in the environment)
//
// It refuses to do anything while the emergency stop is on (checked before
// every post), and it only ever takes ads with status 'scheduled' whose time
// has come and that a person reviewed (reviewed_by set): an ad that was never
// approved can't be scheduled in the first place (marketing_schedule), and is
// left alone here too. A platform without its secrets is skipped (the ad stays
// scheduled, with a note), never reported as posted. A failed post is marked
// failed with the platform's reason, never with a secret.
//
// Every refusal, skip and failure it logs carries a stable code
// (details.code, one of PUBLISH_CODES, with plain fields such as platform) for
// the Marketing page to put into words; details.reason and details.error keep
// the English text for older readers. A note or error it stores on the ad
// starts with the code ("not_connected: ...") where there is one; a
// platform's own error message is stored as it is (redacted).
import { fileURLToPath } from 'node:url';
import { linkFor } from '../src/concepts.mjs';
import { TEMPLATES } from '../src/templates/specs.mjs';
import { CONNECTORS } from './platforms/index.mjs';
import { logEvent, readSettings, redact, restFromEnv } from './rest.mjs';

export const PER_RUN = 10;

/**
 * The codes of the publisher's log (details.code) and notes:
 *   not_scheduled     refused: the ad isn't one a person approved and scheduled
 *   unknown_platform  refused: no connector for details.platform
 *   not_connected     skipped: the platform has no secrets; the ad stays scheduled (the connector's skip reason)
 *   video_only        failed: the platform takes videos only (TikTok, YouTube)
 *   too_long          failed: the video is longer than the account may post (details.max_sec)
 *   tiktok_unaudited  failed: TikTok hasn't approved the app for this privacy (details.privacy, details.allowed)
 *   no_post_id        failed: the platform answered without a post id
 *   platform_error    failed: any other error; details.error is the platform's message
 */
export const PUBLISH_CODES = ['not_scheduled', 'unknown_platform', 'not_connected', 'video_only', 'too_long', 'tiktok_unaudited',
  'no_post_id', 'platform_error'];
// The codes a connector's error may carry (platforms/http.mjs codedError); any other error is platform_error.
const CONNECTOR_CODES = ['video_only', 'too_long', 'tiktok_unaudited'];
// Failures about the ad, not the account: the account keeps its state.
const AD_ONLY = ['video_only', 'too_long'];

/** A connector's fields as short plain values only (strings, numbers, lists of strings), for the log. */
function plainFields(fields) {
  const out = {};
  for (const [k, v] of Object.entries(fields && typeof fields === 'object' ? fields : {})) {
    if (!/^[a-z_]{1,20}$/.test(k)) continue;
    if (typeof v === 'number' && Number.isFinite(v)) out[k] = v;
    else if (typeof v === 'string') out[k] = v.slice(0, 40);
    else if (Array.isArray(v)) out[k] = v.filter((x) => typeof x === 'string').slice(0, 5).map((x) => x.slice(0, 40));
  }
  return out;
}

/** The words a platform gets: the concept's caption for it, or the ad's own with that platform's link. */
export function textFor(ad, platform) {
  const c = ad.concept && ad.concept.captions && ad.concept.captions[platform];
  if (c) return { caption: c.caption, hashtags: c.hashtags || [], link: c.link, title: c.title || String(ad.caption || '').split('\n')[0].slice(0, 100) };
  const link = ad.link ? linkFor(ad.link, platform) : 'https://gigvanta.eu/';
  return { caption: ad.caption, hashtags: ad.hashtags || [], link, title: String(ad.caption || '').split('\n')[0].slice(0, 100) };
}

/** The ad's file as the connectors want it: its kind, its bytes (read once), or a short-lived link. */
export function mediaFor(rest, ad) {
  // A poster goes out as its JPEG copy (Instagram takes JPEG only).
  const key = ad.video_path || String(ad.poster_path || '').replace(/\.png$/, '.jpg');
  let bytes = null;
  return {
    kind: ad.video_path ? 'video' : 'image',
    key,
    bytes: async () => (bytes ||= await rest.download(key)),
    signedUrl: () => rest.signedUrl(key, 3600),
  };
}

async function setAccount(rest, platform, patch, log) {
  try {
    await rest.update('marketing_accounts', { platform: `eq.${platform}` }, { ...patch, last_checked_at: new Date().toISOString() });
  } catch (e) { log(`(could not update the ${platform} account: ${redact(e.message)})`); }
}

/**
 * publishDue({rest, env, connectors, now, log}) -> {published, failed, skipped, refused, stopped}
 */
export async function publishDue({ rest, env = process.env, connectors = CONNECTORS, now = () => new Date(), log = console.log, fetchImpl = fetch, sleep } = {}) {
  const result = { published: 0, failed: 0, skipped: 0, refused: 0, stopped: false };
  const settings = await readSettings(rest);
  if (settings.emergency_stop) {
    log('emergency stop is on: nothing is published');
    result.stopped = true;
    return result;
  }
  const due = await rest.select('marketing_ads', {
    select: '*', status: 'eq.scheduled', scheduled_for: `lte.${now().toISOString()}`, order: 'scheduled_for.asc', limit: PER_RUN });
  for (const ad of due || []) {
    // The stop button may be pressed while we work: look again before every post.
    if ((await readSettings(rest)).emergency_stop) {
      log('emergency stop switched on: stopping');
      result.stopped = true;
      break;
    }
    if (ad.status !== 'scheduled' || !ad.reviewed_by || !ad.reviewed_at || !ad.scheduled_for || new Date(ad.scheduled_for) > now()) {
      result.refused++;
      await logEvent(rest, { source: 'publisher', kind: 'publish_refused', ad_id: ad.id,
        details: { code: 'not_scheduled', reason: 'not approved and scheduled by a person' } }, log);
      continue;
    }
    // Read it again just before posting: the admin may have withdrawn or moved it meanwhile.
    const [fresh] = (await rest.select('marketing_ads', { select: 'status,platform,scheduled_for,reviewed_by', id: `eq.${ad.id}` })) || [];
    if (!fresh || fresh.status !== 'scheduled' || fresh.platform !== ad.platform || !fresh.reviewed_by || new Date(fresh.scheduled_for) > now()) {
      log(`${ad.id} changed before posting; left as it is`);
      continue;
    }
    const platform = ad.platform;
    const connector = connectors[platform];
    if (!connector) {
      result.refused++;
      await logEvent(rest, { source: 'publisher', kind: 'publish_refused', ad_id: ad.id,
        details: { code: 'unknown_platform', platform: String(platform ?? '').slice(0, 40), reason: `unknown platform ${platform}` } }, log);
      continue;
    }
    let out;
    try {
      const spec = TEMPLATES[ad.template];
      const withLength = { ...ad, duration_sec: spec && spec.durationInFrames ? spec.durationInFrames / 30 : null };
      out = await connector.publish({ ad: withLength, media: mediaFor(rest, ad), text: textFor(ad, platform), env, fetchImpl, log, ...(sleep ? { sleep } : {}) });
    } catch (e) {
      const error = redact(e.message, env);
      const code = CONNECTOR_CODES.includes(e.code) ? e.code : 'platform_error';
      const stored = code === 'platform_error' ? error : `${code}: ${error}`.slice(0, 2000);
      result.failed++;
      await rest.update('marketing_ads', { id: `eq.${ad.id}`, status: 'eq.scheduled' }, { status: 'failed', error: stored });
      if (!AD_ONLY.includes(code)) await setAccount(rest, platform, { status: 'error', last_error: stored }, log);
      await logEvent(rest, { source: 'publisher', kind: 'publish_failed', ad_id: ad.id,
        details: { ...plainFields(e.fields), code, platform, error } }, log);
      continue;
    }
    if (out && out.skipped) {
      result.skipped++;
      const note = `not_connected: add the ${platform} secrets to post this ad; it stays scheduled`;
      if (ad.error !== note) {
        await rest.update('marketing_ads', { id: `eq.${ad.id}`, status: 'eq.scheduled' }, { error: note });
        await logEvent(rest, { source: 'publisher', kind: 'publish_skipped', ad_id: ad.id,
          details: { code: 'not_connected', platform, reason: String(out.skipped).slice(0, 40) } }, log);
      }
      await setAccount(rest, platform, { status: 'not_connected', last_error: null }, log);
      continue;
    }
    if (!out || !out.post_id) {
      result.failed++;
      const error = `${platform} returned no post id`;
      await rest.update('marketing_ads', { id: `eq.${ad.id}`, status: 'eq.scheduled' }, { status: 'failed', error: `no_post_id: ${error}` });
      await logEvent(rest, { source: 'publisher', kind: 'publish_failed', ad_id: ad.id, details: { code: 'no_post_id', platform, error } }, log);
      continue;
    }
    result.published++;
    await rest.update('marketing_ads', { id: `eq.${ad.id}`, status: 'eq.scheduled' },
      { status: 'published', published_at: now().toISOString(), post_id: String(out.post_id), post_url: out.post_url || null, error: null });
    await setAccount(rest, platform, { status: 'connected', last_error: null }, log);
    await logEvent(rest, { source: 'publisher', kind: 'published', ad_id: ad.id, details: { platform, post_id: String(out.post_id), post_url: out.post_url || null } }, log);
  }
  return result;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const rest = restFromEnv();
  if (!rest) {
    console.log('SUPABASE_URL and SUPABASE_SERVICE_KEY are not set: nothing to publish.');
    process.exit(0);
  }
  publishDue({ rest }).then((r) => {
    console.log(`published ${r.published}, failed ${r.failed}, skipped (not connected) ${r.skipped}, refused ${r.refused}${r.stopped ? ', stopped by the emergency stop' : ''}`);
  }, (e) => { console.error(redact(e.message)); process.exit(1); });
}
