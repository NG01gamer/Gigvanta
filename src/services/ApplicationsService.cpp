#include "services/ApplicationsService.h"

#include <cmath>

#include "core/AppContext.h"
#include "core/Session.h"
#include "database/Database.h"
#include "services/SafetyService.h"
#include "services/NotificationsService.h"
#include "online/OnlineService.h"
#include "utils/Formatting.h"
#include "utils/Schedule.h"

#include <QDate>
#include <QDateTime>
#include <QLocale>
#include <QRegularExpression>
#include <QHash>
#include <QSqlDatabase>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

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
    QString paymentType;
    QString status;
    int     minAge      = 15;
    QDate   startDate;              // the job's first day; invalid when it has none
    bool    workerConfirmed = false;   // the worker said the job happened
};

bool loadAppRow(int applicationId, AppRow& out, QString& err)
{
    auto q = Database::prepared(QStringLiteral(
        "SELECT a.id, a.job_id, a.worker_id, "
        "       j.employer_id, j.title, j.payment, u.full_name, a.status, j.payment_type, j.min_age, "
        "       j.start_date, a.worker_confirmed_at IS NOT NULL "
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
    out.status     = q.value(7).toString();
    out.paymentType = q.value(8).toString();
    out.minAge      = q.value(9).toInt();
    out.startDate   = QDate::fromString(q.value(10).toString(), Qt::ISODate);
    out.workerConfirmed = q.value(11).toInt() != 0;
    return true;
}

// Why work can't start yet: the job's first day is later.
QString startsLaterText(const QDate& first)
{
    return QStringLiteral("This job's first day is %1. The work can be started or marked completed from then.")
        .arg(QLocale(QLocale::English).toString(first, QStringLiteral("d MMMM yyyy")));
}

void pushTo(int userId, const QString& kind, const QString& title,
            const QString& body, int linkId, int actorId = 0)
{
    auto* app = AppContext::instance();
    if (!app) return;
    auto* notif = app->notifications();
    if (!notif) return;
    notif->push(userId, kind, title, body, linkId, actorId);
}

} // namespace

ApplicationsService::ApplicationsService(Session* session, QObject* parent)
    : QObject(parent), m_session(session)
{
}

bool ApplicationsService::apply(int jobId, const QString& coverMessage)
{
    if (!m_session || !m_session->loggedIn()) {
        const QString r = QStringLiteral("You must be logged in to apply.");
        qWarning("ApplicationsService::apply: not logged in");
        emit applicationFailed(r);
        return false;
    }
    if (m_session->currentUserRole() != QStringLiteral("worker")) {
        const QString r = QStringLiteral("Only workers can apply to jobs.");
        qWarning("ApplicationsService::apply: wrong role");
        emit applicationFailed(r);
        return false;
    }
    if (jobId <= 0) {
        const QString r = QStringLiteral("Invalid job.");
        qWarning("ApplicationsService::apply: invalid job id");
        emit applicationFailed(r);
        return false;
    }
    const int workerId = m_session->currentUserId();
    if (coverMessage.trimmed().size() > kMaxCoverMessageLength) {
        emit applicationFailed(QStringLiteral("Keep your message under %1 characters.").arg(kMaxCoverMessageLength));
        return false;
    }

    // Lookup job + employer for notification payload; also confirms job exists.
    auto jq = Database::prepared(QStringLiteral(
        "SELECT j.employer_id, j.title, j.min_age, j.status, j.category, j.schedule_kind, j.start_date, "
        "j.end_date, j.weekdays, j.start_time, j.end_time FROM jobs j WHERE j.id = :id"));
    jq.bindValue(QStringLiteral(":id"), jobId);
    if (!jq.exec()) {
        qWarning("ApplicationsService::apply: job lookup failed: %s", qUtf8Printable(jq.lastError().text()));
        emit applicationFailed(QStringLiteral("Couldn't send your application. Please try again."));
        return false;
    }
    if (!jq.next()) {
        // Deleted, or (online) closed and no longer visible to this account.
        emit applicationFailed(QStringLiteral("This job is no longer available."));
        return false;
    }
    const int employerId   = jq.value(0).toInt();
    const QString jobTitle = jq.value(1).toString();
    const int minAge       = jq.value(2).toInt();

    // A job whose last day has passed is open only until the night closes
    // it; it takes no more applications, as on the website.
    QVariantMap when;
    for (const char* column : { "schedule_kind", "start_date", "end_date", "weekdays", "start_time", "end_time" })
        when.insert(QLatin1String(column), jq.value(QLatin1String(column)));
    if (jq.value(3).toString() != QLatin1String("open")
        || schedule::hasEnded(schedule::fromRow(when), schedule::pragueToday())) {
        emit applicationFailed(QStringLiteral("This job is no longer accepting applications."));
        return false;
    }
    if (SafetyService::categoryProhibited(jq.value(4).toString())) {
        emit applicationFailed(QStringLiteral("You've hidden this kind of job in Settings."));
        return false;
    }
    if (SafetyService::maxJobAgeFor(workerId, QStringLiteral("worker")) < minAge) {
        emit applicationFailed(QStringLiteral("This job is only open to people aged %1 or over.").arg(minAge));
        return false;
    }
    if (SafetyService::jobHiddenByReports(jobId)) {
        emit applicationFailed(QStringLiteral("This job was hidden after reports and isn't taking applications."));
        return false;
    }
    if (SafetyService::blockedEitherWay(workerId, employerId)) {
        emit applicationFailed(QStringLiteral("You can't apply to jobs from this employer."));
        return false;
    }

    // Duplicate guard (a withdrawn application doesn't count: see below).
    if (hasApplied(jobId)) {
        const QString r = QStringLiteral("You have already applied to this job.");
        qWarning("ApplicationsService::apply: duplicate");
        emit applicationFailed(r);
        return false;
    }

    const qint64 ts = Database::now();
    // Applying again after withdrawing reopens the same application (there
    // is one per job and worker, here and on the server) with the new cover
    // message, so withdrawing is never final.
    int reopened = 0;
    {
        auto w = Database::prepared(QStringLiteral(
            "SELECT id FROM applications WHERE job_id = :job_id AND worker_id = :worker_id AND status = 'withdrawn'"));
        w.bindValue(QStringLiteral(":job_id"), jobId);
        w.bindValue(QStringLiteral(":worker_id"), workerId);
        if (w.exec() && w.next()) reopened = w.value(0).toInt();
    }
    if (reopened > 0) {
        auto up = Database::prepared(QStringLiteral(
            "UPDATE applications SET status = 'pending', cover_message = :cover, updated_at = :ts "
            "WHERE id = :id AND status = 'withdrawn'"));
        up.bindValue(QStringLiteral(":cover"), coverMessage.trimmed());
        up.bindValue(QStringLiteral(":ts"), ts);
        up.bindValue(QStringLiteral(":id"), reopened);
        if (!up.exec() || up.numRowsAffected() != 1) {
            qWarning("ApplicationsService::apply: reopen failed: %s", qUtf8Printable(up.lastError().text()));
            emit applicationFailed(QStringLiteral("Couldn't send your application. Please try again."));
            return false;
        }
        pushTo(employerId, QStringLiteral("application"), QStringLiteral("New application"),
               SafetyService::displayNameFor(workerId) + QStringLiteral(" applied again to ") + jobTitle,
               jobId, workerId);
        emit applicationCreated(reopened);
        emit applicationsChanged();
        return true;
    }

    auto ins = Database::prepared(QStringLiteral(
        "INSERT INTO applications(job_id, worker_id, cover_message, status, created_at, updated_at) "
        "VALUES(:job_id, :worker_id, :cover, 'pending', :created_at, :updated_at)"));
    ins.bindValue(QStringLiteral(":job_id"),     jobId);
    ins.bindValue(QStringLiteral(":worker_id"),  workerId);
    ins.bindValue(QStringLiteral(":cover"),      coverMessage.trimmed());
    ins.bindValue(QStringLiteral(":created_at"), ts);
    ins.bindValue(QStringLiteral(":updated_at"), ts);
    if (!ins.exec()) {
        const QString r = ins.lastError().text();
        qWarning("ApplicationsService::apply: insert failed: %s", qUtf8Printable(r));
        emit applicationFailed(QStringLiteral("Failed to apply: %1").arg(r));
        return false;
    }

    const int newId = ins.lastInsertId().toInt();

    pushTo(employerId,
           QStringLiteral("application"),
           QStringLiteral("New application"),
           SafetyService::displayNameFor(workerId) + QStringLiteral(" applied to ") + jobTitle,
           jobId, workerId);

    emit applicationCreated(newId);
    emit applicationsChanged();
    return true;
}

bool ApplicationsService::changeStatus(int applicationId, const QString& to, double hours)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return false;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        qWarning("ApplicationsService::changeStatus: %s", qUtf8Printable(err));
        emit applicationFailed(QStringLiteral("This application no longer exists."));
        return false;
    }

    // The spec §9 workflow, one step at a time. The server
    // (private.applications_guard) enforces who may make each move and that
    // it only goes forward, but it also accepts the employer's forward jumps
    // (e.g. pending -> completed): the sync pushes only a row's latest state,
    // so steps taken offline arrive there as one update.
    struct Rule { QStringList from; bool byWorker; const char* notAllowed; };
    static const QHash<QString, Rule> rules = {
        { QStringLiteral("accepted"),    { { QStringLiteral("pending") }, false,
                                           "Only new applications can be accepted." } },
        { QStringLiteral("rejected"),    { { QStringLiteral("pending"), QStringLiteral("accepted") }, false,
                                           "This application can no longer be declined." } },
        { QStringLiteral("in_progress"), { { QStringLiteral("accepted") }, false,
                                           "Accept the application before starting the job." } },
        { QStringLiteral("completed"),   { { QStringLiteral("in_progress") }, false,
                                           "Start the job before confirming it's complete." } },
        { QStringLiteral("withdrawn"),   { { QStringLiteral("pending"), QStringLiteral("accepted") }, true,
                                           "You can only withdraw before the job has started." } },
    };
    const Rule rule = rules.value(to);
    const int me = m_session->currentUserId();
    if (rule.byWorker ? row.workerId != me : row.employerId != me) {
        emit applicationFailed(rule.byWorker ? QStringLiteral("Only the applicant can withdraw.")
                                             : QStringLiteral("Only the employer can do this."));
        return false;
    }
    if (row.status == to) return false;   // repeated click: nothing to do
    if (!rule.from.contains(row.status)) {
        emit applicationFailed(QString::fromUtf8(rule.notAllowed));
        return false;
    }
    // The job's age limit holds for hiring as it does for applying (the
    // limit may have been raised since this worker applied).
    if ((to == QLatin1String("accepted") || to == QLatin1String("in_progress"))
        && SafetyService::maxJobAgeFor(row.workerId, QStringLiteral("worker")) < row.minAge) {
        emit applicationFailed(QStringLiteral("This job is only open to people aged %1 or over, and %2 is younger.")
                                   .arg(row.minAge).arg(SafetyService::displayNameFor(row.workerId)));
        return false;
    }
    // Work starts, and is completed, no earlier than the job's first day
    // (the server refuses it too: private.applications_guard_work).
    if ((to == QLatin1String("in_progress") || to == QLatin1String("completed"))
        && row.startDate.isValid() && row.startDate > schedule::pragueToday()) {
        emit applicationFailed(startsLaterText(row.startDate));
        return false;
    }
    // Nobody is hired for a job hidden after reports, or across a block
    // (the server refuses both too: private.applications_safety_guard).
    if (to == QLatin1String("accepted") || to == QLatin1String("in_progress")) {
        if (SafetyService::blockedEitherWay(row.workerId, row.employerId)) {
            emit applicationFailed(SafetyService::refusalText(QStringLiteral("blocked")));
            return false;
        }
        if (SafetyService::jobHiddenByReports(row.jobId)) {
            emit applicationFailed(SafetyService::refusalText(QStringLiteral("job_hidden")));
            return false;
        }
    }
    // An hourly job is paid for the hours worked, which the employer enters
    // when confirming completion (two decimals, as the server stores them).
    const bool hourly = to == QLatin1String("completed") && row.paymentType == QLatin1String("hourly");
    hours = std::round(hours * 100.0) / 100.0;
    if (hourly && (hours <= 0.0 || hours > kMaxHoursWorked)) {
        emit applicationFailed(QStringLiteral("Enter the hours worked (up to %1).").arg(kMaxHoursWorked));
        return false;
    }

    QSqlDatabase db = Database::db();
    const bool inTx = db.transaction();
    const qint64 ts = Database::now();
    auto up = Database::prepared(hourly
        ? QStringLiteral("UPDATE applications SET status=:to, updated_at=:ts, hours=:hours WHERE id=:id AND status=:from")
        : QStringLiteral("UPDATE applications SET status=:to, updated_at=:ts WHERE id=:id AND status=:from"));
    if (hourly) up.bindValue(QStringLiteral(":hours"), hours);
    up.bindValue(QStringLiteral(":to"), to);
    up.bindValue(QStringLiteral(":ts"), ts);
    up.bindValue(QStringLiteral(":id"), applicationId);
    up.bindValue(QStringLiteral(":from"), row.status);
    if (!up.exec() || up.numRowsAffected() != 1) {
        qWarning("ApplicationsService::changeStatus: update failed: %s", qUtf8Printable(up.lastError().text()));
        if (inTx) db.rollback();
        emit applicationFailed(QStringLiteral("Couldn't update the application. Please try again."));
        return false;
    }
    if (to == QLatin1String("completed")) {
        auto tx = Database::prepared(QStringLiteral(
            "INSERT INTO transactions(application_id, amount, completed_at) "
            "SELECT :app_id, :amount, :ts "
            "WHERE NOT EXISTS (SELECT 1 FROM transactions WHERE application_id = :app_id)"));
        tx.bindValue(QStringLiteral(":app_id"), applicationId);
        tx.bindValue(QStringLiteral(":amount"),
                     hourly ? std::round(row.payment * hours * 100.0) / 100.0 : row.payment);
        tx.bindValue(QStringLiteral(":ts"),     ts);
        if (!tx.exec()) {
            qWarning("ApplicationsService::changeStatus: transaction insert failed: %s",
                     qUtf8Printable(tx.lastError().text()));
            if (inTx) db.rollback();
            emit applicationFailed(QStringLiteral("Couldn't complete the job. Please try again."));
            return false;
        }
    }
    if (inTx && !db.commit()) {
        db.rollback();
        emit applicationFailed(QStringLiteral("Couldn't update the application. Please try again."));
        return false;
    }

    // Same kinds as the online server's notifications, so a status change
    // shows its own icon in the list (it had the new-application one).
    // Where the employer may not write to the worker now (an account limited
    // after reports, the worker under 18), the job's title, the employer's
    // own text, is left out (server: 20261227000000_safety_highs.sql).
    const bool plain = !SafetyService::contactRefusal(row.employerId, row.workerId, false).isEmpty();
    if (to == QLatin1String("withdrawn")) {
        pushTo(row.employerId, QStringLiteral("application_withdrawn"), QStringLiteral("Application withdrawn"),
               SafetyService::displayNameFor(row.workerId)
                   + QStringLiteral(" withdrew their application to ") + row.jobTitle,
               row.jobId, row.workerId);
    } else if (to == QLatin1String("accepted")) {
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Accepted"),
               plain ? QStringLiteral("One of your applications was accepted.")
                     : QStringLiteral("Your application to ") + row.jobTitle + QStringLiteral(" was accepted."),
               row.jobId);
    } else if (to == QLatin1String("rejected") && row.status == QLatin1String("accepted")) {
        // They were told "Accepted" before: say what changed, not "not accepted".
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Place cancelled"),
               plain ? QStringLiteral("The employer cancelled your place on a job you applied to.")
                     : QStringLiteral("The employer cancelled your place on ") + row.jobTitle + QStringLiteral("."),
               row.jobId);
    } else if (to == QLatin1String("rejected")) {
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Rejected"),
               plain ? QStringLiteral("One of your applications was not accepted.")
                     : QStringLiteral("Your application to ") + row.jobTitle + QStringLiteral(" was not accepted."),
               row.jobId);
    } else if (to == QLatin1String("in_progress")) {
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Job in progress"),
               plain ? QStringLiteral("A job you applied to is now in progress.")
                     : row.jobTitle + QStringLiteral(" is now in progress."),
               row.jobId);
    } else if (to == QLatin1String("completed")) {
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Job completed"),
               plain ? QStringLiteral("A job you applied to has been marked completed.")
                     : row.jobTitle + QStringLiteral(" has been marked completed."),
               row.jobId);
    }

    emit applicationsChanged();
    return true;
}

