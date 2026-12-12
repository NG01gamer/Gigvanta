// Pieces every video template shares: the soundtrack (music, effects and an
// optional voice-over the music ducks under), the hook, the "free" card, the
// end card with the logo and the call to action, the sample-data note, and the
// layout of each format.
import React from 'react';
import { AbsoluteFill, Audio, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig, Easing } from 'remotion';
import { C, FONT_DISPLAY } from '../brand';
import { Caption, Logo, Sub } from '../components/parts';
import { line, type Concept, type VideoFormat, type VoiceClip } from './types';

export const clamp = { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' } as const;

/** Where captions and the phone sit in each format (px of the 1080/1920 frame). */
export const layout = (format: VideoFormat, w: number, h: number) => ({
  vertical: { capX: 60, capY: 120, capW: 960, cap: 76, align: 'center' as const, phoneW: 600, phoneX: (w - 600 * 1.07) / 2, phoneY: 450, hook: 150, labelY: h - 50,
    browserW: 960, browserX: 60, browserY: 640 },
  square: { capX: 60, capY: 58, capW: 960, cap: 54, align: 'center' as const, phoneW: 440, phoneX: (w - 440 * 1.07) / 2, phoneY: 240, hook: 118, labelY: 10,
    browserW: 780, browserX: 150, browserY: 300 },
  landscape: { capX: 120, capY: 360, capW: 700, cap: 70, align: 'left' as const, phoneW: 404, phoneX: 1310, phoneY: 92, hook: 150, labelY: h - 56,
    browserW: 960, browserX: 880, browserY: 212 },
}[format]);

/** A slow camera drift, so no shot of the site ever sits frozen. */
export const drift = (frame: number) => `translateY(${(Math.sin(frame / 38) * 7).toFixed(2)}px) scale(${(1 + 0.012 * Math.sin(frame / 53)).toFixed(4)})`;

/** Music (fading out at the end and ducking under a voice-over), whooshes, taps and the voice clips. */
export const Soundtrack: React.FC<{ music: string; total: number; whooshes: number[]; taps: number[]; voice?: VoiceClip[]; voiceLen?: number }> = ({ music, total, whooshes, taps, voice = [], voiceLen = 75 }) => (
  <>
    <Audio src={staticFile(music)} volume={(fr) => {
      const fade = interpolate(fr, [total - 15, total], [1, 0], clamp);
      const speaking = voice.some((v) => fr >= v.from - 4 && fr < v.from + voiceLen);
      return fade * (speaking ? 0.35 : 1);
    }} />
    {whooshes.map((at) => <Sequence key={`w${at}`} from={at - 6}><Audio src={staticFile('audio/whoosh.wav')} volume={0.5} /></Sequence>)}
    {taps.map((at) => <Sequence key={`t${at}`} from={at}><Audio src={staticFile('audio/tap.wav')} volume={0.45} /></Sequence>)}
    {voice.map((v) => <Sequence key={`v${v.from}`} from={v.from}><Audio src={staticFile(v.file)} /></Sequence>)}
  </>
);

/** The hook: two lines rising in from the first frames, gone by `until`. */
export const HookCard: React.FC<{ concept: Concept; until: number; size: number; padX: number; align: 'left' | 'center'; w: number; at?: [number, number] }> = ({ concept, until, size, padX, align, w, at = [2, 14] }) => {
  const frame = useCurrentFrame();
  if (frame >= until + 2) return null;
  const out = interpolate(frame, [until - 8, until], [1, 0], clamp);
  const [a, b] = concept.hook.lines;
  return (
    <AbsoluteFill style={{ alignItems: align === 'left' ? 'flex-start' : 'center', justifyContent: 'center', padding: `0 ${padX}px`, opacity: out }}>
      <Caption line={a} from={at[0]} size={size} width={w - padX * 2} align={align} />
      <Caption line={b} from={at[1]} size={size} width={w - padX * 2} align={align} />
    </AbsoluteFill>
  );
};

/** A scene caption (and an optional muted line under it) at the top (or left) of the frame. */
export const SceneCaption: React.FC<{ from: number; until: number; text: { text: string; accent?: string }; sub?: string; subFrom?: number;
  L: ReturnType<typeof layout> }> = ({ from, until, text, sub, subFrom, L }) => {
  const frame = useCurrentFrame();
  return (
    <div style={{ position: 'absolute', left: L.capX, top: L.capY, width: L.capW }}>
      {frame >= from - 2 && frame < until && <Caption line={text} from={from} size={L.cap} width={L.capW} align={L.align} out={until} />}
      {sub && frame >= (subFrom ?? from) && frame < until && <div style={{ marginTop: L.cap * 0.35 }}><Sub text={sub} from={(subFrom ?? from) + 8} size={L.cap * 0.42} width={L.capW} align={L.align} out={until} /></div>}
    </div>
  );
};

/** "Free. No fees." and the line about pay, between `from` and `until`, slowly pushing in (never a frozen frame). */
export const FreeCard: React.FC<{ concept: Concept; from: number; until: number; size: number; subSize: number; w: number }> = ({ concept, from, until, size, subSize, w }) => {
  const frame = useCurrentFrame();
  if (frame < from - 2 || frame >= until + 2) return null;
  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', padding: '0 60px', flexDirection: 'column', gap: size * 0.3,
      opacity: interpolate(frame, [until - 8, until], [1, 0], clamp), transform: `scale(${interpolate(frame, [from, until], [1, 1.04], clamp).toFixed(4)})` }}>
      <Caption line={line(concept, 'free')} from={from} size={size} width={w - 120} />
      <Sub text={line(concept, 'freeSub').text} from={from + 16} size={subSize} width={Math.min(w - 120, 900)} color={C.muted} />
    </AbsoluteFill>
  );
};

