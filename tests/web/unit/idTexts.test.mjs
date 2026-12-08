// What the upload notice, the privacy page and Settings tell people about ID
// files and the verification record. Each fact here is one the server keeps to
// (docs/web/server-reference.md §3), so the wording must not promise more or
// leave it out.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { loadStrings } from './helpers.mjs';

const S = { en: loadStrings('en'), cs: loadStrings('cs') };
const ids = (lang) => S[lang]['privacy.ids.body'].join('\n');

const FACTS = {
  en: {
    unsent: /(don't|not) send[\s\S]*deleted (after a day|a day after)|uploaded but not sent are deleted a day after/,
    links: /moderator page[^.]*links that last a minute/,
    record: /until you delete your account/i,
    company: /IČO, business email and website/,
    public: /company name shows publicly/,
    log: /log[^.]*no set end date|no set end date[^.]*log/i,
  },
  cs: {
    unsent: /neodešlete[\s\S]*po jednom dni smažeme|nahrané, ale neodeslané soubory smažeme den po nahrání/,
    links: /stránka pro moderátory[^.]*odkaz[^.]*minutu/i,
    record: /do smazání účtu/i,
    company: /IČO, firemní e-mail a web/,
    public: /název firmy se veřejně ukazuje/,
    log: /záznam[^.]*nemá pevně dané datum konce/i,
  },
};

for (const lang of ['en', 'cs']) {
  test(`the upload notice says unsent files go after a day and links come from the moderator page (${lang})`, () => {
    const notice = S[lang]['verify.notice'];
    assert.match(notice, FACTS[lang].unsent);
    assert.match(notice, FACTS[lang].links);
    assert.match(notice, FACTS[lang].record);
    // A link's lifetime is set by the page that asks for it, not enforced by the store.
    assert.doesNotMatch(notice, /expire after a minute|stop working after a minute|po minutě přestanou platit/);
  });

  test(`the privacy page states what the verification record and the log keep, and for how long (${lang})`, () => {
    const text = ids(lang);
    for (const [name, re] of Object.entries(FACTS[lang])) assert.match(text, re, name);
    assert.doesNotMatch(text, /stop working after a minute|po minutě přestanou platit/);
    assert.doesNotMatch(text, /We keep only the result|Ponecháme si jen výsledek/);
  });

  test(`Settings says the data file includes the verification (${lang})`, () => {
    assert.match(S[lang]['settings.dataBody'], lang === 'en' ? /verification/ : /ověřen/);
  });
}
