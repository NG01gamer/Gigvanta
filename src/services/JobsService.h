#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// JobsService — CRUD for the `jobs` table. All methods are Q_INVOKABLE so
// QML can call them directly. Errors are logged with qWarning() and surfaced
// through `jobFailed(reason)`. On any successful mutation the service emits
// `jobsChanged()` so bound list models can refresh.
class JobsService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("JobsService is provided via AppContext (App.jobs).")

public:
    static constexpr int kMaxTitleLength = 120;
    static constexpr int kMaxDescriptionLength = 5000;
    // The server's limits (jobs_duration_check, jobs_skills_check,
    // jobs_location_check): a job over them is refused when it syncs.
    static constexpr int kMaxDurationLength = 100;
    static constexpr int kMaxSkillsLength = 1000;
    static constexpr int kMaxLocationLength = 200;

    explicit JobsService(Session* session, QObject* parent = nullptr);

    // Creates a new job owned by the currently-logged-in employer.
    // `fields` keys: title, description, category, location, paymentType,
    // payment, duration, remote, skills (QStringList or comma-string), minAge,
    // status ("open" | "draft"), durationKind ("hours" | "day" | "days" |
    // "ongoing", default "hours"), experienceLevel ("none" | "some" |
    // "experienced", default "none").
    // Returns the new job id on success, or -1 on failure (jobFailed emitted).
    Q_INVOKABLE int createJob(const QVariantMap& fields);

    // Updates allowed columns on an existing job (same keys and rules as
    // createJob). Only the employer who owns the row may update it.
    Q_INVOKABLE void updateJob(int jobId, const QVariantMap& fields);

    // What saving `fields` on the owner's job would do to people who applied,
    // so Edit job can say so before Save: underAge (applications that would
    // close because the new minimum age excludes their worker; underAgeAccepted
    // of them were accepted, whose places are cancelled) and payLocked
    // (someone is accepted or working and keeps their place after this
    // save, so the pay can only go up).
    Q_INVOKABLE QVariantMap editWarnings(int jobId, const QVariantMap& fields) const;

    // Deletes a job. Only the owning employer may delete, and only while no
    // application is in progress or completed and no review exists (reviews
    // would go with it); otherwise emits jobFailed and the job stays.
    Q_INVOKABLE void deleteJob(int jobId);
    // Each problem with a new job's fields by key ("title", "duration", ...),
    // so the form can mark every field that needs fixing; empty when valid.
    Q_INVOKABLE QVariantMap fieldErrors(const QVariantMap& fields) const;

    // Owner only: "open" | "closed" | "draft". Returns false (and emits
    // jobFailed) otherwise.
    Q_INVOKABLE bool setJobStatus(int jobId, const QString& status);

    // Returns a QVariantMap row (keys as in docs/ARCHITECTURE.md "Model roles", plus
    // durationKind, experienceLevel and unavailable=false), an empty map if
    // the id is unknown, or { id, unavailable: true } when the current user
    // may not see it (age limit, blocked either way, reported, auto-hidden,
    // someone else's draft). The owner always sees their job; an applicant
    // keeps seeing a job they applied to unless blocked.
    Q_INVOKABLE QVariantMap jobById(int id) const;

    // The rule jobById applies, for other services (e.g. saving a job).
    static bool visibleTo(int jobId, int viewerId, const QString& viewerRole);

    // Where a job can be (core/Locations.h), for Post a job and Find work:
    // { text, value, group } in the order the lists show them. Find work's
    // also has "Any location" ("") and the areas "prague" and "outside",
    // which JobsListModel::location takes as well.
    Q_INVOKABLE QVariantList locationChoices() const;
    Q_INVOKABLE QVariantList locationFilterChoices() const;
    // How a stored location, or a Find work choice, reads in the app.
    Q_INVOKABLE QString locationLabel(const QString& stored) const;
    Q_INVOKABLE QString locationFilterLabel(const QString& choice) const;

    // Average rating (1..5) for reviews whose target_id equals the given user
    // id. Returns 0 if the user has no reviews yet.
    Q_INVOKABLE double employerRating(int employerId) const;

signals:
    void jobsChanged();
    void jobCreated(int jobId);
    void jobFailed(QString reason);

private:
    static QString publishedAtSql();
    Session* m_session = nullptr;
};

} // namespace mw
