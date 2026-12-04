# Gigvanta — Agent implementation contract

> Gigvanta was called MicroWork up to version 1.0.0; internal names (the `mw` namespace,
> the `MicroWork` QML module URI, `MW_*` variables, the repository) keep the old name.

**This document is the single source of truth. Every agent reads this before writing code.**

Gigvanta is a Qt 6.5+ / QML desktop application written in C++20 that connects young people
with local short-term jobs (Fiverr-meets-local-tutoring). The user will compile and run it on
**Windows** using Qt 6.5 or newer, CMake 3.24+, and MSVC 2022 (or MinGW). The app has to compile
cleanly, run offline against a local SQLite database, and look like a serious startup product
(Linear / Stripe quality bar).

This brief defines the file layout, naming conventions, public APIs, and QML/C++ interop
contract so parallel agents can work without colliding or drifting.

---

## 1. Toolchain assumptions

* Qt 6.5+, modules: `Core Gui Qml Quick QuickControls2 Sql Network Test`
* Build system: CMake 3.24+ (`qt_add_executable`, `qt_add_qml_module`)
* Language: C++20 (`CXX_STANDARD 20`)
* Platforms: Windows + macOS. No POSIX-only APIs. No `_popen`, no `fork()`.
* Password hashing: `QPasswordDigestor::deriveKeyPbkdf2` — NO external crypto dependency.
* No third-party libraries beyond Qt and the C++ standard library.

## 2. Directory layout — every file lives in exactly one owner's lane

```
/home/user/microwork/
├── CMakeLists.txt                    # owner: foundation (inline)
├── README.md                         # owner: foundation (inline)
├── .gitignore                        # owner: foundation (inline)
├── AGENT_BRIEF.md                    # this file
├── main.cpp                          # owner: foundation (inline) → re-touched by integration pass
├── src/
│   ├── core/
│   │   ├── AppContext.h / .cpp       # owner: foundation (inline) → re-touched by integration pass
│   │   ├── Session.h / .cpp          # owner: auth agent
│   │   └── Settings.h / .cpp         # owner: foundation (inline) — persists theme + session
│   ├── db/
│   │   ├── Database.h / .cpp         # owner: db agent
│   │   └── Migrations.h / .cpp       # owner: db agent
│   ├── models/
│   │   ├── Job.h                     # owner: jobs agent
│   │   ├── JobsListModel.h / .cpp    # owner: jobs agent
│   │   ├── CategoriesListModel.h/.cpp # owner: jobs agent
│   │   ├── Application.h             # owner: applications agent
│   │   ├── ApplicationsListModel.h/.cpp # owner: applications agent
│   │   ├── Conversation.h            # owner: messaging agent
│   │   ├── Message.h                 # owner: messaging agent
│   │   ├── ConversationsListModel.h/.cpp # owner: messaging agent
│   │   ├── MessagesListModel.h / .cpp # owner: messaging agent
│   │   ├── Review.h                  # owner: extras agent
│   │   ├── ReviewsListModel.h / .cpp # owner: extras agent
│   │   ├── Notification.h            # owner: extras agent
│   │   ├── NotificationsListModel.h/.cpp # owner: extras agent
│   │   ├── SavedJobsListModel.h/.cpp # owner: extras agent
│   │   └── User.h                    # owner: auth agent
│   ├── services/
│   │   ├── AuthService.h / .cpp      # owner: auth agent
│   │   ├── JobsService.h / .cpp      # owner: jobs agent
│   │   ├── ApplicationsService.h/.cpp # owner: applications agent
│   │   ├── MessagingService.h / .cpp # owner: messaging agent
│   │   ├── ReviewsService.h / .cpp   # owner: extras agent
│   │   ├── SavedJobsService.h / .cpp # owner: extras agent
│   │   ├── NotificationsService.h/.cpp # owner: extras agent
│   │   └── SeedData.h / .cpp         # owner: seed agent
│   └── utils/
│       ├── PasswordHasher.h / .cpp   # owner: auth agent
│       └── Formatting.h / .cpp       # owner: foundation (inline)
├── qml/
│   ├── Main.qml                      # owner: pages agent (Main)
│   ├── pages/*.qml                   # one owner per page agent
│   ├── components/*.qml              # one owner per component agent
│   └── theme/
│       ├── Theme.qml                 # owner: theme-qml agent  (SINGLETON)
│       └── qmldir                    # owner: theme-qml agent
├── assets/
│   ├── icons/                        # left empty; QML draws icons with Shapes / text glyphs
│   └── fonts/                        # left empty; app uses system + Qt default fonts
├── seed/schema.sql                   # owner: db agent (reference copy of the schema)
├── tests/
│   ├── CMakeLists.txt                # owner: foundation (inline)
│   └── tst_password_hasher.cpp       # owner: auth agent
└── cmake/                            # reserved; may stay empty
```

