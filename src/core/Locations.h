#pragma once

#include <QString>
#include <QStringList>
#include <QVariantList>

namespace mw::locations {

// Where a job can be, as stored on jobs.location and checked by the server
// (jobs_location_canonical): Praha 1..10, the places outside Prague (13
// cities, then "Jinde v ČR" for anywhere else in Czechia) and "Online", in
// the order every list shows them. Stored in Czech as they read, so older
// copies of the app show them as they are. Rows from before the rule may
// hold other text; they are shown and kept as they are.
inline const QString kOnline = QStringLiteral("Online");
inline const QString kElsewhere = QStringLiteral("Jinde v ČR");

// Find work's options for a whole area (the website's loc=prague and
// loc=outside): any Praha N, or any place outside Prague.
inline const QString kPragueArea = QStringLiteral("prague");
inline const QString kOutsideArea = QStringLiteral("outside");

const QStringList& prague();
const QStringList& outsidePrague();   // the cities, then kElsewhere
const QStringList& all();             // prague(), outsidePrague(), kOnline

// How a stored location reads in the app: as stored, except "Jinde v ČR"
// ("Elsewhere in Czechia"). Unknown text is shown as it is.
QString label(const QString& stored);
// The same for a Find work choice, which may also be an area or "" (any).
QString filterLabel(const QString& choice);

// Whether a job at `stored` matches the Find work choice: "" is any place,
// an area any place in it, anything else that place alone.
bool matches(const QString& choice, const QString& stored);

// The options as { text, value, group } for a combo box: Post a job's
// places, and Find work's ("Any location" and the areas as well). group is
// "Prague", "Outside Prague" or "Online" ("" for "Any location").
QVariantList choices();
QVariantList filterChoices();

} // namespace mw::locations
