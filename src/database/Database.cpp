#include "database/Database.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStandardPaths>
#include <QSqlError>
#include <QDebug>

namespace mw {

Database& Database::instance()
{
    static Database s_instance;
    return s_instance;
}

bool Database::open(const QString& fileName)
{
    if (m_open && m_fileName == fileName) {
        return true;
    }
    if (m_open) {
        close();
    }

    const QString dataDir =
        QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (dataDir.isEmpty()) {
        qWarning() << "mw::Database: AppLocalDataLocation is empty";
        return false;
    }

    QDir dir;
    if (!dir.mkpath(dataDir)) {
        qWarning() << "mw::Database: failed to create data dir" << dataDir;
        return false;
    }

    const QString dbPath = dataDir + QLatin1Char('/') + fileName;

    QSqlDatabase conn;
    if (QSqlDatabase::contains(QString::fromLatin1(kConnectionName))) {
        conn = QSqlDatabase::database(QString::fromLatin1(kConnectionName),
                                      /*open=*/false);
    } else {
        conn = QSqlDatabase::addDatabase(QStringLiteral("QSQLITE"),
                                         QString::fromLatin1(kConnectionName));
    }
    conn.setDatabaseName(dbPath);

    if (!conn.open()) {
        qWarning() << "mw::Database: failed to open" << dbPath
                   << ":" << conn.lastError().text();
        return false;
    }

    // Enforce FK and switch to WAL for better concurrency / crash recovery.
    {
        QSqlQuery q(conn);
        if (!q.exec(QStringLiteral("PRAGMA foreign_keys = ON;"))) {
            qWarning() << "mw::Database: PRAGMA foreign_keys failed:"
                       << q.lastError().text();
        }
    }
    {
        QSqlQuery q(conn);
        if (!q.exec(QStringLiteral("PRAGMA journal_mode = WAL;"))) {
            qWarning() << "mw::Database: PRAGMA journal_mode failed:"
                       << q.lastError().text();
        }
    }

    m_open = true;
    m_fileName = fileName;
    return true;
}

bool Database::removeFile(const QString& fileName)
{
    if (fileName.isEmpty() || fileName.contains(QLatin1Char('/')) || fileName.contains(QLatin1Char('\\'))
        || instance().fileName() == fileName)
        return false;
    const QString path = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)
                         + QLatin1Char('/') + fileName;
    QFile::remove(path + QStringLiteral("-wal"));
    QFile::remove(path + QStringLiteral("-shm"));
    return !QFileInfo::exists(path) || QFile::remove(path);
}

void Database::close()
{
    if (!m_open) {
        return;
    }
    const QString name = QString::fromLatin1(kConnectionName);
    if (QSqlDatabase::contains(name)) {
        {
            QSqlDatabase conn = QSqlDatabase::database(name, /*open=*/false);
            if (conn.isOpen()) {
                conn.close();
            }
        }
        QSqlDatabase::removeDatabase(name);
    }
    m_open = false;
}

bool Database::isOpen() const
{
    return m_open;
}

QSqlDatabase Database::db()
{
    return QSqlDatabase::database(QString::fromLatin1(kConnectionName),
                                  /*open=*/false);
}

QSqlQuery Database::prepared(const QString& sql)
{
    QSqlQuery q(db());
    if (!q.prepare(sql)) {
        qWarning() << "mw::Database: prepare failed:" << q.lastError().text()
                   << "sql:" << sql;
    }
    return q;
}

QSqlQuery Database::exec(const QString& sql)
{
    QSqlQuery q(db());
    if (!q.exec(sql)) {
        qWarning() << "mw::Database: exec failed:" << q.lastError().text()
                   << "sql:" << sql;
    }
    return q;
}

static qint64 s_skewMSecs = 0;

qint64 Database::now()
{
    return nowMSecs() / 1000;
}

qint64 Database::nowMSecs()
{
    return QDateTime::currentMSecsSinceEpoch() + s_skewMSecs;
}

void Database::setClockSkewForTests(qint64 seconds)
{
    s_skewMSecs = seconds * 1000;
}

} // namespace mw
