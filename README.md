# Gigvanta

**Start small. Go further.**

A desktop marketplace that connects young people in Prague with short-term jobs,
tutoring and freelance work. Built with **Qt 6 / QML** and **C++20**.
Gigvanta was called MicroWork up to version 1.0.0.

## Download

Get the latest version from the
[Releases page](https://github.com/NG01gamer/microwork/releases/latest) or the
[website](https://ng01gamer.github.io/microwork/). Pick the file for your computer:

| Your computer | Download | Then |
|---|---|---|
| **Windows** 10 or 11 (64-bit) | [`Gigvanta-Setup.exe`](https://github.com/NG01gamer/microwork/releases/latest/download/Gigvanta-Setup.exe) | Open it and click **Next** until it's installed. No administrator rights needed. |
| **Mac** with macOS 12 or newer (Apple Silicon or Intel) | [`Gigvanta-macOS.dmg`](https://github.com/NG01gamer/microwork/releases/latest/download/Gigvanta-macOS.dmg) | Open it and drag **Gigvanta** into **Applications**. |
| **Windows, without installing** | [`Gigvanta-Portable.zip`](https://github.com/NG01gamer/microwork/releases/latest/download/Gigvanta-Portable.zip) | Unzip it anywhere and open `gigvanta-launcher.exe`. |

**The first time you open it**, your computer may warn you, because the app
isn't signed with a paid certificate yet:

* Windows: "Windows protected your PC" → **More info** → **Run anyway**.
* Mac: Control-click Gigvanta in Applications → **Open** → **Open** (on macOS 15:
  System Settings → Privacy & Security → **Open Anyway**).

**Updates are automatic.** The installed app checks for a new version each time
you open it and installs it for you (the portable ZIP shows the download page
instead).

**Already using MicroWork?** You don't need to do anything: next time you open
it, it updates itself to Gigvanta and your accounts, jobs, messages and
settings come along. Details in [Upgrading from MicroWork 1.0.0](#upgrading-from-microwork-100).

To try it, sign in with one of the demo accounts below. Everything runs
locally against a SQLite database with four demo accounts and 30 Prague jobs,
all clearly labelled as demonstration data. Connected to a free
[Supabase](https://supabase.com) project, people also get **online accounts**:
jobs, applications, messages, profiles and Community posts are shared between
everyone, and jobs and profiles get **shareable links** that open on the
website and in the app. No payments either way.

To run your own copy online, see [Going live](#going-live) (GitHub + Supabase,
about 15 minutes).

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
build\gigvanta.exe
```

### macOS

```sh
brew install qt@6 cmake ninja
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$(brew --prefix qt@6)"
cmake --build build
open build/Gigvanta.app
```

Add `-DCMAKE_OSX_ARCHITECTURES="arm64;x86_64"` for a universal build (needs a
universal Qt, such as the one from the Qt Online Installer). The bundle is laid
out as:

```
Gigvanta.app/Contents/
├── Info.plist                    CFBundleExecutable = gigvanta-launcher
├── MacOS/gigvanta-launcher       what Finder / Launchpad / the Dock start
├── MacOS/Gigvanta                the app itself
├── MacOS/microwork-launcher      symlink to gigvanta-launcher, for MicroWork 1.0.0's updater
└── Resources/gigvanta.icns
```

To make a self-contained copy: `macdeployqt build/Gigvanta.app -qmldir=qml
-executable=build/Gigvanta.app/Contents/MacOS/Gigvanta
-executable=build/Gigvanta.app/Contents/MacOS/gigvanta-launcher`, then
`codesign --force --deep --sign - build/Gigvanta.app`.

### Linux

```sh
sudo apt install qt6-base-dev qt6-declarative-dev libqt6svg6-dev ninja-build \
  qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-layouts \
  qml6-module-qtquick-templates qml6-module-qtquick-window qml6-module-qtqml qml6-module-qtqml-workerscript
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
./build/gigvanta
```

## Tests

```sh
ctest --test-dir build --output-on-failure
```

* `tst_workflow`: drives the real services against a fresh database:
  migrations, seeding, registration and login, the full job workflow, age
  limits, blocking, reporting and moderation, hidden categories, private profiles.
* `tst_password_hasher`: hashing format, salts, verification.
* `tst_updater`: version and URL rules, links in both schemes, macOS bundle
  detection, and the bundle swap: success, plus wrong version, missing launcher
  and corrupt archive, each of which must leave the installed app untouched.
  Also the upgrade from MicroWork 1.0.0: `update.json` as
  `installer/make_update_manifest.py` writes it for the Gigvanta file names,
  the `microwork-launcher` link 1.0.0 looks for in a new bundle, and renaming
  `MicroWork.app` to `Gigvanta.app` afterwards.
* `tst_legacy_data`: copying MicroWork's data folder and settings to
  Gigvanta's on first start: everything arrives byte for byte, only once,
  never over Gigvanta's own data, never while MicroWork runs, and a failed copy
  leaves the old data as it was and is retried.
* `tst_links`: `gigvanta://` links and `microwork://` links shared before the
  rename, in the shared rules, the one-window hand-off and `OnlineService::openLink`.
* `smoke_ui`: `gigvanta --smoke-test` signs in as a worker and an employer,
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
  profile to anyone, with **Open in Gigvanta** (`gigvanta://job/<id>`), which
  the installers register on Windows and macOS. `microwork://` links from
  before the rename are registered too and open the same way. A link clicked
  while Gigvanta is already open goes to the open window.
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
   also runs by itself on pushes that change `website/`, and after *Build &
   release* has finished for a release tag (it deploys from `main`, so the
   default environment rule is enough). Until a release has the
   `Gigvanta-*` files, the page's download buttons fall back to the files the
   latest release does have, so they never lead to a missing file.
5. **Release:** `git tag v1.1.0 && git push --tags`. The release workflow builds the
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
   gigvanta-launcher (what the shortcuts / Gigvanta.app open)
     reads update.json → newer? download → verify size + SHA-256, then
       Windows: run the installer silently (/S /UPDATE) → it reopens the launcher
       macOS:   unzip the new Gigvanta.app beside the old one, check its version,
                swap them (rolled back on any error) → open the new app
```

One-time GitHub setup:

1. Push this project to a GitHub repository.
2. Settings → Pages → Source: **GitHub Actions** (publishes `website/`).
3. Tag a release: `git tag v1.1.0 && git push origin v1.1.0`.

The website works out the repository from its GitHub Pages address, so its
download buttons point at the latest release automatically. To host it
elsewhere, set the `repo` meta tag (`content="owner/repo"`) in
`website/index.html`.

**Launcher behaviour.** Any problem (offline, timeout, malformed manifest,
checksum mismatch) opens the installed version instead, so an update can never
stop someone from using the app. It skips updating while Gigvanta is already
running, offers "Skip for now" during a download, and only accepts HTTPS URLs.
On macOS it only updates itself when it can write to the folder the app is in
(normally /Applications). When it can't, for example when running from the disk
image, it opens the download page instead. On Windows it runs the installer
only for an installed copy (uninstall.exe next to the launcher); the portable
ZIP opens the download page instead. A failed Windows update reopens the
previous version.
Options: `--no-update`, `--manifest <url>`, `--dry-run`. A start for a
`gigvanta://` (or `microwork://`) link ignores every option (whoever opened the link wrote that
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
installer/build-from-linux.sh            # → dist/Gigvanta-Setup.exe, dist/Gigvanta-Portable.zip
```

It downloads Qt 6.5.3 for Windows (MinGW) with `aqtinstall`, cross-compiles
with `cmake/mingw-w64-cross.cmake`, collects the runtime with
`installer/deploy_windows.py` (QML imports via `qmlimportscanner`, DLLs via
the PE import tables) and packages with NSIS. Set `MW_UPDATE_URL` to enable
auto-update in that build.

## Upgrading from MicroWork 1.0.0

Version 1.1.0 renames the app to Gigvanta. Nothing is lost on the way, and
installs of MicroWork 1.0.0 update themselves:

* **The update is found as before.** The 1.0.0 launcher reads
  `https://github.com/NG01gamer/microwork/releases/latest/download/update.json`.
  Releases keep publishing that file under that name and in the same format
  (`version`, `page`, and `windows` / `macos` with `url`, `sha256`, `size`);
  only the files it points at are now called `Gigvanta-Setup.exe` and
  `Gigvanta-macOS.zip`. The launcher downloads by the URL in the manifest, so
  the new names need nothing from it.
* **Windows (installed with `MicroWork-Setup.exe`).** The 1.0.0 launcher checks
  the download's size and SHA-256 and runs it as `Gigvanta-Setup.exe /S /UPDATE`.
  The Gigvanta installer finds MicroWork through its Installed-apps entry,
  waits for MicroWork to close, installs Gigvanta beside it
  (`%LOCALAPPDATA%\Programs\Gigvanta`), then removes MicroWork's program with
  MicroWork's own uninstaller run silently (which keeps data), plus its Start
  menu and desktop shortcuts and its Installed-apps entry. The desktop-shortcut
  choice carries over. `microwork://` links are registered again, now for
  Gigvanta, next to `gigvanta://`. Finally it opens Gigvanta. Installing
  `Gigvanta-Setup.exe` by hand over MicroWork does the same.
* **macOS (`MicroWork.app`).** The 1.0.0 launcher unzips `Gigvanta-macOS.zip`,
  checks its version and that it contains `Contents/MacOS/microwork-launcher`
  (in Gigvanta.app that is a link to `gigvanta-launcher`), and swaps it in
  where `MicroWork.app` was. On its first start the new launcher renames the
  bundle to `Gigvanta.app` (when the folder is writable), so MicroWork.app is
  replaced rather than left beside it. If someone also dragged `Gigvanta.app`
  in from the disk image, whichever of the two copies starts first keeps the
  newer one as `Gigvanta.app` and moves the other to the Trash (on a tie,
  `MicroWork.app` goes). Bundles hold no user data, so nothing is lost, and a
  bundle that isn't ours, or whose version can't be read, is left alone.
* **Portable ZIP, Linux, or a Mac app that can't update itself** (running from
  the disk image or a read-only folder). As before, the 1.0.0 launcher opens
  the download page and starts the current version; download Gigvanta from
  there.
* **Your data.** On its first start Gigvanta copies MicroWork's data folder
  (`%LOCALAPPDATA%\MicroWork\MicroWork`, `~/Library/Application Support/MicroWork/MicroWork`
  or `~/.local/share/MicroWork/MicroWork`: the demo database and each online
  account's `online-<id>.db`) to its own (`…/Gigvanta/Gigvanta`), checking every
  file, and copies MicroWork's settings and online sign-in. It does this only
  while Gigvanta has no data of its own, never while MicroWork is running (the
  settings wait with the data), and only once. The online sign-in is then
  removed from MicroWork's settings, so the two apps never share one session
  (a MicroWork copy left installed asks you to sign in again). The MicroWork folder is left in place as a backup, with a note
  (`COPIED-TO-GIGVANTA.txt`) saying where the data went. If the copy fails,
  the old data is untouched and the next start tries again. The database
  format is unchanged; `microwork.db` becomes `gigvanta.db`.
* **Links.** `microwork://job/<id>` and `microwork://profile/<id>` links shared
  before the rename keep opening in Gigvanta.

## Project layout

```
microwork/
├── CMakeLists.txt          app, launcher and tests
├── main.cpp                app entry (+ --smoke-test and MW_* developer hooks)
├── src/
│   ├── core/               AppContext (QML singleton "App"), Session, Settings,
│   │                       AppLinks (link schemes), LegacyData (MicroWork → Gigvanta data)
│   ├── controllers/        LinkController (gigvanta:// links, one window)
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
│   ├── fonts/              Inter + Space Grotesk (OFL, licences included)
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