**Hard rule**: an agent writes ONLY the files in its owner lane. It never edits foundation
files, and never edits another agent's files. If it needs something another agent owns, it
assumes the contract below and writes code against that contract.

## 3. Namespaces & QML registration

* All C++ code lives in namespace `mw` (short for MicroWork, the app's former name).
* QML module URI is `MicroWork` (internal; never shown), major version `1`.
* Every C++ class exposed to QML uses `QML_ELEMENT` or `QML_SINGLETON` + `QML_NAMED_ELEMENT`.
  Pair that with `QML_MODULE_MICROWORK` boilerplate: the CMakeLists registers them via
  `qt_add_qml_module(gigvanta URI MicroWork VERSION 1.0 ...)`.
* `AppContext` is registered as a `QML_SINGLETON` named `App`, so QML writes
  `import MicroWork` and then `App.auth.login(...)`.

## 4. AppContext — the hub

```cpp
namespace mw {
class AppContext : public QObject {
    Q_OBJECT
    QML_SINGLETON
    QML_NAMED_ELEMENT(App)
public:
    static AppContext* create(QQmlEngine*, QJSEngine*);   // QML_SINGLETON factory
    static AppContext* instance();

    Q_PROPERTY(mw::Session*             session         READ session         CONSTANT)
    Q_PROPERTY(mw::AuthService*         auth            READ auth            CONSTANT)
    Q_PROPERTY(mw::JobsService*         jobs            READ jobs            CONSTANT)
    Q_PROPERTY(mw::ApplicationsService* applications    READ applications    CONSTANT)
    Q_PROPERTY(mw::MessagingService*    messaging       READ messaging       CONSTANT)
    Q_PROPERTY(mw::SavedJobsService*    saved           READ saved           CONSTANT)
    Q_PROPERTY(mw::ReviewsService*      reviews         READ reviews         CONSTANT)
    Q_PROPERTY(mw::NotificationsService* notifications  READ notifications   CONSTANT)
    Q_PROPERTY(mw::Settings*            settings        READ settings        CONSTANT)

    // Pre-built models the UI can bind to directly.
    Q_PROPERTY(mw::JobsListModel*            allJobs        READ allJobs        CONSTANT)
    Q_PROPERTY(mw::JobsListModel*            myPostedJobs   READ myPostedJobs   CONSTANT)
    Q_PROPERTY(mw::JobsListModel*            recommended    READ recommended    CONSTANT)
    Q_PROPERTY(mw::CategoriesListModel*      categories     READ categories     CONSTANT)
    Q_PROPERTY(mw::ApplicationsListModel*    myApplications READ myApplications CONSTANT)
    Q_PROPERTY(mw::ApplicationsListModel*    receivedApps   READ receivedApps   CONSTANT)
    Q_PROPERTY(mw::SavedJobsListModel*       savedJobs      READ savedJobs      CONSTANT)
    Q_PROPERTY(mw::ConversationsListModel*   conversations  READ conversations  CONSTANT)
    Q_PROPERTY(mw::NotificationsListModel*   notificationsModel READ notificationsModel CONSTANT)
};
}
```

`AppContext::AppContext()` constructs all services (owning them with `this` as parent),
calls `Database::instance().open()`, runs `Migrations::migrate()`, instantiates the shared
models, then invokes `SeedData::populateIfEmpty()`.

## 5. Session

```cpp
namespace mw {
class Session : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool    loggedIn        READ loggedIn        NOTIFY changed)
    Q_PROPERTY(int     currentUserId   READ currentUserId   NOTIFY changed)
    Q_PROPERTY(QString currentUserName READ currentUserName NOTIFY changed)
    Q_PROPERTY(QString currentUserRole READ currentUserRole NOTIFY changed)   // "worker" | "employer"
    Q_PROPERTY(QString currentUserEmail READ currentUserEmail NOTIFY changed)
public:
    explicit Session(QObject* parent = nullptr);
    void setCurrentUser(int id, const QString& name, const QString& email, const QString& role);
    void clear();
    bool loggedIn() const { return m_id > 0; }
    int  currentUserId() const { return m_id; }
    QString currentUserName() const { return m_name; }
    QString currentUserEmail() const { return m_email; }
    QString currentUserRole() const { return m_role; }
signals:
    void changed();
private:
    int m_id = 0; QString m_name, m_email, m_role;
};
}
```

Session is NOT registered as a QML singleton — it is reached via `App.session`.

## 6. Services — public APIs agents MUST implement exactly as specified

All services inherit `QObject`, carry `Q_OBJECT`, and are passed a `Session*` in their
constructor so they know who is acting. They never store a user pointer; they read
`session->currentUserId()` at call time. They log errors with `qWarning()` and emit a
`xxxFailed(QString reason)` signal for UI toast surfacing.

### AuthService
```cpp
class AuthService : public QObject {
  Q_OBJECT
public:
  explicit AuthService(Session* session, QObject* parent = nullptr);
  Q_INVOKABLE void registerUser(const QString& fullName, const QString& email,
                                const QString& password, const QString& role);
  Q_INVOKABLE void login(const QString& email, const QString& password);
  Q_INVOKABLE void logout();
  Q_INVOKABLE void loginAsDemo(const QString& demoKey);   // "worker1","worker2","employer1","employer2"
signals:
  void registerSucceeded(int userId);
  void registerFailed(QString reason);
  void loginSucceeded(int userId);
  void loginFailed(QString reason);
  void loggedOut();
};
```

### JobsService + JobsListModel
```cpp
class JobsService : public QObject {
  Q_OBJECT
public:
  explicit JobsService(Session* session, QObject* parent = nullptr);
  Q_INVOKABLE int  createJob(const QVariantMap& fields);  // keys: title,description,category,location,paymentType,payment,duration,remote,skills
  Q_INVOKABLE void updateJob(int jobId, const QVariantMap& fields);
  Q_INVOKABLE void deleteJob(int jobId);
  Q_INVOKABLE QVariantMap jobById(int id) const;
  Q_INVOKABLE double employerRating(int employerId) const;  // 0..5, 0 if none yet
signals:
  void jobsChanged();
  void jobCreated(int jobId);
  void jobFailed(QString reason);
};

// Column roles — these numeric values are NOT exposed; QML uses role names.
class JobsListModel : public QAbstractListModel {
  Q_OBJECT
public:
  enum Mode { AllOpen, MyPosted, Recommended, Filtered };
  explicit JobsListModel(Mode mode, Session* session, JobsService* svc, QObject* parent = nullptr);

  // QML-mutable filter fields — refreshing is automatic on setter.
  Q_PROPERTY(QString searchTerm READ searchTerm WRITE setSearchTerm NOTIFY filterChanged)
  Q_PROPERTY(QString category   READ category   WRITE setCategory   NOTIFY filterChanged)
  Q_PROPERTY(QString location   READ location   WRITE setLocation   NOTIFY filterChanged)
  Q_PROPERTY(double  minPayment READ minPayment WRITE setMinPayment NOTIFY filterChanged)
  Q_PROPERTY(bool    remoteOnly READ remoteOnly WRITE setRemoteOnly NOTIFY filterChanged)

  // Roles (use these NAMES in QML — model.roleName):
  //   id, title, description, employerId, employerName, category, location,
  //   paymentType, payment, paymentDisplay, duration, remote, skills (QStringList),
  //   employerRating, savedByMe, createdAt, createdAtDisplay
  QHash<int, QByteArray> roleNames() const override;
  int  rowCount(const QModelIndex& = {}) const override;
  QVariant data(const QModelIndex&, int role) const override;
  Q_INVOKABLE QVariantMap get(int row) const;
  Q_INVOKABLE void refresh();
signals:
  void filterChanged();
};
```

### ApplicationsService + ApplicationsListModel
```cpp
class ApplicationsService : public QObject {
  Q_OBJECT
public:
  explicit ApplicationsService(Session* session, QObject* parent = nullptr);
  Q_INVOKABLE void apply(int jobId, const QString& coverMessage);
  Q_INVOKABLE void withdraw(int applicationId);
  Q_INVOKABLE void acceptApplication(int applicationId);
  Q_INVOKABLE void rejectApplication(int applicationId);
  Q_INVOKABLE void markInProgress(int applicationId);
  Q_INVOKABLE void markCompleted(int applicationId);
  Q_INVOKABLE bool hasApplied(int jobId) const;
signals:
  void applicationsChanged();
  void applicationCreated(int id);
  void applicationFailed(QString reason);
};

class ApplicationsListModel : public QAbstractListModel {
  Q_OBJECT
public:
  enum Mode { Mine, ReceivedByMe, ForJob };
  explicit ApplicationsListModel(Mode, Session*, ApplicationsService*, QObject* parent = nullptr);

  // Roles: id, jobId, jobTitle, workerId, workerName, employerId, employerName,
  //        coverMessage, status, createdAt, createdAtDisplay, payment, paymentDisplay
  Q_PROPERTY(int jobFilter READ jobFilter WRITE setJobFilter NOTIFY jobFilterChanged)   // ForJob mode
  Q_PROPERTY(QString statusFilter READ statusFilter WRITE setStatusFilter NOTIFY filterChanged) // "" = all
  Q_INVOKABLE void refresh();
  Q_INVOKABLE QVariantMap get(int row) const;
};
```

### MessagingService + models
```cpp
class MessagingService : public QObject {
  Q_OBJECT
public:
  explicit MessagingService(Session*, QObject* parent = nullptr);
  Q_INVOKABLE int  openConversation(int otherUserId, int jobId = 0);    // returns conversationId
  Q_INVOKABLE void sendMessage(int conversationId, const QString& body);
  Q_INVOKABLE void markRead(int conversationId);
  Q_INVOKABLE int  unreadCount() const;
signals:
  void messagesChanged();
  void messageSent(int conversationId);
  void unreadCountChanged();
};

class ConversationsListModel : public QAbstractListModel {
  Q_OBJECT
public:
  // Roles: id, otherUserId, otherUserName, jobId, jobTitle, lastMessage,
  //        lastMessageAt, lastMessageDisplay, unreadCount
  explicit ConversationsListModel(Session*, MessagingService*, QObject* parent = nullptr);
  Q_INVOKABLE void refresh();
  Q_INVOKABLE QVariantMap get(int row) const;
};

class MessagesListModel : public QAbstractListModel {
  Q_OBJECT
public:
  // Roles: id, senderId, mine, body, createdAt, createdAtDisplay
  explicit MessagesListModel(Session*, MessagingService*, QObject* parent = nullptr);
  Q_PROPERTY(int conversationId READ conversationId WRITE setConversationId NOTIFY conversationChanged)
  Q_INVOKABLE void refresh();
};
```

### Extras — SavedJobsService, ReviewsService, NotificationsService
```cpp
class SavedJobsService : public QObject {
  Q_OBJECT
public:
  explicit SavedJobsService(Session*, QObject* parent = nullptr);
  Q_INVOKABLE void toggle(int jobId);
  Q_INVOKABLE bool isSaved(int jobId) const;
signals:
  void changed();
};

class ReviewsService : public QObject {
  Q_OBJECT
public:
  explicit ReviewsService(Session*, QObject* parent = nullptr);
  Q_INVOKABLE void addReview(int targetUserId, int jobId, int rating, const QString& comment);
  Q_INVOKABLE double averageRating(int targetUserId) const;
signals:
  void changed();
  void reviewFailed(QString reason);
};

class NotificationsService : public QObject {
  Q_OBJECT
public:
  explicit NotificationsService(Session*, QObject* parent = nullptr);
  Q_INVOKABLE void push(int userId, const QString& kind, const QString& title,
                        const QString& body, int linkId = 0);
  Q_INVOKABLE void markAllRead();
  Q_INVOKABLE int  unreadCount() const;
signals:
  void changed();
  void unreadCountChanged();
};
```

Any service that writes rows should emit its `*Changed()` signal and should also
call `NotificationsService::push(...)` for the relevant other user if the action creates
one (e.g. apply → employer gets a notification; accept → worker gets a notification).
The NotificationsService instance is reachable via `AppContext::instance()->notifications()`.

## 7. Database contract

`mw::Database::instance()` returns a singleton owning a single QSqlDatabase connection
opened at `QStandardPaths::AppLocalDataLocation + "/gigvanta.db"` (directory created if
missing). It always sets `PRAGMA foreign_keys = ON;` after opening. All queries use
`QSqlQuery` with `prepare()` + `bindValue()`. `Migrations::migrate()` reads
`meta.schema_version` and applies versioned upgrades; initial version is 1 (full schema
below). See `seed/schema.sql` for the canonical schema — the migration C++ MUST stay in
sync with that SQL file.

## 8. Password hashing

`mw::PasswordHasher::hash(password)` returns a string of the form
`pbkdf2$sha256$100000$<base64 salt>$<base64 hash>` using `QPasswordDigestor::deriveKeyPbkdf2`,
`QCryptographicHash::Sha256`, 100 000 iterations, a 16-byte random salt from
`QRandomGenerator::system()`, and a 32-byte derived key. `verify(password, stored)` parses
the stored string and recomputes with the embedded salt, then constant-time compares. A
helper `isValid(stored)` returns true for well-formed stored strings.

## 9. Theme — QML singleton

`qml/themes/Theme.qml` is a `pragma Singleton` QML object exposing color + spacing + font
properties for the whole UI. Switching theme is `Theme.dark = !Theme.dark` from any component
(it is backed by Settings so the choice persists). The tokens below are a summary; the
source of truth is `qml/themes/Theme.qml` and the brand rules in
`docs/superpowers/specs/2026-12-04-gigvanta-brand-design.md`. Palette (contrast-checked; lime is a fill, never text on light):

| Role                  | Dark                  | Light                 |
|-----------------------|-----------------------|-----------------------|
| background            | `#111310` ink         | `#F5F5EF`             |
| surface               | `#292D27`             | `#FFFFFF`             |
| surfaceAlt            | `#32372F`             | `#ECECE4`             |
| border                | `#2E332C`             | `#E2E2D9`             |
| text                  | `#F2F3EC`             | `#111310`             |
| textMuted             | `#ABB1A4`             | `#50564C`             |
| accent (fill)         | `#C5F653` lime        | `#C5F653` lime        |
| accentText / indicator| `#C5F653`             | `#4A6400` olive       |
| textOnAccent          | `#111310`             | `#111310`             |
| success               | `#6FD9B4`             | `#187552`             |
| warning               | `#F4BD50`             | `#8C5B00`             |
| danger                | `#FF8A7A`             | `#C2362B`             |

Spacing scale: `spacingXS=4, spacingSM=8, spacingMD=12, spacingLG=16, spacingXL=24,
spacingXXL=40, spacing3XL=56, spacing4XL=80`. Radii: `radiusXS=3, radiusSM=8, radiusMD=12,
radiusXL=16`. Font sizes: `fontXS=12, fontSM=13, fontMD=14, fontLG=16, fontXL=22, fontXXL=32,
fontHero=44, fontDisplay=60`. Fonts: Space Grotesk for headings (`Theme.headingFamily`) and
Inter for body text (`Theme.fontFamily`), both bundled OFL fonts registered in `main.cpp`;
never name another family. Motion: `Theme.animFast/animMedium/animSlow` (140/180/220 ms, 0
with Reduce motion).

**Consistency rule for every QML file**: never hardcode a color, a padding/margin, or a
font size — always read from `Theme.*`. Rounded corners use `radius: Theme.radiusMD` (etc).

## 10. QML component conventions

* File names are PascalCase; file-based QML components (no `QtQuick.Controls` inheritance
  issues). Public QML components live under `qml/components/` and `qml/pages/`. The qmldir
  is NOT hand-written — `qt_add_qml_module` autogenerates it.
* Components ALWAYS expose a clear public API via properties/signals at the top. No
  reliance on parent scope.
* Pages receive the `stack` (a `StackView`) via a property if they need to push/pop, and
  the top-level `Main.qml` passes it in.
* No animation longer than 250 ms. Use `Behavior on <property> { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }`.
* Interactive controls show a subtle hover state via `HoverHandler` + opacity/color shifts.
* Lists/grids live inside a `Flickable` — never free-scrolling. Every list has an
  EmptyState fallback when empty and a LoadingIndicator when a refresh is pending (service
  will emit a signal).

## 11. Pages & their main responsibilities

* **Login.qml / Register.qml** — email + password + role picker; "Try as demo" buttons wire to `App.auth.loginAsDemo("worker1")` etc. Form validation. Shown while `!App.session.loggedIn`.
* **Main.qml** — root ApplicationWindow (1280×800 default, min 1024×640). Draws Sidebar + TopBar + StackView content area. Chooses between an authentication layer and the main app layer based on `App.session.loggedIn`.
* **Home.qml** — personalised greeting, StatCard row (Applications, Completed, Earnings),
  horizontal scroller of popular categories, list of "Recommended opportunities" (uses
  `App.recommended`), and a small BarChart of application activity. Role-aware: employer
  sees "Applicants this week", "Active jobs", "Reviews given".
* **FindWork.qml** — marketplace. Top SearchField + FilterPanel (category chip row,
  location ComboBox, min payment slider, remote checkbox) bound to `App.allJobs`'s filter
  properties. Grid/list of JobCards. Clicking a card navigates to JobDetail.
* **JobDetail.qml** — full job view with Apply button (hides for employers / own jobs /
  already applied), Save toggle, employer rating/reviews, message employer button.
* **PostJob.qml** — employer-only; form bound to `App.jobs.createJob(...)`; validation.
* **MyApplications.qml** — worker-only; tabbed by status.
* **SavedJobs.qml** — bound to `App.savedJobs`.
* **Messages.qml** — split pane: left ConversationsListModel, right MessagesListModel
  for the selected conversation, text input + send button.
* **Profile.qml** — editable profile (bio, skills, location, phone), earnings summary,
  reviews received. Employer sees their posted jobs tab.
* **Settings.qml** — theme toggle, age-restriction setting, prohibited category toggles,
  privacy toggles, "wipe local database and re-seed" button (confirmation dialog).

## 12. Seed data

`SeedData::populateIfEmpty()` is called from AppContext after migration. If `users` is
empty it creates:
* 2 worker accounts — login `worker1@demo.cz` / `worker2@demo.cz`, password `demo1234`,
  names "Eva Novak" and "Jakub Horak".
* 2 employer accounts — `employer1@demo.cz` / `employer2@demo.cz`, password `demo1234`,
  names "Prague Language School" and "Café Novák".
* 30 jobs located in Prague drawn from the categories in §6 of the spec, with realistic
  CZK pricing (examples: Mathematics tutoring 350 Kč/h, Dog walking 200 Kč/h, Website
  development 3 500 Kč fixed, Event assistant 250 Kč/h, English tutoring 400 Kč/h, Graphic
  design 1 500 Kč fixed, etc.). Mix hourly + fixed, remote + in-person, and spread posting
  times over the last 14 days using `QDateTime::currentSecsSinceEpoch() - i*3600*n`.
* A handful of sample applications, messages, reviews, and notifications tying demo
  workers to demo jobs so the UI has something to render immediately.
* All demo data is flagged by prefixing descriptions with "(Demo)" — pages render a
  "Demonstration data" ribbon on any job whose description starts with "(Demo)".

## 13. Formatting helpers (`src/utils/Formatting.h`)

```cpp
namespace mw::fmt {
  QString money(double amountCzk, const QString& suffix = {});   // "350 Kč", "1 500 Kč/h"
  QString payment(const QString& type, double amount);           // delegates to money
  QString relativeTime(qint64 unixSecs);                         // "2 h ago", "yesterday"
  QString absoluteTime(qint64 unixSecs);                         // "25 Nov 2026, 09:14"
  QString initials(const QString& fullName);                     // "Eva Novak" → "EN"
}
```

## 14. Quality rules every agent must honour

* **No TODOs** in shipped code. If a service cannot do something, it emits `*Failed(reason)`.
* **No raw `new` / `delete`** outside of QObject ownership trees. QObjects use parent
  ownership. Non-QObjects use `std::unique_ptr` / `std::vector`.
* **Prepared statements only**. Never string-interpolate SQL.
* **Validate input** at the service boundary; reject obviously bad data (e.g. empty email,
  payment ≤ 0, rating out of 1..5).
* **No printing to stdout**. Use `qDebug() / qInfo() / qWarning()`.
* **Includes**: `#include <QtModule/QClass>` form when possible, project headers with
  `"path/From/src.h"` RELATIVE to `src/`.
* **Header guards**: `#pragma once`.
* **Signals use normalized signatures**. Never connect by `SIGNAL()/SLOT()` macros.
* **ListModels** must implement `roleNames()` and `data()` for every documented role; they
  may use `QVector<Row>` as backing storage reloaded by `refresh()`.
