#include "models/FeedListModel.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "database/Database.h"
#include "models/AgeRefresh.h"
#include "services/PostsService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"

#include <QSet>

#include <algorithm>
#include <QSqlError>
#include <QSqlQuery>

namespace mw {

namespace {

// Hook a model up to everything that can change what it shows.
template <typename Model>
void connectRefresh(Model* model, Session* session)
{
    AppContext* app = AppContext::instance();
    QObject::connect(session, &Session::changed, model, &Model::refresh);
    QObject::connect(app->posts(), &PostsService::changed, model, &Model::refresh);
    QObject::connect(app->safety(), &SafetyService::changed, model, &Model::refresh);
}

QString displayName(const QString& fullName, bool isPrivate, bool isMe)
{
    return (isPrivate && !isMe) ? SafetyService::maskedName(fullName) : fullName;
}

} // namespace

// ---- FeedListModel ----------------------------------------------------------

FeedListModel::FeedListModel(QObject* parent)
    : QAbstractListModel(parent)
    , m_session(AppContext::instance()->session())
{
    connectRefresh(this, m_session);
    refreshAgesEveryMinute(this, { CreatedAtDisplayRole });
    refresh();
}

void FeedListModel::setAuthorFilter(int id)
{
    if (m_authorFilter == id) return;
    m_authorFilter = id;
    emit authorFilterChanged();
    refresh();
}

void FeedListModel::setIncludePostId(int id)
{
    if (m_includePostId == id) return;
    m_includePostId = id;
    emit includePostIdChanged();
    refresh();
}

void FeedListModel::refresh()
{
    QVector<Row> fresh;
    const int me = m_session->currentUserId();
    // The newest posts, then (when asked for and not among them) one older
    // post, which comes after all of them.
    auto load = [&](const QString& which, const QString& order, int postId) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT p.id, p.author_id, u.full_name, u.role, u.avatar_color, p.body, p.created_at, "
            "       COALESCE(pr.private_profile, 0), "
            "       (SELECT COUNT(*) FROM post_likes l WHERE l.post_id = p.id), "
            "       EXISTS(SELECT 1 FROM post_likes l WHERE l.post_id = p.id AND l.user_id = :me), "
            "       (SELECT COUNT(*) FROM post_comments c WHERE c.post_id = p.id ")
            // Count only the comments this viewer is shown (not blocked
            // people's, reported or hidden ones), so the count matches the list.
            + SafetyService::contentVisibilityClause(QStringLiteral("c"), QStringLiteral("comment"))
            + QStringLiteral(") "
            "FROM posts p JOIN users u ON u.id = p.author_id "
            "LEFT JOIN profiles pr ON pr.user_id = p.author_id "
            "WHERE (:author = 0 OR p.author_id = :author) ") + which
            + SafetyService::contentVisibilityClause(QStringLiteral("p"), QStringLiteral("post"))
            + order);
        q.bindValue(QStringLiteral(":author"), m_authorFilter);
        if (postId > 0) q.bindValue(QStringLiteral(":post"), postId);
        SafetyService::bindContentVisibility(q, me);
        if (!q.exec()) {
            qWarning("FeedListModel::refresh: %s", qUtf8Printable(q.lastError().text()));
        }
        while (q.next()) {
            Row r;
            r.id = q.value(0).toInt();
            r.authorId = q.value(1).toInt();
            r.mine = r.authorId == me;
            r.authorName = displayName(q.value(2).toString(), q.value(7).toInt() != 0, r.mine);
            r.authorRole = q.value(3).toString();
            r.authorColor = q.value(4).toString();
            r.body = q.value(5).toString();
            r.createdAt = q.value(6).toLongLong();
            r.likes = q.value(8).toInt();
            r.likedByMe = q.value(9).toInt() != 0;
            r.comments = q.value(10).toInt();
            fresh.push_back(r);
        }
    };
    if (me > 0) {
        load(QString(), QStringLiteral("ORDER BY p.created_at DESC, p.id DESC LIMIT 200"), 0);
        if (m_includePostId > 0
            && std::none_of(fresh.cbegin(), fresh.cend(), [this](const Row& r) { return r.id == m_includePostId; }))
            load(QStringLiteral("AND p.id = :post "), QString(), m_includePostId);
    }
    applyRows(std::move(fresh));
}

void FeedListModel::applyRows(QVector<Row> fresh)
{
    const int before = m_rows.size();
    QSet<int> freshIds;
    for (const Row& r : fresh) freshIds.insert(r.id);

    // 1. Remove posts that are gone.
    for (int i = m_rows.size() - 1; i >= 0; --i) {
        if (freshIds.contains(m_rows.at(i).id)) continue;
        beginRemoveRows({}, i, i);
        m_rows.removeAt(i);
        endRemoveRows();
    }
    // 2. The posts left must be in the same order in `fresh`; otherwise reset.
    QSet<int> oldIds;
    for (const Row& r : std::as_const(m_rows)) oldIds.insert(r.id);
    int k = 0;
    bool sameOrder = true;
    for (const Row& r : std::as_const(fresh)) {
        if (!oldIds.contains(r.id)) continue;
        if (k >= m_rows.size() || m_rows.at(k).id != r.id) { sameOrder = false; break; }
        ++k;
    }
    if (!sameOrder) {
        beginResetModel();
        m_rows = std::move(fresh);
        endResetModel();
        emit countChanged();
        return;
    }
    // 3. Insert new posts where they belong, and update the ones that stayed.
    for (int i = 0; i < fresh.size(); ++i) {
        const Row& r = fresh.at(i);
        if (i < m_rows.size() && m_rows.at(i).id == r.id) {
            const Row& o = m_rows.at(i);
            const bool changed = o.likes != r.likes || o.comments != r.comments || o.likedByMe != r.likedByMe
                              || o.authorName != r.authorName || o.authorRole != r.authorRole
                              || o.authorColor != r.authorColor || o.body != r.body
                              || o.createdAt != r.createdAt || o.mine != r.mine || o.authorId != r.authorId;
            m_rows[i] = r;
            if (changed) emit dataChanged(index(i), index(i));
            continue;
        }
        beginInsertRows({}, i, i);
        m_rows.insert(i, r);
        endInsertRows();
    }
    // Relative times ("5 min ago") move on even when nothing else changed.
    if (!m_rows.isEmpty())
        emit dataChanged(index(0), index(m_rows.size() - 1), { CreatedAtDisplayRole });
    if (m_rows.size() != before) emit countChanged();
}

