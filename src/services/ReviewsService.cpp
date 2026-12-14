#include "services/ReviewsService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "database/Database.h"
#include "services/NotificationsService.h"
#include "services/SafetyService.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

ReviewsService::ReviewsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

bool ReviewsService::canReview(int targetUserId, int jobId) const
{
    return reviewBlocker(targetUserId, jobId).isEmpty();
}

bool ReviewsService::hasReviewed(int targetUserId, int jobId) const
{
    if (!m_session || !m_session->loggedIn()) return false;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM reviews WHERE job_id = :job AND reviewer_id = :me AND target_id = :target"));
    q.bindValue(QStringLiteral(":job"), jobId);
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    q.bindValue(QStringLiteral(":target"), targetUserId);
    return q.exec() && q.next();
}

QString ReviewsService::reviewBlocker(int targetUserId, int jobId) const
{
    if (!m_session || !m_session->loggedIn())
        return tr("You must be logged in to leave a review.");
    const int me = m_session->currentUserId();
    if (targetUserId <= 0 || jobId <= 0)
        return tr("Invalid review target.");
    if (targetUserId == me)
        return tr("You cannot review yourself.");
    if (SafetyService::blockedEitherWay(me, targetUserId))
        return tr("You can't review someone you've blocked or who has blocked you.");

    // Only the two sides of a completed application for this job, and the
    // employer only once the worker confirmed the job happened (the server
    // applies the same rule, private.can_review).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT a.worker_id = :me, a.worker_confirmed_at IS NOT NULL "
        "FROM applications a JOIN jobs j ON j.id = a.job_id "
        "WHERE a.job_id = :job AND a.status = 'completed' "
        "  AND ((a.worker_id = :me AND j.employer_id = :target) "
        "    OR (j.employer_id = :me AND a.worker_id = :target))"));
    q.bindValue(QStringLiteral(":job"), jobId);
    q.bindValue(QStringLiteral(":me"), me);
    q.bindValue(QStringLiteral(":target"), targetUserId);
    if (!q.exec() || !q.next())
        return tr("You can review someone once you've completed a job together.");
    if (q.value(0).toInt() == 0 && q.value(1).toInt() == 0)
        return tr("You can review this person once they confirm the job happened.");

    QSqlQuery dup = Database::prepared(QStringLiteral(
        "SELECT 1 FROM reviews WHERE job_id = :job AND reviewer_id = :me AND target_id = :target"));
    dup.bindValue(QStringLiteral(":job"), jobId);
    dup.bindValue(QStringLiteral(":me"), me);
    dup.bindValue(QStringLiteral(":target"), targetUserId);
    if (dup.exec() && dup.next())
        return tr("You've already reviewed this job.");
    return {};
}

void ReviewsService::addReview(int targetUserId, int jobId, int rating,
                               const QString& comment)
{
    const QString blocker = reviewBlocker(targetUserId, jobId);
    if (!blocker.isEmpty()) {
        emit reviewFailed(blocker);
        return;
    }
    if (rating < 1 || rating > 5) {
        emit reviewFailed(tr("Rating must be between 1 and 5."));
        return;
    }
    const QString text = comment.trimmed();
    if (text.size() > kMaxCommentLength) {
        emit reviewFailed(tr("Keep your review under %1 characters.").arg(kMaxCommentLength));
        return;
    }
    const int me = m_session->currentUserId();
    // A comment is text to the person reviewed: none where the reviewer may
    // not write to them now (an account limited after reports reviewing
    // someone under 18; server: 20261227000000_safety_highs.sql).
    const bool mayWrite = SafetyService::contactRefusal(me, targetUserId, false).isEmpty();
    if (!text.isEmpty() && !mayWrite) {
        emit reviewFailed(SafetyService::refusalText(QStringLiteral("comment_refused")));
        return;
    }

    // Marked when the worker confirmed the job, as the server marks it.
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO reviews (job_id, reviewer_id, target_id, rating, comment, created_at, confirmed_job) "
        "VALUES (:job_id, :reviewer_id, :target_id, :rating, :comment, :created_at, "
        "        EXISTS (SELECT 1 FROM applications a WHERE a.job_id = :job_id AND a.status = 'completed' "
        "                AND a.worker_confirmed_at IS NOT NULL AND a.worker_id IN (:reviewer_id, :target_id)))"));
    q.bindValue(QStringLiteral(":job_id"),      jobId);
    q.bindValue(QStringLiteral(":reviewer_id"), me);
    q.bindValue(QStringLiteral(":target_id"),   targetUserId);
    q.bindValue(QStringLiteral(":rating"),      rating);
    q.bindValue(QStringLiteral(":comment"),     text);
    q.bindValue(QStringLiteral(":created_at"),  Database::now());

    if (!q.exec()) {
        qWarning("ReviewsService::addReview: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        emit reviewFailed(tr("Could not save review."));
        return;
    }

    emit changed();

    if (auto* ctx = AppContext::instance()) {
        if (auto* notif = ctx->notifications()) {
            notif->push(targetUserId,
                        QStringLiteral("review"),
                        tr("New review"),
                        mayWrite ? tr("You received a %1-star review from %2.")
                                       .arg(rating)
                                       .arg(SafetyService::displayNameFor(me))
                                 : tr("You received a %1-star review.").arg(rating),
                        jobId, me);
        }
    }
}

double ReviewsService::averageRating(int targetUserId) const
{
    if (targetUserId <= 0) return 0.0;

    // Over the reviews the viewer is shown (reviewers blocked either way are
    // left out), like the profile and the job lists.
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT ")
                                     + SafetyService::visibleRatingExpr(QStringLiteral(":target_id")));
    q.bindValue(QStringLiteral(":target_id"), targetUserId);
    q.bindValue(QStringLiteral(":me"), m_session ? m_session->currentUserId() : 0);

    if (!q.exec()) {
        qWarning("ReviewsService::averageRating: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return 0.0;
    }
    if (!q.next()) return 0.0;
    return q.value(0).toDouble();
}

} // namespace mw
