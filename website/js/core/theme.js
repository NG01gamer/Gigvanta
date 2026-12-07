// Theme: System (default), Dark or Light. Stored in localStorage['gv.theme'] and
// applied as data-theme on <html> (removed for System, so the OS setting wins).

const KEY = 'gv.theme';
export const THEMES = ['system', 'dark', 'light'];

function stored() {
  try { return localStorage.getItem(KEY); } catch { return null; }
}

export function getTheme() {
  const t = stored();
  return THEMES.includes(t) ? t : 'system';
}

export function applyTheme(t = getTheme()) {
  const root = document.documentElement;
  if (t === 'dark' || t === 'light') root.dataset.theme = t;
  else delete root.dataset.theme;
}

export function setTheme(t) {
  if (!THEMES.includes(t)) t = 'system';
  try {
    if (t === 'system') localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, t);
  } catch { /* the site works without storage */ }
  applyTheme(t);
}
