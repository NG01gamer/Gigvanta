#pragma once

#include "models/Conversation.h"

#include <QAbstractListModel>
#include <QByteArray>
#include <QHash>
#include <QString>
#include <QVariantMap>
#include <QVector>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;
class MessagingService;

// Read-only list model. One row per conversation the current session user is
// part of, ordered by last_message_at DESC. Roles are listed in docs/ARCHITECTURE.md.
class ConversationsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("ConversationsListModel is owned by AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    // Case-insensitive filter on the other person's name, the job title and
    // the last message. Empty shows every conversation.
    Q_PROPERTY(QString searchTerm READ searchTerm WRITE setSearchTerm NOTIFY searchTermChanged)
    // A conversation with no messages yet ("Message employer" opens one before
    // anything is sent) is listed only while it is the open one, so threads
    // that were opened and left empty don't pile up as blank rows.
    Q_PROPERTY(int openId READ openId WRITE setOpenId NOTIFY openIdChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        OtherUserIdRole,
        OtherUserNameRole,
        OtherUserAvatarColorRole,
        OtherUserInitialsRole,
        JobIdRole,
        JobTitleRole,
        JobIsDemoRole,
        LastMessageRole,
        LastMessageAtRole,
        LastMessageDisplayRole,
        UnreadCountRole
    };

    explicit ConversationsListModel(Session* session,
                                    MessagingService* svc,
                                    QObject* parent = nullptr);

    QHash<int, QByteArray> roleNames() const override;
    int      rowCount(const QModelIndex& parent = {}) const override;
    QVariant data(const QModelIndex& index, int role) const override;

    Q_INVOKABLE void         refresh();
    Q_INVOKABLE QVariantMap  get(int row) const;
    // Looks a conversation up by id, ignoring the search filter.
    Q_INVOKABLE QVariantMap  getById(int conversationId) const;

    QString searchTerm() const { return m_searchTerm; }
    void    setSearchTerm(const QString& term);
    int     openId() const { return m_openId; }
    void    setOpenId(int id);

signals:
    void countChanged();
    void searchTermChanged();
    void openIdChanged();

private:
    Session*              m_session = nullptr;
    MessagingService*     m_svc     = nullptr;
    QVector<Conversation> m_all;   // every conversation, unfiltered
    QVector<Conversation> m_rows;  // m_all filtered by m_searchTerm
    QString               m_searchTerm;
    int                   m_openId = 0;

    static QVariantMap toMap(const Conversation& c);
    bool matches(const Conversation& c) const;
    void applyFilter();
};

} // namespace mw
