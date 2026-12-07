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
- Strict CSP meta tag (Task 2). It allows no inline script or style, and Trusted Types are required.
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
2. **Landing from an email link** (production has Confirm email on). GoTrue sends people back to the Site URL with `#access_token=…&refresh_token=…&type=signup`, or with `#error=…&error_code=…`. The router must sign the person in (or explain the error), clean the URL and never show "page not found". Test in Task 4 (unit) and Task 7 (`confirm link signs in`).
3. **Refusals without a readable reason**: a 403 with body `[]` on a new conversation, the 500 "Database error saving new user" on sign-up, a 429, the network going down, and an expired session. Each one shows a human sentence and never raw JSON or a code. Tests in Task 6 (unit) and Task 16 (`refused new chat asks contact_check for the reason`).
4. **Long Czech text and long user strings at 360 px.** A 200-character title, a 100-character name with no spaces and Czech labels must not cause sideways scrolling or hidden buttons. Test in Task 12 (`no sideways scroll`, run with the Czech locale and long seed strings).
5. **Typed text lost on refusal or sign-out.** A message refused by a rate limit or safety rule, or a cover message whose send fails, stays in its box. A chat draft survives a reload (`sessionStorage['gv.draft.<conversationId>']`). Tests in Task 16 (`refused message stays in the composer`) and Task 8 (`failed apply keeps the cover message`).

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
  js/screens/{home,guide,findWork,jobDetail,signIn,signUp,forgot}.js                        (M1)
  js/screens/{applications,saved,messages,notifications,profile,userProfile,settings,feed}.js (M2)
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

`fixtures.mjs` exports `test` (extends Playwright `test`) with an automatic fixture that fails the test on any `console.error`, `pageerror` or `securitypolicyviolation` event (collected via `page.addInitScript`). It also exports these helpers, which call the local stack over HTTP:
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
- Auth fragments: a hash that contains `access_token=`, `error_description=` or `message=` goes to `auth.consumeAuthFragment()` before routing, then gets replaced with `#/` (or `#/settings` for `type=email_change`).
- Guards: signed out on a guarded route → `#/sign-in?next=<original hash>`. Wrong role → an inline "This page is for employers" / "for people looking for work" notice with a link to `#/jobs`. Not a moderator → "page not found".
- On each route change: set `document.title` to `<screen title> · Gigvanta`, move focus to the screen's `h1` (`tabindex="-1"`) unless the user has already moved focus, remember and restore the scroll position on Back, and drop answers that arrive after the route has changed (generation counter).

### i18n key scheme

- Flat dotted keys `<area>.<item>[.<variant>]`, camelCase items. Areas: `app`, `nav`, `home`, `guide`, `download`, `auth`, `jobs`, `job`, `apply`, `app_status`, `applications`, `saved`, `msg`, `safety`, `notif`, `profile`, `review`, `report`, `block`, `feed`, `settings`, `post_job`, `my_jobs`, `applicants`, `verify`, `mod`, `refusal`, `error`, `form`, `category`, `district`, `duration`, `experience`, `time`, `pay`.
- Families keyed by stored values: `category.<slug>` (slugs from UI §3: `tutoring`, `programming`, `graphic-design`, `pet-sitting`, `gardening`, `photography`, `event-assistance`, `retail-assistance`, `social-media`, `freelancing`, `household-assistance`). Also `duration.<hours|day|days|ongoing>`, `experience.<none|some|experienced>`, `app_status.<pending|accepted|in_progress|completed|rejected|withdrawn>`, `refusal.<hint>`, and `notif.<kind>.<variant>.title|body`.
- Placeholders are `{name}`. Plurals are objects with `one`/`few`/`many`/`other` (cs) or `one`/`other` (en), chosen by `Intl.PluralRules`. Every plural object has `other`.
- A missing key returns the key itself and logs a `console.warn`. The parity test is what catches it.
- Long-form guide and FAQ text are arrays of paragraph strings (`guide.hours.body: ["…", "…"]`), rendered as `<p>`s.

### Refusal → text

`errorMessage(err, ctx) -> {key, params}`, where `ctx` is one of `message|conversation|contact|job|post|comment|review|application|save|report|profile|account|auth|verification|moderation|generic`. The rules are checked in this order:

1. `err.status === 0` → `error.network` ("Can't reach Gigvanta. Check your internet connection.")
2. `err.status === 401` → `error.session` ("Your session has ended. Sign in again.")
3. `err.status === 429`: if `ctx === 'contact'` → `refusal.contact_rate_limit`, otherwise → `refusal.rate_limit` ("You're sending a lot in a short time. Wait a little and try again.").
4. `err.hint` in `minor_contact, minor_reply_needed, restricted, job_hidden, job_hidden_locked, repost, blocked` (plus M4: `not_moderator, own_case, not_pending, reason_needed, documents_missing, documents_remain, bad_ico, under_18, not_employer`) → `refusal.<hint>`. `id_fixed` → `error.generic` ("Couldn't save. Please try again.").
5. Message patterns: `/minimum age of (\d+)/` → `refusal.under_min_age {age}`. `/pay can't go down/` → `refusal.pay_locked`. `/no longer accepting applications/` → `apply.closed`. `/already in use/` → `error.generic`. Auth ctx: `/Invalid login/` → `auth.err.badLogin`, `/already (been )?registered|email_exists/` → `auth.err.exists`, `/Email not confirmed/` → `auth.err.notConfirmed`, `/Password should be/` → `auth.err.shortPassword`, `/reauthentication_needed/` → `auth.err.reauth`.
6. `err.status === 409` with `ctx` in `application|review|report` → `<ctx>.already` (already applied, reviewed or reported).
7. `err.status >= 500` with `ctx === 'auth'` → `auth.err.createFailed`.
8. Otherwise → `error.<ctx>` (the per-table fallbacks in SC §5, ending in `error.generic`).

English wording for every `refusal.*` key is in SC §5 and UI §7. M4 hints use the wording in Task 27.

### Notifications text

`notificationText(n, facts) -> {title, body, href}`. Here `n` is the server row, and `facts` is `{actorName?: string, jobTitle?: string}`. Actor names come from `profiles?id=in.(…)&select=id,display_name`; a missing actor gives `"Former member"` / `"Bývalý člen"`. Job titles come from `jobs?id=in.(…)&select=id,title`. When the job is gone or hidden, the title is parsed from the first `"…"` in the English body. The variant comes from the English server title (for example `Application accepted` → `accepted`; see SC §6 and UI §5.15). The pay, age, rating and report outcome are parsed from the English body with patterns written from the exact strings in the latest migration that inserts each kind (`grep -n "insert into public.notifications" supabase/migrations/*.sql`; the later file wins). **If anything can't be parsed, return the server's own title and body unchanged** (English, but correct). Targets: application kinds, `job`, `job_closed` and `job_hidden` → `#/job/<link_id>` (or `#/my-jobs/<link_id>` for the employer). `job_removed` → `#/applications`. `message` → `#/messages/<link_id>`. `comment` → `#/community/<link_id>`. `review` → `#/me`. `verification` (M4) → `#/verification`. `account_restricted` and `report_reviewed` → no link.

### Journeys (Playwright)

