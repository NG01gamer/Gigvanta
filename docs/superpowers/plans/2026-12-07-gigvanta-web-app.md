# Gigvanta on the web Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Execution method chosen: subagent-driven, run through workflows.

**Goal:** Phase 1 of the approved design. A teenager can find, save and apply for a job, chat about it and follow the application from a phone browser in Czech or English. An employer can post and manage jobs there. Employers show as verified (company or private person) or not verified, on the web and in the desktop app.

**Architecture:** Plain ES modules with no build step, served by GitHub Pages from `website/`. A hash router on `#/...` that still accepts the old `#job-<id>` and `#profile-<id>` links. Text comes from `i18n/cs.json` and `i18n/en.json`. A small fetch wrapper talks to Supabase Auth, REST, RPC and Storage with the anon key and the user's session. Every rule is enforced on the server. Server changes are new, additive migrations that the 1.0 and 1.1 desktop apps tolerate. The work ships as five milestones (M1–M5), and each one can go to main on its own.

**Tech Stack:** HTML, CSS and vanilla JavaScript modules (no runtime dependencies). Node 22 `node --test` for unit tests. Playwright (`@playwright/test`, pinned) and `@axe-core/playwright` for browser tests, both test-only. PostgreSQL migrations, PostgREST, GoTrue and Supabase Storage. pytest for server rules. C++20, Qt 6 and QML for M5.

