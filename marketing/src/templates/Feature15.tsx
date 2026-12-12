// The 15-second advertisement for one feature, shown on its real screen:
// saved jobs, a saved search, the "Under 18?" box on a job, or the chat with
// its safety note. Hook, the feature (its fact as the caption, a second fact
// under it), logo and call to action. 450 frames on the 120 BPM grid; the logo
// lands on the music's last hit at 12 s.
import React from 'react';
import { AbsoluteFill, spring, useCurrentFrame, useVideoConfig, Easing, interpolate } from 'remotion';
import { C } from '../brand';
import { ChevronWipe, Phone, Ring, Tap, type Box, type Manifest, type Screen } from '../components/parts';
import { SIZES } from './specs.mjs';
import { EndCard, HookCard, SampleNote, SceneCaption, Soundtrack, clamp, drift, layout } from './common';
import { line, type TemplateProps } from './types';

const T = { hookEnd: 60, feature: 60, sub: 186, end: 342, hit: 360, total: 450 };
type Story = { screens: Screen[]; overlay: React.ReactNode; taps: number[] };

function story(feature: string, sh: (n: string) => Manifest['shots'][string]): Story {
  const f = (n: string) => sh(n).file;
  const box = (n: string, k: string): Box => sh(n)?.boxes?.[k];
  const until = T.end + 10;
  switch (feature) {
    case 'saved-searches':
      return {
        screens: [
          { frames: [f('phone-search')], from: T.feature, until: 170 },
          { frames: [f('phone-search-dialog')], from: 170, until: 262, enter: 'fade' },
          { frames: [f('phone-search-saved')], from: 262, until },
        ],
        overlay: (<>
          <Ring box={box('phone-search', 'save')} from={90} until={160} />
          <Tap box={box('phone-search', 'save')} at={166} />
          <Ring box={box('phone-search-dialog', 'confirm')} from={184} until={250} />
          <Tap box={box('phone-search-dialog', 'confirm')} at={256} />
        </>),
        taps: [166, 256],
      };
    case 'youth-rules': {
      const full = sh('phone-job-full');
      const youth = box('phone-job-full', 'youth');
      const y = youth ? Math.min(Math.max(0, (full.height || 844) - 844), Math.max(0, youth.y - 150)) : 0;
      return {
        screens: [{ frames: [f('phone-job-full')], from: T.feature, until, full: true, height: full.height, chrome: full.chrome, scroll: [90, 140, 0, y] }],
        overlay: <Ring box={youth} scroll={y} from={146} until={330} />,
        taps: [],
      };
    }
    case 'messages':
      return {
        screens: [{ frames: [f('phone-chat')], from: T.feature, until }],
        overlay: <Ring box={box('phone-chat', 'safety')} from={120} until={330} />,
        taps: [],
      };
    case 'saved-jobs':
    default:
      return {
        screens: [{ frames: [f('phone-saved')], from: T.feature, until }],
        overlay: (<>
          <Ring box={box('phone-saved', 'firstCard')} from={96} until={180} />
          <Ring box={box('phone-saved', 'star')} from={196} until={330} />
        </>),
        taps: [],
      };
  }
}

export const Feature15: React.FC<TemplateProps> = ({ concept, format, manifest, music, voice }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const { w, h } = SIZES[format];
  const sh = (name: string) => manifest.shots[`${concept.lang}-${name}`];
  const L = layout(format, w, h);
  const s = story(concept.feature || 'saved-jobs', sh);

  const deviceIn = spring({ frame: frame - T.feature, fps, config: { damping: 18, stiffness: 120 } });
  const deviceOut = interpolate(frame, [T.end - 14, T.end], [0, 1], { ...clamp, easing: Easing.in(Easing.cubic) });
  const devY = (1 - deviceIn) * (h * 0.6) + deviceOut * h * 0.7;

  return (
    <AbsoluteFill style={{ background: C.ink, overflow: 'hidden' }}>
      <Soundtrack music={music} total={T.total} whooshes={[T.hookEnd - 6, T.end - 4]} taps={s.taps} voice={voice} />

      <HookCard concept={concept} until={T.hookEnd} size={L.hook} padX={L.capX} align={L.align} w={w} />

      <SceneCaption L={L} from={T.feature + 6} until={T.end - 6} text={line(concept, 'line')} sub={line(concept, 'sub').text} subFrom={T.sub} />

      {frame >= T.feature - 2 && frame < T.end + 2 && (
        <div style={{ position: 'absolute', left: L.phoneX, top: L.phoneY + devY, transform: drift(frame) }}>
          <Phone width={L.phoneW} screens={s.screens} overlay={s.overlay} />
        </div>
      )}
      <SampleNote concept={concept} format={format} from={T.feature} until={T.end} w={w} labelY={L.labelY} padX={L.capX} />

      <EndCard concept={concept} format={format} start={T.end} hit={T.hit} total={T.total} />

      <ChevronWipe at={T.hookEnd} w={w} h={h} />
      <ChevronWipe at={T.end} w={w} h={h} />
    </AbsoluteFill>
  );
};
