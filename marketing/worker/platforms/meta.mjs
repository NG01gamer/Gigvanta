// Instagram and Facebook, through Meta's Graph API (official).
//
// Instagram Reels: a media container made from a short-lived signed link to
// the video in our private bucket (Instagram fetches it), polled until it is
// FINISHED, then published. Posters go up as image posts the same way.
// Facebook Page Reels: the video_reels endpoint (start, upload the bytes,
// finish with video_state PUBLISHED). Posters go up as Page photos.
//
// Secrets: META_ACCESS_TOKEN (a long-lived Page access token with
// instagram_basic, instagram_content_publish, instagram_manage_insights,
// pages_manage_posts, pages_read_engagement and read_insights),
// INSTAGRAM_USER_ID (the Instagram professional account's id) for Instagram,
// FACEBOOK_PAGE_ID for Facebook. META_GRAPH_VERSION (optional, default v23.0).
import { call, form, wait } from './http.mjs';

const graphBase = (env) => `https://graph.facebook.com/${env.META_GRAPH_VERSION || 'v23.0'}`;

async function graph(env, fetchImpl, method, path, params, step) {
  const token = env.META_ACCESS_TOKEN;
  if (method === 'GET') {
    const q = form({ ...params, access_token: token });
    return (await call(fetchImpl, `${graphBase(env)}/${path}?${q}`, { method: 'GET' }, step, env)).body;
  }
  return (await call(fetchImpl, `${graphBase(env)}/${path}`, { method, headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: form({ ...params, access_token: token }) }, step, env)).body;
}

const metric = (data, name) => {
  const m = (data || []).find((x) => x.name === name);
  const v = m && (m.values ? m.values[0] && m.values[0].value : m.total_value && m.total_value.value);
  return v === undefined || v === null ? null : Number(v);
};

export const instagram = {
  name: 'instagram',
  SECRETS: ['META_ACCESS_TOKEN', 'INSTAGRAM_USER_ID'],
  configured(env = process.env) { return this.SECRETS.every((k) => env[k]); },

  async publish({ media, text, env = process.env, fetchImpl = fetch, sleep = wait }) {
    if (!instagram.configured(env)) return { skipped: 'not_connected' };
    const ig = env.INSTAGRAM_USER_ID;
    const url = await media.signedUrl();
    const params = media.kind === 'video'
      ? { media_type: 'REELS', video_url: url, caption: text.caption, share_to_feed: 'true' }
      : { image_url: url, caption: text.caption };
    const created = await graph(env, fetchImpl, 'POST', `${ig}/media`, params, 'Instagram container');
    if (!created.id) throw new Error('Instagram gave no container id');
    // Instagram fetches and processes the file; wait for it (up to about 5 minutes).
    for (let i = 0; ; i++) {
      const st = await graph(env, fetchImpl, 'GET', created.id, { fields: 'status_code,status' }, 'Instagram container status');
      if (st.status_code === 'FINISHED') break;
      if (st.status_code === 'ERROR' || st.status_code === 'EXPIRED') throw new Error(`Instagram could not process the file: ${st.status || st.status_code}`);
      if (i >= 60) throw new Error('Instagram was still processing the file after 5 minutes');
      await sleep(5000);
    }
    const pub = await graph(env, fetchImpl, 'POST', `${ig}/media_publish`, { creation_id: created.id }, 'Instagram publish');
    if (!pub.id) throw new Error('Instagram gave no media id');
    let permalink = null;
    try { permalink = (await graph(env, fetchImpl, 'GET', pub.id, { fields: 'permalink' }, 'Instagram link')).permalink || null; } catch { /* the post is up either way */ }
    return { post_id: pub.id, post_url: permalink };
  },

  async metrics({ ad, env = process.env, fetchImpl = fetch }) {
    if (!instagram.configured(env)) return { skipped: 'not_connected' };
    const body = await graph(env, fetchImpl, 'GET', `${ad.post_id}/insights`, { metric: 'views,likes,comments,shares' }, 'Instagram insights');
    return { views: metric(body.data, 'views'), likes: metric(body.data, 'likes'), comments: metric(body.data, 'comments'), shares: metric(body.data, 'shares') };
  },

  async verify({ env = process.env, fetchImpl = fetch } = {}) {
    if (!instagram.configured(env)) return { skipped: 'not_connected' };
    const body = await graph(env, fetchImpl, 'GET', env.INSTAGRAM_USER_ID, { fields: 'username' }, 'Instagram account');
    return { ok: true, handle: body.username ? `@${body.username}` : null };
  },
};

