#include "core/LegacyData.h"

#include <algorithm>

#include "database/Database.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QLockFile>
#include <QRandomGenerator>
#include <QScopeGuard>
#include <QSettings>
#include <QStandardPaths>

namespace mw::legacy {

namespace {

QByteArray sha256Of(const QString& path, qint64* size)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return {};
    QCryptographicHash hash(QCryptographicHash::Sha256);
    if (!hash.addData(&f)) return {};
    if (size) *size = f.size();
    return hash.result();
}

// Files and folders that belong to a running copy or the launcher, not to the
// person: never carried over.
bool skipped(const QString& relativePath)
{
    const QString first = relativePath.section(QLatin1Char('/'), 0, 0);
    if (first == QLatin1String("updates")) return true;              // launcher downloads
    if (relativePath == QLatin1String(kMarkerFile) || relativePath == QLatin1String(kPendingFile)) return true;
    return !relativePath.contains(QLatin1Char('/')) && relativePath.endsWith(QLatin1String(".lock"));
}

// Copies every file under from into to (which exists and is empty) and checks
// each copy. False with *error set on the first problem.
bool copyVerified(const QString& from, const QString& to, const Options& options, QString* error)
{
    const QDir src(from);
    QDirIterator it(from, QDir::Files | QDir::Hidden | QDir::NoDotAndDotDot | QDir::NoSymLinks,
                    QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString path = it.next();
        const QString rel = src.relativeFilePath(path);
        if (skipped(rel)) continue;
        const QString copy = QDir(to).filePath(rel);
        if (!QDir().mkpath(QFileInfo(copy).absolutePath()) || !QFile::copy(path, copy)) {
            *error = QStringLiteral("could not copy %1").arg(rel);
            return false;
        }
        if (options.afterCopy) options.afterCopy(copy);
        qint64 sizeA = -1, sizeB = -2;
        const QByteArray a = sha256Of(path, &sizeA);
        const QByteArray b = sha256Of(copy, &sizeB);
        if (a.isEmpty() || a != b || sizeA != sizeB) {
            *error = QStringLiteral("the copy of %1 doesn't match the original").arg(rel);
            return false;
        }
    }
    return true;
}

} // namespace

bool hasData(const QString& dir)
{
    return !QDir(dir).entryList({ QStringLiteral("*.db") }, QDir::Files | QDir::Hidden).isEmpty();
}

bool copyStillToDo(const QString& oldDir, const QString& newDir)
{
    const QString oldPath = QDir::cleanPath(oldDir);
    const QString newPath = QDir::cleanPath(newDir);
    if (oldPath.isEmpty() || newPath.isEmpty() || oldPath == newPath) return false;
    if (!hasData(oldPath) || QFileInfo::exists(QDir(oldPath).filePath(QLatin1String(kMarkerFile)))) return false;
    return !hasData(newPath) || QFileInfo::exists(QDir(newPath).filePath(QLatin1String(kPendingFile)));
}

bool takeStartLock(QLockFile& startLock, const QString& oldDir, const QString& newDir, int waitMs)
{
    // Only a window that is gone leaves a stale lock: by default a lock held
    // longer than 30 s counted as stale, and a window waiting for a long
    // copy opened gigvanta.db just before the copy set it aside.
    startLock.setStaleLockTime(0);
    while (!startLock.tryLock(waitMs)) {
        if (startLock.error() != QLockFile::LockFailedError) return false;   // can't lock at all
        if (!copyStillToDo(oldDir, newDir)) return false;
    }
    return true;
}