void ApplicationsService::cancelWork(int applicationId, const QString& reason)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) {
        emit applicationFailed(QStringLiteral("This application no longer exists."));
        return;
    }
    const int me = m_session->currentUserId();
    if (me != row.workerId && me != row.employerId) {
        emit applicationFailed(QStringLiteral("Only the worker or the employer can cancel this work."));
        return;
    }
    if (row.status != QLatin1String("in_progress")) {
        emit applicationFailed(QStringLiteral("Only work under way can be cancelled."));
        return;
    }
    // As the server keeps it: spaces folded, none when empty.
    static const QRegularExpression spaces(QStringLiteral("\\s+"));
    const QString why = QString(reason).replace(spaces, QStringLiteral(" ")).trimmed();
    if (why.size() > kMaxCancelReasonLength) {
        emit applicationFailed(QStringLiteral("Keep the reason to %1 characters or fewer.").arg(kMaxCancelReasonLength));
        return;
    }
    // A reason is a message to the other side: where the two can't write to
    // each other (a block either way, or an account limited after reports
    // writing to someone under 18), the work is cancelled without one (the
    // server refuses it too: private.applications_guard_work).
    const int other = me == row.workerId ? row.employerId : row.workerId;
    if (!why.isEmpty() && (SafetyService::blockedEitherWay(me, other)
                           || !SafetyService::contactRefusal(me, other, false).isEmpty())) {
        emit applicationFailed(SafetyService::refusalText(QStringLiteral("reason_refused")));
        return;
    }
    const QString by = me == row.workerId ? QStringLiteral("worker") : QStringLiteral("employer");
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET status = 'cancelled', cancel_reason = :why, cancelled_by = :by, updated_at = :ts "
        "WHERE id = :id AND status = 'in_progress'"));
    up.bindValue(QStringLiteral(":why"), why.isEmpty() ? QVariant(QMetaType(QMetaType::QString)) : QVariant(why));
    up.bindValue(QStringLiteral(":by"), by);
    up.bindValue(QStringLiteral(":ts"), Database::now());
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec() || up.numRowsAffected() != 1) {
        qWarning("ApplicationsService::cancelWork: %s", qUtf8Printable(up.lastError().text()));
        emit applicationFailed(QStringLiteral("Couldn't cancel the work. Please try again."));
        return;
    }
    // The server's texts (private.applications_after), so both read the same.
    const QString because = why.isEmpty() ? QString() : QStringLiteral(" Reason: ") + why;
    if (by == QLatin1String("worker")) {
        pushTo(row.employerId, QStringLiteral("application_withdrawn"), QStringLiteral("Work cancelled"),
               SafetyService::displayNameFor(row.workerId) + QStringLiteral(" cancelled the work on \"")
                   + row.jobTitle + QStringLiteral("\".") + because,
               row.jobId, row.workerId);
    } else if (!SafetyService::contactRefusal(row.employerId, row.workerId, false).isEmpty()) {
        // Without the title where the employer may not write to the worker
        // (20261227000000_safety_highs.sql); a reason was refused above.
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Place cancelled"),
               QStringLiteral("The employer cancelled the work on a job you applied to.") + because, row.jobId);
    } else {
        pushTo(row.workerId, QStringLiteral("application_status"), QStringLiteral("Place cancelled"),
               QStringLiteral("The employer cancelled the work on \"") + row.jobTitle + QStringLiteral("\".") + because,
               row.jobId);
    }
    emit applicationsChanged();
}

