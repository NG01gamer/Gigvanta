#include "services/AccountService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "core/Settings.h"
#include "database/Database.h"
#include "online/OnlineService.h"
#include "services/NotificationsService.h"
#include "services/SafetyService.h"
#include "utils/PasswordHasher.h"

#include <QDate>
#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QSqlError>
#include <QSqlQuery>
#include <QSqlRecord>
#include <QStandardPaths>

namespace mw {

namespace {

constexpr int kMinPasswordLength = 8;
const QString kFormerMember = QStringLiteral("Former member");

QJsonValue jsonValue(const QVariant& v)
{
    if (v.isNull()) return QJsonValue::Null;
    switch (v.typeId()) {
    case QMetaType::Int: case QMetaType::LongLong: case QMetaType::UInt: case QMetaType::ULongLong:
        return v.toLongLong();
    case QMetaType::Double:
        return v.toDouble();
    default:
        return v.toString();
    }
}

// Every row `sql` returns (with :me bound), as JSON objects.
QJsonArray rows(const QString& sql, int me)
{
    QJsonArray out;
    QSqlQuery q = Database::prepared(sql);
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec()) {
        qWarning("AccountService: export query failed: %s", qUtf8Printable(q.lastError().text()));
        return out;
    }
    while (q.next()) {
        const QSqlRecord rec = q.record();
        QJsonObject o;
        for (int i = 0; i < rec.count(); ++i) {
            const QString name = rec.fieldName(i);
            // Sync bookkeeping, and the password, aren't data about the person.
            if (name == QLatin1String("password_hash") || name == QLatin1String("dirty")) continue;
            o.insert(name, jsonValue(q.value(i)));
        }
        out.append(o);
    }
    return out;
}

bool plausibleEmail(const QString& email)
{
    const int at = email.indexOf(QLatin1Char('@'));
    return at > 0 && at < email.size() - 1 && !email.contains(QLatin1Char(' '));
}

} // namespace

AccountService::AccountService(Session* session, OnlineService* online, QObject* parent)
    : QObject(parent)
    , m_session(session)
    , m_online(online)
{
    // A request still on its way when the account signs out never answers
    // (the server's replies to it are dropped): don't stay busy for it.
    if (m_session)
        connect(m_session, &Session::changed, this, [this] {
            if (!m_session->loggedIn()) setBusy(false);
        });
}

bool AccountService::online() const { return m_online && m_online->active(); }

void AccountService::setBusy(bool on)
{
    if (m_busy == on) return;
    m_busy = on;
    emit busyChanged();
}

void AccountService::finish(const QString& action, bool ok, const QString& message)
{
    setBusy(false);
    if (ok) emit done(action, message);
    else emit failed(action, message);
}

bool AccountService::checkManageable(const QString& action)
{
    if (!m_session || !m_session->loggedIn()) {
        emit failed(action, tr("Sign in first."));
        return false;
    }
    if (m_session->demoAccount()) {
        emit failed(action, tr("This is a demo account with sample data, so it has no password, email or data "
                               "of its own to change. Create an account to have one."));
        return false;
    }
    if (m_busy) return false;
    return true;
}

bool AccountService::localPasswordMatches(const QString& password) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT password_hash FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    return q.exec() && q.next() && !password.isEmpty() && PasswordHasher::verify(password, q.value(0).toString());
}

// ---- Password -----------------------------------------------------------------

void AccountService::changePassword(const QString& current, const QString& next)
{
    const QString action = QStringLiteral("password");
    if (!checkManageable(action)) return;
    if (online()) {
        setBusy(true);
        m_online->changePassword(current, next, [this, action](bool ok, const QString& message) {
            finish(action, ok, message);
        });
        return;
    }
    if (!localPasswordMatches(current)) { emit failed(action, tr("Your current password isn't right.")); return; }
    if (next.size() < kMinPasswordLength) {
        emit failed(action, tr("Use at least 8 characters for your new password."));
        return;
    }
    if (next == current) {
        emit failed(action, tr("Choose a password different from the one you have now."));
        return;
    }
    QSqlQuery u = Database::prepared(QStringLiteral("UPDATE users SET password_hash = :h WHERE id = :id"));
    u.bindValue(QStringLiteral(":h"), PasswordHasher::hash(next));
    u.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    if (!u.exec()) {
        qWarning("AccountService::changePassword: %s", qUtf8Printable(u.lastError().text()));
        emit failed(action, tr("Couldn't save your new password. Please try again."));
        return;
    }
    emit done(action, tr("Password changed. Use the new one the next time you sign in."));
}

