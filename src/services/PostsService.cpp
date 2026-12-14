#include "services/PostsService.h"

#include "core/AppContext.h"
#include "utils/Formatting.h"
#include "core/Session.h"
#include "database/Database.h"
#include "services/NotificationsService.h"
#include "services/SafetyService.h"

#include <QSqlError>
#include <QSqlQuery>

namespace mw {

PostsService::PostsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

int PostsService::me() const
{
    return m_session ? m_session->currentUserId() : 0;
}

bool PostsService::postVisible(int postId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT 1 FROM posts p WHERE p.id=:id ")
                                     + SafetyService::contentVisibilityClause(QStringLiteral("p"), QStringLiteral("post")));
    q.bindValue(QStringLiteral(":id"), postId);
    SafetyService::bindContentVisibility(q, me());
    return q.exec() && q.next();
}

int PostsService::createPost(const QString& body)
{
    const QString text = body.trimmed();
    if (me() <= 0) { emit failed(tr("Sign in to post.")); return 0; }
    if (text.isEmpty()) { emit failed(tr("Write something first.")); return 0; }
    if (text.size() > kMaxPostLength) {
        emit failed(tr("Posts can be up to %1 characters.").arg(kMaxPostLength));
        return 0;
    }
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO posts(author_id, body, created_at) VALUES(:me, :body, :now)"));
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":body"), text);
    q.bindValue(QStringLiteral(":now"), Database::now());
    if (!q.exec()) {
        qWarning("PostsService::createPost: %s", qUtf8Printable(q.lastError().text()));
        emit failed(tr("Couldn't publish your post. Please try again."));
        return 0;
    }
    const int id = q.lastInsertId().toInt();
    emit posted(id);
    emit changed();
    return id;
}

int PostsService::addComment(int postId, const QString& body)
{
    const QString text = body.trimmed();
    if (me() <= 0) { emit failed(tr("Sign in to comment.")); return 0; }
    if (text.isEmpty()) { emit failed(tr("Write a comment first.")); return 0; }
    if (text.size() > kMaxCommentLength) {
        emit failed(tr("Comments can be up to %1 characters.").arg(kMaxCommentLength));
        return 0;
    }
    if (!postVisible(postId)) { emit failed(tr("This post is no longer available.")); return 0; }
    // A limited account writes nothing to someone under 18 under their post
    // either (server: private.post_comments_safety, 20261227000000_safety_highs.sql).
    {
        QSqlQuery a = Database::prepared(QStringLiteral("SELECT author_id FROM posts WHERE id=:id"));
        a.bindValue(QStringLiteral(":id"), postId);
        if (a.exec() && a.next() && a.value(0).toInt() != me()
            && SafetyService::contactRefusal(me(), a.value(0).toInt(), false) == QLatin1String("restricted")) {
            emit failed(SafetyService::refusalText(QStringLiteral("restricted_comment")));
            return 0;
        }
    }

    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO post_comments(post_id, author_id, body, created_at) VALUES(:post, :me, :body, :now)"));
    q.bindValue(QStringLiteral(":post"), postId);
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":body"), text);
    q.bindValue(QStringLiteral(":now"), Database::now());
    if (!q.exec()) {
        qWarning("PostsService::addComment: %s", qUtf8Printable(q.lastError().text()));
        emit failed(tr("Couldn't add your comment. Please try again."));
        return 0;
    }
    const int id = q.lastInsertId().toInt();

    QSqlQuery author = Database::prepared(QStringLiteral("SELECT author_id FROM posts WHERE id=:id"));
    author.bindValue(QStringLiteral(":id"), postId);
    if (author.exec() && author.next() && author.value(0).toInt() != me()) {
        AppContext::instance()->notifications()->push(
            author.value(0).toInt(), QStringLiteral("comment"), tr("New comment on your post"),
            SafetyService::displayNameFor(me()) + QStringLiteral(": ") + fmt::elide(text, 80), postId, me());
    }
    emit changed();
    return id;
}

bool PostsService::deletePost(int postId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE posts SET deleted=1 WHERE id=:id AND author_id=:me AND deleted=0"));
    q.bindValue(QStringLiteral(":id"), postId);
    q.bindValue(QStringLiteral(":me"), me());
    if (!q.exec() || q.numRowsAffected() != 1) {
        emit failed(tr("You can only delete your own posts."));
        return false;
    }
    emit changed();
    return true;
}

bool PostsService::deleteComment(int commentId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE post_comments SET deleted=1 WHERE id=:id AND author_id=:me AND deleted=0"));
    q.bindValue(QStringLiteral(":id"), commentId);
    q.bindValue(QStringLiteral(":me"), me());
    if (!q.exec() || q.numRowsAffected() != 1) {
        emit failed(tr("You can only delete your own comments."));
        return false;
    }
    emit changed();
    return true;
}

bool PostsService::toggleLike(int postId)
{
    if (me() <= 0 || !postVisible(postId)) return false;
    QSqlQuery del = Database::prepared(QStringLiteral(
        "DELETE FROM post_likes WHERE post_id=:post AND user_id=:me"));
    del.bindValue(QStringLiteral(":post"), postId);
    del.bindValue(QStringLiteral(":me"), me());
    if (!del.exec()) return false;
    bool liked = false;
    if (del.numRowsAffected() == 0) {
        QSqlQuery ins = Database::prepared(QStringLiteral(
            "INSERT INTO post_likes(post_id, user_id, created_at) VALUES(:post, :me, :now)"));
        ins.bindValue(QStringLiteral(":post"), postId);
        ins.bindValue(QStringLiteral(":me"), me());
        ins.bindValue(QStringLiteral(":now"), Database::now());
        liked = ins.exec();
    }
    emit changed();
    return liked;
}

} // namespace mw
