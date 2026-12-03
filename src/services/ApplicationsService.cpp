#include "services/ApplicationsService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "db/Database.h"
#include "services/SafetyService.h"
#include "services/NotificationsService.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>
#include <QtGlobal>

namespace mw {

namespace {

// Loads the fields needed to drive post-action notifications and the
// transaction insert for an application row. Returns false when the row is
// missing or the query itself failed.
struct AppRow {
    int     id          = 0;
    int     jobId       = 0;
    int     workerId    = 0;
    int     employerId  = 0;
    QString jobTitle;
    QString workerName;
    double  payment     = 0.0;
};

bool loadAppRow(int applicationId, AppRow& out, QString& err)
{
    auto q = Database::prepared(QStringLiteral(
        "SELECT a.id, a.job_id, a.worker_id, "
        "       j.employer_id, j.title, j.payment, u.full_name "
        "FROM applications a "
        "JOIN jobs j ON j.id = a.job_id "
        "JOIN users u ON u.id = a.worker_id "
        "WHERE a.id = :id"));
    q.bindValue(QStringLiteral(":id"), applicationId);
    if (!q.exec()) {
        err = q.lastError().text();
        return false;
    }
    if (!q.next()) {
        err = QStringLiteral("Application not found");
        return false;
    }
    out.id         = q.value(0).toInt();
    out.jobId      = q.value(1).toInt();
    out.workerId   = q.value(2).toInt();
    out.employerId = q.value(3).toInt();
    out.jobTitle   = q.value(4).toString();
    out.payment    = q.value(5).toDouble();
    out.workerName = q.value(6).toString();
    return true;
}

void pushTo(int userId, const QString& kind, const QString& title,
            const QString& body, int linkId)
{
    auto* app = AppContext::instance();
    if (!app) return;
    auto* notif = app->notifications();
    if (!notif) return;
    notif->push(userId, kind, title, body, linkId);
}

} // namespace

ApplicationsService::ApplicationsService(Session* session, QObject* parent)
    : QObject(parent), m_session(session)
{
}

void ApplicationsService::apply(int jobId, const QString& coverMessage)
{
    if (!m_session || !m_session->loggedIn()) {
        const QString r = QStringLiteral("You must be logged in to apply.");
        qWarning("ApplicationsService::apply: not logged in");
        emit applicationFailed(r);
        return;
    }
    if (m_session->currentUserRole() != QStringLiteral("worker")) {
        const QString r = QStringLiteral("Only workers can apply to jobs.");
        qWarning("ApplicationsService::apply: wrong role");
        emit applicationFailed(r);
        return;
    }
    if (jobId <= 0) {
        const QString r = QStringLiteral("Invalid job.");
        qWarning("ApplicationsService::apply: invalid job id");
        emit applicationFailed(r);
        return;
    }
    const int workerId = m_session->currentUserId();

    // Lookup job + employer for notification payload; also confirms job exists.
    auto jq = Database::prepared(QStringLiteral(
        "SELECT j.employer_id, j.title, j.min_age, j.status FROM jobs j WHERE j.id = :id"));
    jq.bindValue(QStringLiteral(":id"), jobId);
    if (!jq.exec() || !jq.next()) {
        const QString r = QStringLiteral("Job not found.");
        qWarning("ApplicationsService::apply: job lookup failed: %s",
                 qUtf8Printable(jq.lastError().text()));
        emit applicationFailed(r);
        return;
    }
    const int employerId   = jq.value(0).toInt();
    const QString jobTitle = jq.value(1).toString();
    const int minAge       = jq.value(2).toInt();

    if (jq.value(3).toString() != QLatin1String("open")) {
        emit applicationFailed(QStringLiteral("This job is no longer accepting applications."));
        return;
    }
    if (SafetyService::maxJobAgeFor(workerId, QStringLiteral("worker")) < minAge) {
        emit applicationFailed(QStringLiteral("This job is only open to people aged %1 or over.").arg(minAge));
        return;
    }
    {
        auto rq = Database::prepared(QStringLiteral(
            "SELECT COUNT(DISTINCT reporter_id) FROM reports WHERE target_kind='job' AND target_id=:id"));
        rq.bindValue(QStringLiteral(":id"), jobId);
        if (rq.exec() && rq.next() && rq.value(0).toInt() >= SafetyService::kAutoHideReports) {
            emit applicationFailed(QStringLiteral("This job is under review and isn't accepting applications."));
            return;
        }
    }
    if (SafetyService::blockedEitherWay(workerId, employerId)) {
        emit applicationFailed(QStringLiteral("You can't apply to jobs from this employer."));
        return;
    }

    // Duplicate guard.
    if (hasApplied(jobId)) {
        const QString r = QStringLiteral("You have already applied to this job.");
        qWarning("ApplicationsService::apply: duplicate");
        emit applicationFailed(r);
        return;
    }

    const qint64 ts = Database::now();
    auto ins = Database::prepared(QStringLiteral(
        "INSERT INTO applications(job_id, worker_id, cover_message, status, created_at, updated_at) "
        "VALUES(:job_id, :worker_id, :cover, 'pending', :created_at, :updated_at)"));
    ins.bindValue(QStringLiteral(":job_id"),     jobId);
    ins.bindValue(QStringLiteral(":worker_id"),  workerId);
    ins.bindValue(QStringLiteral(":cover"),      coverMessage);
    ins.bindValue(QStringLiteral(":created_at"), ts);
    ins.bindValue(QStringLiteral(":updated_at"), ts);
    if (!ins.exec()) {
        const QString r = ins.lastError().text();
        qWarning("ApplicationsService::apply: insert failed: %s", qUtf8Printable(r));
        emit applicationFailed(QStringLiteral("Failed to apply: %1").arg(r));
        return;
    }

    const int newId = ins.lastInsertId().toInt();

    pushTo(employerId,
           QStringLiteral("application"),
           QStringLiteral("New application"),
           m_session->currentUserName() + QStringLiteral(" applied to ") + jobTitle,
           jobId);

    emit applicationCreated(newId);
    emit applicationsChanged();
}

void ApplicationsService::withdraw(int applicationId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        qWarning("ApplicationsService::withdraw: %s", qUtf8Printable(err));
        emit applicationFailed(err);
        return;
    }
    if (row.workerId != m_session->currentUserId()) {
        const QString r = QStringLiteral("Only the applicant can withdraw.");
        qWarning("ApplicationsService::withdraw: not owner");
        emit applicationFailed(r);
        return;
    }

