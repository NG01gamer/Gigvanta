// Unsent chat text, kept for this tab in sessionStorage['gv.draft.<userId>.<conversationId>'].
// The key names the person, so a draft survives a reload or an expired session
// for the same person but never shows up for another account in the same tab.
// Signing out and deleting the account forget every draft, in every open tab
// (api/auth.js signOut and its gv.signedOut marker).
const PREFIX = 'gv.draft.';

function store() {
  try { return globalThis.sessionStorage || null; } catch { return null; }
}

const keyOf = (userId, conversationId) => `${PREFIX}${userId}.${conversationId}`;

/** readDraft(userId, conversationId) -> the saved text, or '' */
export function readDraft(userId, conversationId) {
  if (!userId || !conversationId) return '';
  try {
    const s = store();
    return (s && s.getItem(keyOf(userId, conversationId))) || '';
  } catch { return ''; }
}

/** writeDraft(userId, conversationId, text): empty text removes the draft. */
export function writeDraft(userId, conversationId, text) {
  if (!userId || !conversationId) return;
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
