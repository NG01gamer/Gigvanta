#pragma once

#include <QObject>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// SavedJobsService toggles rows in the `saved_jobs` join table for the
// currently logged-in user.
class SavedJobsService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("SavedJobsService is provided via AppContext.")

public:
    explicit SavedJobsService(Session* session, QObject* parent = nullptr);

    Q_INVOKABLE void toggle(int jobId);
    Q_INVOKABLE bool isSaved(int jobId) const;

signals:
    void changed();

private:
    Session* m_session = nullptr;
};

} // namespace mw
