#pragma once

#include <QAbstractListModel>
#include <QVector>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Community posts, newest first. authorFilter = 0 shows everyone's posts;
// otherwise only that user's (for profile pages).
class FeedListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(int authorFilter READ authorFilter WRITE setAuthorFilter NOTIFY authorFilterChanged)
    // A post to show even when it is older than the newest posts loaded (one
    // opened from a comment notification); 0 for none.
    Q_PROPERTY(int includePostId READ includePostId WRITE setIncludePostId NOTIFY includePostIdChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1, AuthorIdRole, AuthorNameRole, AuthorRoleRole, AuthorColorRole,
        BodyRole, CreatedAtRole, CreatedAtDisplayRole, LikeCountRole, LikedByMeRole,
        CommentCountRole, MineRole
    };

    explicit FeedListModel(QObject* parent = nullptr);

    int rowCount(const QModelIndex& parent = {}) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    int authorFilter() const { return m_authorFilter; }
    void setAuthorFilter(int id);
    int includePostId() const { return m_includePostId; }
    void setIncludePostId(int id);

    Q_INVOKABLE void refresh();
    Q_INVOKABLE QVariantMap get(int row) const;

signals:
    void countChanged();
    void authorFilterChanged();
    void includePostIdChanged();

private:
    struct Row {
        int id = 0, authorId = 0, likes = 0, comments = 0;
        QString authorName, authorRole, authorColor, body;
        qint64 createdAt = 0;
        bool likedByMe = false, mine = false;
    };
    QVariant value(const Row& r, int role) const;
    // Moves the model to `fresh` with row inserts, removes and dataChanged
    // where it can, so posts that stay keep their delegates (an open comment
    // thread and a half-written comment survive a like, a new comment or a
    // sync). Falls back to a reset only when posts change order.
    void applyRows(QVector<Row> fresh);

    Session* m_session = nullptr;
    QVector<Row> m_rows;
    int m_authorFilter = 0;
    int m_includePostId = 0;
};

// Comments on one post, oldest first.
class CommentsListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(int postId READ postId WRITE setPostId NOTIFY postIdChanged)

public:
    enum Roles { IdRole = Qt::UserRole + 1, AuthorIdRole, AuthorNameRole, AuthorColorRole,
                 BodyRole, CreatedAtDisplayRole, MineRole };

    explicit CommentsListModel(QObject* parent = nullptr);

    int rowCount(const QModelIndex& parent = {}) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    int postId() const { return m_postId; }
    void setPostId(int id);

    Q_INVOKABLE void refresh();

signals:
    void countChanged();
    void postIdChanged();

private:
    struct Row { int id = 0, authorId = 0; QString authorName, authorColor, body; qint64 createdAt = 0; bool mine = false; };
    Session* m_session = nullptr;
    QVector<Row> m_rows;
    int m_postId = 0;
};

} // namespace mw
