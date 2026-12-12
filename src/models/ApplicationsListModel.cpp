#include "models/ApplicationsListModel.h"

#include "core/Session.h"
#include "database/Database.h"
#include "models/AgeRefresh.h"
#include "services/SafetyService.h"
#include "services/ApplicationsService.h"
#include "utils/Formatting.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>
#include <QtGlobal>

namespace mw {

ApplicationsListModel::ApplicationsListModel(Mode mode,
                                             Session* session,
                                             ApplicationsService* svc,
                                             QObject* parent)
    : QAbstractListModel(parent), m_mode(mode), m_session(session), m_svc(svc)
{
    if (m_session) {
        connect(m_session, &Session::changed,
                this, &ApplicationsListModel::refresh);
    }
    if (m_svc) {
        connect(m_svc, &ApplicationsService::applicationsChanged,
                this, &ApplicationsListModel::refresh);
    }
    refreshAgesEveryMinute(this, { CreatedAtDisplayRole, UpdatedAtDisplayRole });
    refresh();
}

QHash<int, QByteArray> ApplicationsListModel::roleNames() const
{
    return {
        { IdRole,               "id" },
        { JobIdRole,            "jobId" },
        { JobTitleRole,         "jobTitle" },
        { WorkerIdRole,         "workerId" },
        { WorkerNameRole,       "workerName" },
        { EmployerIdRole,       "employerId" },
        { EmployerNameRole,     "employerName" },
        { CoverMessageRole,     "coverMessage" },
        { StatusRole,           "status" },
        { CreatedAtRole,        "createdAt" },
        { CreatedAtDisplayRole, "createdAtDisplay" },
        { UpdatedAtRole,        "updatedAt" },
        { UpdatedAtDisplayRole, "updatedAtDisplay" },
        { PaymentRole,          "payment" },
        { PaymentDisplayRole,   "paymentDisplay" },
        { PaymentTypeRole,      "paymentType" },
        { IsDemoRole,           "isDemo" },
        { WorkerAvatarColorRole,   "workerAvatarColor" },
        { EmployerAvatarColorRole, "employerAvatarColor" },
        { JobStatusRole,        "jobStatus" },
        { ShortlistedRole,      "shortlisted" },
        { ShortlistedAtRole,    "shortlistedAt" },
        { WorkerConfirmedRole,  "workerConfirmed" },
        { CancelReasonRole,     "cancelReason" },
        { CancelledByRole,      "cancelledBy" }
    };
}

int ApplicationsListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QVariant ApplicationsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    const Application& a = m_rows.at(index.row());
    switch (role) {
    case IdRole:               return a.id;
    case JobIdRole:            return a.jobId;
    case JobTitleRole:         return a.jobTitle;
    case WorkerIdRole:         return a.workerId;
    case WorkerNameRole:       return a.workerName;
    case EmployerIdRole:       return a.employerId;
    case EmployerNameRole:     return a.employerName;
    case CoverMessageRole:     return a.coverMessage;
    case StatusRole:           return a.status;
    case CreatedAtRole:        return static_cast<qlonglong>(a.createdAt);
    case CreatedAtDisplayRole: return mw::fmt::relativeTime(a.createdAt);
    case UpdatedAtRole:        return static_cast<qlonglong>(a.updatedAt);
    case UpdatedAtDisplayRole: return mw::fmt::relativeTime(a.updatedAt);
    case PaymentRole:          return a.payment;
    case PaymentDisplayRole:   return mw::fmt::payment(a.paymentType, a.payment);
    case PaymentTypeRole:      return a.paymentType;
    case IsDemoRole:           return a.isDemo;
    case WorkerAvatarColorRole:   return a.workerAvatarColor;
    case EmployerAvatarColorRole: return a.employerAvatarColor;
    case JobStatusRole:        return a.jobStatus;
    case ShortlistedRole:      return a.status == QLatin1String("pending") && a.shortlistedAt > 0;
    case ShortlistedAtRole:    return static_cast<qlonglong>(a.shortlistedAt);
    case WorkerConfirmedRole:  return a.workerConfirmedAt > 0;
    case CancelReasonRole:     return a.cancelReason;
    case CancelledByRole:      return a.cancelledBy;
    default:                   return {};
    }
}

void ApplicationsListModel::setJobFilter(int id)
{
    if (m_jobFilter == id) return;
    m_jobFilter = id;
    emit jobFilterChanged();
    if (m_mode == ForJob) refresh();
}

void ApplicationsListModel::setStatusFilter(const QString& s)
{
    if (m_statusFilter == s) return;
    m_statusFilter = s;
    emit filterChanged();
    refresh();
}

