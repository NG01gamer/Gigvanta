#pragma once

#include <QObject>
#include <QString>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// NotificationsService writes rows into the `notifications` table and lets
// the UI mark its own read. It emits changed() whenever the table changes
// for any user, and unreadCountChanged() whenever the current user's unread
// count may have shifted.
class NotificationsService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("NotificationsService is provided via AppContext.")
    Q_PROPERTY(int unreadCount READ unreadCount NOTIFY unreadCountChanged)

public:
    explicit NotificationsService(Session* session, QObject* parent = nullptr);

    // actorId: who it is from, for the kinds a block hides by person (an
    // employer's "applied"/"withdrew", "rated you"); 0 for the others.
    Q_INVOKABLE void push(int userId, const QString& kind, const QString& title,
                          const QString& body, int linkId = 0, int actorId = 0);
    Q_INVOKABLE void markAllRead();
    Q_INVOKABLE void markRead(int notificationId);
    // The "New message" notifications of a conversation that has been read.
    void markConversationRead(int conversationId);
    Q_INVOKABLE int  unreadCount() const;

    // SQL condition (on notifications aliased `n`, with :me bound) that
    // leaves out what a block hides elsewhere: a "New message" from someone
    // blocked either way, and news about a job of an employer blocked either
    // way, and an employer's "applied"/"withdrew" or a "rated you" from
    // someone blocked either way. They come back on unblocking.
    static QString visibleSql();

signals:
    void changed();
    void unreadCountChanged();

private:
    Session* m_session = nullptr;
};

} // namespace mw
