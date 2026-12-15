#include "services/JobsService.h"

#include "core/AppContext.h"
#include "core/Locations.h"
#include "core/Session.h"
#include "database/Database.h"
#include "services/NotificationsService.h"
#include "services/ProfilesService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"
#include "utils/ListingQuality.h"
#include "utils/Schedule.h"

#include <QSqlDatabase>
#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>
#include <QStringList>
#include <QDateTime>
#include <QLocale>

#include <cmath>

namespace mw {

JobsService::JobsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

namespace {

const QStringList& durationKinds()
{
    static const QStringList v = { QStringLiteral("hours"), QStringLiteral("day"),
                                   QStringLiteral("days"), QStringLiteral("ongoing") };
    return v;
}

const QStringList& experienceLevels()
{
    static const QStringList v = { QStringLiteral("none"), QStringLiteral("some"),
                                   QStringLiteral("experienced") };
    return v;
}

bool validPayment(double payment)
{
    return std::isfinite(payment) && payment > 0.0 && payment <= 999999.0;
}

const QStringList& jobStatuses()
{
    static const QStringList v{ QStringLiteral("open"), QStringLiteral("closed"), QStringLiteral("draft") };
    return v;
}

QString skillsToString(const QVariant& v)
{
    if (v.canConvert<QStringList>()) {
        return v.toStringList().join(QStringLiteral(", "));
    }
    return v.toString();
}

// The six schedule keys of a job's fields, in the order of its columns.
const QList<QPair<QString, QString>>& scheduleKeys()
{
    static const QList<QPair<QString, QString>> v{
        { QStringLiteral("scheduleKind"), QStringLiteral("schedule_kind") },
        { QStringLiteral("startDate"), QStringLiteral("start_date") },
        { QStringLiteral("endDate"), QStringLiteral("end_date") },
        { QStringLiteral("weekdays"), QStringLiteral("weekdays") },
        { QStringLiteral("startTime"), QStringLiteral("start_time") },
        { QStringLiteral("endTime"), QStringLiteral("end_time") } };
    return v;
}

// The schedule a job has stored, and its "Schedule details" and duration kind.
struct StoredSchedule {
    schedule::Schedule when;
    QString duration;
    QString durationKind;
    QString title;
    QString description;
    QString skills;
    int minAge = 15;
    // Someone who may be under 18 is working on the job (in_progress).
    bool youthAtWork = false;
};

bool loadStoredSchedule(int jobId, StoredSchedule& out)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT schedule_kind, start_date, end_date, weekdays, start_time, end_time, duration, duration_kind, "
        "min_age, title, description, skills FROM jobs WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), jobId);
    if (!q.exec() || !q.next()) return false;
    QVariantMap row;
    for (int i = 0; i < scheduleKeys().size(); ++i) row.insert(scheduleKeys().at(i).second, q.value(i));
    out.when = schedule::fromRow(row);
    out.duration = q.value(6).toString();
    out.durationKind = q.value(7).toString();
    out.minAge = q.value(8).isNull() ? 15 : q.value(8).toInt();
    out.title = q.value(9).toString();
    out.description = q.value(10).toString();
    out.skills = q.value(11).toString();
    QSqlQuery working = Database::prepared(QStringLiteral(
        "SELECT worker_id FROM applications WHERE job_id = :id AND status = 'in_progress'"));
    working.bindValue(QStringLiteral(":id"), jobId);
    if (working.exec())
        while (!out.youthAtWork && working.next())
            out.youthAtWork = SafetyService::maxJobAgeFor(working.value(0).toInt(), QStringLiteral("worker")) < 18;
    return true;
}

// The fields with "Schedule details" filled in from the schedule when it
// was left empty (as Post a job fills it in while the schedule is chosen).
QVariantMap withScheduleText(QVariantMap f)
{
    if (f.contains(QStringLiteral("scheduleKind"))
        && f.value(QStringLiteral("duration")).toString().trimmed().isEmpty())
        f.insert(QStringLiteral("duration"), schedule::text(schedule::fromRow(f)));
    return f;
}

// The rules a job's fields must meet, shared by createJob and updateJob.
// With partial (an edit), only the keys present are checked; otherwise
// missing optional keys take createJob's defaults. Returns every problem, in
// the order the form shows the fields, as (field key, message); Post a job
// marks each field from this at once.
QList<QPair<QString, QString>> jobFieldErrors(const QVariantMap& f, bool partial,
                                              const StoredSchedule* stored = nullptr)
{
    QList<QPair<QString, QString>> out;
    auto has = [&](const char* key) { return !partial || f.contains(QString::fromLatin1(key)); };
    auto text = [&](const char* key, const char* fallback = "") {
        return f.value(QString::fromLatin1(key), QString::fromLatin1(fallback)).toString().trimmed();
    };
    auto add = [&](const char* key, const QString& message) {
        for (const auto& e : std::as_const(out))
            if (e.first == QLatin1String(key)) return;   // first problem per field
        out.append({ QString::fromLatin1(key), message });
    };

    if (has("title") && text("title").isEmpty()) add("title", JobsService::tr("Enter a title."));
    if (has("title") && text("title").size() > JobsService::kMaxTitleLength)
        add("title", JobsService::tr("Keep the title to %1 characters or fewer.").arg(JobsService::kMaxTitleLength));
    if (has("description") && text("description").isEmpty())
        add("description", JobsService::tr("Describe the job."));
    if (has("description") && text("description").size() > JobsService::kMaxDescriptionLength)
        add("description", JobsService::tr("Keep the description to %1 characters or fewer.")
                               .arg(JobsService::kMaxDescriptionLength));
    if (has("category") && text("category").isEmpty()) add("category", JobsService::tr("Choose a category."));
    if (has("location") && text("location").isEmpty()) add("location", JobsService::tr("Choose a location."));
    if (has("location") && text("location").size() > JobsService::kMaxLocationLength)
        add("location", JobsService::tr("Keep the location to %1 characters or fewer.")
                            .arg(JobsService::kMaxLocationLength));
    if (has("paymentType") && text("paymentType") != QLatin1String("hourly")
        && text("paymentType") != QLatin1String("fixed"))
        add("paymentType", JobsService::tr("Payment type must be 'hourly' or 'fixed'."));
    if (has("payment") && !validPayment(f.value(QStringLiteral("payment")).toDouble()))
        add("payment", JobsService::tr("Enter a payment greater than zero."));
    if (has("durationKind") && !durationKinds().contains(text("durationKind", "hours")))
        add("durationKind", JobsService::tr("Choose how long the job takes."));
    if (has("duration") && text("duration").isEmpty())
        add("duration", JobsService::tr("Enter the schedule, e.g. 2 h / week, Saturday morning."));
    if (has("duration") && text("duration").size() > JobsService::kMaxDurationLength)
        add("duration", JobsService::tr("Keep the schedule details to %1 characters or fewer.")
                            .arg(JobsService::kMaxDurationLength));
    if (has("skills") && skillsToString(f.value(QStringLiteral("skills"))).size() > JobsService::kMaxSkillsLength)
        add("skills", JobsService::tr("Keep the skills to %1 characters or fewer in all.")
                          .arg(JobsService::kMaxSkillsLength));
    if (has("experienceLevel") && !experienceLevels().contains(text("experienceLevel", "none")))
        add("experienceLevel", JobsService::tr("Choose the experience level."));
    if (has("minAge")) {
        const int minAge = f.value(QStringLiteral("minAge"), 15).toInt();
        if (minAge < 15 || minAge > 21)
            add("minAge", JobsService::tr("Minimum age must be between 15 and 21."));
    }

    // When the work is, by the server's rules (bad_schedule) as the website
    // checks them (website/js/core/schedule.js, scheduleProblems). Only when
    // the fields carry a schedule: a new job from Post a job always does, an
    // edit of a job without one may not.
    if (f.contains(QStringLiteral("scheduleKind"))) {
        const QString when = JobsService::tr("Choose the dates and times, or choose Flexible.");
        const QString kind = text("scheduleKind");
        const schedule::Schedule s = schedule::fromRow(f);
        if (kind.isEmpty()) {
            if (!partial) add("scheduleKind", when);
        } else if (!schedule::kKinds.contains(kind)) {
            add("scheduleKind", when);
        } else if (kind != QLatin1String("flexible")) {
            const bool once = kind == QLatin1String("once");
            const bool dates = kind == QLatin1String("dates");
            const bool weekly = kind == QLatin1String("weekly");
            // Typed but not a date or a time.
            if (!text("startDate").isEmpty() && !s.start.isValid()) add("startDate", when);
            if (!once && !text("endDate").isEmpty() && !s.end.isValid()) add("endDate", when);
            if (!text("startTime").isEmpty() && !s.startTime.isValid()) add("startTime", when);
            if (!text("endTime").isEmpty() && !s.endTime.isValid()) add("endTime", when);
            if ((once || dates) && !s.start.isValid()) add("startDate", when);
            if (dates && !s.end.isValid()) add("endDate", when);
            if (weekly && s.weekdays.isEmpty()) add("weekdays", JobsService::tr("Choose at least one day."));
            if (dates && s.start.isValid() && s.end.isValid()) {
                if (s.end <= s.start)
                    add("endDate", JobsService::tr("The last day must come after the first."));
                else if (s.start.daysTo(s.end) > 30)
                    add("endDate", JobsService::tr("A run of dates can be at most 31 days. For longer work, "
                                                   "choose “Every week”."));
                else if (!s.weekdays.isEmpty() && schedule::days(s).isEmpty())
                    add("weekdays", JobsService::tr("None of these days falls between the first and the last day."));
            }
            if (weekly && s.start.isValid() && s.end.isValid()) {
                if (s.end < s.start) add("endDate", JobsService::tr("The last day must come after the first."));
                else if (s.start.daysTo(s.end) > 366) add("endDate", JobsService::tr("Every week can run at most a year."));
            }
            if (s.startTime.isValid() != s.endTime.isValid()) {
                add(s.startTime.isValid() ? "endTime" : "startTime", when);
            } else if (s.hasTimes()) {
                const int shift = schedule::shiftMinutes(s);
                if (shift < 15 || shift > 720) add("endTime", JobsService::tr("A shift can be 15 minutes to 12 hours long."));
            }
            // A date kept as it was stored (same kind) may have passed.
            const QDate today = schedule::pragueToday();
            const bool sameKind = stored && stored->when.kind == kind;
            const QString past = JobsService::tr("Choose a date from today on.");
            const QString far = JobsService::tr("Choose a date within a year.");
            if (s.start.isValid() && (!sameKind || stored->when.start != s.start)) {
                if (s.start < today) add("startDate", past);
                else if (today.daysTo(s.start) > 365) add("startDate", far);
            }
            if (!once && s.end.isValid() && (!sameKind || stored->when.end != s.end)) {
                if (s.end < today) add("endDate", past);
                else if (weekly && !s.start.isValid() && today.daysTo(s.end) > 366) add("endDate", far);
            }
        }
    }

    // Hours only people 18 or over may work (the server's youth_hours, the
    // website's youthClash), for the schedule and the minimum age the job
    // will have: an edit of one is checked against the other as stored.
    if (f.contains(QStringLiteral("scheduleKind")) || f.contains(QStringLiteral("minAge"))) {
        const schedule::Schedule when = f.contains(QStringLiteral("scheduleKind")) ? schedule::fromRow(f)
                                        : stored                                     ? stored->when
                                                                                     : schedule::Schedule{};
        const int minAge = f.contains(QStringLiteral("minAge")) ? f.value(QStringLiteral("minAge")).toInt()
                           : stored                              ? stored->minAge
                                                                 : 15;
        if (schedule::youthClash(when, minAge)) {
            add("endTime", SafetyService::refusalText(QStringLiteral("youth_hours")));
        } else if (stored && stored->youthAtWork
                   && (minAge != stored->minAge || schedule::toColumns(when) != schedule::toColumns(stored->when))
                   && schedule::youthHoursExceeded(when)) {
            // Someone under 18 is already working on it: the same hours stay
            // out whatever the minimum age (youth_hours_started), once the
            // age or the times change, as on the server.
            add("endTime", SafetyService::refusalText(QStringLiteral("youth_hours_started")));
        }
    }
    // Night work, long shifts or long weeks written in the title, the
    // description, the skills or the schedule details of a job for people under 18 (the
    // server's private.listing_flexible_youth_problem, youth_hours): each
    // that changed, or all of them when the age did.
    {
        const int minAge = f.contains(QStringLiteral("minAge")) ? f.value(QStringLiteral("minAge")).toInt()
                           : stored                              ? stored->minAge
                                                                 : 15;
        if (minAge < 18) {
            const bool ageChanged = !stored || minAge != stored->minAge;
            const QList<QPair<const char*, QString>> words{ { "title", stored ? stored->title : QString() },
                                                            { "description", stored ? stored->description : QString() },
                                                            { "skills", stored ? stored->skills : QString() },
                                                            { "duration", stored ? stored->duration : QString() } };
            for (const auto& w : words) {
                if (!f.contains(QString::fromLatin1(w.first))) continue;
                const QString now = qstrcmp(w.first, "skills") == 0
                                        ? skillsToString(f.value(QStringLiteral("skills"))).trimmed()
                                        : text(w.first);
                if ((ageChanged || now != w.second.trimmed()) && listing::youthTextProblem(now))
                    add(w.first, SafetyService::refusalText(QStringLiteral("youth_hours")));
            }
        }
    }
    return out;
}

// The listing rules (utils/ListingQuality, the server's listing_check) for a
// job that opens or an edit of one that is open or closed: a real title and
// description, a complete schedule, plausible pay. Only what changed from the
// stored job (jobId > 0) is checked, as on the server, so an older job saves
// as it is; a draft saves without them. Post a job marks the fields with
// these on top of jobFieldErrors.
QList<QPair<QString, QString>> listingFieldErrors(const QVariantMap& f, int jobId)
{
    QList<QPair<QString, QString>> out;
    struct Stored {
        QString title, description, paymentType, status, duration;
        double payment = 0.0;
        schedule::Schedule when;
    } was;
    bool editing = false;
    if (jobId > 0) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT title, description, payment_type, payment, status, duration, schedule_kind, start_date, "
            "end_date, weekdays, start_time, end_time FROM jobs WHERE id = :id"));
        q.bindValue(QStringLiteral(":id"), jobId);
        if (q.exec() && q.next()) {
            editing = true;
            was.title = q.value(0).toString();
            was.description = q.value(1).toString();
            was.paymentType = q.value(2).toString();
            was.payment = q.value(3).toDouble();
            was.status = q.value(4).toString();
            was.duration = q.value(5).toString();
            QVariantMap row;
            for (int i = 0; i < scheduleKeys().size(); ++i) row.insert(scheduleKeys().at(i).second, q.value(6 + i));
            was.when = schedule::fromRow(row);
        }
    }
    const QString status = f.contains(QStringLiteral("status")) ? f.value(QStringLiteral("status")).toString()
                                                                : was.status;
    if (status != QLatin1String("open") && status != QLatin1String("closed")) return out;
    const bool all = !editing || was.status == QLatin1String("draft");
    auto value = [&](const char* key, const QString& fallback) {
        return f.contains(QString::fromLatin1(key)) ? f.value(QString::fromLatin1(key)).toString() : fallback;
    };
    const QString title = value("title", was.title).trimmed();
    const QString description = value("description", was.description).trimmed();
    const QString duration = value("duration", was.duration);
    const QString paymentType = value("paymentType", was.paymentType);
    const double payment = f.contains(QStringLiteral("payment")) ? f.value(QStringLiteral("payment")).toDouble()
                                                                 : was.payment;
    const schedule::Schedule when = f.contains(QStringLiteral("scheduleKind")) ? schedule::fromRow(f) : was.when;
    const int minAge = f.value(QStringLiteral("minAge"), 15).toInt();

    const bool textChanged = all || title != was.title.trimmed() || description != was.description.trimmed();
    const bool whenChanged = all || schedule::toColumns(when) != schedule::toColumns(was.when)
                             || (when.kind == QLatin1String("flexible") && duration.trimmed() != was.duration.trimmed());
    const bool payChanged = all || whenChanged || paymentType != was.paymentType
                            || (payment != was.payment && payment != std::round(was.payment));
    if (textChanged) {
        if (!listing::titleProblem(title).isEmpty())
            out.append({ QStringLiteral("title"),
                         JobsService::tr("Use at least 8 characters and 2 words that say what the work is.") });
        const QString d = listing::descriptionProblem(title, description);
        if (d == QLatin1String("job_description_short"))
            out.append({ QStringLiteral("description"),
                         JobsService::tr("Write at least 120 letters and digits (spaces count, punctuation doesn't) and 20 words: the tasks, the place, who the "
                                         "job suits and what to bring.") });
        else if (!d.isEmpty())
            out.append({ QStringLiteral("description"),
                         JobsService::tr("The description repeats itself or the title. Describe the tasks, the place, "
                                         "who the job suits and what to bring.") });
    }
    if (whenChanged) {
        const QString problem = listing::scheduleProblem(when, duration, minAge);
        if (problem == QLatin1String("job_schedule_unrealistic"))
            out.append({ QStringLiteral("endTime"), JobsService::tr("A job can ask for at most %1 hours of work in any "
                                                                    "7 days.").arg(listing::kAdultWeekHours) });
        else if (!problem.isEmpty() && when.kind.isEmpty())
            out.append({ QStringLiteral("scheduleKind"), JobsService::tr("Choose the dates and times, or choose Flexible.") });
        else if (!problem.isEmpty() && when.kind == QLatin1String("flexible"))
            out.append({ QStringLiteral("duration"), JobsService::tr("Say how much time the job takes.") });
        else if (!problem.isEmpty() && !when.hasTimes())
            out.append({ when.startTime.isValid() ? QStringLiteral("endTime") : QStringLiteral("startTime"),
                         JobsService::tr("Add the start and end times.") });
        else if (!problem.isEmpty())
            out.append({ QStringLiteral("scheduleKind"), JobsService::tr("Choose the dates and times, or choose Flexible.") });
    }
    if (payChanged && payment > 0) {
        QString reason;
        listing::Wage wage;
        listing::payProblem(paymentType, payment, when, schedule::pragueToday(), &reason, &wage);
        if (reason == QLatin1String("min"))
            out.append({ QStringLiteral("payment"),
                         JobsService::tr("Hourly pay must be at least %1 Kč, the Czech minimum wage for this job's "
                                         "dates.").arg(int(std::ceil(wage.czk))) });
        else if (reason == QLatin1String("hourlyMax"))
            out.append({ QStringLiteral("payment"), JobsService::tr("Hourly pay can be at most %1 Kč.")
                                                        .arg(listing::kHourlyMax) });
        else if (reason == QLatin1String("fixedMax"))
            out.append({ QStringLiteral("payment"), JobsService::tr("A fixed pay can be at most %1 Kč.")
                                                        .arg(listing::kFixedMax) });
        else if (reason == QLatin1String("fixedMinRun"))
            out.append({ QStringLiteral("payment"),
                         JobsService::tr("A fixed pay must be at least %1 Kč: the Czech minimum wage for all %2 "
                                         "shifts of %3 hours.")
                             .arg(listing::fixedMinimum(when, schedule::pragueToday()))
                             .arg(listing::runDays(when))
                             .arg(QLocale(QLocale::English).toString(schedule::shiftMinutes(when) / 60.0, 'g', 4)) });
        else if (reason == QLatin1String("fixedMin"))
            out.append({ QStringLiteral("payment"),
                         JobsService::tr("A fixed pay must be at least %1 Kč: the Czech minimum wage for one shift "
                                         "of %2 hours.")
                             .arg(listing::fixedMinimum(when, schedule::pragueToday()))
                             .arg(QLocale(QLocale::English).toString(schedule::shiftMinutes(when) / 60.0, 'g', 4)) });
    }
    return out;
}

