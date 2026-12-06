#pragma once

#include <QAbstractListModel>
#include <QTimer>
#include <QVariantMap>
#include <QVector>
#include <QtQml/qqmlregistration.h>

#include "models/Notification.h"

namespace mw {

class Session;
class NotificationsService;

// Lists notifications for the currently logged-in user, newest first.
// Refreshes on session change and on NotificationsService::changed.
class NotificationsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("NotificationsListModel is provided via AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        KindRole,
        TitleRole,
        BodyRole,
        LinkIdRole,
        ReadRole,
        CreatedAtRole,
        CreatedAtDisplayRole,
    };

    explicit NotificationsListModel(Session* session, NotificationsService* svc,
                                    QObject* parent = nullptr);

    int rowCount(const QModelIndex& parent = QModelIndex()) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    Q_INVOKABLE QVariantMap get(int row) const;
    Q_INVOKABLE void refresh();

    // Helpers so QML can call the model directly; they forward to the service.
    Q_INVOKABLE void markRead(int id);
    Q_INVOKABLE void markAllRead();
    // Tells views that every row's time ("5 min ago") moved on, without
    // building rows again. A timer calls it once a minute.
    void refreshAges();

signals:
    void countChanged();

private:
    QVariant roleValue(const Notification& r, int role) const;

    Session*              m_session = nullptr;
    NotificationsService* m_svc     = nullptr;
    QVector<Notification> m_rows;
    QTimer*               m_ages    = nullptr;   // refreshAges() once a minute
};

} // namespace mw
