#pragma once

#include <QObject>
#include <QString>
#include <QtQml/qqmlregistration.h>

namespace mw {

// Session is the current-user state. Reached from QML as `App.session`; it is
// not a QML_SINGLETON itself. All exposed properties notify via a single
// `changed()` signal, kept coarse on purpose — login/logout flips every field
// at once.
class Session : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.<x>.")
    Q_PROPERTY(bool    loggedIn          READ loggedIn          NOTIFY changed)
    Q_PROPERTY(int     currentUserId     READ currentUserId     NOTIFY changed)
    Q_PROPERTY(QString currentUserName   READ currentUserName   NOTIFY changed)
    Q_PROPERTY(QString currentUserRole   READ currentUserRole   NOTIFY changed)
    Q_PROPERTY(QString currentUserEmail  READ currentUserEmail  NOTIFY changed)
    // The signed-in user's stored avatar colour, so their avatar matches
    // what other people see on posts and their profile.
    Q_PROPERTY(QString currentUserAvatarColor READ currentUserAvatarColor NOTIFY changed)
    // Signed in to one of the seeded demo accounts (sample data). Any other
    // account is a real one: online, or kept only on this computer (made
    // without a server, as in MicroWork 1.0). The demo accounts live in the
    // demo copy (gigvanta.db) only: an online account registered with a
    // demo address (the server allows it) has its own copy and is real.
    Q_PROPERTY(bool    demoAccount       READ demoAccount       NOTIFY changed)

public:
    explicit Session(QObject* parent = nullptr);

    void setCurrentUser(int id, const QString& name, const QString& email, const QString& role);
    void clear();

    bool    loggedIn() const         { return m_id > 0; }
    int     currentUserId() const    { return m_id; }
    QString currentUserName() const  { return m_name; }
    QString currentUserEmail() const { return m_email; }
    QString currentUserRole() const  { return m_role; }
    QString currentUserAvatarColor() const;
    bool    demoAccount() const;

    // One of the four seeded demo accounts (worker1@demo.cz, ...).
    static bool isDemoEmail(const QString& email);

signals:
    void changed();

private:
    int     m_id = 0;
    QString m_name;
    QString m_email;
    QString m_role;
};

} // namespace mw
