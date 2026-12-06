#include "services/NotificationsService.h"

#include "core/Session.h"
#include "database/Database.h"

#include <QRegularExpression>
#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

NotificationsService::NotificationsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

void NotificationsService::push(int userId, const QString& kind,
                                const QString& title, const QString& body,
                                int linkId, int actorId)
{
    if (userId <= 0) {
        qWarning("NotificationsService::push: invalid userId");
        return;
    }
    if (kind.isEmpty() || title.isEmpty()) {
        qWarning("NotificationsService::push: kind and title are required");
        return;
    }

    // In an online account's copy the server writes other people's
    // notifications (private.notify); a local row for them would never sync
    // and would only pile up here.
    const bool forSomeoneElse = !m_session || m_session->currentUserId() != userId;
    if (forSomeoneElse && Database::instance().fileName().startsWith(QLatin1String("online-")))
        return;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO notifications (user_id, kind, title, body, link_id, actor_id, read, created_at) "
        "VALUES (:user_id, :kind, :title, :body, :link_id, :actor_id, 0, :created_at)"));
    q.bindValue(QStringLiteral(":user_id"),    userId);
    q.bindValue(QStringLiteral(":kind"),       kind);
    q.bindValue(QStringLiteral(":title"),      title);
    q.bindValue(QStringLiteral(":body"),       body);
    q.bindValue(QStringLiteral(":link_id"),    linkId);
    q.bindValue(QStringLiteral(":actor_id"),   actorId > 0 ? QVariant(actorId) : QVariant());
    q.bindValue(QStringLiteral(":created_at"), Database::now());

    if (!q.exec()) {
        qWarning("NotificationsService::push: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    emit changed();
    if (m_session && m_session->currentUserId() == userId)
        emit unreadCountChanged();
}

void NotificationsService::markAllRead()
{
    if (!m_session || !m_session->loggedIn()) return;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE notifications SET read=1 WHERE user_id=:me AND read=0"));
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());

    if (!q.exec()) {
        qWarning("NotificationsService::markAllRead: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    emit changed();
    emit unreadCountChanged();
}

void NotificationsService::markRead(int notificationId)
{
    if (!m_session || !m_session->loggedIn() || notificationId <= 0) return;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE notifications SET read=1 WHERE id=:id AND user_id=:me"));
    q.bindValue(QStringLiteral(":id"), notificationId);
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());

    if (!q.exec()) {
        qWarning("NotificationsService::markRead: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    emit changed();
    emit unreadCountChanged();
}

void NotificationsService::markConversationRead(int conversationId)
{
    if (!m_session || !m_session->loggedIn() || conversationId <= 0) return;

    // A "message" notification links to its conversation (offline the local
    // id; online the sync maps the server's conversation id to it).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE notifications SET read=1 "
        "WHERE user_id=:me AND kind='message' AND link_id=:conv AND read=0"));
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    q.bindValue(QStringLiteral(":conv"), conversationId);

    if (!q.exec()) {
        qWarning("NotificationsService::markConversationRead: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }
    if (q.numRowsAffected() <= 0) return;

    emit changed();
    emit unreadCountChanged();
}

QString NotificationsService::visibleSql()
{
    // Who a notification may be from, as the people blocking hides
    // elsewhere: the other person in a message's conversation; for an
    // employer's "applied"/"withdrew" and for "rated you", the person it
    // says it is from (actor_id); otherwise the employer of the job (the
    // account itself for an employer). Comments are not written across a
    // block in the first place.
    //
    // Notifications from before actor_id (local schema v13, and on the
    // server 20261210000001_notification_actor.sql) name only the job, so
    // for those the person is worked out from the times: the worker on that
    // job whose application was made or changed nearest that time, the
    // reviewer on that job nearest that time, or with no review the
    // employer. When two people are equally near (in the same second) it
    // goes with either one blocked.
    //
    // Each kind is checked against the one person a block row names, so the
    // nearest-in-time search only runs when that person applied to or rated
    // the job: comparing every application on a job with every other one,
    // for every notification, made the bell take seconds on a job with a
    // few hundred applicants.
    static const QString appDist = QStringLiteral(
        "MIN(ABS(%1.created_at - n.created_at), ABS(COALESCE(%1.updated_at, %1.created_at) - n.created_at))");
    static const QString revDist = QStringLiteral("ABS(%1.created_at - n.created_at)");
    static const QString other = QStringLiteral(
        "(CASE WHEN b.blocker_id = :me THEN b.blocked_id ELSE b.blocker_id END)");
    return QStringLiteral(
        "NOT EXISTS (SELECT 1 FROM blocked_users b "
        "  WHERE (b.blocker_id = :me OR b.blocked_id = :me) "
        "    AND (EXISTS (SELECT 1 FROM conversations c "
        "          WHERE n.kind = 'message' AND c.id = n.link_id "
        "            AND (CASE WHEN c.user_a = :me THEN c.user_b ELSE c.user_a END) = %5) "
        "      OR (n.kind IN ('application', 'application_withdrawn', 'new_application', 'review') "
        "          AND n.actor_id = %5) "
        "      OR EXISTS (SELECT 1 FROM applications a "
        "          WHERE n.kind IN ('application', 'application_withdrawn', 'new_application') "
        "            AND n.actor_id IS NULL "
        "            AND a.job_id = n.link_id AND a.worker_id = %5 "
        "            AND %1 = (SELECT MIN(%2) FROM applications a2 WHERE a2.job_id = n.link_id)) "
        "      OR EXISTS (SELECT 1 FROM reviews r "
        "          WHERE n.kind = 'review' AND n.actor_id IS NULL "
        "            AND r.job_id = n.link_id AND r.target_id = :me AND r.reviewer_id = %5 "
        "            AND %3 = (SELECT MIN(%4) FROM reviews r2 "
        "                      WHERE r2.job_id = n.link_id AND r2.target_id = :me)) "
        "      OR EXISTS (SELECT 1 FROM jobs j "
        "          WHERE j.id = n.link_id AND j.employer_id = %5 "
        "            AND (n.kind IN ('application_status', 'job', 'job_closed', 'job_removed') "
        "                 OR (n.kind = 'review' AND n.actor_id IS NULL "
        "                     AND NOT EXISTS (SELECT 1 FROM reviews r3 "
        "                       WHERE r3.job_id = n.link_id AND r3.target_id = :me))))))")
        .arg(appDist.arg(QLatin1String("a")), appDist.arg(QLatin1String("a2")),
             revDist.arg(QLatin1String("r")), revDist.arg(QLatin1String("r2")), other);
}

bool NotificationsService::withName(const QString& kind, QString* title, QString* body, const QString& name)
{
    // Each pattern has three parts: what comes before the name, the name,
    // and what comes after it. The app's own texts, and the server's (an
    // online account's copy has those).
    static const auto opts = QRegularExpression::DotMatchesEverythingOption;
    static const QRegularExpression message(QStringLiteral("^(New message from )(.*)()$"), opts);
    static const QRegularExpression application(QStringLiteral(
        "^()(.*?)( (?:applied to|applied again to|withdrew from|withdrew their application to) .*)$"), opts);
    static const QRegularExpression review(QStringLiteral(
        "^(You received a [0-9]+-star review from )(.*)(\\.)$|^()(.*?)( rated you [0-9]+/5 for .*)$"), opts);
    static const QRegularExpression comment(QStringLiteral("^()(.*?)(: .*)$"), opts);

    const QRegularExpression* rx = nullptr;
    QString* text = body;
    if (kind == QLatin1String("message")) { rx = &message; text = title; }
    else if (kind == QLatin1String("application") || kind == QLatin1String("new_application")
             || kind == QLatin1String("application_withdrawn")) rx = &application;
    else if (kind == QLatin1String("review")) rx = &review;
    else if (kind == QLatin1String("comment")) rx = &comment;
    if (!rx) return false;
    const QRegularExpressionMatch m = rx->match(*text);
    if (!m.hasMatch()) return false;
    const int first = m.capturedStart(1) >= 0 ? 1 : 4;   // which alternative matched (review)
    *text = m.captured(first) + name + m.captured(first + 2);
    return true;
}

void NotificationsService::renameActor(int actorId, const QString& name)
{
    if (actorId <= 0) return;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, kind, title, body FROM notifications WHERE actor_id = :a AND user_id <> :a"));
    q.bindValue(QStringLiteral(":a"), actorId);
    if (!q.exec()) {
        qWarning("NotificationsService::renameActor: SQL error: %s", qUtf8Printable(q.lastError().text()));
        return;
    }
    bool any = false;
    while (q.next()) {
        QString title = q.value(2).toString();
        QString body = q.value(3).toString();
        if (!withName(q.value(1).toString(), &title, &body, name)
            || (title == q.value(2).toString() && body == q.value(3).toString()))
            continue;
        QSqlQuery u = Database::prepared(QStringLiteral(
            "UPDATE notifications SET title = :t, body = :b WHERE id = :id"));
        u.bindValue(QStringLiteral(":t"), title);
        u.bindValue(QStringLiteral(":b"), body);
        u.bindValue(QStringLiteral(":id"), q.value(0));
        if (!u.exec())
            qWarning("NotificationsService::renameActor: SQL error: %s", qUtf8Printable(u.lastError().text()));
        else
            any = true;
    }
    if (any) emit changed();
}

int NotificationsService::unreadCount() const
{
    if (!m_session || !m_session->loggedIn()) return 0;

    // As the list shows them (NotificationsListModel).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT COUNT(*) FROM notifications n WHERE n.user_id=:me AND n.read=0 AND ") + visibleSql());
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());

    if (!q.exec()) {
        qWarning("NotificationsService::unreadCount: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return 0;
    }
    if (!q.next()) return 0;
    return q.value(0).toInt();
}

} // namespace mw
