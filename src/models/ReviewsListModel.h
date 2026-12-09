#pragma once

#include <QAbstractListModel>
#include <QString>
#include <QVariantMap>
#include <QVector>
#include <QtQml/qqmlregistration.h>

#include "models/Review.h"

namespace mw {

class ReviewsService;

// Lists reviews received by a target user, driven by the targetUserId property.
// Refreshes automatically when targetUserId changes and on ReviewsService::changed.
class ReviewsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

    Q_PROPERTY(int targetUserId READ targetUserId WRITE setTargetUserId NOTIFY targetUserIdChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        JobIdRole,
        JobTitleRole,
        ReviewerIdRole,
        ReviewerNameRole,
        RatingRole,
        CommentRole,
        CreatedAtRole,
        CreatedAtDisplayRole,
        ReviewerAvatarColorRole,
        ConfirmedJobRole,   // the worker confirmed the job happened ("Confirmed by both sides")
    };

    explicit ReviewsListModel(QObject* parent = nullptr);
    explicit ReviewsListModel(ReviewsService* svc, QObject* parent = nullptr);

    int rowCount(const QModelIndex& parent = QModelIndex()) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    int  targetUserId() const { return m_targetUserId; }
    void setTargetUserId(int v);

    Q_INVOKABLE QVariantMap get(int row) const;
    Q_INVOKABLE void refresh();

signals:
    void targetUserIdChanged();
    void countChanged();

private:
    QVariant roleValue(const Review& r, int role) const;

    ReviewsService* m_svc = nullptr;
    int             m_targetUserId = 0;
    QVector<Review> m_rows;
};

} // namespace mw
