#!/usr/bin/env node
// Gets the refresh token that the publisher needs for TikTok or YouTube.
// Run it once on your own computer, as the owner of the account:
//
//   cd marketing
//   export TIKTOK_CLIENT_KEY=...            (or YOUTUBE_CLIENT_ID=...)
//   read -rs TIKTOK_CLIENT_SECRET && export TIKTOK_CLIENT_SECRET     (typed, not shown)
//   node tools/authorise.mjs tiktok | gh secret set TIKTOK_REFRESH_TOKEN --repo NG01gamer/Gigvanta
//
// It shows a link and waits for you to sign in and allow access. Everything it
// says goes to the terminal (stderr); only the refresh token goes to stdout, so
// piped into `gh secret set` it is stored without ever being shown. It sends the
// token nowhere but there.
//
// TikTok: the app's redirect URI must be registered in its Login Kit settings
// exactly as TIKTOK_REDIRECT_URI (default https://gigvanta.eu/). After you allow
// access, TikTok opens that page with a code in the address bar; paste the whole
// address here. The code is single-use, lasts minutes, and is worth nothing
// without the client secret.
//
// YouTube: the OAuth client must be of type "Desktop app". The browser comes
// back to this computer (http://127.0.0.1 on a free port), so nothing is pasted.
// Sign in with the account that owns the channel.
import { createHash, randomBytes } from 'node:crypto';
import { createServer } from 'node:http';
import { createInterface } from 'node:readline/promises';
import { pathToFileURL } from 'node:url';

export const TIKTOK_SCOPES = ['user.info.basic', 'video.publish', 'video.list'];
export const YOUTUBE_SCOPES = ['https://www.googleapis.com/auth/youtube.upload', 'https://www.googleapis.com/auth/youtube.readonly'];
const say = (line = '') => process.stderr.write(`${line}\n`);
const b64url = (buf) => buf.toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

export function tiktokLink({ clientKey, redirectUri, state }) {
  const u = new URL('https://www.tiktok.com/v2/auth/authorize/');
  u.search = new URLSearchParams({ client_key: clientKey, scope: TIKTOK_SCOPES.join(','), response_type: 'code', redirect_uri: redirectUri, state }).toString();
  return u.toString();
}

/** The code from the address TikTok or Google sent the browser to, after checking it is the answer to this request. */
export function codeFrom(address, { state, redirectUri }) {
  let u;
  try { u = new URL(String(address).trim()); } catch { throw new Error('That is not a web address. Paste the whole address from the browser\'s address bar.'); }
  const want = new URL(redirectUri);
  if (u.origin !== want.origin || u.pathname !== want.pathname) throw new Error(`That address is not ${redirectUri}.`);
  const p = u.searchParams;
  if (p.get('error')) throw new Error(`Access was not given: ${p.get('error_description') || p.get('error')}`);
  if (p.get('state') !== state) throw new Error('That address belongs to a different sign-in. Start again.');
  const code = p.get('code');
  if (!code) throw new Error('That address has no code in it.');
  return code;
}

/** Exchanges the code for tokens; returns the refresh token and what was granted. */
export async function exchange(platform, { code, clientId, clientSecret, redirectUri, verifier }, fetchImpl = fetch) {
  const tiktok = platform === 'tiktok';
  const body = tiktok
    ? { client_key: clientId, client_secret: clientSecret, code, grant_type: 'authorization_code', redirect_uri: redirectUri }
    : { client_id: clientId, client_secret: clientSecret, code, grant_type: 'authorization_code', redirect_uri: redirectUri, code_verifier: verifier };
  const res = await fetchImpl(tiktok ? 'https://open.tiktokapis.com/v2/oauth/token/' : 'https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams(body).toString(),
  });
  let json = {};
  try { json = await res.json(); } catch { /* reported below */ }
  if (!res.ok || json.error || !json.refresh_token) {
    const why = json.error_description || json.error?.message || json.error || `HTTP ${res.status}`;
    throw new Error(`${tiktok ? 'TikTok' : 'Google'} refused the code: ${typeof why === 'string' ? why : JSON.stringify(why)}${!tiktok && res.ok && !json.refresh_token ? ' (no refresh token came back: remove the app\'s access at myaccount.google.com/permissions and run this again)' : ''}`);
  }
  const granted = String(json.scope || '').split(/[ ,]+/).filter(Boolean);
  const need = tiktok ? TIKTOK_SCOPES : YOUTUBE_SCOPES;
  return { refreshToken: json.refresh_token, granted, missing: need.filter((s) => !granted.includes(s)), days: json.refresh_expires_in ? Math.floor(json.refresh_expires_in / 86400) : null };
}

