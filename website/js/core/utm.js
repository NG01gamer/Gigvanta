// Which campaign link brought someone here, kept only until they sign up.
//
// An advertisement links to https://gigvanta.eu/?utm_campaign=<name>&utm_source=<platform>.
// On boot the page reads those two values once from its address, checks them
// against the server's own patterns and keeps them in this tab's
// sessionStorage. Sign-up sends them with the new account's details, where the
// server counts one sign-up for that day, campaign, source and role and then
// removes them (supabase/migrations/20261226000000_marketing.sql); the tab
// forgets them as soon as the sign-up has gone. Nothing else is read or kept:
// no other parameter, no cookie, no visit.
//
// Nothing here touches document or window at import time (node --test imports it).

export const UTM_KEY = 'gv.utm';
export const UTM_CAMPAIGN = /^[a-z0-9-]{3,40}$/;
export const UTM_SOURCE = /^[a-z0-9-]{1,20}$/;

/**
 * readUtm('?utm_campaign=jaro&utm_source=tiktok') -> {utm_campaign: 'jaro', utm_source: 'tiktok'}.
 * Null without a valid utm_campaign; a source that doesn't fit is left out.
 */
export function readUtm(search) {
  let q;
  try { q = new URLSearchParams(String(search || '')); } catch { return null; }
  const campaign = q.get('utm_campaign');
  if (!campaign || !UTM_CAMPAIGN.test(campaign)) return null;
  const out = { utm_campaign: campaign };
  const source = q.get('utm_source');
  if (source && UTM_SOURCE.test(source)) out.utm_source = source;
  return out;
}

/** Only the two known keys, each valid, or null. */
function clean(v) {
  if (!v || typeof v !== 'object' || typeof v.utm_campaign !== 'string' || !UTM_CAMPAIGN.test(v.utm_campaign)) return null;
  const out = { utm_campaign: v.utm_campaign };
  if (typeof v.utm_source === 'string' && UTM_SOURCE.test(v.utm_source)) out.utm_source = v.utm_source;
  return out;
}

/**
 * On boot: a campaign link in the address replaces what this tab kept; an
 * address without one leaves it. Storage that can't be used (private mode,
 * blocked) is simply not used.
 */
export function captureUtm(search, storage) {
  const found = readUtm(search);
  if (!found || !storage) return found;
  try { storage.setItem(UTM_KEY, JSON.stringify(found)); } catch { /* not kept */ }
  return found;
}

/** What sign-up sends: the kept values, checked again, or null. */
export function signupUtm(storage) {
  if (!storage) return null;
  try { return clean(JSON.parse(storage.getItem(UTM_KEY))); } catch { return null; }
}

/** After a sign-up has gone: nothing of the link stays in the tab. */
export function forgetUtm(storage) {
  if (!storage) return;
  try { storage.removeItem(UTM_KEY); } catch { /* nothing kept */ }
}

/** The tab's sessionStorage, or null where it can't be reached. */
export function tabStorage() {
  try { return globalThis.sessionStorage || null; } catch { return null; }
}
