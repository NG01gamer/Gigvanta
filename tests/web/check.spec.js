// Browser tests for website/check.html, the bot-check page the app opens.
// Run: node --test tests/web/check.spec.js   (needs the "playwright" package and its Chromium)
//
// The page is served from website/ by a small local server. Cloudflare's
// Turnstile script is replaced by a stub that "passes" at once with the token
// "tok", so no network is needed. The app's loopback listener is played by a
// Playwright route on http://127.0.0.1:<port>/turnstile.

'use strict';

const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { chromium } = require('playwright');

const SITE = path.resolve(__dirname, '..', '..', 'website');
const STATE = 'a'.repeat(32) + '0123456789abcdef'.repeat(2);
const TEST_KEY = '1x00000000000000000000AA';
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css',
                '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.png': 'image/png', '.webp': 'image/webp' };

// Stub of https://challenges.cloudflare.com/turnstile/v0/api.js. window.__turnstile
// (set by a test before the page loads) picks how it behaves.
const STUB = `
(function () {
  var mode = (window.__turnstile || {}).mode || 'pass';
  var widgets = [];
  window.__rendered = [];
  window.turnstile = {
    render: function (el, opts) {
      window.__rendered.push(opts.sitekey);
      var id = 'w' + window.__rendered.length;
      widgets.push(opts);
      setTimeout(function () {
        if (mode === 'pass') opts.callback('tok');
        else if (mode === 'error' && window.__rendered.length === 1) opts['error-callback']('600010');
        else if (mode === 'error') opts.callback('tok');
      }, 10);
      return id;
    },
    reset: function () { window.__resets = (window.__resets || 0) + 1; var o = widgets[widgets.length - 1];
                         setTimeout(function () { o.callback('tok'); }, 10); },
    remove: function () {}
  };
  var src = document.currentScript && document.currentScript.src || '';
  var m = /[?&]onload=([A-Za-z_$][\\w$]*)/.exec(src);
  if (m && typeof window[m[1]] === 'function') window[m[1]]();
})();`;

let server;
let base;
let browser;