export const facebook = {
  name: 'facebook',
  SECRETS: ['META_ACCESS_TOKEN', 'FACEBOOK_PAGE_ID'],
  configured(env = process.env) { return this.SECRETS.every((k) => env[k]); },

  async publish({ media, text, env = process.env, fetchImpl = fetch, sleep = wait }) {
    if (!facebook.configured(env)) return { skipped: 'not_connected' };
    const page = env.FACEBOOK_PAGE_ID;
    if (media.kind !== 'video') {
      const photo = await graph(env, fetchImpl, 'POST', `${page}/photos`, { url: await media.signedUrl(), message: text.caption }, 'Facebook photo');
      const id = photo.post_id || photo.id;
      if (!id) throw new Error('Facebook gave no post id');
      return { post_id: id, post_url: `https://www.facebook.com/${id}` };
    }
    const start = await graph(env, fetchImpl, 'POST', `${page}/video_reels`, { upload_phase: 'start' }, 'Facebook reel start');
    if (!start.video_id || !start.upload_url) throw new Error('Facebook gave no upload address');
    const bytes = await media.bytes();
    await call(fetchImpl, start.upload_url, {
      method: 'POST',
      headers: { Authorization: `OAuth ${env.META_ACCESS_TOKEN}`, offset: '0', file_size: String(bytes.length), 'Content-Type': 'application/octet-stream' },
      body: bytes,
    }, 'Facebook reel upload', env);
    await graph(env, fetchImpl, 'POST', `${page}/video_reels`, { upload_phase: 'finish', video_id: start.video_id, video_state: 'PUBLISHED',
      description: text.caption }, 'Facebook reel publish');
    for (let i = 0; ; i++) {
      const st = await graph(env, fetchImpl, 'GET', start.video_id, { fields: 'status' }, 'Facebook reel status');
      const s = st.status || {};
      if (s.video_status === 'ready' || (s.publishing_phase && s.publishing_phase.status === 'complete')) break;
      if (s.video_status === 'error' || (s.processing_phase && s.processing_phase.status === 'error')) {
        throw new Error(`Facebook could not process the reel: ${JSON.stringify(s.processing_phase && s.processing_phase.error || s).slice(0, 200)}`);
      }
      if (i >= 60) break; // published; still processing on Facebook's side
      await sleep(5000);
    }
    return { post_id: start.video_id, post_url: `https://www.facebook.com/reel/${start.video_id}` };
  },

  async metrics({ ad, env = process.env, fetchImpl = fetch }) {
    if (!facebook.configured(env)) return { skipped: 'not_connected' };
    const counts = await graph(env, fetchImpl, 'GET', ad.post_id, { fields: 'likes.summary(true).limit(0),comments.summary(true).limit(0)' }, 'Facebook counts');
    let views = null;
    if (ad.format && !String(ad.format).startsWith('static')) {
      const ins = await graph(env, fetchImpl, 'GET', `${ad.post_id}/video_insights`, { metric: 'fb_reels_total_plays' }, 'Facebook reel insights');
      views = metric(ins.data, 'fb_reels_total_plays');
    }
    const total = (x) => (x && x.summary && x.summary.total_count !== undefined ? Number(x.summary.total_count) : null);
    return { views, likes: total(counts.likes), comments: total(counts.comments), shares: null };
  },

  async verify({ env = process.env, fetchImpl = fetch } = {}) {
    if (!facebook.configured(env)) return { skipped: 'not_connected' };
    const body = await graph(env, fetchImpl, 'GET', env.FACEBOOK_PAGE_ID, { fields: 'name' }, 'Facebook page');
    return { ok: true, handle: body.name || null };
  },
};
