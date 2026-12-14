# Gigvanta advertisements

Short videos and posters about Gigvanta, made from the real website, checked
against what the site actually says, and put in a queue for a person to
approve. Nothing is published unless a person approves it in the marketing
dashboard, and nothing here can spend money on advertising.

## How it works, end to end

```
 every day 05:17 UTC (GitHub Actions)                       the dashboard (admins only)
 ┌──────────────────────────────────────────────┐           ┌────────────────────────────┐
 │ worker/generate.mjs                           │           │ approve or reject each ad, │
 │  settings: automation on? emergency stop off? │  queue    │ then schedule it on a      │
 │  footage: local stack, made-up sample data    │ ───────▶  │ platform and a time        │
 │  concepts: objective, template, hook, lines   │ pending_  └─────────────┬──────────────┘
 │  render (Remotion + FFmpeg), check every ad   │ review                  │ scheduled
 └──────────────────────────────────────────────┘                         ▼
 every hour at :23   worker/publish.mjs   posts what is due, through the official APIs
 every day 06:41     worker/metrics.mjs   views, likes, comments, shares; account state
                     sign-ups per day and utm link (a database trigger, no personal data)
                                    └──▶ learning: tomorrow's concepts favour what worked
```

1. **Settings.** The generator reads `marketing_settings`. With automation off,
   or the emergency stop on, it stops before doing anything.
2. **Objective.** Each concept serves the active campaign's objective, or, with
   no campaign running, the next in a daily rotation: awareness, worker
   sign-ups, employer sign-ups, a feature.
3. **Template and hook.** An epsilon-greedy bandit picks a (template, hook)
   pair: 80 % of the time the one with the best results so far, 20 % of the
   time a random one, so new hooks get tried. Results are each published ad's
   views per day and the sign-ups attributed to its link; one sign-up counts
   as much as 10,000 views a day. Variants A and B of a concept say the same
   lines with different hooks, so the comparison is fair.
4. **Lines.** Every line is a phrasing of a fact in `src/facts.json`, the
   allow-list of what Gigvanta can say today (see Honesty rules).
5. **Render.** Remotion draws the template with the concept's words and the
   real screens; FFmpeg sets the loudness for social video. Each video gets a
   poster frame and captions (`.srt`); posters are PNGs.
6. **Check.** `check/lib.mjs` checks every ad (below). An ad that fails never
   reaches the queue; the failure is in the activity log.
7. **Queue.** What passed is uploaded to the private `marketing` bucket
   (`ads/<date>/<id>.mp4|jpg|srt|png`) and added to `marketing_ads` as
   `pending_review`, with its check report, caption, hashtags and tracked link.
8. **Approval.** A person watches it in the dashboard and approves or rejects
   it. Only an approved ad can be scheduled, on one platform at one time.
9. **Publish.** Every hour the publisher posts the scheduled ads whose time has
   come. It checks the emergency stop before every post and never touches an
   ad no person reviewed. A platform without its secrets is skipped (the ad
   stays scheduled with a note); it never pretends to have posted.
10. **Measure and learn.** Every day the metrics worker reads each post's
    numbers from the platform. Sign-ups are counted by a database trigger as a
    per-day number per `utm_campaign` and `utm_source`, never linked to a
    person. Tomorrow's concepts use both.

**Attribution.** Every ad's link carries `utm_campaign` and `utm_source` (the
platform it is posted on). An ad of a campaign uses the campaign's link name;
an ad without one (an organic post) uses `organic-YYYY-MM`, the month the
generator made it (`src/concepts.mjs` `organicCampaign`). The database counts a
sign-up under a campaign's link name, or under `organic-YYYY-MM` of this month
or the last one in Prague (`20261227200000_marketing_organic.sql`); any other
name counts nothing, so an organic ad's sign-ups count until the end of the
month after the one it was made in. Link names starting with `organic-` are kept for
organic posts: a campaign can't take one. Learning (`learn`) gives each
per-day count to the live ads whose link has that name and whose platform is
that source, published up to 14 days before, shared by their views: an organic
month's sign-ups go to that month's organic ads only, a campaign's to its own
ads only. The dashboard's Results show organic posts as their own row per
month ("Posts without a campaign, December 2026").

