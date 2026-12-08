#include "core/Locations.h"

#include <QCoreApplication>
#include <QVariantMap>

namespace mw::locations {

namespace {

QString tr(const char* text)
{
    return QCoreApplication::translate("Locations", text);
}

QString groupOf(const QString& stored)
{
    if (prague().contains(stored)) return tr("Prague");
    if (outsidePrague().contains(stored)) return tr("Outside Prague");
    if (stored == kOnline) return tr("Online");
    return QString();
}

QVariantMap option(const QString& text, const QString& value, const QString& group)
{
    return { { QStringLiteral("text"), text }, { QStringLiteral("value"), value },
             { QStringLiteral("group"), group } };
}

} // namespace

const QStringList& prague()
{
    static const QStringList v = [] {
        QStringList out;
        for (int i = 1; i <= 10; ++i) out << QStringLiteral("Praha %1").arg(i);
        return out;
    }();
    return v;
}

const QStringList& outsidePrague()
{
    static const QStringList v{
        QStringLiteral("Brno"), QStringLiteral("Ostrava"), QStringLiteral("Plzeň"),
        QStringLiteral("Liberec"), QStringLiteral("Olomouc"), QStringLiteral("České Budějovice"),
        QStringLiteral("Hradec Králové"), QStringLiteral("Ústí nad Labem"), QStringLiteral("Pardubice"),
        QStringLiteral("Zlín"), QStringLiteral("Jihlava"), QStringLiteral("Karlovy Vary"),
        QStringLiteral("Kladno"), kElsewhere,
    };
    return v;
}

const QStringList& all()
{
    static const QStringList v = prague() + outsidePrague() + QStringList{ kOnline };
    return v;
}

QString label(const QString& stored)
{
    if (stored == kElsewhere) return tr("Elsewhere in Czechia");
    if (stored == kOnline) return tr("Online");
    return stored;
}

QString filterLabel(const QString& choice)
{
    if (choice == kPragueArea) return tr("All of Prague");
    if (choice == kOutsideArea) return tr("Anywhere outside Prague");
    return label(choice);
}

bool matches(const QString& choice, const QString& stored)
{
    if (choice.isEmpty()) return true;
    if (choice == kPragueArea) return prague().contains(stored);
    if (choice == kOutsideArea) return outsidePrague().contains(stored);
    return stored == choice;
}

QVariantList choices()
{
    QVariantList out;
    for (const QString& place : all()) out << option(label(place), place, groupOf(place));
    return out;
}

QVariantList filterChoices()
{
    QVariantList out{ option(tr("Any location"), QString(), QString()) };
    for (const QString& place : all()) {
        if (place == prague().first())
            out << option(filterLabel(kPragueArea), kPragueArea, groupOf(place));
        if (place == outsidePrague().first())
            out << option(filterLabel(kOutsideArea), kOutsideArea, groupOf(place));
        out << option(label(place), place, groupOf(place));
    }
    return out;
}

} // namespace mw::locations
