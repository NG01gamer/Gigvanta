# Gigvanta on the web, and verified employers

This is the design of the website at <https://gigvanta.eu/>: the browser
version of Gigvanta and the verification of employers. The colours, type and
components it uses are in [BRAND.md](BRAND.md). The screen wording and the
server rules it follows are collected in [web/ui-reference.md](web/ui-reference.md)
and [web/server-reference.md](web/server-reference.md).

## Why

Most young people find a brigáda on their phone. Someone who sees a tutoring
job on their phone should not need a Windows or Mac computer and an install to
apply. The website therefore offers what the app offers. Employers are
verified, because for a platform with 15-year-olds an unknown employer is the
biggest trust gap.

Success: a teenager can find, save and apply for a job, chat about it and
follow the application from a phone browser, in Czech or English, with the
same account and the same protections as the desktop app; an employer can
post and manage a job there too; employers show as verified or unverified
everywhere.

## Principles

- **Unverified employers can reach everyone**, with a clear "Unverified
  employer" badge on their jobs, profile and chats. (The server's rules still
  apply to everyone: an adult can only start a chat with someone under 18 who
  applied to their job or wrote first, rate limits, reports, blocks.)
- **Czech and English**, Czech by default for Czech and Slovak browsers, a
  visible switch, remembered per browser. Czech uses vykání throughout,
  because parents and employers read the site too.
- Users never see the app's former name or "build it yourself". Internal names
  needed to carry 1.0 data over (data folders, the `microwork://` link scheme,
  the 1.0 updater path) stay, unseen.
- Ideas may come from other job sites, but never their names, text or look.
- Priorities: verification and the browser version first; scheduling and
  availability, notifications outside the app and better matching next; map,
  portfolios, recurring bookings and analytics later.

## How the browser version is built

