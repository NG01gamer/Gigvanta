#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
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
    static constexpr int kMaxCoverMessageLength = 2000;
    // Hours an employer can confirm for one hourly job (the server's limit).
    static constexpr int kMaxHoursWorked = 1000;
    // The longest reason kept with cancelled work (the server's limit).
    static constexpr int kMaxCancelReasonLength = 150;

    explicit ApplicationsService(Session* session, QObject* parent = nullptr);

    // True when the application was saved; otherwise applicationFailed(reason).
    Q_INVOKABLE bool apply(int jobId, const QString& coverMessage);
    Q_INVOKABLE void withdraw(int applicationId);
    Q_INVOKABLE void acceptApplication(int applicationId);
    Q_INVOKABLE void rejectApplication(int applicationId);
    Q_INVOKABLE void markInProgress(int applicationId);
    // An hourly job needs the hours worked (> 0): its payment is the rate
    // times the hours. A fixed-price job ignores them.
    Q_INVOKABLE void markCompleted(int applicationId, double hoursWorked = 0);
    // Either side cancels work under way (in_progress -> cancelled), with an
    // optional reason the other side is told. No payment, no reviews; final.
    Q_INVOKABLE void cancelWork(int applicationId, const QString& reason);
    // The worker says a completed job really happened: only then may the
    // employer review them. Online it goes to the server (rpc/confirm_completed).
    Q_INVOKABLE void confirmCompleted(int applicationId);
    Q_INVOKABLE bool confirmedByWorker(int applicationId) const;
    // True while the job's first day is after today (Prague): no work starts
    // or is completed before it. firstDayText() is that day, written out.
    Q_INVOKABLE bool startsLater(int applicationId) const;
    Q_INVOKABLE QString firstDayText(int applicationId) const;
    // Sets worker_confirmed_at here (kept if set) and marks the two's reviews
    // of the job; for OnlineService once the server agreed.
    static bool markConfirmed(int applicationId);
    // What the employer's Reject / Confirm completion dialog shows:
    // { jobTitle, workerName, paymentType, payment, paymentDisplay }.
    Q_INVOKABLE QVariantMap applicationSummary(int applicationId) const;
    // "1 050 Kč" for an amount, as the dialog's running total.
    Q_INVOKABLE QString formatMoney(double amount) const;
    Q_INVOKABLE QString formatMoneyShort(double amount) const;
    // True while the worker has a live application for the job (anything but
    // withdrawn: a withdrawn application can be sent again with apply()).
    Q_INVOKABLE bool hasApplied(int jobId) const;
    // Status of the signed-in worker's application to this job ("pending",
    // "accepted", "in_progress", "completed", "cancelled" or "rejected"; withdrawn ones
    // don't count), or "" when there is none.
    Q_INVOKABLE QString myApplicationStatus(int jobId) const;

    // Spec §9 workflow (same rules as the server's applications_guard):
    //   employer: pending -> accepted | rejected, accepted -> in_progress |
    //             rejected, in_progress -> completed | cancelled (cancelWork)
    //   worker:   pending | accepted -> withdrawn, in_progress -> cancelled
    // Starting and completing wait for the job's first day.
    // Anything else emits applicationFailed(reason) and changes nothing.
    // Repeating the current status (a double click) is a silent no-op, so
    // markCompleted never records a second transaction.

    // The current user's accepted / in-progress applications, as worker or
    // employer: [{ id, jobId, jobTitle, otherUserId, otherName,
    // otherAvatarColor, status, paymentDisplay, paymentType, isDemo }],
    // in-progress first.
    Q_INVOKABLE QVariantList upcomingJobs() const;
    // From transactions, amounts in CZK. Worker: { total, totalDisplay,
    // thisMonth, thisMonthDisplay, completedCount, currency }; employer: the
    // same with spent / spentDisplay instead of total / totalDisplay.
    Q_INVOKABLE QVariantMap earningsSummary() const;
    // The same transactions per calendar month, oldest first, ending with
    // the current month: [{ label ("Jul"), amount }], `months` entries.
    Q_INVOKABLE QVariantList earningsByMonth(int months = 6) const;
    // The signed-in worker's own applications counted by status, whatever
    // the My applications tab shows: { total, pending, accepted,
    // in_progress, completed, rejected, withdrawn, cancelled }.
    Q_INVOKABLE QVariantMap applicationCounts() const;

signals:
    void applicationsChanged();
    void applicationCreated(int id);
    void applicationFailed(QString reason);

private:
    // Applies one workflow step; returns true when the status changed.
    bool changeStatus(int applicationId, const QString& to, double hours = 0);

    Session* m_session = nullptr;
};

} // namespace mw
