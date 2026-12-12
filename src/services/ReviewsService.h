#pragma once

#include <QObject>
#include <QString>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// ReviewsService writes rows into the `reviews` table and computes the average
// rating for a target user. It validates input at the boundary and emits
// reviewFailed(reason) for UI toasts.
class ReviewsService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("ReviewsService is provided via AppContext.")

public:
    static constexpr int kMaxCommentLength = 1000;

    explicit ReviewsService(Session* session, QObject* parent = nullptr);

    // True when the current user may review targetUserId for jobId: the two
    // of them are the worker and the employer of a completed application for
    // that job (an employer only once the worker confirmed the job happened),
    // and the current user hasn't reviewed them for it yet.
    Q_INVOKABLE bool   canReview(int targetUserId, int jobId) const;
    // True once the signed-in user has reviewed targetUserId for jobId.
    Q_INVOKABLE bool   hasReviewed(int targetUserId, int jobId) const;
    // Enforces canReview, rating 1..5 and a comment of at most
    // kMaxCommentLength characters; emits reviewFailed(reason) otherwise.
    Q_INVOKABLE void   addReview(int targetUserId, int jobId, int rating,
                                 const QString& comment);
    // Average over the reviews the signed-in user is shown: reviewers blocked
    // either way, and reviews hidden after reports or removed by a moderator,
    // are left out (0 when none are left).
    Q_INVOKABLE double averageRating(int targetUserId) const;

signals:
    void changed();
    void reviewFailed(QString reason);

private:
    // Why the current user can't review targetUserId for jobId ("" = can).
    QString reviewBlocker(int targetUserId, int jobId) const;

    Session* m_session = nullptr;
};

} // namespace mw
