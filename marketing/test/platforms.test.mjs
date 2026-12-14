// The platform connectors against mocked official APIs: request shapes,
// skipping without secrets, and errors that never carry a secret.
import test from 'node:test';
import assert from 'node:assert/strict';
import * as youtube from '../worker/platforms/youtube.mjs';
import * as tiktok from '../worker/platforms/tiktok.mjs';
import { facebook, instagram } from '../worker/platforms/meta.mjs';
import { fakeFetch, formOf } from './helpers.mjs';

const nosleep = async () => {};
const video = (size = 1000) => ({ kind: 'video', bytes: async () => Buffer.alloc(size, 1), signedUrl: async () => 'https://x.supabase.co/storage/v1/object/sign/marketing/ads/2026-12-12/a.mp4?token=t' });
const TEXT = { title: 'A first job from age 15? #Shorts', caption: 'A first job from age 15?\nSmall jobs in Prague and across Czechia.', hashtags: ['#gigvanta', '#firstjob'], link: 'https://gigvanta.eu/?utm_campaign=organic-2026-12&utm_source=youtube' };
const AD = { id: 'ad-1', lang: 'en', format: 'vertical', post_id: 'p1' };
const never = fakeFetch([]);

for (const [name, c] of [['youtube', youtube], ['tiktok', tiktok], ['instagram', instagram], ['facebook', facebook]]) {
  test(`${name}: without its secrets it is skipped, never faked, and calls nothing`, async () => {
    assert.deepEqual(await c.publish({ ad: AD, media: video(), text: TEXT, env: {}, fetchImpl: never }), { skipped: 'not_connected' });
    assert.deepEqual(await c.metrics({ ad: AD, env: {}, fetchImpl: never }), { skipped: 'not_connected' });
    assert.deepEqual(await c.verify({ env: {}, fetchImpl: never }), { skipped: 'not_connected' });
    assert.equal(never.requests.length, 0);
  });
}

const YT = { YOUTUBE_CLIENT_ID: 'yt-client-id', YOUTUBE_CLIENT_SECRET: 'yt-secret-value', YOUTUBE_REFRESH_TOKEN: 'yt-refresh-value' };

test('youtube: refresh-token sign-in, resumable upload with the caption, a Shorts link', async () => {
  const f = fakeFetch([
    ['POST', /oauth2\.googleapis\.com\/token$/, { body: { access_token: 'yt-access-xyz', expires_in: 3599 } }],
    ['POST', /upload\/youtube\/v3\/videos\?uploadType=resumable&part=snippet,status$/, { headers: { location: 'https://www.googleapis.com/upload/youtube/v3/videos?upload_id=U1' } }],
    ['PUT', /upload_id=U1$/, { body: { id: 'VID123', kind: 'youtube#video' } }],
  ]);
  const out = await youtube.publish({ ad: AD, media: video(2048), text: TEXT, env: YT, fetchImpl: f });
  assert.deepEqual(out, { post_id: 'VID123', post_url: 'https://www.youtube.com/shorts/VID123' });
  const [tok, start, put] = f.requests;
  assert.deepEqual(formOf(tok.body), { client_id: 'yt-client-id', client_secret: 'yt-secret-value', refresh_token: 'yt-refresh-value', grant_type: 'refresh_token' });
  assert.equal(start.headers.Authorization, 'Bearer yt-access-xyz');
  assert.equal(start.headers['X-Upload-Content-Length'], '2048');
  assert.equal(start.headers['X-Upload-Content-Type'], 'video/mp4');
  const meta = JSON.parse(start.body);
  assert.equal(meta.snippet.title, TEXT.title);
  assert.equal(meta.snippet.description, TEXT.caption);
  assert.deepEqual(meta.snippet.tags, ['gigvanta', 'firstjob']);
  assert.equal(meta.status.selfDeclaredMadeForKids, false);
  assert.equal(meta.status.privacyStatus, 'public');
  assert.equal(put.body.length, 2048);
  const wide = await youtube.publish({ ad: { ...AD, format: 'landscape' }, media: video(), text: TEXT, env: YT, fetchImpl: f });
  assert.equal(wide.post_url, 'https://www.youtube.com/watch?v=VID123');
});

test('youtube: a refused upload fails with YouTube\'s reason and no secret; posters are refused', async () => {
  const f = fakeFetch([
    ['POST', /oauth2/, { body: { access_token: 'yt-access-xyz' } }],
    ['POST', /uploadType=resumable/, { status: 403, body: { error: { code: 403, message: 'The request cannot be completed because you have exceeded your quota.' } } }],
  ]);
  await assert.rejects(youtube.publish({ ad: AD, media: video(), text: TEXT, env: YT, fetchImpl: f }), (e) => {
    assert.match(e.message, /YouTube upload start -> 403/);
    assert.match(e.message, /quota/);
    for (const v of [...Object.values(YT), 'yt-access-xyz']) assert.ok(!e.message.includes(v));
    return true;
  });
  await assert.rejects(youtube.publish({ ad: AD, media: { ...video(), kind: 'image' }, text: TEXT, env: YT, fetchImpl: f }),
    (e) => /videos only/.test(e.message) && e.code === 'video_only');
});

