// The optional voice-over: off by default, the official ElevenLabs API when on.
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { loadFacts } from '../check/lib.mjs';
import { buildConcept, libraryHook } from '../src/story.mjs';
import { resetTtsBudget, ttsProvider, voiceOver } from '../render/tts.mjs';
import { fakeFetch } from './helpers.mjs';

const facts = loadFacts();
const concept = buildConcept(facts, { template: 'feature15', lang: 'cs', hook: libraryHook(facts, 'saved-later', 'cs') });
const ENV = { MARKETING_TTS: 'elevenlabs', ELEVENLABS_API_KEY: 'el-key-secret', ELEVENLABS_VOICE_ID: 'voice123' };

test('voice-over is off unless a provider and its key are set', async () => {
  assert.equal(ttsProvider({}), null);
  assert.equal(ttsProvider({ MARKETING_TTS: 'elevenlabs' }), null);
  assert.equal(ttsProvider({ ELEVENLABS_API_KEY: 'x', ELEVENLABS_VOICE_ID: 'v' }), null);
  assert.equal(ttsProvider({ MARKETING_TTS: 'made-up', ELEVENLABS_API_KEY: 'x' }), null);
  const f = fakeFetch([]);
  assert.deepEqual(await voiceOver(concept, { env: {}, fetchImpl: f }), []);
  assert.equal(f.requests.length, 0);
});

test('with ElevenLabs on, each caption window is read aloud and placed in its window', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gv-tts-'));
  const mp3 = path.join(dir, 'tone.mp3');
  execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1', '-c:a', 'libmp3lame', mp3]);
  const audio = fs.readFileSync(mp3);
  const f = fakeFetch([['POST', /api\.elevenlabs\.io\/v1\/text-to-speech\/voice123\?output_format=mp3_44100_128$/, { body: '' }]]);
  const fetchImpl = async (url, init) => { await f(url, init); return new Response(audio, { status: 200, headers: { 'content-type': 'audio/mpeg' } }); };
  resetTtsBudget();
  const clips = await voiceOver(concept, { env: ENV, fetchImpl, publicDir: dir });
  assert.equal(clips.length, 4);
  assert.deepEqual(clips.map((c) => c.from), [4, 70, 190, 364]);
  assert.ok(clips.every((c) => fs.existsSync(path.join(dir, c.file))));
  const req = f.requests[0];
  assert.equal(req.headers['xi-api-key'], 'el-key-secret');
  const body = JSON.parse(req.body);
  assert.equal(body.text, 'Líbí se vám nabídka? Uložte si ji.');
  assert.equal(body.model_id, 'eleven_multilingual_v2');
  // Multilingual v2 takes the language from the text; ElevenLabs refuses language_code for it.
  assert.ok(!('language_code' in body), 'no language_code for eleven_multilingual_v2');
  assert.match(JSON.parse(f.requests[3].body).text, /^Najít práci: gigvanta\.eu$/);
  // The same lines again come from the cache: no new calls.
  await voiceOver(concept, { env: ENV, fetchImpl, publicDir: dir });
  assert.equal(f.requests.length, 4);
});

test('a provider error means no voice-over, not a broken ad', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gv-tts-'));
  const failing = async () => new Response('{"detail":"quota_exceeded"}', { status: 401 });
  const logs = [];
  resetTtsBudget();
  assert.deepEqual(await voiceOver(concept, { env: ENV, fetchImpl: failing, publicDir: dir, log: (m) => logs.push(m) }), []);
  assert.ok(!logs.join(' ').includes('el-key-secret'));
});