// ---- Email --------------------------------------------------------------------

void AccountService::changeEmail(const QString& email, const QString& password)
{
    const QString action = QStringLiteral("email");
    if (!checkManageable(action)) return;
    if (online()) {
        setBusy(true);
        m_online->changeEmail(email, password, [this, action](bool ok, const QString& message) {
            finish(action, ok, message);
        });
        return;
    }
    const QString wanted = email.trimmed().toLower();
    if (!plausibleEmail(wanted)) { emit failed(action, tr("Enter a valid email address.")); return; }
    if (wanted == m_session->currentUserEmail().toLower()) {
        emit failed(action, tr("That's the email you have now."));
        return;
    }
    if (!localPasswordMatches(password)) { emit failed(action, tr("Your password isn't right.")); return; }
    QSqlQuery taken = Database::prepared(QStringLiteral("SELECT 1 FROM users WHERE email = :e"));
    taken.bindValue(QStringLiteral(":e"), wanted);
    if (Session::isDemoEmail(wanted) || (taken.exec() && taken.next())) {
        emit failed(action, tr("There's already an account with that email."));
        return;
    }
    QSqlQuery u = Database::prepared(QStringLiteral("UPDATE users SET email = :e WHERE id = :id"));
    u.bindValue(QStringLiteral(":e"), wanted);
    u.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    if (!u.exec()) {
        qWarning("AccountService::changeEmail: %s", qUtf8Printable(u.lastError().text()));
        emit failed(action, tr("Couldn't save your new email. Please try again."));
        return;
    }
    if (auto* settings = AppContext::instance()->settings()) {
        settings->moveAccount(m_session->currentUserEmail(), wanted);   // its hidden categories
        settings->setLastEmail(wanted);
    }
    m_session->setCurrentUser(m_session->currentUserId(), m_session->currentUserName(), wanted,
                              m_session->currentUserRole());
    emit done(action, tr("Your email is now %1. Use it to sign in.").arg(wanted));
}

// ---- Export -------------------------------------------------------------------

QUrl AccountService::suggestedExportFile() const
{
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty() || !QFileInfo(dir).isDir()) dir = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    if (dir.isEmpty() || !QFileInfo(dir).isDir()) dir = QDir::homePath();
    // A new name each time: an earlier download is never overwritten.
    const QString date = QDate::currentDate().toString(Qt::ISODate);
    QString path = QDir(dir).filePath(QStringLiteral("gigvanta-data-%1.json").arg(date));
    for (int n = 2; QFileInfo::exists(path); ++n)
        path = QDir(dir).filePath(QStringLiteral("gigvanta-data-%1 (%2).json").arg(date).arg(n));
    return QUrl::fromLocalFile(path);
}

