// A poster (a still, PNG): the hook as the headline, one fact under it, a real
// screen of the site in the phone frame with the part that matters ringed, the
// logo, the call to action and gigvanta.eu. 1080 x 1080 or 1080 x 1920.
import React from 'react';
import { AbsoluteFill, Img, staticFile } from 'remotion';
import { C, CHEVRON_PATH, FONT_DISPLAY, FONT_BODY } from '../brand';
import { Logo, type Box, type Manifest } from '../components/parts';
import facts from '../facts.json';
import { SIZES, fitSize, keepLastTwo } from './specs.mjs';
import { line, type Concept, type Line, type StillFormat } from './types';

export type PosterProps = { concept: Concept; format: StillFormat; manifest: Manifest };

/** Keeps the last two words together, so no line ends with one word alone. */
export const noOrphan = (text: string) => text.replace(/ (\S+)$/, '\u00a0$1');

const Headline: React.FC<{ l: Line; size: number; width: number }> = ({ l, size, width }) => {
  const accent = new Set((l.accent || '').split(' ').filter(Boolean));
  const words = l.text.split(' ');
  const fontSize = fitSize(l.text, size, width);
  // The last two words stay together only where they fit side by side.
  const glue = keepLastTwo(l.text, fontSize, width) ? '\u00a0' : ' ';
  return (
    <div style={{ fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize, lineHeight: 1.04, letterSpacing: '-0.025em', color: C.text }}>
      {words.map((w, i) => <span key={i} style={{ color: accent.has(w) ? C.lime : C.text }}>{i === 0 ? '' : i === words.length - 1 ? glue : ' '}{w}</span>)}
    </div>
  );
};

/** The screen a poster shows and the box it rings, in the screen's CSS px. */
function shotFor(concept: Concept, manifest: Manifest) {
  const name = concept.screens[0];
  const shot = manifest.shots[`${concept.lang}-${name}`];
  const feature = concept.feature ? (facts.features as Record<string, { ring?: string[]; scrollTo?: string[] }>)[concept.feature] : null;
  const ringKey = feature && feature.ring && feature.ring[0] === name ? feature.ring[1]
    : name === 'phone-applicants-new' ? 'accept' : name === 'phone-jobs' ? 'firstCard' : name === 'phone-search-dialog' ? 'confirm' : null;
  const ring: Box = ringKey ? shot.boxes[ringKey] : null;
  let scroll = 0;
  if (shot.full && ring) scroll = Math.min(Math.max(0, (shot.height || 844) - 844), Math.max(0, ring.y - 150));
  return { shot, ring, scroll };
}

/** The phone frame around a screen `width` wide: its bezel and its outer size. */
const phoneFrame = (width: number) => {
  const bez = Math.round(width * 0.035);
  return { bez, w: width + bez * 2, h: (844 * width) / 390 + bez * 2 };
};

const PhoneStill: React.FC<{ concept: Concept; manifest: Manifest; width: number }> = ({ concept, manifest, width }) => {
  const { shot, ring, scroll } = shotFor(concept, manifest);
  const vw = 390, vh = 844, k = width / vw, { bez } = phoneFrame(width);
  return (
    <div style={{ width: width + bez * 2, height: vh * k + bez * 2, borderRadius: 64 * k + bez, background: C.bezel, padding: bez,
      boxShadow: `0 0 0 2px ${C.line}, 0 40px 120px -40px rgba(0,0,0,.8)` }}>
      <div style={{ width, height: vh * k, borderRadius: 56 * k, overflow: 'hidden', position: 'relative', background: C.ink }}>
        <div style={{ width: vw, height: vh, transform: `scale(${k})`, transformOrigin: '0 0', position: 'absolute', overflow: 'hidden' }}>
          <Img src={staticFile(`footage/${shot.file}`)} style={{ width: vw, height: shot.full ? (shot.height || vh) : vh, transform: `translateY(${-scroll}px)`, display: 'block' }} />
          {shot.full && shot.chrome?.header?.box && <Img src={staticFile(`footage/${shot.chrome.header.file}`)} style={{ position: 'absolute', left: 0, top: 0, width: shot.chrome.header.box.w, height: shot.chrome.header.box.h }} />}
          {shot.full && shot.chrome?.bottom?.box && <Img src={staticFile(`footage/${shot.chrome.bottom.file}`)} style={{ position: 'absolute', left: 0, top: vh - shot.chrome.bottom.box.h, width: shot.chrome.bottom.box.w, height: shot.chrome.bottom.box.h }} />}
          {ring && <div style={{ position: 'absolute', left: ring.x - 6, top: ring.y - 6 - scroll, width: ring.w + 12, height: ring.h + 12, border: `3px solid ${C.lime}`,
            borderRadius: 14, boxShadow: '0 0 0 6px rgba(197,246,83,.18)' }} />}
        </div>
      </div>
    </div>
  );
};

