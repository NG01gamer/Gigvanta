#pragma once

#include <QDate>
#include <QList>
#include <QString>
#include <QStringList>

#include "utils/Schedule.h"

// Listing quality: what makes a job worth publishing, as the server checks it
// (supabase/migrations/20261229000000_listing_quality.sql,
// 20261229000400_listing_support_checks.sql) and the website
// does (website/js/core/listingQuality.js). The cases in
// supabase/tests/fixtures/listing_quality_cases.json hold for all three.
//
// Each check returns the server's hint ("job_title_short", ...) or an empty
// string when the job is fine.
namespace mw::listing {

struct Wage
{
    QDate from;
    double czk = 0.0;
};

// The minimum hourly wage by the day it came into force (MPSV: 356/2025 Sb.,
// 171/2026 Sb.), oldest first.
const QList<Wage>& minHourlyWages();

inline constexpr int kHourlyMax = 2000;
inline constexpr int kFixedMax = 200000;
inline constexpr int kAdultWeekHours = 48;
inline constexpr int kTitleMinChars = 8;
inline constexpr int kTitleMinWords = 2;
inline constexpr int kDescriptionMinChars = 120;
inline constexpr int kDescriptionMinWords = 20;

// Lower case with the accents taken off (the server's private.fold).
QString fold(const QString& text);
// The runs of letters and digits, folded, in order.
QStringList tokens(const QString& text);
// The tokens with a letter in them.
QStringList words(const QString& text);
// The words that count toward the minimums: those with 2 letters or more.
QStringList countedWords(const QString& text);
// Characters (code points) as a reader sees them: invisible ones (U+200B-U+200D,
// U+2060, U+FEFF, U+00AD) left out, each run of white space one space, none
// around.
int chars(const QString& text);
// A description's characters: letters and digits (NFC), each run of white
// space one space, none around; punctuation, symbols, emoji and combining
// marks left out (20261229000600_review_followups.sql).
int textChars(const QString& text);

// "job_title_short" | "job_description_short" | "job_description_repetitive":
// the server's first problem.
QString textProblem(const QString& title, const QString& description);
QString titleProblem(const QString& title);
QString descriptionProblem(const QString& title, const QString& description);

// Whether a title, a description or schedule details ask for more than
// someone under 18 may work: the night (the word, or a clock time or span
// from 22:00 to 06:00: "22:00-06:00", "od 22:00 do 6:00", "22-6", "10pm"), a
// shift over 8 hours ("12 hodin denně", "8:00-20:00"), over 40 hours named
// in all, or a day's hours times the days in a week over 40 ("každý den 8
// hodin", "6x týdně 8 hodin", "po-ne 7 hodin denně"). Read loosely, as the server's private.listing_flexible_youth_problem
// (20261229000600_review_followups.sql), which refuses such a job for people
// under 18 (youth_hours).
bool youthTextProblem(const QString& text);

// "job_schedule_incomplete" | "job_schedule_unrealistic" for a schedule the
// schedule rules (bad_schedule) accept. `details` is "Schedule details".
QString scheduleProblem(const schedule::Schedule& s, const QString& details, int minAge);

// The day whose minimum wage a job must pay: its last known day, never
// before today; noEnd() for one without an end (every week without an until
// date, flexible), which takes the newest known rate.
QDate wageDay(const schedule::Schedule& s, const QDate& today);
QDate noEnd();
// The working days of a run of dates: its days, only the chosen weekdays when
// there are any; at least 1.
int runDays(const schedule::Schedule& s);
// The least fixed pay for a job with times: the minimum wage of its wage day
// for one shift (a run of dates: for every shift of it, runDays), rounded up
// to whole Kč; 0 without times or a rate.
int fixedMinimum(const schedule::Schedule& s, const QDate& today);
// The rate in force on `day`; from is invalid before the first one.
Wage minWageOn(const QDate& day);
// The next rate after `day`; from is invalid when none is known.
Wage nextWageAfter(const QDate& day);

// "job_pay_unrealistic" or empty. *reason: "min", "hourlyMax", "fixedMax" or
// "fixedMin" (under the minimum wage for one shift, fixedMinimum), or
// "fixedMinRun" (a run of dates: for every shift of it); *wage: the
// minimum that applies.
QString payProblem(const QString& paymentType, double payment, const schedule::Schedule& s, const QDate& today,
                   QString* reason = nullptr, Wage* wage = nullptr);

} // namespace mw::listing
