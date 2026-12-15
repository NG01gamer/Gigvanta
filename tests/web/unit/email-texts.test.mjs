// The notification emails' wording and look, kept in the database
// (private.email_texts and private.email_wrapper in the newest migration that
// defines them). Checked as text: no stack.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { assertFormalCzech } from './czech.mjs';
import { extractWrapper, wrapperSql } from '../../../supabase/tools/email_wrapper.mjs';

const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const read = (f) => readFileSync(f, 'utf8');
const load = (lang) => JSON.parse(read(`${ROOT}website/i18n/${lang}.json`));

/** The newest migration (by file name) that defines this function. */
function latest(fn) {
  const dir = `${ROOT}supabase/migrations/`;
  const files = readdirSync(dir).filter((f) => f.endsWith('.sql')).sort()
    .filter((f) => read(dir + f).includes(`create or replace function ${fn}`));
  assert.ok(files.length, `a migration defines ${fn}`);
  return read(dir + files[files.length - 1]);
}

const texts = JSON.parse(/\$texts\$([\s\S]*?)\$texts\$/.exec(latest('private.email_texts'))[1]);
const en = load('en'), cs = load('cs');
// A moderator's notices to the employer or author (kind `moderation`), emailed in the account group.
const MODERATION = ['jobEditedByModerator', 'jobRemovedByModerator', 'postRemovedByModerator', 'commentRemovedByModerator'];

