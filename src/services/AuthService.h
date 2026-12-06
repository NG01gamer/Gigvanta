#pragma once

#include <QObject>
#include <QVariantMap>
#include <QString>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Authentication service. All operations are Q_INVOKABLE so QML forms can call
// them directly. Results arrive as success / failure signals — the UI shows a
// toast on failure and navigates on success.
class AuthService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.<x>.")
public:
    static constexpr int kMaxBioLength = 1000;
    static constexpr int kMaxExperienceLength = 2000;
    static constexpr int kMaxSkillLength = 40;      // one skill
    static constexpr int kMaxLocationLength = 80;

    explicit AuthService(Session* session, QObject* parent = nullptr);

    // birthYear is required for workers (age eligibility); optional for employers.
    Q_INVOKABLE void registerUser(const QString& fullName, const QString& email,
                                  const QString& password, const QString& role,
                                  int birthYear = 0);
    Q_INVOKABLE void login(const QString& email, const QString& password);
    Q_INVOKABLE void logout();
    // Signs in to an account kept in this computer's offline database (one
    // made without a server, e.g. in MicroWork 1.0.0). Returns false, and
    // says nothing, when the email and password don't match one, and for
    // the demo accounts, which loginAsDemo opens.
    bool loginLocalAccount(const QString& email, const QString& password);

    // demoKey: "worker1" | "worker2" | "employer1" | "employer2"
    Q_INVOKABLE void loginAsDemo(const QString& demoKey);
    // The four demo accounts as [{ key, name, role }], named as they are now
    // (a demo user can rename themselves), for the sign-in page and the menu.
    Q_INVOKABLE QVariantList demoAccounts() const;

    // The signed-in user's account + profile:
    // { fullName, email, role, bio, skills, location, phone, birthYear,
    //   experience, memberSince }
    Q_INVOKABLE QVariantMap profile() const;
    // Accepts the same keys as profile() (except email/role/memberSince).
    Q_INVOKABLE bool updateProfile(const QVariantMap& fields);
    // The skills a comma-separated list saves as: trimmed, empty entries
    // dropped, repeats (ignoring case) kept once. Edit profile counts these.
    Q_INVOKABLE QStringList distinctSkills(const QString& text) const;

signals:
    void registerSucceeded(int userId);
    void registerFailed(QString reason);
    void loginSucceeded(int userId);
    void loginFailed(QString reason);
    void loggedOut();
    void profileUpdated();
    void profileFailed(QString reason);

private:
    bool checkPassword(const QString& email, const QString& password, int* id, QString* fullName,
                       QString* role) const;

    Session* m_session = nullptr;
};

} // namespace mw
