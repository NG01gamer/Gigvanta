// What a file really is, from its first bytes only. The file's name, its
// extension and the type the browser reports are never trusted: an HTML page
// renamed photo.jpg is still an HTML page. Used before an ID file is uploaded
// and before one is shown.
//
// Nothing here touches document or window at import time (node --test imports it).

/** The largest ID file the server takes (the bucket's limit). */
export const MAX_BYTES = 8 * 1024 * 1024;

const EXT = { 'image/jpeg': 'jpg', 'image/png': 'png', 'application/pdf': 'pdf' };

// [type, the bytes the file must start with]
const MAGIC = [
  ['image/jpeg', [0xFF, 0xD8, 0xFF]],
  ['image/png', [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]],
  ['application/pdf', [0x25, 0x50, 0x44, 0x46, 0x2D]], // %PDF-
];

/** The bytes to look at: the first 16 are always enough. */
export const SNIFF_BYTES = 16;

/**
 * sniffType(bytes: Uint8Array | ArrayBuffer) -> 'image/jpeg' | 'image/png' | 'application/pdf' | null.
 * Anything else, HTML and SVG included, is null.
 */
export function sniffType(bytes) {
  let b = bytes;
  if (b instanceof ArrayBuffer) b = new Uint8Array(b);
  if (!(b instanceof Uint8Array)) return null;
  for (const [type, magic] of MAGIC) {
    if (b.length >= magic.length && magic.every((x, i) => b[i] === x)) return type;
  }
  return null;
}

/** extensionFor('image/png') -> 'png'; null for any other type. */
export function extensionFor(type) {
  return EXT[type] || null;
}