// The first problem's message, or an empty string when everything is valid.
// Status is checked by the callers, since a new job can't start closed.
QString validateJobFields(const QVariantMap& f, bool partial, const StoredSchedule* stored = nullptr)
{
    const auto errors = jobFieldErrors(f, partial, stored);
    return errors.isEmpty() ? QString() : errors.first().second;
}

// The job as it stands, for comparing an edit with it.
struct JobNow {
    QString title;
    QString paymentType;
    double  payment = 0.0;
    int     minAge  = 15;
    QString location;
};

bool loadJobNow(int jobId, JobNow& out)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT title, payment_type, payment, min_age, location FROM jobs WHERE id=:id"));
    q.bindValue(QStringLiteral(":id"), jobId);
    if (!q.exec() || !q.next()) return false;
    out.title       = q.value(0).toString();
    out.paymentType = q.value(1).toString();
    out.payment     = q.value(2).toDouble();
    out.minAge      = q.value(3).toInt();
    out.location    = q.value(4).toString();
    return true;
}

// Workers with an application to the job in one of `statuses`, with the
// application id.
QList<QPair<int, int>> applicantsWith(int jobId, const QString& statuses)
{
    QList<QPair<int, int>> out;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, worker_id FROM applications WHERE job_id=:id AND status IN (%1) ORDER BY id").arg(statuses));
    q.bindValue(QStringLiteral(":id"), jobId);
    if (!q.exec()) {
        qWarning("JobsService: applicant lookup failed: %s", qUtf8Printable(q.lastError().text()));
        return out;
    }
    while (q.next()) out.append({ q.value(0).toInt(), q.value(1).toInt() });
    return out;
}

