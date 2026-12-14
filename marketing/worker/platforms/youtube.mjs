// YouTube, through the YouTube Data API v3 (official). Uploads a video
// (Shorts when vertical) with a resumable upload, reads its statistics, and
// checks the channel.
//
// Secrets (GitHub Actions): YOUTUBE_CLIENT_ID, YOUTUBE_CLIENT_SECRET and
// YOUTUBE_REFRESH_TOKEN of an OAuth client with the youtube.upload and
// youtube.readonly scopes, authorised once by the channel's owner.
// YOUTUBE_PRIVACY (optional): public (default), unlisted or private.
// Note: Google keeps uploads from an unverified API project private until the
// project passes YouTube's audit.
import { call, codedError, form } from './http.mjs';

export const name = 'youtube';
export const SECRETS = ['YOUTUBE_CLIENT_ID', 'YOUTUBE_CLIENT_SECRET', 'YOUTUBE_REFRESH_TOKEN'];
export const configured = (env = process.env) => SECRETS.every((k) => env[k]);
const API = 'https://www.googleapis.com/youtube/v3';

export async function accessToken(env, fetchImpl) {
  const { body } = await call(fetchImpl, 'https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: form({ client_id: env.YOUTUBE_CLIENT_ID, client_secret: env.YOUTUBE_CLIENT_SECRET, refresh_token: env.YOUTUBE_REFRESH_TOKEN, grant_type: 'refresh_token' }),
  }, 'YouTube sign-in', env);
  if (!body.access_token) throw new Error('YouTube sign-in gave no access token');
  return body.access_token;
}

/**
 * publish({ad, media, text, env, fetchImpl}) -> {post_id, post_url} | {skipped: 'not_connected'}
 * media: {kind: 'video'|'image', size, bytes: () => Buffer}; text: {title, caption, hashtags}.
 */
export async function publish({ ad, media, text, env = process.env, fetchImpl = fetch }) {
  if (!configured(env)) return { skipped: 'not_connected' };
  if (media.kind !== 'video') throw codedError('video_only', 'YouTube takes videos only; schedule posters on Instagram or Facebook');
  const token = await accessToken(env, fetchImpl);
  const lang = ad.lang === 'cs' ? 'cs' : 'en';
  const meta = {
    snippet: { title: text.title, description: text.caption, tags: (text.hashtags || []).map((h) => h.replace(/^#/, '')), categoryId: '22',
      defaultLanguage: lang, defaultAudioLanguage: lang },
    status: { privacyStatus: env.YOUTUBE_PRIVACY || 'public', selfDeclaredMadeForKids: false, embeddable: true },
  };
  const bytes = await media.bytes();
  const start = await call(fetchImpl, `https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json; charset=UTF-8',
      'X-Upload-Content-Type': 'video/mp4', 'X-Upload-Content-Length': String(bytes.length) },
    body: JSON.stringify(meta),
  }, 'YouTube upload start', env);
  const location = start.headers.get('location');
  if (!location) throw new Error('YouTube gave no upload address');
  const done = await call(fetchImpl, location, {
    method: 'PUT',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'video/mp4', 'Content-Length': String(bytes.length) },
    body: bytes,
  }, 'YouTube upload', env);
  const id = done.body.id;
  if (!id) throw new Error('YouTube accepted the upload but gave no video id');
  return { post_id: id, post_url: ad.format === 'vertical' ? `https://www.youtube.com/shorts/${id}` : `https://www.youtube.com/watch?v=${id}` };
}

/** metrics({ad}) -> {views, likes, comments, shares: null} (the Data API has no share count). */
export async function metrics({ ad, env = process.env, fetchImpl = fetch }) {
  if (!configured(env)) return { skipped: 'not_connected' };
  const token = await accessToken(env, fetchImpl);
  const { body } = await call(fetchImpl, `${API}/videos?part=statistics&id=${encodeURIComponent(ad.post_id)}`, {
    headers: { Authorization: `Bearer ${token}` } }, 'YouTube statistics', env);
  const s = body.items && body.items[0] && body.items[0].statistics;
  if (!s) throw new Error('YouTube has no statistics for this video (removed?)');
  const n = (v) => (v === undefined ? null : Number(v));
  return { views: n(s.viewCount), likes: n(s.likeCount), comments: n(s.commentCount), shares: null };
}

/** verify() -> {ok: true, handle} for the channel the token belongs to. */
export async function verify({ env = process.env, fetchImpl = fetch } = {}) {
  if (!configured(env)) return { skipped: 'not_connected' };
  const token = await accessToken(env, fetchImpl);
  const { body } = await call(fetchImpl, `${API}/channels?part=snippet&mine=true`, { headers: { Authorization: `Bearer ${token}` } }, 'YouTube channel', env);
  const ch = body.items && body.items[0];
  if (!ch) throw new Error('this YouTube account has no channel');
  return { ok: true, handle: ch.snippet.customUrl || ch.snippet.title };
}