QByteArray AccountService::localExport() const
{
    const int me = m_session ? m_session->currentUserId() : 0;
    QJsonObject o;
    o.insert(QStringLiteral("format"), QStringLiteral("gigvanta-export-1"));
    o.insert(QStringLiteral("exported_at"), QDateTime::currentDateTimeUtc().toString(Qt::ISODate));
    o.insert(QStringLiteral("kept"), QStringLiteral("on this computer only"));
    const QJsonArray account = rows(QStringLiteral("SELECT * FROM users WHERE id = :me"), me);
    o.insert(QStringLiteral("account"), account.isEmpty() ? QJsonValue() : account.first());
    const QJsonArray profile = rows(QStringLiteral("SELECT * FROM profiles WHERE user_id = :me"), me);
    o.insert(QStringLiteral("profile"), profile.isEmpty() ? QJsonValue() : profile.first());
    const struct { const char* key; const char* sql; } parts[] = {
        { "jobs", "SELECT * FROM jobs WHERE employer_id = :me ORDER BY created_at, id" },
        { "applications", "SELECT * FROM applications WHERE worker_id = :me ORDER BY created_at, id" },
        { "conversations", "SELECT * FROM conversations WHERE :me IN (user_a, user_b) ORDER BY id" },
        { "messages", "SELECT m.* FROM messages m JOIN conversations c ON c.id = m.conversation_id "
                      "WHERE :me IN (c.user_a, c.user_b) ORDER BY m.created_at, m.id" },
        { "reviews_written", "SELECT * FROM reviews WHERE reviewer_id = :me ORDER BY created_at, id" },
        { "reviews_received", "SELECT * FROM reviews WHERE target_id = :me ORDER BY created_at, id" },
        { "transactions", "SELECT t.* FROM transactions t JOIN applications a ON a.id = t.application_id "
                          "JOIN jobs j ON j.id = a.job_id WHERE :me IN (a.worker_id, j.employer_id) ORDER BY t.id" },
        { "saved_jobs", "SELECT * FROM saved_jobs WHERE user_id = :me" },
        { "blocked_users", "SELECT * FROM blocked_users WHERE blocker_id = :me" },
        { "reports", "SELECT * FROM reports WHERE reporter_id = :me ORDER BY id" },
        { "posts", "SELECT * FROM posts WHERE author_id = :me ORDER BY created_at, id" },
        { "post_comments", "SELECT * FROM post_comments WHERE author_id = :me ORDER BY created_at, id" },
        { "post_likes", "SELECT * FROM post_likes WHERE user_id = :me" },
        { "notifications", "SELECT * FROM notifications WHERE user_id = :me ORDER BY created_at, id" },
    };
    for (const auto& part : parts)
        o.insert(QString::fromLatin1(part.key), rows(QString::fromLatin1(part.sql), me));
    return QJsonDocument(o).toJson(QJsonDocument::Indented);
}

void AccountService::exportData(const QUrl& file)
{
    const QString action = QStringLiteral("export");
    if (!checkManageable(action)) return;
    const QString path = file.isLocalFile() ? file.toLocalFile() : file.toString();
    if (path.isEmpty()) { emit failed(action, tr("Choose where to save the file.")); return; }
    auto save = [this, action, path](const QByteArray& json) {
        QSaveFile out(path);
        if (!out.open(QIODevice::WriteOnly) || out.write(json) != json.size() || !out.commit()) {
            finish(action, false, tr("Couldn't save the file there. Choose another folder."));
            return;
        }
        finish(action, true, tr("Your data is saved in %1.").arg(QDir::toNativeSeparators(path)));
    };
    if (online()) {
        setBusy(true);
        m_online->exportData([this, action, save](bool ok, const QByteArray& json, const QString& error) {
            if (!ok) { finish(action, false, error); return; }
            save(json);
        });
        return;
    }
    save(localExport());
}

// ---- Delete -------------------------------------------------------------------

