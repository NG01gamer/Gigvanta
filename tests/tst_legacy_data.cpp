// Carrying data over from MicroWork (up to 1.0.0) to Gigvanta: the data folder,
// the settings store and the demo database's file name. Uses fake old and new
// folders in a temporary directory; never touches the real ones.

#include <QCoreApplication>
#include <QDir>
#include <QDirIterator>
#include <QScopeGuard>
#include <QFile>
#include <QLockFile>
#include <QSettings>
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>
#include <QStandardPaths>
#include <QSysInfo>
#include <QTemporaryDir>
#include <QtTest>

#include <chrono>
#include <thread>

#include "core/LegacyData.h"

using namespace mw::legacy;

class TestLegacyData : public QObject
{
    Q_OBJECT

    static void writeFile(const QString& path, const QByteArray& data)
    {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(data);
    }

    static QByteArray readFile(const QString& path)
    {
        QFile f(path);
        return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray("<missing>");
    }

    // What a MicroWork 1.0.0 data folder looks like after some use.
    static void makeLegacyDir(const QString& dir)
    {
        QByteArray db(64 * 1024, '\0');
        for (int i = 0; i < db.size(); ++i) db[i] = char(i * 31 + 7);
        writeFile(dir + "/microwork.db", db);
        writeFile(dir + "/microwork.db-wal", "wal pages");
        writeFile(dir + "/microwork.db-shm", "shm");
        writeFile(dir + "/online-6f1c.db", "online account copy");
        writeFile(dir + "/online-6f1c.db-wal", "online wal");
        writeFile(dir + "/notes/kept.txt", "nested file");
        writeFile(dir + "/updates/MicroWork-1.1.0.exe", "installer download");   // launcher's, not the person's
        // Lock left by a MicroWork that crashed (its process is gone).
        writeFile(dir + "/microwork.lock", "999999\nmicrowork\n" + QSysInfo::machineHostName().toUtf8() + "\n");
    }

    // Every file under dir, relative, with contents. Leaves out MicroWork's
    // lock file: checking whether MicroWork runs clears a stale one, as
    // MicroWork itself would on its next start.
    static QMap<QString, QByteArray> snapshot(const QString& dir)
    {
        QMap<QString, QByteArray> out;
        QDirIterator it(dir, QDir::Files | QDir::Hidden | QDir::NoDotAndDotDot, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            const QString p = it.next();
            const QString rel = QDir(dir).relativeFilePath(p);
            if (rel != QLatin1String("microwork.lock")) out.insert(rel, readFile(p));
        }
        return out;
    }

private slots:
    void copiesTheWholeFolderOnce()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("MicroWork/MicroWork");
        const QString newDir = tmp.filePath("Gigvanta/Gigvanta");
        makeLegacyDir(oldDir);
        const auto before = snapshot(oldDir);

        QString error;
        QCOMPARE(migrateDataDir(oldDir, newDir, &error), Outcome::Migrated);
        QVERIFY2(error.isEmpty(), qPrintable(error));

        // Same files, same bytes; the launcher's downloads and the lock stay behind.
        const auto copied = snapshot(newDir);
        QCOMPARE(copied.value("microwork.db"), before.value("microwork.db"));
        QCOMPARE(copied.value("microwork.db-wal"), QByteArray("wal pages"));
        QCOMPARE(copied.value("online-6f1c.db"), QByteArray("online account copy"));
        QCOMPARE(copied.value("online-6f1c.db-wal"), QByteArray("online wal"));
        QCOMPARE(copied.value("notes/kept.txt"), QByteArray("nested file"));
        QVERIFY(!copied.contains("updates/MicroWork-1.1.0.exe"));
        QVERIFY(!copied.contains("microwork.lock"));
        QCOMPARE(copied.size(), 6);

        // The old folder is left as it was, plus a note saying where the data went.
        auto after = snapshot(oldDir);
        QVERIFY(after.contains(kMarkerFile));
        QVERIFY(after.value(kMarkerFile).contains("Gigvanta"));
        after.remove(kMarkerFile);
        QCOMPARE(after, before);