test('youtube: statistics and the channel', async () => {
  const f = fakeFetch([
    ['POST', /oauth2/, { body: { access_token: 'a' } }],
    ['GET', /videos\?part=statistics&id=p1$/, { body: { items: [{ statistics: { viewCount: '1200', likeCount: '40', commentCount: '3' } }] } }],
    ['GET', /channels\?part=snippet&mine=true$/, { body: { items: [{ snippet: { title: 'Gigvanta', customUrl: '@gigvanta' } }] } }],
  ]);
  assert.deepEqual(await youtube.metrics({ ad: AD, env: YT, fetchImpl: f }), { views: 1200, likes: 40, comments: 3, shares: null });
  assert.deepEqual(await youtube.verify({ env: YT, fetchImpl: f }), { ok: true, handle: '@gigvanta' });
});

const META = { META_ACCESS_TOKEN: 'meta-token-secret', INSTAGRAM_USER_ID: '1789', FACEBOOK_PAGE_ID: '555', META_GRAPH_VERSION: 'v23.0' };

test('instagram: a Reels container from the signed link, polled until FINISHED, then published', async () => {
  let polls = 0;
  const f = fakeFetch([
    ['POST', /graph\.facebook\.com\/v23\.0\/1789\/media$/, { body: { id: 'C1' } }],
    ['GET', /\/C1\?/, () => ({ body: { status_code: ++polls < 3 ? 'IN_PROGRESS' : 'FINISHED' } })],
    ['POST', /\/1789\/media_publish$/, { body: { id: 'M1' } }],
    ['GET', /\/M1\?/, { body: { permalink: 'https://www.instagram.com/reel/abc/' } }],
  ]);
  const out = await instagram.publish({ ad: AD, media: video(), text: TEXT, env: META, fetchImpl: f, sleep: nosleep });
  assert.deepEqual(out, { post_id: 'M1', post_url: 'https://www.instagram.com/reel/abc/' });
  const create = formOf(f.requests[0].body);
  assert.equal(create.media_type, 'REELS');
  assert.match(create.video_url, /object\/sign\/marketing\/ads\/2026-12-12\/a\.mp4/);
  assert.equal(create.caption, TEXT.caption);
  assert.equal(create.access_token, 'meta-token-secret');
  assert.equal(formOf(f.requests.find((r) => r.url.endsWith('media_publish')).body).creation_id, 'C1');
  assert.equal(polls, 3);
});

test('instagram: a file Instagram cannot process fails without the token; insights are read', async () => {
  const f = fakeFetch([
    ['POST', /\/1789\/media$/, { body: { id: 'C2' } }],
    ['GET', /\/C2\?/, { body: { status_code: 'ERROR', status: 'Error: unsupported codec' } }],
    ['GET', /\/p1\/insights\?/, { body: { data: [{ name: 'views', values: [{ value: 900 }] }, { name: 'likes', values: [{ value: 12 }] }, { name: 'comments', values: [{ value: 1 }] }, { name: 'shares', values: [{ value: 2 }] }] } }],
  ]);
  await assert.rejects(instagram.publish({ ad: AD, media: video(), text: TEXT, env: META, fetchImpl: f, sleep: nosleep }), (e) => {
    assert.match(e.message, /could not process/);
    assert.ok(!e.message.includes('meta-token-secret'));
    return true;
  });
  assert.deepEqual(await instagram.metrics({ ad: AD, env: META, fetchImpl: f }), { views: 900, likes: 12, comments: 1, shares: 2 });
});

test('instagram: a Graph API error names the step and hides the token', async () => {
  const f = fakeFetch([['POST', /\/1789\/media$/, { status: 400, body: { error: { message: 'Invalid OAuth access token - meta-token-secret', code: 190 } } }]]);
  await assert.rejects(instagram.publish({ ad: AD, media: video(), text: TEXT, env: META, fetchImpl: f, sleep: nosleep }), (e) => {
    assert.match(e.message, /Instagram container -> 400 190/);
    assert.ok(!e.message.includes('meta-token-secret'));
    return true;
  });
});

