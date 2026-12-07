// The download section: the app for Windows and macOS with the real version and
// size of each file, install steps, and the checksums. Used on the front page
// (renderDownloadSection) and as the #/download screen. Until a release has the
// Gigvanta files, every button leads to the releases page.
import { el, icon } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { readConfig } from '../config.js';
import { loadDownloads, releasesPage, computerKind } from '../api/releases.js';

const DL = 'M12 3v12m0 0-5-5m5 5 5-5M4 20h16';
const CHEV = 'M5 6l6 6-6 6M12 6l6 6-6 6';

function thisComputer() {
  try {
    return computerKind(navigator.userAgent || '', navigator.platform || '', navigator.maxTouchPoints || 0);
  } catch { return 'other'; }
}

function repo() {
  try { return readConfig().repo; } catch { return null; }
}

/**
 * renderDownloadSection({signal, level = 2}) -> <section id="download">.
 * It draws at once with every button on the releases page, then fills in each
 * file's version and size when GitHub answers.
 */
export function renderDownloadSection({ signal, level = 2 } = {}) {
  const kind = thisComputer();
  const mac = kind === 'mac';
  const releases = releasesPage(repo());
  const updaters = [];

  // A link to one file: its name with "Version X · N MB" under it. Without the
  // file (GitHub out of reach, or no release has it yet) it leads to the releases
  // page and says "See all versions"; inline links then keep just their name.
  function dlLink(key, which, { cls = 'btn btn-primary', label, inline = false } = {}) {
    const a = el('a', { class: cls, attrs: { href: releases, 'data-download': which } });
    const set = (file) => {
      a.textContent = '';
      a.href = file ? file.url : releases;
      if (inline) { a.append(label); return; }
      const meta = !file ? t('download.allVersions')
        : file.sizeMb >= 0.1 ? t('download.versionSize', { version: file.version, size: file.sizeMb })
          : t('download.version', { version: file.version });
      a.append(icon(DL), el('span', { class: 'dl-text' }, el('span', {}, label), el('span', { class: 'dl-meta' }, meta)));
    };
    set(null);
    updaters.push((files) => set(files[key]));
    return a;
  }

  const steps = (os) => el('ol', { class: 'steps' },
    ...[1, 2, 3].map((n) => el('li', {}, el('div', {},
      el('b', {}, t(`download.${os}.step${n}`)), el('p', {}, t(`download.${os}.step${n}Body`))))));

  const card = (os, title, req, button, alt) => el('article', {
    class: `os-card${(os === 'mac') === mac && kind !== 'handheld' && kind !== 'other' ? ' is-yours' : ''}`,
    attrs: { id: `os-${os}`, 'aria-labelledby': `os-${os}-title` },
  },
  el('header', {},
    el('h3', { attrs: { id: `os-${os}-title` } }, title, el('span', { class: 'yours' }, t('download.yours'))),
    el('span', { class: 'req' }, req)),
  steps(os), button, alt);

  const primaryKey = mac ? 'dmg' : 'setup';
  const otherKey = mac ? 'setup' : 'dmg';
  const primary = kind === 'handheld' ? null : el('div', { class: 'dl-primary' },
    dlLink(primaryKey, 'primary', { cls: 'btn btn-primary btn-lg', label: t(mac ? 'download.forMac' : 'download.forWindows') }),
    el('p', { class: 'muted' }, t('download.free'), ' · ', t(mac ? 'download.mac.req' : 'download.windows.req')),
    el('p', { class: 'muted' }, t(mac ? 'download.onWindows' : 'download.onMac'), ' ',
      dlLink(otherKey, 'other', { cls: 'dl-inline', label: t(mac ? 'download.forWindows' : 'download.forMac'), inline: true })));

  const heading = el(`h${level}`, { attrs: { id: 'download-title', tabindex: level === 1 ? '-1' : null } }, t('download.title'));
  const section = el('section', { class: `sec download-sec${level === 1 ? ' download-page' : ''}`, attrs: { id: 'download', 'aria-labelledby': 'download-title' } },
    el('div', { class: 'wrap' },
      el('div', { class: 'sec-head' },
        el('p', { class: 'marker' }, icon(CHEV, 'icon chev'), t('download.marker')),
        heading,
        el('p', { class: 'lede' }, t('download.lede'))),
      el('div', { class: `note web-note${kind === 'handheld' ? ' is-handheld' : ''}` },
        el('p', {}, el('b', {}, t('download.webTitle')), ' ', t('download.webBody')),
        el('p', {}, el('a', { class: 'btn btn-primary', attrs: { href: href('jobs') } }, t('home.findWork')))),
      primary,
      el('div', { class: 'os-grid' },
        card('windows', 'Windows', t('download.windows.req'),
          dlLink('setup', 'setup', { label: t('download.forWindows') }),
          el('p', { class: 'alt' }, t('download.portableBefore'), ' ',
            dlLink('portable', 'portable', { cls: 'dl-inline', label: t('download.portable'), inline: true }),
            ' ', t('download.portableAfter'))),
        card('mac', 'Mac', t('download.mac.req'),
          dlLink('dmg', 'dmg', { label: t('download.forMac') }),
          el('p', { class: 'alt' }, t('download.macAlt')))),
      el('ul', { class: 'reassure' },
        el('li', {}, icon(CHEV, 'icon chev'), t('download.reassureFree')),
        el('li', {}, icon(CHEV, 'icon chev'), t('download.reassureUpdates')),
        el('li', {}, icon(CHEV, 'icon chev'), t('download.reassureChecked')),
        el('li', {}, dlLink('sums', 'sums', { cls: 'dl-inline', label: t('download.sums'), inline: true })),
        el('li', {}, el('a', { attrs: { href: releases, rel: 'noopener' } }, t('download.releases'))))));

  loadDownloads(repo(), { signal }).then(({ files }) => {
    if (signal && signal.aborted) return;
    for (const u of updaters) u(files);
  }).catch(() => { /* left on the releases page */ });
  return section;
}

/** The router's entry point for #/download. */
export async function render({ signal } = {}) {
  return renderDownloadSection({ signal, level: 1 });
}
