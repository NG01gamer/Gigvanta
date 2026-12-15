#include "models/JobsListModel.h"

#include "core/Locations.h"
#include "core/Session.h"
#include "services/SafetyService.h"
#include "database/Database.h"
#include "services/JobsService.h"
#include "utils/Formatting.h"
#include "utils/Schedule.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QSqlRecord>
#include <QVariant>
#include <QDateTime>

#include <algorithm>

namespace mw {

JobsListModel::JobsListModel(Mode mode, Session* session, JobsService* svc,
                             QObject* parent)
    : QAbstractListModel(parent)
    , m_mode(mode)
    , m_session(session)
    , m_svc(svc)
{
    if (m_session) {
        m_userId = m_session->currentUserId();
        connect(m_session, &Session::changed, this, [this] {
            // The filters belong to whoever set them: the next account to
            // sign in on this computer saw the last one's search ("piano"),
            // category and sort. A new account starts with none; the same
            // account (a profile edit) keeps them.
            const int id = m_session->currentUserId();
            const bool newAccount = id != m_userId;
            m_userId = id;
            if (newAccount) {
                clearFilterFields();
                m_sortOrder = QStringLiteral("newest");
                if (m_shownLimit != kPageSize) {
                    m_shownLimit = kPageSize;
                    emit shownLimitChanged();
                }
            }
            refresh();
            if (newAccount) emit filterChanged();
        });
    }
    if (m_svc) {
        connect(m_svc, &JobsService::jobsChanged,
                this, &JobsListModel::refresh);
    }
    // Ages are worked out when a row is read; without this a list that
    // stayed the same (Home's Recently published) kept "Just now" for hours.
    m_ages = new QTimer(this);
    m_ages->setObjectName(QStringLiteral("ageTimer"));
    m_ages->setInterval(60 * 1000);
    connect(m_ages, &QTimer::timeout, this, &JobsListModel::refreshAges);
    m_ages->start();
    refresh();
}

void JobsListModel::refreshAges()
{
    if (!m_rows.isEmpty())
        emit dataChanged(index(0), index(m_rows.size() - 1), { CreatedAtDisplayRole });
}

int JobsListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return m_rows.size();
}

QHash<int, QByteArray> JobsListModel::roleNames() const
{
    return {
        { IdRole,                "id" },
        { TitleRole,             "title" },
        { DescriptionRole,       "description" },
        { EmployerIdRole,        "employerId" },
        { EmployerNameRole,      "employerName" },
        { CategoryRole,          "category" },
        { LocationRole,          "location" },
        { PaymentTypeRole,       "paymentType" },
        { PaymentRole,           "payment" },
        { PaymentDisplayRole,    "paymentDisplay" },
        { DurationRole,          "duration" },
        { RemoteRole,            "remote" },
        { SkillsRole,            "skills" },
        { EmployerRatingRole,    "employerRating" },
        { SavedByMeRole,         "savedByMe" },
        { CreatedAtRole,         "createdAt" },
        { CreatedAtDisplayRole,  "createdAtDisplay" },
        { MinAgeRole,            "minAge" },
        { DurationKindRole,      "durationKind" },
        { ExperienceLevelRole,   "experienceLevel" },
        { StatusRole,            "status" },
        { IsDemoRole,            "isDemo" },
        { EmployerAvatarColorRole, "employerAvatarColor" },
        { EmployerVerificationRole, "employerVerification" },
        { EmployerCompanyNameRole, "employerCompanyName" },
        { ScheduleKindRole,      "scheduleKind" },
        { StartDateRole,         "startDate" },
        { EndDateRole,           "endDate" },
        { WeekdaysRole,          "weekdays" },
        { StartTimeRole,         "startTime" },
        { EndTimeRole,           "endTime" },
        { ScheduleTextRole,      "scheduleText" },
        { ReviewStateRole,       "reviewState" },
        { ReviewReasonRole,      "reviewReason" },
        { YouthReviewRole,       "youthReview" },
    };
}

// A job row's schedule (utils/Schedule.h).
static schedule::Schedule scheduleOf(const Job& r)
{
    return schedule::fromRow({ { "schedule_kind", r.scheduleKind }, { "start_date", r.startDate },
                               { "end_date", r.endDate }, { "weekdays", r.weekdays },
                               { "start_time", r.startTime }, { "end_time", r.endTime } });
}