**The activity log** (`marketing_events`, the dashboard's Log). Each worker
event has a `kind` and plain `details`. Every refusal, skip and failure of the
publisher has a stable `details.code` (`worker/publish.mjs` `PUBLISH_CODES`),
with fields such as `platform`, which the dashboard puts into words in Czech
and English: `not_scheduled` and `unknown_platform` (refused, the ad left as it
is), `not_connected` (skipped, the ad stays scheduled), `video_only`,
`too_long`, `tiktok_unaudited` (with `privacy` and `allowed`) and `no_post_id`
(failed), and `platform_error` (failed with the platform's own message in
`details.error`, redacted). `details.reason` and `details.error` keep the
English text for older readers, and the dashboard shows that text for older
events and codes it doesn't know. A note the publisher stores on an ad, or an
account's last error, starts with its code where it has one (`video_only: …`);
a platform's own message is stored as it is. A problem with the ad itself
(`video_only`, `too_long`) leaves the account's state alone. The generator's
and the metrics worker's events carry counts (`made`, `failed`, `files`,
`rows`) and, for a render that failed, the renderer's error text.

## Honesty rules

- **Only what the site says.** `src/facts.json` lists every claim an ad may
  make, each with short Czech and English phrasings and its sources: keys in
  `website/i18n/<lang>.json` and the phrases that must appear there. The check
  verifies each source and that **every number a phrasing uses is in its
  sources**. A fact can't be added without the site text that backs it.
- **Every line is a fact, word for word.** Each line of a concept carries its
  fact id, and its text must equal one of that fact's phrasings, in a slot of
  the template allowed to use that fact. Hooks come from the hook library
  (each tied to facts) or, optionally, from the Claude API, whose hooks must
  have an approved shape and may add no word but small ones to what the
  facts they name say (see below).
- **Never.** No word from the NEVER list (`facts.json`: "guarantee",
  "verified", "vetted", "mobile app", "smartphone", "thousands", "best",
  "most popular", "%", ...). Employer
  verification is not open yet: the only sentence about it is the site's own
  "every job shows whether its employer is verified", kept as a restricted fact
  that no template uses. There is no mobile app: the facts say website and an
  app for Windows and Mac.
- **No testimonials, statistics or reviews.** No quotes, no figures beyond the
  site's own (ages, hours, times), so none can be made up.
- **Real screens, sample data.** Footage is the real website captured by
  Playwright from a local copy of the service filled with made-up sample data
  (`capture/seed.mjs`). Every video and poster says so on screen. The capture
  scripts refuse any address other than 127.0.0.1 or localhost.
- **Own music.** `audio/make_music.py` composes the three tracks and the two
  sound effects from scratch; no licence is needed and nothing is downloaded.
- **Brand.** Inter and Space Grotesk from `assets/fonts` (SIL OFL), the logo's
  chevrons from `website/img/logo.svg`, the colours of `docs/BRAND.md`.

## What it makes

| Template | Length | For | Story |
|---|---|---|---|
| `ad30` | 30 s | people looking for work | hook, the front page, jobs, applying with a note, the application accepted, the chat's safety note, free, logo and **Find work** |
| `hire20` | 20 s | people hiring | hook, a job being posted (title typed, pay, minimum age), an applicant accepted, the finished job on a computer with its review button, free, logo and **Post a job** |
| `feature15` | 15 s | one feature | hook, the feature on its real screen with its fact (saved jobs, saved searches with daily emails, the "Under 18?" box on a job, the chat with its safety note), logo |
| `static` | poster | any | the hook as the headline, one fact, a real screen in a phone frame, logo, call to action |

Videos come in **vertical** 1080 × 1920 (TikTok, Reels, Shorts, Facebook
Reels), **square** 1080 × 1080 and **landscape** 1920 × 1080; posters in
**static-square** 1080 × 1080 and **static-vertical** 1080 × 1920. Every
video has the hook in its first second, animated captions, the brand, real
screens, the sample-data note, the call to action to gigvanta.eu, captions as
`.srt`, and music on a 120 BPM grid whose last hit lands the logo. Czech copy
uses vykání and gender-neutral wording.

**Voice-over (optional, off by default).** `render/tts.mjs` reads the ad's own
caption lines aloud through ElevenLabs' official API when `MARKETING_TTS=elevenlabs`
and `ELEVENLABS_API_KEY` and `ELEVENLABS_VOICE_ID` are set; the music ducks
under it, and `MARKETING_TTS_MAX_CHARS` (default 1,500 per run) caps the cost.
Without them there is no voice; no audio is ever faked. Another provider plugs
in as one more entry in `PROVIDERS`.

## The checks

`check/check.mjs` (and the generator, on every ad) checks:

- **facts.json** against the site: every source key exists, every phrase is in
  it, every number in a phrasing is in its sources, no NEVER word.
- **each concept**: every slot has one line; each line's fact may be used in
  that slot, is not restricted, and its text is one of the fact's phrasings;
  the hook is the library's word for word (or a Claude API hook that passes the
  checks below, stored so that its two lines joined with a space, as captions,
  the YouTube title and the voice-over join them, read as they do on screen);
  the hook speaks to the side the ad speaks to (a hook on a
  fact only employer ads use, such as `post-job` or `employers-lede`, only
  opens an ad that ends on **Post a job**; one on facts only worker ads use,
  only an ad that ends on **Find work**; never one on facts of both sides);
  the call to action points at gigvanta.eu; the hook opens the ad.
- **each video**: the template's length (± 0.2 s), 30 fps, the format's size,
  H.264 + AAC, -14 LUFS (± 1.5) with true peak at most -1 dBTP, under 60 MB, no
  black stretch, no frozen stretch before the end card, the poster frame, and
  captions that match the concept. **Each poster**: PNG of the format's size.

## The Claude API (optional, off by default)

`src/ai.mjs` asks Claude Haiku 5.5 for new hook phrasings only when **all** of
these hold: `ANTHROPIC_API_KEY` is set, an admin switched AI on in the
dashboard, and this month's recorded spend plus the call's worst case stays
within the monthly budget the admin set (0 to 50 USD). The model sees only
`facts.json` (ids, meanings, approved phrasings, the example hooks and the
NEVER list, each fact marked with the side it speaks to), never any user
content. It answers in JSON, and each hook is dropped unless all of these
hold:

- it names one to three facts that exist, are not restricted and hold
  without their context (`"hook": false` marks those that don't: the
  under-18 hours, the safety summary, the chat's safety note, which shows
  only in a chat between an adult and someone under 18 and as a hook reads
  as every chat with an adult, and the desktop app, whose headline over the
  phone every ad shows would read as a phone app);