// What an edit does to the people who applied: the applications a raised
// minimum age closes (pending or accepted, from workers now too young; work
// already under way is left to finish), whether the pay is locked (someone
// is accepted or working and stays so after this save: their pay was
// agreed), and whether the edit changes the pay or lowers it / switches its
// type.
struct EditEffects {
    QList<QPair<int, int>> underAge;
    QList<int> underAgeAccepted;   // application ids among underAge that were accepted
    bool payLocked   = false;
    bool payChanged  = false;
    bool payCut      = false;   // lower, or hourly <-> fixed
    QString newPaymentType;
    double  newPayment = 0.0;
};

EditEffects editEffects(int jobId, const JobNow& now, const QVariantMap& fields)
{
    EditEffects e;
    const int minAge = fields.contains(QStringLiteral("minAge"))
                           ? fields.value(QStringLiteral("minAge")).toInt() : now.minAge;
    const QList<QPair<int, int>> hired = applicantsWith(jobId, QStringLiteral("'accepted','in_progress'"));
    if (minAge > now.minAge) {
        const QList<QPair<int, int>> accepted = applicantsWith(jobId, QStringLiteral("'accepted'"));
        for (const auto& a : applicantsWith(jobId, QStringLiteral("'pending','accepted'"))) {
            if (SafetyService::maxJobAgeFor(a.second, QStringLiteral("worker")) >= minAge) continue;
            e.underAge << a;
            if (accepted.contains(a)) e.underAgeAccepted << a.first;
        }
    }
    // Places this save cancels don't hold the pay.
    for (const auto& a : hired)
        if (!e.underAge.contains(a)) { e.payLocked = true; break; }
    e.newPaymentType = fields.contains(QStringLiteral("paymentType"))
                           ? fields.value(QStringLiteral("paymentType")).toString().trimmed() : now.paymentType;
    e.newPayment = fields.contains(QStringLiteral("payment"))
                       ? fields.value(QStringLiteral("payment")).toDouble() : now.payment;
    const bool typeChanged = e.newPaymentType != now.paymentType;
    e.payChanged = typeChanged || std::abs(e.newPayment - now.payment) >= 0.005;
    e.payCut = typeChanged || e.newPayment < now.payment - 0.005;
    return e;
}

void notifyWorker(int workerId, const QString& kind, const QString& title, const QString& body, int jobId)
{
    if (auto* ctx = AppContext::instance())
        if (auto* notif = ctx->notifications()) notif->push(workerId, kind, title, body, jobId);
}

