#pragma once

#include <QAbstractListModel>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantMap>
#include <QVector>
#include <QtQml/qqmlregistration.h>

#include "models/Job.h"

namespace mw {

class Session;
class JobsService;

// QAbstractListModel that renders rows of `jobs` (optionally joined with
// users / reviews / saved_jobs). Four modes drive which SQL query runs on
// refresh(). Filter properties only have effect in AllOpen / Filtered mode.
class JobsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("JobsListModel is provided via AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

    Q_PROPERTY(QString searchTerm READ searchTerm WRITE setSearchTerm NOTIFY filterChanged)
    Q_PROPERTY(QString category   READ category   WRITE setCategory   NOTIFY filterChanged)
    // "" = any; a stored place ("Praha 2", "Brno", "Online"), or a whole
    // area: "prague" (any Praha N) or "outside" (any place outside Prague).
    Q_PROPERTY(QString location   READ location   WRITE setLocation   NOTIFY filterChanged)
    Q_PROPERTY(double  minPayment READ minPayment WRITE setMinPayment NOTIFY filterChanged)
    Q_PROPERTY(bool    remoteOnly READ remoteOnly WRITE setRemoteOnly NOTIFY filterChanged)
    // "" = any; otherwise "hours" | "day" | "days" | "ongoing".
    Q_PROPERTY(QString durationKind    READ durationKind    WRITE setDurationKind    NOTIFY filterChanged)
    // "" = any; otherwise "none" | "some" | "experienced".
    Q_PROPERTY(QString experienceLevel READ experienceLevel WRITE setExperienceLevel NOTIFY filterChanged)
    // "" = any; otherwise "hourly" | "fixed". minPayment applies only when a
    // pay type is chosen (hourly rates and fixed totals aren't comparable).
    Q_PROPERTY(QString paymentType     READ paymentType     WRITE setPaymentType     NOTIFY filterChanged)
    // "newest" (default) | "payHigh" | "payLow"; anything else sorts as
    // "newest". AllOpen / Filtered only. See sortClause() in the .cpp for
    // how pay ordering treats hourly rates vs fixed prices.
    Q_PROPERTY(QString sortOrder       READ sortOrder       WRITE setSortOrder       NOTIFY filterChanged)
    // When the work is: any of "weekend", "afterschool", "summer"; each one
    // narrows (utils/Schedule.h, matchesWhen). Jobs without a schedule never
    // match. Empty = any.
    Q_PROPERTY(QStringList when        READ when            WRITE setWhen            NOTIFY filterChanged)
    // How many rows a paged list (Find work) shows: pageSize to start with,
    // one page more for each showMore(), and back to one page when a filter,
    // the search or the sort changes. The model itself always holds every
    // matching row; a page shows the first shownLimit through a
    // FirstRowsModel, so it builds a card for those alone.
    Q_PROPERTY(int pageSize   READ pageSize   CONSTANT)
    Q_PROPERTY(int shownLimit READ shownLimit NOTIFY shownLimitChanged)

public:
    enum Mode { AllOpen, MyPosted, Recommended, Filtered };
    Q_ENUM(Mode)

    enum Roles {
        IdRole = Qt::UserRole + 1,
        TitleRole,
        DescriptionRole,
        EmployerIdRole,
        EmployerNameRole,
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
        IsDemoRole,     // seeded demonstration listing ("(Demo) " description)
        EmployerAvatarColorRole,
        EmployerVerificationRole,   // fmt::verificationKind
        EmployerCompanyNameRole,
        // When the work is (all empty without a schedule): the kind, dates
        // 'YYYY-MM-DD', weekdays (ISO numbers), times 'HH:MM', and the line
        // the job card and page show ("Every Saturday, 9:00–13:00").
        ScheduleKindRole,
        StartDateRole,
        EndDateRole,
        WeekdaysRole,
        StartTimeRole,
        EndTimeRole,
        ScheduleTextRole,
        ReviewStateRole,    // "pending" | "declined" | "approved"
        ReviewReasonRole,
        YouthReviewRole,    // held whoever posts it: under 18, schedule details in own words
    };

    explicit JobsListModel(Mode mode, Session* session, JobsService* svc,
                           QObject* parent = nullptr);

    static constexpr int kPageSize = 20;

    int rowCount(const QModelIndex& parent = QModelIndex()) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    QString searchTerm() const { return m_searchTerm; }
    QString category()   const { return m_category; }
    QString location()   const { return m_location; }
    double  minPayment() const { return m_minPayment; }
    bool    remoteOnly() const { return m_remoteOnly; }
    QString durationKind()    const { return m_durationKind; }
    QString experienceLevel() const { return m_experienceLevel; }
    QString paymentType()     const { return m_paymentType; }
    QString sortOrder()       const { return m_sortOrder; }
    QStringList when()        const { return m_when; }
    int pageSize()   const { return kPageSize; }
    int shownLimit() const { return m_shownLimit; }

    void setSearchTerm(const QString& v);
    void setCategory(const QString& v);
    void setLocation(const QString& v);
    void setMinPayment(double v);
    void setRemoteOnly(bool v);
    void setDurationKind(const QString& v);
    void setExperienceLevel(const QString& v);
    void setPaymentType(const QString& v);
    void setSortOrder(const QString& v);
    void setWhen(const QStringList& v);

    Q_INVOKABLE QVariantMap get(int row) const;
    Q_INVOKABLE void refresh();
    // Clears every filter (search, category, location, job and pay), in one
    // refresh. The sort order stays: it is a preference, not a filter.
    Q_INVOKABLE void resetFilters();
    // One page more of a paged list (see shownLimit).
    Q_INVOKABLE void showMore();
    // Rows per category name, over every row (Home's open jobs per category).
    Q_INVOKABLE QVariantMap countByCategory() const;
    // Tells views that every row's age ("5 min ago") moved on, without
    // building rows again. A timer calls it once a minute; so does a refresh
    // that found the rows unchanged.
    void refreshAges();

signals:
    void filterChanged();
    void countChanged();
    void shownLimitChanged();

private:
    QVariant roleValue(const Job& r, int role) const;
    void clearFilterFields();
    // Refreshes for a changed filter, starting the list again from one page.
    void applyFilters();

    Mode         m_mode    = AllOpen;
    Session*     m_session = nullptr;
    JobsService* m_svc     = nullptr;
    int          m_userId  = 0;   // whose filters these are

    QString m_searchTerm;
    QString m_category;
    QString m_location;
    double  m_minPayment = 0.0;
    bool    m_remoteOnly = false;
    QString m_durationKind;
    QString m_experienceLevel;
    QString m_paymentType;
    QString m_sortOrder = QStringLiteral("newest");
    QStringList m_when;
    int     m_shownLimit = kPageSize;

    QVector<Job> m_rows;
    QTimer* m_ages = nullptr;   // refreshAges() once a minute
};

} // namespace mw
