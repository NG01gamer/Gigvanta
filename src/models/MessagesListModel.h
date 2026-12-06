#pragma once

#include "models/Message.h"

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

// Read-only list model showing every message in one conversation (ordered by
// created_at ASC). The conversation is selected from QML by writing to
// `conversationId`.
class MessagesListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

    Q_PROPERTY(int conversationId READ conversationId WRITE setConversationId NOTIFY conversationChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        SenderIdRole,
        MineRole,
        BodyRole,
        CreatedAtRole,
        CreatedAtDisplayRole,
        // Reported by the signed-in person: its text is hidden from them
        // (body is a short note instead), on every device of theirs.
        ReportedRole
    };

    explicit MessagesListModel(QObject* parent = nullptr);
    explicit MessagesListModel(Session* session,
                               MessagingService* svc,
                               QObject* parent = nullptr);

    QHash<int, QByteArray> roleNames() const override;
    int      rowCount(const QModelIndex& parent = {}) const override;
    QVariant data(const QModelIndex& index, int role) const override;

    int  conversationId() const { return m_conversationId; }
    void setConversationId(int id);

    Q_INVOKABLE void        refresh();
    Q_INVOKABLE QVariantMap get(int row) const;

signals:
    void conversationChanged();
    void countChanged();

private:
    Session*          m_session        = nullptr;
    MessagingService* m_svc            = nullptr;
    int               m_conversationId = 0;
    QVector<Message>  m_rows;
};

} // namespace mw