void ApplicationsService::confirmCompleted(int applicationId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit applicationFailed(QStringLiteral("You must be logged in."));
        return;
    }
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err) || row.workerId != m_session->currentUserId()) {
        emit applicationFailed(QStringLiteral("This isn't one of your applications."));
        return;
    }
    if (row.status != QLatin1String("completed")) {
        emit applicationFailed(QStringLiteral("This job isn't marked completed yet."));
        return;
    }
    if (row.workerConfirmed) return;   // the first time is kept
    // An online account says so to the server (rpc/confirm_completed), which
    // sets it; the copy here follows when it answers.
    OnlineService* online = AppContext::instance() ? AppContext::instance()->online() : nullptr;
    if (online && online->active()) {
        online->confirmCompleted(applicationId, [this](bool ok, const QString& message) {
            if (!ok) { emit applicationFailed(message); return; }
            emit applicationsChanged();
        });
        return;
    }
    if (!markConfirmed(applicationId)) {
        emit applicationFailed(QStringLiteral("Couldn't save that. Please try again."));
        return;
    }
    emit applicationsChanged();
}

bool ApplicationsService::markConfirmed(int applicationId)
{
    // The time it was first confirmed is kept; the reviews the two wrote
    // about the job are marked, as the server marks them.
    auto up = Database::prepared(QStringLiteral(
        "UPDATE applications SET worker_confirmed_at = COALESCE(worker_confirmed_at, :ts) WHERE id = :id"));
    up.bindValue(QStringLiteral(":ts"), Database::now());
    up.bindValue(QStringLiteral(":id"), applicationId);
    if (!up.exec()) return false;
    auto rv = Database::prepared(QStringLiteral(
        "UPDATE reviews SET confirmed_job = 1 "
        "WHERE confirmed_job = 0 AND job_id = (SELECT job_id FROM applications WHERE id = :id) "
        "  AND ((reviewer_id = (SELECT worker_id FROM applications WHERE id = :id) "
        "        AND target_id = (SELECT j.employer_id FROM applications a JOIN jobs j ON j.id = a.job_id WHERE a.id = :id)) "
        "    OR (target_id = (SELECT worker_id FROM applications WHERE id = :id) "
        "        AND reviewer_id = (SELECT j.employer_id FROM applications a JOIN jobs j ON j.id = a.job_id WHERE a.id = :id)))"));
    rv.bindValue(QStringLiteral(":id"), applicationId);
    return rv.exec();
}

