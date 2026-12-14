// Employer verification: the own request (employer_verifications), asking to be
// verified (rpc/request_verification) and the ID files in the private bucket
// id-documents/<uid>/<slot>-<32 hex digits>.<jpg|png|pdf> (server-reference §3
// and §4). Each upload gets a new random part, so a name is never used twice
// and a link to a deleted file never reads a newer one.
//
// A file is checked here by its size and its first bytes before anything is sent;
// its name and the type the browser reports are never trusted. The server's
// storage policies decide the rest.
import { rest, rpc, storageUpload, storageList, storageRemove, ApiError } from './http.js';
import { getSession } from './auth.js';
import { sniffType, extensionFor, MAX_BYTES, SNIFF_BYTES } from '../core/fileCheck.js';
import { setServerVerificationOpen } from '../config.js';

export const BUCKET = 'id-documents';
export const SLOTS = ['document', 'document-back', 'selfie'];
const STORED_NAME = /^(document|document-back|selfie)-[0-9a-f]{32}\.(jpg|png|pdf)$/;

/** The slot of a stored file name ("document-back-<32 hex>.pdf" -> "document-back"), or null. */
export function slotOf(name) {
  const m = STORED_NAME.exec(String(name));
  return m ? m[1] : null;
}

/** 32 random hex digits for a new file name. */
function randomPart() {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

// Every column the owner may read: decided_by is not granted, so select=* is refused.
const COLUMNS = ['user_id', 'kind', 'state', 'company_name', 'ico', 'business_email', 'website', 'legal_name',
  'adult_confirmed', 'reject_reason', 'rejected_by', 'name_changed_from', 'requested_at', 'decided_at',
  'documents_deleted_at', 'created_at', 'updated_at'].join(',');

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

const badFile = () => new ApiError({ status: 400, code: 'bad_file', message: 'not a JPEG, PNG or PDF up to 8 MB' });
const orNull = (s) => {
  const v = String(s ?? '').trim();
  return v || null;
};

/**
 * loadVerificationOpen() -> whether the server has verification open (rpc/verification_is_open,
 * also signed out), remembered for config.js verificationOpen(); null when it couldn't be read
 * (an older server, offline), and verificationOpen() then keeps VERIFICATION_OPEN.
 */
export async function loadVerificationOpen({ signal } = {}) {
  try {
    const { data } = await rest('POST', 'rpc/verification_is_open', { body: {}, signal });
    setServerVerificationOpen(typeof data === 'boolean' ? data : null);
    return typeof data === 'boolean' ? data : null;
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return null;
  }
}

/** myVerification() -> the own employer_verifications row, or null when there is none. */
export async function myVerification({ signal } = {}) {
  const id = me();
  const { data } = await rest('GET', 'employer_verifications', { query: { select: COLUMNS, user_id: `eq.${id}` }, signal });
  return Array.isArray(data) && data[0] ? data[0] : null;
}

/**
 * requestVerification({kind, companyName?, ico?, businessEmail?, website?, legalName?}) -> the new state.
 * Sending the same details again is a no-op that answers the current state.
 */
export async function requestVerification({ kind, companyName, ico, businessEmail, website, legalName } = {}) {
  const id = me();
  const company = kind === 'company';
  return rpc('request_verification', {
    p_kind: kind,
    p_company_name: company ? orNull(companyName) : null,
    p_ico: company ? orNull(String(ico ?? '').replace(/\s+/g, '')) : null,
    p_business_email: company ? orNull(businessEmail) : null,
    p_website: company ? orNull(website) : null,
    p_legal_name: company ? null : orNull(legalName),
  }, { asUser: id });
}

/**
 * The type of a file from its first bytes, or a 400 bad_file when it is empty,
 * over 8 MB, or not a JPEG, PNG or PDF.
 */
export async function checkFile(file) {
  if (!file || typeof file.slice !== 'function' || !file.size || file.size > MAX_BYTES) throw badFile();
  const head = new Uint8Array(await file.slice(0, SNIFF_BYTES).arrayBuffer());
  const type = sniffType(head);
  if (!type) throw badFile();
  return type;
}

/**
 * uploadDocument(slot, file) -> Promise<void>. The file goes up as
 * <slot>-<32 random hex digits>.<jpg|png|pdf> with the type its bytes show. A file
 * already in that slot is deleted first (the server keeps one per slot), so a
 * wrong photo can be replaced before the request is sent.
 */
export async function uploadDocument(slot, file) {
  if (!SLOTS.includes(slot)) throw new ApiError({ status: 400, code: 'bad_slot', message: `unknown slot ${slot}` });
  const id = me();
  const type = await checkFile(file);
  const old = (await storageList(BUCKET, id, { asUser: id })).filter((n) => slotOf(n) === slot);
  if (old.length) await storageRemove(BUCKET, old.map((n) => `${id}/${n}`), { asUser: id });
  await storageUpload(BUCKET, `${id}/${slot}-${randomPart()}.${extensionFor(type)}`, file, type, { asUser: id });
}

/** myDocuments() -> the slots that hold a file (the own folder can be listed while it is open). */
export async function myDocuments({ signal } = {}) {
  const id = me();
  const names = await storageList(BUCKET, id, { asUser: id, signal });
  return SLOTS.filter((slot) => names.some((n) => slotOf(n) === slot));
}

/**
 * folderOpen(row) -> whether the person may change their own ID folder, as the
 * server's private.id_folder_open decides: always, except while a request waits
 * for a moderator (the re-check after a rename stays open for the new files).
 */
export function folderOpen(row) {
  if (!row || row.state !== 'pending') return true;
  return row.kind === 'person' && !!row.name_changed_from;
}

/**
 * removeOwnDocuments() -> 'removed' | 'locked'. Deletes the own unsent files.
 * 'locked': a person's request waits for a moderator, so the files stay until
 * the decision, or the clean-up after the account is deleted.
 */
export async function removeOwnDocuments() {
  const id = me();
  const row = await myVerification();
  if (!folderOpen(row)) return row.kind === 'person' ? 'locked' : 'removed';
  const names = await storageList(BUCKET, id, { asUser: id });
  if (names.length) await storageRemove(BUCKET, names.map((n) => `${id}/${n}`), { asUser: id });
  return 'removed';
}

/**
 * statusOf(row, docs?, {open?}) -> {state, key, params?}: the status line for the own request.
 * state: 'unverified' | 'pending' | 'renamed' | 'renamedReady' | 'verified' | 'rejected' | 'expired'.
 * docs, the slots that hold a file, matter only for the re-check after a rename:
 * once the ID photo and the selfie are both there, a moderator has them
 * ('renamedReady', worded as waiting). With open false (verificationOpen()),
 * no line asks for an upload or a new request the website doesn't offer yet.
 */
export function statusOf(row, docs = null, { open = true } = {}) {
  const state = row && row.state;
  if (state === 'pending') {
    if (!(row.kind === 'person' && row.name_changed_from)) return { state: 'pending', key: 'verify.status.pending' };
    const ready = Array.isArray(docs) && docs.includes('document') && docs.includes('selfie');
    if (ready) return { state: 'renamedReady', key: 'verify.status.pending' };
    return { state: 'renamed', key: open ? 'verify.status.renamed' : 'verify.status.renamedClosed' };
  }
  if (state === 'verified') {
    const name = String(row.company_name || '').trim();
    if (row.kind === 'company') {
      return name ? { state, key: 'verify.badge.company', params: { name } } : { state, key: 'verify.badge.companyNoName' };
    }
    return { state, key: 'verify.badge.person' };
  }
  if (state === 'rejected') {
    if (row.rejected_by === 'expired') {
      return { state: 'expired', key: open ? 'verify.status.expired' : 'verify.status.expiredClosed' };
    }
    return { state, key: 'verify.status.rejected', params: { reason: String(row.reject_reason || '') } };
  }
  return { state: 'unverified', key: 'verify.status.unverified' };
}

/**
 * myStatus({open?}) -> {row, status}: the own row and its status line (open as
 * for statusOf). The own files are listed only for the re-check after a rename,
 * where they decide whether a moderator has what they need; if they can't be
 * listed, the line asks for them.
 */
export async function myStatus({ signal, open = true } = {}) {
  const row = await myVerification({ signal });
  let docs = null;
  if (statusOf(row).state === 'renamed') {
    try { docs = await myDocuments({ signal }); } catch (err) {
      if (signal && signal.aborted) throw err;
      console.warn('could not list the own ID files', err);
    }
  }
  return { row, status: statusOf(row, docs, { open }) };
}
