// Youth-safety helpers for chats, ported from the app (SafetyService::hasContactDetails,
// SafetyService::isMinor and MessagingService::safetyNote). The server decides who
// may write to whom; these only choose which note or warning to show.
//
// Nothing here touches document or window at import time (node --test imports it).

const EMAIL = /[\w.%+-]+@[\w-]+(\.[\w-]+)*\.[A-Za-z]{2,}/;
const LINK = /(https?:\/\/|www\.)\S+|\b[\w-]+\.(com|cz|sk|eu|net|org|info|io|me|app|link|ly|gg|to)\b/i;
// Nine or more digits in one run, give or take spaces, dots, dashes, brackets and
// a leading +: a phone number, not a price or a date.
const PHONE = /\+?\d[\d\s().-]{7,}\d/g;

/** True when the text holds an email address, a link or a phone number. */
export function hasContactDetails(text) {
  const s = String(text ?? '');
  if (!s) return false;
  if (EMAIL.test(s) || LINK.test(s)) return true;
  for (const m of s.matchAll(PHONE)) {
    if ((m[0].match(/\d/g) || []).length >= 9) return true;
  }
  return false;
}

/**
 * True when the signed-in person counts as under 18: a birth year is given and
 * the age it gives is under 18, whatever the role (the app's SafetyService::isMinor
 * and the server's private.may_be_minor).
 */
export function viewerIsMinor(me) {
  if (!me) return false;
  const age = typeof me.age === 'number' ? me.age : null;
  return age !== null && age < 18;
}

/** 'minor' | 'adult', or 'unknown' when the viewer's profile could not be loaded (never guess an adult). */
function side(me) {
  if (!me) return 'unknown';
  return viewerIsMinor(me) ? 'minor' : 'adult';
}

/**
 * The note at the top of a chat between someone under 18 and an adult
 * (conversations.minor_adult, set by the server): which side is looking.
 */
export function safetyNoteKey(conversation, me) {
  if (!conversation || !conversation.minor_adult) return null;
  return `safety.note.${side(me)}`;
}

/** The warning under a received message, or in the composer, with contact details (minor_adult chats only). */
export function contactWarningKey(where, me) {
  return `safety.contact.${where === 'composer' ? 'composer' : 'received'}.${side(me)}`;
}