before(async () => {
  server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://x');
    let p = decodeURIComponent(url.pathname);
    // /nokey/... serves the same files with the site key left empty, like a
    // Pages build whose key was blanked out.
    const noKey = p.startsWith('/nokey/');
    if (noKey) p = p.slice('/nokey'.length);
    const file = path.join(SITE, p);
    if (!file.startsWith(SITE + path.sep) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
      res.writeHead(404); res.end('not found'); return;
    }
    let body = fs.readFileSync(file);
    if (noKey && file.endsWith('check.html'))
      body = Buffer.from(body.toString('utf8').replace(
        /<meta name="gigvanta:turnstile-site-key" content="[^"]*">/,
        '<meta name="gigvanta:turnstile-site-key" content="">'));
    res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream' });
    res.end(body);
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${server.address().port}`;
  browser = await chromium.launch();
});

after(async () => {
  if (browser) await browser.close();
  if (server) await new Promise((r) => server.close(r));
});

// Opens the page with `query`. Returns { page, hits, errors, consoleErrors }: hits
// are the loopback URLs the browser was sent to, scripts lists the Turnstile
// script URLs requested.
async function open(query, { prefix = '', mode = 'pass', locale = 'en-US', width = 1280 } = {}) {
  const context = await browser.newContext({ locale, viewport: { width, height: 800 } });
  const page = await context.newPage();
  const hits = [];
  const scripts = [];
  const elsewhere = [];
  const consoleErrors = [];
  page.on('console', (m) => { if (m.type() === 'error') consoleErrors.push(m.text()); });
  page.on('pageerror', (e) => consoleErrors.push(String(e)));
  await page.addInitScript((m) => { window.__turnstile = { mode: m }; }, mode);
  await context.route('**/*', async (route) => {
    const u = new URL(route.request().url());
    if (u.host === 'challenges.cloudflare.com') {
      scripts.push(u.href);
      return route.fulfill({ status: 200, contentType: 'text/javascript', body: STUB });
    }
    if (u.origin === base) return route.continue();
    if (u.hostname === '127.0.0.1' && u.pathname === '/turnstile') {
      hits.push(u);
      return route.fulfill({ status: 200, contentType: 'text/html', body: '<p>Gigvanta</p>' });
    }
    elsewhere.push(u.href);
    return route.abort();
  });
  await page.goto(`${base}${prefix}/check.html${query}`);
  return { context, page, hits, scripts, elsewhere, consoleErrors };
}

async function settle(page) { await page.waitForTimeout(300); }

test('redirectsToTheAppWithTheToken', async () => {
  const { context, page, hits, scripts, elsewhere, consoleErrors } = await open(`?port=49152&state=${STATE}&lang=en`);
  await page.waitForURL((u) => u.pathname === '/turnstile', { timeout: 5000 });
  assert.equal(hits.length, 1);
  const hit = hits[0];
  assert.equal(hit.protocol, 'http:');
  assert.equal(hit.hostname, '127.0.0.1');
  assert.equal(hit.port, '49152');
  assert.equal(hit.searchParams.get('state'), STATE);
  assert.equal(hit.searchParams.get('token'), 'tok');
  assert.equal(scripts.length, 1);
  assert.match(scripts[0], /^https:\/\/challenges\.cloudflare\.com\/turnstile\/v0\/api\.js\?/);
  assert.deepEqual(elsewhere, []);
  assert.deepEqual(consoleErrors, []);
  await context.close();
});

test('refusesABadPortOrState', async () => {
  const bad = [
    `?port=80&state=${STATE}`,
    `?port=65536&state=${STATE}`,
    `?port=4915x&state=${STATE}`,
    `?port=049152&state=${STATE}`,
    `?state=${STATE}`,
    '?port=49152&state=abc',
    `?port=49152&state=${STATE.toUpperCase()}`,
    `?port=49152&state=${STATE}x`,
    '?port=49152',
    `?port=49152@evil.example&state=${STATE}`,
    `?port=49152/../evil&state=${STATE}`,
  ];
  for (const query of bad) {
    const { context, page, hits, scripts, elsewhere } = await open(query);
    await settle(page);
    const alert = page.getByRole('alert');
    await alert.waitFor({ state: 'visible', timeout: 3000 });
    assert.match(await alert.innerText(), /link|odkaz/i, query);
    assert.equal(hits.length, 0, query);
    assert.equal(scripts.length, 0, `no Turnstile for ${query}`);
    assert.deepEqual(elsewhere, [], query);
    assert.equal(new URL(page.url()).origin, base, query);
    await context.close();
  }
});

test('saysSoWhenNoSiteKey', async () => {
  const { context, page, hits, scripts } = await open(`?port=49152&state=${STATE}&lang=en`, { prefix: '/nokey' });
  await settle(page);
  const alert = page.getByRole('alert');
  await alert.waitFor({ state: 'visible', timeout: 3000 });
  assert.match(await alert.innerText(), /isn't set up/);
  assert.equal(hits.length, 0);
  assert.equal(scripts.length, 0);
  await context.close();
});

test('speaksCzechWhenAsked', async () => {
  {
    const { context, page } = await open(`?port=49152&state=${STATE}&lang=cs`, { mode: 'hold' });
    assert.equal(await page.locator('html').getAttribute('lang'), 'cs');
    assert.equal((await page.locator('h1').innerText()).trim(), 'Ověření, že nejste robot');
    await context.close();
  }
  {
    // No lang: the browser's language decides.
    const { context, page } = await open(`?port=49152&state=${STATE}`, { mode: 'hold', locale: 'cs-CZ' });
    assert.equal((await page.locator('h1').innerText()).trim(), 'Ověření, že nejste robot');
    await context.close();
  }
  {
    const { context, page } = await open(`?port=49152&state=${STATE}&lang=en`, { mode: 'hold', locale: 'cs-CZ' });
    assert.equal(await page.locator('html').getAttribute('lang'), 'en');
    assert.equal((await page.locator('h1').innerText()).trim(), "Check that you're not a bot");
    await context.close();
  }
  {
    // An error in Czech too.
    const { context, page } = await open('?port=1&lang=cs');
    const alert = page.getByRole('alert');
    await alert.waitFor({ state: 'visible', timeout: 3000 });
    assert.match(await alert.innerText(), /odkaz/);
    await context.close();
  }
});

test('ignoresANonTestSitekeyOverride', async () => {
  const realKey = fs.readFileSync(path.join(SITE, 'check.html'), 'utf8')
    .match(/<meta name="gigvanta:turnstile-site-key" content="([^"]*)">/)[1];
  assert.ok(realKey.length > 0, 'check.html carries a site key by default');
  {
    const { context, page } = await open(`?port=49152&state=${STATE}&sitekey=0x4AAAAAAAnotours`, { mode: 'hold' });
    await page.waitForFunction(() => (window.__rendered || []).length === 1);
    assert.deepEqual(await page.evaluate(() => window.__rendered), [realKey]);
    await context.close();
  }
  {
    const { context, page } = await open(`?port=49152&state=${STATE}&sitekey=${TEST_KEY}`, { mode: 'hold' });
    await page.waitForFunction(() => (window.__rendered || []).length === 1);
    assert.deepEqual(await page.evaluate(() => window.__rendered), [TEST_KEY]);
    await context.close();
  }
});

test('tryAgainAfterATurnstileError', async () => {
  const { context, page, hits } = await open(`?port=49152&state=${STATE}&lang=en`, { mode: 'error' });
  const again = page.getByRole('button', { name: 'Try again' });
  await again.waitFor({ state: 'visible', timeout: 3000 });
  assert.equal(hits.length, 0);
  await again.focus();
  await page.keyboard.press('Enter');
  await page.waitForURL((u) => u.pathname === '/turnstile', { timeout: 5000 });
  assert.equal(hits.length, 1);
  assert.equal(hits[0].searchParams.get('token'), 'tok');
  await context.close();
});

test('fitsANarrowScreen', async () => {
  const { context, page } = await open(`?port=49152&state=${STATE}&lang=cs`, { mode: 'hold', width: 360 });
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  assert.equal(overflow, 0);
  await context.close();
});
