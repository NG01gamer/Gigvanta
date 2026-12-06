#include "core/Settings.h"

#include <algorithm>

namespace mw {

Settings::Settings(QObject* parent)
    : QObject(parent)
    // Uses the application's organisation/name (set in main), so tests that
    // rename the app get their own settings store.
    , m_s()
{}

bool Settings::dark() const { return m_s.value(QStringLiteral("ui/dark"), true).toBool(); }

void Settings::setDark(bool v)
{
    if (dark() == v) return;
    m_s.setValue(QStringLiteral("ui/dark"), v);
    emit darkChanged();
}

bool Settings::reduceMotion() const
{
    return m_s.value(QStringLiteral("ui/reduceMotion"), false).toBool();
}

void Settings::setReduceMotion(bool v)
{
    if (reduceMotion() == v) return;
    m_s.setValue(QStringLiteral("ui/reduceMotion"), v);
    emit reduceMotionChanged();
}

int Settings::minAgeAllowed() const
{
    return qBound(kMinWorkerAgeLowest, m_s.value(QStringLiteral("safety/minAge"), 15).toInt(), kMinWorkerAgeHighest);
}

void Settings::setMinAgeAllowed(int v)
{
    v = qBound(kMinWorkerAgeLowest, v, kMinWorkerAgeHighest);
    if (minAgeAllowed() == v) return;
    m_s.setValue(QStringLiteral("safety/minAge"), v);
    emit minAgeAllowedChanged();
}

QString Settings::prohibitedKey() const
{
    return m_account.isEmpty() ? QString() : QStringLiteral("safety/prohibited/") + m_account;
}

QString Settings::accountKey(const QString& email)
{
    return email.trimmed().isEmpty() ? QString()
                                     : QString::fromLatin1(email.trimmed().toLower().toUtf8().toHex());
}

void Settings::moveAccount(const QString& oldEmail, const QString& newEmail)
{
    const QString from = QStringLiteral("safety/prohibited/") + accountKey(oldEmail);
    const QString to = QStringLiteral("safety/prohibited/") + accountKey(newEmail);
    if (accountKey(oldEmail).isEmpty() || accountKey(newEmail).isEmpty() || from == to || !m_s.contains(from)) return;
    m_s.setValue(to, m_s.value(from));
    m_s.remove(from);
}

void Settings::forgetAccount(const QString& email)
{
    if (accountKey(email).isEmpty()) return;
    m_s.remove(QStringLiteral("safety/prohibited/") + accountKey(email));
}

void Settings::setAccount(const QString& email, const QString& role)
{
    const QString account = accountKey(email);
    const bool worker = role == QLatin1String("worker");
    if (account == m_account && worker == m_worker) return;
    m_account = account;
    m_worker = worker;
    // Before 1.0.1 the list was one per device; it goes to the first worker
    // who signs in after the upgrade (the person who most likely chose it).
    const QString legacy = QStringLiteral("safety/prohibited");
    if (m_worker && !m_account.isEmpty() && m_s.contains(legacy)) {
        // The accounts' lists sit under the old key, and QSettings::remove
        // takes a key's sub-keys with it: keep them aside while it goes.
        m_s.beginGroup(legacy);
        QList<QPair<QString, QVariant>> lists;
        for (const QString& k : m_s.childKeys()) lists.append({ k, m_s.value(k) });
        m_s.endGroup();
        const QStringList old = m_s.value(legacy).toStringList();
        m_s.remove(legacy);
        for (const auto& [k, v] : lists) m_s.setValue(legacy + QLatin1Char('/') + k, v);
        // Hidden stays hidden: added to a list the account already has here.
        QStringList mine = m_s.value(prohibitedKey(), QStringList{}).toStringList();
        for (const QString& c : old)
            if (!mine.contains(c)) mine << c;
        m_s.setValue(prohibitedKey(), mine);
    }
    emit prohibitedCategoriesChanged();
}

QStringList Settings::prohibitedCategories() const
{
    if (!m_worker || m_account.isEmpty()) return {};
    QStringList out = m_s.value(prohibitedKey(), QStringList{}).toStringList();
    // The category was renamed to the spec's name in schema v6.
    std::replace(out.begin(), out.end(), QStringLiteral("Social media"),
                 QStringLiteral("Social media management"));
    return out;
}

void Settings::setProhibitedCategories(const QStringList& v)
{
    if (!m_worker || m_account.isEmpty() || prohibitedCategories() == v) return;
    m_s.setValue(prohibitedKey(), v);
    emit prohibitedCategoriesChanged();
}

QString Settings::lastEmail() const
{
    return m_s.value(QStringLiteral("session/lastEmail")).toString();
}

void Settings::setLastEmail(const QString& v)
{
    if (lastEmail() == v) return;
    m_s.setValue(QStringLiteral("session/lastEmail"), v);
    emit lastEmailChanged();
}

void Settings::resetToDefaults()
{
    // Preferences only. The same QSettings store also holds the online
    // session (online/*) and the last-used email, which must survive.
    m_s.remove(QStringLiteral("ui/dark"));
    m_s.remove(QStringLiteral("ui/reduceMotion"));
    m_s.remove(QStringLiteral("safety/minAge"));
    if (!m_account.isEmpty()) m_s.remove(prohibitedKey());   // this account's only
    m_s.remove(QStringLiteral("privacy/privateProfile"));   // unused since v6; tidy old stores
    emit darkChanged();
    emit reduceMotionChanged();
    emit minAgeAllowedChanged();
    emit prohibitedCategoriesChanged();
}

} // namespace mw
