#include "services/JobsService.h"

#include "core/Session.h"
#include "db/Database.h"
#include "utils/Formatting.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>
#include <QStringList>
#include <QDateTime>

namespace mw {

JobsService::JobsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

static QString skillsToString(const QVariant& v)
{
    if (v.canConvert<QStringList>()) {
        return v.toStringList().join(QStringLiteral(", "));
    }
    return v.toString();
}

int JobsService::createJob(const QVariantMap& fields)
{
    if (!m_session || !m_session->loggedIn()) {
        qWarning("JobsService::createJob: not logged in");
        emit jobFailed(tr("You must be logged in to post a job."));
        return -1;
    }
    if (m_session->currentUserRole() != QLatin1String("employer")) {
        qWarning("JobsService::createJob: wrong role");
        emit jobFailed(tr("Only employers can post jobs."));
        return -1;
    }

    const QString title       = fields.value(QStringLiteral("title")).toString().trimmed();
    const QString description = fields.value(QStringLiteral("description")).toString().trimmed();
    const QString category    = fields.value(QStringLiteral("category")).toString().trimmed();
    const QString location    = fields.value(QStringLiteral("location")).toString().trimmed();
    const QString paymentType = fields.value(QStringLiteral("paymentType")).toString().trimmed();
    const double  payment     = fields.value(QStringLiteral("payment")).toDouble();
    const QString duration    = fields.value(QStringLiteral("duration")).toString().trimmed();
    const bool    remote      = fields.value(QStringLiteral("remote")).toBool();
    const QString skills      = skillsToString(fields.value(QStringLiteral("skills")));
    const int     minAge      = fields.value(QStringLiteral("minAge"), 15).toInt();
    const QString status      = fields.value(QStringLiteral("status"), QStringLiteral("open")).toString();

    if (title.isEmpty() || description.isEmpty() || category.isEmpty()
        || location.isEmpty() || duration.isEmpty()) {
        emit jobFailed(tr("Please fill in every required field."));
        return -1;
    }
    if (paymentType != QLatin1String("hourly") && paymentType != QLatin1String("fixed")) {
        emit jobFailed(tr("Payment type must be 'hourly' or 'fixed'."));
        return -1;
    }
    if (payment <= 0.0) {
        emit jobFailed(tr("Payment must be greater than zero."));
        return -1;
    }
    if (minAge < 15 || minAge > 21) {
        emit jobFailed(tr("Minimum age must be between 15 and 21."));
        return -1;
    }
    if (status != QLatin1String("open") && status != QLatin1String("draft")) {
        emit jobFailed(tr("A new job can only be published or saved as a draft."));
        return -1;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO jobs(employer_id, title, description, category, location, "
        "payment_type, payment, duration, remote, skills, status, min_age, created_at) "
        "VALUES(:emp, :title, :desc, :cat, :loc, :ptype, :pay, :dur, :rem, :sk, :status, :minAge, :ts)"));
    q.bindValue(QStringLiteral(":emp"),   m_session->currentUserId());
    q.bindValue(QStringLiteral(":title"), title);
    q.bindValue(QStringLiteral(":desc"),  description);
    q.bindValue(QStringLiteral(":cat"),   category);
    q.bindValue(QStringLiteral(":loc"),   location);
    q.bindValue(QStringLiteral(":ptype"), paymentType);
    q.bindValue(QStringLiteral(":pay"),   payment);
    q.bindValue(QStringLiteral(":dur"),   duration);
    q.bindValue(QStringLiteral(":rem"),   remote ? 1 : 0);
    q.bindValue(QStringLiteral(":sk"),    skills);
    q.bindValue(QStringLiteral(":status"), status);
    q.bindValue(QStringLiteral(":minAge"), minAge);
    q.bindValue(QStringLiteral(":ts"),    Database::now());

    if (!q.exec()) {
        qWarning("JobsService::createJob: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        emit jobFailed(tr("Could not create job."));
        return -1;
    }

    const int newId = q.lastInsertId().toInt();
    emit jobCreated(newId);
    emit jobsChanged();
    return newId;
}

void JobsService::updateJob(int jobId, const QVariantMap& fields)
{
    if (!m_session || !m_session->loggedIn()) {
        emit jobFailed(tr("You must be logged in."));
        return;
    }

    // Check ownership.
    QSqlQuery owner = Database::prepared(QStringLiteral(
        "SELECT employer_id FROM jobs WHERE id=:id"));
    owner.bindValue(QStringLiteral(":id"), jobId);
    if (!owner.exec() || !owner.next()) {
        emit jobFailed(tr("Job not found."));
        return;
    }
    if (owner.value(0).toInt() != m_session->currentUserId()) {
        emit jobFailed(tr("You can only edit your own jobs."));
        return;
    }

    // Build an UPDATE out of the known keys present in fields.
    QStringList sets;
    QVariantMap bindings;
    auto addIf = [&](const char* key, const char* col, const QVariant& value) {
        if (!fields.contains(QString::fromLatin1(key))) return;
        sets << QStringLiteral("%1=:%1").arg(QString::fromLatin1(col));
        bindings.insert(QStringLiteral(":%1").arg(QString::fromLatin1(col)), value);
    };

    addIf("title",       "title",        fields.value(QStringLiteral("title")));
    addIf("description", "description",  fields.value(QStringLiteral("description")));
    addIf("category",    "category",     fields.value(QStringLiteral("category")));
    addIf("location",    "location",     fields.value(QStringLiteral("location")));
    addIf("paymentType", "payment_type", fields.value(QStringLiteral("paymentType")));
    addIf("payment",     "payment",      fields.value(QStringLiteral("payment")));
    addIf("duration",    "duration",     fields.value(QStringLiteral("duration")));
    if (fields.contains(QStringLiteral("remote"))) {
        sets << QStringLiteral("remote=:remote");
        bindings.insert(QStringLiteral(":remote"),
                        fields.value(QStringLiteral("remote")).toBool() ? 1 : 0);
    }
    if (fields.contains(QStringLiteral("skills"))) {
        sets << QStringLiteral("skills=:skills");
        bindings.insert(QStringLiteral(":skills"),
                        skillsToString(fields.value(QStringLiteral("skills"))));
    }
    if (fields.contains(QStringLiteral("status"))) {
        sets << QStringLiteral("status=:status");
        bindings.insert(QStringLiteral(":status"),
                        fields.value(QStringLiteral("status")).toString());
    }

    if (sets.isEmpty()) {
        // Nothing to change.
        return;
    }

    const QString sql = QStringLiteral("UPDATE jobs SET %1 WHERE id=:id")
                            .arg(sets.join(QStringLiteral(", ")));
    QSqlQuery q = Database::prepared(sql);
    for (auto it = bindings.constBegin(); it != bindings.constEnd(); ++it) {
        q.bindValue(it.key(), it.value());
    }
    q.bindValue(QStringLiteral(":id"), jobId);

    if (!q.exec()) {
        qWarning("JobsService::updateJob: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        emit jobFailed(tr("Could not update job."));
        return;
    }
    emit jobsChanged();
}

void JobsService::deleteJob(int jobId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit jobFailed(tr("You must be logged in."));
        return;
    }

    QSqlQuery owner = Database::prepared(QStringLiteral(
        "SELECT employer_id FROM jobs WHERE id=:id"));
    owner.bindValue(QStringLiteral(":id"), jobId);
    if (!owner.exec() || !owner.next()) {
        emit jobFailed(tr("Job not found."));
        return;
    }
    if (owner.value(0).toInt() != m_session->currentUserId()) {
        emit jobFailed(tr("You can only delete your own jobs."));
        return;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "DELETE FROM jobs WHERE id=:id"));
    q.bindValue(QStringLiteral(":id"), jobId);
    if (!q.exec()) {
        qWarning("JobsService::deleteJob: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        emit jobFailed(tr("Could not delete job."));
        return;
    }
    emit jobsChanged();
}

QVariantMap JobsService::jobById(int id) const
{
    QVariantMap out;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT j.id, j.employer_id, j.title, j.description, j.category, j.location, "
        "       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.status, "
        "       j.created_at, j.min_age, u.full_name AS employer_name, "
        "       COALESCE((SELECT AVG(rating) FROM reviews WHERE target_id=j.employer_id),0) AS rating "
        "FROM jobs j JOIN users u ON u.id=j.employer_id "
        "WHERE j.id=:id"));
    q.bindValue(QStringLiteral(":id"), id);
    if (!q.exec() || !q.next()) {
        return out;
    }