test('facebook: a Page reel through video_reels (start, upload, finish), and a poster as a photo', async () => {
  const f = fakeFetch([
    ['POST', /\/555\/video_reels$/, (req) => ({ body: formOf(req.body).upload_phase === 'start' ? { video_id: 'V9', upload_url: 'https://rupload.facebook.com/video-upload/v23.0/V9' } : { success: true } })],
    ['POST', /rupload\.facebook\.com\/video-upload\/v23\.0\/V9$/, { body: { success: true } }],
    ['GET', /\/V9\?/, { body: { status: { video_status: 'ready' } } }],
    ['POST', /\/555\/photos$/, { body: { id: 'PH1', post_id: '555_77' } }],
  ]);
  const out = await facebook.publish({ ad: AD, media: video(4096), text: TEXT, env: META, fetchImpl: f, sleep: nosleep });
  assert.deepEqual(out, { post_id: 'V9', post_url: 'https://www.facebook.com/reel/V9' });
  const up = f.requests.find((r) => r.url.includes('rupload'));
  assert.equal(up.headers.Authorization, 'OAuth meta-token-secret');
  assert.equal(up.headers.offset, '0');
  assert.equal(up.headers.file_size, '4096');
  const finish = f.requests.filter((r) => r.url.endsWith('video_reels')).map((r) => formOf(r.body))[1];
  assert.deepEqual([finish.upload_phase, finish.video_id, finish.video_state, finish.description], ['finish', 'V9', 'PUBLISHED', TEXT.caption]);
  const photo = await facebook.publish({ ad: { ...AD, format: 'static-square' }, media: { ...video(), kind: 'image' }, text: TEXT, env: META, fetchImpl: f, sleep: nosleep });
  assert.deepEqual(photo, { post_id: '555_77', post_url: 'https://www.facebook.com/555_77' });
});

const TT = { TIKTOK_CLIENT_KEY: 'tt-key-value', TIKTOK_CLIENT_SECRET: 'tt-secret-value', TIKTOK_REFRESH_TOKEN: 'tt-refresh-value' };
const MB = 1024 * 1024;

test('tiktok: chunk sizes follow the Content Posting API rules', () => {
  assert.deepEqual(tiktok.chunking(3 * MB), { chunk_size: 3 * MB, total_chunk_count: 1 });
  assert.deepEqual(tiktok.chunking(12 * MB), { chunk_size: 10 * MB, total_chunk_count: 1 });
  assert.deepEqual(tiktok.chunking(25 * MB), { chunk_size: 10 * MB, total_chunk_count: 2 });
});

