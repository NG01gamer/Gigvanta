// A round avatar with the person's initials. Old (pre-brand) colours map to the
// Gigvanta tones the desktop app uses (qml/components/Avatar.qml); the initials
// are ink or white, whichever reaches 4.5:1 on the fill.
import { el } from '../core/dom.js';

// Task 5 moves this table to format.brandColor(); keys are lower-case #rrggbb.
const LEGACY = {
  '#7955f5': '#7A8B2E', '#4f7cf5': '#5F7480', '#2fbf71': '#6E8C78',
  '#f5a623': '#B8862E', '#e5484d': '#B06F4F', '#b967ff': '#8A6A55',
  '#20b4e8': '#4F7F7A', '#e17aa0': '#B0925A', '#58c7a3': '#5B7A3C',
  '#4f7cac': '#5F7480',
};
const INK = '#111310';

function brandColor(hex) {
  const h = String(hex || '').toLowerCase();
  return LEGACY[h] || hex;
}

function lum(rgb) {
  return rgb.map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; })
    .reduce((s, v, i) => s + v * [0.2126, 0.7152, 0.0722][i], 0);
}

/** {fill, ink} for a #rrggbb fill: ink text when it reaches 4.5:1, else a darkened fill with white. */
export function discColors(hex) {
  let rgb = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
  const inkLum = lum([0x11, 0x13, 0x10]);
  const bg = lum(rgb);
  if ((bg + 0.05) / (inkLum + 0.05) >= Math.max(4.5, 1.05 / (bg + 0.05))) return { fill: hex, ink: INK };
  while (1.05 / (lum(rgb) + 0.05) < 4.5) rgb = rgb.map((v) => Math.floor(v * 0.96));
  return { fill: `rgb(${rgb.join(',')})`, ink: '#FFFFFF' };
}

export function initials(name) {
  const parts = String(name || '').trim().split(/\s+/).filter(Boolean);
  const first = (s) => (s ? Array.from(s)[0] : '');
  const out = parts.length > 1 ? first(parts[0]) + first(parts[parts.length - 1]) : first(parts[0]);
  return (out || '?').toUpperCase();
}

export function avatar(name, color, size = 40) {
  const node = el('span', { class: 'avatar', attrs: { 'aria-hidden': 'true' } }, initials(name));
  const c = /^#[0-9a-f]{6}$/i.test(color || '') ? discColors(brandColor(color)) : null;
  if (c) {
    node.style.backgroundColor = c.fill;
    node.style.color = c.ink;
  }
  node.style.width = `${size}px`;
  node.style.height = `${size}px`;
  node.style.fontSize = `${Math.max(10, Math.round(size * 0.4))}px`;
  return node;
}
