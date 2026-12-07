// Unsent chat text, kept for this tab in sessionStorage['gv.draft.<userId>.<conversationId>'].
// The key names the person, so a draft survives a reload or an expired session
// for the same person but never shows up for another account in the same tab.
//
// Signing out and deleting the account forget every draft in every tab, also in a
// tab that was on another site at the time: signOut() leaves a new random mark in
// localStorage['gv.lastSignOut'] (never removed), and each tab remembers the mark
// its drafts were written under (sessionStorage['gv.draftEpoch']). When the two
// differ (on boot, on pageshow, on a storage event, before any read or write),
// the tab's drafts go. A session that just runs out leaves the mark alone, so
// its drafts stay for when the same person signs in again.
const PREFIX = 'gv.draft.';
const MARK_KEY = 'gv.lastSignOut';
const EPOCH_KEY = 'gv.draftEpoch';

/** The localStorage key of the sign-out mark (the storage event listens for it). */
export const SIGN_OUT_MARK_KEY = MARK_KEY;

function store() {
  try { return globalThis.sessionStorage || null; } catch { return null; }
}

function currentMark() {
  try {
    const l = globalThis.localStorage;
    return (l && l.getItem(MARK_KEY)) || '';
  } catch { return ''; }
}

const keyOf = (userId, conversationId) => `${PREFIX}${userId}.${conversationId}`;

/** Forgets this tab's drafts when someone signed out (in any tab) since they were written. */
export function dropStaleDrafts() {
  try {
    const s = store();
    if (!s) return;
    const mark = currentMark();
    if ((s.getItem(EPOCH_KEY) || '') === mark) return;
    clearDrafts();
    s.setItem(EPOCH_KEY, mark);
  } catch { /* the site works without storage */ }
}

/** Called by signOut(): forgets this tab's drafts and tells every other tab, now or later, to do the same. */
export function markSignedOut() {
  clearDrafts();
  try {
    const l = globalThis.localStorage;
    if (l) {
      const c = globalThis.crypto;
      l.setItem(MARK_KEY, c && c.randomUUID ? c.randomUUID() : `${Date.now().toString(36)}${Math.random().toString(36).slice(2)}`);
    }
  } catch { /* without localStorage, only this tab forgets */ }
  dropStaleDrafts();
}

/** readDraft(userId, conversationId) -> the saved text, or '' */
export function readDraft(userId, conversationId) {
  if (!userId || !conversationId) return '';
  dropStaleDrafts();
  try {
    const s = store();
    return (s && s.getItem(keyOf(userId, conversationId))) || '';
  } catch { return ''; }
}

/** writeDraft(userId, conversationId, text): empty text removes the draft. */
export function writeDraft(userId, conversationId, text) {
  if (!userId || !conversationId) return;
  dropStaleDrafts();
  try {
    const s = store();
    if (!s) return;
    if (text) s.setItem(keyOf(userId, conversationId), text);
    else s.removeItem(keyOf(userId, conversationId));
  } catch { /* the site works without storage */ }
}

/** Forgets every chat draft in this tab, whoever wrote it. */
export function clearDrafts() {
  try {
    const s = store();
    if (!s) return;
    const keys = [];
    for (let i = 0; i < s.length; i += 1) {
      const k = s.key(i);
      if (k && k.startsWith(PREFIX)) keys.push(k);
    }
    for (const k of keys) s.removeItem(k);
  } catch { /* the site works without storage */ }
}