const Cta: React.FC<{ concept: Concept; size: number }> = ({ concept, size }) => (
  <div style={{ display: 'flex', alignItems: 'center', gap: size * 0.5 }}>
    <div style={{ background: C.lime, color: C.ink, fontFamily: FONT_BODY, fontWeight: 600, fontSize: size, padding: `${size * 0.45}px ${size * 0.95}px`, borderRadius: 999 }}>{line(concept, 'cta').text}</div>
    <div style={{ color: C.text, fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: size * 1.12 }}>{concept.url}</div>
  </div>
);

export const Poster: React.FC<PosterProps> = ({ concept, format, manifest }) => {
  const { w, h } = SIZES[format];
  const vertical = format === 'static-vertical';
  const [a, b] = concept.hook.lines;
  const note = <div style={{ fontFamily: FONT_BODY, fontSize: vertical ? 22 : 18, color: C.muted }}>{line(concept, 'sample').text}</div>;
  // A large outline of the logo's chevrons behind everything.
  const chevrons = (
    <svg width={h * 0.9} height={h * 0.9} viewBox="0 0 512 512" style={{ position: 'absolute', right: -h * 0.32, top: vertical ? h * 0.3 : -h * 0.1, opacity: 0.5 }}>
      <path d={CHEVRON_PATH} fill="none" stroke={C.line} strokeWidth={3} />
    </svg>
  );
  if (vertical) {
    // The phone, then the sample-data note just under its frame, then the call to action.
    const phone = { width: 440, top: 700 };
    const frame = phoneFrame(phone.width);
    return (
      <AbsoluteFill style={{ background: C.ink, overflow: 'hidden' }}>
        {chevrons}
        <div style={{ position: 'absolute', left: 72, top: 84 }}><Logo size={76} /></div>
        <div style={{ position: 'absolute', left: 72, top: 236, width: w - 144 }}>
          <Headline l={a} size={104} width={w - 144} />
          <Headline l={b} size={104} width={w - 144} />
          <div style={{ marginTop: 28, fontFamily: FONT_BODY, fontWeight: 500, fontSize: 40, lineHeight: 1.3, color: C.muted }}>{noOrphan(line(concept, 'line').text)}</div>
        </div>
        <div style={{ position: 'absolute', left: (w - frame.w) / 2, top: phone.top }}><PhoneStill concept={concept} manifest={manifest} width={phone.width} /></div>
        <div style={{ position: 'absolute', left: 0, width: w, top: Math.round(phone.top + frame.h + 22), display: 'flex', justifyContent: 'center' }}>{note}</div>
        <div style={{ position: 'absolute', left: 0, width: w, top: 1770, display: 'flex', justifyContent: 'center' }}><Cta concept={concept} size={40} /></div>
      </AbsoluteFill>
    );
  }
  return (
    <AbsoluteFill style={{ background: C.ink, overflow: 'hidden' }}>
      {chevrons}
      <div style={{ position: 'absolute', left: 64, top: 64 }}><Logo size={60} /></div>
      <div style={{ position: 'absolute', left: 64, top: 196, width: 560 }}>
        <Headline l={a} size={72} width={560} />
        <Headline l={b} size={72} width={560} />
        <div style={{ marginTop: 24, fontFamily: FONT_BODY, fontWeight: 500, fontSize: 32, lineHeight: 1.3, color: C.muted }}>{noOrphan(line(concept, 'line').text)}</div>
      </div>
      <div style={{ position: 'absolute', left: 64, top: 930 }}><Cta concept={concept} size={32} /></div>
      <div style={{ position: 'absolute', left: 676, top: 120 }}><PhoneStill concept={concept} manifest={manifest} width={330} /></div>
      <div style={{ position: 'absolute', left: 640, width: 400, top: 900, textAlign: 'center' }}>{note}</div>
    </AbsoluteFill>
  );
};
