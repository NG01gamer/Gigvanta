// The advertisement templates: length, formats, music, the slots a concept
// fills (each slot lists the facts it may say, see src/facts.json) and the
// caption windows, in frames at 30 fps on the 120 BPM grid (a beat every 15
// frames, a bar every 60). Plain data, read by the Remotion compositions, the
// concept engine, the renderer (for the .srt captions) and the checks.

export const FPS = 30;

export const SIZES = {
  vertical: { w: 1080, h: 1920 },
  square: { w: 1080, h: 1080 },
  landscape: { w: 1920, h: 1080 },
  'static-square': { w: 1080, h: 1080 },
  'static-vertical': { w: 1080, h: 1920 },
};
export const VIDEO_FORMATS = ['vertical', 'square', 'landscape'];
export const STILL_FORMATS = ['static-square', 'static-vertical'];

// A slot: the facts it may use (the first is the default) and, optionally,
// which of a fact's phrasings (index) it takes when it isn't the first.
const SAMPLE = { facts: ['sample-data'] };
const SLOGAN = { slogan1: { facts: ['slogan'], phrasing: 0 }, slogan2: { facts: ['slogan'], phrasing: 1 } };

export const TEMPLATES = {
  ad30: {
    title: 'Worker advertisement, 30 s',
    kind: 'video',
    audience: 'workers',
    durationInFrames: 900,
    music: 'audio/music-30.wav',
    hit: 840,
    holdFrom: 28,
    formats: VIDEO_FORMATS,
    slots: {
      home: { facts: ['small-jobs', 'ages-15', 'search-filters'] },
      jobs: { facts: ['job-kinds', 'search-filters'] },
      apply: { facts: ['apply-note'] },
      status: { facts: ['follow-applications'] },
      safety: { facts: ['youth-protection'] },
      safetySub: { facts: ['safety-summary', 'report-block'] },
      free: { facts: ['free'] },
      freeSub: { facts: ['pay-direct'] },
      ...SLOGAN,
      cta: { facts: ['cta-find-work'] },
      sample: SAMPLE,
    },
    cues: [[0, 66, ['hook']], [80, 205, ['home']], [211, 330, ['jobs']], [336, 540, ['apply']], [546, 630, ['status']],
      [636, 742, ['safety', 'safetySub']], [752, 822, ['free', 'freeSub']], [840, 900, ['slogan1', 'slogan2', 'cta', 'url']]],
    screens: ['phone-home-full', 'phone-jobs-full', 'phone-job', 'phone-apply-0', 'phone-applied', 'phone-applications-full', 'phone-chat', 'desk-home', 'desk-jobs-full'],
  },
  hire20: {
    title: 'Employer advertisement, 20 s',
    kind: 'video',
    audience: 'employers',
    durationInFrames: 600,
    music: 'audio/music-20.wav',
    hit: 540,
    holdFrom: 18,
    formats: VIDEO_FORMATS,
    slots: {
      post: { facts: ['post-job'] },
      applicants: { facts: ['applicants'] },
      done: { facts: ['work-done'] },
      free: { facts: ['free'] },
      freeSub: { facts: ['pay-direct'], phrasing: 1 },
      ...SLOGAN,
      cta: { facts: ['cta-post-job'] },
      sample: SAMPLE,
    },
    cues: [[0, 60, ['hook']], [66, 240, ['post']], [246, 372, ['applicants']], [378, 444, ['done']],
      [450, 522, ['free', 'freeSub']], [540, 600, ['slogan1', 'slogan2', 'cta', 'url']]],
    screens: ['phone-post-0', 'phone-post-filled-full', 'phone-applicants-new', 'phone-applicants-accepted', 'desk-applicants-done'],
  },
  feature15: {
    title: 'One feature, 15 s',
    kind: 'video',
    audience: 'workers',
    durationInFrames: 450,
    music: 'audio/music-15.wav',
    hit: 360,
    holdFrom: 12,
    formats: VIDEO_FORMATS,
    // The feature's own facts fill line and sub (facts.json: features).
    slots: {
      line: { facts: [] },
      sub: { facts: [] },
      ...SLOGAN,
      cta: { facts: ['cta-find-work'] },
      sample: SAMPLE,
    },
    cues: [[0, 60, ['hook']], [66, 186, ['line']], [186, 342, ['line', 'sub']], [360, 450, ['slogan1', 'slogan2', 'cta', 'url']]],
    screens: [],
  },
  static: {
    title: 'Poster',
    kind: 'still',
    audience: 'all',
    formats: STILL_FORMATS,
    slots: {
      line: { facts: [] },
      cta: { facts: ['cta-find-work', 'cta-post-job'] },
      sample: SAMPLE,
    },
    cues: [],
    screens: [],
  },
};

/** The objective an ad serves, and the templates that serve it. */
export const OBJECTIVES = {
  awareness: { templates: ['ad30', 'static'], audience: 'all' },
  worker_signups: { templates: ['ad30', 'feature15'], audience: 'workers' },
  employer_signups: { templates: ['hire20'], audience: 'employers' },
  feature: { templates: ['feature15'], audience: 'workers' },
};
/** With no active campaign, the objective of each new concept rotates through these. */
export const ROTATION = ['awareness', 'worker_signups', 'employer_signups', 'feature'];

export const isStill = (format) => STILL_FORMATS.includes(format);
export const seconds = (template) => (TEMPLATES[template].durationInFrames || 0) / FPS;

/** The Remotion composition of a template in a format: 'ad30-vertical', 'poster-square'. */
export const compositionId = (template, format) => (template === 'static' ? `poster-${format.replace('static-', '')}` : `${template}-${format}`);

/**
 * The font size at which the longest word of `text` fits `width` (Space
 * Grotesk Bold is about 0.53 em a character; 0.56 leaves room), never above `size`.
 */
export const GLYPH_EM = 0.56;
export const fitSize = (text, size, width) => {
  const longest = Math.max(1, ...String(text).split(/\s+/).map((w) => [...w].length));
  return Math.min(size, Math.floor(width / (longest * GLYPH_EM)));
};

/**
 * Whether the last two words of a headline fit `width` together at `size`, so
 * they may be held on one line (no word alone on the last line). Where they
 * don't ("Napište zaměstnavateli."), they must be free to wrap.
 */
export const keepLastTwo = (text, size, width) => {
  const words = String(text).trim().split(/\s+/);
  return words.length < 2 || [...words.slice(-2).join(' ')].length * GLYPH_EM * size <= width;
};