        // No staging folder left beside the new one.
        QCOMPARE(QDir(tmp.filePath("Gigvanta")).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot),
                 QStringList{ "Gigvanta" });

        // Idempotent: nothing more happens on later starts, even if the person
        // later deletes Gigvanta's data on purpose.
        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::NothingToMigrate);
        QCOMPARE(snapshot(newDir), copied);
        QVERIFY(QDir(newDir).removeRecursively());
        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::NothingToMigrate);
        QVERIFY(!QFileInfo::exists(newDir));
    }

    void neverOverwritesGigvantaData()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        writeFile(newDir + "/gigvanta.db", "gigvanta's own");
        const auto oldBefore = snapshot(oldDir);

        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::NewHasData);
        QCOMPARE(snapshot(newDir), (QMap<QString, QByteArray>{ { "gigvanta.db", "gigvanta's own" } }));
        QCOMPARE(snapshot(oldDir), oldBefore);   // not even the note
    }

    void nothingToDoWithoutOldData()
    {
        QTemporaryDir tmp;
        QCOMPARE(migrateDataDir(tmp.filePath("missing"), tmp.filePath("new")), Outcome::NothingToMigrate);
        writeFile(tmp.filePath("empty/readme.txt"), "no database here");
        QCOMPARE(migrateDataDir(tmp.filePath("empty"), tmp.filePath("new")), Outcome::NothingToMigrate);
        QVERIFY(!QFileInfo::exists(tmp.filePath("new")));
    }

    void fillsANewFolderThatHasNoDatabaseYet()
    {
        // The launcher may have created the folder (lock file, empty updates/).
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        writeFile(newDir + "/gigvanta.lock", "");
        QDir().mkpath(newDir + "/updates");

        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::Migrated);
        QVERIFY(QFileInfo::exists(newDir + "/microwork.db"));
        QVERIFY(QFileInfo::exists(newDir + "/gigvanta.lock"));
        QCOMPARE(readFile(newDir + "/online-6f1c.db"), QByteArray("online account copy"));
    }

    void failureLeavesTheOldDataIntact()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        makeLegacyDir(oldDir);
        const auto before = snapshot(oldDir);

        // 1. The new folder can't be created (its parent is a file; this fails
        //    even for root, unlike a permission problem).
        writeFile(tmp.filePath("blocked"), "a file, not a folder");
        QString error;
        QCOMPARE(migrateDataDir(oldDir, tmp.filePath("blocked/Gigvanta"), &error), Outcome::Failed);
        QVERIFY(!error.isEmpty());
        QCOMPARE(snapshot(oldDir), before);

        // 2. A copy that doesn't match its original (disk error, antivirus...).
        const QString newDir = tmp.filePath("Gigvanta/Gigvanta");
        Options corrupt;
        corrupt.afterCopy = [](const QString& copy) {
            if (copy.endsWith("online-6f1c.db")) {
                QFile f(copy);
                if (f.open(QIODevice::Append)) f.write("!");
            }
        };
        error.clear();
        QCOMPARE(migrateDataDir(oldDir, newDir, &error, corrupt), Outcome::Failed);
        QVERIFY2(error.contains("online-6f1c.db"), qPrintable(error));
        QCOMPARE(snapshot(oldDir), before);                 // untouched, no note
        QVERIFY(!hasData(newDir));                          // nothing half-copied
        QVERIFY(QFileInfo::exists(newDir + "/" + kPendingFile));
        QCOMPARE(QDir(tmp.filePath("Gigvanta")).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot),
                 QStringList{ "Gigvanta" });                // staging folder removed

        // 3. Meanwhile the app started with a fresh database. The next start
        //    copies after all and sets that database aside instead of deleting it.
        writeFile(newDir + "/gigvanta.db", "fresh demo data");
        writeFile(newDir + "/gigvanta.db-wal", "fresh wal");
        QStringList setAside;
        QCOMPARE(migrateDataDir(oldDir, newDir, &error, {}, &setAside), Outcome::Migrated);
        QCOMPARE(readFile(newDir + "/microwork.db"), before.value("microwork.db"));
        QVERIFY(!QFileInfo::exists(newDir + "/" + kPendingFile));
        const QStringList aside = QDir(newDir).entryList({ "gigvanta.before-microwork-data-*" }, QDir::Files);
        QCOMPARE(aside.size(), 2);
        // Still a pair SQLite opens as one: <name>.db and <name>.db-wal.
        QVERIFY(aside.at(0).endsWith(".db"));
        QCOMPARE(aside.at(1), aside.at(0) + "-wal");
        // The database set aside is reported (not its -wal), for the notice.
        QCOMPARE(setAside.size(), 1);
        QVERIFY(setAside.first().startsWith(newDir + "/gigvanta.before-microwork-data-"));
        QCOMPARE(readFile(setAside.first()), QByteArray("fresh demo data"));
        QVERIFY(!QFileInfo::exists(newDir + "/gigvanta.db"));
        QVERIFY(adoptLegacyDatabaseName(newDir));
        QCOMPARE(readFile(newDir + "/gigvanta.db"), before.value("microwork.db"));
    }

    // Waiting for MicroWork to close, and later setting aside what was done
    // meanwhile, were only logged to stderr: a GUI user saw nothing. They
    // now have words for the window; a plain copy needs none.
    void tellsThePersonWhatHappened()
    {
        Report report;
        report.oldDir = "/home/eva/.local/share/MicroWork/MicroWork";
        report.newDir = "/home/eva/.local/share/Gigvanta/Gigvanta";

        report.outcome = Outcome::NothingToMigrate;
        QVERIFY(noticeFor(report).title.isEmpty());
        report.outcome = Outcome::NewHasData;
        QVERIFY(noticeFor(report).title.isEmpty());
        report.outcome = Outcome::Migrated;
        QVERIFY(noticeFor(report).title.isEmpty());

        report.outcome = Outcome::LegacyInUse;
        Notice n = noticeFor(report);
        QCOMPARE(n.title, QStringLiteral("MicroWork is still open"));
        QVERIFY(n.body.contains("MicroWork closed"));
        QVERIFY(n.body.contains("kept aside, not deleted"));

        report.outcome = Outcome::Migrated;
        report.setAside = { report.newDir + "/gigvanta.before-microwork-data-20261204-171224.db" };
        n = noticeFor(report);
        QCOMPARE(n.title, QStringLiteral("Your MicroWork data is here"));
        QVERIFY(n.body.contains(QDir::toNativeSeparators(report.setAside.first())));

        report.outcome = Outcome::Failed;
        report.error = "the copy of microwork.db doesn't match the original";
        n = noticeFor(report);
        QVERIFY(!n.title.isEmpty());
        QVERIFY(n.body.contains(report.error));
        QVERIFY(n.body.contains(QDir::toNativeSeparators(report.oldDir)));
        QVERIFY(n.body.contains("try again"));
    }

    void waitsWhileMicroWorkIsRunning()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        QFile::remove(oldDir + "/microwork.lock");
        QLockFile running(oldDir + "/microwork.lock");
        QVERIFY(running.tryLock(0));

        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::LegacyInUse);
        QVERIFY(!hasData(newDir));
        QVERIFY(!QFileInfo::exists(oldDir + "/" + kMarkerFile));

        running.unlock();
        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::Migrated);
    }

    // What Gigvanta did while it waited for MicroWork's data was set aside
    // as gigvanta.db.before-… and gigvanta.db-wal.before-…: SQLite looks for
    // a database's log at <file>-wal, so the file the notice named opened
    // empty whenever the last changes were still in the log (a crash, or a
    // window still open).
    void setAsideDatabaseOpensWithItsData()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        QDir().mkpath(newDir);
        writeFile(newDir + "/" + kPendingFile, "waiting");
        {
            // A database whose rows are only in its log, as a crashed copy leaves it.
            const QString live = tmp.filePath("live.db");
            QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "live");
            db.setDatabaseName(live);
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("PRAGMA journal_mode=WAL"));
            QVERIFY(q.exec("PRAGMA wal_autocheckpoint=0"));
            QVERIFY(q.exec("CREATE TABLE users(email TEXT)"));
            QVERIFY(q.exec("INSERT INTO users VALUES('eva@example.com')"));
            QVERIFY(QFileInfo(live + "-wal").size() > 0);
            for (const QString s : { "", "-wal", "-shm" }) QVERIFY(QFile::copy(live + s, newDir + "/gigvanta.db" + s));
            q.finish();
            db.close();
        }
        QSqlDatabase::removeDatabase("live");

        QStringList setAside;
        QCOMPARE(migrateDataDir(oldDir, newDir, nullptr, {}, &setAside), Outcome::Migrated);
        QCOMPARE(setAside.size(), 1);
        {
            QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "aside");
            db.setDatabaseName(setAside.first());
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY2(q.exec("SELECT email FROM users"), qPrintable(q.lastError().text()));
            QVERIFY(q.next());
            QCOMPARE(q.value(0).toString(), QStringLiteral("eva@example.com"));
            q.finish();
            db.close();
        }
        QSqlDatabase::removeDatabase("aside");
    }

    // A second Gigvanta window started once MicroWork had closed copied the
    // data over and moved the databases of the window still open out from
    // under it: what was done there afterwards went into the set-aside files.
    void waitsWhileGigvantaIsRunning()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        writeFile(newDir + "/" + kPendingFile, "waiting");
        writeFile(newDir + "/gigvanta.db", "in use");
        QLockFile running(newDir + "/gigvanta.lock");
        QVERIFY(running.tryLock(0));

        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::GigvantaInUse);
        QCOMPARE(readFile(newDir + "/gigvanta.db"), QByteArray("in use"));
        QVERIFY(QFileInfo::exists(newDir + "/" + kPendingFile));
        QVERIFY(!QFileInfo::exists(oldDir + "/" + kMarkerFile));

        Report report;
        report.outcome = Outcome::GigvantaInUse;
        const Notice n = noticeFor(report);
        QVERIFY(!n.title.isEmpty());
        QVERIFY(n.body.contains("close every Gigvanta window"));

        running.unlock();
        QCOMPARE(migrateDataDir(oldDir, newDir), Outcome::Migrated);
        QVERIFY(QFileInfo::exists(newDir + "/microwork.db"));
    }

    // The check above let go of gigvanta.lock straight away and main() took
    // it again only after the migration: a window starting in between saw
    // no other window, opened gigvanta.db and wrote to it while it was being
    // set aside. The start's own lock is held from the check through the
    // migration and on (main() keeps it while it runs).
    void holdsGigvantaLockFromTheCheckOn()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        writeFile(newDir + "/" + kPendingFile, "waiting");
        writeFile(newDir + "/gigvanta.db", "made meanwhile");
        const QString lockPath = newDir + "/gigvanta.lock";
        auto anotherWindowGetsIn = [&] {
            QLockFile other(lockPath);
            other.setStaleLockTime(0);
            return other.tryLock(0);
        };

        // This start holds the lock (as main() does before migrating).
        QLockFile mine(lockPath);
        mine.setStaleLockTime(0);
        QVERIFY(mine.tryLock(0));
        int copies = 0, othersGotIn = 0;
        Options options;
        options.runningLock = &mine;
        options.afterCopy = [&](const QString&) { ++copies; othersGotIn += anotherWindowGetsIn(); };
        QStringList setAside;
        QCOMPARE(migrateDataDir(oldDir, newDir, nullptr, options, &setAside), Outcome::Migrated);
        QVERIFY(copies > 0);
        QCOMPARE(othersGotIn, 0);
        QCOMPARE(setAside.size(), 1);
        QVERIFY(mine.isLocked());          // still this start's, for its whole run
        QVERIFY(!anotherWindowGetsIn());
        mine.unlock();

        // A start that didn't get the lock (another window has it) leaves
        // that window's databases alone.
        QTemporaryDir tmp2;
        const QString newDir2 = tmp2.filePath("new");
        QFile::remove(oldDir + "/" + kMarkerFile);
        writeFile(newDir2 + "/" + kPendingFile, "waiting");
        writeFile(newDir2 + "/gigvanta.db", "in use");
        QLockFile window(newDir2 + "/gigvanta.lock");
        QVERIFY(window.tryLock(0));
        QLockFile late(newDir2 + "/gigvanta.lock");
        late.setStaleLockTime(0);
        QVERIFY(!late.tryLock(0));
        Options lateOptions;
        lateOptions.runningLock = &late;
        QCOMPARE(migrateDataDir(oldDir, newDir2, nullptr, lateOptions), Outcome::GigvantaInUse);
        QCOMPARE(readFile(newDir2 + "/gigvanta.db"), QByteArray("in use"));
        window.unlock();

        // Without a lock from the caller, the migration holds one itself
        // until it is done.
        QTemporaryDir tmp3;
        const QString newDir3 = tmp3.filePath("new");
        writeFile(newDir3 + "/" + kPendingFile, "waiting");
        writeFile(newDir3 + "/gigvanta.db", "made meanwhile");
        int othersGotIn3 = 0;
        Options own;
        own.afterCopy = [&](const QString&) {
            QLockFile other(newDir3 + "/gigvanta.lock");
            other.setStaleLockTime(0);
            othersGotIn3 += other.tryLock(0);
        };
        QCOMPARE(migrateDataDir(oldDir, newDir3, nullptr, own), Outcome::Migrated);
        QCOMPARE(othersGotIn3, 0);
        QVERIFY(!QFileInfo::exists(newDir3 + "/gigvanta.lock"));   // let go once done
    }

    // Windows starting together take turns with gigvanta-start.lock until
    // their database is open. A window waited 30 s at most (and counted a
    // lock older than 30 s as stale), so with a few GB of MicroWork data it
    // opened gigvanta.db while the first window was still copying; the copy
    // then set that file aside under it. It waits while a copy may run.
    void waitsForTheStartLockWhileACopyMayRun()
    {
        QTemporaryDir tmp;
        const QString oldDir = tmp.filePath("old");
        const QString newDir = tmp.filePath("new");
        makeLegacyDir(oldDir);
        writeFile(newDir + "/" + kPendingFile, "waiting");
        writeFile(newDir + "/gigvanta.db", "made meanwhile");
        QVERIFY(copyStillToDo(oldDir, newDir));
        const QString lockPath = newDir + "/gigvanta-start.lock";

        // The first window holds the start lock, and has for a while.
        QLockFile first(lockPath);
        first.setStaleLockTime(0);
        QVERIFY(first.tryLock(0));
        {
            QFile f(lockPath);
            QVERIFY(f.open(QIODevice::ReadWrite));
            QVERIFY(f.setFileTime(QDateTime::currentDateTime().addSecs(-3600), QFileDevice::FileModificationTime));
        }
        std::thread copying([&] {
            std::this_thread::sleep_for(std::chrono::milliseconds(700));
            first.unlock();   // its database is open
        });
        QLockFile second(lockPath);
        QElapsedTimer waited;
        waited.start();
        const bool took = takeStartLock(second, oldDir, newDir, 100);
        const qint64 ms = waited.elapsed();
        copying.join();
        QVERIFY(took);
        QVERIFY2(ms >= 600, qPrintable(QStringLiteral("gave up after %1 ms").arg(ms)));
        second.unlock();

        // Once nothing is left to copy, a window that hangs holding the lock
        // keeps the next one waiting only a while, and its lock isn't
        // taken from it.
        writeFile(oldDir + "/" + kMarkerFile, "copied");
        QVERIFY(!copyStillToDo(oldDir, newDir));
        QVERIFY(first.tryLock(0));
        QLockFile third(lockPath);
        waited.restart();
        QVERIFY(!takeStartLock(third, oldDir, newDir, 100));
        QVERIFY(waited.elapsed() < 5000);
        QVERIFY(first.isLocked());
        QVERIFY(QFileInfo::exists(lockPath));
        first.unlock();

        // Nothing to copy at all (no MicroWork data): the same.
        QVERIFY(!copyStillToDo(tmp.filePath("none"), newDir));
        QFile::remove(newDir + "/" + kPendingFile);
        QFile::remove(oldDir + "/" + kMarkerFile);
        QVERIFY(!copyStillToDo(oldDir, newDir));   // Gigvanta's own data, not marked to take the copy
        QVERIFY(takeStartLock(third, oldDir, newDir, 100));
    }

    void copiesSettingsIntoAnEmptyStore()
    {
        QTemporaryDir tmp;
        QSettings oldS(tmp.filePath("MicroWork.conf"), QSettings::IniFormat);
        oldS.setValue("ui/dark", false);
        oldS.setValue("safety/minAge", 17);
        oldS.setValue("safety/prohibited", QStringList{ "Pet sitting" });
        oldS.setValue("online/refreshToken", "token-123");
        oldS.setValue("session/lastEmail", "worker1@demo.cz");
        oldS.sync();

        QSettings newS(tmp.filePath("Gigvanta.conf"), QSettings::IniFormat);
        QCOMPARE(migrateSettings(oldS, newS), 5);
        QCOMPARE(newS.value("ui/dark").toBool(), false);
        QCOMPARE(newS.value("safety/minAge").toInt(), 17);
        QCOMPARE(newS.value("safety/prohibited").toStringList(), QStringList{ "Pet sitting" });
        QCOMPARE(newS.value("online/refreshToken").toString(), QStringLiteral("token-123"));

        // Idempotent, and never over Gigvanta's own settings.
        newS.setValue("ui/dark", true);
        QCOMPARE(migrateSettings(oldS, newS), 0);
        QCOMPARE(newS.value("ui/dark").toBool(), true);
        QCOMPARE(oldS.value("ui/dark").toBool(), false);   // old store unchanged
    }

    void fillsMissingSettingsAfterADelayedCopy()
    {
        QTemporaryDir tmp;
        QSettings oldS(tmp.filePath("MicroWork.conf"), QSettings::IniFormat);
        oldS.setValue("ui/dark", false);
        oldS.setValue("safety/minAge", 17);
        oldS.setValue("online/userId", "old-user");
        oldS.setValue("online/refreshToken", "old-token");
        oldS.sync();

        // Gigvanta ran meanwhile: a theme choice of its own, no session.
        QSettings newS(tmp.filePath("Gigvanta.conf"), QSettings::IniFormat);
        newS.setValue("ui/dark", true);
        QCOMPARE(migrateSettings(oldS, newS), 0);   // not empty: nothing
        QCOMPARE(migrateSettings(oldS, newS, SettingsMode::FillMissing), 3);
        QCOMPARE(newS.value("ui/dark").toBool(), true);        // its own choice wins
        QCOMPARE(newS.value("safety/minAge").toInt(), 17);
        QCOMPARE(newS.value("online/userId").toString(), QStringLiteral("old-user"));

        // A session of its own is never mixed with MicroWork's.
        QSettings other(tmp.filePath("Other.conf"), QSettings::IniFormat);
        other.setValue("online/userId", "new-user");
        QCOMPARE(migrateSettings(oldS, other, SettingsMode::FillMissing), 2);
        QCOMPARE(other.value("online/userId").toString(), QStringLiteral("new-user"));
        QVERIFY(!other.contains("online/refreshToken"));
    }

    void handsTheSessionOverOnce()
    {
        QTemporaryDir tmp;
        QSettings oldS(tmp.filePath("MicroWork.conf"), QSettings::IniFormat);
        oldS.setValue("online/userId", "u1");
        oldS.setValue("online/refreshToken", "token-1");
        QSettings newS(tmp.filePath("Gigvanta.conf"), QSettings::IniFormat);

        QVERIFY(!handOverSession(oldS, newS));              // Gigvanta doesn't hold it
        newS.setValue("online/refreshToken", "token-2");
        QVERIFY(!handOverSession(oldS, newS));              // a different session
        QCOMPARE(oldS.value("online/refreshToken").toString(), QStringLiteral("token-1"));

        QCOMPARE(migrateSettings(oldS, newS, SettingsMode::IntoEmptyStore), 0);
        newS.clear();
        QCOMPARE(migrateSettings(oldS, newS), 2);
        QVERIFY(handOverSession(oldS, newS));
        QVERIFY(!oldS.contains("online/refreshToken"));
        QCOMPARE(oldS.value("online/userId").toString(), QStringLiteral("u1"));   // the rest stays
        QCOMPARE(newS.value("online/refreshToken").toString(), QStringLiteral("token-1"));
        QVERIFY(!handOverSession(oldS, newS));              // idempotent
    }

    void renamesTheDemoDatabase()
    {
        QTemporaryDir tmp;
        const QString dir = tmp.path();
        writeFile(dir + "/microwork.db", "db");
        writeFile(dir + "/microwork.db-wal", "wal");
        writeFile(dir + "/online-1.db", "online");
        QVERIFY(adoptLegacyDatabaseName(dir));
        QCOMPARE(readFile(dir + "/gigvanta.db"), QByteArray("db"));
        QCOMPARE(readFile(dir + "/gigvanta.db-wal"), QByteArray("wal"));
        QVERIFY(!QFileInfo::exists(dir + "/microwork.db"));
        QVERIFY(!QFileInfo::exists(dir + "/microwork.db-wal"));
        QCOMPARE(readFile(dir + "/online-1.db"), QByteArray("online"));   // online copies keep their names
        QVERIFY(adoptLegacyDatabaseName(dir));                           // idempotent

        // Both names present: the Gigvanta one wins and nothing is touched.
        writeFile(dir + "/microwork.db", "older");
        QVERIFY(!adoptLegacyDatabaseName(dir));
        QCOMPARE(readFile(dir + "/gigvanta.db"), QByteArray("db"));
        QCOMPARE(readFile(dir + "/microwork.db"), QByteArray("older"));
    }

    void findsMicroWorksFolder()
    {
        QCoreApplication::setOrganizationName("Gigvanta");
        QCoreApplication::setApplicationName("Gigvanta");
        const QString legacy = legacyDataDir();
        QVERIFY2(QDir::fromNativeSeparators(legacy).endsWith("/MicroWork/MicroWork"), qPrintable(legacy));
        QCOMPARE(QCoreApplication::organizationName(), QStringLiteral("Gigvanta"));   // restored
        QCOMPARE(QCoreApplication::applicationName(), QStringLiteral("Gigvanta"));
        QVERIFY(QDir::fromNativeSeparators(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
                    .endsWith("/Gigvanta/Gigvanta"));
    }

#if defined(Q_OS_LINUX)
    // The real entry point, with QStandardPaths' test folders and a temporary
    // settings path standing in for the person's home.
    void migratesOnFirstStart()
    {
        QTemporaryDir tmp;
        QStandardPaths::setTestModeEnabled(true);
        QSettings::setPath(QSettings::NativeFormat, QSettings::UserScope, tmp.path());
        QCoreApplication::setOrganizationName("Gigvanta");
        QCoreApplication::setOrganizationDomain("gigvanta.eu");
        QCoreApplication::setApplicationName("Gigvanta");
        const QString newDir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
        const QString oldDir = legacyDataDir();
        QDir(newDir).removeRecursively();
        QDir(oldDir).removeRecursively();
        auto cleanup = qScopeGuard([&] { QDir(newDir).removeRecursively(); QDir(oldDir).removeRecursively(); });

        makeLegacyDir(oldDir);
        {
            QSettings old(QSettings::NativeFormat, QSettings::UserScope, "MicroWork", "MicroWork");
            old.setValue("ui/dark", false);
            old.setValue("online/userId", "6f1c");
            old.setValue("online/refreshToken", "rt-1");
        }

        // MicroWork is running: neither the data nor the settings move yet.
        {
            QFile::remove(oldDir + "/microwork.lock");
            QLockFile running(oldDir + "/microwork.lock");
            QVERIFY(running.tryLock(0));
            migrateFromMicroWork();
            QSettings now;
            QVERIFY(!now.contains("online/refreshToken"));
            QVERIFY(!QFileInfo::exists(newDir + "/gigvanta.db"));
            now.setValue("ui/reduceMotion", true);   // Gigvanta used meanwhile
        }

        migrateFromMicroWork();

        QVERIFY(QFileInfo::exists(newDir + "/gigvanta.db"));
        QVERIFY(!QFileInfo::exists(newDir + "/microwork.db"));
        QVERIFY(QFileInfo::exists(newDir + "/online-6f1c.db"));
        QVERIFY(QFileInfo::exists(oldDir + "/microwork.db"));   // kept as a backup
        QSettings now;
        QCOMPARE(now.value("ui/dark").toBool(), false);
        QCOMPARE(now.value("online/userId").toString(), QStringLiteral("6f1c"));
        QCOMPARE(now.value("online/refreshToken").toString(), QStringLiteral("rt-1"));
        QCOMPARE(now.value("ui/reduceMotion").toBool(), true);
        {
            QSettings old(QSettings::NativeFormat, QSettings::UserScope, "MicroWork", "MicroWork");
            QVERIFY(!old.contains("online/refreshToken"));   // handed over, not shared
            QCOMPARE(old.value("ui/dark").toBool(), false);
        }

        // Second start: nothing changes.
        const auto first = snapshot(newDir);
        migrateFromMicroWork();
        QCOMPARE(snapshot(newDir), first);
        QStandardPaths::setTestModeEnabled(false);
    }
#endif
};

QTEST_GUILESS_MAIN(TestLegacyData)
#include "tst_legacy_data.moc"
