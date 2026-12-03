#include "services/SavedJobsService.h"

#include "core/Session.h"
#include "database/Database.h"
#include "services/JobsService.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

SavedJobsService::SavedJobsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

void SavedJobsService::toggle(int jobId)
{
    if (!m_session || !m_session->loggedIn()) {
        qWarning("SavedJobsService::toggle: not logged in");
        return;
    }
    if (jobId <= 0) {
        qWarning("SavedJobsService::toggle: invalid jobId");
        return;
    }

    const int me = m_session->currentUserId();

    if (isSaved(jobId)) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "DELETE FROM saved_jobs WHERE user_id=:user_id AND job_id=:job_id"));
        q.bindValue(QStringLiteral(":user_id"), me);
        q.bindValue(QStringLiteral(":job_id"),  jobId);
        if (!q.exec()) {
            qWarning("SavedJobsService::toggle(DELETE): SQL error: %s",
                     qUtf8Printable(q.lastError().text()));
            return;
        }
    } else {
        // Only jobs the user may see can be saved (age limit, blocks, reports).
        if (!JobsService::visibleTo(jobId, me, m_session->currentUserRole())) {
            qWarning("SavedJobsService::toggle: job %d is not available", jobId);
            return;
        }
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO saved_jobs (user_id, job_id, saved_at) "
            "VALUES (:user_id, :job_id, :saved_at)"));
        q.bindValue(QStringLiteral(":user_id"),  me);
        q.bindValue(QStringLiteral(":job_id"),   jobId);
        q.bindValue(QStringLiteral(":saved_at"), Database::now());
        if (!q.exec()) {
            qWarning("SavedJobsService::toggle(INSERT): SQL error: %s",
                     qUtf8Printable(q.lastError().text()));
            return;
        }
    }

    emit changed();
}

bool SavedJobsService::isSaved(int jobId) const
{
    if (!m_session || !m_session->loggedIn() || jobId <= 0) return false;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM saved_jobs WHERE user_id=:user_id AND job_id=:job_id LIMIT 1"));
    q.bindValue(QStringLiteral(":user_id"), m_session->currentUserId());
    q.bindValue(QStringLiteral(":job_id"),  jobId);
    if (!q.exec()) {
        qWarning("SavedJobsService::isSaved: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return false;
    }
    return q.next();
}

} // namespace mw
