# Gigvanta on the web, and verified employers — design

Status: draft for the owner's approval. Date: 2026-12-07.

## Why

Most young people find a brigáda on their phone. Today gigvanta's website is a
download page with a few live jobs: someone who sees a tutoring job on their
phone can't apply without a Windows or Mac computer and an install. The owner
wants the website to offer what the app offers, to take inspiration (ideas,
never names, text or look) from Jobs.cz, Práce.cz, Indeed, Fajn-brigády and
PlnoPráce, and to remove "build it yourself" and every MicroWork mention
(done: commits f492672 and the app text change). Employers are not verified,
which the site itself admits; for a platform with 15-year-olds that is the
biggest trust gap.

Success: a teenager can find, save and apply for a job, chat about it and
follow the application from a phone browser, in Czech or English, with the
same account and the same protections as the desktop app; an employer can
post and manage a job there too; employers show as verified or unverified
everywhere.

## Decisions already made by the owner

- **Unverified employers can reach everyone**, with a clear "Unverified
  employer" badge on their jobs, profile and chats. (The server's existing
  rules still apply to everyone: an adult can only start a chat with someone
  under 18 who applied to their job or wrote first, rate limits, reports,
  blocks.)
- **Czech and English**, Czech by default for Czech browsers, a visible
  switch, remembered per browser.
- **Remove** "build it yourself" and MicroWork from what users see. Internal
  names needed to carry 1.0 data over (data folders, the `microwork://` link
  scheme, the 1.0 updater path) stay, unseen.
- Priorities, from the owner's list: verification and the browser version are
  critical; scheduling/availability, notifications outside the app and better
  matching are high; map, portfolios, recurring bookings and analytics later.

## Approaches considered for the browser version

1. **Plain JavaScript modules, no build step, on GitHub Pages (chosen).** The
   site already works this way (one 57 KB page, no libraries). Native ES
   modules split it into screens; a tiny router on `#/...` paths (Pages can't
   rewrite URLs); text from `cs.json`/`en.json`. No dependencies means no
   supply-chain risk, a strict Content-Security-Policy meta tag, and nothing
   to build in CI. Cost: more hand-written UI code than with a framework.
2. **A framework (Preact/Svelte) with a Vite build in the Pages workflow.**
   Faster to write big screens, but adds a toolchain, dependency updates and a
   build to the publish step, for a site of about a dozen screens.
3. **Qt for WebAssembly, reusing the QML app.** One codebase, but a 20–30 MB
   download, poor phone keyboards and accessibility, and the app's offline
   SQLite layer doesn't map to a browser. Rejected.

## The browser version (web app)

Same Supabase project, same tables, same server rules; the browser holds only
the public anon key and the user's session. All user text is inserted as
text, never HTML (as the site does now).

Screens (mobile first, also good on desktop):

- **Find work** (no sign-in needed): search, category, Prague district, pay
  (hourly/fixed, minimum), duration, experience, remote, "suitable for my
  age" (from the profile when signed in), sort; a "one-off" chip (from the
  job's duration). Chips for weekend, after school and summer need dates and
  times on jobs, so they come with scheduling (phase 2). Job cards: pay per hour
  or fixed, district, age limit, posted ago, verified badge.
- **Job detail**: structured facts block, Apply/Save at top and bottom,
  employer card with badge and rating, report, share (copy link, WhatsApp),
  similar jobs. The existing `#job-<id>` share links open here.
