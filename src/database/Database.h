#pragma once

#include <QObject>
#include <QString>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QDateTime>

namespace mw {

// Database is a plain singleton (not a QObject subclass / not registered to QML).
// It owns the single QSqlDatabase connection used by every service.
class Database
{
public:
    static Database& instance();

    // Opens (or creates) fileName in AppLocalDataLocation and sets the
    // required PRAGMAs. kDemoFile ("gigvanta.db") is the offline/demo
    // database; online accounts each get "online-<user id>.db". Opening a
    // different file closes the current one first. Returns true on success.
    // (Before the rename the demo database was "microwork.db";
    // LegacyData::adoptLegacyDatabaseName renames it at startup.)
    static constexpr const char* kDemoFile = "gigvanta.db";
    bool open(const QString& fileName = QString::fromLatin1(kDemoFile));

    // File name of the open database ("" when closed).
    QString fileName() const { return m_open ? m_fileName : QString(); }

    // Closes the connection if currently open.
    void close();

    // Deletes a database file that isn't open (with its WAL files), e.g. the
    // copy of an online account that was deleted. Returns false when it is
    // the open one or couldn't be removed.
    static bool removeFile(const QString& fileName);

    // True after a successful open().
    bool isOpen() const;

    // Returns the active connection. If never opened the handle will be invalid.
    static QSqlDatabase db();

    // Creates a QSqlQuery bound to db() and calls prepare(sql). Callers bind
    // values with bindValue() and then exec().
    static QSqlQuery prepared(const QString& sql);

    // Convenience one-shot: constructs a QSqlQuery against db() and exec()s sql.
    // Only use for statements WITHOUT bound parameters (e.g. PRAGMA, CREATE).
    static QSqlQuery exec(const QString& sql);

    // Current wall-clock seconds since epoch — the canonical timestamp unit for
    // every created_at / updated_at / saved_at column in the schema.
    static qint64 now();
    // The same clock in milliseconds.
    static qint64 nowMSecs();
    // Tests only: makes this computer's clock run `seconds` off.
    static void setClockSkewForTests(qint64 seconds);

    // Connection name used across the app.
    static constexpr const char* kConnectionName = "gigvanta";

private:
    Database() = default;
    Database(const Database&) = delete;
    Database& operator=(const Database&) = delete;

    bool m_open = false;
    QString m_fileName;
};

} // namespace mw
