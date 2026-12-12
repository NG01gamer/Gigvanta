# Gigvanta advertisements

Short videos about Gigvanta, made from the real website. Everything here runs
on your own computer or in CI. Nothing is published and no money is spent
unless a person approves it.

## What it makes

A 30-second advertisement in Czech and English. Each language comes in three
formats:

| Format | Size | For |
|---|---|---|
| vertical | 1080 × 1920 (9:16) | TikTok, Instagram Reels, YouTube Shorts, Facebook Reels |
| square | 1080 × 1080 (1:1) | Instagram and Facebook feeds |
| landscape | 1920 × 1080 (16:9) | YouTube, websites |

Each video comes with a poster image (`.jpg`) and captions (`.srt`).

**The story** follows a 120 BPM beat, so the cuts land on the music:

1. The hook (0–2 s).
2. The site in use: the home page, the job list, a job, an application with a short note being typed and sent, the application accepted, and the chat with its safety note for under-18s.
3. "Free. No fees."
4. The logo, the slogan, and **Find work · gigvanta.eu**.

## Honesty rules

- **Real screens only.** Every screen is the real website, captured by `capture/capture.mjs`. It runs against a local copy of the service filled with made-up sample data (`capture/seed.mjs`). The video says so on screen: "Shown with made-up sample data". Footage is never taken from, and sample data is never written to, the live service; both scripts refuse any address that isn't 127.0.0.1 or localhost.
- **Every claim comes from the live site.** The wording lives in `src/copy.json`. Its `_sources` section names the site text (in `website/i18n`) behind each claim. `check/check.mjs` checks that this text exists, and that the ad never uses words such as "guarantee", "verified" (employer verification is not open yet), "mobile app" or invented numbers.
- **No testimonials, statistics or reviews.** The ad contains no quotes and no figures, so none can be made up.
- **The music is our own.** `audio/make_music.py` composes it from scratch, along with the two sound effects. No licence is needed and nothing is downloaded. The track is 120 BPM in C major, 30 s long, and ends on a hit at 28 s where the logo lands.
- **Fonts and logo come from the repository:** Inter and Space Grotesk in `assets/fonts` (SIL OFL), and the logo path from `website/img/logo.svg`. The colours follow `docs/BRAND.md`.

## Make the videos

You need Docker (for the local stack), Node 22, Python 3 with numpy, FFmpeg and Chromium. Playwright's Chromium works: set `PLAYWRIGHT_BROWSERS_PATH` if it is not in the default place.

```bash
cd marketing
npm ci
python3 audio/make_music.py            # public/audio: music-30.wav, whoosh.wav, tap.wav
capture/run.sh                          # a fresh local stack "mkt", sample data, screens into public/footage
node render/render.mjs                  # out/<date>/: 6 videos, posters, captions (about 1 minute each)
node check/check.mjs out/<date>         # facts, length, size, loudness, black or frozen stretches
```

- **Fewer formats:** `node render/render.mjs --only ad30-cs-vertical,ad30-en-square` renders only those.
- **Single frames:** `node render/stills.mjs <dir> 40,300,880 ad30-cs-vertical` renders a few frames, for checking a layout.
- **Live preview:** `npm run studio` opens Remotion's preview.

**The local stack.** `capture/run.sh` uses its own stack, named `mkt`, on ports 573xx. It never touches the stack that the tests use. It resets the stack each time, so the footage is always the same sample data.

**Licences.** Remotion is free for individuals and for companies of up to three people. A bigger company needs a Remotion company licence ([remotion.dev/license](https://www.remotion.dev/license)). FFmpeg and Playwright are open source.

## Files

| Path | What it is |
|---|---|
| `capture/seed.mjs` | Sample accounts and jobs for a local stack: a café, a garden centre, a parent and a 16-year-old student. |
| `capture/capture.mjs` | Phone (390 × 844 at 3×) and desktop (1280 × 800 at 2×) screenshots, in both languages. It also records where the buttons and boxes are on screen, so the video can point at them. |
| `capture/run.sh` | Reset the stack, seed it, serve the site and capture, in one go. |
| `audio/make_music.py` | The original music and sound effects. |
| `src/Ad30.tsx` | The advertisement: scenes, timing and the three layouts. |
| `src/components/parts.tsx` | Phone and browser frames, captions, taps, highlights, and the chevron wipe taken from the logo. |
| `src/copy.json` | Every word in the ad, in both languages, with its sources. |
| `render/render.mjs` | Renders the videos, sets the loudness (-14 LUFS, -1 dBTP) with FFmpeg, and writes the posters and captions. |
| `check/check.mjs` | The fact and quality checks. They must pass before a video goes into the approval queue. |
