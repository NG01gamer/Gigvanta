#pragma once

#include <QHash>
#include <QObject>
#include <QString>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Business logic for conversations and messages. All mutating calls:
//   - validate the Session (must be logged in),
//   - use prepared statements with bindValue(),
//   - emit messagesChanged() so bound models refresh,
//   - push a Notification to the other party on new outgoing messages.
class MessagingService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("MessagingService is owned by AppContext; reach it via App.messaging.")
    Q_PROPERTY(int unreadCount READ unreadCount NOTIFY unreadCountChanged)

public:
    static constexpr int kMaxMessageLength = 4000;

    explicit MessagingService(Session* session, QObject* parent = nullptr);

    // Creates (or finds) the canonical conversation between the current user
    // and `otherUserId`, optionally tied to a specific job. Returns the row id
    // or 0 on failure. Emits messagesChanged() when a new conversation is
    // created.
    Q_INVOKABLE int  openConversation(int otherUserId, int jobId = 0);

    // Inserts a new outgoing message, bumps the conversation's last_message_at,
    // emits messageSent + messagesChanged + unreadCountChanged, and pushes a
    // notification to the OTHER user.
    // True when the message was saved; otherwise messagingFailed(reason).
    Q_INVOKABLE bool sendMessage(int conversationId, const QString& body);

    // Marks every message the OTHER user sent in this conversation as read.
    Q_INVOKABLE void markRead(int conversationId);

    // Count of unread messages across every conversation the current user is
    // part of (messages the OTHER user sent).
    Q_INVOKABLE int  unreadCount() const;

    // The text of a sent message the server refused, kept for the message
    // box of its conversation: keepUnsent stores it (after any kept before),
    // takeUnsent hands it over once and forgets it.
    void keepUnsent(int conversationId, const QString& body);
    Q_INVOKABLE QString takeUnsent(int conversationId);

signals:
    void unsentKept(int conversationId);
    void messagesChanged();
    void messageSent(int conversationId);
    void unreadCountChanged();
    void messagingFailed(QString reason);

private:
    Session* m_session = nullptr;
    // By "<signed-in user>:<conversation>", as each account has its own copy.
    QHash<QString, QString> m_unsent;
    QString unsentKey(int conversationId) const;
};

} // namespace mw
