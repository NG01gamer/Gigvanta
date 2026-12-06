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
    // or 0 on failure. An adult can't start one with someone under 18 unless
    // that person applied to one of their jobs or wrote to them first
    // (SafetyService::contactRefusal); existing conversations keep working. Emits messagesChanged() when a new conversation is
    // created.
    Q_INVOKABLE int  openConversation(int otherUserId, int jobId = 0);

    // Inserts a new outgoing message, bumps the conversation's last_message_at,
    // emits messageSent + messagesChanged + unreadCountChanged, and pushes a
    // notification to the OTHER user.
    // True when the message was saved; otherwise messagingFailed(reason).
    Q_INVOKABLE bool sendMessage(int conversationId, const QString& body);

    // Whether this conversation is between someone under 18 and an adult:
    // "youAreMinor" (the signed-in person is the one under 18),
    // "otherIsMinor", or empty. The thread shows a safety note then, and
    // warns about phone numbers, emails and links.
    Q_INVOKABLE QString safetyNote(int conversationId) const;

    // Marks every message the OTHER user sent in this conversation as read.
    Q_INVOKABLE void markRead(int conversationId);

    // Count of unread messages across every conversation the current user is
    // part of (messages the OTHER user sent).
    Q_INVOKABLE int  unreadCount() const;

    // The text of a sent message the server refused, kept for the message
    // box of its conversation: keepUnsent stores it (after any kept before),
    // takeUnsent hands it over once and forgets it.
    // Kept for the account and copy it was written in only, and forgotten
    // when that account signs out or another copy opens (forgetUnsent).
    void keepUnsent(int conversationId, const QString& body);
    Q_INVOKABLE QString takeUnsent(int conversationId);
    void forgetUnsent() { m_unsent.clear(); }

signals:
    void unsentKept(int conversationId);
    void messagesChanged();
    void messageSent(int conversationId);
    void unreadCountChanged();
    void messagingFailed(QString reason);

private:
    Session* m_session = nullptr;
    // By "<database file>:<signed-in user>:<conversation>": local ids repeat
    // in every account's copy (each online account is user 1 in its own).
    QHash<QString, QString> m_unsent;
    QString unsentKey(int conversationId) const;
};

} // namespace mw
