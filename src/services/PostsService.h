#pragma once

#include <QObject>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Community feed: short posts with likes and comments.
class PostsService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.posts.")

public:
    static constexpr int kMaxPostLength = 1000;
    static constexpr int kMaxCommentLength = 500;

    explicit PostsService(Session* session, QObject* parent = nullptr);

    // Return the new id, or 0 (and emit failed) when rejected.
    Q_INVOKABLE int createPost(const QString& body);
    Q_INVOKABLE int addComment(int postId, const QString& body);
    // Own content only.
    Q_INVOKABLE bool deletePost(int postId);
    Q_INVOKABLE bool deleteComment(int commentId);
    // Returns whether the post is liked after the call.
    Q_INVOKABLE bool toggleLike(int postId);
    // Whether this viewer is shown the post, by the feed's rules (not
    // deleted, not hidden, not from someone blocked), wherever it falls in
    // the feed.
    Q_INVOKABLE bool postVisible(int postId) const;

signals:
    void changed();
    void posted(int postId);
    void failed(QString reason);

private:
    int me() const;
    Session* m_session = nullptr;
};

} // namespace mw