int FeedListModel::rowCount(const QModelIndex& parent) const
{
    return parent.isValid() ? 0 : m_rows.size();
}

QHash<int, QByteArray> FeedListModel::roleNames() const
{
    return { { IdRole, "id" }, { AuthorIdRole, "authorId" }, { AuthorNameRole, "authorName" },
             { AuthorRoleRole, "authorRole" }, { AuthorColorRole, "authorColor" }, { BodyRole, "body" },
             { CreatedAtRole, "createdAt" }, { CreatedAtDisplayRole, "createdAtDisplay" },
             { LikeCountRole, "likeCount" }, { LikedByMeRole, "likedByMe" },
             { CommentCountRole, "commentCount" }, { MineRole, "mine" } };
}

QVariant FeedListModel::value(const Row& r, int role) const
{
    switch (role) {
    case IdRole: return r.id;
    case AuthorIdRole: return r.authorId;
    case AuthorNameRole: return r.authorName;
    case AuthorRoleRole: return r.authorRole;
    case AuthorColorRole: return r.authorColor;
    case BodyRole: return r.body;
    case CreatedAtRole: return r.createdAt;
    case CreatedAtDisplayRole: return fmt::relativeTime(r.createdAt);
    case LikeCountRole: return r.likes;
    case LikedByMeRole: return r.likedByMe;
    case CommentCountRole: return r.comments;
    case MineRole: return r.mine;
    default: return {};
    }
}

QVariant FeedListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() >= m_rows.size()) return {};
    return value(m_rows.at(index.row()), role);
}

QVariantMap FeedListModel::get(int row) const
{
    QVariantMap out;
    if (row < 0 || row >= m_rows.size()) return out;
    const auto names = roleNames();
    for (auto it = names.cbegin(); it != names.cend(); ++it)
        out.insert(QString::fromLatin1(it.value()), value(m_rows.at(row), it.key()));
    return out;
}

// ---- CommentsListModel ------------------------------------------------------

CommentsListModel::CommentsListModel(QObject* parent)
    : QAbstractListModel(parent)
    , m_session(AppContext::instance()->session())
{
    connectRefresh(this, m_session);
    refreshAgesEveryMinute(this, { CreatedAtDisplayRole });
}

void CommentsListModel::setPostId(int id)
{
    if (m_postId == id) return;
    m_postId = id;
    emit postIdChanged();
    refresh();
}

void CommentsListModel::refresh()
{
    beginResetModel();
    m_rows.clear();
    const int me = m_session->currentUserId();
    if (me > 0 && m_postId > 0) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT c.id, c.author_id, u.full_name, u.avatar_color, c.body, c.created_at, "
            "       COALESCE(pr.private_profile, 0) "
            "FROM post_comments c JOIN users u ON u.id = c.author_id "
            "LEFT JOIN profiles pr ON pr.user_id = c.author_id "
            "WHERE c.post_id = :post ")
            + SafetyService::contentVisibilityClause(QStringLiteral("c"), QStringLiteral("comment"))
            + QStringLiteral("ORDER BY c.created_at ASC, c.id ASC"));
        q.bindValue(QStringLiteral(":post"), m_postId);
        SafetyService::bindContentVisibility(q, me);
        if (!q.exec()) {
            qWarning("CommentsListModel::refresh: %s", qUtf8Printable(q.lastError().text()));
        }
        while (q.next()) {
            Row r;
            r.id = q.value(0).toInt();
            r.authorId = q.value(1).toInt();
            r.mine = r.authorId == me;
            r.authorName = displayName(q.value(2).toString(), q.value(6).toInt() != 0, r.mine);
            r.authorColor = q.value(3).toString();
            r.body = q.value(4).toString();
            r.createdAt = q.value(5).toLongLong();
            m_rows.push_back(r);
        }
    }
    endResetModel();
    emit countChanged();
}

int CommentsListModel::rowCount(const QModelIndex& parent) const
{
    return parent.isValid() ? 0 : m_rows.size();
}

QHash<int, QByteArray> CommentsListModel::roleNames() const
{
    return { { IdRole, "id" }, { AuthorIdRole, "authorId" }, { AuthorNameRole, "authorName" },
             { AuthorColorRole, "authorColor" }, { BodyRole, "body" },
             { CreatedAtDisplayRole, "createdAtDisplay" }, { MineRole, "mine" } };
}

QVariant CommentsListModel::data(const QModelIndex& index, int role) const
{
    if (!index.isValid() || index.row() >= m_rows.size()) return {};
    const Row& r = m_rows.at(index.row());
    switch (role) {
    case IdRole: return r.id;
    case AuthorIdRole: return r.authorId;
    case AuthorNameRole: return r.authorName;
    case AuthorColorRole: return r.authorColor;
    case BodyRole: return r.body;
    case CreatedAtDisplayRole: return fmt::relativeTime(r.createdAt);
    case MineRole: return r.mine;
    default: return {};
    }
}

} // namespace mw