**Spec:** `docs/superpowers/specs/2026-12-07-gigvanta-web-design.md` (approved; the owner's decisions in it are final).

**Reference contracts** (read the sections a task names; they hold the exact app wording that the web reuses):
- `docs/superpowers/plans/web-reference/server-contract.md`: tables, grants, RLS, RPCs, refusal hints, notifications, rate limits, local stack versus production. Cited below as **SC §n**.
- `docs/superpowers/plans/web-reference/ui-contract.md`: tokens, fixed lists, limits, every screen's wording. Cited as **UI §n**.
- `docs/superpowers/plans/web-reference/research.md`: notes on Czech job sites (ideas only) and the rules for working minors, with sources.

## Global Constraints

- Work on branch `web` only. Do not push. Every commit message ends with the attribution trailers the executing session is given.
- Production applies every new file in `supabase/migrations/` when main is pushed. **Never edit an existing migration.** New migration files sort after `20261213000400` and start at `20261214000000_`. Every change must be additive and backward compatible: no dropped or renamed columns, views only gain columns at the end, and new columns are nullable or have defaults. The 1.0 and 1.1 desktop apps read with `select=*` and must keep working.
- Every rule is enforced on the server. A client check only gives earlier, friendlier feedback.
- The browser holds only the anon key and the user's session. Never ship or use the service key in `website/`.
- No runtime dependencies in `website/`: no npm, no CDN, no build step. `website/` is published exactly as it is.
- Never use `innerHTML`, `outerHTML`, `insertAdjacentHTML`, `document.write`, inline event handlers or `setAttribute('style', …)`. Insert user text as text only, with `core/dom.js` `el()`. Set dynamic colours through `element.style.<prop>`.
- Strict CSP meta tag (Task 2). It allows no inline script or style, and Trusted Types are required. A meta CSP cannot set `frame-ancestors`, and Pages sends no `X-Frame-Options`, so framing is refused in `main.js` instead (Task 2).
- The site's browser origin is `https://ng01gamer.github.io`, which every GitHub Pages project on that account shares. Anything stored in `localStorage`/`sessionStorage` (the session with its refresh token, chat drafts) can be read by any other page published on that account. Until the site moves to its own domain (Open owner item 12), no other Pages project may be published on that account, and the `/microwork/` redirect stub (owner item 9), if made, must be a plain HTML page that runs no script.
- `website/index.html` must keep these exact strings, because `.github/workflows/pages.yml` asserts them: `<meta name="gigvanta:supabase-url" content="">`, `<meta name="gigvanta:supabase-anon-key" content="">`, `<meta property="og:image" content="img/find.webp">`.
- Old share links keep working: `#job-<uuid>` and `#profile-<uuid>` (UUID case-insensitive). The app writes `<site>#job-<uuid>`.
- The web must not send `X-Written-Ago` or any other custom request header. The local gateway's preflight only allows `authorization, apikey, content-type, prefer, range, x-client-info, accept-profile, content-profile`; M4 adds `x-upsert` for Storage.
- The web cannot read `X-Gigvanta-Refusal`. Call `rpc/contact_check` before starting a chat.
- Ages count the year only: `age = pragueYear − birthYear − 1`, where `pragueYear` is the current year in `Europe/Prague`. Workers are 15 or over. Job minimum ages are 15, 16 or 18 in the form (the server allows 15–21).
- The 11 categories are stored in English exactly as in UI §3 ("Social media management"). The web translates only the label. Districts are "Praha 1" … "Praha 10".
- Pay format: Czech grouping with U+202F (narrow no-break space), no decimals for whole amounts, units `Kč/h` (hourly) and `Kč fixed` (en) / `Kč celkem` (cs).
- Czech and English are complete for every screen. Browsers whose language starts with `cs` or `sk` default to Czech, all others to English. A visible switch sets the language, which is remembered in `localStorage['gv.lang']`. `<html lang>` follows the language.
- English copy reuses the app's wording from UI/SC where it exists. Czech copy is written fresh in plain, polite Czech (vykání; see Open owner items). Never copy names, text or looks from Jobs.cz, Práce.cz, Indeed, Fajn-brigády or PlnoPráce. Don't mention "MicroWork", "build it yourself" or any model or tool names anywhere a user can see.
- Accessibility at least as good as today's site: a skip link, every control labelled, a 2 px focus ring in `accentText`, 44 px touch targets, 4.5:1 text contrast, `prefers-reduced-motion` respected, nothing that scrolls sideways at 360 px, and focus moved to the new screen's `h1` on route change.
- Theme: System (default), Dark or Light, stored in `localStorage['gv.theme']` and applied as `data-theme` on `<html>`. Colour tokens exactly as in UI §1.
- Every `localStorage`/`sessionStorage` access is wrapped in try/catch. The site must work without storage.
- Lists page by 20 ("Show more …").
- Polling, because the server has no realtime: an open thread or the inbox every 20 000 ms, unread counters every 60 000 ms. Polling only runs while `document.visibilityState === 'visible'`, runs once at once on becoming visible, and backs off ×2 per failure up to 300 000 ms.
- Not on the web, by design: offline mode, demo and computer-only accounts, carrying 1.0 data over, auto-update, the per-computer "minimum age to join" setting and a dashboard.

## Review Focus

1. **Two tabs open while the access token expires.** Refresh-token rotation must not sign either tab out. Both tabs keep working, and signing out in one tab signs out the other. Test in Task 6 (`two tabs share one refresh`).
2. **Landing from an email link** (production has Confirm email on). Sign-up uses GoTrue's PKCE flow: `signUp` sends a `code_challenge` and keeps the verifier in this browser (`localStorage['gv.pkce']`, with the email and a 24 h expiry), and the confirm link comes back as `<site>?code=…`. Only a code that this browser's verifier can exchange signs anyone in. A link with `#access_token=…&refresh_token=…` (implicit flow, or one crafted by someone else) is **never** stored: it shows "Email confirmed. Sign in to continue." An error link (`#error=…&error_code=…`) is explained. An exchange never silently replaces an existing session of another account: it asks first. The router cleans the URL and never shows "page not found". This stops a link from signing a teenager into someone else's account. Tests in Task 4 (unit) and Task 7 (`confirm link signs in`, `a token link from elsewhere does not sign in`).
3. **Refusals without a readable reason**: a 403 with body `[]` on a new conversation, the 500 "Database error saving new user" on sign-up, a 429, the network going down, and an expired session. Each one shows a human sentence and never raw JSON or a code. Tests in Task 6 (unit) and Task 16 (`refused new chat asks contact_check for the reason`).
4. **Long Czech text and long user strings at 360 px.** A 200-character title, a 100-character name with no spaces and Czech labels must not cause sideways scrolling or hidden buttons. Test in Task 12 (`no sideways scroll`, run with the Czech locale and long seed strings).
5. **Typed text lost on refusal or sign-out.** A message refused by a rate limit or safety rule, or a cover message whose send fails, stays in its box. A chat draft survives a reload (`sessionStorage['gv.draft.<userId>.<conversationId>']`, keyed by the person so it never reaches another account in the same tab; signing out or deleting the account forgets every draft). Tests in Task 16 (`refused message stays in the composer`) and Task 8 (`failed apply keeps the cover message`).

---

## Decisions every task relies on

### File layout (`website/`)

```
website/
  index.html                 shell: meta tags (incl. the 3 asserted strings), CSP, skip link,
                             header/main/footer landmarks, <noscript> download links, one module script
  css/tokens.css             @font-face, colour tokens dark/light + [data-theme] overrides (UI §1)
  css/base.css               reset, type scale, layout, focus ring, skip link, reduced motion
  css/components.css         buttons, fields, cards, chips, badges, dialogs, toasts, tabs, timeline
  css/screens.css            per-screen layout
  i18n/cs.json, i18n/en.json flat key → string | plural object
  js/main.js                 boot: config → i18n → theme → session → shell → router
  js/config.js               readConfig()
  js/core/dom.js             el(), clear(), mount()
  js/core/i18n.js            t(), plural, detectLang(), setLang(), loadLang()
  js/core/router.js          parseRoute(), legacyRedirect(), startRouter(), navigate(), href()
  js/core/format.js          pay, place, duration, relative time, dates, ages, avatar colours, category labels
  js/core/jobFilter.js       fold(), filterJobs(), sortJobs(), filtersToQuery()/filtersFromQuery(), filterSummary()
  js/core/validate.js        field validators returning {key, params} | null
  js/core/safety.js          hasContactDetails(), safetyNoteKey(), contactWarningKey()
  js/core/refusals.js        errorMessage(err, ctx) → {key, params}
  js/core/notifText.js       notificationText(n, facts) → {title, body, href}
  js/core/poll.js            startPoll()
  js/core/store.js           me, counters, subscribe()
  js/core/theme.js           getTheme()/setTheme()
  js/api/http.js             ApiError, configure(), rest(), rpc(), authRequest(), storage*()
  js/api/auth.js             session + all /auth/v1 calls
  js/api/{jobs,applications,messages,notifications,profiles,reviews,saved,blocks,reports,feed,account,releases}.js
  js/api/{verification,moderation}.js          (M4)
  js/ui/{shell,toast,dialog,field,badges,avatar,jobCard,empty,reportDialog,blockDialog,reviewDialog,timeline}.js
  js/screens/{home,guide,privacy,download,findWork,jobDetail,userProfile,signIn,signUp,forgot}.js (M1; userProfile read-only)
  js/screens/{applications,saved,messages,notifications,profile,settings,feed}.js           (M2; also extends userProfile)
  js/screens/{postJob,myJobs}.js                                                           (M3)
  js/screens/{verification,moderation}.js                                                  (M4)
```

Modules under `js/core/` and the pure helpers in `js/api/releases.js` never touch `document` or `window` at import time, so `node --test` can import them.

### Tests (`tests/web/`)

```
tests/web/package.json, package-lock.json   devDependencies only: @playwright/test, @axe-core/playwright (exact versions)
tests/web/playwright.config.mjs              projects: phone (360×740, hasTouch, locale en-US) runs all;
                                             desktop (1280×800) runs specs tagged @desktop
tests/web/serve.py                           serves website/ on 127.0.0.1:8765, rewrites the two Supabase meta tags
                                             and the CSP origin token to the local stack (from stack.sh env)
tests/web/unit/*.test.mjs                    node --test
tests/web/e2e/fixtures.mjs                   test fixtures + API helpers (below)
tests/web/e2e/*.spec.mjs                     journeys
```

`fixtures.mjs` exports `test` (extends Playwright `test`) with an automatic fixture that fails the test on any `pageerror` event, any `securitypolicyviolation` event (collected via `page.addInitScript`), and any `console.error` **except** Chromium's network lines (`text` starting with `Failed to load resource:`). Many tests trigger 4xx/5xx refusals on purpose (wrong password, sign-up 500, apply 403, 429s, `pay_locked`, `bad_ico`, the moderator "page not found"), and Chromium logs each failed fetch that way. A test that expects no failed request at all asserts it through `page.on('response')` itself.

Test data never collides, because the stack is shared and never reset between runs or spec files:
- The fixture `tag` gives each test a unique token (`t` + 6 random base-36 characters). Every title, name and post a test seeds contains it (for example `Hlídání psa ${tag}`), and searches and assertions use it.
- A test never asserts that "only these" jobs show, or that a list holds exactly N rows, on a global list (`#/jobs`, `#/`, `#/community`). It searches for its tag, or asserts that its seeded rows appear and in which order relative to each other.
- `playwright.config.mjs` sets `fullyParallel: false` and `workers: 1` in CI (spec files run one at a time; locally `workers: 2` is allowed because of the tags).

Clock: an option `clock: true` on `test.use()` makes the fixture call `page.clock.install()` **before** the first `page.goto`. Timers created before the install are not controlled, so a test that fast-forwards must use it. Counters poll every 60 000 ms and threads every 20 000 ms, so a test fast-forwards past the right interval (`'01:01'` for counters, `'00:21'` for a thread).

It also exports these helpers, which call the local stack over HTTP:
`signUpApi({role, age = 20, name}) -> {id, email, password, token}` (age `null` for employers without a birth year), `signInPage(page, user)` (stores the session in `localStorage['gv.session']` and reloads), `newJobApi(employer, fields) -> job` (defaults to the body of `new_job_body()` in `supabase/tests/test_backend.py`), `applyApi(worker, job, msg)`, `setStatusApi(user, appId, status, hours?)`, `serviceRest(method, path, body)` (service key, tests only), `makeModerator(user)` (M4), `storageListApi(bucket, prefix)` (M4, service key), `uniqueEmail()`.

Commands:
- Unit: `node --test tests/web/unit/`
- Browser: `cd tests/web && npx playwright test --project=phone e2e/<file>.spec.mjs -g "<test name>"`
- Server: `python -m pytest -q supabase/tests/<file>.py -k <name>`

The browser tests and pytest need the local stack (`supabase/dev/stack.sh up`; `eval "$(supabase/dev/stack.sh env)"`). The stack may be shared with another job, so don't `reset` it without checking with the orchestrator.

### Router

Routes (`name: pattern`):

| name | hash | guard |
|---|---|---|
| home | `#/` (also empty hash) | — |
| guide | `#/guide` | — |
| download | `#/download` | — |
| privacy | `#/privacy` | — |
| jobs | `#/jobs?…filters` | — |
| job | `#/job/<uuid>` | — |
| profile | `#/profile/<uuid>` | — |
| signIn | `#/sign-in?next=<encoded hash>` | signed out only (signed in → `next` or `#/jobs`) |
| signUp | `#/sign-up` | signed out only |
| forgot | `#/forgot` | — |
| applications | `#/applications?status=` | worker |
| saved | `#/saved` | worker |
| messages | `#/messages`, `#/messages/<uuid>` | signed in |
| notifications | `#/notifications` | signed in |
| me | `#/me` | signed in |
| settings | `#/settings` | signed in |
| community | `#/community`, `#/community/<uuid>` | — (writing needs sign-in) |
| postJob | `#/post-job`, `#/post-job/<uuid>` (edit) | employer |
| myJobs | `#/my-jobs`, `#/my-jobs/<uuid>` (applicants) | employer |
| verification | `#/verification` | employer (M4) |
| moderation | `#/moderation`, `#/moderation/verifications`, `#/moderation/reports` | moderator (M4) |

- Legacy: `#job-<uuid>` → replace with `#/job/<uuid>`. `#profile-<uuid>` → `#/profile/<uuid>`. The old in-page anchors `#top`, `#live`, `#what` and `#faq` → `#/` and scroll to the section with that id. `#install` → `#/download`. Any other unknown hash → the "page not found" screen with a link home.
- Auth links: before routing, a `?code=` query goes to `auth.exchangeCode()` (PKCE, see Review Focus 2), and a hash that contains `access_token=`, `error_description=` or `message=` goes to `auth.consumeAuthFragment()`, which never stores tokens. The URL is then replaced (`history.replaceState`, dropping the query) with `#/` (or `#/settings` for `type=email_change`).
- Guards: signed out on a guarded route → `#/sign-in?next=<original hash>`. Wrong role → an inline "This page is for employers" / "for people looking for work" notice with a link to `#/jobs`. Not a moderator → "page not found".
- On each route change: set `document.title` to `<screen title> · Gigvanta`, move focus to the screen's `h1` (`tabindex="-1"`) unless the user has already moved focus, remember and restore the scroll position on Back, and drop answers that arrive after the route has changed (generation counter).

### i18n key scheme

- Flat dotted keys `<area>.<item>[.<variant>]`, camelCase items. Areas: `app`, `nav`, `home`, `guide`, `privacy`, `download`, `auth`, `jobs`, `job`, `apply`, `app_status`, `applications`, `saved`, `msg`, `safety`, `notif`, `profile`, `review`, `report`, `block`, `feed`, `settings`, `post_job`, `my_jobs`, `applicants`, `verify`, `mod`, `refusal`, `error`, `form`, `category`, `district`, `duration`, `experience`, `time`, `pay`.
- Families keyed by stored values: `category.<slug>` (slugs from UI §3: `tutoring`, `programming`, `graphic-design`, `pet-sitting`, `gardening`, `photography`, `event-assistance`, `retail-assistance`, `social-media`, `freelancing`, `household-assistance`). Also `duration.<hours|day|days|ongoing>`, `experience.<none|some|experienced>`, `app_status.<pending|accepted|in_progress|completed|rejected|withdrawn>`, `refusal.<hint>`, and `notif.<kind>.<variant>.title|body`.
- Placeholders are `{name}`. Plurals are objects with `one`/`few`/`many`/`other` (cs) or `one`/`other` (en), chosen by `Intl.PluralRules`. Every plural object has `other`.
- A missing key returns the key itself and logs a `console.warn`. The parity test is what catches it.
- Long-form guide and FAQ text are arrays of paragraph strings (`guide.hours.body: ["…", "…"]`), rendered as `<p>`s.

### Refusal → text

`errorMessage(err, ctx) -> {key, params}`, where `ctx` is one of `message|conversation|contact|job|post|comment|review|application|save|report|profile|account|auth|verification|moderation|generic`. The rules are checked in this order:

1. `err.status === 0` → `error.network` ("Can't reach Gigvanta. Check your internet connection.")
2. `err.status === 401` → `error.session` ("Your session has ended. Sign in again.")
3. `err.status === 429`: if `ctx === 'contact'` → `refusal.contact_rate_limit`, otherwise → `refusal.rate_limit` ("You're sending a lot in a short time. Wait a little and try again.").
4. `err.hint` in `minor_contact, minor_reply_needed, restricted, job_hidden, job_hidden_locked, repost, blocked` (plus M4: `not_moderator, own_case, not_pending, reason_needed, name_mismatch, documents_missing, documents_remain, bad_ico, under_18, not_employer`) → `refusal.<hint>`. `id_fixed` → `error.generic` ("Couldn't save. Please try again.").
5. Message patterns: `/minimum age of (\d+)/` → `refusal.under_min_age {age}`. `/pay can't go down/` → `refusal.pay_locked`. `/no longer accepting applications/` → `apply.closed`. `/already in use/` → `error.generic`. Auth ctx: `/Invalid login/` → `auth.err.badLogin`, `/already (been )?registered|email_exists/` → `auth.err.exists`, `/Email not confirmed/` → `auth.err.notConfirmed`, `/Password should be/` → `auth.err.shortPassword`, `/reauthentication_needed/` → `auth.err.reauth`.
6. `err.status === 409` with `ctx` in `application|review|report` → `apply.already`, `review.already` or `report.already` (already applied, reviewed or reported). The `application` context maps to the `apply` area; there is no `application` area.
7. `err.status >= 500` with `ctx === 'auth'` → `auth.err.createFailed`.
8. Otherwise → `error.<ctx>` (the per-table fallbacks in SC §5, ending in `error.generic`).

English wording for every `refusal.*` key is in SC §5 and UI §7. M4 hints use the wording in Task 27.

### Notifications text

`notificationText(n, facts) -> {title, body, href}`. Here `n` is the server row, and `facts` is `{actorName?: string, jobTitle?: string}`. Actor names come from `profiles?id=in.(…)&select=id,display_name`; a missing actor gives `"Former member"` / `"Bývalý člen"`. Job titles come from `jobs?id=in.(…)&select=id,title`. When the job is gone or hidden, the title is parsed from the first `"…"` in the English body. The variant comes from the English server title (for example `Application accepted` → `accepted`; see SC §6 and UI §5.15). The pay, age, rating and report outcome are parsed from the English body with patterns written from the exact strings in the latest migration that inserts each kind (`grep -n "insert into public.notifications" supabase/migrations/*.sql`; the later file wins). **If anything can't be parsed, return the server's own title and body unchanged** (English, but correct). Targets: application kinds, `job`, `job_closed` and `job_hidden` → `#/job/<link_id>` (or `#/my-jobs/<link_id>` for the employer). `job_removed` → `#/applications`. `message` → `#/messages/<link_id>`. `comment` → `#/community/<link_id>`. `review` → `#/me`. `verification` (M4, Task 27: variants `approved`, `notApproved`, `expired`) → `#/verification`. `account_restricted` and `report_reviewed` → no link.

### Journeys (Playwright)

| file | test name | milestone |
|---|---|---|
| `e2e/language.spec.mjs` | `czech browser gets czech and the switch is remembered` | M1 |
| `e2e/links.spec.mjs` | `old share links open the job and profile pages` | M1 |
| `e2e/public.spec.mjs` | `front page, guide and find work work signed out` | M1 |
| `e2e/download.spec.mjs` | `download buttons show the real version of each file` / `before 1.1.0 they fall back to the releases page` | M1 |
| `e2e/auth.spec.mjs` | `worker signs up, signs out and signs in` / `confirm link signs in` / `a token link from elsewhere does not sign in` / `under-15 can't sign up` / `sign-up closed hides create account` | M1 |
| `e2e/privacy.spec.mjs` | `privacy page in both languages is linked from sign-up and the footer` | M1 |
| `e2e/security.spec.mjs` | `user text is never markup` / `no sideways scroll` / `no serious accessibility problems` | M1 (extended in M2–M4) |
| `e2e/worker.spec.mjs` | `applications timeline, saved jobs, withdraw and review` | M2 |
| `e2e/messages.spec.mjs` | `adult can't start a chat with a minor who didn't apply` / `refused message stays in the composer` | M2 |
| `e2e/settings.spec.mjs` | `export, hidden categories, block and delete account` | M2 |
| `e2e/community.spec.mjs` | `post, comment, like and report` | M2 |
| `e2e/employer.spec.mjs` | `post a draft, publish, edit and close a job` | M3 |
| `e2e/journey-apply.spec.mjs` | **`sign up → apply → chat → employer accepts`** (spec journey 1) | M3 |
| `e2e/journey-verify.spec.mjs` | **`verification request → moderator approves → badge shows`** (spec journey 2) | M4 |
| `e2e/moderation.spec.mjs` | `moderator restores a job hidden by reports` / `moderator can't decide own case` | M4 |

Spec journey 3 (the Czech/English switch) is `language.spec.mjs`.

---

## Milestone M1: web foundation, Find work, Job detail, accounts and the new front page

Ships on its own: the public site becomes the browser version for finding and applying.

**Gate before merging M1 to main** (one rule, no exceptions):
- The owner has added the Pages URL to Site URL and the redirect URLs (owner item 1).
- The owner has decided the origin question (owner item 12): either the site is on its own domain, or the owner has confirmed that no other Pages project is published on the `ng01gamer` account and accepts the shared-origin risk until it moves.
- M1 **may** merge before custom SMTP is set up, with `SIGNUP_OPEN = false` in `js/config.js`. The default in the code is `false`. Sign-in for existing accounts works either way. When the owner says SMTP works (owner item 1), the builder flips it to `true` in a one-line commit "Website: open sign-up", with the owner's go-ahead quoted in the task report. With `SIGNUP_OPEN = false`, every "Create account" entry point is hidden (shell, sign-in screen, Apply-while-signed-out, front page), and `#/sign-up` shows "Creating accounts on the website opens soon. You can sign in if you already have an account." with a link to sign in (Task 7 test `sign-up closed hides create account`). Tests run with the flag forced on by `serve.py` (`--signup-open`), except that one test.

**Entry points per milestone** (nothing links to a screen that isn't built yet):
- M1: Home, Find work, Job detail, Guide, Privacy, Download, Sign in, Create account (behind `SIGNUP_OPEN`), Apply, Save, the read-only `#/profile/<id>`. Employers who sign in land on `#/jobs`, and the front page's employer section says "To post a job, use the Gigvanta app for now" with a link to `#/download`. There is no "Post a job" button and no `#/post-job` link anywhere.
- M2 adds the signed-in nav for workers (applications, saved, messages, notifications, Me, settings, community). The employer bar shows Messages, Community and Me only.
- M3 adds "Post a job" (hero, employer section, employer bar) and My jobs. Task 20 removes the M1 "use the app" line.
- M4 adds Verification (employers) and Moderation (moderators).

### Task 1: Test harness, local server and CI

**Files:**
- Create: `tests/web/package.json`, `tests/web/package-lock.json`, `tests/web/playwright.config.mjs`, `tests/web/serve.py`, `tests/web/e2e/fixtures.mjs`, `tests/web/e2e/smoke.spec.mjs`, `tests/web/unit/index-html.test.mjs`, `tests/web/unit/workflows.test.mjs`, `.github/workflows/web.yml`
- Modify: `.github/workflows/pages.yml` (trigger and checkout ref), `.gitignore` (`tests/web/node_modules/`, `tests/web/test-results/`, `tests/web/playwright-report/`)

**Interfaces:**
- Produces: `serve.py --port 8765 [--root website] [--signup-open]` (reads `SUPABASE_URL` and `SUPABASE_ANON_KEY` from the environment, otherwise from `supabase/dev/stack.sh env`). In the served `index.html` it fills the two Supabase meta tags (with the same `html.escape` as pages.yml) and replaces the literal CSP token `https://*.supabase.co` with the local origin. With `--signup-open` it adds `<meta name="gigvanta:signup-open" content="1">`, which `readConfig()` honours only on `127.0.0.1` (Task 7). Everything else is served unchanged. `fixtures.mjs` exports `test`, `expect`, the `tag` and `clock` fixtures and the helpers listed under "Tests" above.
- Produces: in `fixtures.mjs`, a helper `axeCheck(page)` for the accessibility test. `@axe-core/playwright` injects axe through `page.evaluate`, which CSP `script-src` does not block, but axe's own DOM writes can trip `require-trusted-types-for 'script'` and would be reported as our violations. The accessibility test therefore runs in its own context with `bypassCSP: true`; every other test keeps the real CSP, and `security.spec.mjs` also has a test `csp is enforced` that checks, with the real CSP, that `eval('1')` in the page throws.
- Produces: `.github/workflows/web.yml`, named `Website tests`. It runs on push to main/master and on pull requests, for paths `website/**`, `tests/web/**`, `supabase/**` and `.github/workflows/web.yml`, on ubuntu-24.04. Steps: checkout, `supabase/dev/stack.sh up`, setup-node 22, `npm ci` + `npx playwright install --with-deps chromium` in `tests/web`, `node --test tests/web/unit/`, `npx playwright test` with the stack env, upload `tests/web/playwright-report` on failure, then `stack.sh down` (always).
- Produces: pages.yml deploys only after tests pass. Replace the `push` trigger with `workflow_run: workflows: ['Website tests', 'Build & release'], types: [completed]`. The job condition becomes `conclusion == 'success' && event == 'push' && head_repository.full_name == github.repository && ((name == 'Website tests' && head_branch in main/master) || (name == 'Build & release' && startsWith(head_branch, 'v')))` (all on `github.event.workflow_run`), with `workflow_dispatch` still allowed. Both web.yml and release.yml also run on `pull_request`, and a `workflow_run` job runs in the base repository with `pages: write` and `id-token: write`; without the `event` and `head_repository` checks, a pull request from a fork whose branch is named `main` (or `v1`) would publish the fork's `website/`. Checkout uses `ref: ${{ github.event.workflow_run.name == 'Website tests' && github.event.workflow_run.head_sha || '' }}`. Keep every assertion and replacement as it is.

- [ ] **Step 1: Write the failing tests.** `unit/index-html.test.mjs`, test `index.html keeps the strings the publish workflow rewrites`: it reads `website/index.html` and asserts that it contains each of the three asserted strings exactly once. `unit/workflows.test.mjs`, test `pages deploys only pushes from this repository`: read `.github/workflows/pages.yml` as text, take the `deploy` job's `if:` block and assert that it contains `github.event.workflow_run.event == 'push'` and `github.event.workflow_run.head_repository.full_name == github.repository` (no YAML library is needed: match the folded `if: >-` block with a regex). `e2e/smoke.spec.mjs`, test `site loads without errors @desktop`: `page.goto('/')`, then expects `page` to have a title matching `/Gigvanta/`. The automatic fixture fails the test on page errors, CSP violations and app console errors. Test `refused requests don't fail the fixture`: route `**/rest/v1/public_jobs*` to fulfil 403 and load `/`; the test passes (the fixture ignores `Failed to load resource:`), while a page that runs `console.error('x')` from an init script fails it (use `test.fail()`).
- [ ] **Step 2: Run them.** `node --test tests/web/unit/` should PASS (the strings exist today). `npx playwright test e2e/smoke.spec.mjs` should FAIL until `serve.py` and the config exist.
- [ ] **Step 3: Implement** `serve.py` (stdlib `http.server`, ThreadingHTTPServer), `playwright.config.mjs` (`webServer: {command: 'python3 serve.py --port 8765', url: 'http://127.0.0.1:8765/'}`, `baseURL` the same, `retries: 1` in CI only, `trace: 'retain-on-failure'`), `fixtures.mjs`, `web.yml` and the pages.yml change. Pin `@playwright/test` and `@axe-core/playwright` to exact versions and commit the lockfile.
- [ ] **Step 4: Run** `node --test tests/web/unit/` and `cd tests/web && npx playwright test e2e/smoke.spec.mjs`. Expected: PASS. Run `python3 -c "import yaml,sys;[yaml.safe_load(open(f)) for f in sys.argv[1:]]" .github/workflows/web.yml .github/workflows/pages.yml`. Expected: no error.
- [ ] **Step 5: Commit** "Website tests: Playwright harness, local server and CI".

### Task 2: Page shell, CSS split, CSP and theme

**Files:**
- Modify: `website/index.html` (becomes the shell; the current inline style and script move out)
- Create: `website/css/{tokens,base,components,screens}.css`, `website/js/main.js`, `website/js/config.js`, `website/js/core/dom.js`, `website/js/core/theme.js`, `website/js/ui/shell.js`, `website/js/ui/toast.js`, `website/js/ui/dialog.js`, `website/js/ui/field.js`, `website/js/ui/avatar.js`, `website/js/ui/empty.js`
- Modify: `.github/workflows/pages.yml` (CSP origin), `tests/web/serve.py` (same rewrite)
- Test: `tests/web/unit/dom.test.mjs`, `tests/web/unit/index-html.test.mjs`, `tests/web/e2e/shell.spec.mjs`

**Interfaces:**
- Produces `dom.js`:
  - `el(tag: string, props?: {class?, text?, attrs?: Record<string,string>, on?: Record<string,Function>, hidden?}, ...children: (Node|string|null)[]) -> HTMLElement`. String children become text nodes. `attrs` refuses `on*` names and `style`.
  - `clear(node)`.
  - `mount(root, node)`.
  - `el` runs in Node through a tiny fake `document` that the unit test passes in: export `setDocument(doc)` for tests.
- Produces `config.js`: `readConfig() -> {supabaseUrl: string|null, anonKey: string|null, repo: string|null, siteUrl: string}`. A meta tag that is empty gives `null`. `repo` comes from the `gigvanta:repo` meta tag or else from `<owner>.github.io/<repo>/`. Also exports `SIGNUP_OPEN = false` (see the M1 gate) and `signupOpen() -> boolean`, which is `SIGNUP_OPEN`, or `true` when `location.hostname === '127.0.0.1'` and the `gigvanta:signup-open` meta tag is `1`.
- Produces in `main.js`: a framing check that runs first. If `window.top !== window.self`, it renders nothing but a link "Open Gigvanta in its own tab" (`target="_blank"`, `rel="noopener noreferrer"`, `href` = the page URL) and stops before loading the session or any screen. This guards Delete account, Settings and the moderator buttons against clickjacking, because `frame-ancestors` can't be set from a meta CSP and GitHub Pages sends no `X-Frame-Options`.
- Produces `theme.js`: `getTheme() -> 'system'|'dark'|'light'`, `setTheme(t)`. It sets `document.documentElement.dataset.theme` (removed for system) and stores `gv.theme`.
- Produces `toast.js`: `toast(text: string, kind: 'info'|'success'|'danger' = 'info')` in a polite `aria-live` region; toasts stay 4 s and stack.
- Produces `dialog.js`: `openDialog({title, body: Node|string, confirmLabel, cancelLabel?, danger?: boolean, onConfirm: () => Promise<string|null>}) -> Promise<boolean>`. It uses `<dialog>.showModal()`. If `onConfirm` resolves to an error string, that string is shown above the buttons and the dialog stays open. The confirm button reads "Please wait…" while busy.
- Produces `field.js`: `field({id, label, type='text', hint?, placeholder?, maxLength?, counter?: boolean, required?}) -> {root, input, setError(text|null)}` (the error is linked with `aria-describedby`), and `focusFirstError(fields)`.
- Produces `avatar.js`: `avatar(name, color, size=40) -> Node`. It maps old colours with `format.brandColor()` from Task 5; until then, inline the table from `qml/components/Avatar.qml:45-50`.
- Produces `shell.js`: `renderShell({signedIn: false})` gives the header (logo tile and "Gigvanta" link to `#/`, desktop nav, language button, theme menu, "Sign in" link), a `<main id="main" tabindex="-1">`, a footer (with links to the guide, `#/privacy` and the download page), and a phone bottom bar (signed out: Home, Find work, Guide, Sign in). It also exports `setMain(node)`.

- [ ] **Step 1: Write the failing tests.**
  - `dom.test.mjs`, test `el inserts text, never markup`: `el('p', {}, '<b>x</b>').textContent === '<b>x</b>'` and no child element. Test `attrs refuses handlers and style`: `el('a', {attrs: {onclick: 'x'}})` throws, and `el('a', {attrs: {style: 'x'}})` throws.
  - `index-html.test.mjs`, test `csp is strict`: the CSP meta tag content equals `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self' https://api.github.com https://*.supabase.co; object-src 'none'; base-uri 'self'; form-action 'self'; require-trusted-types-for 'script'`. Test `no inline script or style`: no `<script>` without `src`, no `<style>` and no `style=` attribute.
  - `shell.spec.mjs`, test `skip link is the first tab stop and theme choice is remembered`: Tab once, and the focused element has the text matching `/Skip to content|Přeskočit na obsah/`. Choose "Light" in the theme menu and `html[data-theme="light"]` is set. After a reload it is still set.
  - `shell.spec.mjs`, test `framed page shows only a link to open it`: serve a test page from `serve.py` at `/__frame.html` (test-only route, not in `website/`) that frames `/`. Inside the frame there is exactly one link, "Open Gigvanta in its own tab", and no `header`, `main` or button.
- [ ] **Step 2: Run** `node --test tests/web/unit/` and `npx playwright test e2e/shell.spec.mjs`. Expected: FAIL.
- [ ] **Step 3: Implement.** Move the tokens from today's inline style into `tokens.css`, with `:root` dark, `@media (prefers-color-scheme: light) { :root:not([data-theme="dark"]) {…} }` and `:root[data-theme="light"] {…}`. Add the CSP meta tag as the first element after the charset. In pages.yml, add a replacement that asserts `https://*.supabase.co` appears exactly once in the CSP line and swaps it for the origin of `SB_URL` (`scheme://host`). Keep the `<noscript>` block with plain download links to `releases/latest`.
- [ ] **Step 4: Run** the same commands. Expected: PASS, and the smoke test still passes.
- [ ] **Step 5: Commit** "Website: page shell, strict CSP and theme switch".

### Task 3: Czech and English

**Files:**
- Create: `website/js/core/i18n.js`, `website/i18n/cs.json`, `website/i18n/en.json`
- Modify: `website/js/main.js`, `website/js/ui/shell.js` (language button)
- Test: `tests/web/unit/i18n.test.mjs`, `tests/web/e2e/language.spec.mjs`

**Interfaces:**
- Produces:
  - `detectLang(stored: string|null, navigatorLanguages: string[]) -> 'cs'|'en'`: `stored` wins when valid. Otherwise any entry starting with `cs` or `sk` gives `'cs'`, and anything else gives `'en'`.
  - `loadLang(lang) -> Promise<void>`: fetches `i18n/<lang>.json`.
  - `t(key, params?) -> string`, where `params.count` chooses the plural form.
  - `getLang()`.
  - `setLang(lang)`: stores `gv.lang`, sets `<html lang>`, loads the strings and re-renders through `onLangChange(cb)`.
  - `format(lang)` helpers read `getLang()`.

- [ ] **Step 1: Write the failing tests.**
  - `i18n.test.mjs`:
    - `detect prefers stored then czech browsers`: `detectLang(null, ['cs-CZ','en'])==='cs'`, `detectLang(null, ['sk'])==='cs'`, `detectLang(null, ['de','en-GB'])==='en'`, `detectLang('en', ['cs'])==='en'`.
    - `czech plurals`: with `{"x": {"one":"{count} den","few":"{count} dny","many":"{count} dne","other":"{count} dní"}}`, the counts 1, 3, 1.5 and 5 give `1 den`, `3 dny`, `1,5 dne`/`1.5 dne` (accept the `Intl` output) and `5 dní`.
    - `both languages have the same keys and placeholders`: load both JSON files, flatten them, and assert equal key sets, equal `{…}` placeholder sets per key, no empty strings, and every plural object has `other`.
    - `every literal key used in js exists`: scan `website/js/**/*.js` for `t\(\s*'([^']+)'` and assert that every match is in `en.json`.
  - `language.spec.mjs`, test `czech browser gets czech and the switch is remembered`: in a context with `locale: 'cs-CZ'`, go to `/`. Expect `html[lang="cs"]` and the nav link `t(cs,'nav.findWork')` ("Najít práci"). Click the language button (accessible name `t(cs,'app.langSwitch')`). Expect `html[lang="en"]` and the link "Find work". Reload: still English. A new context with `locale: 'en-US'` and empty storage gets English.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.** The first keys cover the shell (nav, skip link, theme, footer, language). Later tasks add keys to both files in the same commit as the screen.
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: Czech and English with a remembered switch".

### Task 4: Router with old links, guards and email-link fragments

**Files:**
- Create: `website/js/core/router.js`
- Modify: `website/js/main.js`
- Test: `tests/web/unit/router.test.mjs`

**Interfaces:**
- Produces:
  - `parseRoute(hash: string) -> {name: string, params: {id?: string}, query: URLSearchParams}`. Unknown hashes give `name: 'notFound'`.
  - `legacyRedirect(hash) -> {hash: string, scrollTo?: string} | null`.
  - `isAuthFragment(hash) -> boolean`.
  - `authCodeFromSearch(search: string) -> string|null`: the `code` query parameter of `location.search`, if any.
  - `href(name, params?, query?) -> string`.
  - `navigate(hash, {replace=false})`.
  - `startRouter(routes: Record<name, {load: () => Promise<{render(ctx)}>, guard?: 'signedIn'|'signedOut'|'worker'|'employer'|'moderator', title: string}>, ctx)`, where screens are loaded with `import()`.
  - Each screen module exports `render({params, query, signal}) -> Promise<Node>`. `signal` is an `AbortSignal` that aborts when the route changes.

- [ ] **Step 1: Write the failing tests** in `router.test.mjs`:
  - `old share links redirect`: `legacyRedirect('#job-3F2504E0-4F89-11D3-9A0C-0305E82C3301')` → `{hash: '#/job/3f2504e0-4f89-11d3-9a0c-0305e82c3301'}`. `#profile-<uuid>` behaves the same way. `#faq` → `{hash:'#/', scrollTo:'faq'}`. `#install` → `{hash:'#/download'}`. `#/jobs` → `null`.
  - `routes parse`: `parseRoute('#/job/<uuid>')` → `{name:'job', params:{id}}`. `parseRoute('#/jobs?q=pes&loc=7').query.get('loc')==='7'`. `parseRoute('')` → `home`. `parseRoute('#/nope')` → `notFound`. `parseRoute('#/job/not-a-uuid')` → `notFound`.
  - `auth fragments are recognised`: `isAuthFragment('#access_token=a&refresh_token=b&type=signup')`, `isAuthFragment('#error=access_denied&error_code=otp_expired&error_description=x')`, `isAuthFragment('#message=Confirmation+link+accepted')` are all true, and `isAuthFragment('#/jobs')` is false. `authCodeFromSearch('?code=abc')==='abc'` and `authCodeFromSearch('')===null`.
  - `href builds hashes`: `href('jobs', {}, {q:'pes'})==='#/jobs?q=pes'`.
- [ ] **Step 2: Run** `node --test tests/web/unit/router.test.mjs`. Expected: FAIL.
- [ ] **Step 3: Implement** with the behaviour in "Router" above. `main.js` registers stub screens (home and notFound) for now.
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: hash router that keeps old share links".

### Task 5: Formatting, filters and validation

**Files:**
- Create: `website/js/core/format.js`, `website/js/core/jobFilter.js`, `website/js/core/validate.js`
- Test: `tests/web/unit/format.test.mjs`, `tests/web/unit/jobFilter.test.mjs`, `tests/web/unit/validate.test.mjs`

**Interfaces:**
- Produces `format.js` (each takes `lang` from `getLang()` unless it is passed in):
  - `payParts(amount: number, type: 'hourly'|'fixed', lang) -> {number: string, unit: string}`
  - `payText(amount, type, lang) -> string`: number, then U+00A0, then the unit
  - `placeText(job, {long=false}) -> string`
  - `durationText(job) -> string`
  - `relativeTime(iso, now = new Date(), lang) -> string`
  - `memberSince(iso, lang) -> string`
  - `pragueYear(now = new Date()) -> number`
  - `ageFromBirthYear(y, now) -> number`
  - `brandColor(hex) -> string`: the table in `qml/components/Avatar.qml:45-50`, keys compared in lower case
  - `categorySlug(stored) -> string` and `categoryLabel(stored) -> string`, where an unknown value is shown as it is
  - `CATEGORIES` (the 11 stored values in order) and `DISTRICTS` ("Praha 1" … "Praha 10")
- Produces `jobFilter.js`:
  - `fold(s) -> string`: NFKD, removes `\p{M}`, lowercase
  - `filterJobs(jobs, f, ctx) -> Job[]`, with `f = {q, category, location, remote, duration, oneOff, experience, payType, minPay, maxAge}` and `ctx = {hiddenCategories: Set<string>, reportedJobIds: Set<string>}`
  - `sortJobs(jobs, 'newest'|'pay_desc'|'pay_asc') -> Job[]`
  - `filtersFromQuery(q: URLSearchParams) -> f` and `filtersToQuery(f) -> URLSearchParams`, with keys `q, cat (slug), loc (1–10), remote=1, dur, oneoff=1, exp, pay=hourly|fixed, min, age`
  - `filterSummary(f) -> string`
  - `similarJobs(job, all, n=4) -> Job[]`: same category first, then same district, never the job itself, newest first
- Produces `validate.js`, where each function returns `{key, params}` or `null`:
  - `fullName(s)`: 2–80
  - `email(s)`: `^[^\s@]+@[^\s@]+\.[^\s@]+$`
  - `newPassword(s)`: at least 8
  - `signInPassword(s)`: at least 4
  - `birthYear(s, role, now)`
  - `jobFields(f) -> Record<field, {key, params}>`, with the limits in UI §4
  - `coverMessage(s)`: up to 2000
  - `messageBody(s)`: 1–4000
  - `postBody(s)`: 1–1000
  - `commentBody(s)`: 1–500
  - `reviewComment(s)`: up to 1000
  - `hours(s)`: more than 0, up to 1000, at most 2 decimals
  - `ico(s)`: M4 uses it, but it lives here
  - `website(s)`: empty, or `^https?://\S+$` up to 200 characters (M4)
  - `phone(s)`: `^[+0-9 ()-]{0,20}$`
  - `skillsList(s)`: at most 15 items, each up to 40 characters

- [ ] **Step 1: Write the failing tests** (exact values):
  - `pay`: `payParts(1500,'hourly','en')` → `{number:'1 500', unit:'Kč/h'}`. `payParts(350.5,'fixed','en').number==='350,5'`. `payParts(12000,'fixed','cs').unit==='Kč celkem'`. `payParts(800,'fixed','en').unit==='Kč fixed'`.
  - `place`: `{location:'Praha 2', remote:true}` → `'Praha 2 · Remote possible'`. `{location:'Praha 2', remote:false}` → `'Praha 2'`. `{location:null, remote:true}` → `'Remote'`. `{location:null, remote:false}` → `'In person'`. Long form with remote → `'Praha 2 · Can be done remotely'`.
  - `relative time (en)`, with `now = 2026-12-07T15:00:00+01:00`:
    - 30 s ago → `just now`
    - 5 min ago → `5 min ago`
    - 3 h ago (same day) → `3 h ago`
    - `2026-12-06T23:00+01:00` → `yesterday`
    - 3 days ago → `3 d ago`
    - 20 days ago → contains `2026` and a time `HH:mm`
  - `relative time (cs)`: `před 5 min`, `včera`, `před 3 dny`.
  - `age`: `ageFromBirthYear(2010, new Date('2026-12-07'))===15`, and on `2027-01-01T00:30+01:00` (still `2026-12-31` UTC) `pragueYear` is `2027`.
  - `brand colours`: `brandColor('#4F7CAC')==='#5F7480'`, and `brandColor('#123456')==='#123456'`.
  - `fold and search`: `filterJobs([{title:'Hlídání psa', …}], {q:'hlidani PSA'}, ctx)` keeps the job, and the query `kocka` drops it. The search covers `title`, `description`, `skills` and `employer_name`, and every whitespace-separated term must match.
  - `filters`: `oneOff` keeps `duration_kind` `hours` and `day` only. `payType:'hourly', minPay:200` drops fixed jobs and hourly jobs below 200. `maxAge:15` drops jobs with `min_age` 16. Hidden categories and reported jobs are dropped. District plus remote is an AND.
  - `sort`: for `[fixed 5000 new, hourly 150 old, hourly 300 mid, payment null]`, `pay_desc` gives `[hourly 300, hourly 150, fixed 5000, null]`, and `pay_asc` gives `[hourly 150, hourly 300, fixed 5000, null]`. Ties go newest first.
  - `query round-trip`: `filtersToQuery(filtersFromQuery(new URLSearchParams('q=pes&cat=pet-sitting&loc=7&remote=1&pay=hourly&min=200')))` gives the same pairs.
  - `summary`: `filterSummary({remote:true, payType:'hourly', minPay:200})==='Remote only · Hourly rate from 200 Kč/h'`, and `filterSummary({})==='No filters'`.
  - `validate`:
    - `birthYear('2012','worker', new Date('2026-12-07'))` → `{key:'auth.err.tooYoung'}` (age 13)
    - `birthYear('2011','worker', …)` → `{key:'auth.err.tooYoung'}` (age 14)
    - `birthYear('2010','worker', …)` → `null` (age 15)
    - `birthYear('', 'employer')` → `null`
    - `hours('3.555')` → an error, and `hours('3.5')` → `null`
    - `ico('25596641')` → `null`, `ico('25596642')` → an error, and `ico('00000019')` → `null`
  - The IČO check: weights 8,7,6,5,4,3,2 on digits 1–7, then `r = sum % 11` and `c = r===0 ? 1 : r===1 ? 0 : 11 − r`. `c` must equal digit 8.
- [ ] **Step 2: Run** `node --test tests/web/unit/`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** For dates use `Intl.DateTimeFormat(lang === 'cs' ? 'cs-CZ' : 'en-GB', {day:'numeric', month:'short', year:'numeric', hour:'2-digit', minute:'2-digit'})`. Calendar-day comparisons use the browser's local time, as the app does. `pragueYear` uses `timeZone: 'Europe/Prague'`.
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: formatting, job filters and form checks".

### Task 6: Supabase client, session and refusal text

**Files:**
- Create: `website/js/api/http.js`, `website/js/api/auth.js`, `website/js/core/refusals.js`, `website/js/core/store.js`, `website/js/core/poll.js`
- Test: `tests/web/unit/http.test.mjs`, `tests/web/unit/refusals.test.mjs`, `tests/web/unit/poll.test.mjs`, `tests/web/e2e/session.spec.mjs`

**Interfaces:**
- Produces `http.js`:
  - `class ApiError extends Error {status: number, code?: string, hint?: string, details?: string, body: any}`
  - `configure({url, anonKey, getToken: () => Promise<string|null>})`
  - `rest(method, path, {query?, body?, prefer?, count?: boolean, auth=true, signal?}) -> Promise<{data: any, count?: number}>`. It sends `apikey`, plus `Authorization: Bearer <token>` when signed in, otherwise the anon key. On 401 it refreshes once and retries once. `count` adds `Prefer: count=exact` and parses `Content-Range`. A network failure throws `ApiError{status: 0}`.
  - `rpc(name, args, opts) -> Promise<any>`
  - `authRequest(method, path, body, {token?}) -> Promise<any>`
  - M4 adds `storageUpload`, `storageSign`, `storageFetch` and `storageRemove` (Task 27).
- Produces `auth.js`:
  - `Session = {accessToken, refreshToken, expiresAt: number, user: {id, email}}`, stored in `localStorage['gv.session']`
  - `getSession()`
  - `onSessionChange(cb) -> () => void`, which also fires on `storage` events from other tabs
  - `accessToken() -> Promise<string|null>`: refreshes when less than 60 s are left, inside `navigator.locks.request('gv-auth-refresh', …)`. It re-reads storage inside the lock and skips the refresh if another tab already did it. If the refresh fails with a 4xx, the session is cleared.
  - `signUp({email, password, fullName, role, birthYear?}) -> Promise<{needsConfirmation: boolean}>`: sends `data: {full_name, role, birth_year}` (an int, only when given), the query `redirect_to=<siteUrl>`, and PKCE fields `code_challenge` (S256 of a random 43–128-character verifier, through `crypto.subtle`) and `code_challenge_method: 's256'`. It stores `{verifier, email, until: now + 24 h}` in `localStorage['gv.pkce']`. A response with a session signs in at once (the local stack auto-confirms); a user with no session gives `needsConfirmation: true`.
  - `exchangeCode(code) -> Promise<{kind: 'signedIn'|'confirmedSignIn'|'askReplace', session?}>`: only when `gv.pkce` exists and hasn't expired, `POST /auth/v1/token?grant_type=pkce {auth_code, code_verifier}`, then clears `gv.pkce`. With no verifier, or when the exchange fails, it gives `confirmedSignIn` ("Email confirmed. Sign in to continue.") and stores nothing. If a session for **another** user already exists, it gives `askReplace` and the router asks "You're signed in as <email>. Sign in as <new email> instead?" before storing.
  - `signIn(email, password) -> Promise<Session>`
  - `signOut()`: `POST /auth/v1/logout?scope=local`, then clear
  - `sendRecoveryCode(email)`
  - `verifyRecoveryCode(email, code) -> Session`
  - `setPassword(pw)`
  - `changePassword(current, next)`: signs in again with `current` first, as in SC §2
  - `changeEmail(newEmail, password) -> {pending: boolean}`
  - `consumeAuthFragment(hash) -> {kind: 'confirmedSignIn'|'emailChange'|'error'|'message', text?}`: it **never stores tokens from the URL**. A fragment with `access_token` gives `confirmedSignIn`, or `emailChange` for `type=email_change`; for `emailChange` while signed in, it re-reads `/auth/v1/user` with the existing session to pick up the new email. Error and message fragments are explained.
  - Check during Task 6: the local GoTrue (`v2.164.0`) supports `grant_type=pkce`. If production's GoTrue doesn't (`GET /auth/v1/settings` or a test sign-up there by the owner), report it; the fallback is the same rule without PKCE (confirm links only say "Email confirmed. Sign in to continue.").
- Produces `refusals.js`: `errorMessage(err, ctx) -> {key, params}`, as in "Refusal → text".
- Produces `store.js`:
  - `loadMe() -> Promise<Me|null>`, where `Me = {id, email, role, fullName, birthYear, age, displayName, privateProfile, hiddenCategories: string[], isModerator: false}`, read from `profiles` and `private_details` (M4 sets `isModerator`)
  - `getMe()`
  - `subscribe(key: 'me'|'counts', cb)`
  - `setCounts({notifications, messages})`
- Produces `poll.js`: `startPoll(fn: () => Promise<void>, intervalMs, {immediate=true}) -> stop()`, with the visibility and back-off rules in Global Constraints.

- [ ] **Step 1: Write the failing tests.**
  - `refusals.test.mjs`, with one assertion per rule in "Refusal → text":
    - `{status:0}` → `error.network`
    - `{status:429}` in ctx `contact` → `refusal.contact_rate_limit`, and in ctx `message` → `refusal.rate_limit`
    - `{status:403, hint:'minor_contact'}` → `refusal.minor_contact`
    - `{status:403, hint:'id_fixed'}` → `error.generic`
    - `{status:403, message:'this worker is under the job\'s minimum age of 18'}` → `{key:'refusal.under_min_age', params:{age:18}}`
    - `{status:500}` in ctx `auth` → `auth.err.createFailed`
    - `{status:409}` in ctx `application` → `apply.already`
    - `{status:403, body:[]}` in ctx `conversation` → `error.conversation`
    - Also: every `refusal.*` and `error.*` key this module can return exists in `en.json` and `cs.json`.
  - `http.test.mjs` (stub `globalThis.fetch`):
    - `count comes from content-range`: `Content-Range: 0-19/57` → `count === 57`.
    - `postgrest error becomes ApiError`: status 403 with body `{code:'42501', hint:'blocked', message:'x'}` → `ApiError{status:403, hint:'blocked'}`.
    - `401 refreshes once then retries`: the second call carries the new token.
    - `no custom headers`: every request's header names are a subset of `apikey, authorization, content-type, prefer, range`.
  - `poll.test.mjs` (fake timers through `node:test` `mock.timers`): it runs at once and then every interval; a failure doubles the delay up to 300 000; it pauses while hidden (with a stubbed `document.visibilityState`).
  - `session.spec.mjs`, test `two tabs share one refresh`: `signInPage`. In storage, set `expiresAt` 30 s from now and open a second page in the same context. Both pages call an authed request (go to `#/me` once Task 17 exists; until then, use a test hook `window.__gv.whoami()` exported only when `location.hostname === '127.0.0.1'`). Expect both to succeed, exactly one `POST /auth/v1/token?grant_type=refresh_token` seen through `page.on('request')` across both pages, and `localStorage['gv.session']` equal in both. Then call `window.__gv.signOut()` in page 1, and within 2 s `window.__gv.whoami()` in page 2 resolves to `null` (its `onSessionChange` fired from the `storage` event). The visible part (page 2's header switching from the account menu to "Sign in") needs the signed-in header, so it is asserted in Task 7 (`sign-out in one tab signs out the other`).
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.** `main.js` calls `configure()` with `readConfig()`. When `supabaseUrl` is `null`, everything that needs the server shows `t('error.offlineSite')` ("Jobs can't be shown right now.") and the download content still works.
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: Supabase client, shared session and refusal wording".

### Task 7: Sign in, create account and forgot password

**Files:**
- Create: `website/js/screens/signIn.js`, `website/js/screens/signUp.js`, `website/js/screens/forgot.js`
- Modify: `website/js/ui/shell.js` (signed-in header: account menu with "Sign out"; "Create account" only when `signupOpen()`), `website/js/core/router.js` (the `?code=` exchange and the replace question), both i18n files
- Test: `tests/web/e2e/auth.spec.mjs`

**Interfaces:**
- Consumes: `auth.*`, `validate.*`, `errorMessage`, `field`, `focusFirstError`, `toast`.
- Produces: the routes `signIn`, `signUp` and `forgot`. After signing in, go to `query.next` or `#/jobs`. Wording is in UI §5.2–5.4. The sign-up "check your email" step reads "Almost done: open the link we sent to <email>, then sign in." The create-account line "Gigvanta doesn't handle payments or check employers…" becomes "Gigvanta doesn't handle payments. Each job shows whether its employer is verified."

- [ ] **Step 1: Write the failing tests** in `auth.spec.mjs`:
  - `worker signs up, signs out and signs in`: go to `#/sign-up` and choose "Find work". Fill "Full name" `Eva Testová`, a unique email, the password `Test-password-123` and the year of birth `YEAR−17`, then submit. The local stack auto-confirms, so the URL becomes `#/jobs` and the account menu shows "Eva Testová". Sign out, and the "Sign in" link is visible. Sign in with the same details, and the account menu shows again.
  - `under-15 can't sign up`: the year of birth `YEAR−14` (the computed age is 13) gives a field error `t('auth.err.tooYoung')`, focus goes to that field, and no request goes to `/auth/v1/signup`.
  - `wrong password is explained`: sign in with a wrong password → the text "That email and password don't match an account."
  - `sign-up asks to check email when confirmation is on`: route `**/auth/v1/signup` to fulfil 200 with a user object and no `access_token` (as production answers with Confirm email on). Submit the form. Expect "Almost done: open the link we sent to <email>, then sign in.", no account menu, no `gv.session` in storage, and `gv.pkce` present.
  - `confirm link signs in`: the local stack auto-confirms and sends no email, so the link is simulated. Put `gv.pkce = {verifier: 'v'.repeat(43), email, until: now + 1 h}` in storage for a fresh API user. Route `**/auth/v1/token?grant_type=pkce` to assert that the body is `{auth_code: 'test-code', code_verifier: 'vvv…'}` and to fulfil a real session for that user (made with `grant_type=password`). Go to `/?code=test-code`. Expect the URL to be `/#/` with no query, the account menu to show the user's name, a toast `t('auth.confirmed')`, and `gv.pkce` removed.
  - `a token link from elsewhere does not sign in`: with no `gv.pkce`, get a real session for a fresh user from the API and go to `/#access_token=<at>&expires_in=3600&refresh_token=<rt>&token_type=bearer&type=signup`. Expect the URL hash `#/`, the text "Email confirmed. Sign in to continue.", the "Sign in" link, and no `gv.session` in storage. Signed in as another user first, the same link leaves that user's session as it was.
  - `sign-out in one tab signs out the other`: two pages in one context, both signed in and showing the account menu. Sign out in page 1, and page 2 shows the "Sign in" link within 2 s.
  - `sign-up closed hides create account`: route the document `/` to strip the `gigvanta:signup-open` meta tag (so `SIGNUP_OPEN = false` applies). Expect no "Create account" link in the header, on `#/sign-in` or in the job page's signed-out Apply flow, and `#/sign-up` showing the "opens soon" text with a sign-in link.
  - `forgot password asks for the code`: on `#/forgot`, enter an email and press "Send code". Expect the text starting "If <email> has a Gigvanta account". Enter the code `000000` and a new password twice, then submit. Expect "That code isn't right or has expired. Ask for a new one."
  - `sign-up server failure is explained`: route `**/auth/v1/signup` to fulfil `500 {"msg":"Database error saving new user"}`. Expect "Gigvanta couldn't create the account. Check your details and try again."
- [ ] **Step 2: Run** `npx playwright test e2e/auth.spec.mjs`. Expected: FAIL.
- [ ] **Step 3: Implement** the three screens. The sign-up name label switches between "Full name" and "Name or organisation" with the role. The year of birth shows for workers only. Then the public notice text (UI §5.3), followed by "How we handle your data" linking to `#/privacy` (Task 10).
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: sign in, create account and reset password".

### Task 8: Find work, job card, job detail, apply and save

**Files:**
- Create: `website/js/api/jobs.js`, `website/js/api/applications.js`, `website/js/api/saved.js`, `website/js/api/reports.js`, `website/js/api/blocks.js`, `website/js/api/profiles.js` (M1 part: `getProfile(id)`), `website/js/ui/jobCard.js`, `website/js/ui/badges.js`, `website/js/ui/reportDialog.js`, `website/js/ui/blockDialog.js`, `website/js/screens/findWork.js`, `website/js/screens/jobDetail.js`, `website/js/screens/userProfile.js` (read-only, M1 part)
- Test: `tests/web/e2e/public.spec.mjs` (Find work part), `tests/web/e2e/apply.spec.mjs`

**Interfaces:**
- Produces `jobs.js`:
  - `listOpenJobs({signal}) -> Promise<Job[]>`: `public_jobs?select=*&order=created_at.desc&limit=1000`, cached for 60 s per user id (or anon)
  - `getJob(id) -> Promise<Job|null>`: `public_jobs` first; signed in, it then tries `jobs?id=eq.<id>` for own or applied-to jobs that aren't open
  - `Job` = the row of `public_jobs` (SC §3), plus `status?` when read from `jobs`
- Produces `applications.js` (M1 part):
  - `myApplicationFor(jobId) -> Promise<Application|null>`
  - `apply(jobId, cover) -> Promise<Application>`: inserts `{job_id, cover_message}`. If the row already exists as `withdrawn`, it PATCHes `{status:'pending', cover_message}` instead.
- Produces `saved.js`:
  - `savedJobIds() -> Promise<Set<string>>`
  - `setSaved(jobId, saved: boolean)`: upsert `saved_jobs` with `on_conflict=user_id,job_id` and `Prefer: resolution=merge-duplicates`, body `{user_id, job_id, deleted: !saved}`
- Produces `reports.js`:
  - `myReportedIds(kind) -> Promise<Set<string>>`
  - `report(kind, targetId, reasonText) -> Promise<void>`: upsert with `on_conflict=reporter_id,target_kind,target_id` and `resolution=ignore-duplicates`. The reason is stored as `"<Reason>: <details>"`, using the English reason label so moderators see one language.
- Produces `blocks.js`: `block(userId)` (upsert `{blocker_id, blocked_id, deleted:false}`), `unblock(userId)` and `blockedUsers()`.
- Produces `badges.js`:
  - `verificationBadge(kind: 'company'|'person'|null|undefined, companyName?: string) -> Node`. `company` → "Verified company · <companyName>". `person` → "Verified person". Otherwise → "Not verified yet", with the explanation "Gigvanta hasn't checked who this employer is yet." as visible text in detail views and as a tooltip with `aria-describedby` on cards.
  - `statusBadge(status) -> Node`: a dot plus the word, with the colours in UI §1.
- Produces `jobCard.js`: `jobCard(job, {savedIds, myStatusByJob, canSave, onToggleSave, now?}) -> Node` (UI §5.6). The card shows the badge from `job.employer_verification`, which is undefined until M4, so it shows "Not verified yet". The spec also asks for the posted time, which UI §5.6 lacks: the card's meta line ends with "Posted <relativeTime(job.created_at)>" (`job.posted` = "Posted {when}" / "Přidáno {when}").
- Produces `profiles.js` (M1 part): `getProfile(id) -> Promise<Profile|null>` from `profiles?id=eq.<id>&select=<explicit column list>` (SC §3 profiles; anon has column-level grants only, so `select=*` would fail with 42501 for anon, and M4 appends `verification,verified_company_name` to the list). The anon key reads public profiles only; a private or missing profile gives `null`. Task 17 adds the rest.
- Produces `userProfile.js` (M1, read-only) for `#/profile/<id>`: avatar, display name as the `h1`, role, "Member since", location and bio when present, the badge for employers, and the employer's open jobs as job cards (from `listOpenJobs`, filtered by `employer_id`). A private or missing profile shows "This profile isn't available" with a link to `#/jobs`. No Message, Report, Block, reviews or tabs yet: Task 16 adds Message, and Task 17 adds the rest. The employer name on job cards and the job page links here.
- Produces `reportDialog.js`: `openReportDialog({kind, targetId, subject, alreadyReported}) -> Promise<boolean>` (UI §5.19).
- Produces `blockDialog.js`: `openBlockDialog({userId, name, context: 'job'|'chat'|'feed'}) -> Promise<boolean>` (UI §5.20).

Find work (UI §5.5): the filters and the "one-off" chip. "Suitable for my age": signed in as a worker, the server already filters, so show the chip "For age N" as on and not removable. Signed out, the "My age" select offers 15, 16, 17, 18+ and is stored in `localStorage['gv.ageFilter']`. Sorting, the summary and "Show more jobs" pages by 20 on the client. Filters live in the URL query (`filtersToQuery`). Signed-in context also drops hidden categories (from `getMe()`) and jobs I reported.

Job detail (UI §5.7):
- the facts block (pay, place, duration, experience, age, posted)
- Apply and Save at the top and at the bottom
- the employer card with avatar, name link, rating and badge
- "Report job", "Block employer"
- share: "Copy link" copies `<siteUrl>#job-<id>`, the old form, so the app's links and the web's match. "Share on WhatsApp" links to `https://wa.me/?text=<encoded title + link>`.
- similar jobs (`similarJobs`)
- on a desktop OS (detected as in today's site), also "Open in Gigvanta" with `gigvanta://job/<id>`
- unavailable states as in UI §5.7

The Apply dialog (UI §5.8) shows the safety tip whenever `job.employer_verification` is not `company`/`person`: "This employer isn't verified yet. Meet in public, never pay anything to apply, and tell a parent or another adult you trust where you're going." Signed out, Apply goes to `#/sign-in?next=#/job/<id>`. Employers see no Apply button.

- [ ] **Step 1: Write the failing tests.**
  - `public.spec.mjs`, test `find work filters, sorts and keeps filters in the link`: seed 3 jobs through the API, each title ending in the test's `tag`: "Hlídání psa <tag>" (Pet sitting, Praha 7, hourly 180), "Doučování matiky <tag>" (Tutoring, Praha 2, hourly 300, remote) and "Úklid zahrady <tag>" (Gardening, Praha 10, fixed 1200). Signed out, go to `#/jobs`. Search `hlidani <tag>`, and exactly one card shows, "Hlídání psa <tag>". Search `<tag>` (3 cards) and pick "Remote only": of the cards, only "Doučování matiky <tag>" remains. The URL contains `remote=1`. Reload, and the filter is still on. Clear "Remote only", keep `<tag>`, sort "Highest pay", and the order of the cards is Doučování, Hlídání, Úklid. Each card shows "Not verified yet" and "Posted just now".
  - `public.spec.mjs`, test `job detail shows facts, share and similar jobs`: open `#/job/<Hlídání id>`. Expect `h1` "Hlídání psa <tag>", focus on the `h1`, the title `Hlídání psa <tag> · Gigvanta`, "180 Kč/h" (allowing for U+202F), "Praha 7", two Apply buttons, a "Copy link" button and a WhatsApp link whose `href` starts with `https://wa.me/?text=`.
  - `apply.spec.mjs`, test `worker applies from the job page`: sign in a worker aged 17 (API), open the job and press Apply. The safety tip is visible. Enter the cover message `Ráda pomůžu` and press "Send application". The top button reads "Already applied", and the API shows an application with status `pending`.
  - `apply.spec.mjs`, test `failed apply keeps the cover message`: route `**/rest/v1/applications*` POST to fulfil 403 `{"code":"42501","message":"new row violates row-level security policy"}`. Expect the dialog error "Your application couldn't be sent. The job may no longer be available." and the cover field still holding the typed text.
  - `apply.spec.mjs`, test `signed out apply goes to sign in and back`: press Apply while signed out. The URL is `#/sign-in?next=…`, and after signing in the URL is `#/job/<id>`.
  - `apply.spec.mjs`, test `save toggles`: the star with the accessible name "Save job" changes to "Remove from saved jobs". After a reload it is still saved.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: find work, job pages, apply and save".

### Task 9: Front page

**Files:**
- Create: `website/js/screens/home.js`
- Modify: both i18n files
- Test: `tests/web/e2e/public.spec.mjs` (front page part)

**Interfaces:**
- Consumes: `listOpenJobs`, `jobCard`, `download.js` (Task 11; `home.js` imports `renderDownloadSection()` once that exists, and until then shows a link to `#/download`).
- Produces `home.render()` with these sections, in order and with these ids:
  - `hero`: h1 "Start small. Go further."; a search box labelled "Search jobs" that submits to `#/jobs?q=…`; primary "Find work"; secondary "How it works" (`#what`). Task 20 (M3) adds the secondary "Post a job" (`#/post-job`, which sends signed-out people to sign in); M1 has no link to `#/post-job` anywhere
  - `live`: "Newest jobs", 6 cards and "See all jobs"
  - `young`: "For young people"
  - `employers`: "For employers". In M1 and M2 it ends with "To post a job, use the Gigvanta app for now." and a link to `#/download`; Task 20 replaces that with "Post a job".
  - `parents`: "For parents". Its points: chats between adults and under-18s are limited to people who applied or wrote first; reports, blocks, job age limits and employer badges; the guide link.
  - `what`: today's "One app, two sides" with the screenshots, in `<picture>` light/dark
  - `faq`: today's 6 items updated. Remove "not verified" lines. Add "Can I use Gigvanta in a browser?" (yes, here; the desktop app is optional) and "How do I know who an employer is?" (badges; until M4 ships: "Every job shows whether its employer is verified.").
  - `download`
  - the closing CTA
- Copy rules: plain sentences, and nothing copied from the inspiration sites. The `#faq`, `#what`, `#live` and `#top` anchors keep working through `legacyRedirect`.

- [ ] **Step 1: Write the failing test** `front page search and newest jobs` in `public.spec.mjs`: seed 2 jobs with the `tag`, first "Úklid zahrady <tag>", then "Hlídání psa <tag>". `/` shows 6 cards in `#live`, and the 2 seeded ones are among them with "Hlídání psa <tag>" before "Úklid zahrady <tag>" (newest first; the spec file runs alone in CI, so nothing newer arrives in between). Typing `zahrad <tag>` in the hero search and pressing Enter goes to `#/jobs?q=zahrad+<tag>` with exactly one card, "Úklid zahrady <tag>". There is no "Post a job" link on the page (M1). `#faq` from an old link scrolls `#faq` into the viewport. No text on the page matches `/not verified|MicroWork|build it yourself/i` except the badge text "Not verified yet".
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: a real front page in both languages".

### Task 10: "Working at 15–17" guide and the privacy page

**Files:**
- Create: `website/js/screens/guide.js`, `website/js/screens/privacy.js`
- Modify: both i18n files (`guide.*`, `privacy.*`), `website/js/ui/shell.js` (footer link), `website/js/screens/signUp.js` (link under the notice)
- Test: `tests/web/e2e/public.spec.mjs` (guide part), `tests/web/e2e/privacy.spec.mjs`

**Interfaces:**
- Produces the `#/guide` screen with these sections:
  - "Who can work": 15+, and only after compulsory school ends. Since 1 June 2025, while still in compulsory school, only during the summer holidays, light work, with **written consent from a parent or guardian**.
  - "How long": at most 8 h a shift and 40 h a week across all jobs. While still in compulsory school, 7 h a day and 35 h a week. No overtime.
  - "When": no night work 22:00–06:00. While still in compulsory school, also not 20:00–22:00.
  - "What not": dangerous work, alcohol, material liability before 18 (so usually no cash register).
  - "Pay": minimum wage from 1 January 2026, 134.40 Kč an hour.
  - "Contracts": DPP up to 300 h a year with one employer, DPČ up to 20 h a week on average. Say "check the current insurance and tax limits"; give no thresholds.
  - "Food jobs": a health card.
  - "Check before you rely on it": "This is a summary, not legal advice. Check with the Labour Office (Úřad práce) before you rely on it."
  - "Sources": links to the EURES Czechia page, the mesec.cz article and the jobs.cz advice page (URLs in research.md), and to the Labour Office `https://www.uradprace.cz/`. Each link is labelled with the site and title, and opens in the same tab with `rel="noopener"`.
  - "Last checked": the date `2026-12-07` (en: "7 December 2026", cs: "7. prosince 2026").
- Facts come only from `web-reference/research.md` "Czech rules for working minors". The owner has to have this page checked (Open owner items).
- Produces the `#/privacy` screen ("How Gigvanta handles your data" / "Jak Gigvanta zachází s vašimi údaji"), in Czech and English, built only from the retention facts in `docs/ONLINE_DESIGN.md` (read the account deletion and retained-records sections) and SC. From M1 the website collects accounts, years of birth, applications and messages, so the page exists before sign-up opens. Sections:
  - What we keep: email, name, role, year of birth (workers), profile, jobs, applications, messages, reviews, posts. Who sees what (public profile fields; private profile shows "First L."; the year of birth is never shown to others).
  - Chats between an adult and someone under 18: the safety rules and that reported messages may be read by moderators.
  - Reports: reported content is kept for up to a year after the reported account is deleted, for moderation, and only Gigvanta's moderators read it.
  - Deleting your account: what is removed at once and what is kept (the facts in ONLINE_DESIGN.md), and "Download my data" (in Settings, M2; until then "in the Gigvanta app").
  - The browser: what the site stores in this browser (`gv.session`, `gv.lang`, `gv.theme`, drafts) and that there are no ads or trackers.
  - Contact: the GitHub issues page of the repository (no personal email).
  - "Last updated" date. Task 27 adds the ID-documents section.
- Links to `#/privacy`: the footer, and the sign-up notice ("How we handle your data").

- [ ] **Step 1: Write the failing tests.** `privacy.spec.mjs`, test `privacy page in both languages is linked from sign-up and the footer`: the footer link and the sign-up link both open `#/privacy`; the page mentions a year (`/year|rok/`) of keeping reported content and "moderators"/"moderátoři"; the same in `cs-CZ`. Then `guide shows the rules, sources and the labour office note`: `#/guide` has the h1 `t('guide.title')`; the text contains `22:00`, `8 h` and `134,40`/`134.40`; there are at least 3 links in the Sources list; the Labour Office note is visible. It works the same in Czech (`locale cs-CZ`).
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: guide to working at 15–17 and the privacy page".

### Task 11: Download section with the real version of each file

**Files:**
- Create: `website/js/api/releases.js`, `website/js/screens/download.js` (exports `renderDownloadSection()` and the `#/download` screen)
- Test: `tests/web/unit/releases.test.mjs`, `tests/web/e2e/download.spec.mjs`, fixtures `tests/web/e2e/data/releases-gigvanta.json`, `tests/web/e2e/data/releases-1.0-only.json`

**Interfaces:**
- Produces:
  - `ASSETS = {setup: 'Gigvanta-Setup.exe', portable: 'Gigvanta-Portable.zip', dmg: 'Gigvanta-macOS.dmg', sums: 'SHA256SUMS.txt'}`
  - `pickDownloads(releases: GhRelease[], assets = ASSETS) -> Record<key, {url, version, sizeMb} | null>`: pure. For each file, it takes the newest release that is not a draft or prerelease and has an asset with exactly that name. `version` is `tag_name` without its leading `v`, and `sizeMb` is rounded to 1 decimal.
  - `loadDownloads(repo) -> Promise<{files, releasesUrl}>`: `GET https://api.github.com/repos/<repo>/releases?per_page=10`, cached in `sessionStorage['gv.releases']` for 10 minutes. On failure, every file is `null`.
- UI: the OS card for "your computer" (Windows, Mac or handheld; reuse today's detection). Each button shows "Version X · N MB". A `null` file shows "See all versions" linking to `https://github.com/<repo>/releases`. Under 760 px or on a handheld, the card says the app is for computers and points to the web version ("You're already in the web version"). Install steps are kept from today's page. Remove any "MicroWork" file name.

- [ ] **Step 1: Write the failing tests.**
  - `releases.test.mjs`, test `each file gets the newest release that has it`: v1.1.0 has all 4 Gigvanta assets and v1.0.0 has `MicroWork-Setup.exe`. Then `setup.version==='1.1.0'`. A draft v1.2.0 is ignored.
  - `releases.test.mjs`, test `1.0-only gives nulls`: with only v1.0.0 (MicroWork assets), every file is `null`.
  - `download.spec.mjs`, test `download buttons show the real version of each file`: route `https://api.github.com/repos/**` to fulfil `releases-gigvanta.json`. On `#/download` with user agent Windows, the primary button's `href` ends with `/v1.1.0/Gigvanta-Setup.exe`, and its text contains `1.1.0`.
  - `download.spec.mjs`, test `before 1.1.0 they fall back to the releases page`: with the fixture `releases-1.0-only.json`, every download button's `href` is `https://github.com/NG01gamer/Gigvanta/releases`. The page sets the `gigvanta:repo` meta tag in serve.py to `NG01gamer/Gigvanta` for tests.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: download section shows each file's real version".

### Task 12: M1 hardening: safety of text, layout and accessibility

**Files:**
- Create: `tests/web/e2e/security.spec.mjs`, `tests/web/e2e/links.spec.mjs`
- Modify: whatever the tests expose (CSS for wrapping: `overflow-wrap: anywhere` on user text)

**Interfaces:**
- Consumes everything from M1.
- Produces `SCREENS_TO_CHECK` in `security.spec.mjs` (an array of hashes). M2–M4 append their screens to it.

- [ ] **Step 1: Write the failing tests.**
  - `links.spec.mjs`, test `old share links open the job and profile pages`: `/#job-<UPPERCASE uuid>` ends on `#/job/<lowercase uuid>` with the job `h1`. `/#profile-<uuid>` of a public employer ends on `#/profile/<uuid>` with their name as the `h1` (the read-only profile from Task 8). The employer name on the job page links there. `/#job-<random uuid>` shows "This job isn't available". Back from the job returns to `/`.
  - `security.spec.mjs`, test `user text is never markup`: seed a job with title `<img src=x onerror=alert(1)>Test` and description `<script>alert(2)</script>`. Open the job and the list. Expect the literal text to be visible, `page.on('dialog')` never fires, and `document.querySelectorAll('img[src="x"]').length === 0`.
  - `security.spec.mjs`, test `no sideways scroll`: in a `cs-CZ` context at 360×740, seed a job with a 200-character title of no spaces and an employer whose name is 100 characters with no spaces. For each hash in `SCREENS_TO_CHECK` (M1: `#/`, `#/jobs`, `#/job/<id>`, `#/profile/<employer id>`, `#/guide`, `#/privacy`, `#/download`, `#/sign-in`, `#/sign-up`, `#/forgot`), expect `document.documentElement.scrollWidth <= 360` and every visible button inside the viewport width.
  - `security.spec.mjs`, test `no serious accessibility problems`: in a context with `bypassCSP: true` (see Task 1, `axeCheck`), run `AxeBuilder` with tags `wcag2a, wcag2aa` on each hash in `SCREENS_TO_CHECK`, in both themes. Expect no violation with impact `serious` or `critical`.
  - `security.spec.mjs`, test `csp is enforced`: with the real CSP, `page.evaluate(() => { try { eval('1'); return 'ran' } catch { return 'blocked' } })` gives `'blocked'`, and assigning a string to `document.body.innerHTML` throws a `TypeError` (Trusted Types).
- [ ] **Step 2: Run** them. Expected: some FAIL.
- [ ] **Step 3: Fix** what they show.
- [ ] **Step 4: Run** the whole web suite, `node --test tests/web/unit/ && (cd tests/web && npx playwright test)`. Expected: all PASS.
- [ ] **Step 5: Commit** "Website: text safety, phone layout and accessibility checks".

**M1 ship check:** the whole suite is green; `python -m pytest -q supabase/tests` is unchanged and green; the M1 gate above is met (Site URL and redirect URLs; the origin decision; `SIGNUP_OPEN` stays `false` until SMTP works). Merge `web` → main only with the orchestrator's go-ahead.

---

## Milestone M2: screens for people looking for work

Ships on its own and needs no server change.

### Task 13: Signed-in shell, notifications and counters

**Files:**
- Create: `website/js/api/notifications.js`, `website/js/core/notifText.js`, `website/js/screens/notifications.js`
- Modify: `website/js/ui/shell.js`
- Test: `tests/web/unit/notifText.test.mjs`, `tests/web/e2e/notifications.spec.mjs`

**Interfaces:**
- Produces `notifications.js`:
  - `list({limit=50, before?}) -> Promise<Notification[]>`
  - `unreadCount() -> Promise<number>`: `notifications?select=id&read=eq.false` with count and `limit=0`
  - `markRead(id)`
  - `markAllRead(userId)`: `PATCH notifications?user_id=eq.<me>&read=eq.false {read:true}`
  - `loadFacts(rows) -> Promise<Map<id, {actorName, jobTitle}>>`
- Produces `notificationText` as in "Notifications text".
- Produces shell nav for signed-in users:
  - worker bottom bar: Find work, My applications, Messages (unread count), Community, Me
  - employer bottom bar: Messages, Community, Me (Task 20 adds My jobs and Post a job in M3)
  - the "Me" sheet: Saved jobs (worker), Profile, Settings, Verification (employer, M4), Moderation (moderator, M4), Sign out
  - the header bell with the accessible name "Notifications, N unread"
  - counters polled every 60 000 ms with `startPoll`, and refreshed at once on every route change and after the user's own actions that change them (mark read, open a thread)
  - messages unread: `messages?select=id&read=eq.false&sender_id=neq.<me>` with count and `limit=0`

- [ ] **Step 1: Write the failing tests.**
  - `notifText.test.mjs`, one case per kind in SC §6. Fixtures are the exact English title and body the latest migration writes (copy them from the SQL). For each case, assert that the en and cs `title`/`body` contain the actor name and the job title, and the right `href`. Also:
    - `application_status` "Application accepted" gives cs body containing `přijat`
    - `job` "Pay changed" gives a body containing `1 500 Kč/h`
    - `review` gives a body containing `4`
    - an unknown kind `something_new` returns the server title and body unchanged with `href: null`
    - `job_removed` takes its title from the body
  - `notifications.spec.mjs`, test `bell counts, list is localised and mark all read clears`: create an employer and a worker by API. The worker applies and the employer accepts (API). Sign in as the worker in `cs-CZ`. The bell's name contains `1`. Open `#/notifications`: one row whose text contains the job title and is Czech (not "Application accepted"). Press `t('notif.markAll')`, and the bell reads 0.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: notifications in both languages and signed-in navigation".

### Task 14: My applications with a timeline, withdraw and review

**Files:**
- Create: `website/js/screens/applications.js`, `website/js/ui/timeline.js`, `website/js/ui/reviewDialog.js`, `website/js/api/reviews.js`
- Modify: `website/js/api/applications.js`
- Test: `tests/web/unit/timeline.test.mjs`, `tests/web/e2e/worker.spec.mjs`

**Interfaces:**
- Produces in `applications.js`:
  - `myApplications() -> Promise<(Application & {job: {id,title,employer_id,employer_name,status?}})[]>`: `applications?select=*,jobs(id,title,employer_id,status)` (the employer name comes from `profiles?id=in.(…)`)
  - `withdraw(appId)`
- Produces `reviews.js`:
  - `reviewsFor(userId)`
  - `myReviewKeys() -> Set<"<jobId>:<targetId>">`
  - `leaveReview({jobId, targetId, rating, comment})`: a 409 counts as done
- Produces `timeline.js`:
  - `timelineSteps(status) -> {key: 'applied'|'accepted'|'started'|'completed'|'declined'|'withdrawn', state: 'done'|'current'|'todo'}[]`: pure
  - `applicationTimeline(status) -> Node`: an `<ol>` with `aria-current="step"` on the current step
- Produces `reviewDialog.js`: `openReviewDialog({jobId, targetId, name}) -> Promise<boolean>` (UI §5.18).

- [ ] **Step 1: Write the failing tests.**
  - `timeline.test.mjs`:
    - `pending` → applied done, accepted current, started and completed todo
    - `in_progress` → applied and accepted done, started current
    - `completed` → all 4 done
    - `rejected` → `[applied done, declined current]`
    - `withdrawn` → `[applied done, withdrawn current]`
  - `worker.spec.mjs`, test `applications timeline, saved jobs, withdraw and review`:
    - The worker has 2 applications by API. One is pending; the other the employer takes to completed (fixed pay).
    - Open `#/applications`. The pending row's timeline has `aria-current` on "Accepted" (the step being waited for). The tabs show the counts.
    - Withdraw the pending one through the danger dialog. Its status reads "Withdrawn", and it moves to "Finished".
    - On the completed one, "Leave review": 4 stars, a comment, submit. The toast reads "Review posted. Thank you.", and the row shows "Reviewed".
    - Saved jobs are covered in Task 15.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement** (UI §5.10).
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: my applications with progress, withdraw and reviews".

### Task 15: Saved jobs

**Files:**
- Create: `website/js/screens/saved.js`
- Modify: `website/js/api/saved.js` (adds `savedJobs() -> Promise<Job[]>`, with `public_jobs` joined client-side, and closed or hidden jobs shown as "No longer listed")
- Test: `tests/web/e2e/worker.spec.mjs`

- [ ] **Step 1: Write the failing test** `saved jobs list and unsave`: save 2 jobs by API (`saved_jobs` upsert). `#/saved` shows "2 saved jobs". Tap the star on one: "1 saved job", and after a reload still 1. With all removed, the empty state is "Nothing saved yet" with a "Find work" link.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement** (UI §5.11, web wording "Tap or click the star…").
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: saved jobs".

### Task 16: Messages with youth-safety behaviour

**Files:**
- Create: `website/js/api/messages.js`, `website/js/core/safety.js`, `website/js/screens/messages.js`
- Modify: `website/js/screens/userProfile.js` (adds the "Message" button, signed in and not on one's own profile), `website/js/screens/jobDetail.js` ("Message employer")
- Test: `tests/web/unit/safety.test.mjs`, `tests/web/e2e/messages.spec.mjs`

**Interfaces:**
- Produces `messages.js`:
  - `inbox() -> Promise<{conversation, other: Profile, job?: {id,title}, last?: Message, unread: number}[]>`, newest `last_message_at` first, leaving out people blocked either way
  - `thread(convId, {after?}) -> Promise<Message[]>`
  - `send(convId, body) -> Promise<Message>`
  - `markRead(convId)`: `PATCH messages?conversation_id=eq.<c>&sender_id=neq.<me>&read=eq.false {read:true}`
  - `openConversation(otherId, jobId|null) -> Promise<{conversationId} | {refusalKey}>`:
    1. Look for an existing row (with `user_a`/`user_b` ordered so that `user_a < user_b`, plus `job_id` `eq` or `is.null`). If found, return it.
    2. Otherwise call `rpc/contact_check {p_other}`. A `refusal` gives `refusal.<refusal>`, and a 429 gives `refusal.contact_rate_limit`.
    3. Then insert. A 403 with `[]` asks `contact_check` once more for the reason, else `error.conversation`. A 409 selects the existing row again.
- Produces `safety.js`:
  - `hasContactDetails(text) -> boolean`: the three patterns in UI §5.14, with phone matches needing 9 or more digits
  - `viewerIsMinor(me) -> boolean`: a birth year is given and `age < 18`, whatever the role. This matches the app's `SafetyService::isMinor` (`src/services/SafetyService.cpp`), `MessagingService::safetyNote` and the server's `private.may_be_minor`. Only the separate "minor sender" idea (`SafetyService::isMinorSender`) is limited to workers.
  - `safetyNoteKey(conversation, me) -> 'safety.note.minor'|'safety.note.adult'|null`: only when `minor_adult`
  - `contactWarningKey(where: 'received'|'composer', me) -> string`
- Screen (UI §5.14):
  - inbox with search; the thread with a header (name link, "About <job>", badge, Report, Block)
  - the safety note; per-message Report on the other person's messages (a reported message is hidden for me)
  - contact-detail warnings, in `minor_adult` chats only
  - the composer with a live length check, its draft in `sessionStorage['gv.draft.<userId>.<id>']`, and `aria-live` "Message sent"
  - polling every 20 000 ms while open
  - "Message employer" on the job page and "Message" on profiles go through `openConversation`

- [ ] **Step 1: Write the failing tests.**
  - `safety.test.mjs`:
    - true: `napiš mi na eva@seznam.cz`, `www.example.com`, `instagram.com/eva`, `+420 777 123 456`
    - false: `mám 2 psy a 3 kočky`, `12 345 678` (8 digits), `v 10:30 u metra`
    - `safetyNoteKey({minor_adult:true}, {role:'worker', age:16})==='safety.note.minor'`
    - `safetyNoteKey({minor_adult:true}, {role:'employer'})==='safety.note.adult'` (no birth year)
    - `safetyNoteKey({minor_adult:true}, {role:'employer', age:16})==='safety.note.minor'`
    - `safetyNoteKey({minor_adult:false}, …)===null`
  - `messages.spec.mjs`, test `adult can't start a chat with a minor who didn't apply`: an employer (signed in) opens the profile of a 16-year-old worker who hasn't applied and presses "Message". The danger toast is exactly the `refusal.minor_contact` text. No conversation row exists (checked through the API).
  - `messages.spec.mjs`, test `refused new chat asks contact_check for the reason`: route the conversations POST to fulfil `403 []` and route `rpc/contact_check` to `{"refusal":"restricted"}`. Expect the `refusal.restricted` text.
  - `messages.spec.mjs`, test `refused message stays in the composer`: route the messages POST to `429 {"code":"PT429","hint":"rate_limit","message":"…"}`. Type `Ahoj` and press Send. Expect "You're sending a lot in a short time. Wait a little and try again." and the composer still holding `Ahoj`. Reload, and the composer still holds `Ahoj`.
  - `messages.spec.mjs`, test `safety note and contact warning in an adult–minor chat`: a 16-year-old applied, so the employer opens the chat and sends `zavolej mi 777123456`. The worker's thread shows the `safety.note.minor` text and, under that message, the `received` contact warning. The worker's page uses `test.use({clock: true})`, so `page.clock.install()` runs before its first `page.goto`; the worker opens the thread first, then `page.clock.fastForward('00:21')` makes polling pick the message up.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: messages with the app's youth-safety rules".

### Task 17: Profiles and reviews

**Files:**
- Create: `website/js/screens/profile.js` (own, `#/me`)
- Modify: `website/js/api/profiles.js` (from Task 8), `website/js/screens/userProfile.js` (the read-only M1 screen from Task 8, with Message from Task 16)
- Test: `tests/web/e2e/profile.spec.mjs`

**Interfaces:**
- Produces `profiles.js`:
  - `getProfile(id) -> Promise<Profile|null>` (from Task 8)
  - `getPrivateDetails() -> Promise<PrivateDetails>`
  - `updateProfile(patch)`: only `bio, skills, location, experience, private_profile`
  - `updatePrivateDetails(patch)`: `full_name, phone, hidden_categories`
  - `profileStats(id) -> {rating, reviewCount, completed, openJobs}`
- Screens follow UI §5.16–5.17. Others' profiles gain tabs (Open jobs, Reviews, Posts), Report, Block, Copy link (`<siteUrl>#profile-<id>`) and the badge for employers. A signed-out view of a private profile shows "This profile isn't available".

- [ ] **Step 1: Write the failing tests.**
  - `own profile edit`: on `#/me`, "Edit profile", change the bio to `Studuji gymnázium` and save. The About section shows it, and a full name of 81 characters gives "Keep your name to 80 characters or fewer (1 over)."
  - `other profile shows reviews and blocks`: a worker with one review (API) shows `★ 4.0` and "1 review". Block them from the profile, and the "You've blocked <name>." state appears with "Unblock".
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: profiles and reviews".

### Task 18: Settings

**Files:**
- Create: `website/js/api/account.js`, `website/js/screens/settings.js`
- Test: `tests/web/e2e/settings.spec.mjs`

**Interfaces:**
- Produces `account.js`:
  - `exportMyData() -> Promise<object>`, saved as a Blob download named `gigvanta-data-<yyyy-mm-dd>.json`
  - `deleteMyAccount(password) -> Promise<'deleted'|'wrong_password'|'too_many_attempts'|'password_changed_recently'>`. On `deleted`, it signs out locally.
- Sections, as in UI §5.22, without the app-only items:
  - account (email, sign out)
  - password and email (`auth.changePassword` and `auth.changeEmail`)
  - private profile (workers)
  - hidden categories (workers; saves `hidden_categories` and clears the Find work cache)
  - blocked users
  - language
  - theme
  - download my data
  - delete account (password plus typing `DELETE`, case-insensitive; the 4 results worded as in SC §4)

- [ ] **Step 1: Write the failing test** `export, hidden categories, block and delete account`:
  1. Seed a Pet sitting job "Hlídání králíka <tag>". Hide "Pet sitting". Searching `<tag>` on `#/jobs` shows no card, and choosing that category shows "You've hidden Pet sitting".
  2. "Download": the `download` event's file parses as JSON with `format === 'gigvanta-export-1'`.
  3. A blocked user is listed, and "Unblock" removes them with the toast "Unblocked <name>…".
  4. Delete the account with a wrong password: "That password isn't right." With the right password and `delete`: "Your account and everything in it has been deleted.", then signed out. Signing in with those details fails with the bad-login text.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: settings, data download and account deletion".

### Task 19: Community feed

**Files:**
- Create: `website/js/api/feed.js`, `website/js/screens/feed.js`
- Test: `tests/web/e2e/community.spec.mjs`

**Interfaces:**
- Produces `feed.js`:
  - `posts({before?, limit=20}) -> Promise<FeedPost[]>`: `public_feed`, plus my own hidden posts flagged
  - `comments(postId)`
  - `createPost(body)`
  - `deletePost(id)`: `PATCH {deleted:true}`
  - `comment(postId, body)`
  - `deleteComment(id)`
  - `setLike(postId, liked)`: upsert `post_likes` with `on_conflict=post_id,user_id`
- Screen per UI §5.21. Signed out: read-only, with "Sign in to post". `#/community/<id>` shows one post, or "This post is no longer available".

- [ ] **Step 1: Write the failing test** `post, comment, like and report`: a worker posts `Mám volno o víkendu` (toast "Posted to Community"). A second user likes it (the count goes to 1), comments `Super` (the post author's page uses `test.use({clock: true})`, installed before its first `goto`; after `page.clock.fastForward('01:01')` its bell goes to 1) and reports it (the menu becomes "Reported"). A 1001-character post shows "Posts can be up to 1000 characters."
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: community feed".

**M2 ship check:** add the M2 hashes to `SCREENS_TO_CHECK` (`#/applications`, `#/saved`, `#/messages`, `#/notifications`, `#/me`, `#/settings`, `#/community`, run signed in). The whole suite is green.

---

## Milestone M3: screens for employers

Ships on its own and needs no server change.

### Task 20: Post and edit a job

**Files:**
- Create: `website/js/screens/postJob.js`
- Modify: `website/js/api/jobs.js`, `website/js/screens/home.js` (hero "Post a job" and the employer section's button replace the M1 "use the app for now" line), `website/js/ui/shell.js` (employer bar gains My jobs and Post a job), both i18n files
- Test: `tests/web/e2e/employer.spec.mjs`

**Interfaces:**
- Produces in `jobs.js`:
  - `createJob(fields, {publish: boolean}) -> Promise<Job>`: `status` is `open` or `draft`
  - `updateJob(id, patch) -> Promise<Job>`
  - `myJob(id) -> Promise<Job & {status, hidden}>`
  - `applicantSummary(jobId) -> {accepted: number, underAge(minAge): Application[]}`: used for the edit warnings
- Form groups, fields, placeholders, intro text, the "From post to paid" panel and toasts are in UI §5.12. The minimum age choices are 15, 16 and 18. Pay is whole crowns. On edit, the pay-lock note shows when someone is accepted or in progress, and the red min-age note counts the applicants under the new age. Refusals: `repost`, `job_hidden_locked`, `pay_locked`.

- [ ] **Step 1: Write the failing test** `post a draft, publish, edit and close a job` (employer):
  1. Submit empty: every required field shows its error from UI §4, and focus is on "Title".
  2. Fill in the fields and press "Save as draft". The toast is "Draft saved. You can publish it from My jobs.", and the job isn't in `#/jobs` signed out.
  3. Publish it from the edit screen: "Job published", and it's visible in `#/jobs`.
  4. With an applicant accepted (API), lower the pay and save. The text is the `refusal.pay_locked` wording, and the server's pay is unchanged.
  5. Raise the minimum age to 18 while a 16-year-old's application is pending. The red note says 1 application will be closed.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: post and edit jobs".

### Task 21: My jobs

**Files:**
- Create: `website/js/screens/myJobs.js` (list at `#/my-jobs`)
- Modify: `website/js/api/jobs.js`
- Test: `tests/web/e2e/employer.spec.mjs`

**Interfaces:**
- Produces in `jobs.js`:
  - `myJobs() -> Promise<(Job & {status, applicantCounts: Record<status, number>})[]>`
  - `setJobStatus(id, 'open'|'closed')`
  - `deleteJob(id) -> Promise<'deleted'|'work_under_way'>`: `DELETE jobs?id=eq.<id>` with `Prefer: return=representation`. The server's `jobs_delete_own` is a row-level USING policy (`private.job_deletable`, `20261204000000_qa_fixes.sql`), so a job with work under way or finished, or with a review, is simply not matched: the answer is **200 with `[]`**, not a 403 (`test_job_with_work_under_way_cannot_be_deleted` in `test_backend.py` asserts this). An empty result → `work_under_way`, shown as "This job has work under way or finished, so it can't be deleted. Close it instead." Only a job hidden by reports answers 403, with hint `job_hidden_locked` from the delete trigger; it goes through `errorMessage` like any refusal.
- Groups, summary counts, row actions and dialogs follow UI §5.13.

- [ ] **Step 1: Write the failing test** `my jobs groups, close, reopen and delete`: open, draft and closed jobs appear in their groups with the summary counts. "Close" gives the toast "Job closed. It no longer takes applications." and the job moves to Closed. "Reopen" gives "Job reopened". Deleting a job with no applicants removes it. Deleting a job with a completed application (API) shows the work-under-way text, the job stays in Closed/Open, and the DELETE answered 200 (checked with `page.waitForResponse`). A job hidden by 3 reports (API) shows the `refusal.job_hidden_locked` text.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: my jobs".

### Task 22: Applicants, steps, hours, and spec journey 1

**Files:**
- Modify: `website/js/screens/myJobs.js` (the `#/my-jobs/<id>` applicants view), `website/js/api/applications.js`
- Test: `tests/web/e2e/employer.spec.mjs`, `tests/web/e2e/journey-apply.spec.mjs`

**Interfaces:**
- Produces in `applications.js`:
  - `applicantsFor(jobId) -> Promise<(Application & {worker: Profile})[]>`
  - `setStatus(appId, status, {hours?}) -> Promise<Application>`: one step at a time (pending→accepted|rejected, accepted→in_progress|rejected, in_progress→completed). The client-side refusals are in UI §5.9.
- Complete dialog: hourly asks for "Hours worked" with a live total `rate × hours` (`payText`), and fixed shows the price. The toasts are in UI §5.13.

- [ ] **Step 1: Write the failing tests.**
  - `employer.spec.mjs`, test `hourly job completed with hours records the payment`: an applicant is accepted and then started. Press "Confirm completion" and enter `3.5` on a 180 Kč/h job. The live total shows `630 Kč`. Confirm, and the toast is "Completion confirmed and the payment recorded.". `transactions` (API, as the worker) has `amount == 630`.
  - `employer.spec.mjs`, test `accepting a worker who is now under age is explained`: route the PATCH to `403 {"message":"this worker is under the job's minimum age of 18"}`. Expect the `refusal.under_min_age` text with 18.
  - `journey-apply.spec.mjs`, test **`sign up → apply → chat → employer accepts`** (`@desktop`, also runs on phone):
    1. API: an employer "Kavárna Test <tag>" posts "Hlídání psa v Letenských sadech <tag>" (Pet sitting, Praha 7, hourly 180).
    2. Worker context (phone, `cs-CZ`, `clock` option): create an account through the UI with year of birth `YEAR−17`. Find the job by searching `letenskych <tag>`, open it and see "Not verified yet". Apply with `Ráda pomůžu`, and the button reads `t(cs,'job.applied')`. Press "Message employer" and send `Dobrý den, kdy mohu začít?`. The safety note `safety.note.minor` is visible.
    3. Employer context (desktop, `en-US`): sign in through the UI. The bell shows at least 2 unread. In `#/my-jobs/<id>`, press "Accept" for the worker: the toast "Accepted <name>. They'll be told." and the status "Accepted". In Messages, the worker's message and the adult safety note are visible. Reply `Zítra v 10.`.
    4. Worker context (created with the `clock` option, so `page.clock.install()` ran before its first `page.goto` in step 2): with the thread still open, `page.clock.fastForward('00:21')`, and the reply is visible. Then `page.clock.fastForward('01:01')` (past the 60 000 ms counter poll), and the bell shows at least 1 unread. In `#/applications` (a route change also refreshes the counters), the timeline has "Accepted" done and "Started" current, and `#/notifications` shows the localised accepted notification (Czech, not "Application accepted").
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: applicants, job steps and the apply-to-accepted journey".

**M3 ship check:** add `#/post-job`, `#/my-jobs` and `#/my-jobs/<id>` to `SCREENS_TO_CHECK`. The whole suite is green.

---

## Milestone M4: verified employers and moderators

Server first (Tasks 23–26). Each migration is additive and passes the backward-compatibility tests before any web code uses it. Migrations can reach production before the web screens: nothing in the 1.0/1.1 apps changes behaviour. Gate before merging M4: the owner's GDPR check of the ID handling (owner item 4, with both privacy texts), the first moderators chosen, and the two Vault secrets for the database clean-up job (owner item 6), checked by the owner running `select private.purge_id_documents_http();` once in the SQL editor (it must not print the "missing" notice).

### Task 23: Server: moderators, decision log and the report queue

**Files:**
- Create: `supabase/migrations/20261214000000_moderators.sql`, `supabase/tests/test_moderators.py`
- Modify: `supabase/README.md` (how the owner adds a moderator: `insert into public.moderators(user_id, note) values ('<uuid>', '<who>');` in the SQL editor; and the "Moderation" section, which today says "Reports are reviewed by an operator with the service key": reports are now reviewed by Gigvanta's moderators through the `mod_*` functions, and the service key stays for the operator's own tools), `docs/ONLINE_DESIGN.md` (the retained-records paragraph: "Only the operator reads them" → "Only Gigvanta's moderators read them", through the moderator page and `moderation_queue`; also note that the 1.1 desktop app keeps the old wording until M5 ships while moderators can already read kept content from M4)

**Interfaces:**
- Produces:
  - `public.moderators(user_id uuid primary key references public.profiles(id) on delete cascade, note text check (char_length(note) <= 200), created_at timestamptz not null default now())`: RLS on, no grants to anon or authenticated, `grant all` to service_role.
  - `public.moderation_log(id bigint generated always as identity primary key, moderator_id uuid not null, action text not null check (action in ('verification','report','view')), target_kind text not null, target_id uuid not null, decision text not null, note text, created_at timestamptz not null default now())`: same grants. No FK on `moderator_id`, so the log outlives accounts. `view` rows record that a moderator opened someone's ID documents (Task 26, `mod_open_document`); their `decision` is `'opened'`.
  - `private.is_moderator(p uuid) returns boolean` (security definer, `search_path = ''`).
  - RPCs granted to `authenticated` only, each `security definer set search_path = ''`, each raising `42501` with hint `not_moderator` when `not private.is_moderator(auth.uid())`:
    - `public.am_i_moderator() returns boolean`: never raises.
    - `public.mod_report_queue() returns jsonb`: an array of the latest `public.moderation_queue` rows, each with an extra `own_case boolean` (`account_id = auth.uid()`).
    - `public.mod_resolve_report(p_target_kind text, p_target_id uuid, p_decision text, p_note text) returns void`. It raises hint `own_case` when the item's `account_id` is the caller. Otherwise it applies the same effect as `public.moderation_resolve` (call it; if its body checks the service role, move the shared body into `private.resolve_reports(...)` in this migration with `create or replace`, without touching old files) and writes a `moderation_log` row (`action 'report'`).
    - `public.mod_log(p_limit int default 50) returns jsonb`: the newest rows.
  - The reports a moderator files still go through `reports` like everyone else's.
  - Grants, written out for every new function, as every existing migration does (for example `20261212000100_account_deletion_keeps_reports.sql`). The default-privileges revoke only covers objects created by the role that ran it, so nothing is left to defaults:
    ```
    revoke all on function private.is_moderator(uuid) from public, anon, authenticated;
    grant execute on function private.is_moderator(uuid) to authenticated, service_role;  -- storage policies (Task 25) call it
    revoke all on function public.am_i_moderator(), public.mod_report_queue(),
      public.mod_resolve_report(text, uuid, text, text), public.mod_log(int) from public, anon, authenticated;
    grant execute on function public.am_i_moderator(), public.mod_report_queue(),
      public.mod_resolve_report(text, uuid, text, text), public.mod_log(int) to authenticated;
    revoke all on public.moderators, public.moderation_log from public, anon, authenticated;
    grant all on public.moderators, public.moderation_log to service_role;
    ```
    `private.resolve_reports(...)`, if made, is revoked from `public, anon, authenticated` and granted to nobody else (only security-definer functions call it). `authenticated` keeps `usage` on schema `private` (check it has it today; the storage policies need it).

- [ ] **Step 1: Write the failing tests** in `test_moderators.py` (import helpers with `from test_backend import worker, employer, new_job, post, get, ok, denied, URL, ANON, SERVICE, S`). A helper `make_moderator(user)` posts to `moderators` with the service key.
  - `test_non_moderator_gets_not_moderator`: `rpc/mod_report_queue` as a plain worker gives 403 with `hint == 'not_moderator'`. `rpc/am_i_moderator` gives `false`.
  - `test_moderators_table_is_invisible_to_clients`: `GET moderators` as authenticated and as anon is refused or `[]`.
  - `test_moderator_sees_queue_and_restores_a_hidden_job`: 3 workers report a job, so it is hidden. A moderator's queue contains it with `reporters == 3`. `mod_resolve_report('job', id, 'restore', 'ok')` makes the job visible in `public_jobs` again. `mod_log` has one row with `decision == 'restore'`.
  - `test_moderator_cannot_decide_reports_about_themselves`: 3 users report the moderator's own post. The queue row has `own_case == true`, and resolving gives 403 hint `own_case`.
  - `test_reset_rate_limits_stays_operator_only`: `rpc/moderation_reset_rate_limits` as a moderator is refused.
  - `test_mod_functions_refuse_anon`: every `rpc/mod_*` and `rpc/am_i_moderator` called with the anon key only gives 401 or 403 (not 404 and not 200).
  - `test_private_helpers_are_not_callable`: `POST rpc/is_moderator` as authenticated gives 404 (the `private` schema isn't served), and a direct SQL check in the dev container (`_db_scalar` style) shows `has_function_privilege('authenticated', 'private.is_moderator(uuid)', 'execute')` is true and `has_function_privilege('anon', …)` is false, and `has_schema_privilege('authenticated', 'private', 'usage')` is true.
- [ ] **Step 2: Run** `python -m pytest -q supabase/tests/test_moderators.py`. Expected: FAIL.
- [ ] **Step 3: Write the migration** (`supabase/dev/stack.sh up` applies it).
- [ ] **Step 4: Run** `python -m pytest -q supabase/tests`. Expected: all PASS, old tests included.
- [ ] **Step 5: Commit** "Server: moderators who decide through checked functions, with a log".

### Task 24: Local stack: Storage

**Files:**
- Modify: `supabase/dev/stack.sh`, `supabase/dev/gateway.py`, `supabase/README.md` (section 4)
- Test: `supabase/tests/test_storage_stack.py`

**Interfaces:**
- Produces:
  - A `microwork-storage` container from `public.ecr.aws/supabase/storage-api:<exact tag>`. Choose the tag whose version matches production's `GET /storage/v1/version` if it answers; otherwise use the newest v1 tag on public.ecr.aws that is at least 2 weeks old. Record it as `STORAGE_IMAGE`.
  - Environment: `ANON_KEY`, `SERVICE_KEY` (from `gateway.py keys`), `PGRST_JWT_SECRET=$JWT_SECRET`, `DATABASE_URL=postgres://supabase_storage_admin:$PG_PASSWORD@$DB:5432/postgres`, `STORAGE_BACKEND=file`, `FILE_STORAGE_BACKEND_PATH=/var/lib/storage`, `TENANT_ID=stub`, `REGION=local`, `GLOBAL_S3_BUCKET=stub`, `FILE_SIZE_LIMIT=52428800`.
  - Host port `${MICROWORK_STORAGE_PORT:-54333}` → container 5000.
  - It starts after GoTrue and before `apply_migrations`, because migrations create policies on `storage.objects`. `99-dev-roles.sql` and `up` on an existing database both run `alter role supabase_storage_admin with login password '$PG_PASSWORD'`.
  - Gateway: `/storage/v1` → `STORAGE_UPSTREAM`. `_cors()` allow headers gain `x-upsert` and `cache-control`.
- Does not change: production, or any existing route or header.

- [ ] **Step 1: Write the failing test** `test_storage_route_answers_through_the_gateway`: `GET {URL}/storage/v1/bucket` with the service key gives 200 and a list. Preflight `OPTIONS {URL}/storage/v1/object/x` with `Access-Control-Request-Headers: x-upsert` gives 200 with `x-upsert` in `Access-Control-Allow-Headers`.
- [ ] **Step 2: Run** `python -m pytest -q supabase/tests/test_storage_stack.py`. Expected: FAIL (404 "no Route matched").
- [ ] **Step 3: Implement.** Then `supabase/dev/stack.sh up`; on an existing stack it must add Storage without a reset. Check this with `stack.sh status`, which lists `microwork-storage running`.
- [ ] **Step 4: Run** `python -m pytest -q supabase/tests`. Expected: all PASS. Also `cd tests/web && npx playwright test`. Expected: still PASS.
- [ ] **Step 5: Commit** "Dev stack: Storage for upload tests".

### Task 25: Server: verification state, public badge fields, the request function and the private bucket

**Files:**
- Create: `supabase/migrations/20261214000100_verification.sql`, `supabase/tests/test_verification.py`

**Interfaces:**
- Produces:
  - `public.employer_verifications`:

    ```
    user_id uuid primary key references public.profiles(id) on delete cascade,
    kind text not null check (kind in ('company','person')),
    state text not null default 'unverified' check (state in ('unverified','pending','verified','rejected')),
    company_name text check (char_length(company_name) between 1 and 200),
    ico text check (ico ~ '^\d{8}$'),
    business_email text check (char_length(business_email) <= 254),
    website text check (char_length(website) <= 200 and website ~* '^https?://[^\s]+$'),
    legal_name text check (char_length(legal_name) between 2 and 100),
    adult_confirmed boolean not null default false,
    reject_reason text check (char_length(reject_reason) <= 500),
    rejected_by text check (rejected_by in ('moderator','expired')),
    name_changed_from text,
    requested_at timestamptz, decided_at timestamptz,
    decided_by uuid,
    documents_deleted_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default clock_timestamp()
    ```

    RLS on. Column-level grant to `authenticated` of every column **except** `decided_by`: `revoke all on public.employer_verifications from public, anon, authenticated; grant select (user_id, kind, state, company_name, ico, business_email, website, legal_name, adult_confirmed, reject_reason, rejected_by, name_changed_from, requested_at, decided_at, documents_deleted_at, created_at, updated_at) on public.employer_verifications to authenticated; grant all … to service_role`. The moderator's id stays private, as in `export_my_data`, so employers can't find out which moderator decided. Policy: select own row (`user_id = auth.uid()`). No insert, update or delete for clients. Because of the column grant, clients must name their columns: `select=*` answers 403 (42501).
  - `profiles` gains `verification text check (verification in ('company','person'))` and `verified_company_name text check (char_length(verified_company_name) <= 200)`, both nullable. `grant select (verification, verified_company_name) on public.profiles to anon`. A new `before insert or update` trigger `profiles_keep_verification` keeps these server-only: on insert it sets them to null, and on update to the old values, unless `current_setting('gigvanta.verification_write', true) = 'on'`. The 1.0/1.1 apps' profile writes are silently unaffected.
  - `public.public_jobs` is recreated from its **latest** definition with two columns appended at the end: `employer_verification` (= `p.verification`) and `employer_company_name` (= `p.verified_company_name`). Same `security_invoker`, same grants.
  - `public.request_verification(p_kind text, p_company_name text default null, p_ico text default null, p_business_email text default null, p_website text default null, p_legal_name text default null) returns text` (the new state). Security definer. Rules, each with errcode `42501` and the hint shown:
    - the caller's role isn't employer → `not_employer`
    - company with no name, or an IČO that fails the checksum (the same algorithm as Task 5) → `bad_ico`
    - person with `private_details.birth_year` given and age under 18 → `under_18`
    - person without both `document` and `selfie` objects in `id-documents/<uid>/` → `documents_missing`
    - rate limit kind `verification`, 3 per day for new and established accounts → `PT429` / `rate_limit`
    - same details as the current `pending` or `verified` row → no-op (no rate-limit count)
    - otherwise upsert: state `pending`, `requested_at = now()`, reason fields cleared. If the row was `verified`, clear `profiles.verification` and `verified_company_name` (the badge goes away until re-approved).
  - A trigger on `private_details` update of `full_name`. It does nothing unless `new.full_name is distinct from old.full_name` (a full-row PATCH that resends the same name must not trigger it, even when the name already differed from `legal_name`). Then, for a `verified` person whose new full name differs from `legal_name` (compared with `private.norm_name()`: lower case, accents kept, runs of spaces folded, trimmed), it sets the state to `pending`, `name_changed_from = legal_name`, `requested_at = now()`, `documents_deleted_at = null`, and clears the profile badge. The documents from the first check were deleted at that decision, so a renamed person must be able to upload again while `pending` (see `can_upload_id`), and the moderator can only approve once new documents are there (Task 26, `documents_missing` on verify). The screen tells the person to upload them (Task 27).
  - `private.norm_name(text) returns text` (immutable): `lower(regexp_replace(btrim(x), '\s+', ' ', 'g'))`. Task 26 uses it too.
  - Storage, inserted idempotently with `on conflict (id) do nothing`:
    - `storage.buckets` row `id = name = 'id-documents'`, `public = false`, `file_size_limit = 8388608`, `allowed_mime_types = '{image/jpeg,image/png,application/pdf}'`.
    - Policies on `storage.objects`, all limited to `bucket_id = 'id-documents'`:
      - `private.id_folder_open(p uuid) returns boolean`: the person may manage their own folder. True when there is no row, or the state is `unverified`, `rejected` or `verified`, or the state is `pending` with `name_changed_from is not null` and `kind = 'person'` (the re-check after a rename). False for an ordinary `pending` request, so what the moderator is looking at can't change under them.
      - `id_docs_insert_own` (insert, authenticated): `name ~ ('^' || auth.uid() || '/(document|document-back|selfie)\.(jpg|png|pdf)$')`, and `private.can_upload_id(auth.uid())`. That function is true when the caller is an employer, `private.id_folder_open(auth.uid())`, fewer than 3 objects are in their folder, and the `id_upload` rate limit (10 a day) has room; it counts one.
      - `id_docs_select_own` (select, authenticated): own folder and `private.id_folder_open(auth.uid())`. Supabase Storage needs a select policy as well as a delete policy to remove an object, and the uploader needs both to replace a wrong photo before sending and to remove their files before deleting the account. This means a person can read back their own unsent files, which the notice says (Task 27).
      - `id_docs_select_moderator` (select): `private.is_moderator(auth.uid())` and the folder isn't the caller's own.
      - `id_docs_delete` (delete): own folder while `private.id_folder_open(auth.uid())`, or a moderator on someone else's folder.
      - No update policy, so there is no `x-upsert`: replacing a file is delete then upload (the slot names are fixed).
  - Grants for every new function, written out:
    ```
    revoke all on function public.request_verification(text, text, text, text, text, text) from public, anon, authenticated;
    grant execute on function public.request_verification(text, text, text, text, text, text) to authenticated;
    revoke all on function private.can_upload_id(uuid), private.id_folder_open(uuid), private.norm_name(text) from public, anon, authenticated;
    grant execute on function private.can_upload_id(uuid), private.id_folder_open(uuid) to authenticated;  -- storage policies
    ```
    Trigger functions are revoked from `public, anon, authenticated` with no grant.
  - New `private.rate_limits` kinds `verification` and `id_upload`, added the way the existing kinds are defined (read `20261212000000_contact_limits.sql`).

- [ ] **Step 1: Write the failing tests** in `test_verification.py`. Storage helpers: `upload(user, slot, data, mime)` → `POST {URL}/storage/v1/object/id-documents/<uid>/<slot>.<ext>` with the user's token, and `objects(prefix)` → list with the service key.
  - `test_company_request_goes_pending_and_bad_ico_is_refused`: IČO `25596642` gives hint `bad_ico`. `25596641` with "Firma Test s.r.o." gives `'pending'`. The own row is readable, and another user reading it gets `[]`.
  - `test_worker_cannot_request`: hint `not_employer`.
  - `test_person_needs_both_documents`: with no files → `documents_missing`. After uploading `document.jpg` and `selfie.png` → `pending`.
  - `test_person_under_18_is_refused`: an employer with birth year `YEAR-17` (age 16) → `under_18`.
  - `test_uploads_are_limited_to_own_folder_type_and_count`: uploading into another user's folder → refused. A `.gif` name → refused. MIME `text/plain` → refused. A 4th file → refused. A 9 MB file → refused. Uploading while `pending` → refused.
  - `test_uploader_and_other_users_cannot_read_documents`: once the request is `pending`, `POST /storage/v1/object/sign/id-documents/<uid>/document.jpg` as the uploader and as another employer is refused. As a moderator (Task 23 helper) it gives a `signedURL`.
  - `test_uploader_can_replace_and_remove_before_sending`: before requesting, the uploader deletes `document.jpg` (`DELETE /storage/v1/object/id-documents/<uid>/document.jpg`) and uploads it again; both succeed. After the request is `pending`, the same delete is refused and the object stays.
  - `test_verification_row_hides_the_moderator`: `GET employer_verifications?select=decided_by` as the owner gives 403 (42501). `select=user_id,state` gives the row. `select=*` gives 403 too (the desktop app must name its columns, Task 29).
  - `test_website_must_be_http`: a company request with website `javascript:alert(1)` is refused with a check violation (400); `https://firma.cz` is accepted.
  - `test_rename_only_counts_when_the_name_changes` (in Task 26's part of the file, since it needs a verified person): a PATCH of `private_details` that sends the unchanged `full_name` together with a new phone (as a full-row save does) leaves the state `verified`; a change only in case or spacing (`'jana  testová'`) also leaves it `verified`.
  - `test_clients_cannot_set_badge_fields`: PATCH own profile `{verification:'company', verified_company_name:'X'}` gives 2xx, but `verification` is still `null`. Insert behaves the same way.
  - `test_public_jobs_keeps_its_columns_and_adds_two_at_the_end`: `GET public_jobs?limit=1` as anon. The keys in order equal the old list (SC §3) followed by `employer_verification` and `employer_company_name`.
  - `test_anon_can_read_badge_fields_on_public_profiles`: `GET profiles?select=id,verification,verified_company_name` as anon gives 200.
  - `test_request_rate_limited`: the 4th distinct request in a day gives 429 `rate_limit`.
  - `test_same_details_again_is_a_no_op`: requesting twice with the same details doesn't count against the limit.
- [ ] **Step 2: Run** `python -m pytest -q supabase/tests/test_verification.py`. Expected: FAIL.
- [ ] **Step 3: Write the migration.**
- [ ] **Step 4: Run** `python -m pytest -q supabase/tests`. Expected: all PASS. Then run the "App sync end to end" step of `.github/workflows/release.yml` locally (build `tst_online`, run it with `MW_SUPABASE_URL`/`MW_SUPABASE_ANON_KEY` from `stack.sh env`). Expected: PASS, so the 1.1 app's sync tolerates the new schema.
- [ ] **Step 5: Commit** "Server: employer verification state, public badges and a private ID bucket".

### Task 26: Server: moderator decisions, notifications, data export and automatic deletion

**Files:**
- Create: `supabase/migrations/20261214000200_verification_decisions.sql`, `supabase/tools/purge_id_documents.py`, `.github/workflows/id-documents.yml` (backup only)
- Modify: `supabase/tests/test_verification.py`, `supabase/README.md` (the database clean-up job, the two Vault secrets, the backup workflow)

**How ID files get deleted** (read this before the interfaces):
- A SQL `DELETE` on `storage.objects` removes only the metadata row; the file stays in the storage backend. Every file deletion therefore goes through the Storage API (`DELETE /storage/v1/object/id-documents/<name>`), never through SQL.
- In the normal case the moderator page deletes the files right after the decision is recorded (Task 28). Decide first, delete second: if deleting fails, the decision is safe and the clean-up job removes the files within a day. Nothing is deleted before the decision, so a refused or failed decision never leaves a pending request without its documents.
- The safety net runs **inside Supabase**, not only on GitHub: GitHub turns off scheduled workflows after 60 days without repository activity, and a missing or rotated secret fails quietly. A `pg_cron` job runs every day at 03:17 UTC:
  1. `private.verification_housekeeping()` expires stale requests and records `documents_deleted_at` (pure SQL).
  2. `private.purge_id_documents_http()` deletes due files through the Storage API with `pg_net` (`net.http_delete`), using the service key and Storage URL kept in Supabase Vault (`vault.decrypted_secrets` names `gigvanta_service_key` and `gigvanta_storage_url`). The service key never goes to GitHub for this.
- The migration enables `pg_cron` and `pg_net` only when they can work, and never fails because of them (production applies migrations on every push to main). No existing migration has such a guard, so write it fresh:
  ```
  do $$
  begin
    if exists (select 1 from pg_available_extensions where name = 'pg_cron')
       and coalesce(current_setting('shared_preload_libraries', true), '') like '%pg_cron%' then
      create extension if not exists pg_cron with schema pg_catalog;
      perform cron.schedule('gigvanta-id-documents', '17 3 * * *',
        'select private.verification_housekeeping(); select private.purge_id_documents_http();');
    else
      raise notice 'pg_cron is not available; run supabase/tools/purge_id_documents.py instead';
    end if;
  exception when others then
    raise notice 'pg_cron job not scheduled: %', sqlerrm;
  end $$;
  ```
  and the same pattern for `create extension if not exists pg_net`. Locally, check `show shared_preload_libraries` in the `supabase/postgres` image (it lists `pg_cron` and `pg_net` in its default config); if not, the notice appears and the tests call the functions directly. `private.purge_id_documents_http()` returns 0 with a notice when `pg_net`, `net.http_delete` or either Vault secret is missing; check `\df net.http_delete` in the local image, and if that function doesn't exist in the image's `pg_net`, report it (the backup workflow then remains the file deleter).
- A watchdog makes a stopped clean-up visible: `mod_verification_queue()` returns `overdue_documents`, and the moderator page shows it as a warning (Task 28).
- The backup `.github/workflows/id-documents.yml` runs the same steps through `purge_id_documents.py`. With no `SUPABASE_SERVICE_KEY` secret it prints "The database job is the main clean-up; set SUPABASE_SERVICE_KEY to run this backup" and exits 0.

**Interfaces:**
- Produces:
  - `private.id_documents_due() returns table(name text, due_at timestamptz)`: every object in `id-documents` that must go, with when it became due:
    - the folder's user has a decided row (`decided_at` not null, state not `pending`) and the object was created before `decided_at` → due at `decided_at`
    - the folder's user has no `pending` row (no row at all, or `unverified`/`rejected`/`verified`) and the object is older than 24 h → due at `created_at + 24 h`. Files are uploaded before `request_verification` creates the pending row (`can_upload_id` needs a non-pending state and `documents_missing` needs the files first), so a fresh upload waiting to be sent must not be purged.
    - the folder's user no longer exists → due at `created_at + 24 h`, or now if that has passed
    - any object older than 30 days → due at `created_at + 30 days`
  - `public.verification_documents_to_purge() returns setof text` (service_role only): the names from `id_documents_due()` with `due_at <= now()`.
  - `public.mod_verification_queue() returns jsonb` (moderators only): `{"requests": [...], "overdue_documents": <int>}`. `requests` are pending rows other than the caller's own, oldest `requested_at` first. Each has `user_id, kind, company_name, ico, business_email, website, legal_name, name_changed_from, requested_at`, the account's `display_name`, `private_details.full_name`, `birth_year`, account `created_at`, `documents` (the object names in their folder) and `waiting_for_documents` (a person without both `document` and `selfie`). `overdue_documents` counts objects from `id_documents_due()` with `due_at < now() - interval '24 hours'`: if it isn't 0, the clean-up job isn't running.
  - `public.mod_open_document(p_user uuid) returns void` (moderators only; `own_case` for the caller's own folder; `not_pending` unless the row is pending). It writes a `moderation_log` row (`action 'view'`, `target_kind 'verification'`, `target_id p_user`, `decision 'opened'`). The moderator page calls it once each time it opens a person's documents, before `storageSign`, so every look at an ID is on record. Signed links are made by Storage directly, so this is the only record.
  - `public.mod_decide_verification(p_user uuid, p_decision text, p_reason text default null, p_legal_name text default null, p_adult_confirmed boolean default false) returns text`, with `p_decision in ('verify','reject')`. Refusals (hints):
    - not a moderator → `not_moderator`
    - `p_user = auth.uid()` → `own_case`
    - state isn't `pending` → `not_pending`
    - reject without a reason of 1–500 characters → `reason_needed`
    - verifying a person without `p_adult_confirmed` and `p_legal_name` → `reason_needed`
    - verifying a person whose `private.norm_name(p_legal_name)` isn't equal to `private.norm_name(private_details.full_name)` → `name_mismatch`. The badge says "Verified person" next to the account's name, so the name checked must be the name shown. If the ID shows another name, the moderator rejects with a reason ("Change your name in Gigvanta to the one on your ID and ask again").
    - verifying a person whose folder lacks a `document` or a `selfie` object → `documents_missing` (the re-check after a rename can't be approved before new documents arrive)

    It no longer refuses while documents remain: the decision is recorded first and the files are deleted after. On success it:
    - sets `state`, `decided_at = now()` and `decided_by`; for a person also `legal_name` (as checked) and `adult_confirmed`; on reject, `rejected_by = 'moderator'` and `reject_reason`. `documents_deleted_at` stays null until the files are gone.
    - on verify, sets the profile badge (under `set_config('gigvanta.verification_write','on',true)`): `verification = kind`, and `verified_company_name = company_name` for a company
    - inserts a notification of kind `verification`: title "Verification approved" with body `Your account now shows the "Verified company" badge.` / `"Verified person"`, or title "Verification not approved" with body `<reason>`
    - writes a `moderation_log` row
  - `public.mod_documents_deleted(p_user uuid) returns void` (moderators only): sets `documents_deleted_at = now()` when the folder is empty and the row is decided; raises hint `documents_remain` when objects are left. The page calls it after deleting the files.
  - `private.verification_housekeeping() returns jsonb`: pending requests older than 30 days → `rejected`, `rejected_by='expired'`, `decided_at = now()`, plus a notification "Verification request expired" (body: "Nobody reviewed your documents within 30 days, so we deleted them. You can ask again."); and `documents_deleted_at = now()` on decided rows whose folder is now empty. Returns `{expired, marked}`.
  - `public.verification_expire_stale() returns int` (service_role only): runs `private.verification_housekeeping()` and returns the number expired (for the backup script).
  - `private.purge_id_documents_http() returns int`: up to 500 due names per run, one `net.http_delete` each (`<gigvanta_storage_url>/object/id-documents/<name>`, headers `apikey` and `Authorization: Bearer <gigvanta_service_key>`); returns the number of requests queued.
  - `export_my_data` is recreated from its latest definition with one more key, `verification`: the own row without `decided_by`.
  - `delete_my_account` deletes `auth.users`. Check whether `storage.objects.owner` (or `owner_id`) still has a foreign key to `auth.users` in the pinned storage-api version (`select conname from pg_constraint where conrelid = 'storage.objects'::regclass and confrelid = 'auth.users'::regclass`). If it does, recreate `delete_my_account` from its **latest** definition so that, just before the user row is deleted, it sets `owner` (and `owner_id`, if present) to null on the caller's `id-documents` objects. Either way the files stay until the clean-up deletes them ("user no longer exists" rule, within a day). The web removes its own unsent files first when it can (Task 27); 1.1 desktop users can't, and must still be able to delete their account.
  - Grants, written out:
    ```
    revoke all on function public.mod_verification_queue(), public.mod_open_document(uuid),
      public.mod_decide_verification(uuid, text, text, text, boolean), public.mod_documents_deleted(uuid)
      from public, anon, authenticated;
    grant execute on function public.mod_verification_queue(), public.mod_open_document(uuid),
      public.mod_decide_verification(uuid, text, text, text, boolean), public.mod_documents_deleted(uuid)
      to authenticated;
    revoke all on function public.verification_expire_stale(), public.verification_documents_to_purge()
      from public, anon, authenticated;
    grant execute on function public.verification_expire_stale(), public.verification_documents_to_purge()
      to service_role;
    revoke all on function private.id_documents_due(), private.verification_housekeeping(),
      private.purge_id_documents_http() from public, anon, authenticated;
    ```
    (`export_my_data` and `delete_my_account` keep the grants of their latest definitions, repeated after the `create or replace`.)
  - `supabase/tools/purge_id_documents.py` (stdlib only), with env `SUPABASE_URL` and `SUPABASE_SERVICE_KEY`:
    1. call `rpc/verification_expire_stale`
    2. call `rpc/verification_documents_to_purge`
    3. `DELETE /storage/v1/object/id-documents` with `{"prefixes": [...]}` in batches of 100
    4. print counts only, never names

    It exits non-zero on any HTTP error.
  - `.github/workflows/id-documents.yml`, "Delete old ID documents (backup)": `schedule: cron '47 4 * * *'` (after the database job) and `workflow_dispatch`. It runs the script with `vars.SUPABASE_URL || <default URL as in pages.yml>` and `secrets.SUPABASE_SERVICE_KEY`, as described above when the secret is empty.

- [ ] **Step 1: Write the failing tests** (in `test_verification.py`):
  - `test_moderator_approves_person_then_documents_are_deleted`:
    1. A person request is pending with 2 files.
    2. `mod_open_document` as the moderator writes a `view` row to `mod_log`.
    3. `verify` with `p_adult_confirmed=true, p_legal_name='Jana Testová'` gives `'verified'` while the files are still there.
    4. `mod_documents_deleted` now gives hint `documents_remain`. The moderator deletes both files through Storage, then `mod_documents_deleted` succeeds and the own row has `documents_deleted_at` set.
    5. `public_jobs` for the person's job shows `employer_verification == 'person'`.
    6. The person has one notification of kind `verification`.
    7. `mod_log` has the decision row.
    8. `objects('<uid>/') == []`.
  - `test_failed_decision_keeps_the_documents`: a reject without a reason gives `reason_needed`, and both files are still there; the row is still `pending`.
  - `test_person_name_must_match_the_account`: `verify` with `p_legal_name='Jiná Osoba'` for an account named "Jana Testová" gives `name_mismatch`; `'jana  testová'` is accepted.
  - `test_company_verification_shows_the_company_name`: a verified company's job shows `employer_company_name == 'Firma Test s.r.o.'`. That remains true when the employer's profile is private, for signed-in readers.
  - `test_reject_needs_a_reason_and_is_seen_by_the_employer`: `reason_needed` without one. With "Fotka je rozmazaná", the own row has `state == 'rejected'` and `reject_reason == 'Fotka je rozmazaná'`.
  - `test_moderator_cannot_decide_own_verification`: hint `own_case` for deciding and for `mod_open_document`. Their own row isn't in their queue.
  - `test_decided_request_cannot_be_decided_again`: hint `not_pending`.
  - `test_changing_company_details_after_verification_goes_back_to_pending`: a new IČO brings `pending`, and `profiles.verification` is null.
  - `test_verified_person_renaming_is_checked_again_with_new_documents`: a verified person (documents deleted) PATCHes `private_details.full_name` to "Jiné Jméno". The row is `pending` with `name_changed_from == 'Jana Testová'` and the badge is gone. The queue shows `waiting_for_documents == true`, and `verify` gives `documents_missing`. The person can upload `document.jpg` and `selfie.png` again (allowed while pending after a rename). Then `verify` with `p_legal_name='Jiné Jméno'` gives `'verified'`.
  - `test_rename_only_counts_when_the_name_changes` (from Task 25's list).
  - `test_fresh_upload_waiting_to_be_sent_is_not_purged`: an employer uploads `document.jpg` and sends no request. `verification_documents_to_purge()` doesn't list it. After backdating the object's `created_at` by 25 h, it does.
  - `test_stale_requests_expire_and_documents_are_purged`: backdate `requested_at` and the objects' `created_at` by 31 days with the service key through `_db_scalar`-style SQL in the dev container (as `test_backend.py` does). Run the script with the local env. The row is `rejected` with `rejected_by='expired'`, `documents_deleted_at` is set after a second housekeeping run, and `objects('<uid>/') == []`.
  - `test_database_job_deletes_files_through_storage` (skipped with a reason when `pg_cron`/`pg_net` aren't available locally): put the local service key and `http://<storage container>:5000` into Vault, backdate as above, call `select private.verification_housekeeping(); select private.purge_id_documents_http();` through `_db_scalar`, wait up to 10 s for `net._http_response`, and `objects('<uid>/') == []`. Also `select count(*) from cron.job where jobname = 'gigvanta-id-documents'` is 1.
  - `test_watchdog_counts_overdue_documents`: an object backdated 32 days with no clean-up run makes `mod_verification_queue().overdue_documents >= 1`.
  - `test_delete_account_with_pending_documents`: upload both files, request (pending), `rpc/delete_my_account` with the password gives `'deleted'`. The objects are still listed; after backdating them 25 h and running the script, `objects('<uid>/') == []`.
  - `test_new_functions_are_locked_down`: every `rpc/mod_*` with the anon key gives 401/403; `rpc/verification_expire_stale` and `rpc/verification_documents_to_purge` as an authenticated user give 401/403/404, never 200; `has_function_privilege('authenticated', 'private.can_upload_id(uuid)', 'execute')` is true.
  - `test_export_includes_verification_without_moderator_id`: `rpc/export_my_data` has a `verification` key with no `decided_by`.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement** the migration, script and workflow. Check that the 1.0/1.1 app tolerates the new notification kind: read `src/services/NotificationsService.cpp` and `src/online/SyncEngine.cpp`, and confirm an unknown `kind` is stored and shown with the server's title and body. If it is not, report it before continuing.
- [ ] **Step 4: Run** `python -m pytest -q supabase/tests`. Expected: all PASS. Also `python3 -c "import yaml;yaml.safe_load(open('.github/workflows/id-documents.yml'))"`.
- [ ] **Step 5: Commit** "Server: moderator decisions, automatic deletion of ID documents".

### Task 27: Web: verification screen and real badges

**Files:**
- Create: `website/js/api/verification.js`, `website/js/screens/verification.js`
- Modify: `website/js/api/http.js` (storage functions), `website/js/ui/badges.js` (no change in signature), `website/js/screens/myJobs.js` (status line plus the link to `#/verification`), `website/js/screens/settings.js` (the Verification section for employers; delete account removes own documents first), `website/js/api/account.js`, `website/js/core/refusals.js`, `website/js/core/validate.js` (`website`: `^https?://`), `website/js/core/notifText.js` (the `verification` kind), both i18n files (`verify.*`, `refusal.*`, `notif.verification.*`, `privacy.ids.*`), the FAQ in `home.js` (the "How do I know who an employer is?" answer), `website/js/screens/privacy.js` (the ID-documents section)
- Create: `website/js/core/fileCheck.js`
- Test: `tests/web/e2e/verification.spec.mjs`, `tests/web/unit/notifText.test.mjs`, `tests/web/unit/validate.test.mjs`, `tests/web/unit/fileCheck.test.mjs`

**Interfaces:**
- Produces in `http.js`:
  - `storageUpload(bucket, path, file: Blob, contentType) -> Promise<void>`: `POST /storage/v1/object/<bucket>/<path>` with the `Content-Type` the caller checked (never `file.type` unchecked) and no `x-upsert`
  - `storageSign(bucket, path, expiresIn=60) -> Promise<string>`
  - `storageFetch(signedPath) -> Promise<ArrayBuffer>`: returns bytes, never a Blob typed by the server's `Content-Type` (that type comes from whatever the uploader declared)
  - `storageRemove(bucket, paths: string[]) -> Promise<void>`
- Produces `website/js/core/fileCheck.js` (pure, used on upload and on viewing): `sniffType(bytes: Uint8Array) -> 'image/jpeg'|'image/png'|'application/pdf'|null` from the magic bytes only (`FF D8 FF`, `89 50 4E 47 0D 0A 1A 0A`, `%PDF-`). Anything else, including HTML and SVG, is `null`.
- Produces `verification.js`:
  - `myVerification() -> Promise<EmployerVerification|null>`
  - `requestVerification({kind, companyName?, ico?, businessEmail?, website?, legalName?}) -> Promise<string>`
  - `uploadDocument(slot: 'document'|'document-back'|'selfie', file: File) -> Promise<void>`: the client checks size (8 MB or less) and the type with `sniffType` on the first bytes (the extension and `file.type` are not trusted), then uploads as `<slot>.<jpg|png|pdf>` with the sniffed type. If the slot already holds a file (any extension), it deletes that first, so a wrong photo can be replaced before sending (the storage policies allow select and delete on the own folder while it is open, Task 25).
  - `myDocuments() -> Promise<string[]>`: the slots already uploaded (own folder listing, allowed while the folder is open).
  - `removeOwnDocuments() -> Promise<'removed'|'locked'>`: deletes the own folder's files while the folder is open. While a request is `pending` the policies refuse it (`locked`); those files go through the moderator's decision or the clean-up job.
- Screen `#/verification` (employers):
  - The choice is "A company" or "A private person".
  - Company fields: "Company name", "IČO" (checked with `validate.ico`), "Business email (optional)" and "Website (optional)".
  - Person: "Your legal name" (filled from the account's full name, read-only, with "To use another name, change it in Settings first": the moderator must find the same name on the ID, `name_mismatch`) and the notice, shown before any file input is enabled. The person must tick "I understand" to enable the uploads ("Photo of your ID", "Back of your ID (optional)", "Selfie holding your ID"). Each uploaded slot shows "Uploaded" with "Replace" until the request is sent. The notice reads: "Your ID photo and selfie go to a private store. Until you send them, only you can open or remove them. Once sent, only Gigvanta's moderators can open them, through links that expire after a minute, and each time a moderator opens them it is recorded. They are never public and never shown to other users. We delete them as soon as a moderator decides, or after 30 days if nobody has. If you delete your account while they're waiting, we delete them within a day. We keep only the result: verified or not, the date, that a moderator checked, your legal name as checked and that you're 18 or over."
  - Status texts: unverified "Not verified"; pending "Waiting for a moderator"; verified "Verified company · <name>" / "Verified person"; rejected "Not approved: <reason>"; expired "Nobody reviewed your documents within 30 days, so we deleted them. You can ask again."; name changed (pending with `name_changed_from`) "You changed your name, so a moderator has to check it again. Upload a photo of your ID and a new selfie." with the upload inputs enabled.
  - Company "Website (optional)" must start with `http://` or `https://` (`validate.website`, matching the server's check): "Enter the full address, starting with https://".
  - English wording for the new refusal hints:
    - `not_moderator` "Only Gigvanta moderators can do this."
    - `own_case` "You can't decide on your own verification or on reports about you. Another moderator has to."
    - `not_pending` "Someone already decided on this request. Refresh the list."
    - `reason_needed` "Write a reason the employer will see." (for person approval: "Confirm the person is 18 or over and enter their legal name as checked.")
    - `documents_missing` "Upload a photo of your ID and a selfie holding it first."
    - `documents_remain` "The decision is saved, but the documents couldn't be deleted yet. They'll be deleted automatically within a day."
    - `bad_ico` "That IČO isn't valid. It has 8 digits; check it in the business register."
    - `under_18` "You need to be 18 or over to be verified as a private person."
    - `not_employer` "Only employer accounts can be verified."
    - `name_mismatch` "The legal name must match the name on the account. Reject with a reason if the ID shows another name."
    - File errors: "Use a JPEG, PNG or PDF file up to 8 MB."
- Notifications: `notificationText` gains the `verification` kind, parsed from the exact strings in Task 26's migration: "Verification approved" → `notif.verification.approved` (body names the badge, "Verified company"/"Verified person", translated), "Verification not approved" → `notif.verification.notApproved` (body: the moderator's reason, shown as written), "Verification request expired" → `notif.verification.expired`. All link to `#/verification`. Both i18n files get the six `title`/`body` keys.
- Privacy page (`#/privacy`, Task 10) gains "ID documents for verification": what is uploaded (ID photo, optional back, selfie), who can open it (the uploader until sending, then only Gigvanta's moderators, every opening logged), deletion on decision or within 30 days, within a day after account deletion, what is kept (outcome, date, legal name as checked, 18+ confirmed; the deciding moderator is recorded but not shown to you), and the moderation log. The FAQ answer "How do I know who an employer is?" now explains the badges.
- Settings → Delete account: for employers, `removeOwnDocuments()` runs first; `locked` adds the line "Your ID documents are waiting for a moderator; we delete them within a day after your account is deleted." to the confirm dialog.
- Badges now come from data: `job.employer_verification` and `employer_company_name` on cards and job pages, `profile.verification` and `verified_company_name` on profiles and the chat header. The safety tip on Apply shows only when the employer is not verified.

- [ ] **Step 1: Write the failing tests** in `verification.spec.mjs`:
  - `company request shows waiting`: an employer enters IČO `25596642` and sees the `bad_ico` text. With `25596641`, the status is "Waiting for a moderator".
  - `person upload is blocked until the notice is accepted`: the file inputs are disabled until "I understand" is ticked. A `.gif` is refused with the file text, and so is an HTML file renamed `photo.jpg` with type `image/jpeg` (magic bytes), with no request to `/storage/v1`.
  - `wrong photo can be replaced before sending`: upload `document.jpg`, press "Replace" and upload a PNG; the folder (API) holds only `document.png`.
  - `fileCheck.test.mjs`: `sniffType` gives `image/jpeg`, `image/png` and `application/pdf` for real headers, and `null` for `<html>`, `<svg`, `GIF89a` and an empty array.
  - `notifText.test.mjs` gains the three `verification` cases (en and cs title/body, `href === '#/verification'`), using the exact strings from Task 26's migration.
  - `validate.test.mjs`: `website('https://firma.cz') === null`, `website('javascript:alert(1)')` and `website('firma.cz')` give an error.
  - `verified employer's job hides the safety tip`: with the employer verified through the service key (set the row and the profile directly with the service key in the fixture), a worker's Apply dialog has no safety tip and the card shows "Verified company · Firma Test s.r.o.".
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: verification requests and real badges".

### Task 28: Web: moderator page and spec journey 2

**Files:**
- Create: `website/js/api/moderation.js`, `website/js/screens/moderation.js`
- Modify: `website/js/core/store.js` (`isModerator` from `rpc/am_i_moderator`), `website/js/ui/shell.js` (the Moderation link)
- Test: `tests/web/e2e/journey-verify.spec.mjs`, `tests/web/e2e/moderation.spec.mjs`

**Interfaces:**
- Produces `moderation.js`:
  - `verificationQueue() -> Promise<{requests, overdueDocuments}>`
  - `openDocuments(userId) -> Promise<{name, kind: 'image'|'pdf', url}[]>`: calls `rpc/mod_open_document` first (so the look is logged; a refusal stops here), then for each object signs for 60 s and fetches the bytes with `storageFetch`. It checks the magic bytes with `sniffType` and builds the Blob with that explicit type only (`image/jpeg`, `image/png` or `application/pdf`); anything else is refused with "This file isn't a JPEG, PNG or PDF, so it isn't shown." and never turned into a URL. A blob URL runs with the site's origin, so the type must never come from the uploader (no `text/html`, no `image/svg+xml`). The caller revokes the URLs on leaving.
  - Images are shown only through `<img>`. PDFs are offered as a download link (`a.download = '<slot>.pdf'`, `rel="noopener noreferrer"`), never opened as a page on the site's origin.
  - `decideVerification(userId, decision, {reason, legalName, adultConfirmed}) -> Promise<{state, documentsDeleted: boolean}>`: calls `rpc/mod_decide_verification` **first**. If that is refused (`not_pending`, `reason_needed`, `name_mismatch`, `documents_missing`, network), nothing is deleted and the error is shown. On success it deletes the user's files with `storageRemove`, then calls `rpc/mod_documents_deleted`. If either of those fails, the decision stands and the card shows the `documents_remain` text (the clean-up job deletes them within a day).
  - `reportQueue()`
  - `resolveReport(kind, id, decision, note)`
  - `recentLog()`
- Screen `#/moderation`, with tabs "Verifications", "Reports" and "Log":
  - A warning at the top when `overdueDocuments > 0`: "<n> ID files are past their deletion date. The automatic clean-up may have stopped; tell the site owner." (`mod.overdue`, plural).
  - A verification card shows the account name, full name, year of birth and "Member since". The documents load only when the moderator presses "Show documents" (this is what is logged). For a company it shows the IČO, a link "Check in ARES" to `https://ares.gov.cz/ekonomicke-subjekty?ico=<ico>`, and the website as text plus a link with `rel="noopener noreferrer"` only when it starts with `http://` or `https://`. Controls: "Legal name as checked" (prefilled with the account's full name), "18 or over confirmed", "Approve", and "Reject" with a reason. A person still `waiting_for_documents` (re-check after a rename) shows "Waiting for new documents" and Approve is disabled.
  - A report card shows the kind, the reporters count, the reasons and the content, with "Restore" and "Uphold". It also covers the kept copies of deleted accounts' content, as the queue returns them.
  - `own_case` rows are shown with the buttons disabled and the `own_case` text.
  - No polling here, just a "Refresh" button.

- [ ] **Step 1: Write the failing tests.**
  - `journey-verify.spec.mjs`, test **`verification request → moderator approves → badge shows`**:
    1. API: a private-person employer "Jana Testová" (age 30) posts a job; a second user is made a moderator.
    2. Person context: on `#/verification`, choose "A private person", enter the legal name, tick "I understand", upload `document.jpg` and `selfie.png` (made in the fixture from small valid image bytes) and submit. The status is "Waiting for a moderator".
    3. Moderator context: `#/moderation` lists Jana. "Show documents" shows 2 images whose `src` starts with `blob:`. Tick "18 or over confirmed" (the legal name is prefilled) and press "Approve". The row disappears, and the Log tab shows the decision and an "opened" row before it.
    4. `storageListApi('id-documents', '<uid>/')` is `[]`.
    5. A signed-out context: `#/job/<id>` shows "Verified person", and `#/jobs` shows the badge on the card.
    6. Person context (created with the `clock` option, so `page.clock.install()` ran before its first `page.goto` in step 2): `page.clock.fastForward('01:01')`, then the bell shows at least 1 unread, and `#/notifications` shows "Verification approved" in the context's language (`notif.verification.approved.title`).
  - `moderation.spec.mjs`, test `moderator restores a job hidden by reports`: 3 workers report a job (API), so it is gone from `#/jobs`. The moderator restores it under Reports, and it's back in `#/jobs`.
  - `moderation.spec.mjs`, test `a refused decision deletes nothing`: with a pending person request, route `rpc/mod_decide_verification` to fulfil `403 {"hint":"not_pending"}`. Press "Approve": the `refusal.not_pending` text shows, no `DELETE /storage/v1/object/id-documents` request is sent, and `storageListApi` still lists both files.
  - `moderation.spec.mjs`, test `a disguised file is not shown`: upload (API, as the person) an HTML file named `document.jpg` with `Content-Type: image/jpeg`. "Show documents" shows the "isn't a JPEG, PNG or PDF" text, no `img` or link for it, and no page error.
  - `moderation.spec.mjs`, test `moderator can't decide own case`: the moderator's own post reported 3 times shows disabled buttons and the `own_case` text. A plain user going to `#/moderation` sees "page not found".
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `#/verification` and `#/moderation` to `SCREENS_TO_CHECK`.
- [ ] **Step 4: Run** the whole suite, `node --test tests/web/unit/ && (cd tests/web && npx playwright test) && python -m pytest -q supabase/tests`. Expected: all PASS.
- [ ] **Step 5: Commit** "Website: moderator page and the verification journey".

**M4 ship check:** the owner gates are met (GDPR check, first moderators, Vault secrets and the `cron.job` row in production); everything is green. The migrations reach production on the merge to main and are safe for the 1.0 and 1.1 apps (Task 25 Step 4).

---

## Milestone M5: badges and own status in the desktop app (next release after 1.1.0)

### Task 29: Desktop: sync the badge fields, show badges and the employer's own status

**Files:**
- Modify: `src/database/Migrations.cpp` (`kSchemaV15`: the users/profile table gains `verification TEXT`, `verified_company_name TEXT`; the jobs cache gains `employer_verification TEXT`, `employer_company_name TEXT`; a new table `own_verification(user_id PRIMARY KEY, kind, state, company_name, reject_reason, rejected_by, updated_at)`)
- Modify: `src/online/SyncEngine.cpp` (map the new profile and public_jobs columns; pull own `employer_verifications` with an explicit column list, `select=user_id,kind,state,company_name,reject_reason,rejected_by,name_changed_from,updated_at&user_id=eq.<me>`, because the table has column-level grants without `decided_by` and `select=*` answers 403 (42501); tolerate a 404 (missing table), a 400 (unknown column) or a 403 on older or newer servers by keeping the last known status), `src/models/Job.h` and `User.h` with their list models (roles `verification`, `companyName`), `src/services/NotificationsService.cpp` (kind `verification` opens Settings)
- Create: `qml/components/VerificationBadge.qml` (texts "Verified company · <name>", "Verified person", "Not verified yet" with the one-line explanation, as on the web)
- Modify: `qml/components/JobCard.qml`, `qml/pages/JobDetail.qml`, `qml/pages/UserProfile.qml`, `qml/pages/Messages.qml` (thread header), `qml/components/ApplyDialog.qml` (the safety tip when not verified), `qml/pages/Settings.qml` and `qml/pages/MyJobs.qml` (own status plus "Request on the website", which opens `<MW_WEBSITE_URL>#/verification`), `qml/components/AccountDialog.qml` (privacy text: "only Gigvanta's moderators" instead of "only the operator", ID documents deleted on decision or within 30 days, and a link to `<MW_WEBSITE_URL>#/privacy`)
- Test: `tests/tst_online.cpp` (new cases), `tests/tst_workflow.cpp` if the local schema test lives there

**Interfaces:**
- Consumes: the server fields from Tasks 25–26.

- [ ] **Step 1: Write the failing tests.** `tst_online`:
  - `pullsVerificationFields`: a job by an employer verified through the service key arrives with `employer_verification == "company"` and the company name.
  - `ownVerificationStatusSyncs`: the employer's own `pending` row is in `own_verification`, and the request URL names its columns (no `select=*`).
  - `oldServerWithoutVerificationStillSyncs`: the profile JSON has no new keys and nothing fails.
  - The local migration test: a V14 database upgrades to V15 and keeps its rows.
- [ ] **Step 2: Run** `cmake --build build && ctest --test-dir build --output-on-failure` (the online cases with the stack env as in release.yml). Expected: the new cases FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the same commands. Expected: PASS. Screenshot the job page and Settings under Xvfb as in earlier audits, for the report.
- [ ] **Step 5: Commit** "App: verified badges and the employer's own verification status".

---

## Open owner items (not for the builder to decide)

1. **Email sending (blocks opening sign-up, not the M1 merge):** set up custom SMTP in Supabase. Keep Confirm email on, which it already is in production. Add `https://ng01gamer.github.io/Gigvanta/` (or the custom domain, item 12) to Site URL and the redirect URLs; this part **is** needed before M1 merges. Use email templates with `{{ .Token }}` for recovery. When SMTP works, tell the builder, who sets `SIGNUP_OPEN = true` (M1 gate).
2. **Czech tone:** the plan uses vykání (polite "vy") everywhere because parents and employers read the site too. The owner may prefer tykání for young people's screens.
3. **The "Working at 15–17" guide** must be checked by someone qualified, or with the Labour Office, before launch (the page says so too).
4. **GDPR check** before M4 is merged, of: the ID-document handling (bucket, deletion on decision, within 30 days and within a day after account deletion, the logged openings, the export and deletion changes), the upload notice (Task 27), and both privacy texts: the website's `#/privacy` page (Task 10, with Task 27's ID section) and the desktop app's AccountDialog text (Task 29). Note for the check: the 1.1 desktop app keeps the old "only the operator" wording until M5 ships, while moderators can already read kept content from M4 on. The `#/privacy` page itself goes live with M1 and should be read before sign-up opens. Later option: Bank iD.
5. **First moderators:** who they are. The owner adds them with SQL (Task 23 README).
6. **Clean-up secrets in Supabase Vault** (Task 26), before M4 merges: in the SQL editor, `select vault.create_secret('<service key>', 'gigvanta_service_key');` and `select vault.create_secret('https://<project>.supabase.co/storage/v1', 'gigvanta_storage_url');`, and check that `pg_cron` and `pg_net` are enabled (Database → Extensions). The daily database job then deletes ID files without GitHub. Optional: the `SUPABASE_SERVICE_KEY` repository secret for the backup workflow. If the service key is rotated, update the Vault secret too; the moderator page warns when files are overdue.
7. **Push main (the safety work) and tag v1.1.0** before M1 ships. The download section works either way (Task 11).
8. **Pages deploys after tests** (Task 1 changes pages.yml): the website now publishes only after "Website tests" passes on main. Confirm this is wanted.
9. **The repository address:** the site lives at `…github.io/Gigvanta/`. Shared links that use the old `/microwork/` address need the owner's choice (a redirect stub or the custom domain gigvanta.eu). A redirect stub would share the site's origin (item 12), so it must be plain HTML with no script (a `<meta http-equiv="refresh">` and a link). Without script it can't carry the `#job-…` part over, so old job links land on the front page; the custom domain avoids both problems.
10. **Search scale:** Find work loads up to 1000 open jobs and filters in the browser, to match the app's accent-insensitive search. Past about 1000 open jobs, a server search function is needed (a later design).
11. **Notification text:** the web translates notifications by reading the server's English text. A structured `facts` column on notifications would be sturdier (a later server change).
12. **The site's own domain (decide before M1 merges):** every GitHub Pages project on the `ng01gamer` account shares the browser origin `https://ng01gamer.github.io`, so any of them could read the signed-in session (`gv.session`, which holds the refresh token) and chat drafts. Either move the site to gigvanta.eu (Settings → Pages → Custom domain, plus Site URL and redirect URLs in Supabase) before sign-in ships, or confirm that no other Pages project is or will be published on that account until it moves, and accept the risk in writing. The M1 gate needs one of the two.
13. **Application spam:** applications have no rate limit (SC §11.10), and browser sign-up makes mass applying easier. Choose whether to add an `application` rate-limit kind (for example 30 a day for new accounts and 100 for established ones) in a new additive migration (M4, `20261214000300_application_limits.sql`, using `private.rate_limit('application')` in an insert trigger on `applications`, with a pytest case and a check that the 1.0/1.1 apps show a 429 on apply as a normal error). The builder does this only on the owner's yes.
14. **CAPTCHA on sign-up:** minors use the platform, and browser sign-up opens it to bots. GoTrue supports Cloudflare Turnstile or hCaptcha (Authentication → Bot and Abuse Protection). If the owner turns it on, the sign-up and sign-in forms need the widget, and the CSP needs the provider's origins in `script-src`, `frame-src` and `connect-src` (a later task; it also changes the "no third-party script" rule). The owner chooses yes or no before sign-up opens.

### Owner answers (2026-12-07)

- Item 2: **vykání everywhere** (decided).
- Item 12: the site stays on `ng01gamer.github.io/Gigvanta/` for now; the owner will add a custom domain later and accepts that no other GitHub Pages site may be published on the `ng01gamer` account until then. Keep everything domain-independent (relative URLs, the website address read from one place) so the move is a settings change.
- Item 13: **yes**, add the application rate limit (30 a day for new accounts, 100 for established ones) in M4 as outlined.
- Item 14: the owner already chose **Cloudflare Turnstile** (see `docs/superpowers/plans/2026-12-07-turnstile-bot-check.md`; the desktop app and `website/check.html` support it, it is still off in Supabase). The web sign-up, sign-in and password-reset forms must therefore render the Turnstile widget (site key from the same `gigvanta:turnstile-site-key` meta that `check.html` uses, defaulting to `0x4AAAAAAGj-uq3ev_WnPgAk`) and send `gotrue_meta_security.captcha_token`, with `https://challenges.cloudflare.com` added to `script-src`, `frame-src` and `connect-src` only. This belongs to Task 7 (M1). Tests use Cloudflare's test keys and stub the widget.

## Summary of milestones

| Milestone | Tasks | Server change | Ships when |
|---|---|---|---|
| M1 web foundation, Find work, Job detail, read-only profiles, accounts, front page, guide, privacy, downloads | 1–12 (12) | none (pages.yml and a new web.yml) | suite green + redirect URLs set + origin decision (item 12); sign-up opens later with SMTP (`SIGNUP_OPEN`) |
| M2 worker screens | 13–19 (7) | none | suite green |
| M3 employer screens (+ spec journey 1) | 20–22 (3) | none | suite green |
| M4 verification and moderators (+ spec journey 2) | 23–28 (6) | 3 additive migrations (a 4th only if owner item 13 is yes), local Storage, daily clean-up in the database plus a backup workflow | suite + pytest green, GDPR check, moderators, Vault secrets |
| M5 desktop badges and own status | 29 (1) | none | next app release after 1.1.0 |