QVariantMap ApplicationsListModel::get(int row) const
{
    QVariantMap m;
    if (row < 0 || row >= m_rows.size()) return m;
    const Application& a = m_rows.at(row);
    m.insert(QStringLiteral("id"),               a.id);
    m.insert(QStringLiteral("jobId"),            a.jobId);
    m.insert(QStringLiteral("jobTitle"),         a.jobTitle);
    m.insert(QStringLiteral("workerId"),         a.workerId);
    m.insert(QStringLiteral("workerName"),       a.workerName);
    m.insert(QStringLiteral("employerId"),       a.employerId);
    m.insert(QStringLiteral("employerName"),     a.employerName);
    m.insert(QStringLiteral("coverMessage"),     a.coverMessage);
    m.insert(QStringLiteral("status"),           a.status);
    m.insert(QStringLiteral("createdAt"),        static_cast<qlonglong>(a.createdAt));
    m.insert(QStringLiteral("createdAtDisplay"), mw::fmt::relativeTime(a.createdAt));
    m.insert(QStringLiteral("updatedAt"),        static_cast<qlonglong>(a.updatedAt));
    m.insert(QStringLiteral("updatedAtDisplay"), mw::fmt::relativeTime(a.updatedAt));
    m.insert(QStringLiteral("payment"),          a.payment);
    m.insert(QStringLiteral("paymentDisplay"),   mw::fmt::payment(a.paymentType, a.payment));
    m.insert(QStringLiteral("paymentType"),      a.paymentType);
    m.insert(QStringLiteral("isDemo"),           a.isDemo);
    m.insert(QStringLiteral("workerAvatarColor"),   a.workerAvatarColor);
    m.insert(QStringLiteral("employerAvatarColor"), a.employerAvatarColor);
    m.insert(QStringLiteral("jobStatus"),        a.jobStatus);
    m.insert(QStringLiteral("shortlisted"),      a.status == QLatin1String("pending") && a.shortlistedAt > 0);
    m.insert(QStringLiteral("shortlistedAt"),    static_cast<qlonglong>(a.shortlistedAt));
    m.insert(QStringLiteral("workerConfirmed"),  a.workerConfirmedAt > 0);
    m.insert(QStringLiteral("cancelReason"),     a.cancelReason);
    m.insert(QStringLiteral("cancelledBy"),      a.cancelledBy);
    return m;
}

void ApplicationsListModel::refresh()
{
    beginResetModel();
    m_rows.clear();

    const int me = m_session ? m_session->currentUserId() : 0;

    // All three queries select the same column shape so we can share the
    // row-building loop below.
    const QString selectCols = QStringLiteral(
        "SELECT a.id, a.job_id, a.worker_id, a.cover_message, a.status, "
        "       a.created_at, a.updated_at, "
        "       j.title, j.payment, j.payment_type, j.employer_id, "
        "       eu.full_name AS employer_name, wu.full_name AS worker_name, "
        "       COALESCE(wp.private_profile, 0) AS worker_private, "
        "       (j.description LIKE '(Demo)%') AS is_demo, "
        "       COALESCE(wu.avatar_color, ''), COALESCE(eu.avatar_color, ''), j.status, "
        "       COALESCE(a.shortlisted_at, 0), COALESCE(a.worker_confirmed_at, 0), "
        "       COALESCE(a.cancel_reason, ''), COALESCE(a.cancelled_by, '') "
        "FROM applications a "
        "JOIN jobs j ON j.id = a.job_id "
        "JOIN users wu ON wu.id = a.worker_id "
        "JOIN users eu ON eu.id = j.employer_id "
        "LEFT JOIN profiles wp ON wp.user_id = a.worker_id ");

    QString sql;
    switch (m_mode) {
    case Mine:
        sql = selectCols
            + QStringLiteral("WHERE a.worker_id = :me "
                             "  AND (COALESCE(:status,'') = '' OR a.status = :status) "
                             "ORDER BY a.updated_at DESC");
        break;
    case ReceivedByMe:
        sql = selectCols
            + QStringLiteral("WHERE j.employer_id = :me "
                             "  AND NOT EXISTS (SELECT 1 FROM blocked_users b "
                             "                  WHERE (b.blocker_id = :me AND b.blocked_id = a.worker_id) "
                             "                     OR (b.blocker_id = a.worker_id AND b.blocked_id = :me)) "
                             "  AND (COALESCE(:status,'') = '' OR a.status = :status) "
                             "ORDER BY a.updated_at DESC");
        break;
    case ForJob:
        sql = selectCols
            + QStringLiteral("WHERE a.job_id = :jobFilter "
                             "  AND NOT EXISTS (SELECT 1 FROM blocked_users b "
                             "                  WHERE (b.blocker_id = :me AND b.blocked_id = a.worker_id) "
                             "                     OR (b.blocker_id = a.worker_id AND b.blocked_id = :me)) "
                             "  AND (COALESCE(:status,'') = '' OR a.status = :status) "
                             "ORDER BY a.updated_at DESC");
        break;
    }

    auto q = Database::prepared(sql);
    if (m_mode == ForJob) {
        q.bindValue(QStringLiteral(":jobFilter"), m_jobFilter);
    }
    q.bindValue(QStringLiteral(":me"), me);
    q.bindValue(QStringLiteral(":status"), m_statusFilter);

    if (!q.exec()) {
        qWarning("ApplicationsListModel::refresh: query failed: %s",
                 qUtf8Printable(q.lastError().text()));
        endResetModel();
        return;
    }

    while (q.next()) {
        Application a;
        a.id           = q.value(0).toInt();
        a.jobId        = q.value(1).toInt();
        a.workerId     = q.value(2).toInt();
        a.coverMessage = q.value(3).toString();
        a.status       = q.value(4).toString();
        a.createdAt    = q.value(5).toLongLong();
        a.updatedAt    = q.value(6).toLongLong();
        a.jobTitle     = q.value(7).toString();
        a.payment      = q.value(8).toDouble();
        a.paymentType  = q.value(9).toString();
        a.employerId   = q.value(10).toInt();
        a.employerName = q.value(11).toString();
        a.workerName   = q.value(12).toString();
        // Employers see only first name + initial of workers with a private profile.
        if (m_mode != Mine && q.value(13).toInt() != 0)
            a.workerName = SafetyService::maskedName(a.workerName);
        a.isDemo       = q.value(14).toInt() != 0;
        a.workerAvatarColor   = q.value(15).toString();
        a.employerAvatarColor = q.value(16).toString();
        a.jobStatus    = q.value(17).toString();
        a.shortlistedAt = q.value(18).toLongLong();
        a.workerConfirmedAt = q.value(19).toLongLong();
        a.cancelReason = q.value(20).toString();
        a.cancelledBy  = q.value(21).toString();
        m_rows.push_back(std::move(a));
    }

    endResetModel();
    emit countChanged();
}

} // namespace mw
