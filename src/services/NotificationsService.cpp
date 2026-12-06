#include "services/NotificationsService.h"

#include "core/Session.h"
#include "database/Database.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"

#include <QRegularExpression>
#include <QSqlQuery>
#include <QSqlError>
#include <QVariant>

#include <algorithm>

namespace mw {

NotificationsService::NotificationsService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

void NotificationsService::push(int userId, const QString& kind,
                                const QString& title, const QString& body,
                                int linkId, int actorId)
{
    if (userId <= 0) {
        qWarning("NotificationsService::push: invalid userId");
        return;
    }
    if (kind.isEmpty() || title.isEmpty()) {
        qWarning("NotificationsService::push: kind and title are required");
        return;
    }

    // In an online account's copy the server writes other people's
    // notifications (private.notify); a local row for them would never sync
    // and would only pile up here.
    const bool forSomeoneElse = !m_session || m_session->currentUserId() != userId;
    if (forSomeoneElse && Database::instance().fileName().startsWith(QLatin1String("online-")))
        return;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO notifications (user_id, kind, title, body, link_id, actor_id, read, created_at) "
        "VALUES (:user_id, :kind, :title, :body, :link_id, :actor_id, 0, :created_at)"));
    q.bindValue(QStringLiteral(":user_id"),    userId);
    q.bindValue(QStringLiteral(":kind"),       kind);
    q.bindValue(QStringLiteral(":title"),      title);
    q.bindValue(QStringLiteral(":body"),       body);
    q.bindValue(QStringLiteral(":link_id"),    linkId);
    q.bindValue(QStringLiteral(":actor_id"),   actorId > 0 ? QVariant(actorId) : QVariant());
    q.bindValue(QStringLiteral(":created_at"), Database::now());

    if (!q.exec()) {
        qWarning("NotificationsService::push: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    emit changed();
    if (m_session && m_session->currentUserId() == userId)
        emit unreadCountChanged();
}

void NotificationsService::markAllRead()
{
    if (!m_session || !m_session->loggedIn()) return;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE notifications SET read=1 WHERE user_id=:me AND read=0"));
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());

    if (!q.exec()) {
        qWarning("NotificationsService::markAllRead: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    emit changed();
    emit unreadCountChanged();
}

void NotificationsService::markRead(int notificationId)
{
    if (!m_session || !m_session->loggedIn() || notificationId <= 0) return;

    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE notifications SET read=1 WHERE id=:id AND user_id=:me"));
    q.bindValue(QStringLiteral(":id"), notificationId);
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());

    if (!q.exec()) {
        qWarning("NotificationsService::markRead: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    emit changed();
    emit unreadCountChanged();
}

void NotificationsService::markConversationRead(int conversationId)
{
    if (!m_session || !m_session->loggedIn() || conversationId <= 0) return;

    // A "message" notification links to its conversation (offline the local
    // id; online the sync maps the server's conversation id to it).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE notifications SET read=1 "
        "WHERE user_id=:me AND kind='message' AND link_id=:conv AND read=0"));
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    q.bindValue(QStringLiteral(":conv"), conversationId);

    if (!q.exec()) {
        qWarning("NotificationsService::markConversationRead: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }
    if (q.numRowsAffected() <= 0) return;

    emit changed();
    emit unreadCountChanged();
}

QString NotificationsService::visibleSql()
{
    // Who a notification may be from, as the people blocking hides
    // elsewhere: the other person in a message's conversation; for an
    // employer's "applied"/"withdrew" and for "rated you", the person it
    // says it is from (actor_id); otherwise the employer of the job (the
    // account itself for an employer). Comments are not written across a
    // block in the first place.
    //
    // Notifications from before actor_id (local schema v13, and on the
    // server 20261210000001_notification_actor.sql) name only the job, so
    // for those the person is worked out from the times: the worker on that
    // job whose application was made or changed nearest that time, the
    // reviewer on that job nearest that time, or with no review the
    // employer. When two people are equally near (in the same second) it
    // goes with either one blocked.
    //
    // Each kind is checked against the one person a block row names, so the
    // nearest-in-time search only runs when that person applied to or rated
    // the job: comparing every application on a job with every other one,
    // for every notification, made the bell take seconds on a job with a
    // few hundred applicants.
    static const QString appDist = QStringLiteral(
        "MIN(ABS(%1.created_at - n.created_at), ABS(COALESCE(%1.updated_at, %1.created_at) - n.created_at))");
    static const QString revDist = QStringLiteral("ABS(%1.created_at - n.created_at)");
    static const QString other = QStringLiteral(
        "(CASE WHEN b.blocker_id = :me THEN b.blocked_id ELSE b.blocker_id END)");
    return QStringLiteral(
        "NOT EXISTS (SELECT 1 FROM blocked_users b "
        "  WHERE (b.blocker_id = :me OR b.blocked_id = :me) "
        "    AND (EXISTS (SELECT 1 FROM conversations c "
        "          WHERE n.kind = 'message' AND c.id = n.link_id "
        "            AND (CASE WHEN c.user_a = :me THEN c.user_b ELSE c.user_a END) = %5) "
        "      OR (n.kind IN ('application', 'application_withdrawn', 'new_application', 'review') "
        "          AND n.actor_id = %5) "
        "      OR EXISTS (SELECT 1 FROM applications a "
        "          WHERE n.kind IN ('application', 'application_withdrawn', 'new_application') "
        "            AND n.actor_id IS NULL "
        "            AND a.job_id = n.link_id AND a.worker_id = %5 "
        "            AND %1 = (SELECT MIN(%2) FROM applications a2 WHERE a2.job_id = n.link_id)) "
        "      OR EXISTS (SELECT 1 FROM reviews r "
        "          WHERE n.kind = 'review' AND n.actor_id IS NULL "
        "            AND r.job_id = n.link_id AND r.target_id = :me AND r.reviewer_id = %5 "
        "            AND %3 = (SELECT MIN(%4) FROM reviews r2 "
        "                      WHERE r2.job_id = n.link_id AND r2.target_id = :me)) "
        "      OR EXISTS (SELECT 1 FROM jobs j "
        "          WHERE j.id = n.link_id AND j.employer_id = %5 "
        "            AND (n.kind IN ('application_status', 'job', 'job_closed', 'job_removed', 'job_hidden') "
        "                 OR (n.kind = 'review' AND n.actor_id IS NULL "
        "                     AND NOT EXISTS (SELECT 1 FROM reviews r3 "
        "                       WHERE r3.job_id = n.link_id AND r3.target_id = :me))))))")
        .arg(appDist.arg(QLatin1String("a")), appDist.arg(QLatin1String("a2")),
             revDist.arg(QLatin1String("r")), revDist.arg(QLatin1String("r2")), other);
}

namespace {

const QString kMessagePrefix = QStringLiteral("New message from ");
const QString kFormerMember = QStringLiteral("Former member");
const QRegularExpression& localReview()
{
    // The app's own review text; the name is everything between the fixed
    // words and the final full stop.
    static const QRegularExpression rx(QStringLiteral("^(You received a [0-9]+-star review from )(.*)(\\.)$"),
                                       QRegularExpression::DotMatchesEverythingOption);
    return rx;
}

bool isApplication(const QString& kind)
{
    return kind == QLatin1String("application") || kind == QLatin1String("new_application")
           || kind == QLatin1String("application_withdrawn");
}

} // namespace

bool NotificationsService::namesAs(const QString& kind, const QString& title, const QString& body,
                                   const QString& name)
{
    if (name.isEmpty()) return false;
    if (kind == QLatin1String("message")) return title == kMessagePrefix + name;
    if (kind == QLatin1String("comment")) return body.startsWith(name + QStringLiteral(": "));
    if (kind == QLatin1String("review")) {
        const QRegularExpressionMatch m = localReview().match(body);
        return (m.hasMatch() && m.captured(2) == name) || body.startsWith(name + QStringLiteral(" rated you "));
    }
    if (isApplication(kind)) {
        for (const char* words : { " applied to ", " applied again to ", " withdrew their application to ",
                                   " withdrew from " })
            if (body.startsWith(name + QLatin1String(words))) return true;
    }
    return false;
}

QString NotificationsService::nameSlot(const QString& kind, const QString& title, const QString& body,
                                       const QStringList& names)
{
    for (const QString& name : names)
        if (namesAs(kind, title, body, name)) return name;
    // Where the rest of the text is fixed, the name is what is left.
    if (kind == QLatin1String("message"))
        return title.startsWith(kMessagePrefix) ? title.mid(kMessagePrefix.size()) : QString();
    if (kind == QLatin1String("review")) {
        const QRegularExpressionMatch m = localReview().match(body);
        if (m.hasMatch()) return m.captured(2);
    }
    // An application or review: what comes before the template's words (a
    // name doesn't have those in it). A comment can't be cut like this: a
    // name, and the comment, may have ": " in them.
    static const auto opts = QRegularExpression::DotMatchesEverythingOption;
    static const QRegularExpression application(QStringLiteral(
        "^(.+?) (?:applied to|applied again to|withdrew from|withdrew their application to) "), opts);
    static const QRegularExpression review(QStringLiteral("^(.+?) rated you [0-9]+/5 for "), opts);
    const QRegularExpression* rx = isApplication(kind) ? &application
                                   : kind == QLatin1String("review") ? &review : nullptr;
    if (!rx) return QString();
    const QRegularExpressionMatch m = rx->match(body);
    return m.hasMatch() ? m.captured(1) : QString();
}

bool NotificationsService::withName(const QString& kind, QString* title, QString* body, const QString& slot,
                                    const QString& name)
{
    if (slot.isEmpty()) return false;
    if (kind == QLatin1String("message")) {
        if (*title != kMessagePrefix + slot) return false;
        *title = kMessagePrefix + name;
        return true;
    }
    if (kind == QLatin1String("review")) {
        const QRegularExpressionMatch m = localReview().match(*body);
        if (m.hasMatch() && m.captured(2) == slot) {
            *body = m.captured(1) + name + m.captured(3);
            return true;
        }
    }
    if (!body->startsWith(slot)) return false;
    *body = name + body->mid(slot.size());
    return true;
}

QStringList NotificationsService::namesOf(int userId)
{
    QStringList names;
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT full_name FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), userId);
    if (q.exec() && q.next()) {
        const QString full = q.value(0).toString().trimmed();
        names << SafetyService::displayNameFor(userId) << full << SafetyService::maskedName(full);
    }
    names.removeAll(QString());
    names.removeDuplicates();
    std::stable_sort(names.begin(), names.end(), [](const QString& a, const QString& b) { return a.size() > b.size(); });
    return names;
}

QStringList NotificationsService::quotedNames(int actorId, int postId, const QString& body)
{
    // "<name>: <comment>", with one of the actor's comments on that post:
    // the name is what comes before it.
    QStringList out;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT body FROM post_comments WHERE post_id = :p AND author_id = :a"));
    q.bindValue(QStringLiteral(":p"), postId);
    q.bindValue(QStringLiteral(":a"), actorId);
    QStringList suffixes;
    if (q.exec())
        while (q.next()) suffixes << QStringLiteral(": ") + fmt::elide(q.value(0).toString(), 80);
    std::stable_sort(suffixes.begin(), suffixes.end(), [](const QString& a, const QString& b) { return a.size() > b.size(); });
    for (const QString& suffix : std::as_const(suffixes))
        if (body.size() > suffix.size() && body.endsWith(suffix)) out << body.left(body.size() - suffix.size());
    return out;
}

void NotificationsService::attributeTo(int actorId)
{
    // Notifications written before they recorded who they are from: the
    // ones that can be told to be from this person. Never one that a
    // deleted account left saying "Former member".
    QSqlQuery m = Database::prepared(QStringLiteral(
        "UPDATE notifications SET actor_id = :a WHERE actor_id IS NULL AND kind = 'message' AND user_id <> :a "
        "AND title <> :gone AND link_id IN (SELECT c.id FROM conversations c WHERE :a IN (c.user_a, c.user_b) "
        "AND notifications.user_id IN (c.user_a, c.user_b))"));
    m.bindValue(QStringLiteral(":a"), actorId);
    m.bindValue(QStringLiteral(":gone"), kMessagePrefix + kFormerMember);
    if (!m.exec())
        qWarning("NotificationsService::attributeTo: SQL error: %s", qUtf8Printable(m.lastError().text()));

    // A comment that quotes one of theirs or starts with their name; an
    // application or review on a job they applied to or rated that starts
    // with their name, or where they are the only one who could have sent it.
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT n.id, n.kind, n.title, n.body, n.link_id, "
        "  CASE WHEN n.kind = 'comment' THEN 0 "
        "       WHEN n.kind = 'review' THEN (SELECT COUNT(DISTINCT r.reviewer_id) FROM reviews r "
        "                                     WHERE r.job_id = n.link_id AND r.target_id = n.user_id) "
        "       ELSE (SELECT COUNT(*) FROM applications a WHERE a.job_id = n.link_id AND a.worker_id <> n.user_id) END "
        "FROM notifications n WHERE n.actor_id IS NULL AND n.user_id <> :a AND ("
        "  (n.kind = 'comment' AND n.link_id IN (SELECT post_id FROM post_comments WHERE author_id = :a)) "
        "  OR (n.kind IN ('application', 'new_application', 'application_withdrawn') AND n.link_id IN "
        "      (SELECT job_id FROM applications WHERE worker_id = :a AND created_at <= n.created_at)) "
        "  OR (n.kind = 'review' AND n.link_id IN "
        "      (SELECT job_id FROM reviews WHERE reviewer_id = :a AND target_id = n.user_id AND created_at <= n.created_at)))"));
    q.bindValue(QStringLiteral(":a"), actorId);
    if (!q.exec()) {
        qWarning("NotificationsService::attributeTo: SQL error: %s", qUtf8Printable(q.lastError().text()));
        return;
    }
    const QStringList names = namesOf(actorId);
    QList<int> found;
    while (q.next()) {
        const QString kind = q.value(1).toString(), title = q.value(2).toString(), body = q.value(3).toString();
        if (namesAs(kind, title, body, kFormerMember)) continue;
        bool named = false;
        for (const QString& name : names) named = named || namesAs(kind, title, body, name);
        if (named || (kind == QLatin1String("comment") && !quotedNames(actorId, q.value(4).toInt(), body).isEmpty())
            || (kind != QLatin1String("comment") && q.value(5).toInt() == 1))
            found << q.value(0).toInt();
    }
    for (int id : std::as_const(found)) {
        QSqlQuery u = Database::prepared(QStringLiteral("UPDATE notifications SET actor_id = :a WHERE id = :id"));
        u.bindValue(QStringLiteral(":a"), actorId);
        u.bindValue(QStringLiteral(":id"), id);
        if (!u.exec())
            qWarning("NotificationsService::attributeTo: SQL error: %s", qUtf8Printable(u.lastError().text()));
    }
}

