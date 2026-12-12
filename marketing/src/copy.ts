// The advertisement's words live in copy.json, with the place on the live
// site that backs each claim (_sources); check.mjs verifies them.
import data from './copy.json';

export type Lang = 'cs' | 'en';
export type Line = { text: string; accent?: string };
export type Copy = {
  hook: [Line, Line];
  scenes: { home: Line; jobs: Line; apply: Line; status: Line; safety: Line; safetySub: string };
  free: Line;
  freeSub: string;
  slogan: [string, string];
  cta: string;
  url: string;
  sample: string;
};

export const COPY = { cs: data.cs, en: data.en } as unknown as Record<Lang, Copy>;