bool ApplicationsService::confirmedByWorker(int applicationId) const
{
    AppRow row;
    QString err;
    return loadAppRow(applicationId, row, err) && row.workerConfirmed;
}

bool ApplicationsService::startsLater(int applicationId) const
{
    AppRow row;
    QString err;
    return loadAppRow(applicationId, row, err) && row.startDate.isValid() && row.startDate > schedule::pragueToday();
}

QString ApplicationsService::firstDayText(int applicationId) const
{
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err) || !row.startDate.isValid()) return {};
    return QLocale(QLocale::English).toString(row.startDate, QStringLiteral("d MMMM yyyy"));
}

void ApplicationsService::withdraw(int applicationId)
{
    changeStatus(applicationId, QStringLiteral("withdrawn"));
}

void ApplicationsService::acceptApplication(int applicationId)
{
    changeStatus(applicationId, QStringLiteral("accepted"));
}

void ApplicationsService::rejectApplication(int applicationId)
{
    changeStatus(applicationId, QStringLiteral("rejected"));
}

void ApplicationsService::markInProgress(int applicationId)
{
    changeStatus(applicationId, QStringLiteral("in_progress"));
}

void ApplicationsService::markCompleted(int applicationId, double hoursWorked)
{
    changeStatus(applicationId, QStringLiteral("completed"), hoursWorked);
}

