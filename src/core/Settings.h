#pragma once

#include <QObject>
#include <QSettings>
#include <QtQml/qqmlregistration.h>

namespace mw {

// Thin wrapper over QSettings, exposed to QML via AppContext.settings. Stores
// the theme, Reduce motion and the minimum age for new worker accounts (this device), and
// the signed-in worker's hidden categories (per account: see setAccount).
class Settings : public QObject
{
    Q_OBJECT
    QML_UNCREATABLE("Reached via AppContext.settings")
    QML_NAMED_ELEMENT(MwSettings)

    Q_PROPERTY(bool    dark              READ dark              WRITE setDark              NOTIFY darkChanged)
    Q_PROPERTY(bool    reduceMotion      READ reduceMotion      WRITE setReduceMotion      NOTIFY reduceMotionChanged)
    Q_PROPERTY(int     minAgeAllowed     READ minAgeAllowed     WRITE setMinAgeAllowed     NOTIFY minAgeAllowedChanged)
    Q_PROPERTY(QStringList prohibitedCategories
                                         READ prohibitedCategories
                                         WRITE setProhibitedCategories
                                         NOTIFY prohibitedCategoriesChanged)
    Q_PROPERTY(QString lastEmail         READ lastEmail         WRITE setLastEmail         NOTIFY lastEmailChanged)

public:
    // The minimum age to join as a worker can be set between these. Every job
    // is open from 15 at the youngest (JobsService), so a lower setting would
    // only let in workers who can never see a single job.
    static constexpr int kMinWorkerAgeLowest = 15;
    static constexpr int kMinWorkerAgeHighest = 21;

    explicit Settings(QObject* parent = nullptr);

    bool dark() const;
    void setDark(bool v);

    bool reduceMotion() const;
    void setReduceMotion(bool v);

    int minAgeAllowed() const;
    void setMinAgeAllowed(int v);

    QStringList prohibitedCategories() const;
    void setProhibitedCategories(const QStringList& v);

    QString lastEmail() const;
    void setLastEmail(const QString& v);

    Q_INVOKABLE void resetToDefaults();

    // The signed-in account (empty when signed out). Hidden categories are a
    // worker's own choice: kept per account, and none for employers.
    void setAccount(const QString& email, const QString& role);
    // What this computer keeps for an account (its hidden categories) moves
    // with a change of email, and goes with a deleted account.
    void moveAccount(const QString& oldEmail, const QString& newEmail);
    void forgetAccount(const QString& email);

signals:
    void darkChanged();
    void reduceMotionChanged();
    void minAgeAllowedChanged();
    void prohibitedCategoriesChanged();
    void lastEmailChanged();

private:
    QString prohibitedKey() const;
    static QString accountKey(const QString& email);

    QSettings m_s;
    QString m_account;   // hex of the lower-case email; "" when signed out
    bool m_worker = false;
};

} // namespace mw