| file | test name | milestone |
|---|---|---|
| `e2e/language.spec.mjs` | `czech browser gets czech and the switch is remembered` | M1 |
| `e2e/links.spec.mjs` | `old share links open the job and profile pages` | M1 |
| `e2e/public.spec.mjs` | `front page, guide and find work work signed out` | M1 |
| `e2e/download.spec.mjs` | `download buttons show the real version of each file` / `before 1.1.0 they fall back to the releases page` | M1 |
| `e2e/auth.spec.mjs` | `worker signs up, signs out and signs in` / `confirm link signs in` / `under-15 can't sign up` | M1 |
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

Ships on its own: the public site becomes the browser version for finding and applying. Gate before merging M1 to main: the owner has set up custom SMTP and added the Pages URL to Site URL and the redirect URLs (see Open owner items). Until then, keep the "Create account" entry points behind `const SIGNUP_OPEN` in `js/config.js` (default `true`; set it to `false` if the owner isn't ready).

### Task 1: Test harness, local server and CI

**Files:**
- Create: `tests/web/package.json`, `tests/web/package-lock.json`, `tests/web/playwright.config.mjs`, `tests/web/serve.py`, `tests/web/e2e/fixtures.mjs`, `tests/web/e2e/smoke.spec.mjs`, `tests/web/unit/index-html.test.mjs`, `.github/workflows/web.yml`
- Modify: `.github/workflows/pages.yml` (trigger and checkout ref), `.gitignore` (`tests/web/node_modules/`, `tests/web/test-results/`, `tests/web/playwright-report/`)

**Interfaces:**
- Produces: `serve.py --port 8765 [--root website]` (reads `SUPABASE_URL` and `SUPABASE_ANON_KEY` from the environment, otherwise from `supabase/dev/stack.sh env`). In the served `index.html` it fills the two Supabase meta tags (with the same `html.escape` as pages.yml) and replaces the literal CSP token `https://*.supabase.co` with the local origin. Everything else is served unchanged. `fixtures.mjs` exports `test`, `expect` and the helpers listed under "Tests" above.
- Produces: `.github/workflows/web.yml`, named `Website tests`. It runs on push to main/master and on pull requests, for paths `website/**`, `tests/web/**`, `supabase/**` and `.github/workflows/web.yml`, on ubuntu-24.04. Steps: checkout, `supabase/dev/stack.sh up`, setup-node 22, `npm ci` + `npx playwright install --with-deps chromium` in `tests/web`, `node --test tests/web/unit/`, `npx playwright test` with the stack env, upload `tests/web/playwright-report` on failure, then `stack.sh down` (always).
- Produces: pages.yml deploys only after tests pass. Replace the `push` trigger with `workflow_run: workflows: ['Website tests', 'Build & release'], types: [completed]`. The job condition becomes `conclusion == 'success' && ((name == 'Website tests' && head_branch in main/master) || (name == 'Build & release' && startsWith(head_branch, 'v')))`, with `workflow_dispatch` still allowed. Checkout uses `ref: ${{ github.event.workflow_run.name == 'Website tests' && github.event.workflow_run.head_sha || '' }}`. Keep every assertion and replacement as it is.

- [ ] **Step 1: Write the failing tests.** `unit/index-html.test.mjs`, test `index.html keeps the strings the publish workflow rewrites`: it reads `website/index.html` and asserts that it contains each of the three asserted strings exactly once. `e2e/smoke.spec.mjs`, test `site loads without errors @desktop`: `page.goto('/')`, then expects `page` to have a title matching `/Gigvanta/`. The automatic fixture fails the test on console errors and CSP violations.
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
- Produces `config.js`: `readConfig() -> {supabaseUrl: string|null, anonKey: string|null, repo: string|null, siteUrl: string}`. A meta tag that is empty gives `null`. `repo` comes from the `gigvanta:repo` meta tag or else from `<owner>.github.io/<repo>/`. Also exports `SIGNUP_OPEN = true`.
- Produces `theme.js`: `getTheme() -> 'system'|'dark'|'light'`, `setTheme(t)`. It sets `document.documentElement.dataset.theme` (removed for system) and stores `gv.theme`.
- Produces `toast.js`: `toast(text: string, kind: 'info'|'success'|'danger' = 'info')` in a polite `aria-live` region; toasts stay 4 s and stack.
- Produces `dialog.js`: `openDialog({title, body: Node|string, confirmLabel, cancelLabel?, danger?: boolean, onConfirm: () => Promise<string|null>}) -> Promise<boolean>`. It uses `<dialog>.showModal()`. If `onConfirm` resolves to an error string, that string is shown above the buttons and the dialog stays open. The confirm button reads "Please wait…" while busy.
- Produces `field.js`: `field({id, label, type='text', hint?, placeholder?, maxLength?, counter?: boolean, required?}) -> {root, input, setError(text|null)}` (the error is linked with `aria-describedby`), and `focusFirstError(fields)`.
- Produces `avatar.js`: `avatar(name, color, size=40) -> Node`. It maps old colours with `format.brandColor()` from Task 5; until then, inline the table from `qml/components/Avatar.qml:45-50`.
- Produces `shell.js`: `renderShell({signedIn: false})` gives the header (logo tile and "Gigvanta" link to `#/`, desktop nav, language button, theme menu, "Sign in" link), a `<main id="main" tabindex="-1">`, a footer, and a phone bottom bar (signed out: Home, Find work, Guide, Sign in). It also exports `setMain(node)`.

- [ ] **Step 1: Write the failing tests.**
  - `dom.test.mjs`, test `el inserts text, never markup`: `el('p', {}, '<b>x</b>').textContent === '<b>x</b>'` and no child element. Test `attrs refuses handlers and style`: `el('a', {attrs: {onclick: 'x'}})` throws, and `el('a', {attrs: {style: 'x'}})` throws.
  - `index-html.test.mjs`, test `csp is strict`: the CSP meta tag content equals `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self' https://api.github.com https://*.supabase.co; object-src 'none'; base-uri 'self'; form-action 'self'; require-trusted-types-for 'script'`. Test `no inline script or style`: no `<script>` without `src`, no `<style>` and no `style=` attribute.
  - `shell.spec.mjs`, test `skip link is the first tab stop and theme choice is remembered`: Tab once, and the focused element has the text matching `/Skip to content|Přeskočit na obsah/`. Choose "Light" in the theme menu and `html[data-theme="light"]` is set. After a reload it is still set.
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
  - `href(name, params?, query?) -> string`.
  - `navigate(hash, {replace=false})`.
  - `startRouter(routes: Record<name, {load: () => Promise<{render(ctx)}>, guard?: 'signedIn'|'signedOut'|'worker'|'employer'|'moderator', title: string}>, ctx)`, where screens are loaded with `import()`.
  - Each screen module exports `render({params, query, signal}) -> Promise<Node>`. `signal` is an `AbortSignal` that aborts when the route changes.

- [ ] **Step 1: Write the failing tests** in `router.test.mjs`:
  - `old share links redirect`: `legacyRedirect('#job-3F2504E0-4F89-11D3-9A0C-0305E82C3301')` → `{hash: '#/job/3f2504e0-4f89-11d3-9a0c-0305e82c3301'}`. `#profile-<uuid>` behaves the same way. `#faq` → `{hash:'#/', scrollTo:'faq'}`. `#install` → `{hash:'#/download'}`. `#/jobs` → `null`.
  - `routes parse`: `parseRoute('#/job/<uuid>')` → `{name:'job', params:{id}}`. `parseRoute('#/jobs?q=pes&loc=7').query.get('loc')==='7'`. `parseRoute('')` → `home`. `parseRoute('#/nope')` → `notFound`. `parseRoute('#/job/not-a-uuid')` → `notFound`.
  - `auth fragments are recognised`: `isAuthFragment('#access_token=a&refresh_token=b&type=signup')`, `isAuthFragment('#error=access_denied&error_code=otp_expired&error_description=x')`, `isAuthFragment('#message=Confirmation+link+accepted')` are all true, and `isAuthFragment('#/jobs')` is false.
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
  - `signUp({email, password, fullName, role, birthYear?}) -> Promise<{needsConfirmation: boolean}>`: sends `data: {full_name, role, birth_year}` (an int, only when given) and the query `redirect_to=<siteUrl>`
  - `signIn(email, password) -> Promise<Session>`
  - `signOut()`: `POST /auth/v1/logout?scope=local`, then clear
  - `sendRecoveryCode(email)`
  - `verifyRecoveryCode(email, code) -> Session`
  - `setPassword(pw)`
  - `changePassword(current, next)`: signs in again with `current` first, as in SC §2
  - `changeEmail(newEmail, password) -> {pending: boolean}`
  - `consumeAuthFragment(hash) -> {kind: 'signedIn'|'emailChange'|'error'|'message', text?}`: with `access_token`, it stores the session and fetches `/auth/v1/user` for the id and email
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
    - `{status:409}` in ctx `application` → `application.already`
    - `{status:403, body:[]}` in ctx `conversation` → `error.conversation`
    - Also: every `refusal.*` and `error.*` key this module can return exists in `en.json` and `cs.json`.
  - `http.test.mjs` (stub `globalThis.fetch`):
    - `count comes from content-range`: `Content-Range: 0-19/57` → `count === 57`.
    - `postgrest error becomes ApiError`: status 403 with body `{code:'42501', hint:'blocked', message:'x'}` → `ApiError{status:403, hint:'blocked'}`.
    - `401 refreshes once then retries`: the second call carries the new token.
    - `no custom headers`: every request's header names are a subset of `apikey, authorization, content-type, prefer, range`.
  - `poll.test.mjs` (fake timers through `node:test` `mock.timers`): it runs at once and then every interval; a failure doubles the delay up to 300 000; it pauses while hidden (with a stubbed `document.visibilityState`).
  - `session.spec.mjs`, test `two tabs share one refresh`: `signInPage`. In storage, set `expiresAt` 30 s from now and open a second page in the same context. Both pages call an authed request (go to `#/me` once Task 17 exists; until then, use a test hook `window.__gv.whoami()` exported only when `location.hostname === '127.0.0.1'`). Expect both to succeed, exactly one `POST /auth/v1/token?grant_type=refresh_token` seen through `page.on('request')` across both pages, and `localStorage['gv.session']` equal in both. Then sign out in page 1, and page 2 shows the "Sign in" link within 2 s.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.** `main.js` calls `configure()` with `readConfig()`. When `supabaseUrl` is `null`, everything that needs the server shows `t('error.offlineSite')` ("Jobs can't be shown right now.") and the download content still works.
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: Supabase client, shared session and refusal wording".

### Task 7: Sign in, create account and forgot password

**Files:**
- Create: `website/js/screens/signIn.js`, `website/js/screens/signUp.js`, `website/js/screens/forgot.js`
- Modify: `website/js/ui/shell.js` (signed-in header: account menu with "Sign out"), both i18n files
- Test: `tests/web/e2e/auth.spec.mjs`

**Interfaces:**
- Consumes: `auth.*`, `validate.*`, `errorMessage`, `field`, `focusFirstError`, `toast`.
- Produces: the routes `signIn`, `signUp` and `forgot`. After signing in, go to `query.next` or `#/jobs`. Wording is in UI §5.2–5.4. The sign-up "check your email" step reads "Almost done: open the link we sent to <email>, then sign in." The create-account line "Gigvanta doesn't handle payments or check employers…" becomes "Gigvanta doesn't handle payments. Each job shows whether its employer is verified."

- [ ] **Step 1: Write the failing tests** in `auth.spec.mjs`:
  - `worker signs up, signs out and signs in`: go to `#/sign-up` and choose "Find work". Fill "Full name" `Eva Testová`, a unique email, the password `Test-password-123` and the year of birth `YEAR−17`, then submit. The local stack auto-confirms, so the URL becomes `#/jobs` and the account menu shows "Eva Testová". Sign out, and the "Sign in" link is visible. Sign in with the same details, and the account menu shows again.
  - `under-15 can't sign up`: the year of birth `YEAR−14` (the computed age is 13) gives a field error `t('auth.err.tooYoung')`, focus goes to that field, and no request goes to `/auth/v1/signup`.
  - `wrong password is explained`: sign in with a wrong password → the text "That email and password don't match an account."
  - `confirm link signs in`: get a session from the API (`POST /auth/v1/token?grant_type=password` for a fresh user), then go to `/#access_token=<at>&expires_in=3600&refresh_token=<rt>&token_type=bearer&type=signup`. Expect the URL hash to be `#/`, the account menu to show the user's name, and a toast `t('auth.confirmed')`.
  - `forgot password asks for the code`: on `#/forgot`, enter an email and press "Send code". Expect the text starting "If <email> has a Gigvanta account". Enter the code `000000` and a new password twice, then submit. Expect "That code isn't right or has expired. Ask for a new one."
  - `sign-up server failure is explained`: route `**/auth/v1/signup` to fulfil `500 {"msg":"Database error saving new user"}`. Expect "Gigvanta couldn't create the account. Check your details and try again."
- [ ] **Step 2: Run** `npx playwright test e2e/auth.spec.mjs`. Expected: FAIL.
- [ ] **Step 3: Implement** the three screens. The sign-up name label switches between "Full name" and "Name or organisation" with the role. The year of birth shows for workers only. Then the public notice text (UI §5.3).
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: sign in, create account and reset password".

### Task 8: Find work, job card, job detail, apply and save

**Files:**
- Create: `website/js/api/jobs.js`, `website/js/api/applications.js`, `website/js/api/saved.js`, `website/js/api/reports.js`, `website/js/api/blocks.js`, `website/js/ui/jobCard.js`, `website/js/ui/badges.js`, `website/js/ui/reportDialog.js`, `website/js/ui/blockDialog.js`, `website/js/screens/findWork.js`, `website/js/screens/jobDetail.js`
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
- Produces `jobCard.js`: `jobCard(job, {savedIds, myStatusByJob, canSave, onToggleSave}) -> Node` (UI §5.6). The card shows the badge from `job.employer_verification`, which is undefined until M4, so it shows "Not verified yet".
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
  - `public.spec.mjs`, test `find work filters, sorts and keeps filters in the link`: seed 3 jobs through the API: "Hlídání psa" (Pet sitting, Praha 7, hourly 180), "Doučování matiky" (Tutoring, Praha 2, hourly 300, remote) and "Úklid zahrady" (Gardening, Praha 10, fixed 1200). Signed out, go to `#/jobs`. Type `hlidani` in search, and only "Hlídání psa" shows. Clear it, pick "Remote only", and only "Doučování matiky" shows. The URL contains `remote=1`. Reload, and the filter is still on. Sort "Highest pay", and the order of the seeded titles is Doučování, Hlídání, Úklid. Each card shows "Not verified yet".
  - `public.spec.mjs`, test `job detail shows facts, share and similar jobs`: open `#/job/<Hlídání id>`. Expect `h1` "Hlídání psa", focus on the `h1`, the title `Hlídání psa · Gigvanta`, "180 Kč/h" (allowing for U+202F), "Praha 7", two Apply buttons, a "Copy link" button and a WhatsApp link whose `href` starts with `https://wa.me/?text=`.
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
  - `hero`: h1 "Start small. Go further."; a search box labelled "Search jobs" that submits to `#/jobs?q=…`; primary "Find work"; secondary "Post a job" (`#/post-job`, which sends signed-out people to sign in)
  - `live`: "Newest jobs", 6 cards and "See all jobs"
  - `young`: "For young people"
  - `employers`: "For employers"
  - `parents`: "For parents". Its points: chats between adults and under-18s are limited to people who applied or wrote first; reports, blocks, job age limits and employer badges; the guide link.
  - `what`: today's "One app, two sides" with the screenshots, in `<picture>` light/dark
  - `faq`: today's 6 items updated. Remove "not verified" lines. Add "Can I use Gigvanta in a browser?" (yes, here; the desktop app is optional) and "How do I know who an employer is?" (badges; until M4 ships: "Every job shows whether its employer is verified.").
  - `download`
  - the closing CTA
- Copy rules: plain sentences, and nothing copied from the inspiration sites. The `#faq`, `#what`, `#live` and `#top` anchors keep working through `legacyRedirect`.

- [ ] **Step 1: Write the failing test** `front page search and newest jobs` in `public.spec.mjs`: `/` shows the 6 newest seeded jobs in `#live`. Typing `zahrad` in the hero search and pressing Enter goes to `#/jobs?q=zahrad` with "Úklid zahrady" visible. `#faq` from an old link scrolls `#faq` into the viewport. No text on the page matches `/not verified|MicroWork|build it yourself/i` except the badge text "Not verified yet".
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: a real front page in both languages".

### Task 10: "Working at 15–17" guide

**Files:**
- Create: `website/js/screens/guide.js`
- Modify: both i18n files (`guide.*`)
- Test: `tests/web/e2e/public.spec.mjs` (guide part)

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

- [ ] **Step 1: Write the failing test** `guide shows the rules, sources and the labour office note`: `#/guide` has the h1 `t('guide.title')`; the text contains `22:00`, `8 h` and `134,40`/`134.40`; there are at least 3 links in the Sources list; the Labour Office note is visible. It works the same in Czech (`locale cs-CZ`).
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it. Expected: PASS.
- [ ] **Step 5: Commit** "Website: guide to working at 15–17".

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
  - `links.spec.mjs`, test `old share links open the job and profile pages`: `/#job-<UPPERCASE uuid>` ends on `#/job/<lowercase uuid>` with the job `h1`. `/#profile-<uuid>` of a public employer shows their name. `/#job-<random uuid>` shows "This job isn't available". Back from the job returns to `/`.
  - `security.spec.mjs`, test `user text is never markup`: seed a job with title `<img src=x onerror=alert(1)>Test` and description `<script>alert(2)</script>`. Open the job and the list. Expect the literal text to be visible, `page.on('dialog')` never fires, and `document.querySelectorAll('img[src="x"]').length === 0`.
  - `security.spec.mjs`, test `no sideways scroll`: in a `cs-CZ` context at 360×740, seed a job with a 200-character title of no spaces and an employer whose name is 100 characters with no spaces. For each hash in `SCREENS_TO_CHECK` (M1: `#/`, `#/jobs`, `#/job/<id>`, `#/guide`, `#/download`, `#/sign-in`, `#/sign-up`, `#/forgot`), expect `document.documentElement.scrollWidth <= 360` and every visible button inside the viewport width.
  - `security.spec.mjs`, test `no serious accessibility problems`: run `AxeBuilder` with tags `wcag2a, wcag2aa` on each hash in `SCREENS_TO_CHECK`, in both themes. Expect no violation with impact `serious` or `critical`.
- [ ] **Step 2: Run** them. Expected: some FAIL.
- [ ] **Step 3: Fix** what they show.
- [ ] **Step 4: Run** the whole web suite, `node --test tests/web/unit/ && (cd tests/web && npx playwright test)`. Expected: all PASS.
- [ ] **Step 5: Commit** "Website: text safety, phone layout and accessibility checks".

**M1 ship check:** the whole suite is green; `python -m pytest -q supabase/tests` is unchanged and green; the owner gates are met (SMTP, Site URL and redirect URLs). Merge `web` → main only with the orchestrator's go-ahead.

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
  - employer bottom bar: My jobs, Post a job, Messages, Community, Me
  - the "Me" sheet: Saved jobs (worker), Profile, Settings, Verification (employer, M4), Moderation (moderator, M4), Sign out
  - the header bell with the accessible name "Notifications, N unread"
  - counters polled every 60 000 ms with `startPoll`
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
  - `viewerIsMinor(me) -> boolean`: worker and `age < 18`
  - `safetyNoteKey(conversation, me) -> 'safety.note.minor'|'safety.note.adult'|null`: only when `minor_adult`
  - `contactWarningKey(where: 'received'|'composer', me) -> string`
- Screen (UI §5.14):
  - inbox with search; the thread with a header (name link, "About <job>", badge, Report, Block)
  - the safety note; per-message Report on the other person's messages (a reported message is hidden for me)
  - contact-detail warnings, in `minor_adult` chats only
  - the composer with a live length check, its draft in `sessionStorage['gv.draft.<id>']`, and `aria-live` "Message sent"
  - polling every 20 000 ms while open
  - "Message employer" on the job page and "Message" on profiles go through `openConversation`

- [ ] **Step 1: Write the failing tests.**
  - `safety.test.mjs`:
    - true: `napiš mi na eva@seznam.cz`, `www.example.com`, `instagram.com/eva`, `+420 777 123 456`
    - false: `mám 2 psy a 3 kočky`, `12 345 678` (8 digits), `v 10:30 u metra`
    - `safetyNoteKey({minor_adult:true}, {role:'worker', age:16})==='safety.note.minor'`
    - `safetyNoteKey({minor_adult:true}, {role:'employer'})==='safety.note.adult'`
    - `safetyNoteKey({minor_adult:false}, …)===null`
  - `messages.spec.mjs`, test `adult can't start a chat with a minor who didn't apply`: an employer (signed in) opens the profile of a 16-year-old worker who hasn't applied and presses "Message". The danger toast is exactly the `refusal.minor_contact` text. No conversation row exists (checked through the API).
  - `messages.spec.mjs`, test `refused new chat asks contact_check for the reason`: route the conversations POST to fulfil `403 []` and route `rpc/contact_check` to `{"refusal":"restricted"}`. Expect the `refusal.restricted` text.
  - `messages.spec.mjs`, test `refused message stays in the composer`: route the messages POST to `429 {"code":"PT429","hint":"rate_limit","message":"…"}`. Type `Ahoj` and press Send. Expect "You're sending a lot in a short time. Wait a little and try again." and the composer still holding `Ahoj`. Reload, and the composer still holds `Ahoj`.
  - `messages.spec.mjs`, test `safety note and contact warning in an adult–minor chat`: a 16-year-old applied, so the employer opens the chat and sends `zavolej mi 777123456`. The worker's thread shows the `safety.note.minor` text and, under that message, the `received` contact warning. Use `page.clock.install()` and `page.clock.fastForward('00:21')` to make polling pick it up.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: messages with the app's youth-safety rules".

### Task 17: Profiles and reviews

**Files:**
- Create: `website/js/api/profiles.js`, `website/js/screens/profile.js` (own, `#/me`), `website/js/screens/userProfile.js` (others, `#/profile/<id>`; replaces the M1 share-page render)
- Test: `tests/web/e2e/profile.spec.mjs`

**Interfaces:**
- Produces `profiles.js`:
  - `getProfile(id) -> Promise<Profile|null>`
  - `getPrivateDetails() -> Promise<PrivateDetails>`
  - `updateProfile(patch)`: only `bio, skills, location, experience, private_profile`
  - `updatePrivateDetails(patch)`: `full_name, phone, hidden_categories`
  - `profileStats(id) -> {rating, reviewCount, completed, openJobs}`
- Screens follow UI §5.16–5.17. Others' profiles get tabs (Open jobs, Reviews, Posts), Message (through `openConversation`), Report, Block, Copy link (`<siteUrl>#profile-<id>`) and the badge for employers. A signed-out view of a private profile shows "This profile isn't available".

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
  1. Hide "Pet sitting". `#/jobs` no longer shows the seeded pet-sitting job, and choosing that category shows "You've hidden Pet sitting".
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

- [ ] **Step 1: Write the failing test** `post, comment, like and report`: a worker posts `Mám volno o víkendu` (toast "Posted to Community"). A second user likes it (the count goes to 1), comments `Super` (the post author's bell goes to 1 after the 60 s poll; use `page.clock`) and reports it (the menu becomes "Reported"). A 1001-character post shows "Posts can be up to 1000 characters."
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
- Modify: `website/js/api/jobs.js`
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
  - `deleteJob(id)`: `DELETE jobs?id=eq.<id>`. A 403 means work is under way, so show "This job has work under way or finished, so it can't be deleted. Close it instead.", or the `job_hidden_locked` text.
- Groups, summary counts, row actions and dialogs follow UI §5.13.

- [ ] **Step 1: Write the failing test** `my jobs groups, close, reopen and delete`: open, draft and closed jobs appear in their groups with the summary counts. "Close" gives the toast "Job closed. It no longer takes applications." and the job moves to Closed. "Reopen" gives "Job reopened". Deleting a job with no applicants removes it. Deleting a job with a completed application shows the work-under-way text.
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
    1. API: an employer "Kavárna Test" posts "Hlídání psa v Letenských sadech" (Pet sitting, Praha 7, hourly 180).
    2. Worker context (phone, `cs-CZ`): create an account through the UI with year of birth `YEAR−17`. Find the job by searching `letenskych`, open it and see "Not verified yet". Apply with `Ráda pomůžu`, and the button reads `t(cs,'job.applied')`. Press "Message employer" and send `Dobrý den, kdy mohu začít?`. The safety note `safety.note.minor` is visible.
    3. Employer context (desktop, `en-US`): sign in through the UI. The bell shows at least 2 unread. In `#/my-jobs/<id>`, press "Accept" for the worker: the toast "Accepted <name>. They'll be told." and the status "Accepted". In Messages, the worker's message and the adult safety note are visible. Reply `Zítra v 10.`.
    4. Worker context: `page.clock.fastForward('00:21')`, and the reply is visible. In `#/applications`, the timeline has "Accepted" done and "Started" current, and the bell shows the localised accepted notification.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** them. Expected: PASS.
- [ ] **Step 5: Commit** "Website: applicants, job steps and the apply-to-accepted journey".

**M3 ship check:** add `#/post-job`, `#/my-jobs` and `#/my-jobs/<id>` to `SCREENS_TO_CHECK`. The whole suite is green.

---

## Milestone M4: verified employers and moderators

Server first (Tasks 23–26). Each migration is additive and passes the backward-compatibility tests before any web code uses it. Migrations can reach production before the web screens: nothing in the 1.0/1.1 apps changes behaviour. Gate before merging M4: the owner's GDPR check of the ID handling, the first moderators chosen, and the `SUPABASE_SERVICE_KEY` repository secret set for the clean-up workflow.

### Task 23: Server: moderators, decision log and the report queue

**Files:**
- Create: `supabase/migrations/20261214000000_moderators.sql`, `supabase/tests/test_moderators.py`
- Modify: `supabase/README.md` (how the owner adds a moderator: `insert into public.moderators(user_id, note) values ('<uuid>', '<who>');` in the SQL editor)

**Interfaces:**
- Produces:
  - `public.moderators(user_id uuid primary key references public.profiles(id) on delete cascade, note text check (char_length(note) <= 200), created_at timestamptz not null default now())`: RLS on, no grants to anon or authenticated, `grant all` to service_role.
  - `public.moderation_log(id bigint generated always as identity primary key, moderator_id uuid not null, action text not null check (action in ('verification','report')), target_kind text not null, target_id uuid not null, decision text not null, note text, created_at timestamptz not null default now())`: same grants. No FK on `moderator_id`, so the log outlives accounts.
  - `private.is_moderator(p uuid) returns boolean` (security definer, `search_path = ''`).
  - RPCs granted to `authenticated` only, each `security definer set search_path = ''`, each raising `42501` with hint `not_moderator` when `not private.is_moderator(auth.uid())`:
    - `public.am_i_moderator() returns boolean`: never raises.
    - `public.mod_report_queue() returns jsonb`: an array of the latest `public.moderation_queue` rows, each with an extra `own_case boolean` (`account_id = auth.uid()`).
    - `public.mod_resolve_report(p_target_kind text, p_target_id uuid, p_decision text, p_note text) returns void`. It raises hint `own_case` when the item's `account_id` is the caller. Otherwise it applies the same effect as `public.moderation_resolve` (call it; if its body checks the service role, move the shared body into `private.resolve_reports(...)` in this migration with `create or replace`, without touching old files) and writes a `moderation_log` row (`action 'report'`).
    - `public.mod_log(p_limit int default 50) returns jsonb`: the newest rows.
  - The reports a moderator files still go through `reports` like everyone else's.

- [ ] **Step 1: Write the failing tests** in `test_moderators.py` (import helpers with `from test_backend import worker, employer, new_job, post, get, ok, denied, URL, ANON, SERVICE, S`). A helper `make_moderator(user)` posts to `moderators` with the service key.
  - `test_non_moderator_gets_not_moderator`: `rpc/mod_report_queue` as a plain worker gives 403 with `hint == 'not_moderator'`. `rpc/am_i_moderator` gives `false`.
  - `test_moderators_table_is_invisible_to_clients`: `GET moderators` as authenticated and as anon is refused or `[]`.
  - `test_moderator_sees_queue_and_restores_a_hidden_job`: 3 workers report a job, so it is hidden. A moderator's queue contains it with `reporters == 3`. `mod_resolve_report('job', id, 'restore', 'ok')` makes the job visible in `public_jobs` again. `mod_log` has one row with `decision == 'restore'`.
  - `test_moderator_cannot_decide_reports_about_themselves`: 3 users report the moderator's own post. The queue row has `own_case == true`, and resolving gives 403 hint `own_case`.
  - `test_reset_rate_limits_stays_operator_only`: `rpc/moderation_reset_rate_limits` as a moderator is refused.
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
    website text check (char_length(website) <= 200),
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

    RLS on. `grant select to authenticated`. Policy: select own row (`user_id = auth.uid()`). No insert, update or delete for clients.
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
  - A trigger on `private_details` update of `full_name`: for a `verified` person whose new full name differs from `legal_name` (compared case- and space-insensitively), set the state to `pending`, set `name_changed_from = legal_name`, and clear the profile badge.
  - Storage, inserted idempotently with `on conflict (id) do nothing`:
    - `storage.buckets` row `id = name = 'id-documents'`, `public = false`, `file_size_limit = 8388608`, `allowed_mime_types = '{image/jpeg,image/png,application/pdf}'`.
    - Policies on `storage.objects`, all limited to `bucket_id = 'id-documents'`:
      - `id_docs_insert_own` (insert, authenticated): `name ~ ('^' || auth.uid() || '/(document|document-back|selfie)\.(jpg|png|pdf)$')`, and `private.can_upload_id(auth.uid())`. That function is true when the caller is an employer, the state is not `pending`, fewer than 3 objects are in their folder, and the `id_upload` rate limit (10 a day) has room; it counts one.
      - `id_docs_select_moderator` (select): `private.is_moderator(auth.uid())` and the folder isn't the caller's own.
      - `id_docs_delete` (delete): own folder, or a moderator on someone else's folder.
      - No update policy.
      - If Storage refuses an upload without a select policy for the uploader, add `id_docs_select_own_while_uploading` (select own folder while the state isn't `pending`). Note it in the migration comment, and say so in the task report.
  - New `private.rate_limits` kinds `verification` and `id_upload`, added the way the existing kinds are defined (read `20261212000000_contact_limits.sql`).

- [ ] **Step 1: Write the failing tests** in `test_verification.py`. Storage helpers: `upload(user, slot, data, mime)` → `POST {URL}/storage/v1/object/id-documents/<uid>/<slot>.<ext>` with the user's token, and `objects(prefix)` → list with the service key.
  - `test_company_request_goes_pending_and_bad_ico_is_refused`: IČO `25596642` gives hint `bad_ico`. `25596641` with "Firma Test s.r.o." gives `'pending'`. The own row is readable, and another user reading it gets `[]`.
  - `test_worker_cannot_request`: hint `not_employer`.
  - `test_person_needs_both_documents`: with no files → `documents_missing`. After uploading `document.jpg` and `selfie.png` → `pending`.
  - `test_person_under_18_is_refused`: an employer with birth year `YEAR-17` (age 16) → `under_18`.
  - `test_uploads_are_limited_to_own_folder_type_and_count`: uploading into another user's folder → refused. A `.gif` name → refused. MIME `text/plain` → refused. A 4th file → refused. A 9 MB file → refused. Uploading while `pending` → refused.
  - `test_uploader_and_other_users_cannot_read_documents`: `POST /storage/v1/object/sign/id-documents/<uid>/document.jpg` as the uploader and as another employer is refused. As a moderator (Task 23 helper) it gives a `signedURL`.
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
- Create: `supabase/migrations/20261214000200_verification_decisions.sql`, `supabase/tools/purge_id_documents.py`, `.github/workflows/id-documents.yml`
- Modify: `supabase/tests/test_verification.py`, `supabase/README.md` (purge workflow and secret)

**Interfaces:**
- Produces:
  - `public.mod_verification_queue() returns jsonb` (moderators only): pending rows other than the caller's own, oldest `requested_at` first. Each has `user_id, kind, company_name, ico, business_email, website, legal_name, name_changed_from, requested_at`, the account's `display_name`, `private_details.full_name`, `birth_year`, account `created_at` and `documents` (the object names in their folder).
  - `public.mod_decide_verification(p_user uuid, p_decision text, p_reason text default null, p_legal_name text default null, p_adult_confirmed boolean default false) returns text`, with `p_decision in ('verify','reject')`. Refusals (hints):
    - not a moderator → `not_moderator`
    - `p_user = auth.uid()` → `own_case`
    - state isn't `pending` → `not_pending`
    - reject without a reason of 1–500 characters → `reason_needed`
    - verifying a person without `p_adult_confirmed` and `p_legal_name` → `reason_needed`
    - any object remaining in `id-documents/<p_user>/` → `documents_remain`. The moderator page deletes them first, through Storage.

    On success it:
    - sets `state`, `decided_at = now()`, `decided_by` and `documents_deleted_at`; for a person also `legal_name` (as checked) and `adult_confirmed`; on reject, `rejected_by = 'moderator'` and `reject_reason`
    - on verify, sets the profile badge (under `set_config('gigvanta.verification_write','on',true)`): `verification = kind`, and `verified_company_name = company_name` for a company
    - inserts a notification of kind `verification`: title "Verification approved" with body `Your account now shows the "Verified company" badge.` / `"Verified person"`, or title "Verification not approved" with body `<reason>`
    - writes a `moderation_log` row
  - `public.verification_expire_stale() returns int` (service_role only): pending requests older than 30 days → `rejected`, `rejected_by='expired'`, plus a notification "Verification request expired".
  - `public.verification_documents_to_purge() returns setof text` (service_role only): object names in `id-documents` whose folder user has no `pending` row, or whose object is older than 30 days, or whose user no longer exists.
  - `export_my_data` is recreated from its latest definition with one more key, `verification`: the own row without `decided_by`.
  - `delete_my_account` is unchanged. The web deletes the user's own documents through Storage before calling it, and the purge catches anything left over.
  - `supabase/tools/purge_id_documents.py` (stdlib only), with env `SUPABASE_URL` and `SUPABASE_SERVICE_KEY`:
    1. call `rpc/verification_expire_stale`
    2. call `rpc/verification_documents_to_purge`
    3. `DELETE /storage/v1/object/id-documents` with `{"prefixes": [...]}` in batches of 100
    4. print counts only, never names

    It exits non-zero on any HTTP error.
  - `.github/workflows/id-documents.yml`, "Delete old ID documents": `schedule: cron '17 3 * * *'` and `workflow_dispatch`. It runs the script with `vars.SUPABASE_URL || <default URL as in pages.yml>` and `secrets.SUPABASE_SERVICE_KEY`, and fails clearly ("Set the SUPABASE_SERVICE_KEY secret") when the secret is empty.

- [ ] **Step 1: Write the failing tests** (in `test_verification.py`):
  - `test_moderator_approves_person_after_deleting_documents`:
    1. A person request is pending with 2 files.
    2. Deciding before deleting gives hint `documents_remain`.
    3. The moderator deletes both through Storage, then `verify` with `p_adult_confirmed=true, p_legal_name='Jana Testová'` gives `'verified'`.
    4. `public_jobs` for the person's job shows `employer_verification == 'person'`.
    5. The person has one notification of kind `verification`.
    6. `mod_log` has the row.
    7. `objects('<uid>/') == []`.
  - `test_company_verification_shows_the_company_name`: a verified company's job shows `employer_company_name == 'Firma Test s.r.o.'`. That remains true when the employer's profile is private, for signed-in readers.
  - `test_reject_needs_a_reason_and_is_seen_by_the_employer`: `reason_needed` without one. With "Fotka je rozmazaná", the own row has `state == 'rejected'` and `reject_reason == 'Fotka je rozmazaná'`.
  - `test_moderator_cannot_decide_own_verification`: hint `own_case`. Their own row isn't in their queue.
  - `test_decided_request_cannot_be_decided_again`: hint `not_pending`.
  - `test_changing_company_details_after_verification_goes_back_to_pending`: a new IČO brings `pending`, and `profiles.verification` is null.
  - `test_verified_person_renaming_goes_back_to_pending`: PATCH `private_details.full_name` to "Jiné Jméno" gives `pending` with `name_changed_from == 'Jana Testová'`.
  - `test_stale_requests_expire_and_documents_are_purged`: backdate `requested_at` and the objects' `created_at` by 31 days with the service key through `_db_scalar`-style SQL in the dev container (as `test_backend.py` does). Run the script with the local env. The row is `rejected` with `rejected_by='expired'`, and `objects('<uid>/') == []`.
  - `test_export_includes_verification_without_moderator_id`: `rpc/export_my_data` has a `verification` key with no `decided_by`.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement** the migration, script and workflow. Check that the 1.0/1.1 app tolerates the new notification kind: read `src/services/NotificationsService.cpp` and `src/online/SyncEngine.cpp`, and confirm an unknown `kind` is stored and shown with the server's title and body. If it is not, report it before continuing.
- [ ] **Step 4: Run** `python -m pytest -q supabase/tests`. Expected: all PASS. Also `python3 -c "import yaml;yaml.safe_load(open('.github/workflows/id-documents.yml'))"`.
- [ ] **Step 5: Commit** "Server: moderator decisions, automatic deletion of ID documents".

### Task 27: Web: verification screen and real badges

**Files:**
- Create: `website/js/api/verification.js`, `website/js/screens/verification.js`
- Modify: `website/js/api/http.js` (storage functions), `website/js/ui/badges.js` (no change in signature), `website/js/screens/myJobs.js` (status line plus the link to `#/verification`), `website/js/screens/settings.js` (the Verification section for employers; delete account removes own documents first), `website/js/api/account.js`, `website/js/core/refusals.js`, both i18n files, the FAQ and privacy wording in `home.js` ("only Gigvanta's moderators")
- Test: `tests/web/e2e/verification.spec.mjs`

**Interfaces:**
- Produces in `http.js`:
  - `storageUpload(bucket, path, file: Blob) -> Promise<void>`: `POST /storage/v1/object/<bucket>/<path>` with `Content-Type: file.type` and no `x-upsert`
  - `storageSign(bucket, path, expiresIn=60) -> Promise<string>`
  - `storageFetch(signedPath) -> Promise<Blob>`
  - `storageRemove(bucket, paths: string[]) -> Promise<void>`
- Produces `verification.js`:
  - `myVerification() -> Promise<EmployerVerification|null>`
  - `requestVerification({kind, companyName?, ico?, businessEmail?, website?, legalName?}) -> Promise<string>`
  - `uploadDocument(slot: 'document'|'document-back'|'selfie', file: File) -> Promise<void>`: the client checks type (JPEG, PNG or PDF) and size (8 MB or less) first
  - `removeOwnDocuments() -> Promise<void>`
- Screen `#/verification` (employers):
  - The choice is "A company" or "A private person".
  - Company fields: "Company name", "IČO" (checked with `validate.ico`), "Business email (optional)" and "Website (optional)".
  - Person: "Your legal name" and the notice, shown before any file input is enabled. The person must tick "I understand" to enable the uploads ("Photo of your ID", "Back of your ID (optional)", "Selfie holding your ID"). The notice reads: "Your ID photo and selfie go to a private store that only Gigvanta's moderators can open, through links that expire after a minute. They are never public and never shown to other users. We delete them as soon as a moderator decides, or after 30 days if nobody has. We keep only the result: verified or not, the date, which moderator checked, your legal name as checked and that you're 18 or over."
  - Status texts: unverified "Not verified"; pending "Waiting for a moderator"; verified "Verified company · <name>" / "Verified person"; rejected "Not approved: <reason>"; expired "Nobody reviewed your documents within 30 days, so we deleted them. You can ask again."; name changed "You changed your name, so a moderator will check it again."
  - English wording for the new refusal hints:
    - `not_moderator` "Only Gigvanta moderators can do this."
    - `own_case` "You can't decide on your own verification or on reports about you. Another moderator has to."
    - `not_pending` "Someone already decided on this request. Refresh the list."
    - `reason_needed` "Write a reason the employer will see." (for person approval: "Confirm the person is 18 or over and enter their legal name as checked.")
    - `documents_missing` "Upload a photo of your ID and a selfie holding it first."
    - `documents_remain` "The documents couldn't be deleted yet, so the decision wasn't saved. Try again."
    - `bad_ico` "That IČO isn't valid. It has 8 digits; check it in the business register."
    - `under_18` "You need to be 18 or over to be verified as a private person."
    - `not_employer` "Only employer accounts can be verified."
    - File errors: "Use a JPEG, PNG or PDF file up to 8 MB."
- Badges now come from data: `job.employer_verification` and `employer_company_name` on cards and job pages, `profile.verification` and `verified_company_name` on profiles and the chat header. The safety tip on Apply shows only when the employer is not verified.

- [ ] **Step 1: Write the failing tests** in `verification.spec.mjs`:
  - `company request shows waiting`: an employer enters IČO `25596642` and sees the `bad_ico` text. With `25596641`, the status is "Waiting for a moderator".
  - `person upload is blocked until the notice is accepted`: the file inputs are disabled until "I understand" is ticked. A `.gif` is refused with the file text.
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
  - `verificationQueue()`
  - `documentUrl(path) -> Promise<string>`: sign for 60 s, fetch as a Blob, and return `URL.createObjectURL`. The caller revokes it on leaving. PDFs open in a new tab from the blob URL.
  - `decideVerification(userId, decision, {reason, legalName, adultConfirmed})`: deletes the user's documents through `storageRemove` first, then calls the RPC
  - `reportQueue()`
  - `resolveReport(kind, id, decision, note)`
  - `recentLog()`
- Screen `#/moderation`, with tabs "Verifications", "Reports" and "Log":
  - A verification card shows the documents, the account name, full name, year of birth and "Member since". For a company it shows the IČO and a link "Check in ARES" to `https://ares.gov.cz/ekonomicke-subjekty?ico=<ico>`. Controls: "Legal name as checked", "18 or over confirmed", "Approve", and "Reject" with a reason.
  - A report card shows the kind, the reporters count, the reasons and the content, with "Restore" and "Uphold". It also covers the kept copies of deleted accounts' content, as the queue returns them.
  - `own_case` rows are shown with the buttons disabled and the `own_case` text.
  - No polling here, just a "Refresh" button.

- [ ] **Step 1: Write the failing tests.**
  - `journey-verify.spec.mjs`, test **`verification request → moderator approves → badge shows`**:
    1. API: a private-person employer "Jana Testová" (age 30) posts a job; a second user is made a moderator.
    2. Person context: on `#/verification`, choose "A private person", enter the legal name, tick "I understand", upload `document.jpg` and `selfie.png` (made in the fixture from small valid image bytes) and submit. The status is "Waiting for a moderator".
    3. Moderator context: `#/moderation` lists Jana with 2 document images whose `src` starts with `blob:`. Enter the legal name, tick "18 or over confirmed" and press "Approve". The row disappears, and the Log tab shows the decision.
    4. `storageListApi('id-documents', '<uid>/')` is `[]`.
    5. A signed-out context: `#/job/<id>` shows "Verified person", and `#/jobs` shows the badge on the card.
    6. Person context: after the 60 s poll (`page.clock`), the bell shows the localised verification notification.
  - `moderation.spec.mjs`, test `moderator restores a job hidden by reports`: 3 workers report a job (API), so it is gone from `#/jobs`. The moderator restores it under Reports, and it's back in `#/jobs`.
  - `moderation.spec.mjs`, test `moderator can't decide own case`: the moderator's own post reported 3 times shows disabled buttons and the `own_case` text. A plain user going to `#/moderation` sees "page not found".
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `#/verification` and `#/moderation` to `SCREENS_TO_CHECK`.
- [ ] **Step 4: Run** the whole suite, `node --test tests/web/unit/ && (cd tests/web && npx playwright test) && python -m pytest -q supabase/tests`. Expected: all PASS.
- [ ] **Step 5: Commit** "Website: moderator page and the verification journey".

**M4 ship check:** the owner gates are met (GDPR check, first moderators, `SUPABASE_SERVICE_KEY` secret); everything is green. The migrations reach production on the merge to main and are safe for the 1.0 and 1.1 apps (Task 25 Step 4).

---

## Milestone M5: badges and own status in the desktop app (next release after 1.1.0)

### Task 29: Desktop: sync the badge fields, show badges and the employer's own status

**Files:**
- Modify: `src/database/Migrations.cpp` (`kSchemaV15`: the users/profile table gains `verification TEXT`, `verified_company_name TEXT`; the jobs cache gains `employer_verification TEXT`, `employer_company_name TEXT`; a new table `own_verification(user_id PRIMARY KEY, kind, state, company_name, reject_reason, rejected_by, updated_at)`)
- Modify: `src/online/SyncEngine.cpp` (map the new profile and public_jobs columns; pull own `employer_verifications` with `select=*&user_id=eq.<me>` and tolerate a 404 or missing table on older servers), `src/models/Job.h` and `User.h` with their list models (roles `verification`, `companyName`), `src/services/NotificationsService.cpp` (kind `verification` opens Settings)
- Create: `qml/components/VerificationBadge.qml` (texts "Verified company · <name>", "Verified person", "Not verified yet" with the one-line explanation, as on the web)
- Modify: `qml/components/JobCard.qml`, `qml/pages/JobDetail.qml`, `qml/pages/UserProfile.qml`, `qml/pages/Messages.qml` (thread header), `qml/components/ApplyDialog.qml` (the safety tip when not verified), `qml/pages/Settings.qml` and `qml/pages/MyJobs.qml` (own status plus "Request on the website", which opens `<MW_WEBSITE_URL>#/verification`), `qml/components/AccountDialog.qml` (privacy text: "only Gigvanta's moderators")
- Test: `tests/tst_online.cpp` (new cases), `tests/tst_workflow.cpp` if the local schema test lives there

**Interfaces:**
- Consumes: the server fields from Tasks 25–26.

- [ ] **Step 1: Write the failing tests.** `tst_online`:
  - `pullsVerificationFields`: a job by an employer verified through the service key arrives with `employer_verification == "company"` and the company name.
  - `ownVerificationStatusSyncs`: the employer's own `pending` row is in `own_verification`.
  - `oldServerWithoutVerificationStillSyncs`: the profile JSON has no new keys and nothing fails.
  - The local migration test: a V14 database upgrades to V15 and keeps its rows.
- [ ] **Step 2: Run** `cmake --build build && ctest --test-dir build --output-on-failure` (the online cases with the stack env as in release.yml). Expected: the new cases FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the same commands. Expected: PASS. Screenshot the job page and Settings under Xvfb as in earlier audits, for the report.
- [ ] **Step 5: Commit** "App: verified badges and the employer's own verification status".

---

## Open owner items (not for the builder to decide)

1. **Email sending (blocks M1 sign-up in production):** set up custom SMTP in Supabase. Keep Confirm email on, which it already is in production. Add `https://ng01gamer.github.io/Gigvanta/` to Site URL and the redirect URLs. Use email templates with `{{ .Token }}` for recovery.
2. **Czech tone:** the plan uses vykání (polite "vy") everywhere because parents and employers read the site too. The owner may prefer tykání for young people's screens.
3. **The "Working at 15–17" guide** must be checked by someone qualified, or with the Labour Office, before launch (the page says so too).
4. **GDPR check** of ID-document handling (bucket, 30-day deletion, the notice text, the export and deletion changes) before M4 is merged. Later option: Bank iD.
5. **First moderators:** who they are. The owner adds them with SQL (Task 23 README).
6. **`SUPABASE_SERVICE_KEY` repository secret** for the daily ID-document clean-up (Task 26). Without it the workflow fails every day, on purpose.
7. **Push main (the safety work) and tag v1.1.0** before M1 ships. The download section works either way (Task 11).
8. **Pages deploys after tests** (Task 1 changes pages.yml): the website now publishes only after "Website tests" passes on main. Confirm this is wanted.
9. **The repository address:** the site lives at `…github.io/Gigvanta/`. Shared links that use the old `/microwork/` address need the owner's choice (a redirect stub or the custom domain gigvanta.eu).
10. **Search scale:** Find work loads up to 1000 open jobs and filters in the browser, to match the app's accent-insensitive search. Past about 1000 open jobs, a server search function is needed (a later design).
11. **Notification text:** the web translates notifications by reading the server's English text. A structured `facts` column on notifications would be sturdier (a later server change).

## Summary of milestones

| Milestone | Tasks | Server change | Ships when |
|---|---|---|---|
| M1 web foundation, Find work, Job detail, accounts, front page, guide, downloads | 1–12 (12) | none (pages.yml and a new web.yml) | suite green + SMTP and redirect URLs set |
| M2 worker screens | 13–19 (7) | none | suite green |
| M3 employer screens (+ spec journey 1) | 20–22 (3) | none | suite green |
| M4 verification and moderators (+ spec journey 2) | 23–28 (6) | 3 additive migrations, local Storage, daily clean-up workflow | suite + pytest green, GDPR check, moderators, secret |
| M5 desktop badges and own status | 29 (1) | none | next app release after 1.1.0 |
