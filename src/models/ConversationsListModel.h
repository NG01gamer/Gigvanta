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
// part of, ordered by last_message_at DESC. Roles match the AGENT_BRIEF.
class ConversationsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("ConversationsListModel is owned by AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        OtherUserIdRole,
        OtherUserNameRole,
        OtherUserAvatarColorRole,
        OtherUserInitialsRole,
        JobIdRole,
        JobTitleRole,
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

signals:
    void countChanged();

private:
    Session*              m_session = nullptr;
    MessagingService*     m_svc     = nullptr;
    QVector<Conversation> m_rows;
};

} // namespace mw
