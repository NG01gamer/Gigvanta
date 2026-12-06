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

    // actorId: who it is from, for the kinds that name a person (an
    // employer's "applied"/"withdrew", "rated you", a message, a comment);
    // 0 for the others. A block hides the first three by this person.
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

    // Notification texts name the person they are from as they were called
    // then. When that person's shown name changes (a new name, Private
    // profile on or off) this puts `name` in place of the old one in every
    // notification from them (actor_id) to someone else, as the server does
    // (private.rename_in_notifications). Texts of an unexpected shape stay.
    void renameActor(int actorId, const QString& name);
    // `title` and `body` of a notification of `kind` with `name` as the
    // person it names; false when the text doesn't name anyone where
    // expected.
    static bool withName(const QString& kind, QString* title, QString* body, const QString& name);

signals:
    void changed();
    void unreadCountChanged();

private:
    Session* m_session = nullptr;
};

} // namespace mw
