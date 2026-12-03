#pragma once

#include <QString>

namespace mw {

// Plain data struct mirroring one row of the `notifications` table.
struct Notification
{
    int     id        = 0;
    int     userId    = 0;
    QString kind;
    QString title;
    QString body;
    int     linkId    = 0;
    bool    read      = false;
    qint64  createdAt = 0;
};

} // namespace mw