// As the server's private.job_notice (20261227000000_safety_highs.sql): an
// applicant the employer may not write to now (SafetyService::contactRefusal,
// e.g. someone under 18 and an account limited after reports) gets `plain`,
// the notice without the job's title. With `daily`, an unread notice of the
// same kind and title about the job from the last day is brought up to date
// (its text) instead of a new one, so there is at most one unread a day; once
// it was read, the next change is a new notice. With `cut` too (a pay cut),
// the change is a new notice anyway while fewer than three of that kind and
// title about the job were made for the applicant in the last day: the
// unread one may have been seen in the list already.
void notifyApplicant(int workerId, int employerId, const QString& kind, const QString& title, const QString& body,
                     const QString& plain, int jobId, bool daily, bool cut = false)
{
    const QString text = SafetyService::contactRefusal(employerId, workerId, false).isEmpty() ? body : plain;
    if (daily && cut) {
        QSqlQuery c = Database::prepared(QStringLiteral(
            "SELECT COUNT(*) FROM notifications WHERE user_id = :u AND kind = :k AND title = :t AND link_id = :j "
            "AND created_at > :since"));
        c.bindValue(QStringLiteral(":u"), workerId);
        c.bindValue(QStringLiteral(":k"), kind);
        c.bindValue(QStringLiteral(":t"), title);
        c.bindValue(QStringLiteral(":j"), jobId);
        c.bindValue(QStringLiteral(":since"), Database::now() - 24 * 60 * 60);
        if (c.exec() && c.next() && c.value(0).toInt() < 3) {
            notifyWorker(workerId, kind, title, text, jobId);
            return;
        }
    }
    if (daily) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT id FROM notifications WHERE user_id = :u AND kind = :k AND title = :t AND link_id = :j "
            "AND read = 0 AND created_at > :since ORDER BY created_at DESC, id DESC LIMIT 1"));
        q.bindValue(QStringLiteral(":u"), workerId);
        q.bindValue(QStringLiteral(":k"), kind);
        q.bindValue(QStringLiteral(":t"), title);
        q.bindValue(QStringLiteral(":j"), jobId);
        q.bindValue(QStringLiteral(":since"), Database::now() - 24 * 60 * 60);
        if (q.exec() && q.next()) {
            QSqlQuery u = Database::prepared(QStringLiteral("UPDATE notifications SET body = :b WHERE id = :id"));
            u.bindValue(QStringLiteral(":b"), text);
            u.bindValue(QStringLiteral(":id"), q.value(0).toInt());
            u.exec();
            if (auto* ctx = AppContext::instance())
                if (auto* notif = ctx->notifications()) emit notif->changed();
            return;
        }
    }
    notifyWorker(workerId, kind, title, text, jobId);
}

// Whether this edit (the UPDATE's `bindings`) changes a job someone under 18
// applied to (any status) or chats about, while the account `me` is limited
// after reports (server: private.jobs_text_lock): its text (title,
// description, skills, duration), its pay and pay type, its schedule, its
// location, category, experience, duration kind or remote tick, or lowers its
// minimum age. Its applicants read all of these live (a pay of 777123456
// shows as "777 123 456 Kč/h", a phone number). Raising the minimum age,
// closing and deleting still go.
bool jobTextLocked(int me, int jobId, const QVariantMap& bindings)
{
    if (me <= 0 || SafetyService::accountReporters(me) < SafetyService::kRestrictReports) return false;
    QSqlQuery cur = Database::prepared(QStringLiteral(
        "SELECT title, description, skills, duration, location, category, experience_level, duration_kind, "
        "payment_type, remote, payment, min_age FROM jobs WHERE id = :id"));
    cur.bindValue(QStringLiteral(":id"), jobId);
    if (!cur.exec() || !cur.next()) return false;
    const char* texts[] = { ":title", ":description", ":skills", ":duration", ":location", ":category",
                            ":experience_level", ":duration_kind", ":payment_type" };
    bool changes = false;
    for (int i = 0; i < 9; ++i) {
        const QString key = QString::fromLatin1(texts[i]);
        if (bindings.contains(key) && bindings.value(key).toString() != cur.value(i).toString()) changes = true;
    }
    if (bindings.contains(QStringLiteral(":remote"))
        && bindings.value(QStringLiteral(":remote")).toBool() != cur.value(9).toBool())
        changes = true;
    if (bindings.contains(QStringLiteral(":payment"))
        && std::abs(bindings.value(QStringLiteral(":payment")).toDouble() - cur.value(10).toDouble()) >= 0.005)
        changes = true;
    if (bindings.contains(QStringLiteral(":min_age"))
        && bindings.value(QStringLiteral(":min_age")).toInt() < (cur.value(11).isNull() ? 15 : cur.value(11).toInt()))
        changes = true;
    // updateJob binds the schedule only when it changed.
    for (const auto& key : scheduleKeys())
        if (bindings.contains(QLatin1Char(':') + key.second)) changes = true;
    if (!changes) return false;
    QSqlQuery people = Database::prepared(QStringLiteral(
        "SELECT worker_id FROM applications WHERE job_id = :id "
        "UNION SELECT user_a FROM conversations WHERE job_id = :id "
        "UNION SELECT user_b FROM conversations WHERE job_id = :id"));
    people.bindValue(QStringLiteral(":id"), jobId);
    if (!people.exec()) return false;
    while (people.next())
        if (SafetyService::isMinor(people.value(0).toInt())) return true;
    return false;
}

} // namespace

// An online employer who hasn't confirmed being 18 or over (ProfilesService::
// adultCheck): the server opens none of their jobs (hint adult_unconfirmed).
bool JobsService::mayNotPublish() const
{
    const QVariantMap check = AppContext::instance()->profiles()->adultCheck();
    return check.value(QStringLiteral("needed")).toBool() || check.value(QStringLiteral("under18")).toBool();
}

QString JobsService::currentStatus(int jobId)
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT status FROM jobs WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), jobId);
    return q.exec() && q.next() ? q.value(0).toString() : QString();
}

