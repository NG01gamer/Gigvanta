#pragma once

#include <QString>
#include <QStringList>

namespace mw {

// Plain data struct mirroring one row of the `jobs` table plus a few joined
// / computed columns used by the list models and JobsService::jobById.
struct Job
{
    int         id             = 0;
    int         employerId     = 0;
    QString     title;
    QString     description;
    QString     category;
    QString     location;
    QString     paymentType;   // "hourly" | "fixed"
    double      payment        = 0.0;
    QString     duration;
    bool        remote         = false;
    QStringList skills;
    QString     status;        // "open" | "closed" | "draft"
    qint64      createdAt      = 0;
    int         minAge         = 15;
    QString     durationKind   = QStringLiteral("hours");   // "hours" | "day" | "days" | "ongoing"
    QString     experienceLevel = QStringLiteral("none");   // "none" | "some" | "experienced"
    // When the work is, as the server keeps it; all empty without a schedule.
    QString     scheduleKind;   // "once" | "dates" | "weekly" | "flexible" | ""
    QString     startDate;      // "YYYY-MM-DD"
    QString     endDate;
    QString     weekdays;       // "1,3,5" (ISO: 1 = Monday)
    QString     startTime;      // "HH:MM:SS"
    QString     endTime;
    // A new employer's first listing: "pending" (waiting for a moderator),
    // "declined" (with the moderator's reason) or "approved"; empty for a
    // job not pulled since (read as approved). Pulled only.
    QString     reviewState;
    QString     reviewReason;

    // Joined / computed:
    QString     employerName;
    QString     employerAvatarColor;
    QString     employerVerification;   // fmt::verificationKind: "company" | "person" | "none" | ""
    QString     employerCompanyName;    // with a "company" badge
    double      employerRating = 0.0;
    bool        savedByMe      = false;

    bool operator==(const Job&) const = default;
};

} // namespace mw