    const qint64 ts = Database::now();
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='withdrawn', updated_at=:ts WHERE id=:id"));
    up.bindValue(QStringLiteral(":ts"), ts);
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec()) {
        const QString r = up.lastError().text();
        qWarning("ApplicationsService::withdraw: update failed: %s", qUtf8Printable(r));
        emit applicationFailed(r);
        return;
    }

    pushTo(row.employerId,
           QStringLiteral("application"),
           QStringLiteral("Application withdrawn"),
           row.workerName + QStringLiteral(" withdrew their application to ") + row.jobTitle,
           row.jobId);

    emit applicationsChanged();
}

void ApplicationsService::acceptApplication(int applicationId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        qWarning("ApplicationsService::acceptApplication: %s", qUtf8Printable(err));
        emit applicationFailed(err);
        return;
    }
    if (row.employerId != m_session->currentUserId()) {
        const QString r = QStringLiteral("Only the employer can accept.");
        qWarning("ApplicationsService::acceptApplication: not employer");
        emit applicationFailed(r);
        return;
    }

    const qint64 ts = Database::now();
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='accepted', updated_at=:ts WHERE id=:id"));
    up.bindValue(QStringLiteral(":ts"), ts);
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec()) {
        const QString r = up.lastError().text();
        qWarning("ApplicationsService::acceptApplication: update failed: %s",
                 qUtf8Printable(r));
        emit applicationFailed(r);
        return;
    }

    pushTo(row.workerId,
           QStringLiteral("application"),
           QStringLiteral("Accepted"),
           QStringLiteral("Your application to ") + row.jobTitle
               + QStringLiteral(" was accepted."),
           row.jobId);

    emit applicationsChanged();
}

