#pragma once

#include <QString>
#include <QStringList>

#include <functional>

class QLockFile;
class QSettings;

// Carries a person's data over from MicroWork (the app's name up to 1.0.0)
// to Gigvanta.
//
// MicroWork kept its data in QStandardPaths::AppLocalDataLocation for the
// organisation/application "MicroWork"/"MicroWork":
//   Windows  %LOCALAPPDATA%\MicroWork\MicroWork
//   macOS    ~/Library/Application Support/MicroWork/MicroWork
//   Linux    ~/.local/share/MicroWork/MicroWork
// (microwork.db, online-<id>.db, their -wal/-shm files) and its preferences
// and online session in QSettings for the same names (HKCU\Software\MicroWork
// on Windows, cz.microwork.MicroWork.plist on macOS, ~/.config/MicroWork on
// Linux). Gigvanta uses the same places under "Gigvanta"/"Gigvanta".
//
// On start, before anything opens a database, migrateFromMicroWork():
//   1. copies the old data folder to the new one when the new one has no
//      database yet and the old one has; every file is checked (size and
//      SHA-256) before the copy is put in place, in one rename;
//   2. copies the old settings when the new store is empty, or, right after
//      a data copy that had to wait (MicroWork was running, or a copy
//      failed), the keys Gigvanta hasn't set meanwhile; settings wait with
//      the data, so the online session never points at a database that
//      hasn't been copied yet;
//   3. hands the online session over: once Gigvanta holds MicroWork's
//      refresh token, it is removed from MicroWork's store, so the two apps
//      never both rotate one token (the server would then sign out both);
//   4. renames microwork.db to gigvanta.db in the new folder.
// The old folder and settings are never deleted or changed, except for a
// note (kMarkerFile) left in the old folder after a successful copy so it is
// not copied again, the handed-over refresh token, and a stale
// microwork.lock of a crashed MicroWork (which the check for a running
// MicroWork clears as MicroWork itself would). A failure leaves the old
// folder as it was and marks the new one (kPendingFile) so the next start
// tries again; databases Gigvanta created in between are then renamed
// aside (gigvanta.before-microwork-data-<time>.db with its -wal and -shm),
// never deleted, and only while no Gigvanta window has them open.
namespace mw::legacy {

inline constexpr const char* kLegacyName = "MicroWork";
inline constexpr const char* kLegacyDomain = "microwork.cz";
inline constexpr const char* kLegacyDatabase = "microwork.db";
inline constexpr const char* kMarkerFile = "COPIED-TO-GIGVANTA.txt";
// Left in the new folder when a copy failed or MicroWork was running, so the
// next start copies after all (setting aside the databases made meanwhile).
inline constexpr const char* kPendingFile = ".microwork-data-pending";

enum class Outcome {
    NothingToMigrate,   // no old data, or it was already copied
    NewHasData,         // the new folder already has a database: left alone
    LegacyInUse,        // MicroWork is running; try again next start
    GigvantaInUse,      // the copy waited and Gigvanta is open (its databases
                        // would be set aside under it); try again next start
    Migrated,
    Failed,             // old data untouched; retried next start; see error
};

struct Options {
    // Tests only: called after each file is copied into the staging folder
    // (path of the copy), before it is verified.
    std::function<void(const QString& copy)> afterCopy;
    // The new folder's gigvanta.lock as this start tried to take it (main()
    // takes it before migrating and holds it while it runs). A copy that
    // waited sets the databases made meanwhile aside only when this start
    // holds it: then no other window has them open, and none can start
    // using them until this one is done. Without it, migrateDataDir takes
    // the lock itself and holds it until it returns.
    QLockFile* runningLock = nullptr;
};

// True when dir holds a database file (*.db) directly inside it.
bool hasData(const QString& dir);

// Whether migrateDataDir would still copy oldDir to newDir (now or on a
// later start): oldDir has data that hasn't been copied, and newDir has no
// database yet or is marked to take the copy (kPendingFile).
bool copyStillToDo(const QString& oldDir, const QString& newDir);

// Takes the start lock (the data folder's gigvanta-start.lock) that windows
// starting together hold in turn until their database is open. Waits as
// long as the window holding it is alive and MicroWork's data may still be
// copied (copyStillToDo): that window may be copying, which can take
// minutes, and then sets aside the databases a window opened meanwhile.
// Otherwise waits waitMs at most, so a start that hangs elsewhere doesn't
// keep the next one out for good; returns whether the lock was taken.
bool takeStartLock(QLockFile& startLock, const QString& oldDir, const QString& newDir, int waitMs = 30000);

// Copies oldDir to newDir as described above. Skips the launcher's update
// downloads ("updates"), lock files and the marker. `setAside` receives the
// paths the databases made while the copy waited were renamed to.
Outcome migrateDataDir(const QString& oldDir, const QString& newDir,
                       QString* error = nullptr, const Options& options = {},
                       QStringList* setAside = nullptr);

enum class SettingsMode {
    IntoEmptyStore,   // copy everything, but only when `to` has no keys
    FillMissing,      // copy the keys `to` lacks; the online/ group only
                      // when `to` has no online/ key (a session is one unit)
};

// Copies keys from `from` into `to` as `mode` says. Returns the number of
// keys copied.
int migrateSettings(QSettings& from, QSettings& to, SettingsMode mode = SettingsMode::IntoEmptyStore);

// When `to` holds the same online/refreshToken as `from`, removes it from
// `from` (MicroWork's store). Returns true when it removed one.
bool handOverSession(QSettings& from, QSettings& to);

// In dir: renames microwork.db (and its -wal, -shm and -journal files) to
// gigvanta.db when there is no gigvanta.db yet. Returns true when dir then
// holds no microwork.db that still needs renaming.
bool adoptLegacyDatabaseName(const QString& dir);

// Where MicroWork kept its data on this computer.
QString legacyDataDir();

// What a start's migration did, for telling the person.
struct Report {
    Outcome outcome = Outcome::NothingToMigrate;
    QString oldDir;
    QString newDir;
    QStringList setAside;   // databases renamed aside (full paths)
    QString error;
};

// All of the above for the real locations. Call after the application's
// names are set and before the data folder is used, with the data folder's
// gigvanta.lock as main() tried to take it (see Options::runningLock).
Report migrateFromMicroWork(QLockFile* runningLock = nullptr);

// What to tell the person about a start's migration, shown in the window:
// stderr is unseen in a GUI app (and missing on Windows). Empty title and
// body when there is nothing to say: no old data, or a plain copy.
struct Notice { QString title; QString body; };
Notice noticeFor(const Report& report);

} // namespace mw::legacy