- **it has an approved shape** in each language, because approved words in a
  new order, or with new punctuation, make new claims ("Pay directly / from
  Gigvanta.", "Free? / No. Fees."). One of:
  - *a split*: line 1, a space and line 2 give one approved phrasing (or one
    library hook built on its facts) character for character, capitals
    included. The break may stand for a ".", ",", ":" or ";" there (never a
    "?": "Hiring help / Free. No fees." reads as free help), and line 2 may
    add or drop a final "." or "!", never a "?". Line 1 may not end on a word
    that negates what follows ("no", "never", "doesn't"; "žádná", "bez",
    "ani", "ne"), so "Under 18: no / work between 22:00 and 6:00" fails, nor
    on a one-word sentence after another ("Hiring help? Free. / No fees.").
    Line 1 shows alone first, so a break inside a sentence may not put a
    negation on one line and a time on the other: "Under 18: no work /
    between 22:00 and 6:00" (no work at all) and "Je vám méně než 18? Po
    22:00 / se nepracuje." (night work) fail, "Under 18: / no work between
    22:00 and 6:00" and "Under 18? / No work after 22:00." pass;
  - *a question*: line 1 is one short question, or a few (at most five words
    in all, no "every", "never", "no", "only" or the brand), that only echoes its answer,
    line 2, a whole sentence of a fact's phrasing of two words or more,
    written exactly ("Free." alone is not one). Echoing means its words other
    than small words are a run of the answer's words in order, prepositions,
    conjunctions and clause words included and a number with the word before
    it ("Od 15 let?" for "Brigády pro mladé od 15 let", not "Do 15 let?"), and
    never the end of a clause without the word that opens it ("The employer
    replies?" does not echo "See when the employer replies"). The verbs a
    question opens with ("need", "want", "looking"; "potřebujete", "chcete",
    "hledáte", "máte") are part of that run, since they say whom the ad
    speaks to: "Need a job? / Post a job in a minute" fails. If the answer
    negates before the words the question echoes ("no", "never", "without";
    "žádný", "bez", "nikdy", "ne-"), the run reaches the end of its sentence:
    "Pay to apply? / Never pay to apply" and "Fees? / No fees." pass, "Does it
    pay? / Never pay to apply" fails. A line of a few questions passes only
    if each echoes the answer on its own too, since a viewer reads each by
    itself: "Tutoring? Dog walking?" and "Jobs? For young people?" pass, "Does
    it pay? To apply? / Never pay to apply" ("Does it pay?" answered "Never"),
    "When? The employer replies?" and "Kdo? Přihlásil se?" fail. In Czech only a noun's or adjective's
    case or number ending may change (brigáda, brigádu; mladé, mladí), never
    to or from a singular gendered ending (mladé is not mladá, mladý or
    mladou), never a verb's (Uložte is not Ulož; přihlásil is not přihlásila),
    a comparative (mladé is not mladší) or another word of the root (anglicky
    is not Anglie). Or the question is the question line of a library hook
    built on its facts ("Hledáte brigádu? / Bez poplatků.");
  - *two sentences*: each line is a whole sentence of a fact's phrasing, two
    words or more, written exactly; a sentence that says "every" or "only"
    ("každá", "jen") goes only with another of its own fact, since its reach
    would cover the other line ("Every job has a minimum age / Jobs for young
    people from 15").

  A sentence ends at ".", "!" or "?", so a phrasing loses nothing before a
  ":" or after a ",". A kept hook is stored with line 1 ending as in running
  text: a split gets back the mark its break stood for ("Help for a few
  hours," not "Help for a few hours", which joined reads as a few hours a
  day), and the first of two sentences its full stop ("Start with a few
  hours." / "Free. No fees.", whose title would otherwise read "Start with a
  few hours Free. No fees.": free hours). The concept check holds every ad to
  that;
- **no word but small ones that its facts don't say**: every other word is in
  their approved phrasings, or in a library hook built only on them. The free
  small words are articles, pronouns, prepositions, conjunctions, "is"/"do"
  and question words ("a", "the", "your", "is", "what"; "v", "pro", "vám",
  "je", "co"); not the verbs a question opens with ("need", "looking";
  "hledáte", "máte"), nor a Czech word with a gender ("ten", "ta"). In Czech
  a noun's or adjective's case or number ending may change, never its gender
  or a verb's ending (as above). The site sentences
  behind a fact don't count, since a word can mean something else on its own
  ("pravidla platí": the rules hold; "platí": pays);
- its Czech and its English rest on the same approved texts in the same shape
  (a fact's phrasings are parallel in the two languages), so the two can't
  say different things;
- it speaks to the side of the ads asked for: a hook on a fact only employer
  ads use opens only employer ads (and the poster beside them), one on facts
  only worker ads use only worker ads, one on facts of both sides none. Which
  side a fact speaks to is read from the templates' slots and the library
  hooks' audiences, not kept as a separate list; the concept check holds the
  stored ad to the same;
- it never speaks of an app and a phone together; no NEVER word, no number
  that isn't in its facts, no quotes, links, hashtags, emoji or symbols, two
  lines of at most 32 characters.

What this guarantees: every Claude API hook that is kept is, in both
languages and on the same approved texts, one approved phrasing of the facts
it names written exactly over two lines (never cut right after a negation,
nor between a negation and its time), two whole approved sentences, or one
whole approved sentence after a short question, or a few, each made of that
sentence's own words in order (plus small words), or of a library hook's
question line; its lines joined with a space read as on screen; and it opens
only ads for the side its facts speak to. What it doesn't: it doesn't judge
tone, nor every way two true lines can be read together beyond the rules
above. Line 1 shows alone for about 0.4 to 0.5 s before line 2, and the words
of each line rise in one by one, 3 frames apart, so even "Under 18: / no work
between 22:00 and 6:00" shows "Under 18: no work" for a moment (about 0.1 to
0.2 s) before its time. So it is a strong filter,
not the last word: every ad, a library or a Claude API one, still waits for an
admin's approval in the dashboard before anything is published.

"Every employer is vetted", "An app for your phone", "Gigvanta pays you",
"Students love it", "Nejoblíbenější brigády", recombined ones such as "Pay
directly / from Gigvanta." and ones that passed earlier versions of the check
("Free? / No. Fees.", "Under 18: no / Work between 22:00 and 6:00?", "Do 15
let? / Brigády pro mladé od 15 let", "Hiring help? / Free.", "Ulož si
hledání?", "Need a job? / Post a job in a minute", "Mladá od 15 let?", "Does
it pay? / Never pay to apply", "Does it pay? To apply? / Never pay to apply",
"Under 18: no work / between 22:00 and 6:00", "V chatu s dospělým / uvidíte
bezpečnostní tipy") are all dropped; `test/facts.test.mjs` and `test/ai.test.mjs` have
these and more, end to end. Every call's cost goes to `marketing_spend`; a call
is never retried, since one that timed out may still be billed. Any error means
the library is used. A dry run never calls it. One call costs well under a
cent.

## No paid advertising

There is no code path that creates a paid campaign or spends money on ads.
The paid budget is fixed at 0 in the database (a check constraint), and the
generator refuses to run if it ever isn't.

## Secrets

Secrets live only in GitHub Actions secrets (or your shell's environment),
never in the repository or the database, and never appear in a log or an error
message (`worker/rest.mjs` `redact`). Each step of `.github/workflows/marketing.yml`
gets only the secrets it needs.

| Secret | Used by | What |
|---|---|---|
| `SUPABASE_SERVICE_KEY` | all | the service key; without it the jobs explain and stop. `SUPABASE_URL` comes from the repository variable or the live project's address. |
| `ANTHROPIC_API_KEY` | generate | optional, see above |
| `ELEVENLABS_API_KEY`, `ELEVENLABS_VOICE_ID` | generate | optional voice-over, with the repository variable `MARKETING_TTS=elevenlabs` |
| `YOUTUBE_CLIENT_ID`, `YOUTUBE_CLIENT_SECRET`, `YOUTUBE_REFRESH_TOKEN` | publish, metrics | an OAuth client of type *Desktop app* with `youtube.upload` and `youtube.readonly`, authorised once by the channel owner (`tools/authorise.mjs youtube`, below). Uploads from an API project that hasn't passed YouTube's audit stay private; the repository variable `YOUTUBE_PRIVACY` can be `unlisted` or `private`. |
| `META_ACCESS_TOKEN`, `INSTAGRAM_USER_ID`, `FACEBOOK_PAGE_ID` | publish, metrics | a long-lived Page token with `instagram_basic`, `instagram_content_publish`, `instagram_manage_insights`, `pages_manage_posts`, `pages_read_engagement`, `read_insights` (Meta's app review); the Instagram professional account's id and the Page's id. Instagram fetches the video through a signed link that expires after an hour. |
| `TIKTOK_CLIENT_KEY`, `TIKTOK_CLIENT_SECRET`, `TIKTOK_REFRESH_TOKEN` | publish, metrics | an app with Login Kit and the Content Posting API (`video.publish`, `video.list`, `user.info.basic`), authorised once by the account owner (`tools/authorise.mjs tiktok`, below); the refresh token lasts a year. **TikTok must audit and approve the app before it may post publicly**; until then it can only post privately: set the repository variable `TIKTOK_PRIVACY=SELF_ONLY` to post privately meanwhile, otherwise the publisher fails with that reason. |

Each platform is optional: without its secrets it is "not connected" in the
dashboard and its scheduled ads wait.

**Getting the refresh tokens.** The account owner runs `tools/authorise.mjs`
once on their own computer. It shows a sign-in link, waits for access to be
allowed, and writes only the refresh token to stdout, so piped into `gh secret
set` it is stored without being shown (everything else goes to the terminal):

```bash
cd marketing
export TIKTOK_CLIENT_KEY=...                                  # from the TikTok app's page
read -rs TIKTOK_CLIENT_SECRET && export TIKTOK_CLIENT_SECRET  # typed, not shown
node tools/authorise.mjs tiktok | gh secret set TIKTOK_REFRESH_TOKEN --repo NG01gamer/Gigvanta
```

For TikTok, register `https://gigvanta.eu/` as the app's redirect URI (or set
`TIKTOK_REDIRECT_URI` to the one registered); after you allow access, TikTok
opens that page with a code in the address bar, and you paste the whole address
into the terminal. The code is single-use, expires within minutes and is
useless without the client secret. For YouTube (`YOUTUBE_CLIENT_ID`,
`YOUTUBE_CLIENT_SECRET`, then `node tools/authorise.mjs youtube | gh secret set
YOUTUBE_REFRESH_TOKEN …`) the browser comes back to this computer by itself.
TikTok and Google may hand out a new refresh token later; the publisher's log
says when to renew the secret.

## Costs

- **GitHub Actions**: free for a public repository. (For a private one, the
  daily generate run takes about 20 to 30 minutes and the hourly publish runs
  about a minute each: roughly 1,500 minutes a month, inside the Free plan's
  2,000.)
- **Supabase**: the database rows are tiny; the bucket is the cost to watch. A
  20 s vertical video is about 7 MB, so the default (1 concept, 2 variants, 2
  languages, vertical) adds about 30 MB a day. To stay within the free tier's
  1 GB, the generator removes the files of ads rejected or withdrawn over 14
  days ago and of ads published over 60 days ago (the rows, words, reports,
  post links and numbers stay). Review the queue: ads waiting for review keep
  their files.
- **Claude API**: optional and off by default; capped by the monthly budget.
- **Voice-over**: optional and off by default; capped per run.
- **Remotion**: free for individuals and companies of up to three people; a
  bigger company needs a Remotion company licence
  ([remotion.dev/license](https://www.remotion.dev/license)). FFmpeg and
  Playwright are open source.
- **Advertising**: none. Posting through the platforms' APIs is free.

## Run it

You need Docker (for the local stack), Node 22, Python 3 with numpy, FFmpeg
and Chromium (Playwright's works; set `PLAYWRIGHT_BROWSERS_PATH` if it isn't in
the default place).

```bash
cd marketing
npm ci
node --test 'test/*.test.mjs'           # unit tests (no network, no browser)
python3 audio/make_music.py             # public/audio: music-30/20/15.wav, whoosh.wav, tap.wav
capture/run.sh                          # a fresh local stack "mkt", sample data, screens into public/footage
node worker/generate.mjs --dry-run      # today's concepts rendered and checked into out/<date>/dry-run; nothing uploaded or written
node render/render.mjs --templates hire20,feature15,static --langs cs,en --sheets   # examples from the library
node check/check.mjs out/<date>         # facts, words, length, size, loudness, black or frozen stretches
```

- **Some formats only:** `--formats vertical,static-square`; **chosen hooks:** `--hooks hire-hours,alerts-daily`.
- **Frame sheets:** `--sheets` (or `node render/sheets.mjs out/<date>`) writes `<name>.frames.png`, one frame from each caption window.
- **Single frames:** `node render/stills.mjs <dir> 40,300,880 ad30-vertical,hire20-square --lang en`.
- **Live preview:** `npm run studio` opens Remotion's preview.
- **The real thing:** with `SUPABASE_URL` and `SUPABASE_SERVICE_KEY` set,
  `node worker/generate.mjs` fills the queue, `node worker/publish.mjs`
  posts what is due, `node worker/metrics.mjs` collects the numbers. In CI,
  Actions → Marketing → Run workflow offers dry-run, generate, publish and metrics.

**The local stack.** `capture/run.sh` uses its own stack, named `mkt`, on ports
573xx, resets it each time and runs without any live secret, so the footage is
always the same sample data and never comes from the live service.

## Files

| Path | What it is |
|---|---|
| `src/facts.json` | The allow-list: facts with phrasings and site sources, the hook library, the features, the NEVER list, hashtags. |
| `src/story.mjs` | Builds a concept (hook + one line per slot, each with its fact id), its storyboard and captions. |
| `src/concepts.mjs` | Objectives, the bandit, line choices, variants, captions per platform, tracked links. |
| `src/ai.mjs` | The optional Claude API hooks, budget and checks. |
| `src/templates/specs.mjs` | The templates: length, formats, music, slots and the facts each may use, caption windows. |
| `src/templates/*.tsx` | The compositions: `Ad30`, `Hire20`, `Feature15`, `Poster`, and their shared parts (`common.tsx`). |
| `src/components/parts.tsx` | Phone and browser frames, captions, taps, rings, the chevron wipe, the logo. |
| `capture/` | Sample data (`seed.mjs`), screen capture (`capture.mjs`), and both in one go (`run.sh`). |
| `audio/make_music.py` | The original music and sound effects. |
| `render/lib.mjs`, `render/render.mjs` | Rendering, loudness, poster frames, captions, frame sheets. |
| `render/tts.mjs` | The optional voice-over. |
| `check/lib.mjs`, `check/check.mjs` | The fact and quality checks. |
| `worker/generate.mjs` | The daily generator (and `--dry-run`), and the bucket's clean-up. |
| `worker/publish.mjs` | The publisher. |
| `worker/metrics.mjs` | The metrics collector. |
| `worker/platforms/` | YouTube Data API v3, Instagram and Facebook Graph API, TikTok Content Posting API. |
| `tools/authorise.mjs` | gets the TikTok and YouTube refresh tokens, once, on the account owner's computer. |
| `worker/rest.mjs` | The database and file store client, and the secret redaction. |
| `test/` | Unit tests with a stand-in database and mocked platform APIs. |

The database tables, the bucket, the admin functions and the dashboard live in
`supabase/migrations` and `website/`.
