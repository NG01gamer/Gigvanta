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
    explicit JobsService(Session* session, QObject* parent = nullptr);

    // Creates a new job owned by the currently-logged-in employer.
    // `fields` keys: title, description, category, location, paymentType,
    // payment, duration, remote, skills (QStringList or comma-string).
    // Returns the new job id on success, or -1 on failure (jobFailed emitted).
    Q_INVOKABLE int createJob(const QVariantMap& fields);

    // Updates allowed columns on an existing job. Only the employer who
    // owns the row may update it.
    Q_INVOKABLE void updateJob(int jobId, const QVariantMap& fields);

    // Deletes a job. Only the owning employer may delete.
    Q_INVOKABLE void deleteJob(int jobId);

    // Returns a QVariantMap row (keys documented in AGENT_BRIEF §6) or an
    // empty map if the id is unknown.
    Q_INVOKABLE QVariantMap jobById(int id) const;

    // Average rating (1..5) for reviews whose target_id equals the given user
    // id. Returns 0 if the user has no reviews yet.
    Q_INVOKABLE double employerRating(int employerId) const;

signals:
    void jobsChanged();
    void jobCreated(int jobId);
    void jobFailed(QString reason);

private:
    Session* m_session = nullptr;
};

} // namespace mw