function tiktokApi({ privacy = ['PUBLIC_TO_EVERYONE', 'SELF_ONLY'], finalStatus = 'PUBLISH_COMPLETE' } = {}) {
  let polls = 0;
  return fakeFetch([
    ['POST', /open\.tiktokapis\.com\/v2\/oauth\/token\/$/, { body: { access_token: 'tt-access-xyz', refresh_token: 'tt-refresh-value', expires_in: 86400 } }],
    ['POST', /creator_info\/query\/$/, { body: { data: { creator_username: 'gigvanta', privacy_level_options: privacy, max_video_post_duration_sec: 600 }, error: { code: 'ok' } } }],
    ['POST', /post\/publish\/video\/init\/$/, { body: { data: { publish_id: 'v_pub_1', upload_url: 'https://open-upload.tiktokapis.com/video/?upload_id=1' }, error: { code: 'ok' } } }],
    ['PUT', /open-upload\.tiktokapis\.com/, { status: 206, body: {} }],
    ['POST', /status\/fetch\/$/, () => ({ body: { data: ++polls < 2 ? { status: 'PROCESSING_UPLOAD' } : { status: finalStatus, publicaly_available_post_id: [7311111111], fail_reason: 'spam_risk' }, error: { code: 'ok' } } })],
    ['POST', /video\/query\//, { body: { data: { videos: [{ id: '7311111111', view_count: 500, like_count: 20, comment_count: 2, share_count: 4 }] }, error: { code: 'ok' } } }],
  ]);
}

test('tiktok: direct post with FILE_UPLOAD in chunks, polled until it is public', async () => {
  const f = tiktokApi();
  const out = await tiktok.publish({ ad: AD, media: video(25 * MB), text: TEXT, env: TT, fetchImpl: f, sleep: nosleep });
  assert.deepEqual(out, { post_id: '7311111111', post_url: 'https://www.tiktok.com/@gigvanta/video/7311111111' });
  assert.deepEqual(formOf(f.requests[0].body), { client_key: 'tt-key-value', client_secret: 'tt-secret-value', grant_type: 'refresh_token', refresh_token: 'tt-refresh-value' });
  const init = JSON.parse(f.requests.find((r) => r.url.endsWith('video/init/')).body);
  assert.equal(init.source_info.source, 'FILE_UPLOAD');
  assert.deepEqual([init.source_info.video_size, init.source_info.chunk_size, init.source_info.total_chunk_count], [25 * MB, 10 * MB, 2]);
  assert.equal(init.post_info.privacy_level, 'PUBLIC_TO_EVERYONE');
  assert.equal(init.post_info.title, TEXT.caption);
  const puts = f.requests.filter((r) => r.method === 'PUT');
  assert.deepEqual(puts.map((p) => p.headers['Content-Range']), [`bytes 0-${10 * MB - 1}/${25 * MB}`, `bytes ${10 * MB}-${25 * MB - 1}/${25 * MB}`]);
  assert.deepEqual(puts.map((p) => p.body.length), [10 * MB, 15 * MB]);
  assert.deepEqual(await tiktok.metrics({ ad: { ...AD, post_id: '7311111111' }, env: TT, fetchImpl: f }), { views: 500, likes: 20, comments: 2, shares: 4 });
});

test('tiktok: until TikTok approves the app for public posts, the post fails with that reason', async () => {
  const f = tiktokApi({ privacy: ['SELF_ONLY'] });
  await assert.rejects(tiktok.publish({ ad: AD, media: video(), text: TEXT, env: TT, fetchImpl: f, sleep: nosleep }), (e) => {
    assert.match(e.message, /must approve the app for public posts/);
    // A code and plain fields the publisher logs, so the Marketing page can say it in words.
    assert.equal(e.code, 'tiktok_unaudited');
    assert.deepEqual(e.fields, { privacy: 'PUBLIC_TO_EVERYONE', allowed: ['SELF_ONLY'] });
    return true;
  });
  assert.ok(!f.requests.some((r) => r.url.includes('video/init')), 'nothing is uploaded');
  await assert.rejects(tiktok.publish({ ad: AD, media: { ...video(), kind: 'image' }, text: TEXT, env: TT, fetchImpl: f, sleep: nosleep }),
    (e) => e.code === 'video_only' && /videos only/.test(e.message));
  await assert.rejects(tiktok.publish({ ad: { ...AD, duration_sec: 900 }, media: video(), text: TEXT, env: TT, fetchImpl: tiktokApi(), sleep: nosleep }),
    (e) => e.code === 'too_long' && e.fields.max_sec === 600);
});

test('tiktok: a failed post reports TikTok\'s reason, never a secret', async () => {
  const f = tiktokApi({ finalStatus: 'FAILED' });
  await assert.rejects(tiktok.publish({ ad: AD, media: video(), text: TEXT, env: TT, fetchImpl: f, sleep: nosleep }), (e) => {
    assert.match(e.message, /spam_risk/);
    for (const v of [...Object.values(TT), 'tt-access-xyz']) assert.ok(!e.message.includes(v));
    return true;
  });
});

test('tiktok: a post recorded under its publish id gets metrics through the public id, once TikTok gives one', async () => {
  // TikTok gives the public video id only once the post is public; until then the publish id stands in.
  const pending = fakeFetch([
    ['POST', /oauth\/token\/$/, { body: { access_token: 'tt-access-xyz' } }],
    ['POST', /status\/fetch\/$/, { body: { data: { status: 'PUBLISH_COMPLETE' }, error: { code: 'ok' } } }],
  ]);
  assert.deepEqual(await tiktok.metrics({ ad: { ...AD, post_id: 'v_pub_file~v2-1.7311' }, env: TT, fetchImpl: pending }), { skipped: 'no_public_id' });
  assert.ok(!pending.requests.some((r) => r.url.includes('video/query')), 'a publish id is never sent as a video id');
  assert.equal(JSON.parse(pending.requests.find((r) => r.url.endsWith('status/fetch/')).body).publish_id, 'v_pub_file~v2-1.7311');
  const f = fakeFetch([
    ['POST', /oauth\/token\/$/, { body: { access_token: 'tt-access-xyz' } }],
    ['POST', /status\/fetch\/$/, { body: { data: { status: 'PUBLISH_COMPLETE', publicaly_available_post_id: [7311111111] }, error: { code: 'ok' } } }],
    ['POST', /video\/query\//, { body: { data: { videos: [{ id: '7311111111', view_count: 500, like_count: 20, comment_count: 2, share_count: 4 }] }, error: { code: 'ok' } } }],
  ]);
  const m = await tiktok.metrics({ ad: { ...AD, post_id: 'v_pub_1' }, env: TT, fetchImpl: f });
  assert.deepEqual(m, { views: 500, likes: 20, comments: 2, shares: 4 });
  const q = f.requests.find((r) => r.url.includes('video/query'));
  assert.deepEqual(JSON.parse(q.body).filters.video_ids, ['7311111111']);
});
