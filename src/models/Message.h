#pragma once

#include <QString>

namespace mw {

// Row mirror of the `messages` table. Header-only struct; not a QObject.
struct Message
{
    int     id             = 0;
    int     conversationId = 0;
    int     senderId       = 0;
    QString body;
    bool    read           = false;
    qint64  createdAt      = 0;
    bool    reported       = false;   // by the signed-in person: shown hidden
};

} // namespace mw
