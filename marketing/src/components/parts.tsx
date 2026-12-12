import React from 'react';
import { AbsoluteFill, Img, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig, Easing } from 'remotion';
import { C, CHEVRON_PATH, FONT_DISPLAY } from '../brand';
import type { Line } from '../templates/types';
import { fitSize } from '../templates/specs.mjs';

export type Box = { x: number; y: number; w: number; h: number } | null | undefined;
export type Chrome = { file: string; box: Box };
export type Shot = { file: string; full: boolean; height: number | null; boxes: Record<string, Box>; chrome?: { header?: Chrome; bottom?: Chrome } };
export type Manifest = { phone: { w: number; h: number }; desktop: { w: number; h: number }; shots: Record<string, Shot> };

const ease = Easing.bezier(0.2, 0.7, 0.2, 1);

/** A caption whose words rise in one after another; the accent words are lime. */
export const Caption: React.FC<{ line: Line; from: number; size: number; width: number; align?: 'left' | 'center'; out?: number }> = ({ line, from, size, width, align = 'center', out }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const words = line.text.split(' ');
  const accent = new Set((line.accent || '').split(' ').filter(Boolean));
  const leave = out === undefined ? 1 : interpolate(frame, [out - 8, out], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  // A long word (Czech has many) makes the whole line smaller rather than run off the frame.
  size = fitSize(line.text, size, width);
  return (
    <div style={{ width, fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: size, lineHeight: 1.06, letterSpacing: '-0.02em',
      color: C.text, textAlign: align, display: 'flex', flexWrap: 'wrap', justifyContent: align === 'center' ? 'center' : 'flex-start',
      columnGap: size * 0.24, opacity: leave }}>
      {words.map((w, i) => {
        const s = spring({ frame: frame - from - i * 3, fps, config: { damping: 16, stiffness: 180, mass: 0.6 } });
        return (
          <span key={i} style={{ display: 'inline-block', overflow: 'hidden', paddingBottom: size * 0.08 }}>
            <span style={{ display: 'inline-block', transform: `translateY(${(1 - s) * 105}%)`, color: accent.has(w) ? C.lime : C.text }}>{w}</span>
          </span>
        );
      })}
    </div>
  );
};

/** Plain text that fades and lifts in. */
export const Sub: React.FC<{ text: string; from: number; size: number; width: number; align?: 'left' | 'center'; color?: string; out?: number }> = ({ text, from, size, width, align = 'center', color = C.muted, out }) => {
  const frame = useCurrentFrame();
  const p = interpolate(frame, [from, from + 12], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease });
  const leave = out === undefined ? 1 : interpolate(frame, [out - 8, out], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  return <div style={{ width, fontFamily: 'Inter, sans-serif', fontWeight: 500, fontSize: size, lineHeight: 1.35, color, textAlign: align,
    opacity: p * leave, transform: `translateY(${(1 - p) * 16}px)` }}>{text}</div>;
};

/** One screen of the site inside a device: a still or a frame sequence, scrolled by `scroll` CSS px. */
export type Screen = { frames: string[]; from: number; until: number; fps?: number; scroll?: [number, number, number, number]; full?: boolean; height?: number | null;
  chrome?: { header?: Chrome; bottom?: Chrome };
  enter?: 'cut' | 'slide' | 'fade'; zoom?: [number, number, number, number, number] };

const ScreenLayer: React.FC<{ s: Screen; vw: number; vh: number }> = ({ s, vw, vh }) => {
  const frame = useCurrentFrame();
  if (frame < s.from - 12 || frame >= s.until + 1) return null;
  const idx = s.frames.length > 1 ? Math.min(s.frames.length - 1, Math.max(0, Math.floor((frame - s.from) / (s.fps || 6)))) : 0;
  const scroll = s.scroll ? interpolate(frame, [s.scroll[0], s.scroll[1]], [s.scroll[2], s.scroll[3]], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.inOut(Easing.cubic) }) : 0;
  const enter = s.enter || 'cut';
  const p = interpolate(frame, [s.from, s.from + 10], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease });
  const visible = enter === 'cut' ? (frame >= s.from ? 1 : 0) : 1;
  const tx = enter === 'slide' ? (1 - p) * vw : 0;
  const op = enter === 'fade' ? p : visible;
  if (frame < s.from && enter === 'cut') return null;
  const z = s.zoom ? interpolate(frame, [s.zoom[0], s.zoom[1]], [1, s.zoom[2]], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.inOut(Easing.cubic) }) : 1;
  const origin = s.zoom ? `${s.zoom[3]}px ${s.zoom[4]}px` : 'center';
  return (
    <AbsoluteFill style={{ transform: `translateX(${tx}px) scale(${z})`, transformOrigin: origin, opacity: op, background: C.ink, overflow: 'hidden' }}>
      <Img src={staticFile(`footage/${s.frames[idx]}`)} style={{ width: vw, height: s.full ? (s.height || vh) : vh, transform: `translateY(${-scroll}px)`, display: 'block' }} />
      {s.chrome?.header?.box && <Img src={staticFile(`footage/${s.chrome.header.file}`)} style={{ position: 'absolute', left: s.chrome.header.box.x, top: 0, width: s.chrome.header.box.w, height: s.chrome.header.box.h }} />}
      {s.chrome?.bottom?.box && <Img src={staticFile(`footage/${s.chrome.bottom.file}`)} style={{ position: 'absolute', left: s.chrome.bottom.box.x, top: vh - s.chrome.bottom.box.h, width: s.chrome.bottom.box.w, height: s.chrome.bottom.box.h }} />}
    </AbsoluteFill>
  );
};

