// sniffType(bytes): what a file really is, from its first bytes only. The name,
// the extension and the type the browser reports are never trusted.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { sniffType, MAX_BYTES, extensionFor } from '../../../website/js/core/fileCheck.js';

const bytes = (...xs) => new Uint8Array(xs.flatMap((x) => (typeof x === 'string' ? [...x].map((c) => c.charCodeAt(0)) : [x])));

test('real headers give their type', () => {
  assert.equal(sniffType(bytes(0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10, 'JFIF')), 'image/jpeg');
  assert.equal(sniffType(bytes(0xFF, 0xD8, 0xFF, 0xE1)), 'image/jpeg');
  assert.equal(sniffType(bytes(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D)), 'image/png');
  assert.equal(sniffType(bytes('%PDF-1.7\n')), 'application/pdf');
});

test('anything else is null, including html, svg and gif', () => {
  for (const b of [bytes('<html><body>'), bytes('<!DOCTYPE html>'), bytes('<svg xmlns="http://www.w3.org/2000/svg">'),
    bytes('<?xml version="1.0"?><svg'), bytes('GIF89a'), bytes('GIF87a'), new Uint8Array(0),
    bytes(0xFF, 0xD8), bytes(0x89, 0x50, 0x4E, 0x47), bytes('%PDF'), bytes(' %PDF-1.4'), bytes('RIFF....WEBP')]) {
    assert.equal(sniffType(b), null, JSON.stringify([...b]));
  }
});

test('takes an ArrayBuffer too, and nothing that is not bytes', () => {
  assert.equal(sniffType(bytes('%PDF-1.4').buffer), 'application/pdf');
  assert.equal(sniffType(null), null);
  assert.equal(sniffType('%PDF-1.4'), null);
  assert.equal(sniffType([0xFF, 0xD8, 0xFF]), null);
});

test('the size limit and the file name ending for each type', () => {
  assert.equal(MAX_BYTES, 8 * 1024 * 1024);
  assert.equal(extensionFor('image/jpeg'), 'jpg');
  assert.equal(extensionFor('image/png'), 'png');
  assert.equal(extensionFor('application/pdf'), 'pdf');
  assert.equal(extensionFor('image/gif'), null);
});