/** The logo landing on the music's last hit, the slogan, and the call to action with gigvanta.eu. */
export const EndCard: React.FC<{ concept: Concept; format: VideoFormat; start: number; hit: number; total: number }> = ({ concept, format, start, hit, total }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  if (frame < start) return null;
  const endIn = spring({ frame: frame - (hit - 6), fps, config: { damping: 12, stiffness: 140, mass: 0.7 } });
  const ctaIn = interpolate(frame, [hit + 16, hit + 28], [0, 1], { ...clamp, easing: Easing.out(Easing.cubic) });
  const pulse = 1 + 0.03 * Math.sin(Math.max(0, frame - (hit + 30)) / 5);
  const fadeOut = interpolate(frame, [total - 8, total - 1], [1, 0], clamp);
  const v = format === 'vertical';
  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', flexDirection: 'column', gap: format === 'square' ? 34 : 46, opacity: fadeOut }}>
      <div style={{ transform: `scale(${0.6 + 0.4 * endIn})`, opacity: Math.min(1, endIn * 1.4) }}><Logo size={v ? 150 : 130} /></div>
      <div style={{ textAlign: 'center', fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: v ? 76 : 62, lineHeight: 1.08, letterSpacing: '-0.02em' }}>
        <div style={{ color: C.text, opacity: interpolate(frame, [hit + 4, hit + 12], [0, 1], clamp) }}>{line(concept, 'slogan1').text}</div>
        <div style={{ color: C.lime, opacity: interpolate(frame, [hit + 10, hit + 18], [0, 1], clamp) }}>{line(concept, 'slogan2').text}</div>
      </div>
      <div style={{ display: 'flex', alignItems: 'center', gap: 22, opacity: ctaIn, transform: `translateY(${(1 - ctaIn) * 24}px)`,
        flexDirection: v && line(concept, 'cta').text.length > 12 ? 'column' : 'row' }}>
        <div style={{ background: C.lime, color: C.ink, fontFamily: 'Inter, sans-serif', fontWeight: 600, fontSize: v ? 46 : 38,
          padding: v ? '22px 44px' : '18px 36px', borderRadius: 999, transform: `scale(${pulse})` }}>{line(concept, 'cta').text}</div>
        <div style={{ color: C.text, fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: v ? 52 : 42 }}>{concept.url}</div>
      </div>
    </AbsoluteFill>
  );
};

/** "Shown with made-up sample data", while the site is on screen. */
export const SampleNote: React.FC<{ concept: Concept; format: VideoFormat; from: number; until: number; w: number; labelY: number; padX: number }> = ({ concept, format, from, until, w, labelY, padX }) => {
  const frame = useCurrentFrame();
  if (frame < from - 2 || frame >= until + 2) return null;
  return (
    <div style={{ position: 'absolute', left: 0, width: w, top: labelY, textAlign: format === 'landscape' ? 'left' : 'center',
      paddingLeft: format === 'landscape' ? padX : 0, fontFamily: 'Inter, sans-serif', fontSize: format === 'vertical' ? 24 : 20, color: C.muted,
      opacity: interpolate(frame, [from + 10, from + 24, until - 12, until], [0, 0.85, 0.85, 0], clamp) }}>
      <span style={{ display: 'inline-block', background: 'rgba(17,19,16,.88)', borderRadius: 999, padding: '6px 16px' }}>{line(concept, 'sample').text}</span>
    </div>
  );
};
