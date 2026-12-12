import React from 'react';
import { Composition, continueRender, delayRender, getInputProps, staticFile } from 'remotion';
import { Ad30, SIZES, type AdProps, type Format } from './Ad30';
import { FPS } from './brand';
import type { Lang } from './copy';
import type { Manifest } from './components/parts';

// The brand fonts (assets/fonts, SIL OFL), loaded before any frame is drawn.
const FACES: [string, string, string][] = [
  ['Space Grotesk', 'SpaceGrotesk-Bold.ttf', '700'], ['Space Grotesk', 'SpaceGrotesk-Medium.ttf', '500'],
  ['Inter', 'Inter-Regular.ttf', '400'], ['Inter', 'Inter-Medium.ttf', '500'], ['Inter', 'Inter-SemiBold.ttf', '600'], ['Inter', 'Inter-Bold.ttf', '700'],
];
if (typeof document !== 'undefined') {
  const handle = delayRender('brand fonts');
  Promise.all(FACES.map(([family, file, weight]) => new FontFace(family, `url(${staticFile(`fonts/${file}`)})`, { weight }).load()
    .then((face) => { (document.fonts as unknown as Set<FontFace>).add(face); })))
    .then(() => continueRender(handle), (e) => { console.error(e); continueRender(handle); });
}

const input = getInputProps() as Partial<AdProps>;
const manifest = (input.manifest || { phone: { w: 390, h: 844 }, desktop: { w: 1280, h: 800 }, shots: {} }) as Manifest;
const music = input.music || 'audio/music-30.wav';

export const Root: React.FC = () => (
  <>
    {(['cs', 'en'] as Lang[]).flatMap((lang) => (Object.keys(SIZES) as Format[]).map((format) => (
      <Composition key={`${lang}-${format}`} id={`ad30-${lang}-${format}`} component={Ad30 as React.FC<any>}
        durationInFrames={900} fps={FPS} width={SIZES[format].w} height={SIZES[format].h}
        defaultProps={{ lang, format, manifest, music }} />
    )))}
  </>
);