async function tiktok(env) {
  const clientKey = env.TIKTOK_CLIENT_KEY, clientSecret = env.TIKTOK_CLIENT_SECRET;
  if (!clientKey || !clientSecret) throw new Error('Set TIKTOK_CLIENT_KEY and TIKTOK_CLIENT_SECRET first (see the top of this file).');
  const redirectUri = env.TIKTOK_REDIRECT_URI || 'https://gigvanta.eu/';
  const state = b64url(randomBytes(16));
  say('1. Open this link, sign in to the TikTok account Gigvanta posts from, and allow access:');
  say();
  say(`   ${tiktokLink({ clientKey, redirectUri, state })}`);
  say();
  say(`2. TikTok then opens ${redirectUri} with a code in the address bar. Copy the whole address.`);
  const rl = createInterface({ input: process.stdin, output: process.stderr, terminal: true });
  const address = await rl.question('3. Paste it here and press Enter: ');
  rl.close();
  const code = codeFrom(address, { state, redirectUri });
  return exchange('tiktok', { code, clientId: clientKey, clientSecret, redirectUri });
}

async function youtube(env) {
  const clientId = env.YOUTUBE_CLIENT_ID, clientSecret = env.YOUTUBE_CLIENT_SECRET;
  if (!clientId || !clientSecret) throw new Error('Set YOUTUBE_CLIENT_ID and YOUTUBE_CLIENT_SECRET first (see the top of this file).');
  const state = b64url(randomBytes(16));
  const verifier = b64url(randomBytes(48));
  const challenge = b64url(createHash('sha256').update(verifier).digest());
  let finish;
  const done = new Promise((resolve, reject) => { finish = { resolve, reject }; });
  const server = createServer((req, res) => {
    const here = `http://127.0.0.1:${server.address().port}/`;
    try {
      const code = codeFrom(new URL(req.url, here).toString(), { state, redirectUri: here });
      res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8' }).end('Done. You can close this tab and go back to the terminal.');
      finish.resolve({ code, redirectUri: here });
    } catch (e) {
      res.writeHead(400, { 'Content-Type': 'text/plain; charset=utf-8' }).end(e.message);
      // Only a refusal that answers this sign-in ends it; any other request is ignored.
      const p = new URL(req.url, here).searchParams;
      if (p.get('error') && p.get('state') === state) finish.reject(e);
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const redirectUri = `http://127.0.0.1:${server.address().port}/`;
  const u = new URL('https://accounts.google.com/o/oauth2/v2/auth');
  u.search = new URLSearchParams({
    client_id: clientId, redirect_uri: redirectUri, response_type: 'code', scope: YOUTUBE_SCOPES.join(' '),
    access_type: 'offline', prompt: 'consent', state, code_challenge: challenge, code_challenge_method: 'S256',
  }).toString();
  say('Open this link in a browser on this computer, sign in with the account that owns the YouTube channel, and allow access:');
  say();
  say(`   ${u}`);
  say();
  say('Waiting for the browser to come back…');
  try {
    const { code } = await done;
    return await exchange('youtube', { code, clientId, clientSecret, redirectUri, verifier });
  } finally {
    server.close();
  }
}

async function main() {
  const platform = process.argv[2];
  if (!['tiktok', 'youtube'].includes(platform)) {
    say('Usage: node tools/authorise.mjs tiktok|youtube   (details at the top of tools/authorise.mjs)');
    process.exit(2);
  }
  const r = await (platform === 'tiktok' ? tiktok : youtube)(process.env);
  say();
  if (r.missing.length) say(`Warning: access was given without ${r.missing.join(', ')}; the publisher needs it. Check the app's scopes and run this again.`);
  say(`Got the refresh token${r.days ? ` (it lasts ${r.days} days)` : ''}.`);
  if (process.stdout.isTTY) say(`Store it as the GitHub secret ${platform === 'tiktok' ? 'TIKTOK' : 'YOUTUBE'}_REFRESH_TOKEN. Next time, pipe this into "gh secret set" so it is never shown.`);
  process.stdout.write(`${r.refreshToken}\n`);
}

if (import.meta.url === pathToFileURL(process.argv[1] || '').href) {
  main().catch((e) => { say(`\n${e.message}`); process.exit(1); });
}
