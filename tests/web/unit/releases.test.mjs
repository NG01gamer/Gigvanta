import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { ASSETS, pickDownloads, loadDownloads, releasesPage, computerKind } from '../../../website/js/api/releases.js';

const data = (name) => JSON.parse(readFileSync(new URL(`../e2e/data/${name}`, import.meta.url), 'utf8'));
const DRAFT = {
  tag_name: 'v1.2.0', draft: true, prerelease: false,
  assets: [{ name: 'Gigvanta-Setup.exe', size: 1048576, browser_download_url: 'https://example.invalid/draft.exe' }],
};

test('each file gets the newest release that has it', () => {
  const files = pickDownloads([DRAFT, ...data('releases-gigvanta.json')]);
  assert.deepEqual(Object.keys(files).sort(), Object.keys(ASSETS).sort());
  assert.equal(files.setup.version, '1.1.0');
  assert.match(files.setup.url, /\/v1\.1\.0\/Gigvanta-Setup\.exe$/);
  assert.equal(files.setup.sizeMb, 50);
  assert.equal(files.dmg.sizeMb, 70);
  assert.equal(files.sums.sizeMb, 0);
  assert.equal(files.portable.version, '1.1.0');
});

test('a prerelease is ignored and an older release fills a missing file', () => {
  const pre = { ...DRAFT, draft: false, prerelease: true };
  const newer = { tag_name: 'v1.2.0', draft: false, prerelease: false,
                  assets: [{ name: 'Gigvanta-macOS.dmg', size: 1572864, browser_download_url: 'https://github.com/NG01gamer/Gigvanta/releases/download/v1.2.0/Gigvanta-macOS.dmg' }] };
  const files = pickDownloads([pre, newer, ...data('releases-gigvanta.json')]);
  assert.equal(files.dmg.version, '1.2.0');
  assert.equal(files.dmg.sizeMb, 1.5);
  assert.equal(files.setup.version, '1.1.0');
});

test('only this repo\'s GitHub release files are offered', () => {
  const at = (url) => [{ tag_name: 'v1.3.0', draft: false, prerelease: false,
                         assets: [{ name: 'Gigvanta-Setup.exe', size: 1, browser_download_url: url }] }];
  for (const url of [
    'https://evil.example/releases/download/v1.3.0/Gigvanta-Setup.exe',
    'https://github.com/someone/else/releases/download/v1.3.0/Gigvanta-Setup.exe',
    'https://github.com/NG01gamer/Gigvanta.evil/releases/download/v1.3.0/Gigvanta-Setup.exe',
    'https://github.com.evil.example/NG01gamer/Gigvanta/releases/download/v1.3.0/Gigvanta-Setup.exe',
    'http://github.com/NG01gamer/Gigvanta/releases/download/v1.3.0/Gigvanta-Setup.exe',
  ]) assert.equal(pickDownloads(at(url)).setup, null, url);
  const ok = 'https://github.com/NG01gamer/Gigvanta/releases/download/v1.3.0/Gigvanta-Setup.exe';
  assert.equal(pickDownloads(at(ok)).setup.url, ok);
  assert.equal(pickDownloads(at(ok), ASSETS, 'someone/else').setup, null, 'another repo is asked for');
});

test('1.0-only gives nulls', () => {
  const files = pickDownloads(data('releases-1.0-only.json'));
  for (const k of Object.keys(ASSETS)) assert.equal(files[k], null, k);
  assert.deepEqual(pickDownloads(null), { setup: null, portable: null, dmg: null, sums: null });
});

function memoryStorage() {
  const m = new Map();
  return { getItem: (k) => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: (k) => m.delete(k) };
}

test('loadDownloads asks GitHub once per 10 minutes and survives failure', async () => {
  const storage = memoryStorage();
  let calls = 0;
  let now = 1_000_000;
  const fetchFn = async (url) => {
    calls += 1;
    assert.equal(url, 'https://api.github.com/repos/NG01gamer/Gigvanta/releases?per_page=10');
    return { ok: true, json: async () => data('releases-gigvanta.json') };
  };
  const opts = { fetchFn, storage, now: () => now };
  const a = await loadDownloads('NG01gamer/Gigvanta', opts);
  assert.equal(a.files.setup.version, '1.1.0');
  assert.equal(a.releasesUrl, 'https://github.com/NG01gamer/Gigvanta/releases');
  await loadDownloads('NG01gamer/Gigvanta', opts);
  assert.equal(calls, 1);
  now += 10 * 60 * 1000 + 1;
  await loadDownloads('NG01gamer/Gigvanta', opts);
  assert.equal(calls, 2);

  const failed = await loadDownloads('NG01gamer/Other', { storage: memoryStorage(), fetchFn: async () => { throw new TypeError('offline'); } });
  assert.deepEqual(failed.files, { setup: null, portable: null, dmg: null, sums: null });
  assert.equal(failed.releasesUrl, 'https://github.com/NG01gamer/Other/releases');
  const refused = await loadDownloads('NG01gamer/Other', { storage: memoryStorage(), fetchFn: async () => ({ ok: false, status: 403 }) });
  assert.equal(refused.files.setup, null);
  const broken = { getItem() { throw new Error('denied'); }, setItem() { throw new Error('denied'); } };
  const nostore = await loadDownloads('NG01gamer/Gigvanta', { storage: broken, fetchFn });
  assert.equal(nostore.files.dmg.version, '1.1.0');
  assert.equal(releasesPage(null), 'https://github.com/NG01gamer/Gigvanta/releases');
});

test('which computer this is', () => {
  const WIN = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36';
  const MAC = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15';
  assert.equal(computerKind(WIN, 'Win32', 0), 'windows');
  assert.equal(computerKind(WIN, 'Linux x86_64', 0), 'windows');
  assert.equal(computerKind(MAC, 'MacIntel', 0), 'mac');
  assert.equal(computerKind(MAC, 'MacIntel', 5), 'handheld'); // an iPad asking for the desktop site
  assert.equal(computerKind('Mozilla/5.0 (Linux; Android 14; Pixel 8) Mobile Safari/537.36', 'Linux armv8l', 5), 'handheld');
  assert.equal(computerKind('Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) Mobile/15E148', 'iPhone', 5), 'handheld');
  assert.equal(computerKind('Mozilla/5.0 (X11; Linux x86_64) Chrome/131.0', 'Linux x86_64', 0), 'other');
});
