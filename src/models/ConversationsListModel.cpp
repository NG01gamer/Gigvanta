#include "models/ConversationsListModel.h"

#include "core/Session.h"
#include "database/Database.h"
#include "models/AgeRefresh.h"
#include "services/SafetyService.h"
#include "services/MessagingService.h"
#include "utils/Formatting.h"

#include <QSqlError>
#include <QSqlQuery>
#include <QVariant>
#include <QtGlobal>

namespace mw {

ConversationsListModel::ConversationsListModel(Session* session,
                                               MessagingService* svc,
                                               QObject* parent)
    : QAbstractListModel(parent), m_session(session), m_svc(svc)
{
    if (m_session) {
        // The conversation open on screen was the previous account's:
        // forget it before anything (AppContext::refreshAll marks the open
        // one read) acts on it for the account switched to.
        connect(m_session, &Session::changed, this, [this] {
            setOpenId(0);
            refresh();
        });
    }
    if (m_svc) {
        connect(m_svc, &MessagingService::messagesChanged,
                this, &ConversationsListModel::refresh);
    }
    refreshAgesEveryMinute(this, { LastMessageDisplayRole });
    refresh();
}

QHash<int, QByteArray> ConversationsListModel::roleNames() const
{
    return {
        { IdRole,                   "id" },
        { OtherUserIdRole,          "otherUserId" },
        { OtherUserNameRole,        "otherUserName" },
        { OtherUserAvatarColorRole, "otherUserAvatarColor" },
        { OtherUserInitialsRole,    "otherUserInitials" },
        { JobIdRole,                "jobId" },
        { JobTitleRole,             "jobTitle" },
        { JobIsDemoRole,            "jobIsDemo" },
        { LastMessageRole,          "lastMessage" },
        { LastMessageAtRole,        "lastMessageAt" },
        { LastMessageDisplayRole,   "lastMessageDisplay" },
        { UnreadCountRole,          "unreadCount" }
    };
}

int ConversationsListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QVariant ConversationsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    const Conversation& c = m_rows.at(index.row());
    switch (role) {
    case IdRole:                   return c.id;
    case OtherUserIdRole:          return c.otherUserId;
    case OtherUserNameRole:        return c.otherUserName;
    case OtherUserAvatarColorRole: return c.otherUserAvatarColor;
    case OtherUserInitialsRole:    return c.otherUserInitials;
    case JobIdRole:                return c.jobId;
    case JobTitleRole:             return c.jobTitle;
    case JobIsDemoRole:            return c.jobIsDemo;
    case LastMessageRole:          return c.lastMessage;
    case LastMessageAtRole:        return static_cast<qlonglong>(c.lastMessageAt);
    case LastMessageDisplayRole:   return mw::fmt::relativeTime(c.lastMessageAt);
    case UnreadCountRole:          return c.unreadCount;
    default:                       return {};
    }
}

QVariantMap ConversationsListModel::toMap(const Conversation& c)
{
    QVariantMap m;
    m.insert(QStringLiteral("id"),                   c.id);
    m.insert(QStringLiteral("otherUserId"),          c.otherUserId);
    m.insert(QStringLiteral("otherUserName"),        c.otherUserName);
    m.insert(QStringLiteral("otherUserAvatarColor"), c.otherUserAvatarColor);
    m.insert(QStringLiteral("otherUserInitials"),    c.otherUserInitials);
    m.insert(QStringLiteral("jobId"),                c.jobId);
    m.insert(QStringLiteral("jobTitle"),             c.jobTitle);
    m.insert(QStringLiteral("jobIsDemo"),            c.jobIsDemo);
    m.insert(QStringLiteral("lastMessage"),          c.lastMessage);
    m.insert(QStringLiteral("lastMessageAt"),        static_cast<qlonglong>(c.lastMessageAt));
    m.insert(QStringLiteral("lastMessageDisplay"),   mw::fmt::relativeTime(c.lastMessageAt));
    m.insert(QStringLiteral("unreadCount"),          c.unreadCount);
    return m;
}

QVariantMap ConversationsListModel::get(int row) const
{
    if (row < 0 || row >= m_rows.size()) return {};
    return toMap(m_rows.at(row));
}

QVariantMap ConversationsListModel::getById(int conversationId) const
{
    for (const Conversation& c : m_all)
        if (c.id == conversationId) return toMap(c);
    return {};
}

void ConversationsListModel::setSearchTerm(const QString& term)
{
    if (term == m_searchTerm) return;
    m_searchTerm = term;
    beginResetModel();
    applyFilter();
    endResetModel();
    emit searchTermChanged();
    emit countChanged();
}

void ConversationsListModel::setOpenId(int id)
{
    if (id == m_openId) return;
    m_openId = id;
    beginResetModel();
    applyFilter();
    endResetModel();
    emit openIdChanged();
    emit countChanged();
}