- **Sign up / sign in / forgot password (code)** (if email confirmation is
  on, sign-up ends with a "check your email" step; reset codes and email
  changes need the owner's email sending, see below), with the same age and role
  rules as the app. **Settings**: private profile, hidden categories, change
  password/email (signs in again first, as the app does), download my data,
  delete account, blocked people, language, theme.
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
(`X-Gigvanta-Refusal`) may not be readable cross-origin; the web asks
`contact_check` first, as the app does, so it doesn't depend on it.

## The website around it

Home becomes a real front page, in both languages: live job search box and
newest jobs; "For young people", "For employers" and "For parents" sections;
a "Working at 15–17" guide summarising the Czech rules (hours, no night work,
holidays-only while in compulsory school, guardian consent) with sources and
a note to check with the Labour Office (the owner should have it checked
before relying on it); FAQ; the download section, which shows the version
each file really is and works before 1.1.0 is tagged (falls back to the
releases page). Download stays for people who want the desktop app.

## Verified employers

Two kinds of employer, both of which can be verified (owner's decision:
"normal people can upload an ID to be verified"):

- **Company**: company name and IČO (the public Czech business register,
  ARES), optional business email and website. The moderator checks the IČO
  in ARES and approves by hand. The verified company name (public in ARES
  anyway) is shown with the badge, so "Verified" says which company was
  checked, even when the person's own profile is private.
- **Private person** (parents, neighbours: most tutoring, babysitting and
  pet-sitting jobs): must be 18+. They upload a photo of an identity
  document and a selfie holding it. The moderator compares name, photo and
  age with the account and approves or rejects. Badge: "Verified person".

Status per employer: `unverified` (default), `pending`, `verified`,
`rejected` (with a reason the employer sees). Clients can request (→
`pending`) and read their own state; only moderators decide. Changing the
company name, IČO or the person's legal name after verification sends it
back to `pending`.

**ID documents are the most sensitive data Gigvanta would hold**, so:
- they go to a private storage bucket only the uploader can write and only
  moderators can read, through short-lived signed links; never public, never
  in exports to other users;
- they are **deleted automatically once the moderator decides** (and after 30
  days if nobody has), keeping only the outcome: verified, date, by which
  moderator, legal name as checked, "18+ confirmed";
- the upload screen says exactly this before anything is uploaded, and the
  privacy text and "Download my data" / "Delete account" are updated;
- uploads are limited in size and type (JPEG/PNG/PDF) and rate-limited.
- The owner should have this checked against GDPR (personal data of
  identity documents) before launch; a bank-identity service (Bank iD) is a
  later, less data-heavy option.

Public, read-only on profiles and public jobs: `verification` (`company` /
`person` / none) and, for companies, the verified company name. Badges
everywhere, web and desktop: "Verified company", "Verified person", and a
neutral "Not verified yet" warning with a one-line explanation. Applying to an
unverified employer shows a short safety tip (meet in public, never pay to
apply, tell a parent).

**Moderators.** Today moderation needs the service key. A `moderators` list
on the server lets chosen accounts use a moderator page on the web, through
functions that check the list: the verification queue (with the uploaded
documents) and the existing report queue with restore/uphold, including the
kept copies of deleted accounts' reported content (the privacy text changes
from "only the operator" to "only Gigvanta's moderators"). Moderators can't
decide on their own verification or on reports about themselves, and every
decision is logged (who, what, when). Resetting rate limits stays
operator-only.

## Later phases (separate designs)

2. Scheduling and matching: exact dates, start times, duration, repeating
   schedules, worker availability calendar, filters by availability and
   skills, a "shortlisted" application step, reviews marked as from a
   confirmed completed job, saved searches.
3. Notifications outside the app: optional email (needs an email provider the
   owner chooses; the same one fixes "Forgot password" delivery), later web
   push.
4. Map with approximate locations, portfolios and shareable profiles,
   recurring bookings, employer statistics, recommendations, saved-job
   folders and alerts, message attachments, appeals.

## Constraints

- Production deploys every new migration when main is pushed; never edit a
  deployed migration; every rule enforced on the server, not only in a client.
- GitHub Pages: static, no server code, no custom headers (CSP via meta).
- The web uses only the anon key; moderators act through their own session.
- Accessibility at least as good as the current site (keyboard, labels,
  contrast, reduced motion), works at 360 px wide.
- Both languages complete for every screen; Czech by default for Czech
  browsers.
- Tests: server rules in pytest; the web app gets Playwright tests run in CI
  against the local stack; the desktop app keeps its existing gate.

## Left to the builder

Exact file layout of the web modules, visual details within the existing site
style, polling intervals, which Playwright journeys to automate (at minimum:
sign up → apply → chat → employer accepts; verification request → moderator
approves → badge shows; Czech/English switch).

## Desktop app in this phase

The app shows the badges and the employer's own verification status (a local
schema bump and sync of the new public fields) and links to the website to
request verification; uploading documents is web-only. This ships in the
app's next release after 1.1.0.

## Owner actions this needs

- Set up email sending in Supabase (custom SMTP) and decide on Confirm email
  (recommended on, now that anyone can sign up from a browser); add the
  website address to Supabase's Site URL and redirect URLs.
- Have the ID-upload handling checked for GDPR before launch.

- Push main (the safety work) before this ships, and tag v1.1.0.
- Choose who the first moderators are.
- Have the "Working at 15–17" guide checked.
- The GitHub repository is still named `microwork`, so the website address is
  `…github.io/microwork/`. Renaming the repository to `gigvanta` (Settings →
  General) changes the address; GitHub redirects the old repository and
  release links (the 1.0 updater keeps working) but not the old Pages
  address, so shared links on the old address would break. A custom domain
  (gigvanta.eu) avoids that. Until then the address keeps the old name.
