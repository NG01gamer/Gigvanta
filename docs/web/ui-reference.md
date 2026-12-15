# Gigvanta web: UI reference

The desktop app's look, fixed lists, limits and wording for every screen, collected
for the website so both say the same thing. Collected on 2026-12-07 from
qml/themes/{Theme,Labels}.qml, qml/pages/*.qml, qml/components/*.qml, src/services,
src/models, src/online/OnlineService.cpp, src/utils/Formatting.cpp, supabase/migrations
and the website as it was before the web version (one index.html page).
[../WEB_DESIGN.md](../WEB_DESIGN.md) wins where this reference and the design differ.
"App" below means the desktop app. Quoted text is the app's English wording. The web uses
the same wording in English and translates it into Czech. It does not copy wording or
looks from other job sites.

---

## 0. Starting point (the website before the web version)

1. **There is no CSP meta tag today** (checked with Playwright: none in the DOM). The design
   asks for a strict one. It must allow `connect-src` to the Supabase URL and
   `https://api.github.com` (download version check). `img-src 'self' data:`, fonts and
   styles must be `'self'` only, and scripts must be `'self'` modules with no inline script.
   The current page's inline `<script>` and `<style>` must move to files or get hashes.
2. **Pages workflow coupling.** pages.yml rewrites `website/index.html` with Python and
   **asserts these exact strings exist**:
   `<meta name="gigvanta:supabase-url" content="">`,
   `<meta name="gigvanta:supabase-anon-key" content="">` and
   `<meta property="og:image" content="img/find.webp">`.
   The workflow publishes the whole `website/` folder as-is: there is no build step and
   the files are served by path. The trigger is a push to main/master on `website/**` or
   the workflow itself, plus after "Build & release" on a `v*` tag, plus manual dispatch.
   New JS/JSON files under `website/` need no workflow change. If the meta tags move to
   another file, the workflow must change with them.
3. **Share-link contract.** The app builds links as
   `<MW_WEBSITE_URL without #>#/job/<uuid>` and `#/profile/<uuid>` from 1.2
   (OnlineService::shareLink); 1.1 and older built `#job-<uuid>` and `#profile-<uuid>`.
   Links already pasted around use those older forms, so the `#/...` router must keep
   accepting `#job-<uuid>` and `#profile-<uuid>` (case-insensitive UUID) and redirect
   them to `#/job/<uuid>` and `#/profile/<uuid>`.
   The app's deep links are `gigvanta://job/<uuid>` and `gigvanta://profile/<uuid>`.
   The old `microwork://` scheme is still accepted but never shown.
4. **The website and the app disagree in a few places today.** The web should follow the
   app:
   - relative time: app "just now / N min ago / N h ago / yesterday / N d ago / d MMM yyyy,
     HH:mm"; website "today / yesterday / N days ago / d Mon yyyy";
   - avatar colours: the app maps pre-brand colours (for example the server default
     `#4F7CAC` becomes `#5F7480`). The website uses the raw hex;
   - the website says "Accounts are not verified" in several places. Once verification
     exists, these lines must become per-employer badges (design).
5. **Hidden categories live on the server** (`private_details.hidden_categories text[]`,
   at most 50 entries of up to 100 characters). Filtering is done by the client
   (app: SafetyService::jobVisibilityClause). The web must apply it everywhere jobs are
   listed and on Apply.
6. **No visible "MicroWork" and no "build it yourself"** anywhere in index.html now
   (checked). Settings.qml:231 says "made without an online account" (fixed).
7. Headless check (Playwright, chromium, python http.server on website/, Supabase mocked
   with page.route). The site works. There are no console errors. On Windows the
   "Windows" card is marked "Your computer". The live section stays hidden without
   Supabase config, and `#job-` stays on home. With config, job and profile share pages
   render, the title becomes "<job> · Gigvanta", focus moves to the h1, the missing-job
   state works, and Back returns home. At 360 px the nav is hidden (`display:none`, no
   menu), the header button reads "Install", the hero reads "Get it for your computer",
   and there is no horizontal overflow. There is no skip link. `<html lang="en">` is fixed.

---

## 1. Visual identity to keep

**Tokens** (Theme.qml = website :root; the dark theme is the default look).

| token | dark | light | use |
|---|---|---|---|
| background / --bg | #111310 | #F5F5EF | page |
| surface | #292D27 | #FFFFFF | cards, dialogs, menus, forms |
| surfaceAlt | #32372F | #ECECE4 | hover on surface, input fill |
| border / --line | #2E332C | #E2E2D9 | hairlines |
| borderStrong | #767D70 | #878B7E | inputs, outlines |
| text / --fg | #F2F3EC | #111310 | |
| textMuted | #ABB1A4 | #50564C | |
| textFaint | #9DA396 | #62675C | still at least 4.5:1 |
| accent (lime) | #C5F653 | #C5F653 | **fills only**, with ink text #111310 on top |
| accentHover | #D4FA7C | #B9EE3C | |
| accentBorder | transparent | #9CC52F | 1 px edge on lime fills in light |
| accentText | #C5F653 | #4A6400 (olive) | links, selected text, focus ring |
| accentSoft | #232B15 | #E8F6C2 | selected row, own chat bubble |
| success (mint) | #6FD9B4 | #187552 | never lime |
| warning | #F4BD50 | #8C5B00 | in-progress dot |
| danger (coral) | #FF8A7A | #C2362B | errors; dangerFill #CF3A3E / #C2362B with white text |
| demo stamp | #F4BD50 | #8C5B00 | "DEMO" |
| counter pill | lime + ink | ink + lime | unread counts |
| toast | inverse surface (#F2F3EC / #111310) | | stripe: lime info, #6FD9B4 success, #FF8A7A danger |

Status dot colours (Labels.statusColor): accepted = accentText; in_progress = warning;
completed = success; rejected, cancelled and closed = danger; pending, open, withdrawn and
draft = muted. The word always goes next to the dot, so colour is never the only cue.

**Type.** Space Grotesk (500, 700) for headings, Inter (400, 600) for body. Latin-subset
WOFF2 files are in website/fonts with a shared unicode-range (covers Czech diacritics:
U+0000-024F). App scale: 12/13/14/16/22/32/44/60 px. Heading tracking: about -2.5% at
display sizes. Body line height 1.5, headings 1.1. Sentence case everywhere. The only
uppercase label is the DEMO stamp (letter-spacing 1.2 px). Pay figures use the heading
face, bold, tabular numbers, with the unit small and muted.

**Shape and space.** 4 px base (4/8/12/16/24/40/56/80). Radii: tags 3, buttons and
inputs 8, cards and dialogs 12, hero 16. The website uses pill (999 px) buttons. Keep the
website's look for the site and use the app's radii inside the web app, or choose one and
use it consistently. Control height 40 (compact 32). On the web keep at least 44 px touch
targets. Content max 1200, text columns max 720.

**Motion.** 140, 180 and 220 ms, ease-out cubic, entrance offset 8 px. Everything goes to
0 under reduce motion (website: `prefers-reduced-motion` already kills transitions).
There are no loops except the spinner.

**Logo and wordmark.**
- Mark: two nested forward chevrons on a 512 grid, path
  `M136 170 L202 170 L288 256 L202 342 L136 342 L222 256 Z M186 124 L252 124 L384 256 L252 388 L186 388 L318 256 Z`.
- Tile version (website/img/logo.svg, favicon, apple-touch-icon): ink rect x/y 16,
  480×480, rx 112, lime chevrons. The website header uses the tile (28 px, radius 7) plus
  the word.
- App lockup (Wordmark.qml): bare chevrons in accentText (lime on dark, olive on light)
  plus "gigvanta." in Space Grotesk Bold, lowercase, tracking -2%, with **the period in
  accentText**. Slogan "Start small. Go further." in muted text under it.
- The rebrand audit notes the tile and bare-mark inconsistency. On the web, use the
  tile in the header and favicon, as the site does now.
- Chevron motif `#chev` (16×16 double chevron) as a list marker or section marker, used
  sparingly.
- The spelling is always "Gigvanta" in prose and "gigvanta." in the wordmark.

**Imagery.** website/img/{find,home,ehome}.webp plus light variants, switched with
`<picture media="(prefers-color-scheme: light)">`. Theme: the website follows the OS.
The design asks for a manual theme switch on the web. The switch needs to override the
`@media` rules, for example with `data-theme` on html.

---

## 2. Current website (index.html) structure

- Head: meta charset and viewport (`viewport-fit=cover`); title "Gigvanta"; description;
  meta `gigvanta:repo` (empty = derived from `*.github.io` host + first path segment);
  `gigvanta:supabase-url` and `gigvanta:supabase-anon-key` (empty, filled by the
  workflow); favicon and apple-touch-icon; og:title "Gigvanta: start small, go further",
  og:description, og:image (made absolute, og:url added by the workflow). Inline
  `<style>` (about 270 lines) with :root tokens and an `@media (prefers-color-scheme: light)`
  override.
- Body:
  - SVG sprite (`#chev`, `#dl`).
  - Sticky `header.site-header`: brand link, `nav.site-nav` (How to install, What it does,
    Questions; hidden under 760 px), "Download" CTA (`data-header-cta`).
  - `main#top` with these sections:
    - hero: h1 "Start small. / Go further." (second line in accentText); lede; big
      download button; "Free · version x · requirements"; other-OS link;
    - `#install`: two `os-card`s with 3 numbered steps each. The current computer's card
      is marked with `.is-yours` and the "Your computer" pill. Below: portable ZIP and
      the reassure row;
    - `#live` (hidden until data): "Newest on Gigvanta", 6 jobs and 4 posts;
    - `#what`: "One app, two sides." with worker and employer lists plus screenshots;
    - `#faq`: 6 `<details>` items;
    - closing CTA.
  - `main#detail` (hidden, `aria-live=polite`): back link "← Gigvanta home" and
    `#detail-body`. Exactly one of the two `<main>` elements is visible.
  - footer: brand, slogan line, version, Releases link.
- Script (an IIFE, no libraries):
  - **Downloads:** works out the repo and detects the OS (Mac, Windows, or handheld:
    Android/iPhone/iPad/Mobile or a touch Mac). It links `[data-asset]` to
    `github.com/<repo>/releases/latest/download/{Gigvanta-Setup.exe, Gigvanta-Portable.zip,
    Gigvanta-macOS.dmg, SHA256SUMS.txt}`. It reads the GitHub `releases/latest` API. If any
    file is missing from that release, every download button points to `/releases` and
    the static "latest version" text stays. Otherwise it fills in "version X" and the
    setup size in MB.
  - **Live data:** anon REST with `apikey` and `Authorization: Bearer anon` on
    `public_jobs?select=*&order=created_at.desc&limit=6` and `public_feed?...limit=4`.
  - **Share pages:** `#job-<uuid>` loads `public_jobs?id=eq.<uuid>`. `#profile-<uuid>` loads
    `profiles` (id, display_name, role, avatar_color, bio, skills, location, created_at),
    plus `public_jobs` by employer, `reviews?select=rating`, and `public_feed` by author
    (limit 5).
  - **States:** "This job isn't available" / "This profile isn't available" with "It may
    have been filled, removed, or made private." If loading fails: "Couldn't load this
    page" with "Check your connection and try again." and a "Try again" button. A
    secondary button reads "See the latest jobs" when the live list exists, otherwise "Go
    to the Gigvanta home page".
  - **Buttons:** on a desktop OS, "Open in Gigvanta" (`gigvanta://kind/id`), "Download
    Gigvanta" and "Copy link". Elsewhere, "Get Gigvanta for your computer" and "Copy
    link". Copy link falls back to `prompt()` and shows "Link copied" for 2 s.
  - **Router:** `routeGen` drops answers that arrive late. It remembers the home scroll
    position, hash and focus, and puts them back on return. It sets
    `history.scrollRestoration='manual'`. Focus goes to the back link and then to the
    h1, but only if the user has not moved focus. Jumps skip smooth scrolling.
  - **Helpers to port:** `el()` sets textContent only. `payFigure` formats with
    `Intl.NumberFormat('cs-CZ')` and adds `Kč/h` or `Kč fixed`. `place()`.
    `durationText()` gives "Ongoing (Sat+Sun)". `avatar()` / `discColors()` pick white
    or ink initials for 4.5:1 contrast. Demo handling: a "(Demo)" prefix is stripped and
    a DEMO tag is shown.
- **Accessibility present:** focus-visible outline 2 px accentText, `scroll-padding-top`
  72 px, reduced motion, alt texts, labelled os-cards, 44 px buttons, `<details>` FAQ,
  and an `aria-live` detail region.
- **Accessibility missing:** skip link, mobile menu, lang switching, a manual theme
  switch.

---

## 3. Fixed lists and formats

**Categories** (exact stored values, the server CHECK `jobs_category_canonical`, in this
order): Tutoring, Programming, Graphic design, Pet sitting, Gardening, Photography,
Event assistance, Retail assistance, **Social media management**, Freelancing, Household
assistance. URL keys from CategoriesListModel: tutoring, programming, graphic-design,
pet-sitting, gardening, photography, event-assistance, retail-assistance, social-media,
freelancing, household-assistance. The stored value stays English; the web translates
only the label.

**Locations** (exact stored values, the server CHECK `jobs_location_canonical`, not valid
for older rows, so show unknown values as they are), in three groups and this order:
- **Prague** ("Praha"): "Praha 1" … "Praha 10";
- **Outside Prague** ("Mimo Prahu"): Brno, Ostrava, Plzeň, Liberec, Olomouc, České
  Budějovice, Hradec Králové, Ústí nad Labem, Pardubice, Zlín, Jihlava, Karlovy Vary,
  Kladno, then "Jinde v ČR" (label "Elsewhere in Czechia" in English);
- **Online**: "Online", always remote (the server ticks `remote`; the form ticks and
  locks the switch).
Values are stored in Czech as they read; only "Jinde v ČR" is translated. The filter
starts with "Any location", then "All of Prague" ("Celá Praha") and Praha 1–10,
"Anywhere outside Prague" ("Všude mimo Prahu") and each place outside it, then "Online".
In the app the list comes from `core/Locations` (JobsService::locationChoices and
locationFilterChoices); its combo boxes show each group's name above its places, as a
heading that can't be chosen, and a screen reader hears a place with its group ("Brno,
Outside Prague"). The app is in English, so it shows "Elsewhere in Czechia" too.
Web addresses: `loc=1`..`loc=10` (Praha N, as before), `loc=prague`, `loc=outside`,
`loc=online`, `loc=elsewhere`, and a place's name in lower case without accents, spaces
as hyphens (`loc=plzen`, `loc=usti-nad-labem`).
Profiles have a free-text location (at most 80 characters in the app, 200 on the server,
placeholder "Praha 2").

**Duration kind** (`duration_kind`): hours "A few hours", day "One day", days "Several
days", ongoing "Ongoing". Free-text `duration` ("Schedule details", at most 100). Shown
as "Kind (schedule)", or either one alone.

**Experience** (`experience_level`): none "No experience needed", some "Some
experience", experienced "Experienced".

**Minimum age:** form choices "15+ (anyone)", "16+", "18+ (alcohol, late evenings)" give
15/16/18 (the server allows 15–21). Cards show "Age N+" only when N > 15. The detail page
always shows "Age N+".

**Pay:** `payment_type` hourly|fixed, `payment` > 0 (numeric 12,2). Format: Czech
grouping with **U+202F narrow no-break space**, no decimals when whole, then " Kč" plus
"/h" for hourly. PayFigure splits this into the number plus a unit, "Kč/h" or "Kč fixed".
Short form for big totals: "12,3 tis. Kč", "mil.", "mld.". Post-job input takes whole
crowns: "Enter the pay in whole crowns, for example 1500".

**Place** (Labels.placeParts):
- place + remote: "Praha 2 · Remote possible" (job page: "Can be done remotely");
- place only: "Praha 2", "Brno", "Elsewhere in Czechia";
- Online: just "Online";
- no place: "Remote", or "In person" when the job is not remote.

**Relative time** (fmt::relativeTime), by calendar day in local time: "just now"
(< 60 s), "N min ago", "N h ago" (still today), "yesterday", "N d ago" (< 14 days), then
"d MMM yyyy, HH:mm". "Member since MMMM yyyy". Lines like "Posted …", "Draft created …",
"Applied …" and "Updated …" use it.

**Application status labels:** Pending, Accepted, In progress, Completed, Rejected,
Withdrawn.

**Demo content:** text starting "(Demo)" shows the DEMO stamp, and the prefix is hidden.
Demo accounts are app-only. The web only shows the stamp on seeded rows.

**Names:** a private profile shows "First L." (server `display_name`). A deleted account
shows "Former member". A review without a name shows "Anonymous".

**Age arithmetic:** only the birth year is stored. Age = Prague year − birth year − 1
(conservative), with the year counted in Europe/Prague. "We count your age as of 1
January". Workers see and apply only to jobs with `min_age` ≤ their age (server:
`viewer_max_age`). Employers count as adults towards minors.

---

## 4. Limits (client check, then the server)

| field | app limit | server | message |
|---|---|---|---|
| full name | 2–80 | 1–100 | "Enter your full name" / "Keep your name to 80 characters or fewer (N over)." |
| email | `^[^\s@]+@[^\s@]+\.[^\s@]+$` | | "Enter a valid email address" |
| password | ≥ 8 (sign-in accepts ≥ 4) | | "Use at least 8 characters" |
| birth year (worker) | thisYear−100 … thisYear, age ≥ 15 | 1900–2100 | "Enter the year you were born, e.g. 2008" / "You need to be at least 15 to join as a worker" |
| birth year (employer) | thisYear−100 … thisYear, age ≥ 18 | required, age ≥ 18 (sign-up and `rpc/confirm_birth_year`) | "Enter the year you were born, e.g. 1990" / "Employers on Gigvanta must be 18 or over." |
| bio | 1000 | 2000 | "Keep your bio to 1000 characters or fewer (N over)." |
| experience | 2000 | 2000 | "Keep this to 2000 characters or fewer (N over)." |
| skills (profile) | ≤ 15 items, each ≤ 40, deduplicated | 1000 | "List at most 15 skills." / "Keep each skill to 40 characters or fewer." |
| phone | `^[+0-9 ()-]{0,20}$` | 32 | "Use digits, spaces, +, - and brackets (up to 20)." |
| job title | 1–120; to publish ≥ 8 and 2 words | 1–200; to open ≥ 8 and 2 words (`job_title_short`) | "Enter a title." / "Keep the title to 120 characters or fewer." / "Use at least 8 characters and 2 words that say what the work is, for example “Raking leaves in a garden”." |
| description | required, ≤ 5000; to publish ≥ 120 characters and 20 words, not repetitive | 10000; to open the same (`job_description_short`, `job_description_repetitive`) | "Describe the job." / "Write at least 120 letters and digits (spaces count, punctuation doesn't) and 20 words: the tasks, the place, who the job suits and what to bring." / "The description repeats itself or the title. …" |
| pay (to publish) | hourly ≥ the minimum wage of the job's dates (135 Kč in 2026, 149 Kč from 1 January 2027 in whole crowns) and ≤ 2,000 Kč; fixed ≤ 200,000 Kč | `job_pay_unrealistic` (134.40 / 148.30 Kč exactly) | "Hourly pay must be at least {min} Kč, the Czech minimum wage for this job's dates." / "Hourly pay can be at most 2000 Kč." / "A fixed pay can be at most 200000 Kč." |
| when (to publish) | times for one day, a run of dates and every week; ≤ 48 h in 7 days for 18+ | `job_schedule_incomplete`, `job_schedule_unrealistic` | "Add the start and end times." / "A job can ask for at most 48 hours of work in any 7 days." |
| category, location | required | canonical | "Choose a category." / "Choose a location." |
| payment | > 0, whole Kč | > 0 | "Enter a payment greater than zero." |
| duration kind | required | enum | "Choose how long the job takes." |
| schedule | required, ≤ 100 | 100 | "Enter the schedule, e.g. 2 h / week, Saturday morning." |
| job skills | ≤ 1000 total | 1000 | "Keep the skills to 1000 characters or fewer in all." |
| experience level | required | enum | "Choose the experience level." |
| min age | 15/16/18 | 15–21 | "Minimum age must be between 15 and 21." |
| cover message | ≤ 2000, optional | 2000 | "Keep it to 2000 characters or fewer (N over)." plus a live "N characters left" counter |
| message | 1–4000 | 1–4000 | "Messages can be up to 4000 characters (N over)." / "Write a message first." |
| post | 1–1000 | 1–1000 | "Posts can be up to 1000 characters." |
| comment | 1–500 | 1–500 | "Comments can be up to 500 characters." |
| review | rating 1–5, comment ≤ 1000 | same | "Keep your review under 1000 characters." |
| report details | ≤ 1000, reason required | reason ≤ 1000 | "Keep the details to 1000 characters or fewer (N now)." Stored as "Reason: details". |
| hours worked | > 0, ≤ 1000, 2 decimals | | "Enter hours up to 1000, with at most 2 decimals, like 3.5" |
| hidden categories | | ≤ 50 × 100 | |

Server rate limits (new account under 1 day old / established: profile 1 day old or more), refused with 429 and
hint `rate_limit`:

| kind | per | new | established |
|---|---|---|---|
| message | 1 min | 15 | 30 |
| message | 1 h | 150 | 400 |
| conversation | 1 h | 10 | 30 |
| conversation | 1 day | 20 | 100 |
| contact_check | 1 h | 10 | 30 |
| contact_check | 1 day | 20 | 100 |
| post | 1 h | 10 | 20 |
| comment | 1 h | 30 | 60 |
| report | 1 h | 15 | 30 |
| application | 1 day | 30 | 100 |

Lists page by 20 ("Show more jobs" / "Show more applications" / "Show more posts", with
"Showing N of M …").

---

## 5. Screens

### 5.1 Navigation
- **App sidebar order:** Home, Find work, Community, Post a job*, My jobs*, My
  applications†, Saved jobs†, Messages (unread counter), Profile, Settings.
  (\* employers only, † workers only.)
- **Top bar:** page title, "Search jobs…" (Enter opens Find work with the term),
  notifications bell ("Notifications, N unread") and the account menu (Profile, Settings,
  Sign out).
- Use "Sign in" / "Sign out" everywhere.
- **Web:** a phone needs a bottom bar or menu. Signed out: Find work, Sign in, Create
  account, language, theme.

### 5.2 Sign in
- Fields "Email" and "Password" (placeholder "Your password"). Link "Forgot your
  password?". Button "Sign in" ("Signing in…"). Then "No account yet?" with "Create one".
- Pre-checks: "Enter the email address you signed up with." / "Enter your password. It
  has at least 4 characters."
- Server errors (friendlyAuthError):
  - "Can't reach Gigvanta. Check your internet connection."
  - "That email and password don't match an account."
  - "Confirm your email address first: open the link we sent you."
  - a suspended account (Auth's `user_banned`): "Your account is suspended. To ask about
    it, write to <contact>." (`rpc/suspension_contact`, asked signed out), or "… use the
    contact details on Gigvanta's website." while the owner has set no address. Web and
    desktop alike.
- Brand side: "Czechia · short-term work", "Small jobs that\nlead somewhere.", "Tutoring,
  dog walking, help at events. Paid work for students and young people, posted by people
  nearby." The demo-account panel is app-only.

### 5.3 Create account
- Heading "Create your account". Choice "I want to": **Find work** / **Hire people**
  (role worker / employer).
- Name label: "Full name" (placeholder "Eva Nováková") or "Name or organisation" ("Café
  Letná").
- "Email". "Password" ("At least 8 characters").
- "Year of birth", for both roles (employers since `20261224100000_minor_privacy.sql`).
  Hint "Four digits, for example <thisYear−18>" for workers and "<thisYear−30>" for
  employers (a year that role may enter). Note for workers "Workers must be at
  least 15. We count your age as of 1 January and show only jobs you're allowed to do.";
  for employers "Employers must be 18 or over (Czech law). We count your age as of
  1 January. Nobody else sees your year of birth." An employer under 18 gets "Employers
  on Gigvanta must be 18 or over." on the field, before anything is sent.
- Brand side: "Join as a worker" / "Join as an employer". Worker: "Find small jobs in
  Prague and across Czechia, apply and message the people who post them." Employer:
  "Post a small job in Prague, elsewhere in Czechia or online, and message the people
  who apply."
  - Line: "Gigvanta doesn't handle payments or check employers. You agree on pay directly
    with each other." **This must change once verification ships.**
- Public notice. Worker: "Your account is stored online. Your profile starts private.
  From 18 you can make it public in Settings: then your name, profile, reviews and posts
  are public on the web, also to people who aren't signed in. Under 18, your profile stays
  private, and people who aren't signed in never see it." The employer version: "Your account is stored online. Your name, profile,
  reviews, posts and open jobs are public on the web, also to people who aren't signed in."
- Button "Create account" ("Creating your account…"). "Already have an account?" with
  "Sign in".
- Worker only, under the year of birth: "New profiles start private: people see only
  your first name and initial, for example Eva N. You can make yours public in Settings
  once you're 18 or over." (`signup.privateNote`)
- On submit, focus goes to the first invalid field.
- Signup: `POST /auth/v1/signup` with data `{full_name, role, birth_year}`. A trigger
  creates the profile and private_details.
- With email confirmation on: "Almost done: open the link we sent to <email>, then sign
  in." (shown in success colour).
- Errors:
  - "There's already an account with that email. Sign in instead."
  - "Choose a longer password (at least 8 characters)."
  - "Gigvanta couldn't create the account. Check your details and try again." (5xx)
  - When the answer carries a session (email confirmation off), `rpc/my_suspension` is
    asked with it first. A suspended account's session is ended (`logout?scope=local`)
    and never stored, and the form shows the sign-in screen's "Your account is
    suspended …" sentence with the contact address.

### 5.4 Forgot password (dialog, two steps)
- Step 1: "Reset your password". Body "Enter the email you signed up with. We'll email
  you a code to choose a new password." Button "Send code".
  - Result: "If <email> has a Gigvanta account, we've sent it an email with a code. It
    can take a minute or two to arrive." plus " Enter the code from it and your new
    password."
- Step 2: "Choose a new password". Fields "Code from the email" (hint "The digits from the
  email we sent you."; numeric keyboard, `autocomplete="one-time-code"`), "New password", "New
  password again" ("The two passwords aren't the same."). Link "Didn't get it? Send a new
  code". Button "Set password and sign in" ("Please wait…").
- Flow: `/auth/v1/recover`, then `/verify {type: recovery, token}`, then `PUT
  /auth/v1/user`.
- The code has 8 digits and works for 15 minutes (`supabase/config.toml`; the hosted
  project may still send 6 digits for an hour until its dashboard is changed). The website
  takes 6 to 10 digits, spaces dropped ("Enter the whole code from the email, digits
  only." before anything is sent); the desktop takes any code and lets the server judge.
- Errors: "Enter the code from the email." / "That code isn't right or has expired. Ask
  for a new one."
- Done: "Password changed. You're signed in."

### 5.5 Find work (no sign-in needed on the web)
- Filter panel "Filters" with "Reset filters":
  - search "Search jobs…" (accent- and case-insensitive, NFKD fold, matches title,
    description, skills and employer name);
  - "Category": pills, starting with "All categories". Hidden categories are not shown;
  - "Location": select "Any location", then the three groups (see Locations);
  - "Remote only" switch;
  - "Duration": "Any duration" plus the 4 kinds;
  - "Experience": "Any experience" plus 3;
  - "Pay": "Any pay" / "Hourly rate" / "Fixed price". When a type is chosen, a slider
    appears: "Minimum hourly rate" (0–600, step 50, "N Kč/h") or "Minimum price"
    (0–6000, step 250).
- A location and "Remote only" combine (AND); "Remote only" includes Online jobs.
- Results header: count "N open job(s)". Active-filter summary joined with " · ", for
  example "Remote only", "Hourly rate from 200 Kč/h", or "No filters".
- "Sort": "Newest first" / "Highest pay" / "Lowest pay". Pay sorts group by type with the
  hint "Hourly rates first, then fixed prices". Jobs without pay go last; ties go
  newest-first.
- Empty state: "No jobs match these filters" / "Remove a filter or search for a shorter
  word." with "Reset filters". If the selected category is hidden: "You've hidden
  <Category>" / "Jobs in this category are hidden in Settings > Hidden categories." with
  "Open Settings".
- Visibility (signed in): no blocked employer (either direction), nothing the user
  reported, nothing auto-hidden (3 reporters or `hidden`), `min_age` ≤ the user's age,
  no hidden categories. Anonymous users see `public_jobs` (open, not hidden, no private
  employers).
- Web additions: "suitable for my age", a "one-off" chip (duration_kind hours|day), and
  the verified badge.

### 5.6 Job card
- Category; title; employer avatar and name (links to the profile); rating (or "No
  ratings yet"); description excerpt.
- Meta: place · duration · "Age N+" (when > 15). Skills: up to 5, then "+N more".
- Pay figure on the right.
- Save star: tooltip "Save job" / "Remove from saved jobs". Workers only.
- "Apply" (accessible name "Apply for <title>"), "Applied", or the "Closed" badge.
  Employers see no Apply button.

### 5.7 Job detail
- Eyebrow: category (" · Demonstration listing" on demo jobs). Title. Pay figure, labelled
  "Hourly rate" / "Fixed price".
- Meta: place (long form), duration, experience, "Age N+", "Posted <ago>" (or "Draft
  created"). The "Draft" or "Closed" badge where it applies.
- Employer: name link, "★ x.x", or "no ratings yet".
- Sections: "About this job"; "Skills"; "Employer reputation" (average "from N
  review(s)", or "No reviews yet. Reviews appear after a finished job.", with an "All
  reviews" link) plus review snippets.
- Primary button: "Apply". If already applied it reads "Already applied" / "Application
  accepted" / "Job in progress" / "Job completed" / "Application not accepted". On a
  closed job: "Not taking applications".
- Other buttons: "Save" / "Saved" (non-employers); "Message employer"; "Copy link"
  (toast: "Link copied. Paste it anywhere to share this job."); "Report job" (then
  "Reported"); "Block employer".
- The job's owner sees "Edit job" and "See applicants".
- Unavailable states:
  - "This job isn't available": "It may have an age limit, be in a category you hid in
    Settings, come from someone you blocked, or have been hidden after reports."
  - "This job is no longer listed": "The employer may have closed or removed it."
  - A job they applied to (any status) that went back to review after the employer's edit keeps its row, title link, Message employer, Something went wrong and Leave review, as it was last approved (rpc/my_application_jobs), with "The employer changed this job and the change isn't approved yet. You see the job as it was last approved." under it; the job page shows the same note under its title.
  - Both offer "Browse jobs".
- Block dialog: "Block <name>?" / "You won't see their jobs, and neither of you will be
  able to message the other. You can unblock them in Settings." Button "Block".
- Web additions: facts block, Apply and Save at top and bottom, share (WhatsApp),
  similar jobs, verified badge, and a safety tip on Apply when the employer is
  unverified.

### 5.8 Apply dialog
- Title "Apply for <title>". Body "Introduce yourself and say why you're a fit."
- Field "Cover message" (placeholder "Hi there, I'd like to help with your project
  because…"), at most 2000 with the counter.
- Buttons "Send application" / "Cancel".
- Insert: `applications` with status `pending`. The server checks worker role, job open
  for the viewer, and safety rules.
- Refusals:
  - "This job is no longer accepting applications."
  - "You've hidden this kind of job in Settings."
  - "This job is only open to people aged N or over."
  - "This job was hidden after reports and isn't taking applications."
  - "You can't apply to jobs from this employer."
  - "You have already applied to this job."
  - "Couldn't send your application. Please try again."

### 5.9 Application states and transitions (server: private.applications_guard)
- States: pending → accepted → in_progress → completed. Also rejected (from pending or
  accepted), withdrawn, and cancelled (from in_progress, by either side).
- The worker may withdraw from pending or accepted. The app UI only offers Withdraw on
  pending.
- The employer moves forward only. The server also accepts forward jumps such as
  pending→completed; the web should take one step at a time, as the app does.
- A new row must be `pending`. `job_id` and `worker_id` never change. The cover message
  can be edited while pending.
- Accepting or starting is refused when the worker is now too young, when either side
  has blocked the other ("One of you has blocked the other, so this application can't go
  ahead."), or when the job is hidden after reports.
- Client-side refusals:
  - "Only new applications can be accepted."
  - "This application can no longer be declined."
  - "Accept the application before starting the job."
  - "Start the job before confirming it's complete."
  - "You can only withdraw before the job has started."
  - "This job is only open to people aged N or over, and <name> is younger."
- Completing an hourly job needs `hours`. The payment = rate × hours goes into a
  transactions row (server trigger). Blocking someone closes not-started applications
  both ways (worker side: withdrawn; employer side: rejected).
- Work starts, and is confirmed complete, no earlier than the job's first day
  (`jobs.start_date`, Prague's date; server hint `before_start`). Until then the
  employer has no "Start job": the applicant row reads "The job starts on <date>. You
  can start it from that day." (app: "Starts <date>"). A job without a first day is as
  before.
- Cancelling work under way (in_progress → cancelled, either side): "Cancel work" opens
  "Cancel the work?" / "You're cancelling the work on “<job>”. No payment is recorded,
  nobody can review it, and the employer (for the employer: <name>) is told. This can't
  be undone." with "Reason (optional)" (at most 150 characters; hint "The other side
  reads it in their notice.") and the buttons "Cancel the work" (danger) and "Keep it".
  Toast "The work is cancelled. The other side was told." The row then reads
  "Cancelled" with "You cancelled this work." / "Cancelled by the employer." /
  "Cancelled by the worker." and "Reason: <reason>". Cancelled is final: no payment, no
  reviews, no "Did this job happen?". A reason is refused where the two can't write to
  each other (a block, or an account limited after reports and someone under 18): "You
  can't write to this person, so the work can only be cancelled without a reason. Clear
  the reason and try again." Work that moved on meanwhile: "This work isn't under way
  any more, so nothing was cancelled. The list is up to date now."

### 5.10 My applications (workers)
- Filter tabs: All, Pending, Accepted, In progress, Completed, Cancelled, Rejected,
  Withdrawn.
- Groups: "Active" ("Waiting on the employer, or work you have agreed to do.") and
  "Finished" ("Completed, cancelled, rejected or withdrawn.").
- Row: job title link, status badge, "<employer> · Applied <ago>", "Job closed" badge
  (pending on a closed job).
- Actions: "Message employer" (accepted or in progress), "Cancel work" (in progress,
  see 5.9), "Leave review" or ✓ "Reviewed" (completed), "Withdraw" (pending).
- A completed job the worker hasn't confirmed asks "Did this job happen?": "Yes, it
  happened" (`rpc/confirm_completed`; only then can the employer review the worker) and
  "Something went wrong" (the report form about the employer). The app has the same row.
- Withdraw dialog: "Withdraw your application?" / "The employer is told you withdrew
  from “<job>”. You can apply again while the job is open." Button "Withdraw" (danger).
- Empty: "No applications yet" / "Browse open jobs and apply to get started." with "Find
  work". Or "Nothing with this status" / "Pick another status, or show all your
  applications." with "Show all".
- The web adds a progress timeline (applied → accepted → started → completed, or
  withdrawn/declined, or applied → accepted → started → cancelled).

### 5.11 Saved jobs (workers)
- Count "N saved job(s)". Hint "Click a star again to remove a job from this list." (on
  the web, "Tap or click").
- Empty: "Nothing saved yet" / "Click the star on a job to keep it here for later." with
  "Find work".
- Rows in `saved_jobs` are soft-deleted.

### 5.12 Post a job (employers)
- Intro text varies:
  - new: "Workers see the title, pay and place first, so make those specific. You can
    save a draft and publish it later.";
  - editing a draft: "This draft stays private until you publish it. …";
  - editing a closed job: "This job is closed, so it's hidden from Find work. Your
    changes show there once you reopen it.";
  - editing an open job: "Changes show up in Find work as soon as you save them."
- Group **The job:**
  - "Title" (placeholder "e.g. Math tutoring for high-school students");
  - "Description" ("What needs doing, when, and anything a worker should bring");
  - "Category";
  - "Location" (the three groups, see Locations);
  - "Skills (optional, comma-separated)" ("e.g. math, patience, czech").
- Group **Pay and time:**
  - "Payment type" Hourly | Fixed;
  - "Pay per hour (Kč)" or "Pay for the whole job (Kč)" ("e.g. 350");
  - "How long is the job?" (the 4 kinds);
  - "Schedule details" ("e.g. 2 h / week, Saturday morning").
- Group **Who can apply:**
  - "Experience level";
  - "Minimum age";
  - "Can be done remotely" switch; ticked and locked with the note "An online job is
    always done remotely." while the location is Online.
- Buttons:
  - new: "Publish job" / "Save as draft";
  - editing: "Publish job" (for a draft) or "Save changes", "Save draft", "Cancel".
- Side panel "From post to paid", 4 steps:
  1. Publish: "The job shows up in Find work straight away. A draft stays private until
     you publish it."
  2. Choose who does it: "Applications arrive in My jobs. Accept the person who fits and
     message them to agree the details."
  3. Start the job: "Mark it started when the work begins. You can keep messaging each
     other."
  4. Confirm and review: "Confirming completion records the payment, which you pay the
     worker directly. Then you review each other."
- Edit warnings:
  - Pay locked once someone is accepted: "You've accepted someone for this job, so the
    pay they agreed to can only go up. They'll be told about a raise." Server and service:
    "…its pay can't go down or change between hourly and fixed. You can still raise it."
  - Raising the minimum age above applicants' ages gives a red note that counts the
    closed applications and cancelled places, for example "2 people who applied are
    younger than this. Saving closes 2 applications and tells them why."
- Toasts: "Job published" / "Draft saved. You can publish it from My jobs." / "Changes
  saved".
- On errors, mark every field and move focus to the first.
- Listing rules (publishing, or editing a job that isn't a draft; only what the edit
  changes; a draft saves without them; not for an admin's edit): see §4. Under
  Description a live count, "{chars} letters and digits, {words} words (at least 120
  letters and digits and 20 words; spaces count, punctuation doesn't)", counted as the
  server counts them (private.listing_text_chars), read with the field and green once long enough (a screen reader hears
  "The description is long enough." / "The description is too short again." only when
  that changes), then "What makes a good description": the tasks, the place, who it
  suits, what to bring, how pay works. Under hourly pay: "The Czech minimum wage is
  {min} Kč an hour, and {next} Kč from {date}." (the second part while a later rate is
  known). The server's listing refusals are shown at their field (Title, Description,
  Ends, Pay); `job_schedule_incomplete` in the form's error box.
- Server hints: `repost` and `job_hidden_locked` (see §7).

### 5.13 My jobs (employers)
- Header text: "Edit your jobs, see who applied and move each job from accepted to
  done." Button "Post a job".
- Summary: N "open", N "draft(s)", N "waiting on you", N "accepted or under way".
- Groups:
  - "Open": "Visible to workers and taking applications." When none of the open jobs is approved yet: "Waiting for a moderator; nobody else sees them yet." (all waiting for review) or "Nobody else sees these yet; each job below says why.";
  - "Drafts": "Only you can see these until you publish them.";
  - "Closed": "Hidden from Find work. Reopen a job to take new applications."
- Job row: title link, "Posted <ago>" (or "Draft created"), applicants list or "No
  applicants yet" ("Publish this job to start receiving applications." for drafts).
- Row actions: "Publish" (draft), "Edit", "Close" (open; toast "Job closed. It no longer
  takes applications."), "Reopen" (closed; "Job reopened"), "Delete".
- A new employer's first listing (`jobs.review_state`, server
  `20261229000100_listing_review.sql`): a held open job has the badge "Waiting for review"
  and "A Gigvanta moderator checks a new employer's first job before it is shown to
  anyone. You'll get a notice when it's done."; a declined one "Not approved", "A moderator
  didn't approve this job, so nobody else sees it. Edit it and save: it goes back for
  review." and "Reason: <the moderator's reason>" (for a listing taken out of review because the
  employer may be under 18, the server's fixed reason in the page's language: "Employers on
  Gigvanta must be 18 or over, so this listing was taken out of review." / "Nabízet práci na
  Gigvantě lze až od 18 let, a tak tato nabídka už ke kontrole nejde."; for a live listing taken
  off Gigvanta for the same reason "Employers on Gigvanta must be 18 or over, so this listing was
  taken off Gigvanta." / "Nabízet práci na Gigvantě lze až od 18 let, a tak byla tato nabídka z
  Gigvanty stažena."; the notice the same, titled "Listing taken off Gigvanta" / "Nabídka stažena
  z Gigvanty").
  Publishing a held job, or posting one,
  toasts "Job sent for review. A Gigvanta moderator checks a new employer's first job
  before anyone else sees it. You'll get a notice when it's approved or if something needs
  changing." (no promised time); saving a changed declined job
  "Changes saved and sent for review again." The job page (the owner only) shows the same
  state in a note under the title, with "Edit the job and send it for review again" when
  declined. The notice `listing_review` ("Listing approved" / "Listing not approved" with
  the reason) opens the job in My jobs. Desktop app: the same badge and sentence in My jobs
  and on the job page (schema v19). A job open to people under 18 waits for a moderator
  whoever posts it (an admin's own too), and again after any change to its words,
  schedule or age: its held note reads "A Gigvanta moderator checks every job open to people
  under 18 before it is shown to anyone. …", its toast "Job sent for review. A Gigvanta
  moderator checks every job open to people under 18 before anyone else sees it. …", Post a
  job says so before Publish ("This job is open to people under 18, so a Gigvanta moderator
  checks it before anyone else sees it, and again after any change to its words, schedule or
  age."), and Edit job on an approved one says "This job is open to people under 18, so any
  change to its words, schedule or age sends it back to a Gigvanta moderator, …" (desktop
  app: the same sentences in Post a job, My jobs and the job page).
- Delete dialog: "Delete “<title>”?" Body: "This also removes its N applications.
  All conversations about it are kept. This can't be undone. If you only want to stop
  new applications, close the job instead." (no applications: "All conversations about
  it are kept. This can't be undone.") Button "Delete job". Refused with work under
  way: "This job has work under way or finished, so it can't be deleted. Close it
  instead." A refusal for work under way, a hidden job (`job_hidden_locked`) or a
  suspended account (`suspended`) also shows the button "Close job instead" in the
  dialog (not for a job that is already closed): it closes the dialog, closes the job
  ("Job closed. It no longer takes applications.") and redraws the list, with focus on
  the job's "Reopen".
- Applicant row (ApplicantActions): avatar, name link, status, "Updated <ago>".
  Buttons by status:
  - pending: "Accept" (toast "Accepted <name>. They'll be told.") and "Reject";
  - accepted: "Start job" ("Job started with <name>."), "Reject" and "Message";
  - accepted before the job's first day: no "Start job", and "The job starts on <date>.
    You can start it from that day.";
  - in_progress: "Confirm completion", "Cancel work" (see 5.9) and "Message";
  - completed: "Review worker" once the worker confirmed the job happened, until then
    "You can review <name> once they confirm the job happened." (app: "Review once they
    confirm the job"), or ✓ "Reviewed";
  - cancelled: who cancelled and the reason, no actions. The web's "Finished" group
    reads "Completed, cancelled, rejected or withdrawn."
- Reject dialog: "Decline <name>?" Pending: "<name> will be told their application for
  “<job>” was declined. This can't be undone." Accepted: "<name> was accepted for “<job>”.
  They will be told you cancelled their place. This can't be undone." Button "Decline"
  (danger). Toast "Declined <name>. They'll be told."
- Complete dialog: "Confirm the job is complete?" Hourly: "Enter the hours <name> worked
  on “<job>”. The payment recorded is <rate> × hours." with the "Hours worked" field
  (placeholder "e.g. 3.5") and a live "Payment" total. Fixed: "This records the payment
  of <price> for “<job>”. It can't be undone." Button "Confirm completion". Toast
  "Completion confirmed and the payment recorded."
- Empty: "You haven't posted any jobs yet" / "Post a job and the applications will show
  up here."
- The web adds a line under the intro: "Verification:" with the status ("Not verified",
  "Waiting for a moderator", the badge once verified, "Not approved: <reason>") and a link
  to `#/verification` ("Get verified" or "See verification").
- Web only, `#/verification` (employers): "A company" (the first choice and the default:
  "A business with an IČO. No ID photos needed: a moderator looks the IČO up in the public
  business register (ARES) and reviews your request. To check that you act for the company,
  the moderator may write to you at the business email you give, on the company's own
  domain."; company name, IČO, checked as soon as 8 digits are typed, "Business email on
  the company's own domain" with the hint "A moderator may write to you at this address to
  check that you act for the company. A company can be verified only with an address on its own
  domain, not a free mailbox such as gmail.com or seznam.cz. Without one, you can verify as a
  private person instead." and, while
  the address is on a free mailbox (`core/validate.js` `FREE_MAIL_DOMAINS`, the server's
  `private.free_mail_domain` list), the note "This is a free mailbox, not the company's own
  domain. ..." (`verify.field.businessEmailFree`; it doesn't stop the request), and website
  starting with http:// or https://) or "A private person" (the account's
  full name, read-only, with "To use another name, change it in your profile first." and
  "Open your profile" (`#/me`); the ID-file notice; "I understand" enables "Photo of your ID",
  "Back of your ID (optional)", "Selfie holding your ID" and their "Replace" buttons; each slot
  shows "Uploaded" with "Replace" until the request is sent; a good upload clears the form's
  message). After a verified person's rename the status asks for new files, and once the ID
  photo and the selfie are both there it reads "Waiting for a moderator" with "Your new files
  are with a moderator. You can still replace them until a moderator decides, and you'll get a
  notification when they do." (here, in My jobs and in Settings). Files are checked by their first bytes (JPEG, PNG or
  PDF, up to 8 MB) before anything is sent: "Use a JPEG, PNG or PDF file up to 8 MB."
  Button "Send for verification". Settings gains a Verification section, and Delete account
  first removes the employer's own unsent ID files. Each upload goes up under a new name
  (`<slot>-<32 random hex digits>.<ext>`), after the slot's earlier file is deleted. A moderator's
  own upload in the 15 minutes after a look or a decision on a private person's request reads
  "Moderators can't upload their own ID files for 15 minutes after opening someone's ID files or
  deciding on a private person's request. Please try again later."
- While verification is closed on the server (`rpc/verification_is_open`, asked once when a
  signed-in page loads; `VERIFICATION_OPEN` in `website/js/config.js` when it can't be
  asked), nothing on the website sends
  a request or uploads an ID file: the My jobs line reads "Verification: Opens soon" (no
  link), and Settings and `#/verification` show "Verification opens soon. Until then your
  jobs and messages work as usual." instead of the button, the form and the file slots. A
  waiting request's details and an existing status or badge still show: a rejection's
  "Not approved: <reason>" stays in Settings and in My jobs (before "Opens soon"); a
  closed-as-expired request drops "You can ask again."; and after a verified person's rename
  the status reads "You changed your name, so your badge is off until a moderator checks it
  again." with no request for files, and the profile's re-check note ends with "Verification
  opens soon. …" instead of the upload link. Badges, the moderator page and the application
  limit work either way. The test server's `gigvanta:verification-open` tag (127.0.0.1 only)
  overrides the constant either way: `1` opens it, `0` closes it.

### 5.14 Messages
- Inbox: "Inbox", "Search conversations", rows (avatar, name, "About <job>", last
  message or "No messages yet", unread badge).
- Empty states:
  - "No conversations yet. When you message someone about a job, it shows up here."
  - "No conversations match “q”."
  - "No conversations to show. Conversations with people you've blocked are hidden until
    you unblock them." with a link to "Blocked users in Settings".
- No conversation open: "No conversation open" / "Pick a conversation from the inbox to
  read and reply."
- Thread header: name (links to the profile), "About <job>", "Report", "Block".
- Composer: "Write a message", "Send" (screen readers hear "Message sent"). An unsent
  draft is kept. A refused message goes back into the box.
- Conversations are unique per pair plus an optional job (`user_a < user_b`).
- Starting a chat from a profile calls `rpc/contact_check {p_other}` first. A 429 gives
  `contact_rate_limit` unless a chat already exists. Otherwise the result is
  `{refusal}` → §7 text shown as a danger toast.
- **Safety note** (`conversations.minor_adult`; the viewer is the minor or the adult):
  - minor: "You're chatting with an adult. Keep it about the job and on Gigvanta: don't
    share your address, photos or other apps, never pay anything, meet only in public,
    and tell a parent or another adult you trust. If anything feels wrong, use Report or
    Block above."
  - adult: "You're chatting with someone under 18. Keep it about the job and on
    Gigvanta, and don't ask for their phone, address, photos or other apps. An account
    several people report can't message anyone under 18."
- **Contact-detail warnings** (only in minor_adult chats):
  - under a received message that is not reported:
    - minor: "This message has contact details or a link. Keep talking here on Gigvanta,
      and report it if someone asks you to move to another app or meet alone."
    - adult: "This message has contact details or a link. Please keep chats with people
      under 18 on Gigvanta."
  - in the composer:
    - minor: "Careful: this has a phone number, email or link. Keep chatting on Gigvanta
      rather than sharing your contact details with an adult."
    - adult: "Careful: this has a phone number, email or link. Please keep chats with
      people under 18 on Gigvanta."
- Detector (SafetyService::hasContactDetails, port it exactly):
  - email `[\w.%+-]+@[\w-]+(\.[\w-]+)*\.[A-Za-z]{2,}`;
  - link `(https?://|www\.)\S+|\b[\w-]+\.(com|cz|sk|eu|net|org|info|io|me|app|link|ly|gg|to)\b`
    (case-insensitive);
  - phone `\+?\d[\d\s().-]{7,}\d` whose match holds 9 or more digits.
- A per-message "Report" appears on the other person's messages. A reported message is
  hidden from the reporter.
- Block dialog: "Block <name>?" / "Neither of you will be able to send messages, and
  their jobs will be hidden from you. You can unblock them in Settings."
- Server: no realtime. Poll about every 20 s (the app syncs every 20 s). Message
  failures: "You can't message this user."

### 5.15 Notifications
- Header: "All caught up." or "N unread", plus "Mark all read".
- Empty: "No notifications yet" / "When someone applies, replies or reviews your work,
  it shows up here." Unread rows are tinted (accentSoft).
- Kinds, server titles and click targets:

| kind | server title(s) | opens |
|---|---|---|
| application | New application | the job |
| application_status | Accepted / Rejected / Place cancelled / Application closed / Job in progress / Job completed | the job |
| application_withdrawn | Application withdrawn / Work cancelled (the worker cancelled work under way) | the job |
| job | Pay changed | the job |
| job_closed | Job closed | the job |
| job_hidden | Job hidden after reports / Job on hold | the job |
| job_removed | Job removed | My applications |
| message | New message from <name> | the conversation, or Messages |
| comment | New comment on your post | feed post |
| review | New review | own profile |
| account_restricted | Messaging limited / Profile text hidden | |
| moderation | Job edited by a moderator / Job removed by a moderator / Post removed by a moderator / Comment removed by a moderator | the job in My jobs (or My jobs) / My jobs / Community / the post the comment was on (or Community) |
| report_reviewed | Your report was reviewed | |

  The web writes each text itself from `kind`, `actor_id`, `link_id` and
  the job. Example app bodies: "Your application to <job> was accepted.", "The employer
  cancelled your place on <job>.", "<name> withdrew their application to <job>", "The pay
  for "<job>" is now <pay>.", ""<job>" is now only open to people aged N or over, so your
  place was cancelled.", ""<job>" was removed by the employer, so your application was
  closed.", "You received a N-star review from <name>." Names follow `actor_id` (private
  profiles become "First L."). Work under way that was cancelled reads "The employer
  cancelled the work on “<job>”." (title "Work cancelled" on the web; the server's title
  is "Place cancelled", so its email still goes out) or "<name> cancelled the work on
  “<job>”.", each followed by "Reason: <reason>" as written when one was given. An
  admin's "Review removed by a moderator" reads "A Gigvanta moderator removed your review
  “<start, or N/5>”." and opens nothing.

### 5.16 Profile (own)
- Header: avatar, name, role, location, "Member since …", "Sign out", "Edit profile".
- Stats: average rating (or "no ratings yet"), N review(s), N completed job(s), N open
  job(s) (employer). Rating and reviews as the server counts them
  (`rpc/profile_review_stats`).
- Sections:
  - "About" (empty: "Add a short bio so employers know what you're good at." / employer:
    "Add a short description so workers know who you are.");
  - "Skills" ("No skills added yet. Use Edit profile to list what you can do.");
  - "Experience" ("Add past jobs, volunteering or anything else you've done.");
  - "Reviews" (empty worker: "Finish a job to receive your first rating from an
    employer."; employer: "Reviews from workers you have hired will appear here."). Each
    review: name or "Anonymous", stars, "For <job>", and "Report" (see 5.18): the person
    a review is about can report it;
  - "Jobs you have posted" with "Manage in My jobs" (empty: "No posted jobs" / "Post your
    first job and it will show up here.");
  - "Details": Email, Phone, Location ("Not set"). Note "Your email and phone are not
    shown on your public profile."
- Edit dialog "Edit profile". Body: "Shown to employers when you apply." / "Shown to
  workers who view your jobs and messages." Fields:
  - Full name / Name or organisation; for an employer verified as a person, a changed name
    (compared lower-cased with spaces folded) shows "Changing your name removes your Verified
    person badge until a moderator checks a new photo of your ID." After such a save the page
    shows "You changed your name, so your Verified person badge is off until a moderator checks
    it again." with "Upload a new photo of your ID" (`#/verification`);
  - Bio ("What you're studying, what you enjoy, when you're free" / "What you do and what
    kind of help you hire for");
  - Skills (comma-separated, "maths, english, dog walking");
  - Experience ("Past jobs, volunteering, school projects…");
  - Location ("Praha 2");
  - Phone ("+420 777 123 456").
  Button "Save". Error "Couldn't save your profile. Please try again."
- Full name and phone live in `private_details`. bio, skills, location and experience
  live in `profiles`. `display_name` is computed by the server.

### 5.17 Profile (someone else)
- Avatar, name, role, "Member since", "Copy link" ("Link copied."), "Message" (after
  contact_check), "Report" / "Reported", "Block".
- Stats: average rating, reviews, completed jobs (the server's count,
  `rpc/profile_completed_jobs`, the same for every viewer and also signed out for a
  profile the website shows), open jobs. The average rating and review count are the
  server's too (`rpc/profile_review_stats`), the same as on the job card, also when a
  review in it (a young worker's) isn't listed for the viewer; only an older server
  without it leaves them to the listed reviews.
- Signed out, nobody whose birth year says they may be under 18 is ever shown, whatever
  their Private profile setting: the profile is "This profile isn't available", and
  their posts, comments and reviews aren't on the website.
- Sections: About ("No bio yet."), Skills, Experience.
- Tabs, for an employer: "Open jobs", "Reviews", "Posts". For a worker: "Reviews",
  "Posts".
- Empty states:
  - "No open jobs right now" / "Follow along in Community to hear about new work.";
  - "No reviews yet" / "<name> hasn't been reviewed yet.";
  - "No posts yet" / "<name> hasn't posted in Community."
- Unavailable: "This profile isn't available" / "Profile not found". Body "You've
  blocked <name>." with an "Unblock" button, or "You can't view this person's profile."
- The web adds the verification badge and, for a company, the verified company name.
- Each review someone else wrote has "Report" / "Reported" for anyone signed in (web: in
  the review's "More actions: review by <name>" menu, where an admin also has "Delete as
  moderator"; app: a "Report" link under the review). See 5.18.

### 5.18 Reviews
- Dialog "Review <name>" (or "Leave a review"). Body "Your rating and comment appear on
  their public profile." Prompt "How did it go?". 5 stars, with words poor, fair, good,
  very good, excellent.
- Field "Comment (optional)" ("What went well? Anything others should know?").
- A worker reviewing the employer of a completed application not confirmed yet also
  answers "Did this job happen?" ("Yes, it happened" / "No, it didn't happen"), a required
  pair of radio buttons with nothing chosen at first. Sending without an answer says
  "Choose whether this job happened." Only "Yes" confirms the job, once the review is
  saved; "No" saves the review alone.
- Button "Submit review". Toast "Review posted. Thank you."
- Rules: only the two sides of a completed application, once per job and target, no
  self-review, not across a block; an employer reviews a worker only once the worker
  confirmed the job happened ("Did this job happen?" in My applications).
- Messages:
  - "You can review someone once you've completed a job together."
  - "You can review this person once they confirm the job happened."
  - "You've already reviewed this job."
  - "You can't review someone you've blocked or who has blocked you."
- Averages leave out reviewers blocked in either direction.
- Reporting: anyone signed in but the review's writer can report a review, the person it
  is about too (subject "the review by <name>"). Three reporters hide it from everyone
  but its writer until a moderator decides (Restore / Uphold in Moderation → Reports); an
  admin can remove it for good ("Delete this review?" / "It is removed for good: nobody
  sees it or counts it any more, and whoever wrote it is told.", with "Reason
  (optional)"; toast "Review deleted. Whoever wrote it was told."). A hidden or removed
  review is in no list, average or count, on the website and in the app (offline, three
  people reporting it on this computer hide it, as for posts).

### 5.19 Reports (ReportDialog)
- Targets: job, user, message, post, comment, review. Title "Report <subject>", or
  "You've already reported <subject>".
- Reasons (radio):
  - "Scam, or asks me to pay money"
  - "Unsafe or unsuitable for young people"
  - "Inappropriate or offensive"
  - "Pay or details are misleading"
  - "Something else"
- Field "Details (optional)" ("What happened?"). Buttons "Send report" / "Cancel".
  Already reported: "OK".
- Body: "Your report goes to Gigvanta's moderators. " plus the effect:
  - job: "When three different people report a job, it is hidden from job search at once
    (its employer and the people who already applied still see it). It takes no new
    applications or hires, and its employer can't edit or delete it until a Gigvanta
    moderator has reviewed it. Work already agreed can still be finished."
  - post or comment: "When three different people report it, it is hidden from everyone
    but its author until a Gigvanta moderator has reviewed it."
  - review: "When three different people report a review, it is hidden from everyone
    but whoever wrote it until a Gigvanta moderator has reviewed it."
  - message: "The message is hidden from you straight away. When three different people
    report someone or their messages, that account can't message anyone under 18 until a
    Gigvanta moderator has reviewed the reports."
  - user: the same as message, plus " To stop them contacting you now, block them."
- Already reported: "Thanks, your report is stored with your account. Each person can
  report something once."
- Each person can report a thing once. "Choose a reason for the report."
- Under the form, the help line (web `ui/helpLine.js`, desktop `HelpLine.qml`), also in
  every block confirmation, the "Under 18?" box and the guide: "Need help now?" — "In
  danger, call 112." (`tel:112`), "Under 18 and need to talk to someone? Linka bezpečí:
  116 111, free, day and night." (`tel:116111`), "Danger or unfair treatment at work: tell
  the labour inspectorate (SÚIP)." (https://www.suip.cz/, its own tab). The desktop says
  the same and has the links "Call 112" (`tel:112`), "Call 116 111" (`tel:116111`) and
  "suip.cz" under it.

### 5.20 Blocks
- Rows in `blocked_users`. The effect works both ways: their jobs are hidden, neither can
  message the other, conversations are hidden, and not-started applications close.
- Settings › "Blocked users" ("People you've chosen not to hear from."). Empty: "You
  haven't blocked anyone. You can block someone from a job page, a profile or a
  conversation." Otherwise: "Blocked users can't message you, and their jobs are hidden
  from you." with an "Unblock" button. Toast "Unblocked <name>. You'll see their jobs and
  messages again." A blocked person whose profile is no longer readable (someone under 18
  after the block) keeps their name and colour in the list (`rpc/my_blocked_people`) when
  they had something to do with the blocker; otherwise the row shows as "Former member".
- Block from the Community feed: "You won't see their posts, jobs or messages, and they
  can't message you. You can unblock them in Settings."

### 5.21 Community feed
- Composer placeholder: worker "Say when you're free, ask a question or share a tip";
  employer "Announce upcoming work, thank your helpers or share news". Button "Post".
  Toast "Posted to Community".
- "Latest posts". Empty: "No posts yet" / "Posts from workers and employers show up here.
  Write the first one above."
- Post card: avatar, name, "Employer/Worker · <ago>", body, Like / Unlike, comments
  toggle ("Show comments" / "Hide comments"), a "More actions" menu (Delete own, Report,
  Block author).
- Comments: "No comments yet.", "Write a comment", "Reply" (toast "Comment added"),
  each with its author's name and colour, also when the author's profile isn't readable
  (`rpc/comment_authors`; notifications name their person the same way through
  `rpc/notification_actors`),
  Delete own or Report others.
- "House rules":
  - "Everyone signed in to Gigvanta can read what you post here."
  - "Keep it about work: when you're free, questions, thanks, tips."
  - "Don't post phone numbers, addresses or payment details. Use Messages for that."
  - "Use the menu on a post to report it or block its author."
- Delete dialogs: "Delete this post?" / "It will be removed from the community feed.";
  "Delete this comment?" / "It will be removed from the post."
- Missing post: "This post is no longer available" / "The person who wrote it may have
  deleted it, or it has been hidden."

### 5.22 Settings
- **Online account:** "Signed in as <email>." Sync status is app-only. "Sign out".
- **Password** ("Change the password you sign in with."): dialog "Change password" with
  "Current password", "New password" and "New password again" ("The two new passwords
  aren't the same."). Body "Other computers signed in to your account will have to sign
  in again with the new password." It signs in again first.
  - Errors: "Your current password isn't right." / "Choose a password different from the
    one you have now."
  - Success: "Password changed. Other computers signed in to your account have to sign in
    again with the new one."
- **Email:** "You sign in with <email>." Dialog "Change email" with "New email"
  ("email@example.com") and "Your password". Body "You sign in with your email. Gigvanta
  may send a link to the new address to confirm it first."
  - Results: "Your email is now X. Use it to sign in." or "Almost done: open the link we
    sent to X (and, if asked, the one sent to your current email). Until then, sign in
    with your current email."
  - Errors: "That's the email you have now." / "There's already an account with that
    email." / "Your password isn't right."
- **Download my data:** "A file with your account, profile, jobs, applications,
  messages, reviews, posts and notifications (JSON)…". Button "Download" ("Preparing…").
  Calls `rpc/export_my_data`. On the web this becomes a Blob download. Error "Gigvanta
  couldn't put your data together. Try again later."
- **Delete account:** "Deletes your account and everything in it from Gigvanta, for
  good." Dialog "Delete your account?" with "Your password" and "Type DELETE to confirm"
  (case-insensitive).
  - Long body: everything deleted straight away; "Former member" shown instead of the
    name; reports and anything reported, plus an adult's chats with under-18s, kept
    without the name for at least a year. Button "Delete account" (danger).
  - Calls `rpc/delete_my_account {p_password}`, which returns `"deleted"`,
    `"wrong_password"` ("That password isn't right."), `"too_many_attempts"` ("Too many
    wrong passwords. Wait 15 minutes, then try again.") or `"password_changed_recently"`
    ("Your password was changed less than a day ago. To keep your account safe, it can
    be deleted a day after that change. Try again tomorrow.").
  - Done: "Your account and everything in it has been deleted."
- **Appearance:**
  - "Theme": "Dark or light…" (web: add "System");
  - "Reduce motion" (web: follow the OS, optional override).
- **Safety:**
  - "Private profile" (workers): "Off (public profile): signed-in members see your full
    name, profile text, skills, location, experience, reviews and posts, and if you're 18
    or over, so can anyone on the web without signing in. On (private profile): everyone
    sees only your first name and initial, for example Eva N., and people who aren't
    signed in don't see your profile at all. People who aren't signed in never see the
    profile of anyone under 18, whatever this setting says." with "New profiles start
    private. Turn it off to show your full name and profile to signed-in members." Under
    18 (by the year of birth) there is no switch: the section reads "Private profile: on"
    and "You're under 18, so your profile is always private: only people you've applied
    to, chatted with or reviewed see it." (the server refuses turning it off with
    `minor_private`). Stored in `profiles.private_profile`; every new worker starts with
    it on.
  - **Confirm your year of birth** (an employer without a year of birth, an account from
    before sign-up asked employers for one; web: at the top of Settings, My jobs and Post
    a job; app 1.4: the same three places): "Employers on Gigvanta must be 18 or over
    (Czech law). Until you confirm your year of birth, you can't publish jobs or start a
    chat with anyone under 18. Your jobs and chats stay as they are. You can enter it
    only once, so check it first. Nobody else sees it." A "Year of birth" field and
    "Confirm" (`rpc/confirm_birth_year`), then "Thank you. You can publish jobs and write
    to people again." An employer whose year says under 18 sees "Your year of birth says
    you're under 18. Employers on Gigvanta must be 18 or over, so you can't publish jobs
    or start a chat with anyone under 18." and no field.
  - The "Minimum age to join as a worker" setting is **app-only (per computer)**. Leave
    it out on the web; the server enforces 15+.
  - "Hidden categories" (workers): "None hidden" / "N hidden". "You won't see or be able
    to apply to jobs in the categories you select, including ones you saved." Toggle tags
    with accessible name "Hide <cat>".
  - "Blocked users" (§5.20).
- **About:** version (app), "Visit the website".
- **Web additions:** language, blocked people, verification.

### 5.23 Home (signed-in dashboard; the web may make it simpler)
- "<Weekday d Month> · Worker/Employer". "Hi, <first name>" (employers see the full
  name). Worker: "Small jobs across Czechia that fit around school." with "Find work" /
  "My applications". Employer: "Post a job and pick from the people who apply." with
  "Post a job" / "My jobs".
- Stats:
  - worker: applications, completed, upcoming, average rating;
  - employer: active jobs, new applicants, average rating ("from workers");
  - both: earned/paid this month, "paid directly, not through Gigvanta".
- Lists: "Latest applications" (employer, with accept/decline), "Upcoming jobs"
  ("Nothing scheduled"), "Recommended for you" (worker: open, not applied, visible, 6
  newest), "Recently published", "Categories" (counts of open jobs), "Earnings" /
  "Payments" (6-month bars from `transactions`; "Gigvanta doesn't handle money; employers
  pay workers directly."), "Applications sent/received, last 7 days".

### 5.24 Moderation (web only, Gigvanta's moderators)
- `#/moderation` (Verifications), `#/moderation/listings`, `#/moderation/support`,
  `#/moderation/reports`, `#/moderation/log`; anyone who
  isn't a moderator (`rpc/am_i_moderator`) gets "Page not found". The account menu shows
  "Moderation" for moderators. No polling: a "Refresh" button.
- Verifications: a warning when ID files are overdue for deletion ("<n> ID files are past
  their deletion date. The automatic clean-up may have stopped; tell the site owner."). Each
  card: the account name, "Company" or "Private person", "Asked <when> · Member since …",
  full name, year of birth with the age; for a company the name, IČO with "Check in ARES",
  business email and website (a link only when it starts with http:// or https://), and a
  "Business register (ARES)" box: "The register shows whether the company exists and is
  active. It doesn't show that the person asking acts for it: confirm that separately below."
  with "Look up in ARES".
  Pressed, the browser reads the IČO's record from ARES (`website/js/api/ares.js`; once per
  IČO per page, no cookies or referrer, nothing stored) and shows "Registered name",
  "Registered address", "Legal form" (a name for the usual codes, else "code <n>"), "Founded",
  "Status" ("Active", or "Ended on <date>"), "The registered name matches the name the
  employer gave. That alone doesn't prove the person acts for the company." or "The registered name differs from the name the employer gave (<name>).
  Check that it is the same business.", for a sole trader (code 101) "A sole trader's
  registered address may be their home. Don't copy it or pass it on.", and "Read from ARES in
  your browser; Gigvanta doesn't store it." with the "Check in ARES" link. "ARES has no
  business with this IČO." for an unknown one; "ARES couldn't be read just now. Open the
  record on the ARES website instead:" with the link when it can't be reached (the button
  stays for another try). The New listings card has the same box for an employer who asked
  to be verified as a company. "Show
  documents" loads the files only when pressed (each look is logged): images as pictures, a
  PDF as a download link, anything else "This file isn't a JPEG, PNG or PDF, so it isn't
  shown." A person has "Legal name as checked" (the account's full name) and "18 or over
  confirmed"; "Approve", "Reason for rejecting (the employer sees it)" and "Reject". A
  renamed person shows "Name before the change: <name>" and "Waiting for new documents", and
  can't be approved yet. A company has "How you confirmed that this person acts for the
  company" ("Choose"; "An answer to my message came from the business email (on the
  company's own domain)", the only choice: Gigvanta has no data box and sends no code
  (`20261229000400_listing_support_checks.sql`); hint "A matching name in ARES only shows that the
  company exists. Write to the business email from Gigvanta's shared support mailbox, never
  from your own, and approve only once the person has answered from that address.") and "Name in the business register" (filled from ARES when
  looked up; "The “Verified company” badge shows this name."); Approve without them says
  "Choose how you confirmed that this person acts for the company." or "Enter the company's
  name as the business register (ARES) shows it." The decision is saved first and the files deleted after; if that
  fails, the card says the files go within a day.
- New listings (`#/moderation/listings`, `rpc/mod_listing_queue`): "A new employer's first
  job waits here until a moderator approves it. …" Each card: the job's title, "Changed
  after a decline", "Account suspended" or "Messaging limited" when they apply, "Posted
  <ago>"; the employer (a link to the profile), "Member since …", the verification
  ("Verified company", "Verified person", "Verification requested, not decided yet",
  "Verification not approved" or "Not verified"), for a company request the company name
  and IČO with "Check in ARES", the name given for verification, "Other jobs by this
  employer"; the job's category, place, pay, when, "Schedule details", minimum age and
  skills, and the description as written. A job open to people under 18 has the box "Open to
  people under 18: check that the job keeps these rules" with "No work between 22:00 and
  06:00.", "A shift is at most 8 hours." and "At most 40 hours in any 7 days.", and "Schedule
  in the employer's own words: check the details against the age" when its schedule details
  are the employer's own words. "Approve"; "Reason for declining" (up to 500
  characters; "The employer reads it. …") and "Decline" (without a reason: "Write a reason
  the employer will see."). The card goes after a decision, with a toast. When the employer
  changed the job since the page loaded it, the card is drawn again as it is now with "The
  employer changed this job while you were reading it. Here it is as it is now: read it again
  before you decide.", or goes with "This job is no longer waiting for review." The log reads
  "Listing: approved" / "Listing: declined" and the job's title as it was.
- Support (`#/moderation/support`, `rpc/mod_support_queue`; tab "Support"): the private
  messages from Help and support. Admins: "Private messages sent through Help and support.
  Admins see every request. Safety requests, signed-out ones and everything from people who may
  be under 18 are for admins only."; moderators: "Private messages sent through Help and support:
  those from signed-in adults that aren't about safety. Gigvanta's admins handle safety requests
  and everything from people who may be under 18." "Open" / "Resolved" switch (`?state=done`).
  Each card: the topic as heading, "Bot check not done" when the request wasn't checked,
  "Sent <when>", From (the account's name linking to the profile; "Not signed in · <email>";
  or "Account deleted"), Account ("Member since …"), Language, the message as written, the
  replies ("<staff name>, <when>"). A signed-in sender: "Reply" (hint "The person gets it as a
  notice on Gigvanta. Their email only says a reply arrived.", 4000 characters, counter) and
  "Send reply" ("Reply sent."). A signed-out sender (admins only: the sender's age is unknown,
  so moderators don't get these requests nor the address): "This person wasn't signed in, so
  only admins see this request. Reply from Gigvanta's shared support mailbox, never from your
  own; the reply isn't kept here.", when the address
  is an account's that may be under 18 also "This address belongs to an account that may be
  under 18. Don't put anyone's name or what anyone wrote in the reply.", and "Reply by email"
  (`mailto:<email>?subject=Gigvanta support`); without the address "An admin answers this
  one." A suspended sender's card also says "Account suspended" by the heading. An adult: "This
  account is suspended and can't sign in, so the reply goes to its email address in full.", and
  the reply's hint "The account is suspended: the reply goes in full to its email address, and
  shows on Gigvanta once the suspension ends." One that may be under 18 (admins only): the
  under-18 note above, "This account is suspended and may be under 18. The email carries no text
  of the reply: it says an admin will write to the account's address. After you send the reply,
  write to them from Gigvanta's shared support mailbox, never from your own.", the account's
  address and "Reply by email", then Reply as usual. "Mark resolved" / "Open again". The log names "Support: replied",
  "Support: resolved", "Support: opened again" with the kind "Support", never the text.
- Reports: the kind, "Reported by <n> people", the reasons (a known reason in the page's
  language, the reporter's own words as written), the text that was reported,
  "Hidden now" or "Can't message under-18s now", "Note for the log (optional)", "Restore" and
  "Uphold". Reports about the moderator are shown with both buttons off and "You can't decide
  on your own verification, your own listing or reports about you. Another moderator has to." A reported
  review (kind "Review") shows its stars and comment ("1/5" and the text), "See the
  account" (who wrote it) and "See whom it is about"; Restore shows it again, Uphold keeps
  it hidden; nobody decides a review they wrote or one about them.
- Log: the newest 50 decisions and looks at ID files, with who and when; an admin's action
  in words ("Job edited", "Post deleted", "Review deleted", "Messaging limited", "Added to
  moderators", …)
  followed by the item as the log kept it at the time: the job's title or the start of the
  post or comment in quotes (“…” / „…“), or the person's name ("Job deleted · “Úklid”",
  "Messaging limited · Jana N."; older rows: the person's name now), all as plain text; for
  an edit "Changed: title, pay", and the reason as "Note: …".
- Users (`#/moderation/users[?user=<id>]`, admins only): "Find a person" by name or id
  ("Show status"), and "Suspended now" (`rpc/admin_list_suspensions`: name, since, until,
  reason). A report about an account links here for admins ("Suspension of this account").
  The status ("Suspension: <name>", `rpc/admin_suspension`) says "This account isn't
  suspended." or "Suspended until <time>" / "until an admin lifts it" with the reason, since,
  by whom and what it hid ("2 jobs, 1 post, 0 comments"), and lists earlier suspensions.
  "Suspend account" asks in a dialog for a "Reason" (required, at most 200 characters; it
  goes in the account's notification and the log) and "Ends on (optional)" (a date: the
  suspension ends at midnight as that day starts, Prague time), with a warning while no
  contact address is set (`rpc/suspension_contact` null: "No contact address is set for
  suspended accounts yet, …"); "Lift suspension" asks for
  an optional reason for the log. Admins ("Admins can't be suspended.") and your own
  account get no button. Toasts "Suspended: <name>. Hidden: …" and "Suspension lifted:
  <name>. Shown again: …" (plus "<n> items stay hidden because of reports."). The log
  says "Account suspended", "Suspension lifted", "Suspension ended".
- A suspended account's refused write (hint `suspended`) reads "Your account is suspended,
  so you can't post, message, apply or change your profile. To ask about it, write to
  <contact>." (the address from `rpc/suspension_contact`, asked once per page).
- Admin (`#/moderation/admin`, admins only: `rpc/am_i_admin`; a moderator who opens it reads
  "This part is for Gigvanta's admins."): "Find a person" by "Name or account ID" (the name
  everyone sees, at least 2 characters; "Found: <n>", at most 20), each person with their
  role, "Member since …", "Admin" / "Moderator" / "Can't message under-18s now", "Limit
  messaging" or "Lift the limit", and "Make moderator" or "Remove from moderators" (each
  asked first in a dialog, the limit with "Reason (optional)"). Lifting says "This account
  can message people under 18 again. The reports about it are closed, as with Restore under
  Reports, and the people who reported it are told." (the server closes them as a Restore
  does). Below, "Moderators and
  admins", admins first, each moderator with "Remove from moderators"; admins are added and
  removed by the site owner in the database.

### 5.25 Admins elsewhere (web only)
- Job page, someone else's job: a "Moderation" card ("Only Gigvanta's admins see this. The
  employer is told about each change, with your reason if you give one.") with "Edit as
  moderator" (`#/moderate-job/<id>`) and "Delete job" (dialog "Delete this job?" with
  "Reason (optional)"; a refusal stays in the dialog, e.g. work under way).
- Edit as moderator: the Post a job form, prefilled, with "Status" (Open / Closed) and
  "Reason for the employer (optional)"; "Save changes" sends only what changed
  (`rpc/admin_update_job`), "Nothing was changed." when nothing did. The server's rules
  for jobs hold (youth hours, ended jobs, pay once someone is accepted, …). Raising the
  minimum age says "Anyone now younger than <n> has their application closed or their
  place cancelled, and is told." (an admin can't count the applications). An admin's own
  job reads "This is your own job"; one that is gone, closed, hidden or a draft "This job
  can't be edited here".
- Community: someone else's post has "Delete as moderator" in "More actions"; someone
  else's comment a "Delete as moderator" button; both ask first, with "Reason (optional)".
- Profiles: a review has "Delete as moderator" in its "More actions" menu (not on a
  review the admin wrote or one about them); see 5.18.

### 5.26 Marketing (web only, Gigvanta's admins)
- `#/marketing` (Overview), `#/marketing/queue`, `/calendar`, `/campaigns`, `/accounts`,
  `/analytics`, `/brand`, `/log` (`rpc/marketing_*`, server reference §4); anyone who isn't an
  admin gets "Page not found". Linked from the account menu ("Marketing", admins only, after
  "Moderation") and from Moderation → Admin ("Open Marketing"). No polling: a "Refresh" button.
  Each tab is a link with `aria-current="page"`, as in Moderation.
- Overview: "Emergency stop" first, in its own outlined block: a red "Emergency stop" button
  asks "Stop all marketing now?" ("Automation switches off and every scheduled ad goes back to
  Approved, so nothing is generated or published.", "Stop everything" / "Cancel"); while on,
  "The emergency stop is on. Nothing is generated or published." and "Lift the emergency stop"
  (dialog: "Automation stays off until you switch it on. Ads that went back to Approved need
  scheduling again."). "Automation": a switch "Make new ads every day" (off while stopped).
  "Ads": the count of each state, each a link to its tab; "Running campaigns: n". "Spending":
  "Claude API this month: $x of $y" with a bar, whether the Claude API is on, and "Paid
  advertising is off: Gigvanta spends no money on ads. Turning it on is a separate decision, not
  a setting here." (there is no field for it). "Limits": ideas a day (0-10), versions of each
  idea (1-4), formats, languages, "Use the Claude API for new ideas (optional)" with its note
  (only Gigvanta's own facts, every line checked against the site) and the monthly budget in
  USD (0-50); "Save limits". The form checks what the server checks first.
- Queue: "Waiting for review (n)", newest first, then "Approved and scheduled" (failed, approved,
  scheduled). Each ad: "30-second ad · Czech · 9:16 vertical · Version A", its state, when it was
  made; "Show the preview" downloads the video and poster with the admin's own session
  (`/storage/v1/object/authenticated/marketing/…`), types them by their bytes (MP4, JPEG, PNG;
  anything else: "A file here isn't an MP4, JPEG or PNG, so it isn't shown.") and plays them from
  `blob:` URLs in `<video controls>` (CSP `media-src 'self' blob:`); "Hide the preview" revokes
  them. Then the opening line, the lines (the generator's concept: `hook.lines[].text`, then each
  of `lines[].text`), caption, hashtags, link, campaign, "Facts used" (each fact id of
  `facts_used`, else of `hook.facts` and `lines[].fact`, with the ad's words that come from it),
  "Checks" ("All checks passed (n)" / "Failed checks: n of m", every check under "Every check",
  from the report's `ok` and `fails`), a note, and for a scheduled ad the publisher's note
  ("Waiting: Instagram isn't connected yet. Its secrets are listed under Accounts.") or a failed
  ad's error; a note that starts with one of the publisher's codes (`no_post_id: …`, `video_only:
  …`, `too_long: …`, `tiktok_unaudited: …`) is shown as that code's sentence (`mkt.why.<code>`), a
  platform's own message as it is. Waiting
  ads: "Note (optional)" (500), "Approve", "Reject"; an approved ad turns into its scheduled form
  in place, with focus on its heading. Approved, scheduled or failed ads: "Platform", "Date",
  "Time" ("Your computer's time."), "Schedule", and "Withdraw" (dialog "Withdraw this ad?", "This
  ad won't be published. This can't be undone."). Each button's name says which ad.
- Calendar: "Next 30 days" (scheduled, earliest first) and "Last 30 days" (published, latest
  first), by Prague day and with Prague's time ("Days and times are Prague time."): time,
  platform, the ad, the campaign, "Due, not out yet" (or the publisher's note) for a scheduled ad
  whose time has passed, "Open the post" (named "Open the post: <ad> on <platform>").
- Campaigns: "New campaign"; each campaign with its state, what and who it is for, languages,
  platforms, "Links": one per platform of the campaign
  (`https://gigvanta.eu/?utm_campaign=<link name>&utm_source=<platform>`, without a source when
  it has none), dates,
  "Ads: n · Sign-ups: n", notes, "Edit". The form: name, what it is for, who it is for,
  languages, platforms, "Link name" (3-40 small letters, digits or dashes, not starting with
  `organic-`, which is kept for posts without a campaign, unless the campaign already has it;
  read-only once the campaign has left draft), start and end dates, state, notes.
- Accounts: TikTok, Instagram, YouTube, Facebook with "Not connected" / "Connected" /
  "Connection problem" (the publisher's; its last error, a coded one as its sentence), when last
  checked, the account's handle (saved for
  reference) and the GitHub Actions secrets that connect it, as the publisher and the statistics
  read them (`.github/workflows/marketing.yml`, `marketing/README.md`): `TIKTOK_CLIENT_KEY`,
  `TIKTOK_CLIENT_SECRET`, `TIKTOK_REFRESH_TOKEN`; `META_ACCESS_TOKEN`, `INSTAGRAM_USER_ID`;
  `YOUTUBE_CLIENT_ID`, `YOUTUBE_CLIENT_SECRET`, `YOUTUBE_REFRESH_TOKEN`; `META_ACCESS_TOKEN`,
  `FACEBOOK_PAGE_ID`; for all: `SUPABASE_SERVICE_KEY`, and optionally `ANTHROPIC_API_KEY`,
  `ELEVENLABS_API_KEY` and `ELEVENLABS_VOICE_ID` (the voice-over). "Secrets are never stored in
  the database or shown on this page."
- Analytics: a period (7, 30, 90 days); plain tables with captions and CSS bars (no chart
  library): each ad's latest numbers (views, likes, comments, shares, clicks), sign-ups from the
  ads' links by campaign and source (looking for work, employers, other), where posts without a
  campaign are a row per month and source ("Posts without a campaign, December 2026", never in a
  campaign's row), and by day ("Nobody's account is linked to an ad."), and versions compared by
  template and version (views per ad). A wide table scrolls inside its own focusable box.
- Brand: the colours (ink, lime, surface, text, muted, olive, paper), Space Grotesk and Inter
  with samples, the logo, the music (our own, `marketing/audio/make_music.py`, no licence), and
  the rules every ad keeps (real screens with made-up sample data, only the site's own claims, no
  testimonials, reviews or invented numbers, gigvanta.eu at the end, an admin's approval, no paid
  advertising).
- Log: the newest 100 events: what happened ("Ad approved", "Ad scheduled", "Emergency stop",
  "Settings changed", and the workers' "Ad made, waiting for review", "The day's ads are made",
  "An ad's video couldn't be made", "An ad failed its checks and was left out", "Old ads' files
  removed from storage", "Post numbers collected", "The publisher refused an ad", "Not posted yet:
  the platform isn't connected", "Ad published", "Ad couldn't be published"; an unknown kind as it
  is), then the ad it was about ("30-second ad · Czech · 9:16 vertical · Version A"), the
  platform, the generator's counts ("Made: n · Left out: n", "Failed checks: n", "Files: n",
  "Posts measured: n"), the reason as a sentence for each of the publisher's codes
  (`details.code`: `not_scheduled`, `unknown_platform`, `not_connected`, `video_only`, `too_long`,
  `tiktok_unaudited`, `no_post_id`; an older event's or an unknown code's stored reason as it is,
  an admin's never) or else the error, the campaign, who (the admin, or "Generator", "Publisher",
  "Statistics") and when, the note. A picture ad names only its shape ("Picture ad · Czech · 1:1
  square").
- Sign-up keeps a campaign link: on boot the page reads `utm_campaign` (`^[a-z0-9-]{3,40}$`) and
  `utm_source` (`^[a-z0-9-]{1,20}$`, left out otherwise) from the address once, keeps them in the
  tab's `sessionStorage` (`gv.utm`), sends them with the sign-up's `data`, and forgets them as
  soon as the sign-up has gone. Nothing else of the address is kept; the server counts the
  sign-up per day and removes both from the account and from the copy Auth keeps in its identity.

### 5.27 Help and support (web only, anyone)
- `#/support` (`?topic=account|privacy|safety|verification|other` picks the topic), linked
  from the footer ("Help and support"), Privacy ("Write to Gigvanta support", with
  `?topic=privacy`), the guide's end ("Questions about Gigvanta itself? Write to Gigvanta
  support"), the suspension texts ("…write to Gigvanta support on gigvanta.eu/#/support" when
  no contact address is set) and the desktop app (Settings, "Help and support"; About).
- Title "Help and support"; lede "Questions about your account, your data, safety or employer
  verification? Write to us here. Your message isn't public: Gigvanta's admins read it.
  Moderators help with other topics from adults; safety questions and anything from someone who
  may be under 18 are handled by Gigvanta's admins only." A note: "If someone is in danger right now, call
  112 first. Help lines for young people are in the guide." ("Where to get help" → `#/guide`).
- Form: "What is it about?" (My account; My data or a privacy request; Safety; Employer
  verification; Something else), "Your message" (20..4000 characters, counter, hint "Don't
  include passwords or ID numbers."), signed out also "Your email address" ("We use it only
  to reply to this message.") and the bot check (Turnstile, as on sign-in), a privacy note
  with a link to Privacy, "Send". A hidden field bots fill in is sent as `p_website`.
- Sent: "Message sent" with "…you'll get a notice on Gigvanta, and an email if account emails
  are on…" (signed in) or "Gigvanta's admins will reply by email to <email>." (signed out); "Write
  another message".
- Signed in: "Your messages", newest first: topic, "Open" / "Resolved", "Sent <when>", the
  message, the replies signed "Gigvanta support" or "No reply yet."
- At the end: GitHub is named only for bugs in the open-source code ("…That page is public,
  so never put personal details there.").
- Errors: §7 (`support_*`); 429 with `details: support`: "You've sent several messages in a
  short time. Please wait a while before sending another."; 429 `support_busy` (too many
  signed-out requests at once): "Many requests are arriving right now. Please try again in an
  hour, or write to us at <contact>." (the address from `rpc/suspension_contact`; without one
  the sentence ends after "an hour").

### 5.28 For employers (web only, anyone)
- `#/employers`, linked from the home page's employers section ("For employers", beside
  "Post a job") and the footer ("For employers"). The header has no room for it (the signed-out
  header is checked to fit from 760 px in Czech).
- Title "Hire students and young people in Prague"; lede: free, short jobs and part-time
  work for students and young people from 15 up, in Prague, other Czech cities or online.
  "Post a job" (to `#/post-job`, which opens the employer sign-up when signed out) at the top
  and the end.
- Sections: "How it works" (create an employer account, 18 or over; post a job; "A
  moderator checks your first listing." and later ones go live at once; choose someone,
  mark the work done, review each other), "What it costs" (nothing; Gigvanta doesn't handle
  payments), "Rules for jobs open to under-18s" (minimum age 15/16/18; 06:00–22:00, at most
  8 hours a shift and 40 hours in any 7 days; adults may only start a chat with someone
  under 18 who applied or wrote first), "A listing people want to answer" (tasks, place, who
  it suits, what to bring, at least 120 letters and digits (spaces count, punctuation
  doesn't); real dates and times; the minimum wage
  134.40 Kč an hour in 2026, 148.30 Kč from 1 January 2027), "Verification" (company by IČO
  in ARES with no ID photos; a private person by ID photo and selfie, deleted after the
  decision; "Verification opens soon. You can post jobs before then." while it is closed)
  and "Questions" (support page with `?topic=verification`, and the guide). No figures,
  quotes or reviews.

---

## 6. Global UI behaviour to carry over

- **Toasts:** info, success and danger. They stack, are announced to screen readers, and
  stay about 4 s. Errors from services show as danger toasts.
- **Dialogs (MwDialog):** title, body, confirm/cancel, `danger` style (coral fill,
  white text), error text above the buttons, "Please wait…" while busy, `closeOnAccept`
  off for flows that can fail.
- **Fields:** label above, placeholder, hint below, error below in danger colour. An
  error re-checks as you type. Focus goes to the first error. A live counter shows on
  long fields.
- **Empty states:** a title, one sentence, then one text or primary action.
- **Accessibility:**
  - the accessible names in the app are specific ("Apply for <title>", "Report message
    from <name>: <text>", "Notifications, 3 unread"). Reuse them as `aria-label`s;
  - focus ring 2 px accentText;
  - reduced motion;
  - 4.5:1 contrast on all text (tokens pre-checked in Theme.qml comments).
- **Text from users** is always inserted as text, never HTML (website `el()` pattern).
- **A screen that can't be imported** (web: a tab left open across a deploy): the router
  loads the page again once, when the site answers (`core/staleReload.js`, a note in
  sessionStorage `gv.importReload` keeps it to once); if it still fails, "This page
  couldn't be loaded. Please try again." with "Try again" (which loads the page again,
  since the browser keeps a failed import for the page) and "Go to the front page".
  Offline it doesn't reload. The Pages workflow publishes the modules under
  `js-<commit>/` and points `index.html` there, so such a tab never mixes its old
  modules with new ones: the screen's import fails and the page loads again (`js/`
  is still published for tabs opened before the first deploy with a build folder).

---

## 7. Server refusal hints and their wording (SafetyService::refusalText)

| hint | where | text |
|---|---|---|
| minor_contact | new chat, adult to under-18 | "To keep young people safe, adults can only start a chat with someone under 18 who applied to one of their jobs or wrote to them first." |
| minor_reply_needed | chat after a birth-year correction | "Your year of birth was corrected, so you now count as an adult here. To keep young people safe, you can write to this person again once they write to you." |
| restricted | messaging under-18s after 3 reporters | "Several people reported this account, so it can't message anyone under 18 until a Gigvanta moderator has reviewed the reports." |
| rate_limit (429) | any counted action | app (queued sync): "You're sending a lot in a short time. The rest waits here and goes out later, as the limit allows." The server's own message is "You're sending a lot in a short time. Wait a little and it will go through." **The web has no queue, so use a "wait a little and try again" wording.** |
| contact_rate_limit (429 on contact_check) | starting chats | "You're starting a lot of chats in a short time. Wait a little and try again." |
| application_rate_limit (web label for 429 with `details: application`) | applying | "You've sent as many applications as one account can in 24 hours. Please try again later." (cs: "Za 24 hodin jste poslali tolik přihlášek, kolik jeden účet může. Zkuste to prosím později.") The 1.1 app keeps the application queued and shows its `rate_limit` sentence; 1.0 removes it and says "Your application couldn't be sent. The job may no longer be available." |
| job_hidden | hiring on a hidden job | "This job was hidden after reports. Nobody can be hired for it until a moderator has reviewed it." |
| job_hidden_locked | editing or deleting a hidden job | "This job was hidden after reports. It can't be edited or deleted until a moderator has reviewed it, but you can close it." |
| repost | posting text like a hidden job | "A job with this title or description was hidden after reports, so it can't be posted again until a moderator has reviewed it." |
| blocked | application step across a block | "One of you has blocked the other, so this application can't go ahead." |
| before_start | starting or completing work before the job's first day | "This job hasn't reached its first day yet. The work can be started, and confirmed complete, from that day." |
| not_confirmed | an employer's review before the worker confirmed the job | "You can review this person once they confirm the job happened." |
| reason_refused | a cancel reason across a block, or from an account that may not write to the under-18 on the other side | "You can't write to this person, so the work can only be cancelled without a reason. Clear the reason and try again." |
| comment_refused | a review's comment from an account limited toward the person it is about (only on a review that would otherwise be saved; 20261227000000_safety_highs.sql) | "You can't write to this person, so the review can only be left without a comment. Clear the comment and try again." |
| restricted (comment) | a limited account's comment on a post by someone under 18, or an edit of its text. The server's hint is `restricted`; the web shows `refusal.restricted_comment` for it in the comment context, the app maps it to `restricted_comment` for `post_comments` | "Several people reported this account, so it can't comment on posts by anyone under 18 until a Gigvanta moderator has reviewed the reports." |
| name_locked | a limited account changing its name | "Several people reported this account, so its name can't be changed until a Gigvanta moderator has reviewed the reports." |
| support_topic, support_message_short, support_message_long, support_email, support_bot_check | Help and support form (web) | "Choose what your question is about." / "Write at least 20 characters, so we know how to help." / "The message can be at most 4000 characters." / "Enter an email address we can reply to." / "Finish the check that you're not a bot, then send again." |
| support_reply_empty, support_no_account, support_reply_limit, support_done | Moderation, Support (web) | "Write the reply first." / "This request was sent without an account, so it can't get a notice. Reply by email." / "This request has had as many replies as it may for now (3 an hour, 5 a day). Please wait before you write again." / "This request is marked done. Mark it as new again before you reply." |
| suspended (no contact address set) | any write; sign-in | "…To ask about it, write to Gigvanta support on gigvanta.eu/#/support." (it was "use the contact details on Gigvanta's website") |
| job_text_locked | a limited employer changing the text, pay, schedule or other details (or lowering the minimum age) of a job someone under 18 applied to or chats about | "Several people reported this account, so a job that someone under 18 applied to or chats about can't be changed (its text, pay, dates or other details) until a Gigvanta moderator has reviewed the reports. You can still close the job, raise its minimum age or delete it." |
| id_fixed | changing a row's id | internal, never shown. Give a generic "Couldn't save. Please try again." |
| adult_unconfirmed | opening a job (posting, publishing a draft, reopening) or starting a chat with someone under 18, by an employer without a year of birth or one under 18 | "Employers on Gigvanta must be 18 or over. Confirm your year of birth in Settings first." The app checks first and keeps the job, so a draft is never lost. |
| employer_under_18 / birth_year_set / bad_year | `rpc/confirm_birth_year` | "Employers on Gigvanta must be 18 or over." / "Your year of birth is already saved." / "Enter the year you were born, e.g. 1990." |
| verification_closed | `rpc/request_verification` while verification is closed on the server | "Verification opens soon. Until then your jobs and messages work as usual." |
| minor_private | turning Private profile off under 18 | "People under 18 always have a private profile on Gigvanta." |
| teen_reply_needed | a second message to someone under 18 before they replied | "You can send one message to someone under 18 you haven't talked to before. Wait for their reply before you write again." |
| minor_chat_rate_limit (web label for 429 with `details: minor_chat`, in every context, before the contact and application cases) | new chats between young people | "You've started as many new chats with other young people as you can today. Try again tomorrow." |
| unavailable | a new chat with an account that isn't there or can't be reached (contact_check or the header) | "This person isn't available, so you can't start a chat with them." |
| no_back_to_draft | setting an open or closed job back to draft | "A published job can't go back to being a draft. You can close it instead." |
| reopen_limit | applying again to a job after withdrawing twice | "You've applied again to this job twice already, so you can't apply again." |
| profile_text_locked | an account a moderator or admin limited changing its profile text, location, skills or experience | "A Gigvanta moderator limited this account, so your profile text, location, skills and experience are hidden and can't be changed until the limit is lifted." |
| job_title_short | opening a job or editing its title or description (20261229000000_listing_quality.sql) | "The title is too short. Use at least 8 characters and 2 words that say what the work is." |
| job_description_short | the same | "The description is too short. Write at least 120 letters and digits (spaces count, punctuation doesn't) and 20 words: the tasks, the place, who the job suits and what to bring." |
| job_description_repetitive | the same | "The description repeats itself or the title. Describe the tasks, the place, who the job suits and what to bring." |
| job_schedule_incomplete | opening a job or editing its schedule without a kind, times or (Flexible) details | "Say when the work is: the date or the days with start and end times, or for a flexible job how much time it takes." |
| job_schedule_unrealistic | over 48 h in 7 days for an 18+ job | "A job can ask for at most {hours} hours of work in any 7 days." (48; the app says 48) |
| job_pay_unrealistic | hourly pay under the minimum wage or over 2,000 Kč, fixed over 200,000 Kč | web: "Check the pay: hourly pay must be at least the Czech minimum wage ({min} Kč an hour now) and at most {hourlyMax} Kč; a fixed pay at most {fixedMax} Kč."; app: the same without the current rate |
| (any other hint) | anywhere | the context's general sentence (`error.<context>`), never the hint itself |

Errors are PostgREST JSON `{code, message, hint, details}`. The code is 42501 for
refusals and PT429, which returns HTTP 429. A new-chat refusal can also come as HTTP 403
with the `X-Gigvanta-Refusal` header, which may not be readable cross-origin. Ask
`contact_check` first. When the page can read the header, api/http.js puts it on the
error as its hint; contact_check's `refusal` is read through the same table.

Generic network error: "Can't reach Gigvanta. Check your internet connection." Session
expired: "Your online session has ended. Sign in again…" Share link not visible: "That
link isn't available to you."

---

## 8. Trust and safety wording on today's website (to replace or keep)

- "Accounts are not verified: meet in public and never pay to apply." (live section)
- "Employers are not verified: meet in public and never pay to apply." (job share page)
- "Profiles are not verified. Meet in public and never pay to apply."
- footer "Items marked DEMO are sample data; employers are not verified."
- FAQ "Are the jobs real?" and "Where is my data, and what is public?". This long answer
  also states the public/private split, which stays true. The web adds the ID-document
  wording from the design.

The web replaces these with the badges "Verified company" / "Verified person" / "Not
verified yet" (a neutral warning with a one-line explanation). When applying to an
unverified employer, show a short safety tip: meet in public, never pay to apply, tell a
parent.

---

## 9. App-only things the web leaves out (by design)

Offline mode and sync status ("Sync now", "Synced N min ago"), demo accounts, the
"Switch demo account" menu and DEMO ribbon accounts, local-only accounts, carrying 1.0
data over, auto-update, the per-computer minimum-age setting, "Reset preferences" (on the
web: theme and language only, kept in localStorage), and the "Show in folder" dialog
after an export.
