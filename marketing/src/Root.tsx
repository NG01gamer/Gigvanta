import React from 'react';
import { Composition, Still, continueRender, delayRender, getInputProps, staticFile } from 'remotion';
import { COMPONENTS } from './templates';
import { FPS, SIZES as SIZE_TABLE, TEMPLATES as TEMPLATE_TABLE, compositionId } from './templates/specs.mjs';
import { buildConcept, hooksFor, libraryHook } from './story.mjs';
import facts from './facts.json';
import type { Manifest } from './components/parts';
import type { Concept } from './templates/types';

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

// The renderer passes the concept, the footage manifest and the music; these
// defaults (the first library hook of each template, in Czech) are for the preview.
const TEMPLATES = TEMPLATE_TABLE as Record<string, { kind: string; formats: string[]; durationInFrames?: number; music?: string }>;
const SIZES = SIZE_TABLE as Record<string, { w: number; h: number }>;
const input = getInputProps() as { manifest?: Manifest };
const manifest = (input.manifest || { phone: { w: 390, h: 844 }, desktop: { w: 1280, h: 800 }, shots: {} }) as Manifest;
const preview = (template: string): Concept => {
  const hook = hooksFor(facts, { template, lang: 'cs' })[0];
  return buildConcept(facts, { template, lang: 'cs', hook: libraryHook(facts, hook.id, 'cs') }) as Concept;
};

export const Root: React.FC = () => (
  <>
    {Object.entries(TEMPLATES).flatMap(([template, spec]) => spec.formats.map((format: string) => {
      const id = compositionId(template, format);
      const props = { concept: preview(template), format, manifest, music: spec.kind === 'video' ? spec.music : undefined };
      return spec.kind === 'still'
        ? <Still key={id} id={id} component={COMPONENTS[template]} width={SIZES[format].w} height={SIZES[format].h} defaultProps={props} />
        : <Composition key={id} id={id} component={COMPONENTS[template]} durationInFrames={spec.durationInFrames || 1} fps={FPS}
            width={SIZES[format].w} height={SIZES[format].h} defaultProps={props} />;
    }))}
  </>
);
