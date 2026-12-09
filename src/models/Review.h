#pragma once

#include <QString>

namespace mw {

// Plain data struct mirroring one row of the `reviews` table plus joined
// columns (job title, reviewer name).
struct Review
{
    int     id         = 0;
    int     jobId      = 0;
    int     reviewerId = 0;
    int     targetId   = 0;
    int     rating     = 0;
    QString comment;
    qint64  createdAt  = 0;
    bool    confirmedJob = false;   // the worker confirmed the job happened

    // Joined:
    QString jobTitle;
    QString reviewerName;
    QString reviewerAvatarColor;
};

} // namespace mw