QVariant JobsListModel::roleValue(const Job& r, int role) const
{
    switch (role) {
    case IdRole:                return r.id;
    case TitleRole:             return r.title;
    case DescriptionRole:       return r.description;
    case EmployerIdRole:        return r.employerId;
    case EmployerNameRole:      return r.employerName;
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
    case SavedByMeRole:         return r.savedByMe;
    case CreatedAtRole:         return r.createdAt;
    case CreatedAtDisplayRole:  return fmt::relativeTime(r.createdAt);
    case MinAgeRole:            return r.minAge;
    case DurationKindRole:      return r.durationKind;
    case ExperienceLevelRole:   return r.experienceLevel;
    case StatusRole:            return r.status;
    case EmployerAvatarColorRole: return r.employerAvatarColor;
    case EmployerVerificationRole: return r.employerVerification;
    case EmployerCompanyNameRole: return r.employerCompanyName;
    case IsDemoRole:            return r.description.startsWith(QLatin1String("(Demo)"));
    case ScheduleKindRole:      return r.scheduleKind;
    case StartDateRole:         return r.startDate;
    case EndDateRole:           return r.endDate;
    case WeekdaysRole: {
        QVariantList days;
        for (int d : scheduleOf(r).weekdays) days << d;
        return days;
    }
    case StartTimeRole:         return r.startTime.left(5);
    case EndTimeRole:           return r.endTime.left(5);
    case ScheduleTextRole:      return schedule::text(scheduleOf(r));
    case ReviewStateRole:       return r.reviewState.isEmpty() ? QStringLiteral("approved") : r.reviewState;
    case ReviewReasonRole:      return r.reviewReason;
    case YouthReviewRole:       return schedule::youthReviewed(scheduleOf(r), r.minAge, r.duration);
    default:                    return {};
    }
}

QVariant JobsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    return roleValue(m_rows.at(index.row()), role);
}

QVariantMap JobsListModel::get(int row) const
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

void JobsListModel::applyFilters()
{
    if (m_shownLimit != kPageSize) {
        m_shownLimit = kPageSize;
        emit shownLimitChanged();
    }
    refresh();
    emit filterChanged();
}

void JobsListModel::showMore()
{
    if (m_shownLimit >= m_rows.size()) return;
    m_shownLimit += kPageSize;
    emit shownLimitChanged();
}

QVariantMap JobsListModel::countByCategory() const
{
    QHash<QString, int> counts;
    for (const Job& r : m_rows)
        if (!r.category.isEmpty()) ++counts[r.category];
    QVariantMap out;
    for (auto it = counts.constBegin(); it != counts.constEnd(); ++it)
        out.insert(it.key(), it.value());
    return out;
}

void JobsListModel::clearFilterFields()
{
    m_searchTerm.clear();
    m_category.clear();
    m_location.clear();
    m_minPayment = 0.0;
    m_remoteOnly = false;
    m_durationKind.clear();
    m_experienceLevel.clear();
    m_paymentType.clear();
    m_when.clear();
}

void JobsListModel::resetFilters()
{
    clearFilterFields();
    applyFilters();
}

void JobsListModel::setSearchTerm(const QString& v)
{
    if (m_searchTerm == v) return;
    m_searchTerm = v;
    applyFilters();
}

void JobsListModel::setCategory(const QString& v)
{
    if (m_category == v) return;
    m_category = v;
    applyFilters();
}

void JobsListModel::setLocation(const QString& v)
{
    if (m_location == v) return;
    m_location = v;
    applyFilters();
}

void JobsListModel::setMinPayment(double v)
{
    if (qFuzzyCompare(m_minPayment + 1.0, v + 1.0)) return;
    m_minPayment = v;
    applyFilters();
}

void JobsListModel::setRemoteOnly(bool v)
{
    if (m_remoteOnly == v) return;
    m_remoteOnly = v;
    applyFilters();
}

void JobsListModel::setDurationKind(const QString& v)
{
    if (m_durationKind == v) return;
    m_durationKind = v;
    applyFilters();
}

void JobsListModel::setExperienceLevel(const QString& v)
{
    if (m_experienceLevel == v) return;
    m_experienceLevel = v;
    applyFilters();
}

void JobsListModel::setPaymentType(const QString& v)
{
    if (m_paymentType == v) return;
    m_paymentType = v;
    applyFilters();
}

void JobsListModel::setWhen(const QStringList& v)
{
    // Known values only, each once, in a fixed order.
    QStringList when;
    for (const char* w : { "weekend", "afterschool", "summer" })
        if (v.contains(QLatin1String(w))) when << QString::fromLatin1(w);
    if (m_when == when) return;
    m_when = when;
    applyFilters();
}

void JobsListModel::setSortOrder(const QString& v)
{
    if (m_sortOrder == v) return;
    m_sortOrder = v;
    applyFilters();
}