QVariantMap ApplicationsService::applicationSummary(int applicationId) const
{
    AppRow row;
    QString err;
    if (!loadAppRow(applicationId, row, err)) return {};
    return { { QStringLiteral("jobTitle"), row.jobTitle },
             { QStringLiteral("workerName"), SafetyService::displayNameFor(row.workerId) },
             { QStringLiteral("status"), row.status },
             { QStringLiteral("paymentType"), row.paymentType },
             { QStringLiteral("payment"), row.payment },
             { QStringLiteral("paymentDisplay"), fmt::payment(row.paymentType, row.payment) } };
}

QString ApplicationsService::formatMoney(double amount) const
{
    return fmt::money(amount);
}

QString ApplicationsService::formatMoneyShort(double amount) const
{
    return fmt::moneyShort(amount);
}

QVariantList ApplicationsService::upcomingJobs() const
{
    QVariantList out;
    if (!m_session || !m_session->loggedIn()) return out;
    const int me = m_session->currentUserId();
    auto q = Database::prepared(QStringLiteral(
        "SELECT a.id, a.job_id, j.title, a.status, j.payment_type, j.payment, "
        "       CASE WHEN a.worker_id = :me THEN j.employer_id ELSE a.worker_id END AS other_id, "
        "       ou.full_name, COALESCE(op.private_profile, 0), "
        "       (j.description LIKE '(Demo)%'), COALESCE(ou.avatar_color, '') "
        "FROM applications a "
        "JOIN jobs j ON j.id = a.job_id "
        "JOIN users ou ON ou.id = CASE WHEN a.worker_id = :me THEN j.employer_id ELSE a.worker_id END "
        "LEFT JOIN profiles op ON op.user_id = ou.id "
        "WHERE a.status IN ('accepted', 'in_progress') "
        "  AND (a.worker_id = :me OR j.employer_id = :me) "
        "  AND ou.id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id = :me) "
        "  AND ou.id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id = :me) "
        "ORDER BY CASE a.status WHEN 'in_progress' THEN 0 ELSE 1 END, a.updated_at DESC"));
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec()) {
        qWarning("ApplicationsService::upcomingJobs: %s", qUtf8Printable(q.lastError().text()));
        return out;
    }
    while (q.next()) {
        const QString name = q.value(7).toString();
        out.append(QVariantMap{
            { QStringLiteral("id"),             q.value(0).toInt() },
            { QStringLiteral("jobId"),          q.value(1).toInt() },
            { QStringLiteral("jobTitle"),       q.value(2).toString() },
            { QStringLiteral("status"),         q.value(3).toString() },
            { QStringLiteral("paymentDisplay"), fmt::payment(q.value(4).toString(), q.value(5).toDouble()) },
            { QStringLiteral("otherUserId"),    q.value(6).toInt() },
            { QStringLiteral("otherName"),      q.value(8).toInt() != 0 ? SafetyService::maskedName(name) : name },
            { QStringLiteral("isDemo"),         q.value(9).toInt() != 0 },
            { QStringLiteral("otherAvatarColor"), q.value(10).toString() },
            { QStringLiteral("paymentType"),    q.value(4).toString() },
        });
    }
    return out;
}

