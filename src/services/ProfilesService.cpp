#include "services/ProfilesService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "database/Database.h"
#include "services/JobsService.h"
#include "services/SavedJobsService.h"
#include "services/SafetyService.h"

#include <QDateTime>
#include <QSqlError>
#include <QSqlQuery>

namespace mw {

ProfilesService::ProfilesService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

QVariantMap ProfilesService::publicProfile(int userId) const
{
    QVariantMap out;
    const int me = m_session ? m_session->currentUserId() : 0;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.full_name, u.role, u.avatar_color, u.created_at, COALESCE(p.bio, ''), "
        "       COALESCE(p.skills, ''), COALESCE(p.location, ''), COALESCE(p.private_profile, 0), "
        "       COALESCE(p.experience, '') "
        "FROM users u LEFT JOIN profiles p ON p.user_id = u.id WHERE u.id = :id"));
    q.bindValue(QStringLiteral(":id"), userId);
    if (!q.exec() || !q.next()) return out;

    const bool isMe = userId == me;
    const bool isPrivate = q.value(7).toInt() != 0;
    const QString name = (isPrivate && !isMe) ? SafetyService::maskedName(q.value(0).toString())
                                              : q.value(0).toString();
    const bool blockedByMe = AppContext::instance()->safety()->isBlocked(userId);
    out.insert(QStringLiteral("id"), userId);
    out.insert(QStringLiteral("name"), name);
    out.insert(QStringLiteral("isMe"), isMe);
    out.insert(QStringLiteral("blockedByMe"), blockedByMe);
    if (!isMe && SafetyService::blockedEitherWay(me, userId)) {
        out.insert(QStringLiteral("unavailable"), true);
        return out;
    }
    out.insert(QStringLiteral("unavailable"), false);
    out.insert(QStringLiteral("role"), q.value(1).toString());
    out.insert(QStringLiteral("avatarColor"), q.value(2).toString());
    out.insert(QStringLiteral("memberSince"),
               QDateTime::fromSecsSinceEpoch(q.value(3).toLongLong()).toString(QStringLiteral("MMMM yyyy")));
    out.insert(QStringLiteral("bio"), q.value(4).toString());
    out.insert(QStringLiteral("skills"), q.value(5).toString());
    out.insert(QStringLiteral("location"), q.value(6).toString());
    out.insert(QStringLiteral("experience"), q.value(8).toString());

    auto scalar = [userId, me](const char* sql) {
        QSqlQuery s = Database::prepared(QString::fromLatin1(sql));
        s.bindValue(QStringLiteral(":id"), userId);
        if (QString::fromLatin1(sql).contains(QLatin1String(":me"))) s.bindValue(QStringLiteral(":me"), me);
        return (s.exec() && s.next()) ? s.value(0) : QVariant();
    };
    // Rating and count over the reviews the viewer is shown (the list leaves
    // out reviewers blocked either way), so the figures match the list.
    out.insert(QStringLiteral("rating"),
               scalar("SELECT COALESCE(AVG(rating), 0) FROM reviews WHERE target_id = :id "
                      "AND reviewer_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id = :me) "
                      "AND reviewer_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id = :me)").toDouble());
    out.insert(QStringLiteral("reviewCount"),
               scalar("SELECT COUNT(*) FROM reviews WHERE target_id = :id "
                      "AND reviewer_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id = :me) "
                      "AND reviewer_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id = :me)").toInt());
    out.insert(QStringLiteral("openJobs"), openJobsBy(userId).size());
    out.insert(QStringLiteral("completedJobs"), scalar(
        "SELECT COUNT(*) FROM applications a JOIN jobs j ON j.id = a.job_id "
        "WHERE a.status = 'completed' AND (a.worker_id = :id OR j.employer_id = :id)").toInt());
    // Like the profile's Posts list: only the posts the viewer is shown.
    QSqlQuery posts = Database::prepared(QStringLiteral("SELECT COUNT(*) FROM posts p WHERE p.author_id = :id ")
                                         + SafetyService::contentVisibilityClause(QStringLiteral("p"),
                                                                                  QStringLiteral("post")));
    posts.bindValue(QStringLiteral(":id"), userId);
    SafetyService::bindContentVisibility(posts, me);
    out.insert(QStringLiteral("postCount"), (posts.exec() && posts.next()) ? posts.value(0).toInt() : 0);
    return out;
}

QVariantList ProfilesService::openJobsBy(int userId) const
{
    QVariantList out;
    const int me = m_session ? m_session->currentUserId() : 0;
    QSqlQuery q = Database::prepared(
        QStringLiteral("SELECT j.id FROM jobs j WHERE j.employer_id = :employer AND j.status = 'open' ")
        + (userId == me ? QString() : SafetyService::jobVisibilityClause())
        + QStringLiteral("ORDER BY j.created_at DESC"));
    q.bindValue(QStringLiteral(":employer"), userId);
    if (userId != me) SafetyService::bindJobVisibility(q, me, m_session->currentUserRole());
    if (!q.exec()) {
        qWarning("ProfilesService::openJobsBy: %s", qUtf8Printable(q.lastError().text()));
        return out;
    }
    AppContext* app = AppContext::instance();
    while (q.next()) {
        QVariantMap job = app->jobs()->jobById(q.value(0).toInt());
        job.insert(QStringLiteral("savedByMe"), app->saved()->isSaved(job.value(QStringLiteral("id")).toInt()));
        out.append(job);
    }
    return out;
}

} // namespace mw
