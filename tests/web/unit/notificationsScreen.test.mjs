// The notifications screen with the real strings and a stand-in server: what a
// reader under 18 sees. They read today's names and job titles, as everyone
// does, so a moderator's edit of an offending title, an operator's clean-up of
// a name or a switch to a private profile reaches them too; a notice the server
// wrote without the title stays without it (20261227000000_safety_highs.sql:
// a limited employer can't change the text of a job they applied to, and can't
// change its own name).
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { fakeDocument } from './fakedom.mjs';
import { setDocument } from '../../../website/js/core/dom.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, accessToken } from '../../../website/js/api/auth.js';
import { render } from '../../../website/js/screens/notifications.js';
import { loadStrings } from './helpers.mjs';

setDocument(fakeDocument());

const ME = '11111111-1111-4111-8111-111111111111';
const JOB = '22222222-2222-4222-8222-222222222222';
const BOSS = '33333333-3333-4333-8333-333333333333';
const YEAR = new Date().getFullYear();

const NOTICES = [
  { id: 'n1', user_id: ME, kind: 'application_status', title: 'Application accepted',
    body: '"Hlidani - piste na WhatsApp 777123456": accepted', link_id: JOB, actor_id: null, read: false,
    created_at: '2026-12-01T10:00:00Z' },
  { id: 'n2', user_id: ME, kind: 'message', title: 'New message from Napis mi na IG karel_77', body: 'Dobry den',
    link_id: null, actor_id: BOSS, read: false, created_at: '2026-12-01T11:00:00Z' },
  { id: 'n3', user_id: ME, kind: 'job', title: 'Pay changed', body: 'The pay for a job you applied to has changed.',
    link_id: JOB, actor_id: null, read: false, created_at: '2026-12-01T12:00:00Z' },
];

beforeEach(() => {
  globalThis.fetch = async (url) => {
    const u = new URL(String(url));
    const p = u.pathname.replace('/rest/v1/', '');
    const json = (body) => new Response(JSON.stringify(body), { status: 200 });
    if (p === 'notifications') return json(NOTICES);
    if (p === 'jobs') return json([{ id: JOB, title: 'Hlidani psa' }]);
    if (p === 'profiles' && (u.searchParams.get('id') || '').startsWith('in.')) {
      return json([{ id: BOSS, display_name: 'Karel N.' }]);
    }
    if (p === 'profiles') return json([{ id: ME, role: 'worker', display_name: 'Jana M.' }]);
    if (p === 'private_details') return json([{ user_id: ME, birth_year: YEAR - 15 }]);
    return json([]);
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'kid@example.com' } });
});

for (const lang of ['en', 'cs']) {
  test(`a reader under 18 sees today's job title and name, and a plain notice stays plain (${lang})`, async () => {
    useStrings(lang, loadStrings(lang));
    const page = await render({ signal: new AbortController().signal });
    const text = page.textContent;
    assert.ok(text.includes('Hlidani psa'), text);
    assert.ok(!text.includes('777123456'), text);
    assert.ok(text.includes('Karel N.'), text);
    assert.ok(!text.includes('karel_77'), text);
    // The pay notice without the title names no job, even with the job known.
    assert.equal(text.split('Hlidani psa').length - 1, 1, text);
  });
}
