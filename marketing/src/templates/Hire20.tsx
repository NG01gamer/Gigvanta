// The 20-second advertisement for people hiring: hook, a job being posted (the
// title typed, the pay and the minimum age), a new applicant accepted, the
// finished job on a computer with its review button, free, logo and "Post a job". 600 frames on the
// 120 BPM grid; the logo lands on the music's last hit at 18 s.
import React from 'react';
import { AbsoluteFill, interpolate, spring, useCurrentFrame, useVideoConfig, Easing } from 'remotion';
import { C } from '../brand';
import { Browser, ChevronWipe, Phone, Ring, Tap, type Screen } from '../components/parts';
import { SIZES } from './specs.mjs';
import { EndCard, FreeCard, HookCard, SampleNote, SceneCaption, Soundtrack, clamp, drift, layout } from './common';
import { line, type TemplateProps } from './types';

const T = { hookEnd: 60, post: 60, type: 96, filled: 150, step: 214, applicants: 240, accept: 300, accepted: 306, done: 372, free: 450, end: 522, hit: 540, total: 600 };

export const Hire20: React.FC<TemplateProps> = ({ concept, format, manifest, music, voice }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const { w, h } = SIZES[format];
  const lang = concept.lang;
  const sh = (name: string) => manifest.shots[`${lang}-${name}`];
  const f = (name: string) => sh(name).file;
  const box = (name: string, key: string) => sh(name)?.boxes?.[key];
  const L = layout(format, w, h);

  // Scroll the filled-in form to the pay, then to the minimum age.
  const filled = sh('phone-post-filled-full');
  const maxScroll = Math.max(0, (filled.height || 844) - 844);
  const pay = box('phone-post-filled-full', 'pay');
  const age = box('phone-post-filled-full', 'age');
  const payScroll = pay ? Math.min(maxScroll, Math.max(0, pay.y - 420)) : 0;
  const ageScroll = age ? Math.min(maxScroll, Math.max(0, age.y - 420)) : payScroll;
  const phoneScreens: Screen[] = [
    { frames: [f('phone-post-0')], from: T.post, until: T.type },
    { frames: Array.from({ length: 8 }, (_, i) => f(`phone-post-${i + 1}`)), from: T.type, until: T.filled, fps: 6 },
    { frames: [f('phone-post-filled-full')], from: T.filled, until: T.step, full: true, height: filled.height, chrome: filled.chrome, scroll: [T.filled + 10, T.filled + 40, 0, payScroll] },
    { frames: [f('phone-post-filled-full')], from: T.step, until: T.applicants, full: true, height: filled.height, chrome: filled.chrome, scroll: [T.step, T.step + 14, payScroll, ageScroll] },
    { frames: [f('phone-applicants-new')], from: T.applicants, until: T.accepted, enter: 'slide' },
    { frames: [f('phone-applicants-accepted')], from: T.accepted, until: T.done + 14 },
  ];
  const phoneOverlay = (
    <>
      <Tap box={box('phone-post-0', 'title')} at={T.type - 6} />
      <Ring box={pay} scroll={payScroll} from={T.filled + 42} until={T.step - 2} />
      <Ring box={age} scroll={ageScroll} from={T.step + 14} until={T.applicants - 2} />
      <Ring box={box('phone-applicants-new', 'accept')} from={T.applicants + 14} until={T.accept - 4} />
      <Tap box={box('phone-applicants-new', 'accept')} at={T.accept} />
      <Ring box={box('phone-applicants-accepted', 'accepted')} from={T.accepted + 8} until={T.done - 4} />
    </>
  );
  // On a computer: the finished job, zooming in on the applicant and the review button.
  const card = box('desk-applicants-done', 'applicant');
  const zoomTo = format === 'landscape' ? 1.3 : 1.7;
  const browserScreens: Screen[] = [{ frames: [f('desk-applicants-done')], from: T.done, until: T.free + 2,
    zoom: [T.done + 8, T.free - 10, zoomTo, card ? card.x : 88, card ? card.y + card.h / 2 : 400] }];

  const phoneIn = spring({ frame: frame - T.post, fps, config: { damping: 18, stiffness: 120 } });
  const phoneOut = interpolate(frame, [T.done - 6, T.done + 10], [0, 1], { ...clamp, easing: Easing.in(Easing.cubic) });
  const phoneY = (1 - phoneIn) * (h * 0.6) + phoneOut * h * 0.8;
  const deskIn = spring({ frame: frame - T.done, fps, config: { damping: 18, stiffness: 120 } });
  const deskOut = interpolate(frame, [T.free - 14, T.free], [0, 1], { ...clamp, easing: Easing.in(Easing.cubic) });
  const deskY = (1 - deskIn) * (h * 0.6) + deskOut * h * 0.7;
  const motion = drift(frame);

  return (
    <AbsoluteFill style={{ background: C.ink, overflow: 'hidden' }}>
      <Soundtrack music={music} total={T.total} whooshes={[T.hookEnd - 6, T.free - 8, T.end - 4]} taps={[T.type - 6, T.accept]} voice={voice} />

      <HookCard concept={concept} until={T.hookEnd} size={L.hook} padX={L.capX} align={L.align} w={w} />

      <SceneCaption L={L} from={T.post + 6} until={T.applicants} text={line(concept, 'post')} />
      <SceneCaption L={L} from={T.applicants + 6} until={T.done} text={line(concept, 'applicants')} />
      <SceneCaption L={L} from={T.done + 6} until={T.free - 6} text={line(concept, 'done')} />

      {frame >= T.post - 2 && frame < T.done + 14 && (
        <div style={{ position: 'absolute', left: L.phoneX, top: L.phoneY + phoneY, transform: motion }}>
          <Phone width={L.phoneW} screens={phoneScreens} overlay={phoneOverlay} />
        </div>
      )}
      {frame >= T.done - 2 && frame < T.free + 2 && (
        <div style={{ position: 'absolute', left: L.browserX, top: L.browserY + deskY, transform: motion }}>
          <Browser width={L.browserW} screens={browserScreens} url={concept.url} />
        </div>
      )}
      <SampleNote concept={concept} format={format} from={T.post} until={T.free} w={w} labelY={L.labelY} padX={L.capX} />

      <FreeCard concept={concept} from={T.free} until={T.end} size={L.hook * 0.92} subSize={L.cap * 0.5} w={w} />
      <EndCard concept={concept} format={format} start={T.end} hit={T.hit} total={T.total} />

      <ChevronWipe at={T.hookEnd} w={w} h={h} />
      <ChevronWipe at={T.free - 4} w={w} h={h} />
      <ChevronWipe at={T.end} w={w} h={h} />
    </AbsoluteFill>
  );
};
