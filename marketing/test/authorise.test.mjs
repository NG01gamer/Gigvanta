import { test } from 'node:test';
import assert from 'node:assert/strict';
import { tiktokLink, codeFrom, exchange, TIKTOK_SCOPES, YOUTUBE_SCOPES } from '../tools/authorise.mjs';

const redirectUri = 'https://gigvanta.eu/';

test('the TikTok link asks for exactly the scopes the publisher uses, with the state', () => {
  const u = new URL(tiktokLink({ clientKey: 'ck', redirectUri, state: 's1' }));
  assert.equal(u.origin + u.pathname, 'https://www.tiktok.com/v2/auth/authorize/');
  assert.equal(u.searchParams.get('client_key'), 'ck');
  assert.equal(u.searchParams.get('scope'), 'user.info.basic,video.publish,video.list');
  assert.equal(u.searchParams.get('redirect_uri'), redirectUri);
  assert.equal(u.searchParams.get('state'), 's1');
  assert.equal(u.searchParams.get('response_type'), 'code');
});

test('the pasted address gives its code only when it answers this request', () => {
  assert.equal(codeFrom(' https://gigvanta.eu/?code=abc%2A1&scopes=x&state=s1 ', { state: 's1', redirectUri }), 'abc*1');
  assert.throws(() => codeFrom('https://gigvanta.eu/?code=abc&state=other', { state: 's1', redirectUri }), /different sign-in/);
  assert.throws(() => codeFrom('https://evil.example/?code=abc&state=s1', { state: 's1', redirectUri }), /not https:\/\/gigvanta\.eu\//);
  assert.throws(() => codeFrom('https://gigvanta.eu/?error=access_denied&error_description=User%20cancelled&state=s1', { state: 's1', redirectUri }), /User cancelled/);
  assert.throws(() => codeFrom('https://gigvanta.eu/?state=s1', { state: 's1', redirectUri }), /no code/);
  assert.throws(() => codeFrom('abc', { state: 's1', redirectUri }), /not a web address/);
});

const reply = (status, json) => async (url, init) => ({ ok: status < 400, status, json: async () => json, url, init });

test('the TikTok exchange posts the code with the client secret and returns the refresh token', async () => {
  let seen;
  const fetchImpl = async (url, init) => { seen = { url, init }; return reply(200, { refresh_token: 'rt', refresh_expires_in: 31536000, scope: TIKTOK_SCOPES.join(',') })(); };
  const r = await exchange('tiktok', { code: 'c', clientId: 'ck', clientSecret: 'cs', redirectUri }, fetchImpl);
  assert.equal(seen.url, 'https://open.tiktokapis.com/v2/oauth/token/');
  const body = new URLSearchParams(seen.init.body);
  assert.deepEqual(Object.fromEntries(body), { client_key: 'ck', client_secret: 'cs', code: 'c', grant_type: 'authorization_code', redirect_uri: redirectUri });
  assert.deepEqual(r, { refreshToken: 'rt', granted: TIKTOK_SCOPES, missing: [], days: 365 });
});

test('the YouTube exchange sends the PKCE verifier and names a missing scope', async () => {
  let seen;
  const fetchImpl = async (url, init) => { seen = { url, init }; return reply(200, { refresh_token: 'rt', scope: YOUTUBE_SCOPES[0] })(); };
  const r = await exchange('youtube', { code: 'c', clientId: 'id', clientSecret: 'cs', redirectUri: 'http://127.0.0.1:5000/', verifier: 'v' }, fetchImpl);
  assert.equal(seen.url, 'https://oauth2.googleapis.com/token');
  assert.equal(new URLSearchParams(seen.init.body).get('code_verifier'), 'v');
  assert.deepEqual(r.missing, [YOUTUBE_SCOPES[1]]);
});

test('a refused code or a reply without a refresh token fails with the reason, never a token', async () => {
  await assert.rejects(exchange('tiktok', { code: 'c', clientId: 'ck', clientSecret: 'cs', redirectUri }, reply(400, { error: 'invalid_grant', error_description: 'Authorization code is expired.' })), /TikTok refused the code: Authorization code is expired\./);
  await assert.rejects(exchange('youtube', { code: 'c', clientId: 'id', clientSecret: 'cs', redirectUri, verifier: 'v' }, reply(200, { access_token: 'at' })), /Google refused the code: HTTP 200.*myaccount\.google\.com\/permissions/);
});
