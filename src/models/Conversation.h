#pragma once

#include <QString>

namespace mw {

// Row mirror of the `conversations` table, augmented with denormalised fields
// the UI needs (the "other" user's name/avatar, the optional linked job title,
// the latest message body, and the current user's unread count for that thread).
// Header-only struct; not a QObject.
struct Conversation
{
    // From the conversations table:
    int    id             = 0;
    int    userA          = 0;
    int    userB          = 0;
    int    jobId          = 0;      // 0 when NULL
    qint64 lastMessageAt  = 0;

    // Joined in for the UI (relative to the current session user):
    int     otherUserId        = 0;
    QString otherUserName;
    QString otherUserAvatarColor;
    QString otherUserInitials;

    QString jobTitle;               // "" when no job linked
    bool    jobIsDemo          = false;  // the linked job is seeded demo data
    QString lastMessage;            // "" when no messages yet
    int     unreadCount        = 0;
    bool    hasMessages        = true;   // false until the first message is sent
};

} // namespace mw
