// TikTok, through the TikTok Content Posting API (official): a direct post
// with FILE_UPLOAD in chunks, then the publish status until TikTok has it.
// Statistics come from the Display API's video query. TikTok names the public
// video id only once the post is public; until then the post is recorded
// under its publish id, and the metrics look the public id up first.
//
// Secrets: TIKTOK_CLIENT_KEY, TIKTOK_CLIENT_SECRET and TIKTOK_REFRESH_TOKEN of
// an app with the video.publish, video.list and user.info.basic scopes,
// authorised once by the account's owner (the refresh token lasts a year).
// TIKTOK_PRIVACY (optional): PUBLIC_TO_EVERYONE (default) or SELF_ONLY.
// Until TikTok has audited and approved the app, it only lets the app post
// privately (SELF_ONLY); the publisher then fails with that reason rather
// than posting something nobody sees.
import { call, codedError, form, wait } from './http.mjs';

export const name = 'tiktok';
export const SECRETS = ['TIKTOK_CLIENT_KEY', 'TIKTOK_CLIENT_SECRET', 'TIKTOK_REFRESH_TOKEN'];
export const configured = (env = process.env) => SECRETS.every((k) => env[k]);
const API = 'https://open.tiktokapis.com/v2';
const MB = 1024 * 1024;

export async function accessToken(env, fetchImpl, log = () => {}) {
  const { body } = await call(fetchImpl, `${API}/oauth/token/`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: form({ client_key: env.TIKTOK_CLIENT_KEY, client_secret: env.TIKTOK_CLIENT_SECRET, grant_type: 'refresh_token', refresh_token: env.TIKTOK_REFRESH_TOKEN }),
  }, 'TikTok sign-in', env);
  if (!body.access_token) throw new Error(`TikTok sign-in failed: ${body.error_description || body.error || 'no access token'}`);
  if (body.refresh_token && body.refresh_token !== env.TIKTOK_REFRESH_TOKEN) log('TikTok issued a new refresh token: renew the TIKTOK_REFRESH_TOKEN secret before the old one expires');
  return body.access_token;
}

const json = (token) => ({ Authorization: `Bearer ${token}`, 'Content-Type': 'application/json; charset=UTF-8' });

/** TikTok's answer, or an error with its error code and message. */
async function api(fetchImpl, url, token, payload, step, env) {
  const { body } = await call(fetchImpl, url, { method: 'POST', headers: json(token), body: JSON.stringify(payload) }, step, env);
  if (body.error && body.error.code && body.error.code !== 'ok') throw new Error(`${step}: ${body.error.code} ${body.error.message || ''}`.trim());
  return body.data || {};
}

/** How the file is cut: chunks of 10 MB (TikTok takes 5 to 64 MB; the last one carries the rest), or one chunk under 5 MB. */
export function chunking(size) {
  if (size < 5 * MB) return { chunk_size: size, total_chunk_count: 1 };
  const chunk = 10 * MB;
  const count = Math.max(1, Math.floor(size / chunk));
  return { chunk_size: chunk, total_chunk_count: count };
}

