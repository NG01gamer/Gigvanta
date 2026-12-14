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
    // profile on or off, a deleted account) this puts `name` in place of
    // their name in every notification from them (actor_id) to someone
    // else, as the server does (private.rename_in_notifications). `oldName`
    // is the name they went by until now. Older notifications without
    // actor_id are put down to them first where that can be told. Only the
    // name is replaced, and only where it is known for certain; texts of an
    // unexpected shape stay. Everyone's, as on the server
    // (private.profiles_rename_notifications): a limited account can't
    // change its own name (AuthService::updateProfile), so a new name here
    // is a shortened one (Private profile) or "Former member".
    void renameActor(int actorId, const QString& oldName, const QString& name);
    // Whether the text names `name` where a notification of `kind` names
    // the person it is from.
    static bool namesAs(const QString& kind, const QString& title, const QString& body, const QString& name);
    // The name the text has: the first of `names` found in its place, else
    // what is there when the rest of the text says where it ends; empty
    // when that can't be told.
    static QString nameSlot(const QString& kind, const QString& title, const QString& body,
                            const QStringList& names);
    // `title` and `body` with `name` in place of `slot`, the name they have
    // (from nameSlot); false when they don't have it.
    static bool withName(const QString& kind, QString* title, QString* body, const QString& slot,
                         const QString& name);

signals:
    void changed();
    void unreadCountChanged();

private:
    void attributeTo(int actorId);
    static QStringList namesOf(int userId);
    static QStringList quotedNames(int actorId, int postId, const QString& body);

    Session* m_session = nullptr;
};

} // namespace mw
