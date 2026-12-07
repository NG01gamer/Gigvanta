# Turnstile Bot Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the Gigvanta desktop app (and the website) pass Cloudflare Turnstile when Supabase Auth requires a CAPTCHA, so the owner can switch the check on after v1.1.0 without locking anyone out.

**Architecture:** The app calls Auth exactly as today. Only when Auth answers that a CAPTCHA is needed (GoTrue `error_code: "captcha_failed"`) does it open `<website>/check.html?port=<p>&state=<s>&lang=<l>` in the system browser; that page shows Turnstile and, on success, navigates the browser to `http://127.0.0.1:<p>/turnstile?state=<s>&token=<t>`, where a one-shot loopback listener in the app (RFC 8252 style) receives the token; the app retries the same request once with `gotrue_meta_security.captcha_token`.

**Tech Stack:** C++20, Qt 6 (QtNetwork `QTcpServer`, `QDesktopServices`), QML, plain HTML/JS on GitHub Pages, GoTrue (Supabase Auth) v2.164 in the local stack, Playwright for the page.

**Spec:** approved short design in the conversation of 2026-12-07 (Turnstile option chosen by the owner); constraints from `docs/superpowers/specs/2026-12-07-gigvanta-web-design.md` ("Constraints").

## Global Constraints

- No behaviour change while the server does not require a CAPTCHA: no browser opens, no extra request.
- The retry happens at most once per user action; a second `captcha_failed` is shown as an error.
- The listener binds to `127.0.0.1` only, on a random port, accepts exactly one request whose `state` matches (32 random bytes, hex), and closes after it, after cancel, or after 5 minutes.
- No Turnstile secret anywhere in the repository; the site key is public and comes from the repository variable `TURNSTILE_SITE_KEY` (filled in by `pages.yml`).
- Cloudflare test keys for tests only: site key `1x00000000000000000000AA` (always passes), secret `1x0000000000000000000000000000000AA`.
- All user-facing text in English (app) and Czech + English (check page); no MicroWork, no model names.
- Applies to: sign up, sign in with password, `signInAgain` (password grant), password-reset request (`recover`). Not to refresh, verify, logout or `PUT /user`.
- Existing gates: `ctest -E tst_online` 8/8 on Qt 6.8 and 6.4; pytest; tst_online with and without the service key; smoke tests fail on any warning.

## Review Focus

1. The browser can't be opened (no default browser, `openUrl` returns false) → clear message, request ends, no hang. Test in Task 2.
2. The user closes the tab or never finishes → Cancel in the app works and the 5-minute timeout ends the wait with a message; the port is closed. Test in Task 2.
3. Another local process or page hits the port with a wrong or missing `state`, or twice → 400, token not accepted, real callback still works once. Test in Task 1.
4. `MW_WEBSITE_URL` empty (developer builds) → no browser; message says the bot check can't be shown in this build. Test in Task 2.
5. The site key isn't configured on the website → the page says so plainly instead of a broken widget. Test in Task 3.

---

### Task 1: One-shot loopback receiver

**Files:**
- Create: `src/online/HumanCheck.h`, `src/online/HumanCheck.cpp`
- Test: `tests/tst_human_check.cpp` (add to `tests/CMakeLists.txt` with `HumanCheck.cpp`, Qt6::Network, Qt6::Gui)

**Interfaces:**
- Produces:
  - `class HumanCheck : public QObject`
  - `using Opener = std::function<bool(const QUrl&)>;` default `QDesktopServices::openUrl`
  - `explicit HumanCheck(QObject* parent = nullptr, Opener opener = {})`
  - `void start(const QUrl& checkPage, const QString& lang)` — listens on 127.0.0.1:0, builds `checkPage` + query `port`, `state`, `lang`, calls the opener; on opener `false` emits `failed("browser")`
  - `void cancel()` → emits `failed("cancelled")`; `void setTimeoutMs(int)` (default 300000) → emits `failed("timeout")`
  - signals `void tokenReceived(const QString& token)`, `void failed(const QString& reason)` — exactly one of them per `start`
  - `bool isActive() const`, `quint16 port() const` (for tests)

