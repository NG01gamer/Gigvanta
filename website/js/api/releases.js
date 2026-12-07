// The app's downloads from the GitHub releases: for each file, the newest
// published release that really has it. Until a release has the Gigvanta files
// (1.0.0 has MicroWork ones), the buttons fall back to the releases page.
//
// Nothing here touches document or window at import time (node --test imports it).
import { DEFAULT_REPO } from '../config.js';

export const ASSETS = {
  setup: 'Gigvanta-Setup.exe', portable: 'Gigvanta-Portable.zip', dmg: 'Gigvanta-macOS.dmg', sums: 'SHA256SUMS.txt',
};
const CACHE_KEY = 'gv.releases';
const TTL_MS = 10 * 60 * 1000;

const nullFiles = (assets) => Object.fromEntries(Object.keys(assets).map((k) => [k, null]));

/** Newest first: by published date when both have one, else as GitHub listed them. */
function newestFirst(releases) {
  return releases.map((r, i) => [r, i]).sort(([a, i], [b, j]) => {
    const ta = Date.parse(a.published_at || '');
    const tb = Date.parse(b.published_at || '');
    if (Number.isFinite(ta) && Number.isFinite(tb) && ta !== tb) return tb - ta;
    return i - j;
  }).map(([r]) => r);
}

/**
 * pickDownloads(releases, assets = ASSETS, repo = DEFAULT_REPO) -> {key: {url, version, sizeMb} | null}
 * For each file: the newest release that is not a draft or prerelease and has
 * an asset with exactly that name. A release with none of the app files (1.0.0,
 * whose files are MicroWork ones) is skipped entirely, so its SHA256SUMS.txt,
 * which lists other files, is never offered as Gigvanta's checksums.
 * Only https://github.com/<repo>/releases/download/… addresses are offered: the
 * cached copy lives in sessionStorage, which other pages on this origin can write.
 */
export function pickDownloads(releases, assets = ASSETS, repo = DEFAULT_REPO) {
  const prefix = `https://github.com/${repo}/releases/download/`.toLowerCase();
  const fromRepo = (url) => typeof url === 'string' && url.toLowerCase().startsWith(prefix);
  const out = nullFiles(assets);
  const appFiles = Object.entries(assets).filter(([k]) => k !== 'sums').map(([, n]) => n);
  const hasApp = (r) => (r.assets || []).some((a) => a && appFiles.includes(a.name));
  const list = Array.isArray(releases)
    ? newestFirst(releases.filter((r) => r && !r.draft && !r.prerelease && hasApp(r))) : [];
  for (const [key, name] of Object.entries(assets)) {
    for (const r of list) {
      const a = (r.assets || []).find((x) => x && x.name === name);
      if (!a || !fromRepo(a.browser_download_url)) continue;
      out[key] = {
        url: a.browser_download_url,
        version: String(r.tag_name || '').replace(/^v/, ''),
        sizeMb: Math.round((Number(a.size) || 0) / 1048576 * 10) / 10,
      };
      break;
    }
  }
  return out;
}

/** The releases page of `repo` ("owner/name"). */
export function releasesPage(repo) {
  return `https://github.com/${repo || DEFAULT_REPO}/releases`;
}

function defaultStorage() {
  try { return globalThis.sessionStorage || null; } catch { return null; }
}

/**
 * loadDownloads(repo, {fetchFn, storage, now}) -> {files, releasesUrl}
 * GET /repos/<repo>/releases?per_page=10, kept in sessionStorage['gv.releases']
 * for 10 minutes. On any failure every file is null.
 */
export async function loadDownloads(repo, { fetchFn = globalThis.fetch, storage = defaultStorage(), now = Date.now, signal } = {}) {
  const r = repo || DEFAULT_REPO;
  const releasesUrl = releasesPage(r);
  try {
    const raw = storage && storage.getItem(CACHE_KEY);
    const c = raw ? JSON.parse(raw) : null;
    if (c && c.repo === r && now() - c.at < TTL_MS && Array.isArray(c.releases)) {
      return { files: pickDownloads(c.releases, ASSETS, r), releasesUrl };
    }
  } catch { /* no storage, or a broken entry: ask GitHub */ }
  let releases;
  try {
    const res = await fetchFn(`https://api.github.com/repos/${r}/releases?per_page=10`,
      { headers: { Accept: 'application/vnd.github+json' }, signal });
    if (!res.ok) throw new Error(`GitHub ${res.status}`);
    releases = await res.json();
    if (!Array.isArray(releases)) throw new Error('GitHub sent no list');
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return { files: nullFiles(ASSETS), releasesUrl };
  }
  // Keep only what the page needs, so the cached copy stays small.
  const slim = releases.map((x) => ({
    tag_name: x.tag_name, draft: x.draft, prerelease: x.prerelease, published_at: x.published_at,
    assets: (x.assets || []).map((a) => ({ name: a.name, size: a.size, browser_download_url: a.browser_download_url })),
  }));
  try { if (storage) storage.setItem(CACHE_KEY, JSON.stringify({ repo: r, at: now(), releases: slim })); } catch { /* fine */ }
  return { files: pickDownloads(slim, ASSETS, r), releasesUrl };
}

/**
 * computerKind(ua, platform, maxTouchPoints) -> 'windows' | 'mac' | 'handheld' | 'other'.
 * The app runs on Windows and macOS; phones and tablets (an iPad says it is a
 * Mac, but has touch points) get the web version instead.
 */
export function computerKind(ua = '', platform = '', touch = 0) {
  if (/Android|iPhone|iPad|iPod|Mobile/i.test(ua) || (/Mac/i.test(platform) && touch > 1)) return 'handheld';
  if (/Mac/i.test(platform) || /Macintosh/i.test(ua)) return 'mac';
  if (/Win/i.test(platform) || /Windows/i.test(ua)) return 'windows';
  return 'other';
}
