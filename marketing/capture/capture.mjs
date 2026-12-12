// Captures real Gigvanta screens for the advertisements, from the website
// served locally and pointed at a LOCAL stack filled by seed.mjs.
//
//   node capture/capture.mjs --seed <seed.json> --base http://127.0.0.1:8840/ --out footage
//
// Writes, per language (cs, en): sharp PNG screenshots of a phone (390 x 844
// CSS px at 3x) and a desktop (1280 x 800 at 2x), a few frame sequences (the
// apply note being typed), and footage/manifest.json with the files and the
// on-screen boxes of the things the video points at (buttons, fields). The
// site's own dark theme is used; nothing in the pages is altered.
import { chromium } from 'playwright';
import fs from 'node:fs';
import path from 'node:path';

const arg = (name, def) => { const i = process.argv.indexOf(`--${name}`); return i > 0 ? process.argv[i + 1] : def; };
const seed = JSON.parse(fs.readFileSync(arg('seed'), 'utf8'));
const BASE = arg('base', 'http://127.0.0.1:8840/');
const OUT = path.resolve(arg('out', 'footage'));
const LANGS = (arg('langs', 'cs,en')).split(',');
const SB = (process.env.SUPABASE_URL || '').replace(/\/+$/, '');
const ANON = process.env.SUPABASE_ANON_KEY || '';
if (!/^http:\/\/(127\.0\.0\.1|localhost)[:/]/.test(BASE) || !/^http:\/\/(127\.0\.0\.1|localhost)[:/]/.test(SB + '/')) {
  throw new Error('capture runs only against a local website and a local stack');
}
fs.mkdirSync(OUT, { recursive: true });

const manifest = { capturedAt: new Date().toISOString(), phone: { w: 390, h: 844, scale: 3 }, desktop: { w: 1280, h: 800, scale: 2 }, shots: {} };

async function session(key) {
  const email = seed.accounts[key].email;
  const r = await fetch(`${SB}/auth/v1/token?grant_type=password`, {
    method: 'POST', headers: { apikey: ANON, 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password: seed.password }) });
  const s = await r.json();
  if (!s.access_token) throw new Error(`sign-in of ${email} failed`);
  return { accessToken: s.access_token, refreshToken: s.refresh_token, expiresAt: s.expires_at, user: { id: s.user.id, email } };
}

async function newPage(browser, kind, lang, who) {
  const phone = kind === 'phone';
  const ctx = await browser.newContext({
    viewport: phone ? { width: 390, height: 844 } : { width: 1280, height: 800 },
    deviceScaleFactor: phone ? 3 : 2, hasTouch: phone, colorScheme: 'dark',
    locale: lang === 'cs' ? 'cs-CZ' : 'en-US', timezoneId: 'Europe/Prague', reducedMotion: 'reduce' });
  // The bot check and GitHub's release list are third parties; footage never calls them.
  await ctx.route('https://challenges.cloudflare.com/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: '' }));
  await ctx.route('https://api.github.com/**', (r) => r.fulfill({ status: 200, contentType: 'application/json', body: '[]', headers: { 'access-control-allow-origin': '*' } }));
  const sess = who ? await session(who) : null;
  await ctx.addInitScript(([l, s]) => {
    localStorage.setItem('gv.lang', l);
    localStorage.setItem('gv.theme', 'dark');
    if (s) localStorage.setItem('gv.session', s);
  }, [lang, sess ? JSON.stringify(sess) : null]);
  const page = await ctx.newPage();
  return { ctx, page };
}

async function settle(page) {
  await page.waitForLoadState('networkidle');
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(400);
}

async function boxOf(page, locator) {
  const b = await locator.first().boundingBox();
  return b ? { x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.width), h: Math.round(b.height) } : null;
}

// A full-page shot is taken without the sticky header and the fixed bottom bar
// (a long screenshot would leave them in the middle of the page); they are
// saved on their own, with their place, and the video lays them on top.
async function shot(page, name, { full = false, boxes = {} } = {}) {
  const file = `${name}.png`;
  const chrome = {};
  if (full) {
    await page.evaluate(() => window.scrollTo(0, 0));
    for (const [key, sel] of [['header', '.site-header'], ['bottom', '.bottom-bar']]) {
      const el = page.locator(sel).first();
      if (!(await el.count()) || !(await el.isVisible())) continue;
      const cf = `${name}-${key}.png`;
      await el.screenshot({ path: path.join(OUT, cf), animations: 'disabled' });
      chrome[key] = { file: cf, box: await boxOf(page, el) };
    }
    // (The site's CSP forbids inline style sheets; CSSOM changes are allowed.)
    await page.evaluate(() => document.querySelectorAll('.site-header, .bottom-bar').forEach((n) => n.style.setProperty('visibility', 'hidden', 'important')));
  }
  await page.screenshot({ path: path.join(OUT, file), fullPage: full, animations: 'disabled', caret: 'hide' });
  if (full) await page.evaluate(() => document.querySelectorAll('.site-header, .bottom-bar').forEach((n) => n.style.removeProperty('visibility')));
  const size = await page.evaluate(() => ({ w: document.documentElement.clientWidth, h: document.documentElement.scrollHeight }));
  manifest.shots[name] = { file, full, height: full ? size.h : null, boxes, chrome };
  console.log('shot', name);
}