test('every text in both languages, Czech formal', () => {
  for (const [k, v] of Object.entries(texts)) {
    assert.ok(v.cs && v.en, k);
    assertFormalCzech(v.cs, k);
    assert.equal(v.cs.includes('{job}'), v.en.includes('{job}'), k);
    assert.equal(v.cs.includes('{name}'), v.en.includes('{name}'), k);
    assert.equal(v.cs.includes('{n}'), v.en.includes('{n}'), k);
  }
  for (const k of Object.keys(texts).filter((k) => texts[k].en.includes('{job}'))) {
    const twin = texts[`${k.replace(/\.named$/, '')}.nojob`];
    assert.ok(twin, `${k} has a .nojob twin`);
    assert.doesNotMatch(twin.cs + twin.en, /\{(job|name)\}/, `${k}.nojob names nothing`);
  }
  for (const k of Object.keys(texts).filter((k) => texts[k].en.includes('{name}'))) {
    assert.match(k, /\.named$/, `${k}: a line with a name ends in .named`);
    const plain = texts[k.replace(/\.named$/, '')];
    assert.ok(plain && !(plain.cs + plain.en).includes('{name}'), `${k} has a line without the name`);
  }
  for (const k of ['preheader', ...Object.keys(texts).filter((k) => k.startsWith('subject.'))])
    assert.doesNotMatch(texts[k].cs + texts[k].en, /\{/, `${k} carries no name or title`);
});

test('every email has its subject, line, footer and button', () => {
  for (const k of ['subject.application', 'subject.accepted', 'subject.rejected', 'subject.cancelled', 'subject.closed',
    'subject.message', 'subject.verification', 'subject.restricted', 'subject.jobHidden', 'subject.many.applications',
    'subject.many.messages', 'subject.many.account', 'line.application', 'line.accepted', 'line.rejected',
    'line.cancelled', 'line.closed', 'line.removed', 'line.removedByModerator', 'line.message', 'line.verification', 'line.restricted',
    'line.jobHidden', 'preheader', 'more', 'button', 'orApp', 'safety', 'footer.why', 'footer.stop', 'footer.choose',
    'footer.privacy', 'footer.noreply', ...MODERATION.flatMap((m) => [`subject.${m}`, `line.${m}`])]) assert.ok(texts[k], k);
});

test('a moderator\'s notices name no post, comment, reason or person, and only an edited job', () => {
  assert.ok(texts['line.jobEditedByModerator'].en.includes('{job}'), 'the edited job is named as job_hidden names it');
  assert.ok(texts['line.jobEditedByModerator.nojob'], 'and has a line without it');
  for (const m of MODERATION) {
    const keys = Object.keys(texts).filter((k) => k === `line.${m}` || k.startsWith(`line.${m}.`) || k === `subject.${m}`);
    for (const k of keys) {
      const both = texts[k].cs + texts[k].en;
      if (k !== 'line.jobEditedByModerator') assert.doesNotMatch(both, /\{/, `${k} names nothing`);
      assert.doesNotMatch(both, /reason|důvod|„\{text\}|excerpt/i, `${k} carries no reason or text`);
      assert.match(texts[k].en, /Gigvanta moderator/, `${k} says a moderator did it`);
      assert.match(texts[k].cs, /^Moderace Gigvanty /, `${k} says moderation did it`);
    }
  }
  assert.deepEqual(texts['tag.moderation'], { cs: 'Moderace', en: 'Moderation' });
});

test('every group has a header label and every line a status tag, naming nobody', () => {
  for (const g of ['applications', 'messages', 'account', 'alerts']) assert.ok(texts[`label.${g}`], `label.${g}`);
  for (const k of ['application', 'accepted', 'rejected', 'cancelled', 'closed', 'message', 'verification', 'restricted', 'jobHidden',
    'moderation'])
    assert.ok(texts[`tag.${k}`], `tag.${k}`);
  for (const k of Object.keys(texts).filter((k) => /^(label|tag)\./.test(k))) {
    assert.doesNotMatch(texts[k].cs + texts[k].en, /[{}]/, `${k} carries no name or title`);
    assert.ok(texts[k].cs.length <= 20 && texts[k].en.length <= 20, `${k} is short`);
  }
  // Every line has its tag (a removed job's lines, by the employer or by a moderator, use tag.closed;
  // a moderator's notices to the employer or author tag.moderation, a decision on a first listing tag.listing).
  const TAG_OF = { removed: 'closed', removedByModerator: 'closed', listingApproved: 'listing', listingDeclined: 'listing', supportReply: 'support',
    supportReplyText: 'support', supportReplyAdmin: 'support',
    ...Object.fromEntries(MODERATION.map((m) => [m, 'moderation'])) };
  for (const k of Object.keys(texts).filter((k) => k.startsWith('line.'))) {
    const base = k.split('.')[1];
    assert.ok(texts[`tag.${TAG_OF[base] ?? base}`], `${k} has a tag`);
  }
});

test('the safety line is the chat note without its first sentence, said for the chat', () => {
  assert.equal(texts.safety.en, en['safety.note.minor'].replace("You're chatting with an adult. ", '').replace(' above.', ' in the chat.'));
  assert.equal(texts.safety.cs, cs['safety.note.minor'].replace('Píšete si s dospělým. ', '')
    .replace('použijte Nahlásit nebo Zablokovat výše.', 'použijte v chatu Nahlásit nebo Zablokovat.'));
});

test('the email wrapper is still the account emails\' wrapper', () => {
  const block = /-- generated by node supabase\/tools\/email_wrapper\.mjs\n([\s\S]*?)-- end of generated part/.exec(latest('private.email_wrapper'))[1];
  assert.equal(block, wrapperSql(extractWrapper(read(`${ROOT}supabase/templates/confirmation.html`))));
});

test('the wrapper keeps the template\'s look and leaves room for the email', () => {
  const { head, footOpen, footClose } = extractWrapper(read(`${ROOT}supabase/templates/confirmation.html`));
  assert.match(head, /^<!doctype html>/);
  assert.match(head, /<title>\{\{title\}\}<\/title>/);
  assert.match(head, />\{\{preheader\}\}&nbsp;&zwnj;/);
  assert.match(head, /<td class="gv-label"[^>]*>\{\{label\}\}<\/td>\n/);
  assert.match(head, /<tr><td class="gv-card"[^\n]*\n<table role="presentation" width="100%"[^\n]*\n$/);
  assert.match(footOpen, /^<\/table>\n<\/td><\/tr>\n<tr><td class="gv-foot gv-pad"[^\n]*\n$/);
  assert.match(footClose, /^<p [^\n]*Začněte v malém\. Dojděte dál\.[^\n]*Start small\. Go further\.[^\n]*\n<\/td><\/tr>\n[\s\S]*<\/html>\n$/);
  for (const part of [head, footOpen, footClose]) assert.doesNotMatch(part, /\{\{ \./, 'no template variable is left');
});

test('a decision on a first listing names neither the job nor the reason (20261229000100_listing_review.sql)', () => {
  for (const k of ['subject.listingApproved', 'subject.listingDeclined', 'line.listingApproved', 'line.listingDeclined']) {
    assert.ok(texts[k], k);
    assert.doesNotMatch(texts[k].cs + texts[k].en, /\{/, `${k} names nothing`);
  }
  assert.ok(texts['tag.listing']);
});

test('a reply from support says only that a reply came (20261229000200_support.sql)', () => {
  for (const k of ['subject.supportReply', 'line.supportReply']) {
    assert.ok(texts[k], k);
    assert.doesNotMatch(texts[k].cs + texts[k].en, /\{/, `${k} names nothing`);
  }
  assert.ok(texts['tag.support']);
});