void NotificationsService::renameActor(int actorId, const QString& oldName, const QString& name)
{
    if (actorId <= 0) return;
    attributeTo(actorId);
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, kind, title, body, link_id FROM notifications WHERE actor_id = :a AND user_id <> :a"));
    q.bindValue(QStringLiteral(":a"), actorId);
    if (!q.exec()) {
        qWarning("NotificationsService::renameActor: SQL error: %s", qUtf8Printable(q.lastError().text()));
        return;
    }
    // The name they went by until now first, then the names they go by.
    QStringList names = namesOf(actorId);
    if (!oldName.isEmpty()) names.prepend(oldName);
    bool any = false;
    while (q.next()) {
        const QString kind = q.value(1).toString();
        QString title = q.value(2).toString();
        QString body = q.value(3).toString();
        QStringList candidates = names;
        if (kind == QLatin1String("comment")) candidates << quotedNames(actorId, q.value(4).toInt(), body);
        if (!withName(kind, &title, &body, nameSlot(kind, title, body, candidates), name)
            || (title == q.value(2).toString() && body == q.value(3).toString()))
            continue;
        QSqlQuery u = Database::prepared(QStringLiteral(
            "UPDATE notifications SET title = :t, body = :b WHERE id = :id"));
        u.bindValue(QStringLiteral(":t"), title);
        u.bindValue(QStringLiteral(":b"), body);
        u.bindValue(QStringLiteral(":id"), q.value(0));
        if (!u.exec())
            qWarning("NotificationsService::renameActor: SQL error: %s", qUtf8Printable(u.lastError().text()));
        else
            any = true;
    }
    if (any) emit changed();
}

int NotificationsService::unreadCount() const
{
    if (!m_session || !m_session->loggedIn()) return 0;

    // As the list shows them (NotificationsListModel).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT COUNT(*) FROM notifications n WHERE n.user_id=:me AND n.read=0 AND ") + visibleSql());
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());

    if (!q.exec()) {
        qWarning("NotificationsService::unreadCount: SQL error: %s",
                 qUtf8Printable(q.lastError().text()));
        return 0;
    }
    if (!q.next()) return 0;
    return q.value(0).toInt();
}

} // namespace mw
