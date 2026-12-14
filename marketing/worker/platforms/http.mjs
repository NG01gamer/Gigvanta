// Shared by the platform connectors: one HTTP call that returns JSON or throws
// an error that names the step and the platform's own message, with every
// secret taken out.
import { redact } from '../rest.mjs';

export const wait = (ms) => new Promise((r) => setTimeout(r, ms));

/**
 * An error the publisher can name (worker/publish.mjs PUBLISH_CODES): `code` goes into the log's
 * details.code and in front of the ad's stored error, `fields` (short plain values) into the details.
 */
export function codedError(code, message, fields = {}) {
  const e = new Error(message);
  e.code = code;
  e.fields = fields;
  return e;
}

/** The platform's own error text from a JSON or text body. */
function messageOf(body, text) {
  if (body && typeof body === 'object') {
    const e = body.error;
    if (e && typeof e === 'object') return [e.code, e.message, e.error_user_msg].filter(Boolean).join(': ');
    if (typeof e === 'string') return [e, body.error_description].filter(Boolean).join(': ');
    if (body.message) return body.message;
  }
  return text.slice(0, 200);
}

export async function call(fetchImpl, url, init, step, env = process.env) {
  let r;
  try {
    r = await fetchImpl(url, init);
  } catch (e) {
    throw new Error(redact(`${step}: ${e.message}`, env));
  }
  const text = await r.text();
  let body = null;
  try { body = text ? JSON.parse(text) : {}; } catch { /* not JSON */ }
  if (!r.ok) throw new Error(redact(`${step} -> ${r.status} ${messageOf(body, text)}`, env));
  return { body: body ?? {}, headers: r.headers, status: r.status };
}

export const form = (o) => new URLSearchParams(Object.entries(o).filter(([, v]) => v !== undefined && v !== null).map(([k, v]) => [k, String(v)]));
