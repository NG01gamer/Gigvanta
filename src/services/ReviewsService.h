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
    explicit ReviewsService(Session* session, QObject* parent = nullptr);

    Q_INVOKABLE void   addReview(int targetUserId, int jobId, int rating,
                                 const QString& comment);
    Q_INVOKABLE double averageRating(int targetUserId) const;

signals:
    void changed();
    void reviewFailed(QString reason);

private:
    Session* m_session = nullptr;
};

} // namespace mw