int JobsService::createJob(const QVariantMap& given)
{
    // "Schedule details" left empty takes the schedule's own text.
    const QVariantMap fields = withScheduleText(given);
    if (!m_session || !m_session->loggedIn()) {
        qWarning("JobsService::createJob: not logged in");
        emit jobFailed(tr("You must be logged in to post a job."));
        return -1;
    }
    if (m_session->currentUserRole() != QLatin1String("employer")) {
        qWarning("JobsService::createJob: wrong role");
        emit jobFailed(tr("Only employers can post jobs."));
        return -1;
    }

    const QString title       = fields.value(QStringLiteral("title")).toString().trimmed();
    const QString description = fields.value(QStringLiteral("description")).toString().trimmed();
    const QString category    = fields.value(QStringLiteral("category")).toString().trimmed();
    const QString location    = fields.value(QStringLiteral("location")).toString().trimmed();
    const QString paymentType = fields.value(QStringLiteral("paymentType")).toString().trimmed();
    const double  payment     = fields.value(QStringLiteral("payment")).toDouble();
    const QString duration    = fields.value(QStringLiteral("duration")).toString().trimmed();
    // An online job is always done remotely (the server's jobs_online_remote).
    const bool    remote      = fields.value(QStringLiteral("remote")).toBool() || location == locations::kOnline;
    const QString skills      = skillsToString(fields.value(QStringLiteral("skills")));
    const int     minAge      = fields.value(QStringLiteral("minAge"), 15).toInt();
    const QString status      = fields.value(QStringLiteral("status"), QStringLiteral("open")).toString();
    // When the work is (none without scheduleKind): the columns as stored,
    // and the duration kind it implies.
    const bool scheduled = fields.contains(QStringLiteral("scheduleKind"));
    const schedule::Schedule when = schedule::fromRow(fields);
    const QVariantMap columns = schedule::toColumns(when);
    const QString durationKind = schedule::derivedDurationKind(
        when, fields.value(QStringLiteral("durationKind"), QStringLiteral("hours")).toString());
    const QString experience   = fields.value(QStringLiteral("experienceLevel"), QStringLiteral("none")).toString();

    if (const QString error = validateJobFields(fields, false); !error.isEmpty()) {
        emit jobFailed(error);
        return -1;
    }
    if (status != QLatin1String("open") && status != QLatin1String("draft")) {
        emit jobFailed(tr("A new job can only be published or saved as a draft."));
        return -1;
    }
    // The server would refuse it (and the job would go): a draft is fine.
    if (status == QLatin1String("open") && mayNotPublish()) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("adult_unconfirmed")));
        return -1;
    }
    if (SafetyService::repostsHiddenJob(m_session->currentUserId(), 0, title, description)) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("repost")));
        return -1;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO jobs(employer_id, title, description, category, location, "
        "payment_type, payment, duration, remote, skills, status, min_age, duration_kind, "
        "experience_level, created_at, schedule_kind, start_date, end_date, weekdays, start_time, end_time) "
        "VALUES(:emp, :title, :desc, :cat, :loc, :ptype, :pay, :dur, :rem, :sk, :status, :minAge, "
        ":durKind, :exp, :ts, :schedule_kind, :start_date, :end_date, :weekdays, :start_time, :end_time)"));
    q.bindValue(QStringLiteral(":emp"),   m_session->currentUserId());
    q.bindValue(QStringLiteral(":title"), title);
    q.bindValue(QStringLiteral(":desc"),  description);
    q.bindValue(QStringLiteral(":cat"),   category);
    q.bindValue(QStringLiteral(":loc"),   location);
    q.bindValue(QStringLiteral(":ptype"), paymentType);
    q.bindValue(QStringLiteral(":pay"),   payment);
    q.bindValue(QStringLiteral(":dur"),   duration);
    q.bindValue(QStringLiteral(":rem"),   remote ? 1 : 0);
    q.bindValue(QStringLiteral(":sk"),    skills);
    q.bindValue(QStringLiteral(":status"), status);
    q.bindValue(QStringLiteral(":minAge"), minAge);
    q.bindValue(QStringLiteral(":durKind"), durationKind);
    q.bindValue(QStringLiteral(":exp"),   experience);
    q.bindValue(QStringLiteral(":ts"),    Database::now());
    for (const auto& key : scheduleKeys())
        q.bindValue(QLatin1Char(':') + key.second, scheduled ? columns.value(key.second) : QVariant());

    if (!q.exec()) {
        qWarning("JobsService::createJob: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        emit jobFailed(tr("Could not create job."));
        return -1;
    }

    const int newId = q.lastInsertId().toInt();
    emit jobCreated(newId);
    emit jobsChanged();
    return newId;
}

void JobsService::updateJob(int jobId, const QVariantMap& fields)
{
    if (!m_session || !m_session->loggedIn()) {
        emit jobFailed(tr("You must be logged in."));
        return;
    }

    // Check ownership.
    QSqlQuery owner = Database::prepared(QStringLiteral(
        "SELECT employer_id FROM jobs WHERE id=:id"));
    owner.bindValue(QStringLiteral(":id"), jobId);
    if (!owner.exec() || !owner.next()) {
        emit jobFailed(tr("Job not found."));
        return;
    }
    if (owner.value(0).toInt() != m_session->currentUserId()) {
        emit jobFailed(tr("You can only edit your own jobs."));
        return;
    }

    // Validate the keys that are present with the same rules as createJob.
    StoredSchedule stored;
    loadStoredSchedule(jobId, stored);
    if (const QString error = validateJobFields(fields, true, &stored); !error.isEmpty()) {
        emit jobFailed(error);
        return;
    }
    auto text = [&](const char* key) { return fields.value(QString::fromLatin1(key)).toString().trimmed(); };
    if (fields.contains(QStringLiteral("status")) && !jobStatuses().contains(text("status"))) {
        emit jobFailed(tr("A job can only be open, closed or a draft."));
        return;
    }
    // A published job never goes back to a draft (no_back_to_draft on the server).
    if (fields.contains(QStringLiteral("status")) && text("status") == QLatin1String("draft")
        && currentStatus(jobId) != QLatin1String("draft")) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("no_back_to_draft")));
        return;
    }
    if (fields.contains(QStringLiteral("status")) && text("status") == QLatin1String("open")
        && currentStatus(jobId) != QLatin1String("open") && mayNotPublish()) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("adult_unconfirmed")));
        return;
    }

    if (fields.contains(QStringLiteral("title")) || fields.contains(QStringLiteral("description"))) {
        QSqlQuery cur = Database::prepared(QStringLiteral("SELECT title, description FROM jobs WHERE id = :id"));
        cur.bindValue(QStringLiteral(":id"), jobId);
        const bool read = cur.exec() && cur.next();
        // A job hidden after reports keeps the text that was reported, for
        // the moderator (the server refuses the change too).
        if (read && SafetyService::jobHiddenByReports(jobId)
            && ((fields.contains(QStringLiteral("title")) && text("title") != cur.value(0).toString())
                || (fields.contains(QStringLiteral("description")) && text("description") != cur.value(1).toString()))) {
            emit jobFailed(SafetyService::refusalText(QStringLiteral("job_hidden_locked")));
            return;
        }
        if (read
            && SafetyService::repostsHiddenJob(m_session->currentUserId(), jobId,
                                               fields.contains(QStringLiteral("title")) ? text("title") : cur.value(0).toString(),
                                               fields.contains(QStringLiteral("description")) ? text("description")
                                                                                              : cur.value(1).toString())) {
            emit jobFailed(SafetyService::refusalText(QStringLiteral("repost")));
            return;
        }
    }

    // Once someone is accepted, their pay is agreed: it can go up, not down,
    // and not switch between hourly and fixed (completion records the job's
    // pay at that point).
    JobNow now;
    if (!loadJobNow(jobId, now)) {
        emit jobFailed(tr("Job not found."));
        return;
    }
    const EditEffects effects = editEffects(jobId, now, fields);
    if (effects.payLocked && effects.payCut) {
        emit jobFailed(tr("You've accepted someone for this job, so its pay can't go down or change "
                          "between hourly and fixed. You can still raise it."));
        return;
    }

    // Build an UPDATE out of the known keys present in fields.
    QStringList sets;
    QVariantMap bindings;
    auto addIf = [&](const char* key, const char* col, const QVariant& value) {
        if (!fields.contains(QString::fromLatin1(key))) return;
        sets << QStringLiteral("%1=:%1").arg(QString::fromLatin1(col));
        bindings.insert(QStringLiteral(":%1").arg(QString::fromLatin1(col)), value);
    };

    addIf("title",       "title",        text("title"));
    addIf("description", "description",  text("description"));
    addIf("category",    "category",     text("category"));
    addIf("location",    "location",     text("location"));
    addIf("paymentType", "payment_type", text("paymentType"));
    addIf("payment",     "payment",      fields.value(QStringLiteral("payment")).toDouble());
    addIf("duration",    "duration",     text("duration"));
    addIf("minAge",      "min_age",      fields.value(QStringLiteral("minAge")).toInt());
    addIf("experienceLevel", "experience_level", text("experienceLevel"));
    // When the work is: written only when it changed, so an edit of
    // something else sends no schedule (SyncEngine sends changed fields).
    // "Schedule details" follows a new schedule while it is still the text
    // of the stored one in either language, or empty, and isn't being
    // changed in this edit: then it becomes the new schedule's (English)
    // text. The employer's own words stay. The duration kind follows the
    // schedule (the employer's choice for Flexible).
    QString durationKind = fields.contains(QStringLiteral("durationKind")) ? text("durationKind") : stored.durationKind;
    if (fields.contains(QStringLiteral("scheduleKind"))) {
        const schedule::Schedule next = schedule::fromRow(fields);
        const QVariantMap before = schedule::toColumns(stored.when);
        const QVariantMap after = schedule::toColumns(next);
        if (before != after) {
            for (const auto& key : scheduleKeys()) {
                sets << QStringLiteral("%1=:%1").arg(key.second);
                bindings.insert(QLatin1Char(':') + key.second, after.value(key.second));
            }
            const QString current = fields.contains(QStringLiteral("duration")) ? text("duration") : stored.duration;
            if (current.trimmed() == stored.duration.trimmed()) {
                const QString duration = schedule::durationFor(stored.duration, stored.when, next);
                if (duration != stored.duration) {
                    sets.removeAll(QStringLiteral("duration=:duration"));
                    sets << QStringLiteral("duration=:duration");
                    bindings.insert(QStringLiteral(":duration"), duration);
                }
            }
        }
        durationKind = schedule::derivedDurationKind(next, durationKind);
    }
    if (fields.contains(QStringLiteral("durationKind")) || durationKind != stored.durationKind) {
        sets << QStringLiteral("duration_kind=:duration_kind");
        bindings.insert(QStringLiteral(":duration_kind"), durationKind);
    }
    // An online job stays remote whatever the edit says, as on the server
    // (jobs_online_remote, on every update). Moved elsewhere, it keeps the
    // tick until the employer takes it off.
    const bool online = (fields.contains(QStringLiteral("location")) ? text("location") : now.location)
                        == locations::kOnline;
    if (fields.contains(QStringLiteral("remote")) || online) {
        sets << QStringLiteral("remote=:remote");
        bindings.insert(QStringLiteral(":remote"),
                        online || fields.value(QStringLiteral("remote")).toBool() ? 1 : 0);
    }
    if (fields.contains(QStringLiteral("skills"))) {
        sets << QStringLiteral("skills=:skills");
        bindings.insert(QStringLiteral(":skills"),
                        skillsToString(fields.value(QStringLiteral("skills"))));
    }
    if (fields.contains(QStringLiteral("status"))) {
        sets << QStringLiteral("status=:status") << publishedAtSql();
        bindings.insert(QStringLiteral(":status"),
                        fields.value(QStringLiteral("status")).toString());
        bindings.insert(QStringLiteral(":now"), Database::now());
    }

    if (sets.isEmpty()) {
        // Nothing to change.
        return;
    }

    // An account limited after reports can't change a job someone under 18
    // applied to or chats about (its text, pay, schedule or other details):
    // they read it live (server: private.jobs_text_lock,
    // 20261227000000_safety_highs.sql). Closing it, raising its minimum age
    // and deleting it still go.
    if (jobTextLocked(m_session->currentUserId(), jobId, bindings)) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("job_text_locked")));
        return;
    }

    const QString sql = QStringLiteral("UPDATE jobs SET %1 WHERE id=:id")
                            .arg(sets.join(QStringLiteral(", ")));
    QSqlQuery q = Database::prepared(sql);
    for (auto it = bindings.constBegin(); it != bindings.constEnd(); ++it) {
        q.bindValue(it.key(), it.value());
    }
    q.bindValue(QStringLiteral(":id"), jobId);

    // The job and the applications a raised age limit closes change together.
    QSqlDatabase db = Database::db();
    const bool inTx = db.transaction();
    if (!q.exec()) {
        qWarning("JobsService::updateJob: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        if (inTx) db.rollback();
        emit jobFailed(tr("Could not update job."));
        return;
    }
    for (const auto& a : effects.underAge) {
        QSqlQuery close = Database::prepared(QStringLiteral(
            "UPDATE applications SET status='rejected', updated_at=:ts "
            "WHERE id=:id AND status IN ('pending','accepted')"));
        close.bindValue(QStringLiteral(":ts"), Database::now());
        close.bindValue(QStringLiteral(":id"), a.first);
        if (!close.exec()) {
            qWarning("JobsService::updateJob: closing an application failed: %s",
                     qUtf8Printable(close.lastError().text()));
            if (inTx) db.rollback();
            emit jobFailed(tr("Could not update job."));
            return;
        }
    }
    if (inTx && !db.commit()) {
        db.rollback();
        emit jobFailed(tr("Could not update job."));
        return;
    }

    const int employer = m_session->currentUserId();
    JobNow saved = now;
    loadJobNow(jobId, saved);
    QList<int> closed;
    for (const auto& a : effects.underAge) {
        closed << a.second;
        // Someone already told "Accepted" hears their place was cancelled
        // (as when the employer declines them), not that an application closed.
        if (effects.underAgeAccepted.contains(a.first))
            notifyApplicant(a.second, employer, QStringLiteral("application_status"), tr("Place cancelled"),
                            tr("\"%1\" is now only open to people aged %2 or over, so your place was cancelled.")
                                .arg(saved.title).arg(saved.minAge),
                            tr("A job you applied to is now only open to people aged %1 or over, so your place "
                               "was cancelled.").arg(saved.minAge),
                            jobId, false);
        else
            notifyApplicant(a.second, employer, QStringLiteral("application_status"), tr("Application closed"),
                            tr("\"%1\" is now only open to people aged %2 or over, so your application was closed.")
                                .arg(saved.title).arg(saved.minAge),
                            tr("A job you applied to is now only open to people aged %1 or over, so your "
                               "application was closed.").arg(saved.minAge),
                            jobId, false);
    }
    if (effects.payChanged) {
        const QString pay = fmt::payment(saved.paymentType, saved.payment);
        for (const auto& a : applicantsWith(jobId, QStringLiteral("'pending','accepted','in_progress'"))) {
            if (closed.contains(a.second)) continue;
            notifyApplicant(a.second, employer, QStringLiteral("job"), tr("Pay changed"),
                            tr("The pay for \"%1\" is now %2.").arg(saved.title, pay),
                            // No amount either: the employer chooses it, a phone number say.
                            tr("The pay for a job you applied to has changed."), jobId, true, effects.payCut);
        }
    }
    emit jobsChanged();
}

