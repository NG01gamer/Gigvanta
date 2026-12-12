// The shape of a concept (src/story.mjs builds them) as the compositions see it.
import type { Manifest } from '../components/parts';

export type Lang = 'cs' | 'en';
export type Line = { text: string; accent?: string };
export type ConceptLine = Line & { slot: string; fact: string };
export type Concept = {
  version: number;
  template: 'ad30' | 'hire20' | 'feature15' | 'static';
  objective: string | null;
  audience: string;
  lang: Lang;
  variant: string;
  feature: string | null;
  hook: { id: string; source: string; facts: string[]; lines: Line[] };
  lines: ConceptLine[];
  screens: string[];
  url: string;
  format?: string;
};
export type VideoFormat = 'vertical' | 'square' | 'landscape';
export type StillFormat = 'static-square' | 'static-vertical';
/** A voice-over clip (public/<file>) that starts at a frame. */
export type VoiceClip = { from: number; file: string };
export type TemplateProps = { concept: Concept; format: VideoFormat; manifest: Manifest; music: string; voice?: VoiceClip[] };

/** The line a concept says in a slot (an empty line when it has none). */
export const line = (concept: Concept, slot: string): Line => concept.lines.find((l) => l.slot === slot) || { text: '' };
