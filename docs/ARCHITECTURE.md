# Gigvanta desktop app: architecture

Gigvanta was called MicroWork up to version 1.0.0. Internal names (the `mw`
namespace, the `MicroWork` QML module URI, `MW_*` variables and environment
variables) keep the old name; users never see it.

The online side (Supabase, sync, accounts) is described in
[ONLINE_DESIGN.md](ONLINE_DESIGN.md), the look in [BRAND.md](BRAND.md) and the
website in [WEB_DESIGN.md](WEB_DESIGN.md).

## Toolchain

- Qt 6.4 or newer (releases are built with 6.5+), modules `Core Gui Qml Quick
  QuickControls2 Sql Network Svg` (plus `Test` for the tests).
- CMake 3.24+ (`qt_add_executable`, `qt_add_qml_module`), C++20.
- Windows and macOS (Linux builds for development). No POSIX-only APIs.
- No third-party libraries beyond Qt and the C++ standard library. Passwords
  for local accounts use `QPasswordDigestor` (below).
- `CMakeLists.txt` collects `src/*.cpp`, `src/*.h` and `qml/*.qml` with
  `CONFIGURE_DEPENDS` globs, so a new file in the right folder needs no CMake
  edit.

## Namespaces and QML registration

- All C++ code lives in namespace `mw`.
- The QML module URI is `MicroWork` (internal; never shown), version 1.0:
  `qt_add_qml_module(gigvanta URI MicroWork VERSION 1.0 ...)`.
- Every C++ class exposed to QML uses `QML_ELEMENT` (models are
  `QML_UNCREATABLE`, owned by `AppContext`) or `QML_SINGLETON` +
  `QML_NAMED_ELEMENT`.
- `qml/themes/Theme.qml`, `Labels.qml` and `Icons.qml` are QML singletons.

## AppContext: the hub

`mw::AppContext` is a QML singleton named `App`, so QML writes
`import MicroWork` and then, for example, `App.auth.login(...)`. It owns
every service and the shared models (with itself as parent), opens the
database, runs the migrations and adds the demo data when the database is
empty.

Properties (all `CONSTANT`):

- Services: `session`, `settings`, `auth`, `jobs`, `applications`,
  `messaging`, `saved`, `reviews`, `notifications`, `safety`, `posts`,
  `profiles`, `online`, `account`, `input`.
- Shared models: `allJobs`, `myPostedJobs`, `recommended`, `recentJobs`
  (`JobsListModel`), `categories`, `myApplications`, `receivedApps`
  (`ApplicationsListModel`), `savedJobs`, `conversations`,
  `notificationsModel`, `feed`.

## Session

`App.session` (not a singleton of its own) holds who is signed in:
`loggedIn`, `currentUserId`, `currentUserName`, `currentUserRole`
(`"worker"` or `"employer"`), `currentUserEmail`, `currentUserAvatarColor`
and `demoAccount`, all notified by `changed()`.

## Services

Every service is a `QObject` that receives the `Session*` in its constructor.
It never keeps a user pointer; it reads `session->currentUserId()` at call
time. Errors are logged with `qWarning()` and reported to the UI through a
`xxxFailed(QString reason)` signal (`loginFailed`, `jobFailed`,
`applicationFailed`, ...), shown as a toast. A service that writes rows emits
its `*Changed()` signal, and creates a notification for the other person when
the action concerns them (for example apply → the employer, accept → the
worker) through `NotificationsService`.

## Model roles

QML binds to model rows by role name, so these names are a contract between
C++ and QML:

- `JobsListModel`: `id`, `title`, `description`, `employerId`,
  `employerName`, `category`, `location`, `paymentType`, `payment`,
  `paymentDisplay`, `duration`, `remote`, `skills` (string list),
  `employerRating`, `savedByMe`, `createdAt`, `createdAtDisplay`, `minAge`,
  `durationKind`, `experienceLevel`, `status`, `isDemo`,
  `employerAvatarColor`, and when the work is: `scheduleKind`, `startDate`,
  `endDate`, `weekdays` (ISO numbers), `startTime`, `endTime` (`HH:MM`) and
  `scheduleText` (all empty without a schedule). Filter properties:
  `searchTerm`, `category`, `location`, `minPayment`, `remoteOnly`,
  `durationKind`, `experienceLevel`, `paymentType`, `when` (`weekend`,
  `afterschool`, `summer`), `sortOrder` (setting one refreshes the list).
  `location` is a stored place or a whole area, `prague` or `outside`
  (`core/Locations.h`, which also holds the list of places and their order).
  The schedule rules and texts are `utils/Schedule.h`, as the website has
  them; a job whose last day has passed leaves every list but My jobs.