**Plain JavaScript modules, no build step, on GitHub Pages.** Native ES
modules split the site into screens; a small router on `#/...` paths (Pages
can't rewrite URLs); text from `i18n/cs.json` and `i18n/en.json`. No
dependencies means no supply-chain risk, a strict Content-Security-Policy meta
tag, and nothing to build in CI. The cost is more hand-written UI code than
with a framework.

Alternatives that were weighed and not taken:

- A framework (Preact or Svelte) with a Vite build in the Pages workflow:
  faster to write big screens, but it adds a toolchain, dependency updates and
  a build to the publish step, for a site of about a dozen screens.
- Qt for WebAssembly, reusing the QML app: one codebase, but a 20–30 MB
  download, poor phone keyboards and accessibility, and the app's offline
  SQLite layer doesn't map to a browser.

## The browser version

Same Supabase project, same tables, same server rules; the browser holds only
the public anon key and the user's session. All user text is inserted as
text, never HTML.

Screens (mobile first, also good on desktop):

- **Find work** (no sign-in needed): search, category, place (a Prague district, another
  Czech city or Online), pay
  (hourly/fixed, minimum), duration, experience, remote, "suitable for my
  age" (from the profile when signed in), sort; a "one-off" chip (from the
  job's duration). Chips for weekend, after school and summer need dates and
  times on jobs, so they come with scheduling. Job cards: pay per hour or
  fixed, place, age limit, posted ago, verified badge.
- **Job detail**: structured facts block, Apply/Save at top and bottom,
  employer card with badge and rating, report, share (copy link, WhatsApp),
  similar jobs. The existing `#job-<id>` share links open here.
- **Sign up / sign in / forgot password (code)**: with email confirmation on,
  sign-up ends with a "check your email" step; the same age and role rules as
  the app; a Cloudflare Turnstile bot check on each form.
- **Settings**: private profile, hidden categories, change password/email
  (signs in again first, as the app does), download my data, delete account,
  blocked people, language, theme.
- **My applications** with a progress timeline (applied → accepted → started
  → completed, or withdrawn/declined), withdraw, review after completion.
- **Saved jobs.**
- **Messages**: inbox and thread, the same youth-safety behaviour as the app
  (`contact_check` before an adult opens a chat, the safety note in
  adult-minor chats, contact-detail warnings, per-message report), polling
  every 20 s while open (the server has no realtime).
- **Notifications** bell and list, mark read. The server stores English
  sentences; the web writes each notification's text itself from its kind,
  the person and the job, in the chosen language.
- **Profile** (own and others'), reviews, edit.
- **Community feed**: posts, comments, likes, report.
- **Employers**: post a job (same steps and checks as the app), my jobs
  (open/drafts/closed), applicants with accept/decline/start/complete and
  hours, verification status and request.

Not on the web, by design: offline mode, demo and computer-only accounts,
carrying 1.0 data over, auto-update.

Every server refusal hint (`minor_contact`, `restricted`, `rate_limit`,
`job_hidden`, `blocked`, `minor_reply_needed`, `id_fixed`, ...) gets the same
human wording as in the app, in both languages. The new-chat refusal header
(`X-Gigvanta-Refusal`) is not readable cross-origin; the web asks
`contact_check` first, as the app does, so it doesn't depend on it.

## The website around it

The home page is a real front page, in both languages: a live job search box
and the newest jobs; "For young people", "For employers" and "For parents"
sections; a "Working at 15–17" guide summarising the Czech rules (hours, no
night work, holidays only while in compulsory school, guardian consent) with
sources and a note to check with the Labour Office (see
[web/working-at-15-17-sources.md](web/working-at-15-17-sources.md)); FAQ; and
the download section, which shows the version each file really is and falls
back to the releases page. Download stays for people who want the desktop app.

## Verified employers

Two kinds of employer, both of which can be verified:

- **Company**: company name and IČO (the public Czech business register,
  ARES), optional business email and website. A moderator checks the IČO in
  ARES and approves by hand. The verified company name (public in ARES
  anyway) is shown with the badge, so "Verified" says which company was
  checked, even when the person's own profile is private.
- **Private person** (parents, neighbours: most tutoring, babysitting and
  pet-sitting jobs): must be 18+. They upload a photo of an identity
  document and a selfie holding it. A moderator compares name, photo and age
  with the account and approves or rejects. Badge: "Verified person".

Status per employer: `unverified` (default), `pending`, `verified`,
`rejected` (with a reason the employer sees). Clients can request (→
`pending`) and read their own state; only moderators decide. Changing the
company name, IČO or the person's legal name after verification sends it
back to `pending`.

**ID documents are the most sensitive data Gigvanta holds**, so:

- they go to a private storage bucket only the uploader can write and only
  moderators can read, through short-lived signed links; never public, never
  in exports to other users;
- they are **deleted automatically once the moderator decides** (and after 30
  days if nobody has), keeping only the outcome: verified, date, by which
  moderator, legal name as checked, "18+ confirmed";
- the upload screen says exactly this before anything is uploaded, and the
  privacy text and "Download my data" / "Delete account" cover it;
- uploads are limited in size and type (JPEG/PNG/PDF) and rate-limited;
- the handling is to be checked against GDPR (personal data of identity
  documents) before launch; a bank-identity service (Bank iD) is a later,
  less data-heavy option.

Public, read-only on profiles and public jobs: `verification` (`company` /
`person` / none) and, for companies, the verified company name. Badges
everywhere, web and desktop: "Verified company", "Verified person", and a
neutral "Not verified yet" warning with a one-line explanation. Applying to an
unverified employer shows a short safety tip (meet in public, never pay to
apply, tell a parent).

**Moderators.** A `moderators` list on the server lets chosen accounts use a
moderator page on the web, through functions that check the list: the
verification queue (with the uploaded documents) and the report queue with
restore/uphold, including the kept copies of deleted accounts' reported
content (the privacy text says "only Gigvanta's moderators" can read them).
Moderators can't decide on their own verification or on reports about
themselves, and every decision is logged (who, what, when). Resetting rate
limits stays with the operator and the service key.

## Desktop app

From 1.2.0 the app shows the badges and the employer's own verification
status (local schema v15; see ONLINE_DESIGN.md, Client sync) and links to the
website to request verification; uploading documents is web-only. Its privacy
text says that only Gigvanta's moderators read reports and kept content, and
links to the website's privacy page.

## Later

- Scheduling and matching: exact dates, start times, duration, repeating
  schedules, worker availability calendar, filters by availability and
  skills, a "shortlisted" application step, reviews marked as from a
  confirmed completed job, saved searches.
- Notifications outside the app: optional email, later web push.
- Map with approximate locations, portfolios and shareable profiles,
  recurring bookings, employer statistics, recommendations, saved-job
  folders and alerts, message attachments, appeals.

## Constraints

- Production deploys every new migration when main is pushed; a deployed
  migration is never edited; every rule is enforced on the server, not only
  in a client.
- GitHub Pages: static, no server code, no custom headers (CSP via meta).
- The web uses only the anon key; moderators act through their own session.
- Accessibility at least as good as the desktop app (keyboard, labels,
  contrast, reduced motion); works at 360 px wide.
- Both languages complete for every screen.
- Tests: server rules in pytest; the web app has Playwright tests run in CI
  against the local stack; the desktop app keeps its existing tests.

## Before launch

- Email sending in Supabase (custom SMTP) with Confirm email on, and the
  website address in Supabase's Site URL and redirect URLs.
- A GDPR check of the ID-upload handling.
- The first moderators chosen.
- The "Working at 15–17" guide checked by someone qualified.