Outcome migrateDataDir(const QString& oldDir, const QString& newDir, QString* error, const Options& options,
                       QStringList* setAside)
{
    QString why;
    if (!error) error = &why;
    const QString oldPath = QDir::cleanPath(oldDir);
    const QString newPath = QDir::cleanPath(newDir);

    if (oldPath.isEmpty() || newPath.isEmpty() || oldPath == newPath) return Outcome::NothingToMigrate;
    if (!hasData(oldPath) || QFileInfo::exists(QDir(oldPath).filePath(QLatin1String(kMarkerFile))))
        return Outcome::NothingToMigrate;
    // A database in the new folder is Gigvanta's own, unless an earlier copy
    // didn't happen and the app started with a fresh database meanwhile.
    const QString pendingFile = QDir(newPath).filePath(QLatin1String(kPendingFile));
    const bool pending = QFileInfo::exists(pendingFile);
    if (hasData(newPath) && !pending) return Outcome::NewHasData;

    // From here on, a failure is remembered so the next start tries again,
    // even though this start goes on to create a fresh database.
    auto rememberFailure = [&] {
        if (!QDir().mkpath(newPath)) return;
        QFile f(pendingFile);
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
            f.write("Gigvanta could not copy MicroWork's data yet and will try again on its next start.\n");
    };

    // A running MicroWork holds this lock; its database may be mid-write.
    QLockFile running(QDir(oldPath).filePath(QStringLiteral("microwork.lock")));
    if (!running.tryLock(0) && running.error() == QLockFile::LockFailedError) {
        rememberFailure();
        return Outcome::LegacyInUse;
    }
    running.unlock();
    // The databases made while the copy waited are set aside below; a
    // Gigvanta window still open has them open and would go on writing to
    // the set-aside files. Its lock is the one main() holds while it runs.
    // It is held from this check until the databases are in place (by main()
    // for as long as this window runs): released in between, a window
    // starting meanwhile opened gigvanta.db while it was being set aside.
    QLockFile ownLock(QDir(newPath).filePath(QStringLiteral("gigvanta.lock")));
    if (pending) {
        if (options.runningLock) {
            if (!options.runningLock->isLocked()) return Outcome::GigvantaInUse;
        } else {
            ownLock.setStaleLockTime(0);   // a long-running window's lock is not stale
            if (!QDir().mkpath(newPath)
                || (!ownLock.tryLock(0) && ownLock.error() == QLockFile::LockFailedError))
                return Outcome::GigvantaInUse;
        }
    }
    auto failed = qScopeGuard(rememberFailure);

    // Copy into a staging folder beside the new one, so the new folder only
    // ever appears complete (one rename on the same volume).
    const QFileInfo target(newPath);
    const QString parent = target.absolutePath();
    if (!QDir().mkpath(parent)) {
        *error = QStringLiteral("cannot create %1").arg(parent);
        return Outcome::Failed;
    }
    const QString stage = QDir(parent).filePath(
        QStringLiteral(".%1-migrating-%2").arg(target.fileName())
            .arg(QRandomGenerator::system()->generate(), 8, 16, QLatin1Char('0')));
    if (!QDir().mkpath(stage)) {
        *error = QStringLiteral("cannot create %1").arg(stage);
        return Outcome::Failed;
    }
    auto cleanup = qScopeGuard([stage] { QDir(stage).removeRecursively(); });

    if (!copyVerified(oldPath, stage, options, error)) return Outcome::Failed;

    if (pending) {
        // The databases Gigvanta made while it waited are set aside, not
        // deleted, so the copied ones take their place.
        const QString suffix = QStringLiteral(".before-microwork-data-%1")
                                   .arg(QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd-HHmmss")));
        const QStringList dbFiles = QDir(newPath).entryList(
            { QStringLiteral("*.db"), QStringLiteral("*.db-wal"), QStringLiteral("*.db-shm"), QStringLiteral("*.db-journal") },
            QDir::Files | QDir::Hidden);
        for (const QString& f : dbFiles) {
            if (f.contains(QLatin1String(".before-microwork-data-"))) continue;   // set aside before
            // The mark goes before ".db", so a database and its -wal, -shm
            // and -journal files stay a set SQLite opens together
            // (gigvanta.before-….db, gigvanta.before-….db-wal).
            const qsizetype ext = f.lastIndexOf(QLatin1String(".db"));
            const QString aside = f.left(ext) + suffix + f.mid(ext);
            if (!QFile::rename(QDir(newPath).filePath(f), QDir(newPath).filePath(aside))) {
                *error = QStringLiteral("cannot set %1 aside").arg(f);
                return Outcome::Failed;
            }
            if (setAside && aside.endsWith(QLatin1String(".db"))) *setAside << QDir(newPath).filePath(aside);
        }
    }

    if (!QFileInfo::exists(newPath)) {
        if (!QDir().rename(stage, newPath)) {
            *error = QStringLiteral("cannot move the copy to %1").arg(newPath);
            return Outcome::Failed;
        }
    } else {
        // The new folder exists without a database (a lock file or the
        // launcher's empty updates folder): move the copied items in, keeping
        // anything already there.
        const QStringList items = QDir(stage).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot);
        QStringList moved;
        for (const QString& item : items) {
            const QString dest = QDir(newPath).filePath(item);
            if (QFileInfo::exists(dest)) continue;
            if (!QDir().rename(QDir(stage).filePath(item), dest)) {
                // Undo, so the next start sees an empty new folder again.
                for (const QString& m : std::as_const(moved)) QDir().rename(QDir(newPath).filePath(m), QDir(stage).filePath(m));
                *error = QStringLiteral("cannot move %1 into %2").arg(item, newPath);
                return Outcome::Failed;
            }
            moved << item;
        }
    }
    failed.dismiss();
    QFile::remove(pendingFile);

    // Leave a note in the old folder so it isn't copied again (e.g. after the
    // person deletes Gigvanta's data on purpose). Best effort: without it the
    // next start sees the new database and does nothing anyway.
    QFile note(QDir(oldPath).filePath(QLatin1String(kMarkerFile)));
    if (note.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        note.write(QStringLiteral(
            "MicroWork is now called Gigvanta.\n\n"
            "On %1 Gigvanta copied the data in this folder to\n  %2\nand uses that copy from now on.\n\n"
            "This folder was left as it was, as a backup. You can delete it.\n")
            .arg(QDateTime::currentDateTime().toString(Qt::ISODate), QDir::toNativeSeparators(newPath))
            .toUtf8());
    }
    return Outcome::Migrated;
}

