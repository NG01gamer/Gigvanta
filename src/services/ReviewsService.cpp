#include "services/ReviewsService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "db/Database.h"
#include "services/NotificationsService.h"

#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

namespace mw {

ReviewsService::ReviewsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

void ReviewsService::addReview(int targetUserId, int jobId, int rating,
                               const QString& comment)
{
    if (!m_session || !m_session->loggedIn()) {
        emit reviewFailed(tr("You must be logged in to leave a review."));
        return;
    }
    const int me = m_session->currentUserId();
    if (targetUserId <= 0) {
        emit reviewFailed(tr("Invalid review target."));
        return;
    }
    if (targetUserId == me) {
        emit reviewFailed(tr("You cannot review yourself."));
        return;
    }
    if (rating < 1 || rating > 5) {
        emit reviewFailed(tr("Rating must be between 1 and 5."));
        return;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO reviews (job_id, reviewer_id, target_id, rating, comment, created_at) "
        "VALUES (:job_id, :reviewer_id, :target_id, :rating, :comment, :created_at)"));
    q.bindValue(QStringLiteral(":job_id"),      jobId);
    q.bindValue(QStringLiteral(":reviewer_id"), me);
    q.bindValue(QStringLiteral(":target_id"),   targetUserId);
    q.bindValue(QStringLiteral(":rating"),      rating);
    q.bindValue(QStringLiteral(":comment"),     comment);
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
                        tr("You received a %1-star review from %2.")
                            .arg(rating)
                            .arg(m_session->currentUserName()),
                        jobId);
        }
    }
}

double ReviewsService::averageRating(int targetUserId) const
{
    if (targetUserId <= 0) return 0.0;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT AVG(rating) AS avg_rating FROM reviews WHERE target_id=:target_id"));
    q.bindValue(QStringLiteral(":target_id"), targetUserId);

    if (!q.exec()) {
        qWarning("ReviewsService::averageRating: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return 0.0;
    }
    if (!q.next()) return 0.0;
    const QVariant v = q.value(0);
    if (v.isNull()) return 0.0;
    return v.toDouble();
}

} // namespace mw
