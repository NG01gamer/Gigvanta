#pragma once

#include <QAbstractListModel>
#include <QVariantMap>
#include <QVector>
#include <QtQml/qqmlregistration.h>

#include "models/Job.h"

namespace mw {

class Session;
class SavedJobsService;

// Lists the currently logged-in user's saved jobs, joined with jobs + users
// so the UI can reuse JobCard — the role set matches JobsListModel's exactly,
// and savedByMe is always true for every row.
class SavedJobsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("SavedJobsListModel is provided via AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        TitleRole,
        DescriptionRole,
        EmployerIdRole,
        EmployerNameRole,
        EmployerAvatarColorRole,
        CategoryRole,
        LocationRole,
        PaymentTypeRole,
        PaymentRole,
        PaymentDisplayRole,
        DurationRole,
        RemoteRole,
        SkillsRole,
        EmployerRatingRole,
        SavedByMeRole,
        CreatedAtRole,
        CreatedAtDisplayRole,
        MinAgeRole,
        DurationKindRole,
        ExperienceLevelRole,
        StatusRole,
        EmployerVerificationRole,   // fmt::verificationKind
        EmployerCompanyNameRole,
    };

    explicit SavedJobsListModel(Session* session, SavedJobsService* svc,
                                QObject* parent = nullptr);

    int rowCount(const QModelIndex& parent = QModelIndex()) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    Q_INVOKABLE QVariantMap get(int row) const;
    Q_INVOKABLE void refresh();

signals:
    void countChanged();

private:
    QVariant roleValue(const Job& r, int role) const;

    Session*          m_session = nullptr;
    SavedJobsService* m_svc     = nullptr;
    QVector<Job>      m_rows;
};

} // namespace mw