QVariantMap ApplicationsService::earningsSummary() const
{
    QVariantMap out;
    if (!m_session || !m_session->loggedIn()) return out;
    const bool worker = m_session->currentUserRole() == QLatin1String("worker");
    const QDate today = QDate::currentDate();
    const qint64 monthStart = QDateTime(QDate(today.year(), today.month(), 1), QTime(0, 0))
                                  .toSecsSinceEpoch();
    auto q = Database::prepared(QStringLiteral(
        "SELECT COALESCE(SUM(t.amount), 0), "
        "       COALESCE(SUM(CASE WHEN t.completed_at >= :month THEN t.amount ELSE 0 END), 0), "
        "       COUNT(DISTINCT t.application_id) "
        "FROM transactions t "
        "JOIN applications a ON a.id = t.application_id "
        "JOIN jobs j ON j.id = a.job_id "
        "WHERE %1 = :me").arg(worker ? QStringLiteral("a.worker_id") : QStringLiteral("j.employer_id")));
    q.bindValue(QStringLiteral(":month"), monthStart);
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    double total = 0, month = 0;
    int count = 0;
    if (q.exec() && q.next()) {
        total = q.value(0).toDouble();
        month = q.value(1).toDouble();
        count = q.value(2).toInt();
    } else {
        qWarning("ApplicationsService::earningsSummary: %s", qUtf8Printable(q.lastError().text()));
    }
    const QString totalKey = worker ? QStringLiteral("total") : QStringLiteral("spent");
    out.insert(totalKey, total);
    out.insert(totalKey + QStringLiteral("Display"), fmt::money(total));
    out.insert(QStringLiteral("thisMonth"), month);
    out.insert(QStringLiteral("thisMonthDisplay"), fmt::money(month));
    out.insert(QStringLiteral("completedCount"), count);
    out.insert(QStringLiteral("currency"), QStringLiteral("CZK"));
    return out;
}