void ApplicationsService::rejectApplication(int applicationId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        qWarning("ApplicationsService::rejectApplication: %s", qUtf8Printable(err));
        emit applicationFailed(err);
        return;
    }
    if (row.employerId != m_session->currentUserId()) {
        emit applicationFailed(QStringLiteral("Only the employer can reject."));
        return;
    }

    const qint64 ts = Database::now();
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='rejected', updated_at=:ts WHERE id=:id"));
    up.bindValue(QStringLiteral(":ts"), ts);
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec()) {
        const QString r = up.lastError().text();
        qWarning("ApplicationsService::rejectApplication: update failed: %s",
                 qUtf8Printable(r));
        emit applicationFailed(r);
        return;
    }

    pushTo(row.workerId,
           QStringLiteral("application"),
           QStringLiteral("Rejected"),
           QStringLiteral("Your application to ") + row.jobTitle
               + QStringLiteral(" was not accepted."),
           row.jobId);

    emit applicationsChanged();
}

void ApplicationsService::markInProgress(int applicationId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        qWarning("ApplicationsService::markInProgress: %s", qUtf8Printable(err));
        emit applicationFailed(err);
        return;
    }
    if (row.employerId != m_session->currentUserId()) {
        emit applicationFailed(QStringLiteral("Only the employer can start the job."));
        return;
    }

    const qint64 ts = Database::now();
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='in_progress', updated_at=:ts WHERE id=:id"));
    up.bindValue(QStringLiteral(":ts"), ts);
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec()) {
        const QString r = up.lastError().text();
        qWarning("ApplicationsService::markInProgress: update failed: %s",
                 qUtf8Printable(r));
        emit applicationFailed(r);
        return;
    }

    pushTo(row.workerId,
           QStringLiteral("application"),
           QStringLiteral("Job in progress"),
           row.jobTitle + QStringLiteral(" is now in progress."),
           row.jobId);

    emit applicationsChanged();
}

void ApplicationsService::markCompleted(int applicationId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        qWarning("ApplicationsService::markCompleted: %s", qUtf8Printable(err));
        emit applicationFailed(err);
        return;
    }
    if (row.employerId != m_session->currentUserId()) {
        emit applicationFailed(QStringLiteral("Only the employer can complete the job."));
        return;
    }

    const qint64 ts = Database::now();
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='completed', updated_at=:ts WHERE id=:id"));
    up.bindValue(QStringLiteral(":ts"), ts);
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec()) {
        const QString r = up.lastError().text();
        qWarning("ApplicationsService::markCompleted: update failed: %s",
                 qUtf8Printable(r));
        emit applicationFailed(r);
        return;
    }

    auto tx = Database::prepared(QStringLiteral(
        "INSERT INTO transactions(application_id, amount, completed_at) "
        "VALUES(:app_id, :amount, :ts)"));
    tx.bindValue(QStringLiteral(":app_id"), applicationId);
    tx.bindValue(QStringLiteral(":amount"), row.payment);
    tx.bindValue(QStringLiteral(":ts"),     ts);
    if (!tx.exec()) {
        qWarning("ApplicationsService::markCompleted: transaction insert failed: %s",
                 qUtf8Printable(tx.lastError().text()));
        // Non-fatal to the state change; still notify + emit.
    }

    pushTo(row.workerId,
           QStringLiteral("application"),
           QStringLiteral("Job completed"),
           row.jobTitle + QStringLiteral(" has been marked completed."),
           row.jobId);

    emit applicationsChanged();
}

bool ApplicationsService::hasApplied(int jobId) const
{
    if (!m_session || !m_session->loggedIn() || jobId <= 0) return false;
    auto q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM applications WHERE job_id = :job_id AND worker_id = :worker_id"));
    q.bindValue(QStringLiteral(":job_id"),    jobId);
    q.bindValue(QStringLiteral(":worker_id"), m_session->currentUserId());
    if (!q.exec()) {
        qWarning("ApplicationsService::hasApplied: query failed: %s",
                 qUtf8Printable(q.lastError().text()));
        return false;
    }
    return q.next();
}

} // namespace mw