int migrateSettings(QSettings& from, QSettings& to, SettingsMode mode)
{
    from.setFallbacksEnabled(false);
    to.setFallbacksEnabled(false);
    const QStringList existing = to.allKeys();
    if (mode == SettingsMode::IntoEmptyStore && !existing.isEmpty()) return 0;
    const QString online = QStringLiteral("online/");
    const bool hasSession = std::any_of(existing.cbegin(), existing.cend(),
                                        [&](const QString& k) { return k.startsWith(online); });
    int copied = 0;
    for (const QString& key : from.allKeys()) {
        if (existing.contains(key)) continue;
        if (hasSession && key.startsWith(online)) continue;
        to.setValue(key, from.value(key));
        ++copied;
    }
    to.sync();
    return copied;
}

bool handOverSession(QSettings& from, QSettings& to)
{
    const QString key = QStringLiteral("online/refreshToken");
    const QString token = from.value(key).toString();
    if (token.isEmpty() || to.value(key).toString() != token) return false;
    from.remove(key);
    from.sync();
    return from.status() == QSettings::NoError;
}

bool adoptLegacyDatabaseName(const QString& dir)
{
    const QDir d(dir);
    const QString oldDb = QString::fromLatin1(kLegacyDatabase);
    const QString newDb = QString::fromLatin1(Database::kDemoFile);
    if (!QFileInfo::exists(d.filePath(oldDb))) return true;
    if (QFileInfo::exists(d.filePath(newDb))) return false;   // both: keep the new one, leave the old alone

    // The main file last: until it moves, the old name is still the database.
    const QStringList suffixes = { QStringLiteral("-wal"), QStringLiteral("-shm"), QStringLiteral("-journal"), QString() };
    QStringList renamed;
    for (const QString& suffix : suffixes) {
        const QString from = d.filePath(oldDb + suffix);
        if (!QFileInfo::exists(from)) continue;
        const QString to = d.filePath(newDb + suffix);
        QFile::remove(to);   // a stray -wal/-shm without its database is meaningless
        if (!QFile::rename(from, to)) {
            for (const QString& s : std::as_const(renamed)) QFile::rename(d.filePath(newDb + s), d.filePath(oldDb + s));
            qWarning("Gigvanta: could not rename %s", qUtf8Printable(from));
            return false;
        }
        renamed << suffix;
    }
    return true;
}

QString legacyDataDir()
{
    // QStandardPaths builds the folder from the application's names, so ask
    // it with MicroWork's names for a moment.
    const QString org = QCoreApplication::organizationName();
    const QString app = QCoreApplication::applicationName();
    QCoreApplication::setOrganizationName(QString::fromLatin1(kLegacyName));
    QCoreApplication::setApplicationName(QString::fromLatin1(kLegacyName));
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    QCoreApplication::setOrganizationName(org);
    QCoreApplication::setApplicationName(app);
    return dir;
}