QVariantList ApplicationsService::earningsByMonth(int months) const
{
    QVariantList out;
    if (!m_session || !m_session->loggedIn()) return out;
    months = qBound(1, months, 24);
    const bool worker = m_session->currentUserRole() == QLatin1String("worker");
    const QDate today = QDate::currentDate();
    const QDate first = QDate(today.year(), today.month(), 1).addMonths(-(months - 1));
    QVector<double> sums(months, 0.0);
    auto q = Database::prepared(QStringLiteral(
        "SELECT t.amount, t.completed_at "
        "FROM transactions t "
        "JOIN applications a ON a.id = t.application_id "
        "JOIN jobs j ON j.id = a.job_id "
        "WHERE %1 = :me AND t.completed_at >= :from")
        .arg(worker ? QStringLiteral("a.worker_id") : QStringLiteral("j.employer_id")));
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    q.bindValue(QStringLiteral(":from"), QDateTime(first, QTime(0, 0)).toSecsSinceEpoch());
    if (q.exec()) {
        while (q.next()) {
            const QDate d = QDateTime::fromSecsSinceEpoch(q.value(1).toLongLong()).date();
            const int idx = (d.year() - first.year()) * 12 + (d.month() - first.month());
            if (idx >= 0 && idx < months) sums[idx] += q.value(0).toDouble();
        }
    } else {
        qWarning("ApplicationsService::earningsByMonth: %s", qUtf8Printable(q.lastError().text()));
    }
    static const char* const kMonths[] = { "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                           "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    for (int i = 0; i < months; ++i) {
        const QDate m = first.addMonths(i);
        out.append(QVariantMap{
            { QStringLiteral("label"),  QString::fromLatin1(kMonths[m.month() - 1]) },
            { QStringLiteral("amount"), sums.at(i) },
        });
    }
    return out;
}

QVariantMap ApplicationsService::applicationCounts() const
{
    QVariantMap out;
    int total = 0;
    for (const char* status : { "pending", "accepted", "in_progress", "completed", "rejected", "withdrawn", "cancelled" })
        out.insert(QString::fromLatin1(status), 0);
    if (m_session && m_session->loggedIn()) {
        auto q = Database::prepared(QStringLiteral(
            "SELECT status, COUNT(*) FROM applications WHERE worker_id = :me GROUP BY status"));
        q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
        if (q.exec()) {
            while (q.next()) {
                out.insert(q.value(0).toString(), q.value(1).toInt());
                total += q.value(1).toInt();
            }
        } else {
            qWarning("ApplicationsService::applicationCounts: %s", qUtf8Printable(q.lastError().text()));
        }
    }
    out.insert(QStringLiteral("total"), total);
    return out;
}

QString ApplicationsService::myApplicationStatus(int jobId) const
{
    if (!m_session || !m_session->loggedIn() || jobId <= 0) return {};
    auto q = Database::prepared(QStringLiteral(
        "SELECT status FROM applications WHERE job_id = :job_id AND worker_id = :worker_id "
        "AND status <> 'withdrawn' ORDER BY id DESC LIMIT 1"));
    q.bindValue(QStringLiteral(":job_id"),    jobId);
    q.bindValue(QStringLiteral(":worker_id"), m_session->currentUserId());
    return q.exec() && q.next() ? q.value(0).toString() : QString();
}

bool ApplicationsService::hasApplied(int jobId) const
{
    if (!m_session || !m_session->loggedIn() || jobId <= 0) return false;
    auto q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM applications WHERE job_id = :job_id AND worker_id = :worker_id "
        "AND status <> 'withdrawn'"));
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
