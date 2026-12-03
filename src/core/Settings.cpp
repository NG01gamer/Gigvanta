#include "core/Settings.h"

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
    return m_s.value(QStringLiteral("safety/prohibited"), QStringList{}).toStringList();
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
    m_s.clear();
    emit darkChanged();
    emit minAgeAllowedChanged();
    emit prohibitedCategoriesChanged();
    emit privateProfileChanged();
    emit lastEmailChanged();
}

} // namespace mw
