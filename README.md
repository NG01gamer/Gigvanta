<p align="center"><img src="assets/icons/gigvanta.svg" alt="Gigvanta logo" width="96" height="96"></p>
<h1 align="center">Gigvanta</h1>
<p align="center"><b>Start small. Go further.</b></p>

Gigvanta is an app for young people in Prague and across Czechia to find small
paid jobs, like tutoring, pet sitting or helping at events, and for people who
need small jobs done to post them. It's free.

Website: **<https://gigvanta.eu/>**

## Download

> [!NOTE]
> Gigvanta 1.1.0 isn't released yet, so the download links below don't work
> yet. Until then, get MicroWork 1.0.0 from the
> [Releases page](https://github.com/NG01gamer/Gigvanta/releases/latest). It
> updates itself to Gigvanta once 1.1.0 is out.

| Your computer | Download |
|---|---|
| **Windows** 10 or 11 | [Gigvanta-Setup.exe](https://github.com/NG01gamer/Gigvanta/releases/latest/download/Gigvanta-Setup.exe) |
| **Mac** (macOS 12 or newer) | [Gigvanta-macOS.dmg](https://github.com/NG01gamer/Gigvanta/releases/latest/download/Gigvanta-macOS.dmg) |
| **Windows, without installing** (for example a school computer) | [Gigvanta-Portable.zip](https://github.com/NG01gamer/Gigvanta/releases/latest/download/Gigvanta-Portable.zip) |

All files are also on the [Releases page](https://github.com/NG01gamer/Gigvanta/releases/latest),
with `SHA256SUMS.txt` if you want to check a download.

## How to install

Your computer may warn you the first time, because Gigvanta isn't signed with a
paid certificate yet. That's expected; here's how to get past it.

**Windows**

1. If your browser says the file isn't commonly downloaded or could harm your
   device, choose **Keep** (in Edge: **…** → **Keep** → **Show more** → **Keep anyway**).
2. Open `Gigvanta-Setup.exe` from your **Downloads** folder.
3. If you see "Windows protected your PC", click **More info**, then **Run anyway**.
4. Click **Next**, then **Install**, then **Finish** (no administrator password
   needed). Gigvanta opens.

**Mac**

1. Open `Gigvanta-macOS.dmg` and drag **Gigvanta** into **Applications**.
2. Open it the first time:
   * **macOS 15 or newer:** double-click **Gigvanta** in Applications and click
     **Done**. Then open **System Settings → Privacy & Security**, scroll down and
     click **Open Anyway** (enter your password if asked).
   * **macOS 12 to 14:** in Applications, Control-click **Gigvanta**, choose
     **Open**, then **Open** again.

   Not sure which macOS you have? Apple menu → **About This Mac**.
3. From then on, open it like any other app.

**Portable ZIP:** unzip it anywhere and open `gigvanta-launcher.exe`. This
version does not update itself; it shows the download page when there's a new one.

The installed app on Windows and Mac updates itself: each time you open it, it
checks for a new version and installs it.

## Getting started

* **Just looking?** On the sign-in screen, under "Try a demo account", pick one
  of the sample people (each is marked Worker or Employer). Demo
  accounts come with sample jobs (marked *Demo*), stay on your computer and
  work without internet. Nothing you do there is seen by anyone else.
* **Ready for real?** Click **Create one** under "No account yet?". With an online account other
  people see your jobs, posts and profile, and your messages reach the people
  you write to.

## Coming from MicroWork?

MicroWork is now called Gigvanta. **Open MicroWork as usual and it updates
itself to Gigvanta.** Your accounts, jobs, messages and settings come along.

* **Windows:** the update replaces MicroWork with Gigvanta, including its
  Start menu and desktop shortcuts. Running `Gigvanta-Setup.exe` yourself does
  the same.
* **Mac:** the update turns MicroWork into Gigvanta for you.
  * You can also install Gigvanta from the `.dmg` as above. If MicroWork is in
    Applications, Gigvanta moves the old MicroWork app to the Trash when you
    open it.
  * If MicroWork doesn't turn into Gigvanta after you open it (for example
    because you never moved it out of the disk image), install Gigvanta from
    the `.dmg` as above and drag MicroWork to the Trash.
* **Portable ZIP:** download `Gigvanta-Portable.zip`; your data is picked up
  the first time you open it on the same computer.

Your old MicroWork data folder stays in place as a backup.

## What you can do

**Looking for work**

* Search jobs by category, place (a Prague district, another Czech city or online),
  pay or remote work, and save the ones you like.
* Apply, and chat with the employer about that job.
* Collect reviews after each job and build your profile.
* Join the Community to post and comment.

**Need something done**

* Post a job with its pay, place and minimum age.
* Read applications, accept someone and message them.
* Mark the job complete and leave each other a review.

## Safety and privacy

* **No payments in the app.** It never asks for card details; you agree on pay
  directly with the person you work for.
* **Verified employers.** An employer can ask Gigvanta's moderators to check who
  they are (on the website); then their jobs and profile say **Verified company**
  or **Verified person**, and others say **Not verified yet**. Nobody checks the
  jobs themselves: meet in public places and never pay to apply.
* **Age limits.** Every job is 15+, 16+ or 18+, and workers only see jobs
  they're old enough for.
* **Block and report.** You can block people and report jobs, users, messages,
  posts and comments. Jobs, posts and comments reported by three different
  people are hidden automatically.
* **Your data.** Demo accounts stay on your computer. Online accounts are
  stored on Gigvanta's server (hosted by Supabase), with a copy on your
  computer. Your name, profile, reviews, open jobs and posts are public, also on
  the website; your email, year of birth, phone number, applications and
  messages are not. Workers can turn on **Private profile** in Settings to show
  only their first name and initial and to stay off the public website. The
  details are on the website's [privacy page](https://gigvanta.eu/#/privacy).

---

# For developers

Gigvanta is C++20 with Qt 6 / QML: the app (`gigvanta`), an auto-updating
launcher (`gigvanta-launcher`), an NSIS installer, a macOS bundle, a Supabase
backend and a static website. It was called MicroWork up to 1.0.0; the
`MW_` prefix on CMake options and environment variables dates from then.

## Build and run

Needs Qt 6.4 or newer (release builds use 6.8; Qt Quick, Qt Quick Controls, Qt SVG), CMake and Ninja.

**Windows** (Qt Online Installer, MSVC 2022 64-bit or MinGW 64-bit; in the Qt command prompt):

```cmd
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
build\gigvanta.exe
```

**macOS**

```sh
brew install qt@6 cmake ninja
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$(brew --prefix qt@6)"
cmake --build build
open build/Gigvanta.app
```

Add `-DCMAKE_OSX_ARCHITECTURES="arm64;x86_64"` for a universal build (needs a
universal Qt, such as the Qt Online Installer's). In the bundle,
`Contents/MacOS/gigvanta-launcher` is what Finder starts, `Contents/MacOS/Gigvanta`
is the app, and `Contents/MacOS/microwork-launcher` is a symlink to the
launcher for MicroWork 1.0.0's updater. For a self-contained copy:

```sh
macdeployqt build/Gigvanta.app -qmldir=qml \
  -executable=build/Gigvanta.app/Contents/MacOS/Gigvanta \
  -executable=build/Gigvanta.app/Contents/MacOS/gigvanta-launcher
codesign --force --deep --sign - build/Gigvanta.app
```

**Linux**

```sh
sudo apt install qt6-base-dev qt6-declarative-dev libqt6svg6-dev ninja-build \
  qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-layouts \
  qml6-module-qtquick-templates qml6-module-qtquick-window qml6-module-qtqml qml6-module-qtqml-workerscript
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
./build/gigvanta
```

CMake options: `MW_VERSION` (default `1.1.0`), `MW_SUPABASE_URL`,
`MW_SUPABASE_ANON_KEY`, `MW_WEBSITE_URL` (default `https://gigvanta.eu/`, as in
release builds: share links, the verification and privacy pages and About;
`-DMW_WEBSITE_URL=` builds one without a website), `MW_UPDATE_URL` (empty = no
update checks), `MW_BUILD_TESTS` (default `ON`). A local build without the Supabase values
runs in offline demo mode (CI builds are different; see Going live, step 3).

### Demo accounts

| Role | Email | Password | Notes |
|---|---|---|---|
| Worker | `worker1@demo.cz` | `demo1234` | Eva, 18 |
| Worker | `worker2@demo.cz` | `demo1234` | Jakub, 16: 18+ jobs hidden |
| Employer | `employer1@demo.cz` | `demo1234` | Prague Language School |
| Employer | `employer2@demo.cz` | `demo1234` | Café Novák |

## Tests

```sh
ctest --test-dir build --output-on-failure
```

| Test | Covers |
|---|---|
| `tst_workflow` | real services on a fresh database: migrations, seeding, sign-up and login, the job workflow, age limits, blocking, reporting and moderation, hidden categories, private profiles, badges and status lines |
| `tst_password_hasher` | PBKDF2-SHA256 format, salts, verification |
| `tst_updater` | version and URL rules, the macOS bundle swap and its rollbacks, the upgrade from MicroWork 1.0.0 (`update.json`, the `microwork-launcher` link, renaming `MicroWork.app`) |
| `tst_legacy_data` | copying MicroWork's data and settings: byte for byte, once, never over Gigvanta's data or while MicroWork runs, retried after a failure |
| `tst_links` | `gigvanta://` and `microwork://` links, the one-window hand-off |
| `tst_local_network` | text from other users can never make the app fetch from a server |
| `smoke_ui`, `smoke_ui_relocated` | `gigvanta --smoke-test` signs in as a worker and an employer, opens every page and fails on any Qt/QML warning (the second runs from an empty folder; not on macOS) |
| `tst_online` | skipped unless `MW_SUPABASE_URL` is set; an employer and a 16-year-old worker go through sign-up, posting, age filter, applying, messages, profile edits, likes and a server-side block; verified badges and the employer's own status, also from a server without verification |

`tst_online` and the backend tests run against a local Supabase-compatible
stack in Docker (Postgres, GoTrue, PostgREST):

```sh
supabase/dev/stack.sh up                 # also: down | reset | env | status
python3 -m pytest -q supabase/tests      # row-level security, triggers, views (needs pytest, requests)
eval "$(supabase/dev/stack.sh env)"
MW_SUPABASE_URL=$SUPABASE_URL MW_SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY QT_QPA_PLATFORM=offscreen \
  ./build/tests/tst_online
```

## Online accounts

* Supabase Auth; each account gets a local copy (`online-<id>.db`), so the app
  works offline and syncs straight away and every 20 seconds. Demo accounts
  never mix with online data.
* Row-level security repeats every safety rule the app applies; a change the
  server refuses is undone in the app with a message.
* *Copy link to share* gives `https://<site>/#job-<id>` or `#profile-<id>`; the
  website shows it with **Open in Gigvanta** (`gigvanta://job/<id>`, and the
  old `microwork://`, both registered by the installers).
* The website also lists the newest jobs and Community posts (as text, never HTML).
* Cloudflare's bot check (Turnstile) can be switched on for sign-up, sign-in and
  password reset; the app then passes it in the browser through the website's
  `check.html`. It is off by default
  ([supabase/README.md](supabase/README.md), step 1.7).

Design: [`docs/ONLINE_DESIGN.md`](docs/ONLINE_DESIGN.md). Backend, migrations
and setup: [`supabase/README.md`](supabase/README.md).

### Going live

1. **GitHub:** a **public** repository (free GitHub Pages, and the updater
   downloads releases without signing in) with this project on `main`.
2. **Supabase:** create a project and apply `supabase/migrations` in file-name
   order ([supabase/README.md](supabase/README.md), steps 1–3). Optional demo
   jobs: `supabase/tools/seed_demo.py`.
3. **Repository variables** (*Settings → Secrets and variables → Actions → Variables*):
   `SUPABASE_URL` (`https://<ref>.supabase.co`), `SUPABASE_ANON_KEY` (the
   public anon/publishable key, never the `service_role` key) and optionally
   `WEBSITE_URL` (defaults to `https://gigvanta.eu/`). Without
   `SUPABASE_URL` and `SUPABASE_ANON_KEY`, the CI builds and the website use
   this project's built-in default Supabase instance, so a fork with its own
   backend must set them.
4. **Pages:** *Settings → Pages → Source: GitHub Actions*, then *Actions →
   Website → Run workflow*. Run it again after changing the variables. It also
   runs on pushes that change `website/` and after each release build.
5. **Release:** `git tag v1.1.0 && git push origin v1.1.0` (see
   [Releasing and auto-update](#releasing-and-auto-update) for later versions).
6. **Employer verification on the website** stays closed (the screens say it
   opens soon) until `VERIFICATION_OPEN` in `website/js/config.js` is `true`.
   Before flipping it, add the two Vault secrets for the automatic deletion of
   ID files and make at least one moderator
   ([supabase/README.md](supabase/README.md), *Opening verification on the
   website*); then change the constant in one commit and push `main`.

## Releasing and auto-update

[`.github/workflows/release.yml`](.github/workflows/release.yml) runs on pushes
to `main`, on pull requests and on manual runs; a `v*` tag also publishes a release.

To release: set `MW_VERSION` in `CMakeLists.txt` to the new version, commit,
then `git tag vX.Y.Z && git push origin vX.Y.Z`. CI takes the version from the
tag (it must look like `vMAJOR.MINOR.PATCH`); untagged builds use `MW_VERSION`.


```
linux:   build → ctest
online:  local Supabase stack → backend tests + tst_online
windows: build → test → windeployqt → smoke-test → Gigvanta-Setup.exe + Gigvanta-Portable.zip
macos:   universal build → test → macdeployqt → ad-hoc sign → smoke-test
         → Gigvanta-macOS.dmg (first install) + Gigvanta-macOS.zip (updates)
publish: (tags only) SHA256SUMS.txt + update.json → GitHub Release
```

`update.json` is written by `installer/make_update_manifest.py` (`version`,
`page`, and `windows` / `macos` with `url`, `sha256`, `size`). Keep its name
and format: MicroWork 1.0.0 reads it too. The website finds the repository from
its Pages address (or the `gigvanta:repo` meta tag in `website/index.html`) and links
the latest release's files; while a release lacks the `Gigvanta-*` files it
falls back to what that release has.

**The launcher** (what the shortcuts and `Gigvanta.app` open) reads the
manifest at `MW_UPDATE_URL`. If there's a newer version it downloads it,
checks size and SHA-256, then on Windows runs the installer silently
(`/S /UPDATE`) and on macOS unzips the new bundle beside the old one, checks
its version and swaps them (rolled back on any error). Any problem (offline,
bad manifest, checksum mismatch) opens the installed version instead. The user
can skip a download with **Skip for now**. The Windows installer always reopens
the launcher, even when it fails, so a failed update falls back to the
installed version. It skips
updating while the app is running, only accepts HTTPS, updates on Windows only
for an installed copy (`uninstall.exe` beside it) and on macOS only when it can
write to the app's folder; otherwise it shows the download page. Options:
`--no-update`, `--manifest <url>`, `--dry-run`; a start for a link ignores
them and never checks for updates.

**Signing.** Nothing has a paid certificate yet, hence the SmartScreen and
Gatekeeper prompts on first install (updates don't trigger them). To remove
them, add a `signtool` step on Windows, and on macOS replace the ad-hoc
`codesign` with a Developer ID signature plus `xcrun notarytool submit --wait`
and `xcrun stapler staple`.

### Building the Windows installer from Linux

```sh
sudo apt install cmake ninja-build mingw-w64 nsis zip python3-venv
installer/build-from-linux.sh [X.Y.Z]   # default version: MW_VERSION in CMakeLists.txt
# → dist/Gigvanta-Setup.exe, dist/Gigvanta-Portable.zip, dist/SHA256SUMS-windows.txt
```

It fetches Qt 6.5.3 for MinGW with `aqtinstall` (override with `MW_QT_VERSION`;
work folder `MW_WORK_DIR`, default `build-win-cross/`), cross-compiles with
`cmake/mingw-w64-cross.cmake` (tests are not built), collects the runtime with
`installer/deploy_windows.py` and packages with NSIS. Set `MW_UPDATE_URL` to
the `update.json` URL to enable auto-update in that build. The script doesn't
pass `MW_SUPABASE_URL` or `MW_SUPABASE_ANON_KEY`, so the result has no online
accounts (offline demo only) unless you add them to its `cmake` call.

`deploy_windows.py` finds the QML modules with `qmlimportscanner` and the DLLs
from each PE file's import table; look there when a deployed build is missing
a DLL. Plugins that Qt loads at run time are in no import table, so its
`MODULE_PLUGINS` lists them per Qt module (for example `tls/` for Qt Network:
without it nothing over https works).

## Upgrading from MicroWork 1.0.0 (technical)

* **Finding the update.** The 1.0.0 launcher reads
  `https://github.com/NG01gamer/microwork/releases/latest/download/update.json`
  (the repository's old name) and downloads whatever URL it names. GitHub
  redirects the old name to this repository, so **never create a new
  repository called `microwork`**: that would end the redirect and old copies
  would stop finding updates.
* **Windows.** It runs `Gigvanta-Setup.exe /S /UPDATE`. The installer finds
  MicroWork via its Installed-apps entry, waits for it to close, installs beside
  it (normally `%LOCALAPPDATA%\Programs\Gigvanta`), then removes MicroWork's program with its
  own uninstaller (data kept), its shortcuts and Installed-apps entry, points a
  pinned MicroWork taskbar icon at Gigvanta, keeps the
  desktop-shortcut choice, registers `microwork://` for Gigvanta and opens it.
* **macOS.** It unzips `Gigvanta-macOS.zip`, checks the version and
  `Contents/MacOS/microwork-launcher`, and swaps it in as `MicroWork.app`. The
  new launcher then renames it `Gigvanta.app` (if the folder is writable). If
  both bundles are present, whichever starts first keeps the newer as
  `Gigvanta.app` and moves the other to the Trash (on a tie `MicroWork.app`
  goes). The exception: if `Gigvanta.app` starts first and `MicroWork.app` is
  newer, it leaves both, and `MicroWork.app` sorts it out when it next starts. A bundle that isn't ours, or whose version can't be read, is left alone.
* **Portable ZIP, Linux, read-only Mac folders.** The 1.0.0 launcher opens the
  download page.
* **Data** (`src/core/LegacyData.cpp`). On first start Gigvanta copies
  MicroWork's data folder (`%LOCALAPPDATA%\MicroWork\MicroWork`,
  `~/Library/Application Support/MicroWork/MicroWork` or
  `~/.local/share/MicroWork/MicroWork`) to `…/Gigvanta/Gigvanta`, checking every
  file, plus its settings and online sign-in, which is then removed from
  MicroWork's settings so the two never share a session. Only while Gigvanta has
  no data of its own, never while MicroWork runs, and only once; a failed copy
  is retried next start. The old folder stays as a backup with
  `COPIED-TO-GIGVANTA.txt`. `microwork.db` becomes `gigvanta.db`; the format is unchanged.

## Project layout

```
CMakeLists.txt        app, launcher and tests
main.cpp              app entry, --smoke-test and developer hooks
src/                  core/ (AppContext, Settings, AppLinks, LegacyData), controllers/,
                      database/ (versioned migrations), services/ (jobs, messaging,
                      safety, seed data, …), models/, online/ (Supabase sync), utils/
qml/                  Main.qml, pages/, components/, themes/
assets/               fonts (Inter, Space Grotesk) and icons (logo, Lucide UI icons)
launcher/             auto-updating launcher
installer/            NSIS script, deploy and manifest scripts, Linux build script
supabase/             migrations, local dev stack, backend tests
website/              download page (GitHub Pages)
seed/schema.sql       reference copy of the schema
docs/                 architecture, brand, online and web design notes
tests/                Qt Test suites
.github/workflows/    release.yml, pages.yml
```

**Developer hooks** (environment variables that start the app in a given state, handy for screenshots):
`MW_THEME=light|dark`, `MW_AUTOLOGIN=worker1|employer1|…`,
`MW_START_PAGE=find|jobDetail:3|messages:1|…`, `MW_OPEN_DIALOG=<objectName>`,
and `MW_ONLINE_EMAIL` / `MW_ONLINE_PASSWORD` to sign in to an online account.
