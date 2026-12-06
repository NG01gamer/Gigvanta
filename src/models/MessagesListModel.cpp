#include "models/MessagesListModel.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "database/Database.h"
#include "models/AgeRefresh.h"
#include "services/MessagingService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"

#include <QSqlError>
#include <QSqlQuery>
#include <QVariant>
#include <QtGlobal>

namespace mw {

MessagesListModel::MessagesListModel(QObject* parent)
    : MessagesListModel(AppContext::instance()->session(),
                        AppContext::instance()->messaging(), parent) {}

MessagesListModel::MessagesListModel(Session* session,
                                     MessagingService* svc,
                                     QObject* parent)
    : QAbstractListModel(parent), m_session(session), m_svc(svc)
{
    if (m_session) {
        connect(m_session, &Session::changed,
                this, &MessagesListModel::refresh);
    }
    if (m_svc) {
        connect(m_svc, &MessagingService::messagesChanged,
                this, &MessagesListModel::refresh);
    }
    // A message reported here is hidden at once.
    if (auto* app = AppContext::instance()) {
        if (app->safety()) {
            connect(app->safety(), &SafetyService::reported, this, [this](const QString& kind, int) {
                if (kind == QLatin1String("message")) refresh();
            });
        }
    }
    // A sync pulls in the other person's messages without messagesChanged
    // (that would schedule another sync); the open thread must show them.
    if (auto* app = AppContext::instance())
        connect(app, &AppContext::dataRefreshed, this, &MessagesListModel::refresh);
    refreshAgesEveryMinute(this, { CreatedAtDisplayRole });
}

QHash<int, QByteArray> MessagesListModel::roleNames() const
{
    return {
        { IdRole,               "id" },
        { SenderIdRole,         "senderId" },
        { MineRole,             "mine" },
        { BodyRole,             "body" },
        { CreatedAtRole,        "createdAt" },
        { CreatedAtDisplayRole, "createdAtDisplay" },
        { ReportedRole,         "reported" }
    };
}

int MessagesListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QVariant MessagesListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    const Message& msg = m_rows.at(index.row());
    const int me = m_session ? m_session->currentUserId() : 0;
    switch (role) {
    case IdRole:               return msg.id;
    case SenderIdRole:         return msg.senderId;
    case MineRole:             return (msg.senderId == me);
    case BodyRole:             return msg.body;
    case CreatedAtRole:        return static_cast<qlonglong>(msg.createdAt);
    case CreatedAtDisplayRole: return mw::fmt::relativeTime(msg.createdAt);
    case ReportedRole:         return msg.reported;
    default:                   return {};
    }
}

void MessagesListModel::setConversationId(int id)
{
    if (m_conversationId == id) return;
    m_conversationId = id;
    emit conversationChanged();
    refresh();
}

QVariantMap MessagesListModel::get(int row) const
{
    QVariantMap m;
    if (row < 0 || row >= m_rows.size()) return m;
    const Message& msg = m_rows.at(row);
    const int me = m_session ? m_session->currentUserId() : 0;
    m.insert(QStringLiteral("id"),               msg.id);
    m.insert(QStringLiteral("senderId"),         msg.senderId);
    m.insert(QStringLiteral("mine"),             msg.senderId == me);
    m.insert(QStringLiteral("body"),             msg.body);
    m.insert(QStringLiteral("createdAt"),        static_cast<qlonglong>(msg.createdAt));
    m.insert(QStringLiteral("createdAtDisplay"), mw::fmt::relativeTime(msg.createdAt));
    m.insert(QStringLiteral("reported"),         msg.reported);
    return m;
}

void MessagesListModel::refresh()
{
    beginResetModel();
    m_rows.clear();

    if (m_conversationId <= 0) {
        endResetModel();
        return;
    }

    auto q = Database::prepared(QStringLiteral(
        "SELECT m.id, m.conversation_id, m.sender_id, m.body, m.read, m.created_at, "
        "       EXISTS(SELECT 1 FROM reports r WHERE r.target_kind = 'message' AND r.target_id = m.id "
        "              AND r.reporter_id = :me) "
        "FROM messages m "
        "WHERE m.conversation_id = :conv "
        "ORDER BY m.created_at ASC"));
    q.bindValue(QStringLiteral(":conv"), m_conversationId);
    q.bindValue(QStringLiteral(":me"), m_session ? m_session->currentUserId() : 0);
    if (!q.exec()) {
        qWarning("MessagesListModel::refresh: query failed: %s",
                 qUtf8Printable(q.lastError().text()));
        endResetModel();
        return;
    }

    while (q.next()) {
        Message m;
        m.id             = q.value(0).toInt();
        m.conversationId = q.value(1).toInt();
        m.senderId       = q.value(2).toInt();
        m.body           = q.value(3).toString();
        m.read           = q.value(4).toInt() != 0;
        m.createdAt      = q.value(5).toLongLong();
        m.reported       = q.value(6).toInt() != 0;
        if (m.reported) m.body = QStringLiteral("You reported this message, so it's hidden.");
        m_rows.push_back(std::move(m));
    }

    endResetModel();
    emit countChanged();
}

} // namespace mw
