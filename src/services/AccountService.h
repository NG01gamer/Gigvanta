#pragma once

#include <QObject>
#include <QString>
#include <QUrl>
#include <QtQml/qqmlregistration.h>

namespace mw {

class OnlineService;
class Session;

// The signed-in person's own account: change the password or email,
// download their data, delete the account (Settings), and reset a
// forgotten password (Sign in page).
//
// An online account does each on the server (OnlineService); an account
// kept only on this computer (made without a server, as in MicroWork) does
// the same in the local database. The demo accounts are sample data and
// have none of these. Every call ends in exactly one done(action, message)
// or failed(action, reason); action is "password", "email", "export",
// "delete", "resetSent" or "reset".
class AccountService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.account.")
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)

public:
    AccountService(Session* session, OnlineService* online, QObject* parent = nullptr);

    bool busy() const { return m_busy; }

    Q_INVOKABLE void changePassword(const QString& current, const QString& next);
    Q_INVOKABLE void changeEmail(const QString& email, const QString& password);
    // Deletes the account and what it holds (the server's retention rules
    // in docs/ONLINE_DESIGN.md), after checking the password, and signs out.
    Q_INVOKABLE void deleteAccount(const QString& password);
    // Writes everything kept about the account to `file` as JSON.
    Q_INVOKABLE void exportData(const QUrl& file);
    // Where Download my data saves: Downloads/gigvanta-data-<date>.json
    // (Documents or the home folder without one), never over an earlier one.
    Q_INVOKABLE QUrl suggestedExportFile() const;
    // Online accounts only: an email with a code, then the new password.
    Q_INVOKABLE void sendPasswordReset(const QString& email);
    Q_INVOKABLE void resetPassword(const QString& email, const QString& code, const QString& next);

    // The JSON exportData writes for an account kept on this computer.
    QByteArray localExport() const;

signals:
    void busyChanged();
    void done(QString action, QString message);
    void failed(QString action, QString reason);

private:
    bool online() const;
    // False (having said why) for a demo account or when no one is signed in.
    bool checkManageable(const QString& action);
    bool localPasswordMatches(const QString& password) const;
    void setBusy(bool on);
    void finish(const QString& action, bool ok, const QString& message);

    Session* m_session = nullptr;
    OnlineService* m_online = nullptr;
    bool m_busy = false;
};

} // namespace mw