Report migrateFromMicroWork(QLockFile* runningLock)
{
    const QString newDir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    const QString oldDir = legacyDataDir();

    Report report;
    report.oldDir = oldDir;
    report.newDir = newDir;
    QString& error = report.error;
    Options options;
    options.runningLock = runningLock;
    const Outcome outcome = migrateDataDir(oldDir, newDir, &error, options, &report.setAside);
    report.outcome = outcome;
    switch (outcome) {
    case Outcome::Migrated:
        qInfo("Gigvanta: copied your MicroWork data from %s", qUtf8Printable(QDir::toNativeSeparators(oldDir)));
        break;
    case Outcome::Failed:
        qWarning("Gigvanta: could not copy your MicroWork data (%s); it is still in %s",
                 qUtf8Printable(error), qUtf8Printable(QDir::toNativeSeparators(oldDir)));
        break;
    case Outcome::LegacyInUse:
        qInfo("Gigvanta: MicroWork is running; its data will be copied on a later start");
        break;
    case Outcome::GigvantaInUse:
        qInfo("Gigvanta: another Gigvanta window is open; MicroWork's data will be copied on a later start");
        break;
    case Outcome::NothingToMigrate:
    case Outcome::NewHasData:
        break;
    }

    // Preferences and the online session wait with the data: copied now
    // they would share a live session with a running MicroWork and point at
    // an online database that isn't here yet.
    if (outcome != Outcome::LegacyInUse && outcome != Outcome::GigvantaInUse && outcome != Outcome::Failed) {
        // macOS names the store after the organisation's domain, other
        // systems after the organisation.
#if defined(Q_OS_DARWIN)
        QSettings oldSettings(QString::fromLatin1(kLegacyDomain), QString::fromLatin1(kLegacyName));
#else
        QSettings oldSettings(QString::fromLatin1(kLegacyName), QString::fromLatin1(kLegacyName));
#endif
        QSettings newSettings;
        // After a copy that had to wait, Gigvanta may have saved settings of
        // its own meanwhile: keep those and fill in the rest.
        const SettingsMode mode = outcome == Outcome::Migrated ? SettingsMode::FillMissing
                                                               : SettingsMode::IntoEmptyStore;
        if (const int n = migrateSettings(oldSettings, newSettings, mode))
            qInfo("Gigvanta: copied %d MicroWork setting(s)", n);
        if (handOverSession(oldSettings, newSettings))
            qInfo("Gigvanta: took over MicroWork's online session");
    }

    adoptLegacyDatabaseName(newDir);
    return report;
}

Notice noticeFor(const Report& report)
{
    const QString oldDir = QDir::toNativeSeparators(report.oldDir);
    switch (report.outcome) {
    case Outcome::LegacyInUse:
        return { QStringLiteral("MicroWork is still open"),
                 QStringLiteral("Gigvanta is the new name of MicroWork. Your MicroWork data comes over the next time "
                                "you start Gigvanta with MicroWork closed: quit both, then open Gigvanta again. "
                                "Until then Gigvanta starts fresh, and anything you do in it now is kept aside, "
                                "not deleted, when your MicroWork data comes over.") };
    case Outcome::GigvantaInUse:
        return { QStringLiteral("Gigvanta is already open"),
                 QStringLiteral("MicroWork is closed now, so your MicroWork data can come over, but Gigvanta is "
                                "open in another window. To bring it over, close every Gigvanta window, then open "
                                "Gigvanta again. Until then nothing changes, and nothing is deleted.") };
    case Outcome::Failed:
        return { QStringLiteral("Your MicroWork data wasn't copied"),
                 QStringLiteral("Gigvanta couldn't bring over your MicroWork data this time (%1). It is safe in %2, "
                                "and Gigvanta will try again the next time it starts.").arg(report.error, oldDir) };
    case Outcome::Migrated:
        if (report.setAside.isEmpty()) return {};
        return { QStringLiteral("Your MicroWork data is here"),
                 QStringLiteral("Gigvanta has brought over your MicroWork data. What you did in Gigvanta before "
                                "that is kept, not deleted, in %1.")
                     .arg(QDir::toNativeSeparators(report.setAside.join(QStringLiteral(", ")))) };
    case Outcome::NothingToMigrate:
    case Outcome::NewHasData:
        break;
    }
    return {};
}

} // namespace mw::legacy
