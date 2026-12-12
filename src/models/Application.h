#pragma once

#include <QString>

namespace mw {

// Row mirror of the `applications` table, augmented with the denormalised
// fields the UI needs in one place (job title, counterparties, payment).
// Header-only POD-ish struct; no QObject.
struct Application
{
    // From the applications table:
    int     id           = 0;
    int     jobId        = 0;
    int     workerId     = 0;
    QString coverMessage;
    QString status;        // pending | accepted | rejected | in_progress | completed | withdrawn | cancelled
    qint64  createdAt     = 0;
    qint64  updatedAt     = 0;
    qint64  shortlistedAt = 0;   // when the employer shortlisted it; 0 = not shortlisted
    qint64  workerConfirmedAt = 0;   // when the worker said the job happened; 0 = not yet
    QString cancelReason;  // cancelled work: the reason given (may be empty)
    QString cancelledBy;   // cancelled work: "worker" or "employer"

    // Joined in for the UI:
    QString jobTitle;
    QString workerName;
    int     employerId    = 0;
    QString employerName;
    double  payment       = 0.0;
    QString paymentType;   // "hourly" | "fixed"
    QString jobStatus;     // open | closed | draft
    bool    isDemo        = false;   // the job is seeded demonstration data
    QString workerAvatarColor;       // users.avatar_color, for the Avatar
    QString employerAvatarColor;
};

} // namespace mw
