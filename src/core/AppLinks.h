#pragma once

// App links: gigvanta://job/<uuid> and gigvanta://profile/<uuid>.
//
// Links shared before the app was renamed use the microwork:// scheme. They
// keep working everywhere a link is read (app, launcher, Windows registry,
// macOS Info.plist); links the app makes always use gigvanta://.
//
// Header-only so the launcher (which doesn't link the app's sources) and the
// app read links by exactly the same rules.

#include <QRegularExpression>
#include <QString>
#include <QStringView>

namespace mw::links {

inline const QString kScheme = QStringLiteral("gigvanta");
inline const QString kLegacyScheme = QStringLiteral("microwork");

// True for "gigvanta" or "microwork", any letter case.
inline bool isAppScheme(QStringView scheme)
{
    return scheme.compare(kScheme, Qt::CaseInsensitive) == 0
        || scheme.compare(kLegacyScheme, Qt::CaseInsensitive) == 0;
}

// True when text starts with "gigvanta:" or "microwork:" (any case). Used to
// spot a command line that was started for a link, valid or not.
inline bool startsWithAppScheme(const QString& text)
{
    return text.startsWith(kScheme + QLatin1Char(':'), Qt::CaseInsensitive)
        || text.startsWith(kLegacyScheme + QLatin1Char(':'), Qt::CaseInsensitive);
}

// Matches a whole, valid link. captured(1) is "job" or "profile" (as
// written), captured(2) the uuid. Nothing else is accepted: no query, no
// fragment, no leading or trailing space.
inline QRegularExpressionMatch match(const QString& text)
{
    static const QRegularExpression rx(
        QStringLiteral("^(?:gigvanta|microwork)://(job|profile)/([0-9a-fA-F-]{36})/?$"),
        QRegularExpression::CaseInsensitiveOption);
    return rx.match(text);
}

inline bool isValid(const QString& text) { return match(text).hasMatch(); }

// The same link in the current scheme, e.g. microwork://job/<id> ->
// gigvanta://job/<id>. Empty for an invalid link.
inline QString normalized(const QString& text)
{
    const auto m = match(text);
    if (!m.hasMatch()) return {};
    return kScheme + QStringLiteral("://") + m.captured(1).toLower() + QLatin1Char('/') + m.captured(2).toLower();
}

} // namespace mw::links