QVariantMap JobsService::editWarnings(int jobId, const QVariantMap& fields) const
{
    JobNow now;
    if (!m_session || !loadJobNow(jobId, now)) return {};
    const EditEffects e = editEffects(jobId, now, fields);
    return { { QStringLiteral("underAge"), static_cast<int>(e.underAge.size()) },
             { QStringLiteral("underAgeAccepted"), static_cast<int>(e.underAgeAccepted.size()) },
             { QStringLiteral("payLocked"), e.payLocked } };
}

void JobsService::deleteJob(int jobId)
{
    if (!m_session || !m_session->loggedIn()) {
        emit jobFailed(tr("You must be logged in."));
        return;
    }

    QSqlQuery owner = Database::prepared(QStringLiteral(
        "SELECT employer_id FROM jobs WHERE id=:id"));
    owner.bindValue(QStringLiteral(":id"), jobId);
    if (!owner.exec() || !owner.next()) {
        emit jobFailed(tr("Job not found."));
        return;
    }
    if (owner.value(0).toInt() != m_session->currentUserId()) {
        emit jobFailed(tr("You can only delete your own jobs."));
        return;
    }

    if (SafetyService::jobHiddenByReports(jobId)) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("job_hidden_locked")));
        return;
    }

    // Reviews belong to the job (ON DELETE CASCADE), so a job with work under
    // way or done must stay; the employer can close it instead.
    QSqlQuery work = Database::prepared(QStringLiteral(
        "SELECT (SELECT COUNT(*) FROM applications WHERE job_id=:id1 AND status IN ('in_progress','completed'))"
        " + (SELECT COUNT(*) FROM reviews WHERE job_id=:id2)"));
    work.bindValue(QStringLiteral(":id1"), jobId);
    work.bindValue(QStringLiteral(":id2"), jobId);
    if (!work.exec() || !work.next() || work.value(0).toInt() > 0) {
        emit jobFailed(tr("This job has work under way or finished, so it can't be deleted. Close it instead."));
        return;
    }

    // Workers still waiting on the job (pending) or accepted for it lose their
    // application with it, so they are told rather than left with a stale
    // "accepted" that leads nowhere.
    QString title;
    QList<int> applicants;
    {
        QSqlQuery a = Database::prepared(QStringLiteral(
            "SELECT j.title, a.worker_id FROM jobs j LEFT JOIN applications a "
            "  ON a.job_id = j.id AND a.status IN ('pending','accepted') WHERE j.id=:id"));
        a.bindValue(QStringLiteral(":id"), jobId);
        if (a.exec()) {
            while (a.next()) {
                title = a.value(0).toString();
                if (!a.value(1).isNull()) applicants << a.value(1).toInt();
            }
        }
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "DELETE FROM jobs WHERE id=:id"));
    q.bindValue(QStringLiteral(":id"), jobId);
    if (!q.exec()) {
        qWarning("JobsService::deleteJob: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        emit jobFailed(tr("Could not delete job."));
        return;
    }
    if (auto* ctx = AppContext::instance()) {
        if (auto* notif = ctx->notifications()) {
            const int employer = m_session->currentUserId();
            for (int workerId : std::as_const(applicants))
                notif->push(workerId, QStringLiteral("job_removed"), tr("Job removed"),
                            SafetyService::contactRefusal(employer, workerId, false).isEmpty()
                                ? tr("\"%1\" was removed by the employer, so your application was closed.").arg(title)
                                : tr("A job you applied to was removed by the employer, so your application was "
                                     "closed."),
                            0);
        }
    }
    emit jobsChanged();
}

