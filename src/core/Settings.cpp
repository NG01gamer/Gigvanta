#include "core/Settings.h"

#include <QRegularExpression>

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

int Settings::minAgeAllowed() const
{
    return m_s.value(QStringLiteral("safety/minAge"), 15).toInt();
}

void Settings::setMinAgeAllowed(int v)
{
    if (v < 0) v = 0;
    if (v > 99) v = 99;
    if (minAgeAllowed() == v) return;
    m_s.setValue(QStringLiteral("safety/minAge"), v);
    emit minAgeAllowedChanged();
}

QStringList Settings::prohibitedCategories() const
{
    QStringList out = m_s.value(QStringLiteral("safety/prohibited"), QStringList{}).toStringList();
    // The category was renamed to the spec's name in schema v6.
    out.replaceInStrings(QRegularExpression(QStringLiteral("^Social media$")),
                         QStringLiteral("Social media management"));
    return out;
}

void Settings::setProhibitedCategories(const QStringList& v)
{
    if (prohibitedCategories() == v) return;
    m_s.setValue(QStringLiteral("safety/prohibited"), v);
    emit prohibitedCategoriesChanged();
}

bool Settings::privateProfile() const
{
    return m_s.value(QStringLiteral("privacy/privateProfile"), false).toBool();
}

void Settings::setPrivateProfile(bool v)
{
    if (privateProfile() == v) return;
    m_s.setValue(QStringLiteral("privacy/privateProfile"), v);
    emit privateProfileChanged();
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
    m_s.remove(QStringLiteral("safety/minAge"));
    m_s.remove(QStringLiteral("safety/prohibited"));
    m_s.remove(QStringLiteral("privacy/privateProfile"));
    emit darkChanged();
    emit minAgeAllowedChanged();
    emit prohibitedCategoriesChanged();
    emit privateProfileChanged();
}

} // namespace mw