bool ConversationsListModel::matches(const Conversation& c) const
{
    if (!c.hasMessages && c.id != m_openId) return false;
    // Case and accents don't matter: "novakova" finds "Nováková".
    const QString t = fmt::foldForSearch(m_searchTerm.trimmed());
    if (t.isEmpty()) return true;
    return fmt::foldForSearch(c.otherUserName).contains(t)
        || fmt::foldForSearch(c.jobTitle).contains(t)
        || fmt::foldForSearch(c.lastMessage).contains(t);
}

void ConversationsListModel::applyFilter()
{
    m_rows.clear();
    for (const Conversation& c : m_all)
        if (matches(c)) m_rows.push_back(c);
}

void ConversationsListModel::refresh()
{
    beginResetModel();
    m_all.clear();
    m_rows.clear();

    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) {
        endResetModel();
        emit countChanged();
        return;
    }

    // One row per conversation the current user is part of. The other
    // participant is whichever of (user_a, user_b) is not me. We use a correlated
    // subquery for the last message body + an unread-count subquery scoped to
    // messages sent by the OTHER party.
    const QString sql = QStringLiteral(
        "SELECT c.id, "
        "       c.user_a, c.user_b, "
        "       CASE WHEN c.user_a = :me THEN c.user_b ELSE c.user_a END AS other_id, "
        "       u.full_name, u.avatar_color, "
        "       COALESCE(c.job_id, 0) AS jid, "
        // A chat kept from a job since deleted (Migrations v18) says so, as
        // on the website ("About a job that was deleted").
        "       COALESCE(j.title, CASE WHEN c.former_job_id IS NOT NULL THEN 'a job that was deleted' END, '') "
        "         AS job_title, "
        "       c.last_message_at, "
        // A message the signed-in person reported is hidden from them here too.
        "       (SELECT CASE WHEN EXISTS(SELECT 1 FROM reports r WHERE r.target_kind = 'message' "
        "                                AND r.target_id = m.id AND r.reporter_id = :me) "
        "                    THEN 'You reported this message, so it''s hidden.' ELSE m.body END "
        "          FROM messages m "
        "          WHERE m.conversation_id = c.id "
        "          ORDER BY m.created_at DESC LIMIT 1) AS last_body, "
        "       (SELECT COUNT(*) FROM messages m2 "
        "          WHERE m2.conversation_id = c.id "
        "            AND m2.read = 0 "
        "            AND m2.sender_id <> :me) AS unread, "
        "       COALESCE(p.private_profile, 0) AS private_profile, "
        "       (COALESCE(j.description, '') LIKE '(Demo)%') AS job_is_demo, "
        "       EXISTS (SELECT 1 FROM messages m3 WHERE m3.conversation_id = c.id) AS has_messages "
        "FROM conversations c "
        "LEFT JOIN jobs j ON j.id = c.job_id "
        "LEFT JOIN users u ON u.id = CASE WHEN c.user_a = :me THEN c.user_b ELSE c.user_a END "
        "LEFT JOIN profiles p ON p.user_id = u.id "
        "WHERE (c.user_a = :me OR c.user_b = :me) "
        "  AND NOT EXISTS (SELECT 1 FROM blocked_users b "
        "                  WHERE (b.blocker_id = :me AND b.blocked_id = u.id) "
        "                     OR (b.blocker_id = u.id AND b.blocked_id = :me)) "
        "ORDER BY c.last_message_at DESC");

    auto q = Database::prepared(sql);
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec()) {
        qWarning("ConversationsListModel::refresh: query failed: %s",
                 qUtf8Printable(q.lastError().text()));
        endResetModel();
        emit countChanged();
        return;
    }

    while (q.next()) {
        Conversation c;
        c.id                   = q.value(0).toInt();
        c.userA                = q.value(1).toInt();
        c.userB                = q.value(2).toInt();
        c.otherUserId          = q.value(3).toInt();
        c.otherUserName        = q.value(4).toString();
        if (q.value(11).toInt() != 0)
            c.otherUserName = SafetyService::maskedName(c.otherUserName);
        c.otherUserAvatarColor = q.value(5).toString();
        c.otherUserInitials    = mw::fmt::initials(c.otherUserName);
        c.jobId                = q.value(6).toInt();
        c.jobTitle             = q.value(7).toString();
        c.lastMessageAt        = q.value(8).toLongLong();
        c.lastMessage          = q.value(9).toString();
        c.unreadCount          = q.value(10).toInt();
        c.jobIsDemo            = q.value(12).toInt() != 0;
        c.hasMessages          = q.value(13).toInt() != 0;
        m_all.push_back(std::move(c));
    }

    applyFilter();
    endResetModel();
    emit countChanged();
}

} // namespace mw
