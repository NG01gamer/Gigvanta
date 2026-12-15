// Help and support (#/support, 20261229000200_support.sql): the form's checks match
// the server's hints, the notice of a reply opens the support page, the refusals
// have sentences, and the log names what staff did. No page points to public GitHub
// issues for questions.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { fakeDocument } from './fakedom.mjs';
import { setDocument } from '../../../website/js/core/dom.js';
import { useStrings, t } from '../../../website/js/core/i18n.js';
import { errorMessage, HINTS } from '../../../website/js/core/refusals.js';
import { notificationText, hrefFor } from '../../../website/js/core/notifText.js';
import { parseRoute, href } from '../../../website/js/core/router.js';
import { supportProblem, mailtoFor, SUPPORT_TOPICS } from '../../../website/js/api/support.js';
import { topicFrom, requestItem } from '../../../website/js/screens/support.js';
import { logAction } from '../../../website/js/screens/moderation.js';
import { render as privacy } from '../../../website/js/screens/privacy.js';

setDocument(fakeDocument());
const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const load = (lang) => JSON.parse(readFileSync(`${ROOT}website/i18n/${lang}.json`, 'utf8'));
const strings = { en: load('en'), cs: load('cs') };
const MIGRATION = readFileSync(`${ROOT}supabase/migrations/20261229000200_support.sql`, 'utf8');
const MSG = 'Dobrý den, potřebuji pomoc se svým účtem.';

test('the form refuses what the server refuses, with the same hints', () => {
  assert.deepEqual(supportProblem({ topic: '', message: MSG, email: 'a@b.cz' }), { field: 'topic', key: 'refusal.support_topic' });
  assert.deepEqual(supportProblem({ topic: 'billing', message: MSG, signedIn: true }).key, 'refusal.support_topic');
  assert.equal(supportProblem({ topic: 'account', message: '   krátké   ', signedIn: true }).key, 'refusal.support_message_short');
  assert.equal(supportProblem({ topic: 'account', message: 'x'.repeat(4001), signedIn: true }).key, 'refusal.support_message_long');
  assert.equal(supportProblem({ topic: 'account', message: MSG, email: 'nope' }).key, 'refusal.support_email');
  assert.equal(supportProblem({ topic: 'account', message: MSG, email: '' }).field, 'email');
  assert.equal(supportProblem({ topic: 'account', message: MSG, email: 'a@b.cz' }), null);
  assert.equal(supportProblem({ topic: 'safety', message: MSG, signedIn: true }), null, 'signed in, no email is needed');
  // The topics are the server's.
  assert.match(MIGRATION, new RegExp(`topic in \\(${SUPPORT_TOPICS.map((x) => `'${x}'`).join(', ')}\\)`));
  for (const h of ['support_topic', 'support_message_short', 'support_message_long', 'support_email', 'support_bot_check',
    'support_reply_empty', 'support_no_account', 'support_reply_limit', 'support_done']) {
    assert.ok(MIGRATION.includes(`hint = '${h}'`), `the server raises ${h}`);
    assert.ok(HINTS.includes(h), h);
    for (const lang of ['en', 'cs']) assert.ok(strings[lang][`refusal.${h}`], `${lang} refusal.${h}`);
  }
});

test('a topic can be picked by the link, and the route exists', () => {
  assert.equal(topicFrom(new URLSearchParams('topic=privacy')), 'privacy');
  assert.equal(topicFrom(new URLSearchParams('topic=nonsense')), '');
  assert.equal(parseRoute('#/support').name, 'support');
  assert.equal(href('support', {}, { topic: 'account' }), '#/support?topic=account');
  assert.equal(parseRoute('#/moderation/support').params.section, 'support');
});

test('the rate limit and the refusals read as sentences', () => {
  useStrings('en', strings.en);
  assert.deepEqual(errorMessage({ status: 429, hint: 'rate_limit', details: 'support' }, 'support'), { key: 'refusal.support_rate_limit' });
  assert.deepEqual(errorMessage({ status: 400, hint: 'support_bot_check' }, 'support'), { key: 'refusal.support_bot_check' });
  assert.deepEqual(errorMessage({ status: 429, hint: 'support_reply_limit', details: 'support' }, 'moderation'),
    { key: 'refusal.support_reply_limit' });
  assert.deepEqual(errorMessage({ status: 400, hint: 'support_done' }, 'moderation'), { key: 'refusal.support_done' });
  assert.deepEqual(errorMessage({ status: 500 }, 'support'), { key: 'error.support' });
});

