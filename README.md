# MicroWork

A desktop marketplace that connects young people in Prague with short-term jobs,
tutoring and freelance work. Built with **Qt 6 / QML** and **C++20**.

Out of the box everything runs locally against a SQLite database with four
demo accounts and 30 Prague jobs, all clearly labelled as demonstration data.
Connect it to a free [Supabase](https://supabase.com) project and people get
**online accounts**: jobs, applications, messages, profiles and Community posts
are shared between everyone, and jobs and profiles get **shareable links** that
open on the website and in the app. No payments either way.

* **Download page:** `website/` (published to GitHub Pages)
* **Windows:** `MicroWork-Setup.exe` from the latest GitHub Release
* **macOS:** `MicroWork-macOS.dmg`, a universal app for Apple Silicon and Intel, macOS 12+
* **Auto-update:** on both, a small launcher updates MicroWork every time it starts
* **Going live:** see [Going live](#going-live) (GitHub + Supabase, about 15 minutes)

## Features

* Dark and light themes, collapsible sidebar, animated page transitions
* Job marketplace with search and filters (category, district, pay, remote)
* Worker and employer accounts with PBKDF2-SHA256 password hashing
* Full workflow: post → apply → accept → in progress → complete → mutual reviews
* Messaging tied to jobs, with unread badges
* Dashboard with stats, recommendations and an activity chart
* Saved jobs, notifications, editable profiles
* Safety for a young audience:
  * jobs carry a minimum age (15+/16+/18+); workers only see jobs they're old enough for
  * configurable minimum age to register as a worker
  * hidden categories, private profiles (employers see "Eva N.")
  * block users; report jobs, users, messages, posts and comments; jobs, posts
    and comments reported by three different people are hidden automatically
  * private profiles, and what they post, don't appear on the public website

## Demo accounts

| Role     | Email               | Password   | Notes                       |
|----------|---------------------|------------|-----------------------------|
| Worker   | `worker1@demo.cz`   | `demo1234` | Eva, 18                     |
| Worker   | `worker2@demo.cz`   | `demo1234` | Jakub, 16: 18+ jobs hidden  |
| Employer | `employer1@demo.cz` | `demo1234` | Prague Language School      |
| Employer | `employer2@demo.cz` | `demo1234` | Café Novák                  |

Or press one of the demo buttons on the sign-in screen.

## Build and run

### Windows

Install Qt 6.5 or newer with the Qt Online Installer (MSVC 2022 64-bit or
MinGW 64-bit, plus Qt Quick, Qt Quick Controls, Qt SVG, CMake and Ninja). Then,
in the "Qt 6.x (MSVC 2022 64-bit)" command prompt:

```cmd
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
build\microwork.exe
```

### macOS

```sh
brew install qt@6 cmake ninja
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$(brew --prefix qt@6)"
cmake --build build
open build/MicroWork.app
```

Add `-DCMAKE_OSX_ARCHITECTURES="arm64;x86_64"` for a universal build (needs a
universal Qt, such as the one from the Qt Online Installer). The bundle is laid
out as:

```
MicroWork.app/Contents/
├── Info.plist                    CFBundleExecutable = microwork-launcher
├── MacOS/microwork-launcher      what Finder / Launchpad / the Dock start
├── MacOS/MicroWork               the app itself
└── Resources/microwork.icns
```

To make a self-contained copy: `macdeployqt build/MicroWork.app -qmldir=qml
-executable=build/MicroWork.app/Contents/MacOS/MicroWork
-executable=build/MicroWork.app/Contents/MacOS/microwork-launcher`, then
`codesign --force --deep --sign - build/MicroWork.app`.

### Linux

```sh
sudo apt install qt6-base-dev qt6-declarative-dev libqt6svg6-dev ninja-build \
  qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-layouts \
  qml6-module-qtquick-templates qml6-module-qtquick-window qml6-module-qtqml qml6-module-qtqml-workerscript
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
./build/microwork
```

## Tests

```sh
ctest --test-dir build --output-on-failure
```

* `tst_workflow`: drives the real services against a fresh database:
  migrations, seeding, registration and login, the full job workflow, age
  limits, blocking, reporting and moderation, hidden categories, private profiles.
* `tst_password_hasher`: hashing format, salts, verification.
* `tst_updater`: version and URL rules, macOS bundle detection, and the bundle
  swap: success, plus wrong version, missing launcher and corrupt archive, each
  of which must leave the installed app untouched.
* `smoke_ui`: `microwork --smoke-test` signs in as a worker and an employer,
  opens every page and fails on any Qt/QML warning. Uses an isolated data folder.
* `tst_online` (skipped unless `MW_SUPABASE_URL` is set): an employer and a
  16-year-old worker on one "device" go through sign-up, posting, the 18+ age
  filter, applying, accepting, messages, profile edits, likes and a server-side
  block, each with their own local copy. Run it against the local stack:

  ```sh
  supabase/dev/stack.sh up
  eval "$(supabase/dev/stack.sh env)"
  MW_SUPABASE_URL=$SUPABASE_URL MW_SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY ./build/tests/tst_online
  python3 -m pytest -q supabase/tests     # 35 row-level-security and trigger tests
  ```

## Online accounts and sharing

* **Accounts:** *Create account* / *Sign in* use Supabase Auth. Each account gets
  its own local copy (`online-<id>.db`), so the app opens instantly and works
  offline; changes sync straight away and every 20 seconds. The demo
  accounts stay available and never mix with online data.
* **Server-side rules:** row-level security repeats every safety rule the app
  applies (age limits, blocking, private profiles, auto-hiding reported content),
  so a modified client can't get around them. If the server refuses a change
  (say, a message to someone who blocked you), the app undoes it and says so.
* **Shared links:** *Copy link to share* on a job or profile gives
  `https://<site>/#job-<id>` or `#profile-<id>`. The website shows that job or
  profile to anyone, with **Open in MicroWork** (`microwork://job/<id>`), which
  the installers register on Windows and macOS. A link clicked while MicroWork
  is already open goes to the open window.
* **Website:** with the service configured, the homepage also lists the newest
  jobs and Community posts. Everything people wrote is inserted as text, never HTML.

The design is in [`docs/ONLINE_DESIGN.md`](docs/ONLINE_DESIGN.md); the backend,
its tests and the local Docker stack are in [`supabase/`](supabase/README.md).

## Going live

1. **GitHub:** create a **public** repository and push this folder to `main`.
   It has to be public: GitHub Pages is free only for public repositories, and
   the auto-updater downloads releases without signing in.
2. **Supabase:** create a project and apply the migrations in file-name order
   ([supabase/README.md](supabase/README.md), steps 1–3). Optional: seed demo
   jobs with `supabase/tools/seed_demo.py`.
3. **Repository variables** (*Settings → Secrets and variables → Actions → Variables*):
   * `SUPABASE_URL`: `https://<ref>.supabase.co`
   * `SUPABASE_ANON_KEY`: the anon/publishable key (public by design; never the `service_role` key)
   * `WEBSITE_URL` (optional): defaults to `https://<owner>.github.io/<repo>/`
4. **Pages:** *Settings → Pages → Source: GitHub Actions*, then *Actions → Website →
   Run workflow*. It publishes `website/` with the Supabase address filled in.
   Run it again whenever you change `SUPABASE_URL` or `SUPABASE_ANON_KEY`. It
   also runs by itself on pushes that change `website/` and on release tags; for
   tags to deploy, open *Settings → Environments → github-pages* and add a
   deployment tag rule `v*` (by default only `main` may deploy).
5. **Release:** `git tag v1.0.0 && git push --tags`. The release workflow builds the
   Windows installer and the macOS app with the online service built in, and the
   download buttons on the site point at them automatically.

Without step 3 everything still builds and works, in offline demo mode.

## Releasing, installers and auto-update

```
            git tag v1.2.0 && git push --tags
                          │
            GitHub Actions (.github/workflows/release.yml)
                          │
   Windows: build → test → windeployqt → smoke-test the deployed folder
            → NSIS installer + portable ZIP
   macOS:   universal build → test → macdeployqt → ad-hoc sign → smoke-test
            → .dmg (first install) + .zip (updates)
   publish: SHA256SUMS.txt + update.json → GitHub Release v1.2.0
                          │
   https://github.com/<owner>/<repo>/releases/latest/download/update.json
                          │
   microwork-launcher (what the shortcuts / MicroWork.app open)
     reads update.json → newer? download → verify size + SHA-256, then
       Windows: run the installer silently (/S /UPDATE) → it reopens the launcher
       macOS:   unzip the new MicroWork.app beside the old one, check its version,
                swap them (rolled back on any error) → open the new app
```

One-time GitHub setup:

1. Push this project to a GitHub repository.
2. Settings → Pages → Source: **GitHub Actions** (publishes `website/`).
3. Tag a release: `git tag v1.0.0 && git push origin v1.0.0`.

The website works out the repository from its GitHub Pages address, so its
download buttons point at the latest release automatically. To host it
elsewhere, set `<meta name="microwork:repo" content="owner/repo">` in
`website/index.html`.

**Launcher behaviour.** Any problem (offline, timeout, malformed manifest,
checksum mismatch) opens the installed version instead, so an update can never
stop someone from using the app. It skips updating while MicroWork is already
running, offers "Skip for now" during a download, and only accepts HTTPS URLs.
On macOS it only updates itself when it can write to the folder the app is in
(normally /Applications). When it can't, for example when running from the disk
image, it opens the download page instead. On Windows it runs the installer
only for an installed copy (uninstall.exe next to the launcher); the portable
ZIP opens the download page instead. A failed Windows update reopens the
previous version.
Options: `--no-update`, `--manifest <url>`, `--dry-run`. A start for a
`microwork://` link ignores every option (whoever opened the link wrote that
command line) and never checks for updates. The manifest URL is
compiled in from the CMake variable `MW_UPDATE_URL` (empty = no update checks).

**Code signing.** Nothing is signed with a paid certificate yet:

* Windows SmartScreen shows "Windows protected your PC" on the first download
  (More info → Run anyway). Add a `signtool` step with a code-signing
  certificate to remove it.
* macOS asks once before opening an app that isn't notarized (Control-click →
  Open, or System Settings → Privacy & Security → Open Anyway on macOS 15).
  With an Apple Developer ID, replace the ad-hoc `codesign` step with a
  Developer ID signature plus `xcrun notarytool submit --wait` and
  `xcrun stapler staple`.

Updates installed by the launcher don't trigger either prompt.

### Building the Windows installer from Linux

No Windows machine needed:

```sh
sudo apt install cmake ninja-build mingw-w64 nsis zip python3-venv
installer/build-from-linux.sh            # → dist/MicroWork-Setup.exe, dist/MicroWork-Portable.zip
```

It downloads Qt 6.5.3 for Windows (MinGW) with `aqtinstall`, cross-compiles
with `cmake/mingw-w64-cross.cmake`, collects the runtime with
`installer/deploy_windows.py` (QML imports via `qmlimportscanner`, DLLs via
the PE import tables) and packages with NSIS. Set `MW_UPDATE_URL` to enable
auto-update in that build.

## Project layout

```
microwork/
├── CMakeLists.txt          app, launcher and tests
├── main.cpp                app entry (+ --smoke-test and MW_* developer hooks)
├── src/
│   ├── core/               AppContext (QML singleton "App"), Session, Settings
│   ├── controllers/        LinkController (microwork:// links, one window)
│   ├── database/           Database, versioned Migrations (schema v6)
│   ├── services/           Auth, Jobs, Applications, Messaging, Reviews, Posts,
│   │                       Profiles, SavedJobs, Notifications, Safety, SeedData
│   ├── models/             QAbstractListModel subclasses for every list
│   ├── online/             OnlineService, SupabaseClient, SyncEngine
│   └── utils/              PasswordHasher, Formatting, LocalOnlyNetwork
├── qml/
│   ├── Main.qml            window, navigation, top bar and sidebar
│   ├── pages/              one file per screen
│   ├── components/         buttons, cards, dialogs, fields
│   └── themes/             Theme (colours, spacing, fonts), Labels, generated Icons
├── assets/
│   ├── fonts/              Instrument Sans + Bricolage Grotesque (OFL, licences included)
│   └── icons/              logo (SVG/PNG/ICO), Windows version resource and
│                           ui/ interface icons (Lucide, ISC licence included)
├── launcher/               auto-updating launcher (C++ + one QML splash)
├── installer/              NSIS script, deploy + manifest scripts, Linux build script
├── supabase/               migrations, local dev stack and backend tests
├── website/                download page (static, GitHub Pages)
├── seed/schema.sql         reference copy of the schema
├── docs/                   SPEC.md (the original brief) and design notes
├── tests/                  Qt Test suites
└── .github/workflows/      release.yml (build, test, package, publish), pages.yml
```

### Developer hooks

`MW_THEME=light|dark`, `MW_AUTOLOGIN=worker1|employer1|…`,
`MW_START_PAGE=find|jobDetail:3|messages:1|…` and `MW_OPEN_DIALOG=<objectName>`
start the app in a given state, which is handy for screenshots.
