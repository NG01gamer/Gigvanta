#pragma once

#include <QDate>
#include <QList>
#include <QString>
#include <QStringList>
#include <QTime>
#include <QVariantMap>

// When the work is: a job's schedule and the rules around it, as the
// website has them (website/js/core/schedule.js and scheduleText.js).
//
// Dates are days on Prague's calendar, whatever this computer's time zone.
namespace mw::schedule {

// The four kinds, in the order the form offers them.
inline const QStringList kKinds{ QStringLiteral("once"), QStringLiteral("dates"), QStringLiteral("weekly"),
                                 QStringLiteral("flexible") };

struct Schedule
{
    QString kind;              // "once" | "dates" | "weekly" | "flexible"; empty: no schedule
    QDate start, end;          // invalid when not set
    QList<int> weekdays;       // ISO (1 = Monday), sorted, each once
    QTime startTime, endTime;  // invalid when not set

    bool isEmpty() const { return kind.isEmpty(); }
    bool hasTimes() const { return startTime.isValid() && endTime.isValid(); }
};

// A schedule from a job row: the server's keys (schedule_kind, start_date,
// end_date, weekdays, start_time, end_time) or the app's (scheduleKind,
// startDate, ...). Dates 'YYYY-MM-DD'; times 'HH:MM' or 'HH:MM:SS';
// weekdays a list of numbers or text like "1,3,5". An unknown kind is no
// schedule.
Schedule fromRow(const QVariantMap& row);

// The six job columns as they are stored and sent: null for what isn't set
// or what the kind doesn't use; dates 'YYYY-MM-DD', times 'HH:MM:SS',
// weekdays "1,3,5". Keyed by column name.
QVariantMap toColumns(const Schedule& s);

// The schedule as one line, in English ("en") or Czech ("cs"):
// "Every Saturday, 9:00–13:00 · from 9 Jan"; "" without a schedule.
QString text(const Schedule& s, const QString& lang = QStringLiteral("en"));

// Minutes from the start to the end time (an end at or before the start is
// the next day); -1 without both times.
int shiftMinutes(const Schedule& s);

// The most minutes of work in any 7 days in a row: the shift times the days
// it falls on (for a run of dates, in its busiest week); -1 when unknown
// (no times, flexible, an incomplete run).
int weekMinutes(const Schedule& s);

// Hours a job open to under-18s (minAge below 18) can't have, by the
// server's rule (youth_hours): starting before 06:00, ending after 22:00
// or the next day, over 8 hours a day or over 40 hours a week.
bool youthClash(const Schedule& s, int minAge);

// Whether the hours break those limits whatever the minimum age: what the
// server also holds a job to while someone under 18 is working on it
// (youth_hours_started).
bool youthHoursExceeded(const Schedule& s);

// Whether a job waits for a Gigvanta moderator whoever posts it (the
// server's private.listing_youth_free_text, 20261229000600_review_followups.sql):
// open to under-18s (minAge below 18) with schedule details in the
// employer's own words: any details of a flexible job or one without a
// schedule, else details other than text() in either language.
bool youthReviewed(const Schedule& s, int minAge, const QString& details);

// The ISO weekdays the job works on, sorted; empty without days.
QList<int> days(const Schedule& s);

// The job's last working day; invalid when it has none (weekly without an
// until date, flexible, no schedule).
QDate lastDay(const Schedule& s);
// The last day is before `today`: the job takes no more applications.
bool hasEnded(const Schedule& s, const QDate& today);

// Find work's When filter: "weekend", "afterschool" or "summer". A job whose
// last day is before `today` (Prague's) never matches.
bool matchesWhen(const Schedule& s, const QString& when, const QDate& today);

// duration_kind as the schedule implies it; `chosen` for Flexible and for a
// job without a schedule.
QString derivedDurationKind(const Schedule& s, const QString& chosen);

// "Schedule details" after the schedule changed from `previous` (as stored)
// to `next`: the text of `next` in `lang` while `current` is empty or still
// the text of `previous` in either language; otherwise `current` (the
// employer's own words). *own says which.
QString durationFor(const QString& current, const Schedule& previous, const Schedule& next,
                    const QString& lang = QStringLiteral("en"), bool* own = nullptr);

// Today's date on Prague's calendar.
QDate pragueToday();

} // namespace mw::schedule