export async function publish({ ad, media, text, env = process.env, fetchImpl = fetch, sleep = wait, log = () => {} }) {
  if (!configured(env)) return { skipped: 'not_connected' };
  if (media.kind !== 'video') throw codedError('video_only', 'TikTok posts from here are videos only; schedule posters on Instagram or Facebook');
  const token = await accessToken(env, fetchImpl, log);
  const creator = await api(fetchImpl, `${API}/post/publish/creator_info/query/`, token, {}, 'TikTok creator info', env);
  const privacy = env.TIKTOK_PRIVACY || 'PUBLIC_TO_EVERYONE';
  const options = creator.privacy_level_options || [];
  if (!options.includes(privacy)) {
    throw codedError('tiktok_unaudited', `TikTok does not let this app post as ${privacy} yet (allowed: ${options.join(', ') || 'none'}); TikTok must approve the app for public posts`,
      { privacy: String(privacy).slice(0, 40), allowed: options.map((o) => String(o).slice(0, 40)).slice(0, 5) });
  }
  if (creator.max_video_post_duration_sec && ad.duration_sec && ad.duration_sec > creator.max_video_post_duration_sec) {
    throw codedError('too_long', `the video is longer than this account may post (${creator.max_video_post_duration_sec} s)`,
      { max_sec: Number(creator.max_video_post_duration_sec) || null });
  }
  const bytes = await media.bytes();
  const { chunk_size, total_chunk_count } = chunking(bytes.length);
  const init = await api(fetchImpl, `${API}/post/publish/video/init/`, token, {
    post_info: { title: String(text.caption).slice(0, 2200), privacy_level: privacy, disable_duet: false, disable_comment: false, disable_stitch: false,
      video_cover_timestamp_ms: 1000, brand_organic_toggle: true, brand_content_toggle: false },
    source_info: { source: 'FILE_UPLOAD', video_size: bytes.length, chunk_size, total_chunk_count },
  }, 'TikTok post start', env);
  if (!init.publish_id || !init.upload_url) throw new Error('TikTok gave no upload address');
  for (let i = 0; i < total_chunk_count; i++) {
    const from = i * chunk_size;
    const to = i === total_chunk_count - 1 ? bytes.length - 1 : from + chunk_size - 1;
    const part = bytes.subarray(from, to + 1);
    await call(fetchImpl, init.upload_url, {
      method: 'PUT',
      headers: { 'Content-Type': 'video/mp4', 'Content-Length': String(part.length), 'Content-Range': `bytes ${from}-${to}/${bytes.length}` },
      body: part,
    }, `TikTok upload ${i + 1}/${total_chunk_count}`, env);
  }
  for (let i = 0; ; i++) {
    const st = await api(fetchImpl, `${API}/post/publish/status/fetch/`, token, { publish_id: init.publish_id }, 'TikTok post status', env);
    if (st.status === 'PUBLISH_COMPLETE') {
      const id = publicId(st);
      const user = creator.creator_username;
      return { post_id: id ? String(id) : init.publish_id, post_url: id && user ? `https://www.tiktok.com/@${user}/video/${id}` : null };
    }
    if (st.status === 'FAILED') throw new Error(`TikTok could not post the video: ${st.fail_reason || 'no reason given'}`);
    if (i >= 60) throw new Error('TikTok was still processing the video after 5 minutes');
    await sleep(5000);
  }
}

/** The public video id in a publish status (TikTok's field is spelled "publicaly"). */
const publicId = (st) => (st.publicaly_available_post_id || st.publicly_available_post_id || [])[0];

export async function metrics({ ad, env = process.env, fetchImpl = fetch }) {
  if (!configured(env)) return { skipped: 'not_connected' };
  const token = await accessToken(env, fetchImpl);
  let videoId = String(ad.post_id);
  // A public video id is a number; anything else is the publish id the post was recorded under.
  if (!/^\d+$/.test(videoId)) {
    const st = await api(fetchImpl, `${API}/post/publish/status/fetch/`, token, { publish_id: videoId }, 'TikTok post status', env);
    const id = publicId(st);
    if (!id) return { skipped: 'no_public_id' };
    videoId = String(id);
  }
  const data = await api(fetchImpl, `${API}/video/query/?fields=id,view_count,like_count,comment_count,share_count`, token,
    { filters: { video_ids: [videoId] } }, 'TikTok video stats', env);
  const v = (data.videos || [])[0];
  if (!v) throw new Error('TikTok has no statistics for this video (private, or removed?)');
  return { views: v.view_count ?? null, likes: v.like_count ?? null, comments: v.comment_count ?? null, shares: v.share_count ?? null };
}

export async function verify({ env = process.env, fetchImpl = fetch } = {}) {
  if (!configured(env)) return { skipped: 'not_connected' };
  const token = await accessToken(env, fetchImpl);
  const { body } = await call(fetchImpl, `${API}/user/info/?fields=open_id,username,display_name`, { headers: { Authorization: `Bearer ${token}` } }, 'TikTok account', env);
  const u = body.data && body.data.user;
  if (body.error && body.error.code && body.error.code !== 'ok') throw new Error(`TikTok account: ${body.error.code}`);
  return { ok: true, handle: u && u.username ? `@${u.username}` : (u && u.display_name) || null };
}
