// The 30-second advertisement: hook, the site in use (find, apply, follow,
// safety), free, logo and call to action. 900 frames at 30 fps on a 120 BPM
// grid: scene changes land on the music's bars, the logo on its final hit.
import React from 'react';
import { AbsoluteFill, Audio, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig, Easing } from 'remotion';
import { C, FONT_DISPLAY } from './brand';
import { COPY, type Lang } from './copy';
import { Browser, Caption, ChevronWipe, Logo, Phone, Ring, Sub, Tap, type Manifest, type Screen } from './components/parts';

export type Format = 'vertical' | 'square' | 'landscape';
export type AdProps = { lang: Lang; format: Format; manifest: Manifest; music: string };

export const SIZES: Record<Format, { w: number; h: number }> = {
  vertical: { w: 1080, h: 1920 },
  square: { w: 1080, h: 1080 },
  landscape: { w: 1920, h: 1080 },
};

// Scene boundaries (frames).
const T = { hookEnd: 66, home: 72, jobs: 205, job: 330, type: 388, sent: 495, status: 540, safety: 630, free: 752, end: 822, hit: 840, total: 900 };

export const Ad30: React.FC<AdProps> = ({ lang, format, manifest, music }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const { w, h } = SIZES[format];
  const cp = COPY[lang];
  const sh = (name: string) => manifest.shots[`${lang}-${name}`];
  const f = (name: string) => sh(name).file;
  const box = (name: string, key: string) => sh(name)?.boxes?.[key];

  // Layout per format.
  const L = {
    vertical: { capX: 60, capY: 120, capW: 960, cap: 76, align: 'center' as const, phoneW: 600, phoneX: (w - 600 * 1.07) / 2, phoneY: 450, hook: 150, labelY: h - 50 },
    square: { capX: 60, capY: 58, capW: 960, cap: 54, align: 'center' as const, phoneW: 440, phoneX: (w - 440 * 1.07) / 2, phoneY: 240, hook: 118, labelY: 10 },
    landscape: { capX: 120, capY: 360, capW: 700, cap: 70, align: 'left' as const, phoneW: 404, phoneX: 1310, phoneY: 92, hook: 150, labelY: h - 56 },
  }[format];

  // The phone (or, in landscape, first a browser) rises in after the hook and leaves before "free".
  const deviceIn = spring({ frame: frame - T.home, fps, config: { damping: 18, stiffness: 120 } });
  const deviceOut = interpolate(frame, [T.free - 14, T.free], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.in(Easing.cubic) });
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
  const swap = interpolate(frame, [T.job - 10, T.job + 8], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.inOut(Easing.cubic) });

  const scene = (from: number, until: number, line: typeof cp.scenes.home, sub?: string) => (
    <div style={{ position: 'absolute', left: L.capX, top: L.capY, width: L.capW }}>
      {frame >= from - 2 && frame < until && <Caption line={line} from={from} size={L.cap} width={L.capW} align={L.align} out={until} />}
      {sub && frame >= from && frame < until && <div style={{ marginTop: L.cap * 0.35 }}><Sub text={sub} from={from + 14} size={L.cap * 0.42} width={L.capW} align={L.align} out={until} /></div>}
    </div>
  );

  const hookOut = interpolate(frame, [T.hookEnd - 8, T.hookEnd], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });
  const endIn = spring({ frame: frame - (T.hit - 6), fps, config: { damping: 12, stiffness: 140, mass: 0.7 } });
  const ctaIn = interpolate(frame, [T.hit + 16, T.hit + 28], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.out(Easing.cubic) });
  const pulse = 1 + 0.03 * Math.sin(Math.max(0, frame - (T.hit + 30)) / 5);
  const showDevice = frame >= T.home - 2 && frame < T.free + 2;
  // A slow camera drift, so no shot of the site ever sits frozen.
  const drift = `translateY(${(Math.sin(frame / 38) * 7).toFixed(2)}px) scale(${(1 + 0.012 * Math.sin(frame / 53)).toFixed(4)})`;
  const fadeOut = interpolate(frame, [T.total - 8, T.total - 1], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' });

  return (
    <AbsoluteFill style={{ background: C.ink, overflow: 'hidden' }}>
      <Audio src={staticFile(music)} volume={(fr) => interpolate(fr, [T.total - 15, T.total], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })} />
      {[T.hookEnd - 6, T.free - 8, T.end - 4].map((at) => <Sequence key={at} from={at - 6}><Audio src={staticFile('audio/whoosh.wav')} volume={0.5} /></Sequence>)}
      {[T.type - 12, T.sent - 8].map((at) => <Sequence key={at} from={at}><Audio src={staticFile('audio/tap.wav')} volume={0.45} /></Sequence>)}

      {/* Hook */}
      {frame < T.hookEnd + 2 && (
        <AbsoluteFill style={{ alignItems: L.align === 'left' ? 'flex-start' : 'center', justifyContent: 'center', padding: `0 ${L.capX}px`, opacity: hookOut }}>
          <Caption line={cp.hook[0]} from={4} size={L.hook} width={w - L.capX * 2} align={L.align} />
          <Caption line={cp.hook[1]} from={20} size={L.hook} width={w - L.capX * 2} align={L.align} />
        </AbsoluteFill>
      )}

      {/* The site in use */}
      {scene(T.home + 8, T.jobs, cp.scenes.home)}
      {scene(T.jobs + 6, T.job, cp.scenes.jobs)}
      {scene(T.job + 6, T.status, cp.scenes.apply)}
      {scene(T.status + 6, T.safety, cp.scenes.status)}
      {scene(T.safety + 6, T.free - 10, cp.scenes.safety, cp.scenes.safetySub)}

      {showDevice && format !== 'landscape' && (
        <div style={{ position: 'absolute', left: L.phoneX, top: L.phoneY + devY, transform: drift }}>
          <Phone width={L.phoneW} screens={phoneScreens} overlay={phoneOverlay} />
        </div>
      )}
      {showDevice && format === 'landscape' && (
        <>
          {frame < T.job + 10 && (
            <div style={{ position: 'absolute', left: 840 - swap * 1400, top: 190 + devY, opacity: 1 - swap * 0.5, transform: drift }}>
              <Browser width={980} screens={browserScreens} url="gigvanta.eu" />
            </div>
          )}
          {frame >= T.job - 10 && (
            <div style={{ position: 'absolute', left: L.phoneX + (1 - swap) * 700, top: L.phoneY + devY, transform: drift }}>
              <Phone width={L.phoneW} screens={phoneScreens} overlay={phoneOverlay} />
            </div>
          )}
        </>
      )}
      {showDevice && (
        <div style={{ position: 'absolute', left: 0, width: w, top: L.labelY, textAlign: format === 'landscape' ? 'left' : 'center',
          paddingLeft: format === 'landscape' ? L.capX : 0, fontFamily: 'Inter, sans-serif', fontSize: format === 'vertical' ? 24 : 20, color: C.muted,
          opacity: interpolate(frame, [T.home + 10, T.home + 24, T.free - 12, T.free], [0, 0.85, 0.85, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }) }}>
          <span style={{ display: 'inline-block', background: 'rgba(17,19,16,.88)', borderRadius: 999, padding: '6px 16px' }}>{cp.sample}</span>
        </div>
      )}

      {/* Free */}
      {frame >= T.free - 2 && frame < T.end + 2 && (
        <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', padding: '0 60px', flexDirection: 'column', gap: L.hook * 0.3,
          opacity: interpolate(frame, [T.end - 8, T.end], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }) }}>
          <Caption line={cp.free} from={T.free} size={L.hook * 0.92} width={w - 120} />
          <Sub text={cp.freeSub} from={T.free + 16} size={L.cap * 0.5} width={Math.min(w - 120, 900)} color={C.muted} />
        </AbsoluteFill>
      )}

      {/* Logo and call to action, landing on the last hit */}
      {frame >= T.end && (
        <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', flexDirection: 'column', gap: format === 'square' ? 34 : 46, opacity: fadeOut }}>
          <div style={{ transform: `scale(${0.6 + 0.4 * endIn})`, opacity: Math.min(1, endIn * 1.4) }}><Logo size={format === 'vertical' ? 150 : 130} /></div>
          <div style={{ textAlign: 'center', fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: format === 'vertical' ? 76 : 62, lineHeight: 1.08, letterSpacing: '-0.02em' }}>
            <div style={{ color: C.text, opacity: interpolate(frame, [T.hit + 4, T.hit + 12], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }) }}>{cp.slogan[0]}</div>
            <div style={{ color: C.lime, opacity: interpolate(frame, [T.hit + 10, T.hit + 18], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }) }}>{cp.slogan[1]}</div>
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 22, opacity: ctaIn, transform: `translateY(${(1 - ctaIn) * 24}px)` }}>
            <div style={{ background: C.lime, color: C.ink, fontFamily: 'Inter, sans-serif', fontWeight: 600, fontSize: format === 'vertical' ? 46 : 38,
              padding: format === 'vertical' ? '22px 44px' : '18px 36px', borderRadius: 999, transform: `scale(${pulse})` }}>{cp.cta}</div>
            <div style={{ color: C.text, fontFamily: FONT_DISPLAY, fontWeight: 700, fontSize: format === 'vertical' ? 52 : 42 }}>{cp.url}</div>
          </div>
        </AbsoluteFill>
      )}

      <ChevronWipe at={T.hookEnd} w={w} h={h} />
      <ChevronWipe at={T.free - 4} w={w} h={h} />
      <ChevronWipe at={T.end} w={w} h={h} />
    </AbsoluteFill>
  );
};