- [ ] **Step 1: Write the failing tests** in `tst_human_check.cpp`:
  `opensThePageWithPortStateAndLanguage` (opener captures URL; query has `port` == `port()`, `state` 64 hex chars, `lang=cs`),
  `acceptsOneRequestWithTheRightState` (GET `/turnstile?state=<s>&token=abc` → 200 HTML page containing "Gigvanta", `tokenReceived("abc")`; a second identical GET is refused: connection refused or no second signal),
  `refusesAWrongOrMissingState` (GET with `state=bad` and without state → 400, no signal; then the right one still works),
  `listensOnLoopbackOnly` (`QTcpServer` address is `QHostAddress::LocalHost`),
  `cancelAndTimeoutEndIt` (`cancel()` → `failed("cancelled")`, port closed; `setTimeoutMs(50)` → `failed("timeout")`),
  `aBrowserThatWontOpenFailsAtOnce` (opener returns false → `failed("browser")`, port closed).
- [ ] **Step 2: Run** `ctest -R tst_human_check` in the Qt 6.8 build → FAIL (doesn't compile / not defined).
- [ ] **Step 3: Implement** `HumanCheck` with `QTcpServer`, `QRandomGenerator::system()` for the state, a minimal HTTP/1.1 parser (request line only, reject anything but `GET /turnstile`), constant-time state comparison, the reply page "You can close this tab and go back to Gigvanta." (Czech too when `lang=cs`: "Tuto kartu můžete zavřít a vrátit se do Gigvanty."), `Connection: close`.
- [ ] **Step 4: Run** `ctest -R tst_human_check` → PASS, also on Qt 6.4.
- [ ] **Step 5: Commit** "Receive the bot-check pass from the browser on a one-shot local port".

### Task 2: Retry Auth with the token; app UI

**Files:**
- Modify: `src/online/SupabaseClient.h/.cpp` (signUp, signIn, signInAgain, recover gain `const QString& captchaToken = {}`; add `static bool needsHumanCheck(const Reply&)`)
- Modify: `src/online/OnlineService.h/.cpp` (wrap the four flows), `qml/pages/Login.qml`, `qml/pages/Register.qml`, the forgot-password and account dialogs that call sign-in again (`qml/components/AccountDialog.qml` and wherever `recover` is started)
- Modify: `main.cpp` smoke steps (pending state visible, Cancel works)
- Test: `tests/tst_online.cpp` (new slots using a fake Auth server, so no Cloudflare network is needed)

**Interfaces:**
- Consumes: `HumanCheck` (Task 1).
- Produces on `OnlineService`: `Q_PROPERTY(bool humanCheckPending READ humanCheckPending NOTIFY humanCheckChanged)`, `Q_INVOKABLE void cancelHumanCheck()`; check page URL = `websiteUrl() + "check.html"`; refusal texts in `SafetyService::refusalText`-style for `browser`, `timeout`, `cancelled`, `no_site` ("The bot check can't be shown in this build."), `captcha_failed` twice.
- Body field: `"gotrue_meta_security": {"captcha_token": "<token>"}` added to the JSON body only when a token is given.

- [ ] **Step 1: Write failing tests** in tst_online (they don't need the real stack: a local `QTcpServer` answers as Auth):
  `aBotCheckIsAskedForOnlyWhenTheServerWantsOne` (fake answers 200 → opener never called),
  `signInRetriesOnceWithTheBotCheckPass` (fake answers 400 `{"error_code":"captcha_failed"}` first, then 200 with a session only if the body has `gotrue_meta_security.captcha_token == "tok"`; the opener simulates the browser by GETting the loopback URL with `token=tok`; signed in),
  same for `signUp`, `recover`, `signInAgain` (one data-driven slot),
  `aSecondBotCheckFailureIsShownNotLooped` (fake always 400 captcha_failed → exactly one browser open, error shown),
  `noWebsiteMeansNoBrowser` (empty `MW_WEBSITE_URL` → `no_site` message, opener not called),
  `cancellingTheBotCheckEndsTheSignIn` (cancelHumanCheck → pending false, error "cancelled", no session).
- [ ] **Step 2: Run** them → FAIL.
- [ ] **Step 3: Implement**: `needsHumanCheck` true for status 400/401/403 with `error_code == "captcha_failed"` (also accept a message starting "captcha protection"); the four OnlineService flows keep their request parameters, start `HumanCheck` on that answer, retry once with the token, clear `humanCheckPending` on every ending. QML: while `humanCheckPending`, the form shows "Finish the check in your browser, then come back." with a Cancel button and the submit button disabled.
- [ ] **Step 4: Run** the new slots, full `ctest -E tst_online` on both Qt builds (smoke clean), tst_online with and without the service key against `stack.sh reset` → all PASS.
- [ ] **Step 5: Commit** "Pass Cloudflare's bot check in the browser when sign-in asks for it".

### Task 3: The check page on the website

**Files:**
- Create: `website/check.html` (own page, `noindex`, CSP meta allowing only `self` and `https://challenges.cloudflare.com` for script and frame)
- Modify: `.github/workflows/pages.yml` (fill `<meta name="gigvanta:turnstile-site-key" content="">` from `vars.TURNSTILE_SITE_KEY`, empty allowed)
- Test: `tests/web/check.spec.js` (Playwright, routes `challenges.cloudflare.com/turnstile/v0/api.js` to a stub that calls the success callback with `"tok"`), plus a CI step in `release.yml`'s Linux job or `pages.yml` that runs it

**Interfaces:**
- Consumes: query `port` (1024–65535 integer), `state` (64 hex), `lang` (`cs`|`en`, default from `navigator.language`), optional `sitekey` accepted only if it is one of Cloudflare's test keys.
- Produces: on success `location.replace("http://127.0.0.1:" + port + "/turnstile?state=" + state + "&token=" + encodeURIComponent(token))`.

- [ ] **Step 1: Write failing tests**: `redirectsToTheAppWithTheToken`, `refusesABadPortOrState` (shows an error, no redirect, never to a host other than 127.0.0.1), `saysSoWhenNoSiteKey`, `speaksCzechWhenAsked` (`lang=cs` heading "Ověření, že nejste robot"), `ignoresANonTestSitekeyOverride`.
- [ ] **Step 2: Run** `npx playwright test tests/web` (or node script with the preinstalled Playwright) → FAIL.
- [ ] **Step 3: Implement** the page in the site's style (same fonts and colours as `index.html`, works at 360 px, keyboard and screen-reader friendly, "Try again" on Turnstile error/expiry).
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** "Website: the bot-check page the app opens".

### Task 4: Server config, local stack and docs

**Files:**
- Modify: `supabase/config.toml` (`[auth.captcha] enabled = false`, `provider = "turnstile"`, `secret = "env(TURNSTILE_SECRET)"`), `supabase/dev/stack.sh` (`CAPTCHA=1 stack.sh reset` turns on `GOTRUE_SECURITY_CAPTCHA_ENABLED=true`, `GOTRUE_SECURITY_CAPTCHA_PROVIDER=turnstile`, `GOTRUE_SECURITY_CAPTCHA_SECRET=<test secret>`)
- Modify: `supabase/README.md` (owner steps: create the Turnstile widget with the Pages host, set repo variable `TURNSTILE_SITE_KEY`, publish the site, release the app, wait for updates, then Dashboard → Authentication → Attack Protection → CAPTCHA → Turnstile + secret), `docs/ONLINE_DESIGN.md`, README.md (one line in "Online accounts")
- Test: `supabase/tests/test_backend.py::test_turnstile_is_required_when_switched_on` (skipped unless the stack was started with `CAPTCHA=1`; without a token sign-up answers `captcha_failed`; with Cloudflare's always-pass test token `XXXX.DUMMY.TOKEN.XXXX` it succeeds if the container can reach Cloudflare, else skip with the reason)

- [ ] **Step 1:** write the test; **Step 2:** run with `CAPTCHA=1` → FAIL before the stack change; **Step 3:** stack + config + docs; **Step 4:** run → PASS or documented skip, and the normal (no captcha) full pytest still passes; **Step 5: Commit** "Document and wire the Turnstile switch; keep it off by default".
