// Czech text always uses vykání: these informal (ty) forms must never appear.
// Shared by the tests of every Czech string (website and email).
import assert from 'node:assert/strict';

export const TY = ['ty', 'tě', 'tebe', 'tobě', 'tebou', 'ti', 'tvůj', 'tvoje', 'tvoji', 'tvá', 'tvou', 'tvého', 'tvému', 'tvém', 'tvým', 'tvých', 'tvé',
  'potvrď', 'klikni', 'klepni', 'zadej', 'otevři', 'ignoruj', 'změň', 'zvol', 'zkopíruj', 'použij', 'neposílej', 'neotvírej', 'přihlas',
  'jsi', 'máš', 'nemáš', 'můžeš', 'chceš', 'nežádal jsi', 'nežádala jsi', 'založil sis', 'sis'];

/** Fails on the first informal form in `text`; `where` names the string in the message. */
export function assertFormalCzech(text, where) {
  for (const w of TY) {
    const re = new RegExp(`(?<![\\p{L}])${w}(?![\\p{L}])`, 'iu');
    assert.doesNotMatch(String(text), re, `informal "${w}" in ${where}`);
  }
}
