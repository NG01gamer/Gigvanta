// A tab left open across a deploy still runs the old core modules. Opening a
// screen then imports the new screen module, which can ask the old core for
// something it doesn't have: the import fails, and the browser keeps that
// failure for the page, so Try again fails the same way until the page is
// loaded again. So when a screen's import() fails and the site answers, the
// router loads the page again, once. A note in sessionStorage keeps it to
// once: if the import fails again right after, the screen says it couldn't
// load, and the note goes once any screen loads. When the site doesn't answer
// (offline), nothing is reloaded: the screen's own message is better than the
// browser's offline page. "Message" loads the chat module lazily too and does
// the same (ui/messageButton.js). The Pages workflow publishes the modules
// under js-<commit>/, so a tab from before a deploy never runs a new screen
// on its old core: the import fails (that folder is gone) and this reloads.
//
// Nothing here touches document or window at import time (node --test imports it).

export const RELOAD_KEY = 'gv.importReload';

function session() {
  try { return globalThis.sessionStorage || null; } catch { return null; }
}

/** serverReachable() -> true when this site answers a fresh request for the page itself. */
export async function serverReachable() {
  try {
    if (globalThis.navigator && globalThis.navigator.onLine === false) return false;
    const r = await fetch(globalThis.location.pathname || '/', { method: 'HEAD', cache: 'no-store' });
    return r.ok;
  } catch {
    return false;
  }
}

/**
 * reloadAfterFailedImport({storage, reload, reachable}) -> true when the page is
 * being reloaded (the caller draws nothing), false when it was reloaded for this
 * already, the site doesn't answer, or it can't be told (no sessionStorage:
 * never reload, so it can't loop).
 */
export async function reloadAfterFailedImport({ storage = session(), reload = () => globalThis.location.reload(),
                                                reachable = serverReachable } = {}) {
  if (!storage) return false;
  try {
    if (storage.getItem(RELOAD_KEY)) return false;
  } catch {
    return false;
  }
  if (!(await reachable())) return false;
  try {
    storage.setItem(RELOAD_KEY, String(Date.now()));
  } catch {
    return false;
  }
  reload();
  return true;
}

/** A screen's module loaded: a later failure may reload once again. */
export function importWorked({ storage = session() } = {}) {
  if (!storage) return;
  try { storage.removeItem(RELOAD_KEY); } catch { /* nothing to clear */ }
}
