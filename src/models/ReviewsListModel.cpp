#include "models/ReviewsListModel.h"

#include "core/AppContext.h"
#include "db/Database.h"
#include "services/ReviewsService.h"
#include "utils/Formatting.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

ReviewsListModel::ReviewsListModel(QObject* parent)
    : ReviewsListModel(nullptr, parent)
{
}

ReviewsListModel::ReviewsListModel(ReviewsService* svc, QObject* parent)
    : QAbstractListModel(parent)
    , m_svc(svc)
{
    if (!m_svc) {
        if (auto* ctx = AppContext::instance())
            m_svc = ctx->reviews();
    }
    if (m_svc) {
        connect(m_svc, &ReviewsService::changed,
                this, &ReviewsListModel::refresh);
    }
    refresh();
}

int ReviewsListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QHash<int, QByteArray> ReviewsListModel::roleNames() const
{
    return {
        { IdRole,               "id" },
        { JobIdRole,            "jobId" },
        { JobTitleRole,         "jobTitle" },
        { ReviewerIdRole,       "reviewerId" },
        { ReviewerNameRole,     "reviewerName" },
        { RatingRole,           "rating" },
        { CommentRole,          "comment" },
        { CreatedAtRole,        "createdAt" },
        { CreatedAtDisplayRole, "createdAtDisplay" },
    };
}

QVariant ReviewsListModel::roleValue(const Review& r, int role) const
{
    switch (role) {
    case IdRole:               return r.id;
    case JobIdRole:            return r.jobId;
    case JobTitleRole:         return r.jobTitle;
    case ReviewerIdRole:       return r.reviewerId;
    case ReviewerNameRole:     return r.reviewerName;
    case RatingRole:           return r.rating;
    case CommentRole:          return r.comment;
    case CreatedAtRole:        return r.createdAt;
    case CreatedAtDisplayRole: return fmt::relativeTime(r.createdAt);
    default:                   return {};
    }
}

QVariant ReviewsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    return roleValue(m_rows.at(index.row()), role);
}

QVariantMap ReviewsListModel::get(int row) const
{
    QVariantMap out;
    if (row < 0 || row >= m_rows.size()) return out;
    const Review& r = m_rows.at(row);
    const auto names = roleNames();
    for (auto it = names.constBegin(); it != names.constEnd(); ++it) {
        out.insert(QString::fromLatin1(it.value()), roleValue(r, it.key()));
    }
    return out;
}

void ReviewsListModel::setTargetUserId(int v)
{
    if (m_targetUserId == v) return;
    m_targetUserId = v;
    emit targetUserIdChanged();
    refresh();
}

void ReviewsListModel::refresh()
{
    beginResetModel();
    m_rows.clear();

    if (m_targetUserId <= 0) {
        endResetModel();
        return;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT r.id, r.job_id, r.reviewer_id, r.target_id, r.rating, r.comment, "
        "       r.created_at, COALESCE(j.title,'') AS job_title, u.full_name AS reviewer_name "
        "FROM reviews r "
        "LEFT JOIN jobs j ON j.id=r.job_id "
        "JOIN users u ON u.id=r.reviewer_id "
        "WHERE r.target_id=:target_id "
        "ORDER BY r.created_at DESC"));
    q.bindValue(QStringLiteral(":target_id"), m_targetUserId);

    if (!q.exec()) {
        qWarning("ReviewsListModel::refresh: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        endResetModel();
        return;
    }

    while (q.next()) {
        Review r;
        r.id           = q.value(QStringLiteral("id")).toInt();
        r.jobId        = q.value(QStringLiteral("job_id")).toInt();
        r.reviewerId   = q.value(QStringLiteral("reviewer_id")).toInt();
        r.targetId     = q.value(QStringLiteral("target_id")).toInt();
        r.rating       = q.value(QStringLiteral("rating")).toInt();
        r.comment      = q.value(QStringLiteral("comment")).toString();
        r.createdAt    = q.value(QStringLiteral("created_at")).toLongLong();
        r.jobTitle     = q.value(QStringLiteral("job_title")).toString();
        r.reviewerName = q.value(QStringLiteral("reviewer_name")).toString();
        m_rows.push_back(r);
    }

    endResetModel();
    emit countChanged();
}

} // namespace mw
