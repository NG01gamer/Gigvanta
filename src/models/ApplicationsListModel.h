#pragma once

#include "models/Application.h"

#include <QAbstractListModel>
#include <QByteArray>
#include <QHash>
#include <QString>
#include <QVariantMap>
#include <QVector>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;
class ApplicationsService;

// Read-only list model backed by SQL joins across applications/jobs/users.
// Role names are listed in docs/ARCHITECTURE.md ("Model roles"); QML binds by name.
class ApplicationsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("ApplicationsListModel instances are owned by AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

    Q_PROPERTY(int     jobFilter    READ jobFilter    WRITE setJobFilter    NOTIFY jobFilterChanged)
    Q_PROPERTY(QString statusFilter READ statusFilter WRITE setStatusFilter NOTIFY filterChanged)

public:
    enum Mode { Mine, ReceivedByMe, ForJob };
    Q_ENUM(Mode)

    enum Roles {
        IdRole = Qt::UserRole + 1,
        JobIdRole,
        JobTitleRole,
        WorkerIdRole,
        WorkerNameRole,
        EmployerIdRole,
        EmployerNameRole,
        CoverMessageRole,
        StatusRole,
        CreatedAtRole,
        CreatedAtDisplayRole,
        UpdatedAtRole,
        UpdatedAtDisplayRole,
        PaymentRole,
        PaymentDisplayRole,
        PaymentTypeRole,
        IsDemoRole,
        WorkerAvatarColorRole,
        EmployerAvatarColorRole,
        JobStatusRole,
        // Set by the employer on the website while the application is
        // pending: shortlisted, and since when (0 = not).
        ShortlistedRole,
        ShortlistedAtRole,
        WorkerConfirmedRole,
        CancelReasonRole,
        CancelledByRole
    };

    explicit ApplicationsListModel(Mode mode,
                                   Session* session,
                                   ApplicationsService* svc,
                                   QObject* parent = nullptr);

    // QAbstractListModel
    QHash<int, QByteArray> roleNames() const override;
    int      rowCount(const QModelIndex& parent = {}) const override;
    QVariant data(const QModelIndex& index, int role) const override;

    // Filters
    int     jobFilter() const    { return m_jobFilter; }
    void    setJobFilter(int id);
    QString statusFilter() const { return m_statusFilter; }
    void    setStatusFilter(const QString& s);

    Q_INVOKABLE void         refresh();
    Q_INVOKABLE QVariantMap  get(int row) const;

signals:
    void filterChanged();
    void jobFilterChanged();
    void countChanged();

private:
    Mode                 m_mode    = Mine;
    Session*             m_session = nullptr;
    ApplicationsService* m_svc     = nullptr;
    int                  m_jobFilter = 0;
    QString              m_statusFilter;    // "" means all
    QVector<Application> m_rows;
};

} // namespace mw