void AccountService::deleteAccount(const QString& password)
{
    const QString action = QStringLiteral("delete");
    if (!checkManageable(action)) return;
    if (online()) {
        setBusy(true);
        m_online->deleteAccount(password, [this, action](bool ok, const QString& message) {
            finish(action, ok, message);
        });
        return;
    }
    if (!localPasswordMatches(password)) { emit failed(action, tr("That password isn't right.")); return; }

    // As on the server (docs/ONLINE_DESIGN.md, "Deleting an account").
    const int me = m_session->currentUserId();
    const QString email = m_session->currentUserEmail();
    auto* ctx = AppContext::instance();
    QSqlDatabase db = Database::db();
    db.transaction();
    bool ok = true;
    auto run = [&](const QString& sql, const QVariantMap& binds = {}) {
        if (!ok) return;
        QSqlQuery q = Database::prepared(sql);
        q.bindValue(QStringLiteral(":me"), me);
        for (auto it = binds.begin(); it != binds.end(); ++it) q.bindValue(it.key(), it.value());
        if (!q.exec()) {
            qWarning("AccountService::deleteAccount: %s", qUtf8Printable(q.lastError().text()));
            ok = false;
        }
    };

    // Applicants to this person's jobs hear that the job is gone.
    QList<QPair<int, QString>> told;
    QSqlQuery applicants = Database::prepared(QStringLiteral(
        "SELECT a.worker_id, j.title FROM applications a JOIN jobs j ON j.id = a.job_id "
        "WHERE j.employer_id = :me AND a.status IN ('pending', 'accepted') AND a.worker_id <> :me"));
    applicants.bindValue(QStringLiteral(":me"), me);
    if (applicants.exec())
        while (applicants.next()) told.append({ applicants.value(0).toInt(), applicants.value(1).toString() });

    // Other people's notifications from this person no longer name them.
    if (ctx && ctx->notifications()) ctx->notifications()->renameActor(me, kFormerMember);
    QSqlQuery n = Database::prepared(QStringLiteral("SELECT full_name FROM users WHERE id = :me"));
    n.bindValue(QStringLiteral(":me"), me);
    const QString full = (n.exec() && n.next()) ? n.value(0).toString().trimmed() : QString();
    if (!full.isEmpty())
        run(QStringLiteral("UPDATE notifications SET title = replace(title, :full, :gone), body = replace(body, :full, :gone) "
                           "WHERE user_id <> :me AND (instr(title, :full) > 0 OR instr(body, :full) > 0)"),
            { { QStringLiteral(":full"), full }, { QStringLiteral(":gone"), kFormerMember } });
    // Reports about the person or what they wrote: what they point at goes.
    run(QStringLiteral(
        "DELETE FROM reports WHERE (target_kind = 'user' AND target_id = :me) "
        "OR (target_kind = 'job' AND target_id IN (SELECT id FROM jobs WHERE employer_id = :me)) "
        "OR (target_kind = 'post' AND target_id IN (SELECT id FROM posts WHERE author_id = :me)) "
        "OR (target_kind = 'comment' AND target_id IN (SELECT id FROM post_comments WHERE author_id = :me)) "
        "OR (target_kind = 'message' AND target_id IN (SELECT id FROM messages WHERE sender_id = :me))"));
    // Everything else goes with the account (ON DELETE CASCADE).
    run(QStringLiteral("DELETE FROM users WHERE id = :me"));
    if (!ok || !db.commit()) {
        db.rollback();
        emit failed(action, tr("Couldn't delete your account. Please try again."));
        return;
    }
    if (ctx && ctx->notifications())
        for (const auto& [worker, title] : std::as_const(told))
            ctx->notifications()->push(worker, QStringLiteral("job_removed"), tr("Job removed"),
                                       tr("\"%1\" was removed by the employer, so your application was closed.").arg(title), 0);
    if (ctx && ctx->settings()) {
        if (ctx->settings()->lastEmail().compare(email, Qt::CaseInsensitive) == 0)
            ctx->settings()->setLastEmail(QString());
        ctx->settings()->forgetAccount(email);
    }
    m_session->clear();
    emit done(action, tr("Your account and everything in it has been deleted."));
}

// ---- Forgotten password ---------------------------------------------------------

void AccountService::sendPasswordReset(const QString& email)
{
    const QString action = QStringLiteral("resetSent");
    if (m_busy) return;
    if (!m_online || !m_online->available()) {
        emit failed(action, tr("Passwords of accounts kept on this computer can't be reset: there's no email to "
                               "send a code to."));
        return;
    }
    setBusy(true);
    m_online->sendPasswordReset(email, [this, action](bool ok, const QString& message) {
        finish(action, ok, message);
    });
}

void AccountService::resetPassword(const QString& email, const QString& code, const QString& next)
{
    const QString action = QStringLiteral("reset");
    if (m_busy || !m_online || !m_online->available()) return;
    setBusy(true);
    m_online->resetPassword(email, code, next, [this, action](bool ok, const QString& message) {
        finish(action, ok, message);
    });
}

} // namespace mw