- `ApplicationsListModel`: `id`, `jobId`, `jobTitle`, `workerId`,
  `workerName`, `employerId`, `employerName`, `coverMessage`, `status`,
  `createdAt`, `createdAtDisplay`, `updatedAt`, `updatedAtDisplay`,
  `payment`, `paymentDisplay`, `paymentType`, `isDemo`, `workerAvatarColor`,
  `employerAvatarColor`, `jobStatus`, `shortlisted` (pending and shortlisted
  by the employer), `shortlistedAt`, `workerConfirmed` (the worker said the
  job happened), `cancelReason` and `cancelledBy` (`worker` or `employer`, for
  cancelled work). Modes `Mine`, `ReceivedByMe`, `ForJob`
  (with `jobFilter`); `statusFilter` (`""` is all).
- `ReviewsListModel`: `id`, `jobId`, `jobTitle`, `reviewerId`, `reviewerName`,
  `rating`, `comment`, `createdAt`, `createdAtDisplay`, `reviewerAvatarColor`,
  `confirmedJob` (the worker confirmed the job happened). A review hidden after
  reports or removed by a moderator is never in it.
- `ConversationsListModel`: `id`, `otherUserId`, `otherUserName`,
  `otherUserAvatarColor`, `otherUserInitials`, `jobId`, `jobTitle`,
  `jobIsDemo`, `lastMessage`, `lastMessageAt`, `lastMessageDisplay`,
  `unreadCount`; ordered by the last message, newest first.
- `MessagesListModel`: `id`, `senderId`, `mine`, `body`, `createdAt`,
  `createdAtDisplay`, `reported`.

`JobsService::jobById(id)` returns a map with the `JobsListModel` role names
(plus `durationKind`, `experienceLevel` and `unavailable`, and `durationDiffers`
and `ended` for the job page's When line), so a job detail page can use the
same keys as a list row.

Employer badges: job rows and `jobById` carry `employerVerification`
(`company`, `person`, `none` when the server says not verified, `""` when it
isn't known) and `employerCompanyName`, read from the employer's `users` row
(`fmt::verificationKind`). `ProfilesService::publicProfile` has the same as
`verification` and `companyName`, `badgeOf(userId)` gives just the badge, and
`ownVerification()` the signed-in employer's own status line with its website
button. `qml/components/VerificationBadge.qml` draws the badge everywhere
(job rows, the job page, profiles, the chat header), worded as on the website.
Short of room, a company's badge wraps onto a second line on the job page and
profiles, and leaves out the name ("Verified company") on job rows and in the
chat header; on a job row the badge takes a line of its own under the employer.

## Database

`mw::Database::instance()` owns one `QSqlDatabase` connection to a file in
`QStandardPaths::AppLocalDataLocation` (`gigvanta.db` for offline and demo
use), and sets `PRAGMA foreign_keys = ON` after opening. All queries use
`QSqlQuery::prepare()` and `bindValue()`. `Migrations::migrate()` reads the
schema version and applies versioned upgrades. `seed/schema.sql` is the
reference copy of the schema and stays in step with the migrations.

## Passwords of local accounts

`mw::PasswordHasher::hash(password)` returns
`pbkdf2$sha256$100000$<base64 salt>$<base64 hash>` (PBKDF2-SHA256, 100 000
iterations, 16-byte random salt, 32-byte key). `verify()` recomputes with the
stored salt and compares in constant time; `isValid()` checks the shape.
Online accounts are handled by Supabase Auth instead.

## QML conventions

- Never hard-code a colour, a padding or margin, or a font size: read them
  from `Theme.*` (values and rules in [BRAND.md](BRAND.md)). Text that names
  fixed things (statuses, categories) comes from `Labels`.
- Components expose their public API as properties and signals at the top
  and don't rely on parent scope.
- Lists live in a `Flickable`, and every list has an empty state and a
  loading state.
- Motion uses `Theme.animFast/animMedium/animSlow`, which are 0 when Reduce
  motion is on.

## Code rules

- No raw `new`/`delete` outside QObject parent trees; other objects use
  `std::unique_ptr` or containers.
- Prepared statements only; SQL is never built from user text.
- Input is validated at the service boundary (for example empty email,
  payment ≤ 0, rating outside 1..5).
- No printing to stdout; use `qDebug()`, `qInfo()`, `qWarning()`.
- `#pragma once` header guards; project includes are relative to `src/`.
- Signals are connected with the function-pointer syntax, never the
  `SIGNAL()`/`SLOT()` macros.
- List models implement `roleNames()` and `data()` for every role above.
