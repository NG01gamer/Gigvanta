// The 30-second advertisement for people looking for work: hook, the site in
// use (find, apply, follow, safety), free, logo and call to action. 900 frames
// at 30 fps on a 120 BPM grid: scene changes land on the music's bars, the logo
// on its final hit. Every word comes from the concept (src/story.mjs), each
// line from a fact in src/facts.json.
import React from 'react';
import { AbsoluteFill, interpolate, spring, useCurrentFrame, useVideoConfig, Easing } from 'remotion';
import { C } from '../brand';
import { Browser, ChevronWipe, Phone, Ring, Tap, type Screen } from '../components/parts';
import { SIZES } from './specs.mjs';
import { EndCard, FreeCard, HookCard, SampleNote, SceneCaption, Soundtrack, clamp, drift, layout } from './common';
import { line, type TemplateProps } from './types';

// Scene boundaries (frames).
const T = { hookEnd: 66, home: 72, jobs: 205, job: 330, type: 388, sent: 495, status: 540, safety: 630, free: 752, end: 822, hit: 840, total: 900 };

export const Ad30: React.FC<TemplateProps> = ({ concept, format, manifest, music, voice }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const { w, h } = SIZES[format];
  const lang = concept.lang;
  const sh = (name: string) => manifest.shots[`${lang}-${name}`];
  const f = (name: string) => sh(name).file;
  const box = (name: string, key: string) => sh(name)?.boxes?.[key];
  const L = layout(format, w, h);

  // The phone (or, in landscape, first a browser) rises in after the hook and leaves before "free".
  const deviceIn = spring({ frame: frame - T.home, fps, config: { damping: 18, stiffness: 120 } });
  const deviceOut = interpolate(frame, [T.free - 14, T.free], [0, 1], { ...clamp, easing: Easing.in(Easing.cubic) });
  const devY = (1 - deviceIn) * (h * 0.6) + deviceOut * h * 0.7;

  // Bring the accepted application into view (it may sit below the first screen).
  const acc = box('phone-applications-full', 'accepted');
  const appScroll = acc ? Math.max(0, Math.min((sh('phone-applications-full').height || 844) - 844, acc.y + acc.h - 844 + 220)) : 0;
  const phoneScreens: Screen[] = [
    ...(format === 'landscape' ? [] : [
      { frames: [f('phone-home-full')], from: T.home, until: T.jobs, full: true, height: sh('phone-home-full').height, chrome: sh('phone-home-full').chrome, scroll: [130, 198, 0, 560] as [number, number, number, number] },
      { frames: [f('phone-jobs-full')], from: T.jobs, until: T.job, full: true, height: sh('phone-jobs-full').height, chrome: sh('phone-jobs-full').chrome, scroll: [240, 318, 0, 620] as [number, number, number, number], enter: 'slide' as const },
    ]),
    { frames: [f('phone-job')], from: T.job, until: T.type, enter: format === 'landscape' ? 'cut' : 'slide' },
    { frames: Array.from({ length: 15 }, (_, i) => f(`phone-apply-${i}`)), from: T.type, until: T.sent, fps: 6 },
    { frames: [f('phone-applied')], from: T.sent, until: T.status },
    { frames: [f('phone-applications-full')], from: T.status, until: T.safety, enter: 'slide', full: true, height: sh('phone-applications-full').height, chrome: sh('phone-applications-full').chrome,
      scroll: [T.status, T.status + 1, appScroll, appScroll] },
    { frames: [f('phone-chat')], from: T.safety, until: T.free + 10, enter: 'slide' },
  ];
  const phoneOverlay = (
    <>
      {format !== 'landscape' && <Ring box={box('phone-jobs', 'firstCard')} from={T.jobs + 10} until={T.jobs + 34} />}
      <Tap box={box('phone-job', 'apply')} at={T.type - 12} />
      <Tap box={box('phone-apply-14', 'send')} at={T.sent - 8} />
      <Ring box={acc} scroll={appScroll} from={T.status + 18} until={T.safety - 4} />
      <Ring box={box('phone-chat', 'safety')} from={T.safety + 18} until={T.free - 8} />
    </>
  );

  // Landscape: the browser shows the first two scenes, then the phone takes over.
  const browserScreens: Screen[] = [
    { frames: [f('desk-home')], from: T.home, until: T.jobs },
    { frames: [f('desk-jobs-full')], from: T.jobs, until: T.job + 14, full: true, height: sh('desk-jobs-full').height, chrome: sh('desk-jobs-full').chrome, scroll: [236, 318, 0, 820], enter: 'slide' },
  ];
  const swap = interpolate(frame, [T.job - 10, T.job + 8], [0, 1], { ...clamp, easing: Easing.inOut(Easing.cubic) });
  const showDevice = frame >= T.home - 2 && frame < T.free + 2;
  const motion = drift(frame);

  return (
    <AbsoluteFill style={{ background: C.ink, overflow: 'hidden' }}>
      <Soundtrack music={music} total={T.total} whooshes={[T.hookEnd - 6, T.free - 8, T.end - 4]} taps={[T.type - 12, T.sent - 8]} voice={voice} />

      <HookCard concept={concept} until={T.hookEnd} size={L.hook} padX={L.capX} align={L.align} w={w} at={[4, 20]} />

      {/* The site in use */}
      <SceneCaption L={L} from={T.home + 8} until={T.jobs} text={line(concept, 'home')} />
      <SceneCaption L={L} from={T.jobs + 6} until={T.job} text={line(concept, 'jobs')} />
      <SceneCaption L={L} from={T.job + 6} until={T.status} text={line(concept, 'apply')} />
      <SceneCaption L={L} from={T.status + 6} until={T.safety} text={line(concept, 'status')} />
      <SceneCaption L={L} from={T.safety + 6} until={T.free - 10} text={line(concept, 'safety')} sub={line(concept, 'safetySub').text} subFrom={T.safety + 12} />

      {showDevice && format !== 'landscape' && (
        <div style={{ position: 'absolute', left: L.phoneX, top: L.phoneY + devY, transform: motion }}>
          <Phone width={L.phoneW} screens={phoneScreens} overlay={phoneOverlay} />
        </div>
      )}
      {showDevice && format === 'landscape' && (
        <>
          {frame < T.job + 10 && (
            <div style={{ position: 'absolute', left: 840 - swap * 1400, top: 190 + devY, opacity: 1 - swap * 0.5, transform: motion }}>
              <Browser width={980} screens={browserScreens} url={concept.url} />
            </div>
          )}
          {frame >= T.job - 10 && (
            <div style={{ position: 'absolute', left: L.phoneX + (1 - swap) * 700, top: L.phoneY + devY, transform: motion }}>
              <Phone width={L.phoneW} screens={phoneScreens} overlay={phoneOverlay} />
            </div>
          )}
        </>
      )}
      <SampleNote concept={concept} format={format} from={T.home} until={T.free} w={w} labelY={L.labelY} padX={L.capX} />

      <FreeCard concept={concept} from={T.free} until={T.end} size={L.hook * 0.92} subSize={L.cap * 0.5} w={w} />
      <EndCard concept={concept} format={format} start={T.end} hit={T.hit} total={T.total} />

      <ChevronWipe at={T.hookEnd} w={w} h={h} />
      <ChevronWipe at={T.free - 4} w={w} h={h} />
      <ChevronWipe at={T.end} w={w} h={h} />
    </AbsoluteFill>
  );
};
