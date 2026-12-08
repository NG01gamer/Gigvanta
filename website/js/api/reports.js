// Reports. Each person can report a thing once; the reason is stored in English
// ("<Reason>: <details>") so moderators read one language.
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';

/** The reasons in the order the dialog shows them, with the stored English label. */
export const REPORT_REASONS = {
  scam: 'Scam, or asks me to pay money',
  unsafe: 'Unsafe or unsuitable for young people',
  offensive: 'Inappropriate or offensive',
  misleading: 'Pay or details are misleading',
  other: 'Something else',
};

/**
 * reasonParts(stored) -> {key, details} | null: a stored reason ("<Label>" or
 * "<Label>: <details>") read back as its REPORT_REASONS key and the reporter's
 * own words, unchanged. null for any other text, which is shown as stored.
 */
export function reasonParts(stored) {
  const text = String(stored ?? '');
  for (const [key, label] of Object.entries(REPORT_REASONS)) {
    if (text === label) return { key, details: '' };
    if (text.startsWith(`${label}: `)) return { key, details: text.slice(label.length + 2) };
  }
  return null;
}

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** myReportedIds(kind) -> Set of target ids this person reported */
export async function myReportedIds(kind, { signal } = {}) {
  const { data } = await rest('GET', 'reports', {
    query: { select: 'target_id', reporter_id: `eq.${me()}`, target_kind: `eq.${kind}` }, signal,
  });
  return new Set((Array.isArray(data) ? data : []).map((r) => r.target_id));
}

/** report(kind, targetId, {reason: key of REPORT_REASONS, details}) */
export async function report(kind, targetId, { reason, details }) {
  const id = me();
  const label = REPORT_REASONS[reason];
  if (!label) throw new Error(`unknown report reason ${reason}`);
  const more = String(details || '').trim();
  await rest('POST', 'reports?on_conflict=reporter_id,target_kind,target_id', {
    body: { target_kind: kind, target_id: targetId, reason: more ? `${label}: ${more}` : label },
    prefer: 'resolution=ignore-duplicates,return=minimal', asUser: id,
  });
}
