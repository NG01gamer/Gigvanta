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

    Q_INVOKABLE void push(int userId, const QString& kind, const QString& title,
                          const QString& body, int linkId = 0);
    Q_INVOKABLE void markAllRead();
    Q_INVOKABLE void markRead(int notificationId);
    // The "New message" notifications of a conversation that has been read.
    void markConversationRead(int conversationId);
    Q_INVOKABLE int  unreadCount() const;

signals:
    void changed();
    void unreadCountChanged();

private:
    Session* m_session = nullptr;
};

} // namespace mw
