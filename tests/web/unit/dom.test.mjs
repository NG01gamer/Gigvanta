import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fakeDocument } from './fakedom.mjs';
import { el, clear, mount, setDocument } from '../../../website/js/core/dom.js';

setDocument(fakeDocument());

test('el inserts text, never markup', () => {
  const p = el('p', {}, '<b>x</b>');
  assert.equal(p.textContent, '<b>x</b>');
  assert.equal(p.children.length, 0);
  const q = el('p', { text: '<img src=x onerror=alert(1)>' });
  assert.equal(q.textContent, '<img src=x onerror=alert(1)>');
  assert.equal(q.children.length, 0);
});

test('attrs refuses handlers and style', () => {
  assert.throws(() => el('a', { attrs: { onclick: 'x' } }));
  assert.throws(() => el('a', { attrs: { OnMouseOver: 'x' } }));
  assert.throws(() => el('a', { attrs: { style: 'x' } }));
  assert.throws(() => el('iframe', { attrs: { srcdoc: '<p>' } }));
});

test('script links are refused', () => {
  assert.throws(() => el('a', { attrs: { href: 'javascript:alert(1)' } }));
  assert.throws(() => el('a', { attrs: { href: ' JaVaScRiPt:alert(1)' } }));
  assert.equal(el('a', { attrs: { href: '#/jobs' } }).getAttribute('href'), '#/jobs');
});

test('el sets class, hidden, listeners and children', () => {
  const fn = () => {};
  const child = el('span', {}, 'b');
  const a = el('div', { class: 'x y', hidden: true, on: { click: fn }, attrs: { 'aria-label': 'L' } },
               'a', null, false, child, 3, ['c', 'd']);
  assert.equal(a.className, 'x y');
  assert.equal(a.hidden, true);
  assert.deepEqual(a.listeners.click, [fn]);
  assert.equal(a.getAttribute('aria-label'), 'L');
  assert.equal(a.textContent, 'ab3cd');
});

test('clear and mount replace the content', () => {
  const root = el('div', {}, el('p', {}, 'old'), 'text');
  clear(root);
  assert.equal(root.childNodes.length, 0);
  mount(root, el('p', {}, 'new'));
  mount(root, el('p', {}, 'newer'));
  assert.equal(root.textContent, 'newer');
});