// ORDER BY for the Find work list, picked from a fixed whitelist so the
// property value never reaches the SQL text.
//
// Pay ordering: an hourly rate and a fixed total aren't comparable (a
// 250 Kč one-off isn't "more" than 200 Kč/h), so pay sorts never interleave
// them. Hourly rates come first, then fixed prices (the order of the pay-type
// filter), each group sorted by amount in the chosen direction. With a
// pay-type filter set there is only one group, so it is a plain amount sort.
// Jobs without an amount go last; equal amounts show the newest job first.
static QString sortClause(const QString& order)
{
    const bool high = order == QLatin1String("payHigh");
    const bool low  = order == QLatin1String("payLow");
    if (!high && !low)
        return QStringLiteral("ORDER BY j.created_at DESC");
    return QStringLiteral(
               "ORDER BY (CASE WHEN j.payment IS NULL OR j.payment <= 0 THEN 1 ELSE 0 END), "
               "(CASE j.payment_type WHEN 'hourly' THEN 0 ELSE 1 END), ")
         + (high ? QStringLiteral("j.payment DESC, ") : QStringLiteral("j.payment ASC, "))
         + QStringLiteral("j.created_at DESC, j.id DESC");
}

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

void JobsListModel::refresh()
{
    QVector<Job> rows;

    const int me = m_session ? m_session->currentUserId() : 0;

    const QString role = m_session ? m_session->currentUserRole() : QString();

    QString searchTerm;   // AllOpen / Filtered only
    const QDate today = schedule::pragueToday();
    const bool filtered = m_mode == AllOpen || m_mode == Filtered;
    QSqlQuery q;

    if (m_mode == MyPosted) {
        q = Database::prepared(QStringLiteral(
            "SELECT j.id, j.employer_id, j.title, j.description, j.category, j.location, "
            "       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.status, "
            "       j.created_at, j.min_age, j.duration_kind, j.experience_level, "
            "       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time, "
            "       j.review_state, j.review_reason, "
            "       u.full_name AS employer_name, u.avatar_color AS employer_avatar_color, "
            "       u.verification AS employer_verification, u.verified_company_name AS employer_company_name, "
            "       ") + SafetyService::visibleRatingExpr(QStringLiteral("j.employer_id")) + QStringLiteral(" AS rating, "
            "       0 AS saved "
            "FROM jobs j JOIN users u ON u.id=j.employer_id "
            "WHERE j.employer_id=:me "
            "ORDER BY j.created_at DESC"));
        q.bindValue(QStringLiteral(":me"), me);
    } else if (m_mode == Recommended) {
        q = Database::prepared(QStringLiteral(
            "SELECT j.id, j.employer_id, j.title, j.description, j.category, j.location, "
            "       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.status, "
            "       j.created_at, j.min_age, j.duration_kind, j.experience_level, "
            "       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time, "
            "       j.review_state, j.review_reason, "
            "       u.full_name AS employer_name, u.avatar_color AS employer_avatar_color, "
            "       u.verification AS employer_verification, u.verified_company_name AS employer_company_name, "
            "       ") + SafetyService::visibleRatingExpr(QStringLiteral("j.employer_id")) + QStringLiteral(" AS rating, "
            "       (CASE WHEN EXISTS(SELECT 1 FROM saved_jobs sj "
            "                         WHERE sj.user_id=:me AND sj.job_id=j.id) THEN 1 ELSE 0 END) AS saved "
            "FROM jobs j JOIN users u ON u.id=j.employer_id "
            "WHERE j.status='open' "
            "  AND NOT EXISTS(SELECT 1 FROM applications a "
            "                 WHERE a.job_id=j.id AND a.worker_id=:me) "
            ) + SafetyService::jobVisibilityClause() + QStringLiteral(
            "ORDER BY j.created_at DESC "
            "LIMIT 24"));
        q.bindValue(QStringLiteral(":me"), me);
        SafetyService::bindJobVisibility(q, me, role);
    } else {
        // AllOpen / Filtered — both use the same query, driven by the stored
        // filter fields (which are empty/zero/false by default so AllOpen
        // returns every open job).
        // The search term is matched below, in C++: SQLite's LIKE treats %
        // and _ as wildcards ("_" matched every job) and folds case for
        // ASCII only ("CAFÉ" didn't find "Café"). Accents are ignored too
        // ("cafe" finds "Café", "letna" finds "Letná"), and the employer's
        // name counts ("cafe novak").
        searchTerm = fmt::foldForSearch(m_searchTerm.trimmed());
        q = Database::prepared(QStringLiteral(
            "SELECT j.id, j.employer_id, j.title, j.description, j.category, j.location, "
            "       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.status, "
            "       j.created_at, j.min_age, j.duration_kind, j.experience_level, "
            "       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time, "
            "       j.review_state, j.review_reason, "
            "       u.full_name AS employer_name, u.avatar_color AS employer_avatar_color, "
            "       u.verification AS employer_verification, u.verified_company_name AS employer_company_name, "
            "       ") + SafetyService::visibleRatingExpr(QStringLiteral("j.employer_id")) + QStringLiteral(" AS rating, "
            "       (CASE WHEN EXISTS(SELECT 1 FROM saved_jobs sj "
            "                         WHERE sj.user_id=:me AND sj.job_id=j.id) THEN 1 ELSE 0 END) AS saved "
            "FROM jobs j JOIN users u ON u.id=j.employer_id "
            "WHERE j.status='open' "
            "  AND (COALESCE(:cat,'')='' OR j.category=:cat) "
            "  AND (COALESCE(:ptype,'')='' OR (j.payment_type=:ptype AND j.payment >= :minpay)) "
            "  AND (COALESCE(:dkind,'')='' OR j.duration_kind=:dkind) "
            "  AND (COALESCE(:exp,'')='' OR j.experience_level=:exp) "
            "  AND (:rem=0 OR j.remote=1 OR j.location=:online) "
            ) + SafetyService::jobVisibilityClause() + sortClause(m_sortOrder));
        q.bindValue(QStringLiteral(":me"),     me);
        q.bindValue(QStringLiteral(":cat"),    m_category);
        q.bindValue(QStringLiteral(":online"), locations::kOnline);
        q.bindValue(QStringLiteral(":minpay"), m_minPayment);
        q.bindValue(QStringLiteral(":ptype"),  m_paymentType);
        q.bindValue(QStringLiteral(":dkind"),  m_durationKind);
        q.bindValue(QStringLiteral(":exp"),    m_experienceLevel);
        q.bindValue(QStringLiteral(":rem"),    m_remoteOnly ? 1 : 0);
        SafetyService::bindJobVisibility(q, me, role);
    }

    if (!q.exec()) {
        qWarning("JobsListModel::refresh: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        beginResetModel();
        m_rows.clear();
        endResetModel();
        emit countChanged();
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
        r.savedByMe      = q.value(QStringLiteral("saved")).toInt() != 0;
        r.minAge         = q.value(QStringLiteral("min_age")).toInt();
        r.durationKind   = q.value(QStringLiteral("duration_kind")).toString();
        r.experienceLevel = q.value(QStringLiteral("experience_level")).toString();
        r.scheduleKind   = q.value(QStringLiteral("schedule_kind")).toString();
        r.startDate      = q.value(QStringLiteral("start_date")).toString();
        r.endDate        = q.value(QStringLiteral("end_date")).toString();
        r.weekdays       = q.value(QStringLiteral("weekdays")).toString();
        r.startTime      = q.value(QStringLiteral("start_time")).toString();
        r.endTime        = q.value(QStringLiteral("end_time")).toString();
        r.reviewState    = q.value(QStringLiteral("review_state")).toString();
        r.reviewReason   = q.value(QStringLiteral("review_reason")).toString();
        if (m_mode != MyPosted) {
            // A job whose last day has passed takes no more applications
            // (the server closes it at night): it leaves the lists now.
            const schedule::Schedule sched = scheduleOf(r);
            if (schedule::hasEnded(sched, today)) continue;
            if (filtered && !std::all_of(m_when.cbegin(), m_when.cend(), [&](const QString& w) {
                    return schedule::matchesWhen(sched, w, today);
                }))
                continue;
        }
        // The location too, as it may be a whole area (locations::matches).
        if (filtered && !locations::matches(m_location, r.location)) continue;
        if (!searchTerm.isEmpty()
            && !fmt::foldForSearch(r.title).contains(searchTerm)
            && !fmt::foldForSearch(r.description).contains(searchTerm)
            && !fmt::foldForSearch(q.value(QStringLiteral("skills")).toString()).contains(searchTerm)
            && !fmt::foldForSearch(r.employerName).contains(searchTerm)
            // The category too: "Programming" finds a job filed under it.
            && !fmt::foldForSearch(r.category).contains(searchTerm))
            continue;
        rows.push_back(r);
        if (m_mode == Recommended && rows.size() >= 6) break;
    }

    // Nothing changed (a sync or another account's action that didn't touch
    // these jobs): keep the rows, so the cards on screen aren't all built
    // again. That rebuild froze a long list on every sync.
    if (rows == m_rows) {
        refreshAges();   // the rows stay, but their ages move on
        return;
    }

    beginResetModel();
    m_rows = std::move(rows);
    endResetModel();
    emit countChanged();
}

} // namespace mw