/** A lime ring around a box on the screen, drawn in the screen's CSS px. */
export const Ring: React.FC<{ box: Box; from: number; until: number; scroll?: number }> = ({ box, from, until, scroll = 0 }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  if (!box || frame < from || frame > until) return null;
  const s = spring({ frame: frame - from, fps, config: { damping: 14, stiffness: 160 } });
  const out = interpolate(frame, [until - 6, until], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  const pad = 6;
  return <div style={{ position: 'absolute', left: box.x - pad, top: box.y - pad - scroll, width: box.w + pad * 2, height: box.h + pad * 2,
    border: `3px solid ${C.lime}`, borderRadius: 14, opacity: out * s, transform: `scale(${1.08 - 0.08 * s})`, boxShadow: `0 0 0 6px rgba(197,246,83,.18)` }} />;
};

/** A touch: a dot that presses in and a ring that spreads, at the centre of a box. */
export const Tap: React.FC<{ box: Box; at: number }> = ({ box, at }) => {
  const frame = useCurrentFrame();
  if (!box || frame < at - 8 || frame > at + 18) return null;
  const cx = box.x + box.w / 2, cy = box.y + box.h / 2;
  const down = interpolate(frame, [at - 8, at, at + 6], [0, 1, 0.9], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  const ring = interpolate(frame, [at, at + 18], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease });
  const fade = interpolate(frame, [at + 8, at + 18], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  return (
    <>
      <div style={{ position: 'absolute', left: cx - 22, top: cy - 22, width: 44, height: 44, borderRadius: 22, background: 'rgba(242,243,236,.55)',
        border: '2px solid rgba(17,19,16,.35)', transform: `scale(${0.6 + 0.4 * down})`, opacity: down * fade }} />
      <div style={{ position: 'absolute', left: cx - 40, top: cy - 40, width: 80, height: 80, borderRadius: 40, border: `3px solid ${C.lime}`,
        transform: `scale(${0.4 + ring})`, opacity: (1 - ring) * 0.9 }} />
    </>
  );
};

/** A phone: bezel, rounded screen, the screens and any overlays (in screen CSS px). */
export const Phone: React.FC<{ width: number; screens: Screen[]; overlay?: React.ReactNode; vw?: number; vh?: number }> = ({ width, screens, overlay, vw = 390, vh = 844 }) => {
  const k = width / vw;
  const bez = Math.round(width * 0.035);
  return (
    <div style={{ width: width + bez * 2, height: vh * k + bez * 2, borderRadius: 64 * k + bez, background: C.bezel, padding: bez,
      boxShadow: `0 0 0 2px ${C.line}, 0 40px 120px -40px rgba(0,0,0,.8)`, position: 'relative' }}>
      <div style={{ width, height: vh * k, borderRadius: 56 * k, overflow: 'hidden', position: 'relative', background: C.ink }}>
        <div style={{ width: vw, height: vh, transform: `scale(${k})`, transformOrigin: '0 0', position: 'absolute', left: 0, top: 0 }}>
          {screens.map((s, i) => <ScreenLayer key={i} s={s} vw={vw} vh={vh} />)}
          {overlay}
        </div>
      </div>
    </div>
  );
};

/** A browser window around desktop screens (1280 x 800 CSS px). */
export const Browser: React.FC<{ width: number; screens: Screen[]; url: string; overlay?: React.ReactNode }> = ({ width, screens, url, overlay }) => {
  const vw = 1280, vh = 800, k = width / vw, bar = 44;
  return (
    <div style={{ width, borderRadius: 14, overflow: 'hidden', background: C.surface, boxShadow: `0 0 0 2px ${C.line}, 0 40px 120px -40px rgba(0,0,0,.8)` }}>
      <div style={{ height: bar, display: 'flex', alignItems: 'center', gap: 8, padding: '0 16px' }}>
        {[0, 1, 2].map((i) => <span key={i} style={{ width: 12, height: 12, borderRadius: 6, background: C.lineStrong, opacity: 0.6 }} />)}
        <div style={{ marginLeft: 16, flex: 1, height: 28, borderRadius: 8, background: C.ink, color: C.muted, fontFamily: 'Inter, sans-serif',
          fontSize: 15, display: 'flex', alignItems: 'center', padding: '0 12px' }}>{url}</div>
      </div>
      <div style={{ width, height: vh * k, overflow: 'hidden', position: 'relative', background: C.ink }}>
        <div style={{ width: vw, height: vh, transform: `scale(${k})`, transformOrigin: '0 0', position: 'absolute' }}>
          {screens.map((s, i) => <ScreenLayer key={i} s={s} vw={vw} vh={vh} />)}
          {overlay}
        </div>
      </div>
    </div>
  );
};

/** The logo's double chevron sweeping across the frame: the scene change. */
export const ChevronWipe: React.FC<{ at: number; w: number; h: number }> = ({ at, w, h }) => {
  const frame = useCurrentFrame();
  if (frame < at - 12 || frame > at + 12) return null;
  const p = interpolate(frame, [at - 12, at + 12], [0, 1], { easing: Easing.inOut(Easing.cubic) });
  const size = Math.max(w, h) * 2.2;
  const x = interpolate(p, [0, 1], [-size, w + size * 0.1]);
  return (
    <svg width={size} height={size} viewBox="0 0 512 512" style={{ position: 'absolute', left: x, top: h / 2 - size / 2 }}>
      <path d={CHEVRON_PATH} fill={C.lime} />
    </svg>
  );
};

/** The logo: the app icon (lime chevrons on an ink tile) and the word mark. */
export const Logo: React.FC<{ size: number }> = ({ size }) => (
  <div style={{ display: 'flex', alignItems: 'center', gap: size * 0.28 }}>
    <svg width={size} height={size} viewBox="0 0 512 512"><rect x="16" y="16" width="480" height="480" rx="112" fill={C.ink} stroke={C.line} strokeWidth="8" /><path d={CHEVRON_PATH} fill={C.lime} /></svg>
    <span style={{ fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: size * 0.62, color: C.text, letterSpacing: '-0.03em' }}>gigvanta<span style={{ color: C.lime }}>.</span></span>
  </div>
);
