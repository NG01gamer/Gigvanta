#pragma once

#include <QObject>
#include <QString>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Business logic for the applications table. All mutating calls:
//   - validate the Session (must be logged in; must hold the right role),
//   - use prepared statements,
//   - emit applicationsChanged() so bound models refresh,
//   - push a Notification to the other party via AppContext::instance().
class ApplicationsService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("ApplicationsService is owned by AppContext; reach it via App.applications.")

public:
    explicit ApplicationsService(Session* session, QObject* parent = nullptr);

    Q_INVOKABLE void apply(int jobId, const QString& coverMessage);
    Q_INVOKABLE void withdraw(int applicationId);
    Q_INVOKABLE void acceptApplication(int applicationId);
    Q_INVOKABLE void rejectApplication(int applicationId);
    Q_INVOKABLE void markInProgress(int applicationId);
    Q_INVOKABLE void markCompleted(int applicationId);
    Q_INVOKABLE bool hasApplied(int jobId) const;

signals:
    void applicationsChanged();
    void applicationCreated(int id);
    void applicationFailed(QString reason);

private:
    Session* m_session = nullptr;
};

} // namespace mw
