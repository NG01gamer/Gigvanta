// Optional voice-over: the ad's own caption lines read aloud by a speech
// service. OFF unless MARKETING_TTS names a provider AND that provider's key is
// set; otherwise voiceOver() returns no clips and the ad has music only. It
// never makes up audio: no key, no voice.
//
// Provider implemented: ElevenLabs (official HTTP API, the Multilingual v2
// model, which speaks Czech and English and takes the language from the text;
// it refuses a language_code, which only the v2.5 Flash and Turbo models take).
//   MARKETING_TTS=elevenlabs  ELEVENLABS_API_KEY=...  ELEVENLABS_VOICE_ID=<a voice from your ElevenLabs library>
//   MARKETING_TTS_MAX_CHARS   characters per run, at most (default 1500): a cost cap.
//
// Another provider plugs in by adding an entry to PROVIDERS: a function
// (text, lang, env, fetch) -> Buffer of MP3 audio, and the env keys it needs.
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { FPS } from '../src/templates/specs.mjs';
import { voiceLines } from '../src/story.mjs';

const PUBLIC = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'public');

export const PROVIDERS = {
  elevenlabs: {
    needs: ['ELEVENLABS_API_KEY', 'ELEVENLABS_VOICE_ID'],
    async speak(text, lang, env, fetchImpl) {
      const voice = encodeURIComponent(env.ELEVENLABS_VOICE_ID);
      const r = await fetchImpl(`https://api.elevenlabs.io/v1/text-to-speech/${voice}?output_format=mp3_44100_128`, {
        method: 'POST',
        headers: { 'xi-api-key': env.ELEVENLABS_API_KEY, 'Content-Type': 'application/json', Accept: 'audio/mpeg' },
        body: JSON.stringify({ text, model_id: 'eleven_multilingual_v2' }),
      });
      if (!r.ok) throw new Error(`ElevenLabs answered ${r.status}`);
      return Buffer.from(await r.arrayBuffer());
    },
  },
};

/** The provider to use, or null when voice-over is off (the default). */
export function ttsProvider(env = process.env) {
  const name = (env.MARKETING_TTS || '').trim().toLowerCase();
  const p = PROVIDERS[name];
  if (!p || p.needs.some((k) => !env[k])) return null;
  return { name, ...p };
}

let spent = 0;
export function resetTtsBudget() { spent = 0; }

const seconds = (file) => Number(execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', file]).toString());

/**
 * voiceOver(concept) -> [{from, file}] clips in public/voice for the
 * composition, one per caption window, each fitted inside its window (sped up
 * by at most 25 %, else left out). [] when voice-over is off or anything fails.
 */
export async function voiceOver(concept, { env = process.env, fetchImpl = fetch, log = () => {}, publicDir = PUBLIC } = {}) {
  const provider = ttsProvider(env);
  if (!provider) return [];
  const cap = Number(env.MARKETING_TTS_MAX_CHARS || 1500);
  const dir = path.join(publicDir, 'voice');
  fs.mkdirSync(dir, { recursive: true });
  const clips = [];
  try {
    for (const cue of voiceLines(concept)) {
      const text = cue.text.trim();
      if (!text) continue;
      const key = createHash('sha256').update(`${provider.name}\n${env.ELEVENLABS_VOICE_ID || ''}\n${concept.lang}\n${text}`).digest('hex').slice(0, 24);
      const file = path.join(dir, `${key}.mp3`);
      if (!fs.existsSync(file)) {
        if (spent + text.length > cap) { log(`voice-over: the ${cap}-character cap is reached; the rest has music only`); break; }
        spent += text.length;
        fs.writeFileSync(file, await provider.speak(text, concept.lang, env, fetchImpl));
      }
      const room = (cue.until - cue.from - 8) / FPS;
      let use = file;
      const len = seconds(file);
      if (len > room) {
        const tempo = len / room;
        if (tempo > 1.25) { log(`voice-over: "${text}" is too long for its ${room.toFixed(1)} s, left out`); continue; }
        use = file.replace(/\.mp3$/, `-x${tempo.toFixed(2)}.mp3`);
        if (!fs.existsSync(use)) execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-i', file, '-filter:a', `atempo=${tempo.toFixed(3)}`, use]);
      }
      clips.push({ from: cue.from + 4, file: `voice/${path.basename(use)}` });
    }
  } catch (e) {
    log(`voice-over off for this ad: ${e.message}`);
    return [];
  }
  return clips;
}
