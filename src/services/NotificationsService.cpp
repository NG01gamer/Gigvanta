#include "services/NotificationsService.h"

#include "core/Session.h"
#include "database/Database.h"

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
                                int linkId)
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
        "INSERT INTO notifications (user_id, kind, title, body, link_id, read, created_at) "
        "VALUES (:user_id, :kind, :title, :body, :link_id, 0, :created_at)"));
    q.bindValue(QStringLiteral(":user_id"),    userId);
    q.bindValue(QStringLiteral(":kind"),       kind);
    q.bindValue(QStringLiteral(":title"),      title);
    q.bindValue(QStringLiteral(":body"),       body);
    q.bindValue(QStringLiteral(":link_id"),    linkId);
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

int NotificationsService::unreadCount() const
{
    if (!m_session || !m_session->loggedIn()) return 0;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT COUNT(*) FROM notifications WHERE user_id=:me AND read=0"));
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
