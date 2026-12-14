// ARES, the business register the moderator page reads for a company's IČO (website/js/api/ares.js).
// ares-27074358.json is part of the register's real answer for one company.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { ARES_API, parseAres, legalFormName, nameKey, namesMatch, aresLookup, forgetAres } from '../../../website/js/api/ares.js';

const SAMPLE = JSON.parse(readFileSync(new URL('./ares-27074358.json', import.meta.url), 'utf8'));

test('parseAres reads the name, address, legal form, founding and that it is active', () => {
  assert.deepEqual(parseAres(SAMPLE), {
    ico: '27074358',
    name: 'Asseco Central Europe, a.s.',
    address: 'Budějovická 778/3a, Michle, 14000 Praha 4',
    legalForm: '121',
    founded: '2003-08-06',
    ended: null,
    active: true,
  });
});

test('an end date or an ended main register makes it inactive', () => {
  assert.equal(parseAres({ ...SAMPLE, datumZaniku: '2024-05-31' }).active, false);
  assert.equal(parseAres({ ...SAMPLE, datumZaniku: '2024-05-31' }).ended, '2024-05-31');
  const regs = { ...SAMPLE.seznamRegistraci, stavZdrojeRos: 'ZANIKLY' };
  assert.equal(parseAres({ ...SAMPLE, seznamRegistraci: regs }).active, false);
  // Without a main register, the RES state decides; with none at all, no end date means active.
  const { primarniZdroj, ...noPrimary } = SAMPLE;
  assert.ok(primarniZdroj);
  assert.equal(parseAres({ ...noPrimary, seznamRegistraci: { stavZdrojeRes: 'ZANIKLY' } }).active, false);
  assert.equal(parseAres({ ...noPrimary, seznamRegistraci: undefined }).active, true);
});

test('parseAres refuses what is not one business', () => {
  for (const bad of [null, [], 'x', {}, { ico: '27074358' }, { obchodniJmeno: 'X' }]) assert.equal(parseAres(bad), null);
  const bare = parseAres({ ico: '27074358', obchodniJmeno: 'Firma s.r.o.' });
  assert.equal(bare.address, null);
  assert.equal(bare.legalForm, null);
});

test('legal forms by code, in Czech and English; an unknown code has no name', () => {
  assert.equal(legalFormName('112', 'cs'), 'Společnost s ručením omezeným');
  assert.match(legalFormName('112', 'en'), /s\.r\.o\./);
  assert.match(legalFormName(101, 'en'), /OSVČ/);
  assert.equal(legalFormName('999', 'cs'), null);
  assert.equal(legalFormName(null), null);
});

test('names match whatever the case, accents, punctuation and legal form', () => {
  assert.equal(nameKey('Kavárna U Mostu, s.r.o.'), 'kavarna u mostu');
  assert.ok(namesMatch('kavarna u mostu sro', 'Kavárna U Mostu, s.r.o.'));
  assert.ok(namesMatch('Asseco Central Europe', 'Asseco Central Europe, a.s.'));
  assert.ok(namesMatch('Novák & syn', 'Novák a syn, spol. s r.o.'));
  assert.ok(!namesMatch('Asseco Europe', 'Asseco Central Europe, a.s.'));
  assert.ok(!namesMatch('', 'Asseco Central Europe, a.s.'));
  assert.ok(!namesMatch('s.r.o.', 's.r.o.'));
});

function fakeFetch(answers) {
  const calls = [];
  const fn = async (url, opts) => {
    calls.push({ url, opts });
    const a = answers.shift();
    if (a instanceof Error) throw a;
    return { status: a.status, ok: a.status >= 200 && a.status < 300, json: async () => a.body };
  };
  return { fn, calls };
}

test('aresLookup asks the register once per IČO, without cookies or a referrer', async () => {
  forgetAres();
  const f = fakeFetch([{ status: 200, body: SAMPLE }]);
  const a = await aresLookup('270 743 58', { fetchFn: f.fn });
  assert.equal(a.found, true);
  assert.equal(a.entity.name, 'Asseco Central Europe, a.s.');
  const again = await aresLookup('27074358', { fetchFn: f.fn });
  assert.equal(again.entity.ico, '27074358');
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].url, `${ARES_API}27074358`);
  assert.equal(f.calls[0].opts.credentials, 'omit');
  assert.equal(f.calls[0].opts.referrerPolicy, 'no-referrer');
  assert.equal(f.calls[0].opts.method, 'GET');
});

test('an unknown IČO is not found; a failure is tried again next time', async () => {
  forgetAres();
  const f = fakeFetch([{ status: 404, body: {} }, new TypeError('Failed to fetch'), { status: 500, body: {} },
                       { status: 200, body: { nonsense: true } }, { status: 200, body: { ...SAMPLE, ico: '25596641' } }]);
  assert.deepEqual(await aresLookup('12345678', { fetchFn: f.fn }), { found: false });
  await assert.rejects(aresLookup('25596641', { fetchFn: f.fn }), /Failed to fetch/);
  await assert.rejects(aresLookup('25596641', { fetchFn: f.fn }), /500/);
  await assert.rejects(aresLookup('25596641', { fetchFn: f.fn }), /something else/);
  assert.equal((await aresLookup('25596641', { fetchFn: f.fn })).found, true);
  await assert.rejects(aresLookup('1234', { fetchFn: f.fn }), /not an IČO/);
  assert.equal(f.calls.length, 5);
});

test('an aborted page stops waiting', async () => {
  forgetAres();
  const stop = new AbortController();
  let release;
  const fn = () => new Promise((resolve) => { release = () => resolve({ status: 200, ok: true, json: async () => SAMPLE }); });
  const p = aresLookup('27074358', { fetchFn: fn, signal: stop.signal });
  stop.abort();
  await assert.rejects(p, (err) => err.name === 'AbortError');
  release();
});

test('the CSP lets the page reach ARES', () => {
  const html = readFileSync(new URL('../../../website/index.html', import.meta.url), 'utf8');
  const csp = /http-equiv="Content-Security-Policy" content="([^"]*)"/.exec(html)[1];
  const connect = csp.split(';').map((s) => s.trim()).find((s) => s.startsWith('connect-src'));
  assert.ok(connect.split(/\s+/).includes(new URL(ARES_API).origin));
});
