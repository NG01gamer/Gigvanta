#include "models/NotificationsListModel.h"

#include "core/Session.h"
#include "database/Database.h"
#include "services/NotificationsService.h"
#include "utils/Formatting.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

NotificationsListModel::NotificationsListModel(Session* session,
                                               NotificationsService* svc,
                                               QObject* parent)
    : QAbstractListModel(parent)
    , m_session(session)
    , m_svc(svc)
{
    if (m_session) {
        connect(m_session, &Session::changed,
                this, &NotificationsListModel::refresh);
    }
    if (m_svc) {
        connect(m_svc, &NotificationsService::changed,
                this, &NotificationsListModel::refresh);
    }
    // Times ("4 min ago") are worked out when a row is read; without this an
    // open Notifications page kept them while they went out of date.
    m_ages = new QTimer(this);
    m_ages->setObjectName(QStringLiteral("ageTimer"));
    m_ages->setInterval(60 * 1000);
    connect(m_ages, &QTimer::timeout, this, &NotificationsListModel::refreshAges);
    m_ages->start();
    refresh();
}

void NotificationsListModel::refreshAges()
{
    if (!m_rows.isEmpty())
        emit dataChanged(index(0), index(m_rows.size() - 1), { CreatedAtDisplayRole });
}

int NotificationsListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QHash<int, QByteArray> NotificationsListModel::roleNames() const
{
    return {
        { IdRole,               "id" },
        { KindRole,             "kind" },
        { TitleRole,            "title" },
        { BodyRole,             "body" },
        { LinkIdRole,           "linkId" },
        { ReadRole,             "read" },
        { CreatedAtRole,        "createdAt" },
        { CreatedAtDisplayRole, "createdAtDisplay" },
    };
}

QVariant NotificationsListModel::roleValue(const Notification& r, int role) const
{
    switch (role) {
    case IdRole:               return r.id;
    case KindRole:             return r.kind;
    case TitleRole:            return r.title;
    case BodyRole:             return r.body;
    case LinkIdRole:           return r.linkId;
    case ReadRole:             return r.read;
    case CreatedAtRole:        return r.createdAt;
    case CreatedAtDisplayRole: return fmt::relativeTime(r.createdAt);
    default:                   return {};
    }
}

QVariant NotificationsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    return roleValue(m_rows.at(index.row()), role);
}

QVariantMap NotificationsListModel::get(int row) const
{
    QVariantMap out;
    if (row < 0 || row >= m_rows.size()) return out;
    const Notification& r = m_rows.at(row);
    const auto names = roleNames();
    for (auto it = names.constBegin(); it != names.constEnd(); ++it) {
        out.insert(QString::fromLatin1(it.value()), roleValue(r, it.key()));
    }
    return out;
}

void NotificationsListModel::markRead(int id)
{
    if (m_svc) m_svc->markRead(id);
}

void NotificationsListModel::markAllRead()
{
    if (m_svc) m_svc->markAllRead();
}

void NotificationsListModel::refresh()
{
    beginResetModel();
    m_rows.clear();

    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) {
        endResetModel();
        return;
    }

    // Newest first. Times are whole seconds, so rows written in the same
    // second (a pay change, then closing a job) go by the order they came
    // in. What a block hides elsewhere is left out (see visibleSql()).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, user_id, kind, title, body, link_id, read, created_at "
        "FROM notifications n "
        "WHERE n.user_id=:me AND ") + NotificationsService::visibleSql() + QStringLiteral(
        " ORDER BY n.created_at DESC, n.id DESC"));
    q.bindValue(QStringLiteral(":me"), me);

    if (!q.exec()) {
        qWarning("NotificationsListModel::refresh: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        endResetModel();
        return;
    }

    while (q.next()) {
        Notification r;
        r.id        = q.value(QStringLiteral("id")).toInt();
        r.userId    = q.value(QStringLiteral("user_id")).toInt();
        r.kind      = q.value(QStringLiteral("kind")).toString();
        r.title     = q.value(QStringLiteral("title")).toString();
        r.body      = q.value(QStringLiteral("body")).toString();
        r.linkId    = q.value(QStringLiteral("link_id")).toInt();
        r.read      = q.value(QStringLiteral("read")).toInt() != 0;
        r.createdAt = q.value(QStringLiteral("created_at")).toLongLong();
        m_rows.push_back(r);
    }

    endResetModel();
    emit countChanged();
}

} // namespace mw
