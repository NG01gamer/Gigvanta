#include "services/ProfilesService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "database/Database.h"
#include "online/OnlineService.h"
#include "services/JobsService.h"
#include "services/SavedJobsService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"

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
        "       COALESCE(p.experience, ''), u.verification, u.verified_company_name "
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
    // The badge is an employer's (a worker never shows one).
    const QString verification = q.value(1).toString() == QLatin1String("employer")
                                     ? fmt::verificationKind(q.value(9)) : QString();
    out.insert(QStringLiteral("verification"), verification);
    out.insert(QStringLiteral("companyName"),
               verification == QLatin1String("company") ? q.value(10).toString() : QString());

    auto scalar = [userId, me](const char* sql) {
        QSqlQuery s = Database::prepared(QString::fromLatin1(sql));
        s.bindValue(QStringLiteral(":id"), userId);
        if (QString::fromLatin1(sql).contains(QLatin1String(":me"))) s.bindValue(QStringLiteral(":me"), me);
        return (s.exec() && s.next()) ? s.value(0) : QVariant();
    };
    // Rating and count over the reviews the viewer is shown (the list leaves
    // out reviewers blocked either way), so the figures match the list.
    // Hidden and removed reviews count nowhere.
    const QByteArray shown = SafetyService::reviewShownClause(QStringLiteral("r")).toUtf8();
    out.insert(QStringLiteral("rating"),
               scalar(QByteArray("SELECT COALESCE(AVG(r.rating), 0) FROM reviews r WHERE r.target_id = :id "
                      "AND r.reviewer_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id = :me) "
                      "AND r.reviewer_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id = :me)"
                      + shown).constData()).toDouble());
    out.insert(QStringLiteral("reviewCount"),
               scalar(QByteArray("SELECT COUNT(*) FROM reviews r WHERE r.target_id = :id "
                      "AND r.reviewer_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id = :me) "
                      "AND r.reviewer_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id = :me)"
                      + shown).constData()).toInt());
    // Online, the server's figures (OnlineService::fetchReviewStats), as the
    // job card counts them: this copy lacks the reviews only their two
    // people see (a young reviewer's), so its own would differ. Until it
    // answers (and offline), the copy's own.
    const int servedReviews = AppContext::instance()->online()
                                  ? AppContext::instance()->online()->reviewCount(userId) : -1;
    if (servedReviews >= 0) {
        out.insert(QStringLiteral("reviewCount"), servedReviews);
        out.insert(QStringLiteral("rating"), AppContext::instance()->online()->reviewRating(userId));
    }
    out.insert(QStringLiteral("openJobs"), openJobsBy(userId).size());
    // Online, the server's count (OnlineService::fetchCompletedJobs): this
    // copy holds only the applications the viewer may read, so a stranger's
    // would be 0. Until it answers (and offline), the copy's own count.
    const int served = AppContext::instance()->online() ? AppContext::instance()->online()->completedJobs(userId) : -1;
    out.insert(QStringLiteral("completedJobs"), served >= 0 ? QVariant(served) : scalar(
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

QVariantMap ProfilesService::badgeOf(int userId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT role, verification, verified_company_name FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), userId);
    QString verification, company;
    if (q.exec() && q.next() && q.value(0).toString() == QLatin1String("employer")) {
        verification = fmt::verificationKind(q.value(1));
        if (verification == QLatin1String("company")) company = q.value(2).toString();
    }
    return { { QStringLiteral("verification"), verification }, { QStringLiteral("companyName"), company } };
}

QVariantMap ProfilesService::ownVerification() const
{
    QVariantMap out{ { QStringLiteral("known"), false } };
    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) return out;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT kind, state, company_name, reject_reason, rejected_by, name_changed_from "
        "FROM own_verification WHERE user_id = :me"));
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec() || !q.next()) return out;
    const QString kind = q.value(0).toString(), state = q.value(1).toString();
    const QString company = q.value(2).toString().trimmed(), reason = q.value(3).toString().trimmed();
    const bool renamed = !q.value(5).toString().isEmpty();
    // The website's status lines (website/js/api/verification.js, statusOf),
    // in the wording it uses while asking isn't open (renamedClosed,
    // expiredClosed), which is true either way.
    QString shown, text;
    if (state == QLatin1String("unverified")) {
        shown = state;
        text = tr("Not verified");
    } else if (state == QLatin1String("pending") && kind == QLatin1String("person") && renamed) {
        shown = QStringLiteral("renamed");
        text = tr("You changed your name, so your badge is off until a moderator checks it again.");
    } else if (state == QLatin1String("pending")) {
        shown = state;
        text = tr("Waiting for a moderator");
    } else if (state == QLatin1String("verified")) {
        shown = state;
        text = kind == QLatin1String("person") ? tr("Verified person")
             : company.isEmpty()               ? tr("Verified company")
                                               : tr("Verified company · %1").arg(company);
    } else if (state == QLatin1String("rejected") && q.value(4).toString() == QLatin1String("expired")) {
        shown = QStringLiteral("expired");
        text = tr("Nobody reviewed your request within 30 days, so it was closed and your documents will be "
                  "deleted.");
    } else if (state == QLatin1String("rejected")) {
        shown = state;
        text = reason.isEmpty() ? tr("Not approved") : tr("Not approved: %1").arg(reason);
    } else {
        return out;   // a state this version doesn't know
    }
    out.insert(QStringLiteral("known"), true);
    out.insert(QStringLiteral("state"), shown);
    out.insert(QStringLiteral("kind"), kind);
    out.insert(QStringLiteral("text"), text);
    out.insert(QStringLiteral("verified"), shown == QLatin1String("verified"));
    // Asking and uploading on the website may not be open yet (the website's
    // VERIFICATION_OPEN): neither the texts nor the button promise them, and
    // the website says what it offers.
    out.insert(QStringLiteral("actionText"), tr("Open on the website"));
    return out;
}

QVariantMap ProfilesService::adultCheck() const
{
    // An online employer whose year of birth is missing (an account from
    // before sign-up asked employers for one) or says under 18: the server
    // publishes none of their jobs and starts no chat with anyone under 18
    // until they confirm 18 or over (hint adult_unconfirmed).
    QVariantMap out{ { QStringLiteral("needed"), false }, { QStringLiteral("under18"), false } };
    const int me = m_session ? m_session->currentUserId() : 0;
    OnlineService* online = AppContext::instance()->online();
    if (me <= 0 || !online || !online->active() || m_session->currentUserRole() != QLatin1String("employer"))
        return out;
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT birth_year FROM profiles WHERE user_id = :me"));
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec() || !q.next()) return out;
    if (q.value(0).isNull() || q.value(0).toInt() <= 0) {
        out.insert(QStringLiteral("needed"), true);
        return out;
    }
    const int thisYear = SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());
    if (thisYear - q.value(0).toInt() - 1 < 18) out.insert(QStringLiteral("under18"), true);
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
