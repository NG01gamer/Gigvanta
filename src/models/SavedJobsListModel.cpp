#include "models/SavedJobsListModel.h"

#include "core/Session.h"
#include "database/Database.h"
#include "models/AgeRefresh.h"
#include "services/SafetyService.h"
#include "services/SavedJobsService.h"
#include "utils/Formatting.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

static QStringList splitSkills(const QString& s)
{
    QStringList out;
    const auto parts = s.split(QLatin1Char(','), Qt::SkipEmptyParts);
    for (const QString& p : parts) {
        const QString t = p.trimmed();
        if (!t.isEmpty()) out << t;
    }
    return out;
}

SavedJobsListModel::SavedJobsListModel(Session* session, SavedJobsService* svc,
                                       QObject* parent)
    : QAbstractListModel(parent)
    , m_session(session)
    , m_svc(svc)
{
    if (m_session) {
        connect(m_session, &Session::changed,
                this, &SavedJobsListModel::refresh);
    }
    if (m_svc) {
        connect(m_svc, &SavedJobsService::changed,
                this, &SavedJobsListModel::refresh);
    }
    refreshAgesEveryMinute(this, { CreatedAtDisplayRole });
    refresh();
}

int SavedJobsListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QHash<int, QByteArray> SavedJobsListModel::roleNames() const
{
    return {
        { IdRole,               "id" },
        { TitleRole,            "title" },
        { DescriptionRole,      "description" },
        { EmployerIdRole,       "employerId" },
        { EmployerNameRole,     "employerName" },
        { EmployerAvatarColorRole, "employerAvatarColor" },
        { CategoryRole,         "category" },
        { LocationRole,         "location" },
        { PaymentTypeRole,      "paymentType" },
        { PaymentRole,          "payment" },
        { PaymentDisplayRole,   "paymentDisplay" },
        { DurationRole,         "duration" },
        { RemoteRole,           "remote" },
        { SkillsRole,           "skills" },
        { EmployerRatingRole,   "employerRating" },
        { SavedByMeRole,        "savedByMe" },
        { CreatedAtRole,        "createdAt" },
        { CreatedAtDisplayRole, "createdAtDisplay" },
        { MinAgeRole,           "minAge" },
        { DurationKindRole,     "durationKind" },
        { ExperienceLevelRole,  "experienceLevel" },
        { StatusRole,           "status" },
        { EmployerVerificationRole, "employerVerification" },
        { EmployerCompanyNameRole, "employerCompanyName" },
    };
}

QVariant SavedJobsListModel::roleValue(const Job& r, int role) const
{
    switch (role) {
    case IdRole:                return r.id;
    case TitleRole:             return r.title;
    case DescriptionRole:       return r.description;
    case EmployerIdRole:        return r.employerId;
    case EmployerNameRole:      return r.employerName;
    case EmployerAvatarColorRole: return r.employerAvatarColor;
    case EmployerVerificationRole: return r.employerVerification;
    case EmployerCompanyNameRole: return r.employerCompanyName;
    case CategoryRole:          return r.category;
    case LocationRole:          return r.location;
    case PaymentTypeRole:       return r.paymentType;
    case PaymentRole:           return r.payment;
    case PaymentDisplayRole:    return fmt::money(r.payment,
                                        r.paymentType == QLatin1String("hourly")
                                            ? QStringLiteral("/h")
                                            : QString());
    case DurationRole:          return r.duration;
    case RemoteRole:            return r.remote;
    case SkillsRole:            return r.skills;
    case EmployerRatingRole:    return r.employerRating;
    case SavedByMeRole:         return true;
    case CreatedAtRole:         return r.createdAt;
    case CreatedAtDisplayRole:  return fmt::relativeTime(r.createdAt);
    case MinAgeRole:            return r.minAge;
    case DurationKindRole:      return r.durationKind;
    case ExperienceLevelRole:   return r.experienceLevel;
    case StatusRole:            return r.status;
    default:                    return {};
    }
}

QVariant SavedJobsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    return roleValue(m_rows.at(index.row()), role);
}

QVariantMap SavedJobsListModel::get(int row) const
{
    QVariantMap out;
    if (row < 0 || row >= m_rows.size()) return out;
    const Job& r = m_rows.at(row);
    const auto names = roleNames();
    for (auto it = names.constBegin(); it != names.constEnd(); ++it) {
        out.insert(QString::fromLatin1(it.value()), roleValue(r, it.key()));
    }
    return out;
}

void SavedJobsListModel::refresh()
{
    beginResetModel();
    m_rows.clear();

    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) {
        endResetModel();
        return;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT j.id, j.employer_id, j.title, j.description, j.category, j.location, "
        "       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.status, "
        "       j.created_at, j.min_age, j.duration_kind, j.experience_level, "
        "       u.full_name AS employer_name, u.avatar_color AS employer_avatar_color, "
            "       u.verification AS employer_verification, u.verified_company_name AS employer_company_name, "
        "       ") + SafetyService::visibleRatingExpr(QStringLiteral("j.employer_id")) + QStringLiteral(" AS rating "
        "FROM saved_jobs sj "
        "JOIN jobs  j ON j.id=sj.job_id "
        "JOIN users u ON u.id=j.employer_id "
        "WHERE sj.user_id=:me "
        ) + SafetyService::jobVisibilityClause() + QStringLiteral(
        "ORDER BY sj.saved_at DESC"));
    SafetyService::bindJobVisibility(q, me, m_session->currentUserRole());

    if (!q.exec()) {
        qWarning("SavedJobsListModel::refresh: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        endResetModel();
        return;
    }

    while (q.next()) {
        Job r;
        r.id             = q.value(QStringLiteral("id")).toInt();
        r.employerId     = q.value(QStringLiteral("employer_id")).toInt();
        r.title          = q.value(QStringLiteral("title")).toString();
        r.description    = q.value(QStringLiteral("description")).toString();
        r.category       = q.value(QStringLiteral("category")).toString();
        r.location       = q.value(QStringLiteral("location")).toString();
        r.paymentType    = q.value(QStringLiteral("payment_type")).toString();
        r.payment        = q.value(QStringLiteral("payment")).toDouble();
        r.duration       = q.value(QStringLiteral("duration")).toString();
        r.remote         = q.value(QStringLiteral("remote")).toInt() != 0;
        r.skills         = splitSkills(q.value(QStringLiteral("skills")).toString());
        r.status         = q.value(QStringLiteral("status")).toString();
        r.createdAt      = q.value(QStringLiteral("created_at")).toLongLong();
        r.employerName   = q.value(QStringLiteral("employer_name")).toString();
        r.employerAvatarColor = q.value(QStringLiteral("employer_avatar_color")).toString();
        r.employerVerification = fmt::verificationKind(q.value(QStringLiteral("employer_verification")));
        r.employerCompanyName = r.employerVerification == QLatin1String("company")
                                    ? q.value(QStringLiteral("employer_company_name")).toString() : QString();
        r.employerRating = q.value(QStringLiteral("rating")).toDouble();
        r.savedByMe      = true;
        r.minAge         = q.value(QStringLiteral("min_age")).toInt();
        r.durationKind   = q.value(QStringLiteral("duration_kind")).toString();
        r.experienceLevel = q.value(QStringLiteral("experience_level")).toString();
        m_rows.push_back(r);
    }

    endResetModel();
    emit countChanged();
}

} // namespace mw