test('a reply arrives as a notice that opens the support page, in both languages', () => {
  const n = { kind: 'support', title: 'Reply from Gigvanta support', body: 'Dobrý den, účet je v pořádku.',
              link_id: '3f2504e0-4f89-11d3-9a0c-0305e82c3301' };
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const out = notificationText(n);
    assert.equal(out.title, strings[lang]['notif.support.reply.title']);
    assert.equal(out.body, n.body);
    assert.equal(out.href, '#/support');
  }
  assert.equal(hrefFor({ kind: 'support', link_id: null }, null), '#/support');
});

test('the mailto link answers a signed-out sender from staff\'s own mail', () => {
  assert.equal(mailtoFor('jana.n@example.com', 'Gigvanta support'), 'mailto:jana.n@example.com?subject=Gigvanta%20support');
  assert.equal(mailtoFor('a+b@x.cz?cc=evil@x.cz', 'S'), 'mailto:a%2Bb@x.cz%3Fcc%3Devil@x.cz?subject=S',
    'the address can\'t add headers');
});

test('the log names what staff did, never the text', () => {
  useStrings('en', strings.en);
  assert.equal(logAction({ action: 'support', decision: 'reply' }), strings.en['mod.log.support.reply']);
  assert.equal(logAction({ action: 'support', decision: 'done' }), strings.en['mod.log.support.done']);
  assert.equal(logAction({ action: 'support', decision: 'reopen' }), strings.en['mod.log.support.reopen']);
  assert.ok(strings.en['mod.kind.support'] && strings.cs['mod.kind.support']);
});

test('the person\'s own request shows its replies, signed "Gigvanta support"', () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const node = requestItem({ id: 'x', topic: 'privacy', message: MSG, state: 'new', created_at: '2026-12-14T10:00:00Z',
                               replies: [{ body: 'Pošleme vám je.', created_at: '2026-12-14T11:00:00Z' }] });
    const text = node.textContent;
    assert.ok(text.includes(t('support.topic.privacy')) && text.includes(MSG) && text.includes('Pošleme vám je.'));
    assert.ok(text.includes(t('support.mine.reply')) && text.includes(t('support.mine.open')));
    const none = requestItem({ id: 'y', topic: 'other', message: MSG, state: 'done', created_at: '2026-12-14T10:00:00Z', replies: [] });
    assert.ok(none.textContent.includes(t('support.mine.noReply')) && none.textContent.includes(t('support.mine.done')));
  }
});

function links(node, out = []) {
  if (node.tagName && String(node.tagName).toLowerCase() === 'a') out.push(node.getAttribute('href'));
  for (const c of node.children || []) links(c, out);
  return out;
}

test('the privacy page sends questions to the support page, never to GitHub issues', async () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, strings[lang]);
    const page = await privacy();
    const hrefs = links(page);
    assert.ok(hrefs.includes('#/support?topic=privacy'), hrefs.join(' '));
    assert.ok(!hrefs.some((h) => /github\.com/.test(h)), 'no GitHub link');
    assert.ok(page.textContent.includes(strings[lang]['privacy.support.title']));
    assert.doesNotMatch(strings[lang]['privacy.contact.body'].join(' '), /GitHub|issue/i);
  }
});

test('no text tells people to ask questions in public: suspension texts point to the support page', () => {
  for (const lang of ['en', 'cs']) {
    for (const k of ['refusal.suspended', 'auth.err.suspended', 'notif.account_suspended.contactSite']) {
      assert.match(strings[lang][k], /gigvanta\.eu\/#\/support/, `${lang} ${k}`);
    }
    for (const [k, v] of Object.entries(strings[lang])) {
      if (k.startsWith('mkt.') || k.startsWith('support.codeBugs')) continue;
      assert.doesNotMatch(typeof v === 'string' ? v : JSON.stringify(v), /GitHub[^.]*issue|issue[^.]*GitHub/i, `${lang} ${k}`);
    }
  }
});

test('a reply to a suspended account reads as any reply on the website', () => {
  for (const title of ['Reply from Gigvanta support by email', 'Reply from Gigvanta support, an admin writes']) {
    const n = { kind: 'support', title, body: 'Dobrý den, účet je pozastavený.', link_id: null };
    for (const lang of ['en', 'cs']) {
      useStrings(lang, strings[lang]);
      const out = notificationText(n);
      assert.equal(out.title, strings[lang]['notif.support.reply.title']);
      assert.equal(out.body, n.body);
      assert.equal(out.href, '#/support');
    }
  }
});