const go = async (page, hash) => { await page.goto(BASE + hash); await settle(page); };

const browser = await chromium.launch();
for (const lang of LANGS) {
  const L = (s) => `${lang}-${s}`;
  const T = JSON.parse(fs.readFileSync(path.resolve(path.dirname(new URL(import.meta.url).pathname), '../../website/i18n', `${lang}.json`), 'utf8'));

  // Signed out: the front page and the job list.
  {
    const { ctx, page } = await newPage(browser, 'phone', lang, null);
    await go(page, '#/');
    await shot(page, L('phone-home'), { boxes: { search: await boxOf(page, page.locator('form input[type=search], form input[name=q], input[type=search]')) } });
    await shot(page, L('phone-home-full'), { full: true });
    await go(page, '#/jobs');
    await shot(page, L('phone-jobs'), { boxes: { firstCard: await boxOf(page, page.locator('.job-card, article').first()) } });
    await shot(page, L('phone-jobs-full'), { full: true });
    await ctx.close();
  }

  // The sample student: a job, the note being typed, sent; her applications and the chat.
  {
    const { ctx, page } = await newPage(browser, 'phone', lang, 'student');
    const target = lang === 'cs' ? 'Venčení psa po škole' : 'Doučování angličtiny';
    await go(page, `#/job/${seed.jobs[target]}`);
    const apply = page.getByRole('button', { name: T['job.applyFor'].replace('{title}', target) });
    await shot(page, L('phone-job'), { boxes: { apply: await boxOf(page, apply) } });
    await shot(page, L('phone-job-full'), { full: true });
    await apply.first().click();
    const box = page.getByRole('textbox').first();
    await box.waitFor();
    await page.waitForTimeout(300);
    await shot(page, L('phone-apply-0'), { boxes: { note: await boxOf(page, box) } });
    const note = lang === 'cs'
      ? 'Dobrý den, psy mám ráda a po škole mám čas každý den.'
      : 'Hello, I speak English well and I enjoy explaining things.';
    const steps = 14;
    for (let i = 1; i <= steps; i++) {
      await box.fill(note.slice(0, Math.round(note.length * i / steps)));
      await shot(page, L(`phone-apply-${i}`));
    }
    const send = page.getByRole('button', { name: T['apply.send'] });
    manifest.shots[L(`phone-apply-${steps}`)].boxes.send = await boxOf(page, send);
    await send.click();
    await page.waitForTimeout(900);
    await shot(page, L('phone-applied'));
    // Let the 'sent' message fade before the next screens.
    await page.waitForTimeout(5000);
    await go(page, '#/applications');
    const accepted = page.locator('article.app-row').filter({ hasText: 'Pomoc za barem o víkendu' });
    await shot(page, L('phone-applications'), { boxes: { accepted: await boxOf(page, accepted) } });
    await shot(page, L('phone-applications-full'), { full: true, boxes: { accepted: await boxOf(page, accepted) } });
    await go(page, '#/messages');
    const first = page.locator('a[href^="#/messages/"]').first();
    if (await first.count()) { await first.click(); await settle(page); }
    await shot(page, L('phone-chat'), { boxes: { safety: await boxOf(page, page.locator('.safety-note')) } });
    await ctx.close();
  }

  // The sample café: its job and who applied.
  {
    const { ctx, page } = await newPage(browser, 'phone', lang, 'cafe');
    await go(page, `#/my-jobs/${seed.jobs['Pomoc za barem o víkendu']}`);
    await shot(page, L('phone-applicants'));
    await go(page, '#/post-job');
    await shot(page, L('phone-post'));
    await ctx.close();
  }

  // Desktop, for the wide formats.
  {
    const { ctx, page } = await newPage(browser, 'desktop', lang, 'student');
    await go(page, '#/jobs');
    await shot(page, L('desk-jobs'));
    await shot(page, L('desk-jobs-full'), { full: true });
    await go(page, `#/job/${seed.jobs['Pomoc za barem o víkendu']}`);
    await shot(page, L('desk-job'));
    await go(page, '#/applications');
    await shot(page, L('desk-applications'));
    await ctx.close();
    const out = await newPage(browser, 'desktop', lang, null);
    await go(out.page, '#/');
    await shot(out.page, L('desk-home'));
    await out.ctx.close();
  }
}
await browser.close();
fs.writeFileSync(path.join(OUT, 'manifest.json'), JSON.stringify(manifest, null, 1));
console.log('footage in', OUT, Object.keys(manifest.shots).length, 'shots');