// A draft published now counts as posted now: "Posted ..." and the
// marketplace's newest-first order use created_at. (SET expressions see the
// row before the update, so `status` here is the old status.)
QString JobsService::publishedAtSql()
{
    return QStringLiteral("created_at = CASE WHEN status = 'draft' AND :status = 'open' "
                          "THEN :now ELSE created_at END");
}

QVariantMap JobsService::fieldErrors(const QVariantMap& fields) const
{
    // Editing a job (editJobId): a date it already had may have passed.
    StoredSchedule stored;
    const bool editing = fields.value(QStringLiteral("editJobId")).toInt() > 0
                         && loadStoredSchedule(fields.value(QStringLiteral("editJobId")).toInt(), stored);
    QVariantMap out;
    const QVariantMap f = withScheduleText(fields);
    for (const auto& e : jobFieldErrors(f, false, editing ? &stored : nullptr))
        out.insert(e.first, e.second);
    // A field already marked keeps its first problem.
    for (const auto& e : listingFieldErrors(f, editing ? fields.value(QStringLiteral("editJobId")).toInt() : 0))
        if (!out.contains(e.first)) out.insert(e.first, e.second);
    return out;
}

QVariantMap JobsService::descriptionCount(const QString& text) const
{
    // Counted as the server counts the 120 (private.listing_text_chars): letters, digits and single spaces.
    const int chars = listing::textChars(text);
    const int words = int(listing::countedWords(text).size());
    return { { QStringLiteral("chars"), chars }, { QStringLiteral("words"), words },
             { QStringLiteral("minChars"), listing::kDescriptionMinChars },
             { QStringLiteral("minWords"), listing::kDescriptionMinWords },
             { QStringLiteral("enough"), chars >= listing::kDescriptionMinChars
                                          && words >= listing::kDescriptionMinWords } };
}

QVariantMap JobsService::minimumWage() const
{
    const QDate today = schedule::pragueToday();
    const listing::Wage now = listing::minWageOn(today);
    const listing::Wage next = listing::nextWageAfter(today);
    return { { QStringLiteral("now"), now.from.isValid() ? int(std::ceil(now.czk)) : 0 },
             { QStringLiteral("next"), next.from.isValid() ? int(std::ceil(next.czk)) : 0 },
             { QStringLiteral("nextFrom"), next.from.isValid() ? next.from.toString(Qt::ISODate) : QString() },
             { QStringLiteral("nextFromText"), next.from.isValid()
                   ? QLocale(QLocale::English).toString(next.from, QStringLiteral("d MMMM yyyy")) : QString() } };
}

QString JobsService::scheduleText(const QVariantMap& fields, const QString& lang) const
{
    return schedule::text(schedule::fromRow(fields), lang.isEmpty() ? QStringLiteral("en") : lang);
}

bool JobsService::youthReviewed(const QVariantMap& fields) const
{
    return schedule::youthReviewed(schedule::fromRow(fields), fields.value(QStringLiteral("minAge"), 15).toInt(),
                                   fields.value(QStringLiteral("duration")).toString());
}

QVariantMap JobsService::scheduleDetails(const QString& current, const QVariantMap& previous,
                                         const QVariantMap& next) const
{
    bool own = false;
    const QString text = schedule::durationFor(current, schedule::fromRow(previous), schedule::fromRow(next),
                                               QStringLiteral("en"), &own);
    return { { QStringLiteral("text"), text }, { QStringLiteral("own"), own } };
}

QString JobsService::derivedDurationKind(const QVariantMap& fields, const QString& chosen) const
{
    return schedule::derivedDurationKind(schedule::fromRow(fields), chosen);
}

bool JobsService::setJobStatus(int jobId, const QString& status)
{
    if (!m_session || !m_session->loggedIn()) {
        emit jobFailed(tr("You must be logged in."));
        return false;
    }
    if (!jobStatuses().contains(status)) {
        emit jobFailed(tr("A job can only be open, closed or a draft."));
        return false;
    }
    QSqlQuery owner = Database::prepared(QStringLiteral("SELECT employer_id, status FROM jobs WHERE id=:id"));
    owner.bindValue(QStringLiteral(":id"), jobId);
    if (!owner.exec() || !owner.next()) {
        emit jobFailed(tr("Job not found."));
        return false;
    }
    if (owner.value(0).toInt() != m_session->currentUserId()) {
        emit jobFailed(tr("You can only change your own jobs."));
        return false;
    }
    if (owner.value(1).toString() == status) return true;   // already there
    // A published job (open or closed) stays published: the server refuses
    // going back to a draft too (hint no_back_to_draft).
    if (status == QLatin1String("draft")) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("no_back_to_draft")));
        return false;
    }
    if (status == QLatin1String("open") && mayNotPublish()) {
        emit jobFailed(SafetyService::refusalText(QStringLiteral("adult_unconfirmed")));
        return false;
    }

    QSqlQuery q = Database::prepared(QStringLiteral("UPDATE jobs SET status=:status, %1 WHERE id=:id")
                                         .arg(publishedAtSql()));
    q.bindValue(QStringLiteral(":status"), status);
    q.bindValue(QStringLiteral(":now"), Database::now());
    q.bindValue(QStringLiteral(":id"), jobId);
    if (!q.exec()) {
        qWarning("JobsService::setJobStatus: SQL error: %s", qUtf8Printable(q.lastError().text()));
        emit jobFailed(tr("Could not update the job."));
        return false;
    }
    // Closing stops new applications; people already waiting are told, so
    // they aren't left wondering (their application stays: the employer can
    // still accept it, and they can withdraw it).
    if (status == QLatin1String("closed") && owner.value(1).toString() == QLatin1String("open")) {
        JobNow now;
        loadJobNow(jobId, now);
        const int employer = m_session->currentUserId();
        for (const auto& a : applicantsWith(jobId, QStringLiteral("'pending'")))
            notifyApplicant(a.second, employer, QStringLiteral("job_closed"), tr("Job closed"),
                            tr("\"%1\" is no longer taking applications. The employer can still accept yours, "
                               "or you can withdraw it from My applications.").arg(now.title),
                            tr("A job you applied to is no longer taking applications. The employer can still "
                               "accept yours, or you can withdraw it from My applications."),
                            jobId, true);
    }
    emit jobsChanged();
    return true;
}

bool JobsService::visibleTo(int jobId, int viewerId, const QString& viewerRole)
{
    QSqlQuery own = Database::prepared(QStringLiteral(
        "SELECT j.employer_id, j.status, "
        "       EXISTS(SELECT 1 FROM applications a WHERE a.job_id=j.id AND a.worker_id=:me) "
        "FROM jobs j WHERE j.id=:id"));
    own.bindValue(QStringLiteral(":id"), jobId);
    own.bindValue(QStringLiteral(":me"), viewerId);
    if (!own.exec() || !own.next()) return false;
    const int employerId = own.value(0).toInt();
    if (viewerId > 0 && employerId == viewerId) return true;           // the owner always
    if (SafetyService::blockedEitherWay(viewerId, employerId)) return false;
    if (own.value(2).toBool()) return true;                            // applicants keep their job
    if (own.value(1).toString() == QLatin1String("draft")) return false;

    QSqlQuery q = Database::prepared(
        QStringLiteral("SELECT 1 FROM jobs j WHERE j.id=:id ") + SafetyService::jobVisibilityClause());
    q.bindValue(QStringLiteral(":id"), jobId);
    SafetyService::bindJobVisibility(q, viewerId, viewerRole);
    return q.exec() && q.next();
}