    const QString paymentType = q.value(QStringLiteral("payment_type")).toString();
    const double  payment     = q.value(QStringLiteral("payment")).toDouble();
    const qint64  createdAt   = q.value(QStringLiteral("created_at")).toLongLong();

    const QString skillsStr = q.value(QStringLiteral("skills")).toString();
    QStringList skillsList;
    const auto parts = skillsStr.split(QLatin1Char(','), Qt::SkipEmptyParts);
    for (const QString& s : parts) {
        const QString t = s.trimmed();
        if (!t.isEmpty()) skillsList << t;
    }

    out.insert(QStringLiteral("id"),                q.value(QStringLiteral("id")).toInt());
    out.insert(QStringLiteral("minAge"),            q.value(QStringLiteral("min_age")).toInt());
    out.insert(QStringLiteral("title"),             q.value(QStringLiteral("title")).toString());
    out.insert(QStringLiteral("description"),       q.value(QStringLiteral("description")).toString());
    out.insert(QStringLiteral("employerId"),        q.value(QStringLiteral("employer_id")).toInt());
    out.insert(QStringLiteral("employerName"),      q.value(QStringLiteral("employer_name")).toString());
    out.insert(QStringLiteral("category"),          q.value(QStringLiteral("category")).toString());
    out.insert(QStringLiteral("location"),          q.value(QStringLiteral("location")).toString());
    out.insert(QStringLiteral("paymentType"),       paymentType);
    out.insert(QStringLiteral("payment"),           payment);
    out.insert(QStringLiteral("paymentDisplay"),    fmt::money(payment,
                                                       paymentType == QLatin1String("hourly")
                                                           ? QStringLiteral("/h")
                                                           : QString()));
    out.insert(QStringLiteral("duration"),          q.value(QStringLiteral("duration")).toString());
    out.insert(QStringLiteral("remote"),            q.value(QStringLiteral("remote")).toInt() != 0);
    out.insert(QStringLiteral("skills"),            skillsList);
    out.insert(QStringLiteral("employerRating"),    q.value(QStringLiteral("rating")).toDouble());
    out.insert(QStringLiteral("createdAt"),         createdAt);
    out.insert(QStringLiteral("createdAtDisplay"),  fmt::relativeTime(createdAt));
    out.insert(QStringLiteral("status"),            q.value(QStringLiteral("status")).toString());
    return out;
}

double JobsService::employerRating(int employerId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT COALESCE(AVG(rating),0) FROM reviews WHERE target_id=:id"));
    q.bindValue(QStringLiteral(":id"), employerId);
    if (!q.exec() || !q.next()) {
        return 0.0;
    }
    return q.value(0).toDouble();
}

} // namespace mw
