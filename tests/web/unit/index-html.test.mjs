// The shell page: strings the publish workflow rewrites, and the strict CSP.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const INDEX = fileURLToPath(new URL('../../../website/index.html', import.meta.url));
const html = () => readFileSync(INDEX, 'utf8');
const count = (s, sub) => s.split(sub).length - 1;

test('index.html keeps the strings the publish workflow rewrites', () => {
  const s = html();
  for (const needle of [
    '<meta name="gigvanta:supabase-url" content="">',
    '<meta name="gigvanta:supabase-anon-key" content="">',
    '<meta property="og:image" content="img/find.webp">',
  ]) assert.equal(count(s, needle), 1, needle);
});

// Cloudflare Turnstile (the bot check on sign-in, sign-up, password reset and the Settings
// password and email dialogs) is the only
// third-party origin in script-src and frame-src. connect-src also has ARES, the public
// Czech business register the moderator page reads (website/js/api/ares.js).
const TURNSTILE = 'https://challenges.cloudflare.com';
const ARES = 'https://ares.gov.cz';
const CSP = `default-src 'self'; script-src 'self' ${TURNSTILE}; style-src 'self'; img-src 'self' data: blob:; ` +
  // The admins' Marketing page plays its video previews from blob: URLs.
  `media-src 'self' blob:; font-src 'self'; connect-src 'self' https://api.github.com https://*.supabase.co ${TURNSTILE} ${ARES}; ` +
  `frame-src ${TURNSTILE}; object-src 'none'; base-uri 'self'; form-action 'self'; require-trusted-types-for 'script'; ` +
  // The one Trusted Types policy the site makes (ui/botCheck.js); no other name, and no 'default'.
  `trusted-types gv-turnstile`;

test('csp is strict', () => {
  const s = html();
  const m = /<meta http-equiv="Content-Security-Policy" content="([^"]*)">/.exec(s);
  assert.ok(m, 'no CSP meta tag');
  assert.equal(m[1], CSP);
  // The first element after the charset, so nothing before it escapes the policy.
  assert.match(s, /<meta charset="utf-8">\s*<meta http-equiv="Content-Security-Policy"/);
});

test('no inline script or style', () => {
  const s = html();
  for (const m of s.matchAll(/<script\b([^>]*)>/g)) assert.match(m[1], /\bsrc="/, `inline script: ${m[0]}`);
  assert.doesNotMatch(s, /<style\b/);
  assert.doesNotMatch(s, /\sstyle=/);
  assert.doesNotMatch(s, /\son[a-z]+=/i);
});

test('noscript keeps plain download links', () => {
  const s = html();
  const m = /<noscript>([\s\S]*?)<\/noscript>/.exec(s);
  assert.ok(m, 'no <noscript> block');
  assert.match(m[1], /href="https:\/\/github\.com\/[^"]+\/releases\/latest"/);
});

test('the bot check site key is set, defaulting to the owner\'s public key', () => {
  const s = html();
  const tags = [...s.matchAll(/<meta name="gigvanta:turnstile-site-key" content="([^"]*)">/g)];
  assert.equal(tags.length, 1);
  assert.equal(tags[0][1], '0x4AAAAAAGkrjC0I94Kq4QPs');
  // Same key as the desktop app's bot-check page.
  const check = readFileSync(fileURLToPath(new URL('../../../website/check.html', import.meta.url)), 'utf8');
  assert.match(check, /<meta name="gigvanta:turnstile-site-key" content="0x4AAAAAAGkrjC0I94Kq4QPs">/);
});