QVariantMap JobsService::jobById(int id) const
{
    QVariantMap out;

    const int me = m_session ? m_session->currentUserId() : 0;
    const QString role = m_session ? m_session->currentUserRole() : QString();
    {
        QSqlQuery exists = Database::prepared(QStringLiteral("SELECT 1 FROM jobs WHERE id=:id"));
        exists.bindValue(QStringLiteral(":id"), id);
        if (!exists.exec() || !exists.next()) return out;
    }
    if (!visibleTo(id, me, role)) {
        out.insert(QStringLiteral("id"), id);
        out.insert(QStringLiteral("unavailable"), true);
        return out;
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT j.id, j.employer_id, j.title, j.description, j.category, j.location, "
        "       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.status, "
        "       j.created_at, j.min_age, j.duration_kind, j.experience_level, "
        "       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time, "
        "       j.review_state, j.review_reason, "
        "       u.full_name AS employer_name, u.avatar_color AS employer_avatar_color, "
            "       u.verification AS employer_verification, u.verified_company_name AS employer_company_name, COALESCE(p.private_profile, 0) AS private_profile, "
        "       ") + SafetyService::visibleRatingExpr(QStringLiteral("j.employer_id")) + QStringLiteral(" AS rating "
        "FROM jobs j JOIN users u ON u.id=j.employer_id "
        "LEFT JOIN profiles p ON p.user_id=j.employer_id "
        "WHERE j.id=:id"));
    q.bindValue(QStringLiteral(":id"), id);
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec() || !q.next()) {
        return out;
    }

    const QString paymentType = q.value(QStringLiteral("payment_type")).toString();
    const double  payment     = q.value(QStringLiteral("payment")).toDouble();
    const qint64  createdAt   = q.value(QStringLiteral("created_at")).toLongLong();
    const int     employerId  = q.value(QStringLiteral("employer_id")).toInt();
    QString employerName      = q.value(QStringLiteral("employer_name")).toString();
    if (employerId != me && q.value(QStringLiteral("private_profile")).toInt() != 0)
        employerName = SafetyService::maskedName(employerName);

    const QString skillsStr = q.value(QStringLiteral("skills")).toString();
    QStringList skillsList;
    const auto parts = skillsStr.split(QLatin1Char(','), Qt::SkipEmptyParts);
    for (const QString& s : parts) {
        const QString t = s.trimmed();
        if (!t.isEmpty()) skillsList << t;
    }

    out.insert(QStringLiteral("id"),                q.value(QStringLiteral("id")).toInt());
    out.insert(QStringLiteral("unavailable"),       false);
    out.insert(QStringLiteral("minAge"),            q.value(QStringLiteral("min_age")).toInt());
    out.insert(QStringLiteral("title"),             q.value(QStringLiteral("title")).toString());
    out.insert(QStringLiteral("description"),       q.value(QStringLiteral("description")).toString());
    out.insert(QStringLiteral("employerId"),        employerId);
    out.insert(QStringLiteral("employerName"),      employerName);
    out.insert(QStringLiteral("employerAvatarColor"), q.value(QStringLiteral("employer_avatar_color")).toString());
    const QString verification = fmt::verificationKind(q.value(QStringLiteral("employer_verification")));
    out.insert(QStringLiteral("employerVerification"), verification);
    out.insert(QStringLiteral("employerCompanyName"), verification == QLatin1String("company")
                                                          ? q.value(QStringLiteral("employer_company_name")).toString()
                                                          : QString());
    out.insert(QStringLiteral("category"),          q.value(QStringLiteral("category")).toString());
    out.insert(QStringLiteral("location"),          q.value(QStringLiteral("location")).toString());
    out.insert(QStringLiteral("paymentType"),       paymentType);
    out.insert(QStringLiteral("payment"),           payment);
    out.insert(QStringLiteral("paymentDisplay"),    fmt::money(payment,
                                                       paymentType == QLatin1String("hourly")
                                                           ? QStringLiteral("/h")
                                                           : QString()));
    out.insert(QStringLiteral("duration"),          q.value(QStringLiteral("duration")).toString());
    out.insert(QStringLiteral("durationKind"),      q.value(QStringLiteral("duration_kind")).toString());
    out.insert(QStringLiteral("experienceLevel"),   q.value(QStringLiteral("experience_level")).toString());
    out.insert(QStringLiteral("remote"),            q.value(QStringLiteral("remote")).toInt() != 0);
    out.insert(QStringLiteral("skills"),            skillsList);
    out.insert(QStringLiteral("employerRating"),    q.value(QStringLiteral("rating")).toDouble());
    out.insert(QStringLiteral("createdAt"),         createdAt);
    out.insert(QStringLiteral("createdAtDisplay"),  fmt::relativeTime(createdAt));
    out.insert(QStringLiteral("status"),            q.value(QStringLiteral("status")).toString());
    // A new employer's first listing waiting for a moderator, or declined
    // with a reason (server: 20261229000100_listing_review.sql); only the
    // employer ever has such a job here. NULL (not pulled yet) reads as approved.
    out.insert(QStringLiteral("reviewState"),       q.value(QStringLiteral("review_state")).isNull()
                                                        ? QStringLiteral("approved")
                                                        : q.value(QStringLiteral("review_state")).toString());
    out.insert(QStringLiteral("reviewReason"),      q.value(QStringLiteral("review_reason")).toString());
    // When the work is, under the list's names (JobsListModel), and the
    // line the job page shows. "Schedule details" shows under it only when
    // it says something else than the line does in either language.
    QVariantMap row;
    for (const auto& key : scheduleKeys()) row.insert(key.second, q.value(key.second));
    const schedule::Schedule when = schedule::fromRow(row);
    QVariantList weekdays;
    for (int d : when.weekdays) weekdays << d;
    out.insert(QStringLiteral("scheduleKind"), when.kind);
    out.insert(QStringLiteral("startDate"), when.start.isValid() ? when.start.toString(Qt::ISODate) : QString());
    out.insert(QStringLiteral("endDate"), when.end.isValid() ? when.end.toString(Qt::ISODate) : QString());
    out.insert(QStringLiteral("weekdays"), weekdays);
    out.insert(QStringLiteral("startTime"), when.startTime.isValid() ? when.startTime.toString(QStringLiteral("HH:mm")) : QString());
    out.insert(QStringLiteral("endTime"), when.endTime.isValid() ? when.endTime.toString(QStringLiteral("HH:mm")) : QString());
    const QString line = schedule::text(when);
    const QString details = q.value(QStringLiteral("duration")).toString().trimmed();
    out.insert(QStringLiteral("scheduleText"), line);
    out.insert(QStringLiteral("durationDiffers"), !details.isEmpty() && details != line.trimmed()
                                                      && details != schedule::text(when, QStringLiteral("cs")).trimmed());
    out.insert(QStringLiteral("ended"), schedule::hasEnded(when, schedule::pragueToday()));
    // Held whoever posts it: for people under 18, with schedule details in the employer's own words.
    out.insert(QStringLiteral("youthReview"), schedule::youthReviewed(when, out.value(QStringLiteral("minAge")).toInt(),
                                                                      details));
    return out;
}

double JobsService::employerRating(int employerId) const
{
    // Over the reviews the viewer is shown, like the profile and the list.
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT ")
                                     + SafetyService::visibleRatingExpr(QStringLiteral(":id")));
    q.bindValue(QStringLiteral(":id"), employerId);
    q.bindValue(QStringLiteral(":me"), m_session ? m_session->currentUserId() : 0);
    if (!q.exec() || !q.next()) {
        return 0.0;
    }
    return q.value(0).toDouble();
}

QVariantList JobsService::locationChoices() const
{
    return locations::choices();
}

QVariantList JobsService::locationFilterChoices() const
{
    return locations::filterChoices();
}

QString JobsService::locationLabel(const QString& stored) const
{
    return locations::label(stored);
}

QString JobsService::locationFilterLabel(const QString& choice) const
{
    return locations::filterLabel(choice);
}

} // namespace mw
