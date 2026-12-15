#include "services/SafetyService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "core/Settings.h"
#include "database/Database.h"
#include "utils/Formatting.h"
#include "services/ApplicationsService.h"
#include "services/NotificationsService.h"

#include <QDate>
#include <QRegularExpression>
#include <QTimeZone>
#include <QSqlError>
#include <QSqlQuery>
#include <QVariantMap>

namespace mw {

namespace {
const QStringList kTargetKinds = { QStringLiteral("job"), QStringLiteral("user"), QStringLiteral("message"),
                                   QStringLiteral("post"), QStringLiteral("comment"), QStringLiteral("review") };
}

SafetyService::SafetyService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
    if (m_session) connect(m_session, &Session::changed, this, &SafetyService::changed);
}

int SafetyService::me() const
{
    return m_session ? m_session->currentUserId() : 0;
}

bool SafetyService::block(int userId)
{
    if (me() <= 0 || userId <= 0 || userId == me()) {
        emit failed(QStringLiteral("You can't block this account."));
        return false;
    }
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT OR IGNORE INTO blocked_users(blocker_id, blocked_id, created_at) VALUES(:me, :them, :now)"));
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":them"), userId);
    q.bindValue(QStringLiteral(":now"), Database::now());
    if (!q.exec()) {
        qWarning("SafetyService::block: %s", qUtf8Printable(q.lastError().text()));
        emit failed(QStringLiteral("Couldn't block this user. Please try again."));
        return false;
    }
    // Applications between the two that haven't started can't go anywhere
    // now: the employer no longer sees the worker. Close them on both sides,
    // as each party may (the worker withdraws, the employer declines), so
    // neither is left waiting on the other. Work under way is left alone.
    QSqlQuery w = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='withdrawn', updated_at=:now "
        "WHERE worker_id=:me AND status IN ('pending','accepted') "
        "  AND job_id IN (SELECT id FROM jobs WHERE employer_id=:them)"));
    QSqlQuery r = Database::prepared(QStringLiteral(
        "UPDATE applications SET status='rejected', updated_at=:now "
        "WHERE worker_id=:them AND status IN ('pending','accepted') "
        "  AND job_id IN (SELECT id FROM jobs WHERE employer_id=:me)"));
    bool closed = false;
    for (QSqlQuery* u : { &w, &r }) {
        u->bindValue(QStringLiteral(":me"), me());
        u->bindValue(QStringLiteral(":them"), userId);
        u->bindValue(QStringLiteral(":now"), Database::now());
        if (!u->exec()) qWarning("SafetyService::block: applications: %s", qUtf8Printable(u->lastError().text()));
        else closed = closed || u->numRowsAffected() > 0;
    }
    if (closed) {
        if (auto* app = AppContext::instance())
            if (app->applications()) emit app->applications()->applicationsChanged();
    }
    emit blocked(userId);
    emit changed();
    return true;
}

bool SafetyService::unblock(int userId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "DELETE FROM blocked_users WHERE blocker_id=:me AND blocked_id=:them"));
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":them"), userId);
    if (!q.exec()) {
        qWarning("SafetyService::unblock: %s", qUtf8Printable(q.lastError().text()));
        emit failed(QStringLiteral("Couldn't unblock this user. Please try again."));
        return false;
    }
    emit changed();
    return true;
}

bool SafetyService::isBlocked(int userId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM blocked_users WHERE blocker_id=:me AND blocked_id=:them"));
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":them"), userId);
    return q.exec() && q.next();
}

bool SafetyService::report(const QString& targetKind, int targetId,
                           const QString& reason, const QString& details)
{
    if (me() <= 0) {
        emit failed(QStringLiteral("Sign in to report content."));
        return false;
    }
    if (!kTargetKinds.contains(targetKind) || targetId <= 0) {
        emit failed(QStringLiteral("This item can't be reported."));
        return false;
    }
    const QString why = reason.trimmed();
    if (why.isEmpty()) {
        emit failed(QStringLiteral("Choose a reason for the report."));
        return false;
    }
    if (hasReported(targetKind, targetId)) {
        emit failed(QStringLiteral("You've already reported this."));
        return false;
    }
    const QString extra = details.trimmed();
    if (extra.size() > kMaxReportDetails) {
        emit failed(QStringLiteral("Keep the details to %1 characters or fewer.").arg(kMaxReportDetails));
        return false;
    }
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO reports(reporter_id, target_kind, target_id, reason, created_at) "
        "VALUES(:me, :kind, :id, :reason, :now)"));
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":kind"), targetKind);
    q.bindValue(QStringLiteral(":id"), targetId);
    q.bindValue(QStringLiteral(":reason"), extra.isEmpty() ? why : why + QStringLiteral(": ") + extra);
    q.bindValue(QStringLiteral(":now"), Database::now());
    if (!q.exec()) {
        qWarning("SafetyService::report: %s", qUtf8Printable(q.lastError().text()));
        emit failed(QStringLiteral("Couldn't send the report. Please try again."));
        return false;
    }
    emit reported(targetKind, targetId);
    emit changed();
    return true;
}

bool SafetyService::hasReported(const QString& targetKind, int targetId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM reports WHERE reporter_id=:me AND target_kind=:kind AND target_id=:id"));
    q.bindValue(QStringLiteral(":me"), me());
    q.bindValue(QStringLiteral(":kind"), targetKind);
    q.bindValue(QStringLiteral(":id"), targetId);
    return q.exec() && q.next();
}

bool SafetyService::privateProfile() const
{
    if (me() <= 0) return false;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT private_profile FROM profiles WHERE user_id=:me"));
    q.bindValue(QStringLiteral(":me"), me());
    return q.exec() && q.next() && q.value(0).toInt() != 0;
}

void SafetyService::setPrivateProfile(bool on)
{
    if (me() <= 0 || on == privateProfile()) return;
    // Under 18 the profile is always private (the server refuses it too, hint
    // minor_private), so it is never turned off here.
    if (!on && meUnder18()) {
        emit failed(refusalText(QStringLiteral("minor_private")));
        emit changed();   // the switch goes back to on
        return;
    }
    const QString oldName = displayNameFor(me());
    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE profiles SET private_profile=:on WHERE user_id=:me"));
    q.bindValue(QStringLiteral(":on"), on ? 1 : 0);
    q.bindValue(QStringLiteral(":me"), me());
    if (!q.exec()) {
        qWarning("SafetyService::setPrivateProfile: %s", qUtf8Printable(q.lastError().text()));
        emit failed(QStringLiteral("Couldn't save your privacy setting."));
        return;
    }
    // Every list masks the name when it is shown, but notification texts
    // were written with the name of the time: the ones from this person
    // (actor_id, found for older ones where it can be told) take the name
    // they now go by. Nothing else in anyone's notifications is touched.
    // (Online, the server does the same.)
    if (auto* notif = AppContext::instance()->notifications())
        notif->renameActor(me(), oldName, displayNameFor(me()));
    emit changed();
}

QVariantList SafetyService::blockedUsers() const
{
    QVariantList out;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.id, u.full_name, COALESCE(u.avatar_color, ''), COALESCE(p.private_profile, 0) "
        "FROM blocked_users b JOIN users u ON u.id=b.blocked_id LEFT JOIN profiles p ON p.user_id = u.id "
        "WHERE b.blocker_id=:me ORDER BY b.created_at DESC"));
    q.bindValue(QStringLiteral(":me"), me());
    if (!q.exec()) return out;
    while (q.next()) {
        out.append(QVariantMap{ { QStringLiteral("id"), q.value(0).toInt() },
                                // A private profile shows as "First L." here too.
                                { QStringLiteral("name"), q.value(3).toInt() != 0 ? maskedName(q.value(1).toString())
                                                                                  : q.value(1).toString() },
                                { QStringLiteral("avatarColor"), q.value(2).toString() } });
    }
    return out;
}

bool SafetyService::blockedEitherWay(int a, int b)
{
    if (a <= 0 || b <= 0) return false;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM blocked_users WHERE (blocker_id=:a AND blocked_id=:b) "
        "OR (blocker_id=:b AND blocked_id=:a)"));
    q.bindValue(QStringLiteral(":a"), a);
    q.bindValue(QStringLiteral(":b"), b);
    return q.exec() && q.next();
}

int SafetyService::yearInPrague(const QDateTime& at)
{
    // Without time zone data, UTC+1 stands in: Prague is on it all winter,
    // so the year still turns over at the same moment.
    static const QTimeZone prague = QTimeZone(QByteArrayLiteral("Europe/Prague")).isValid()
        ? QTimeZone(QByteArrayLiteral("Europe/Prague")) : QTimeZone(3600);
    return at.toTimeZone(prague).date().year();
}

int SafetyService::currentYear() const
{
    return yearInPrague(QDateTime::currentDateTimeUtc());
}

int SafetyService::ageOf(int userId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT birth_year FROM profiles WHERE user_id=:id"));
    q.bindValue(QStringLiteral(":id"), userId);
    if (!q.exec() || !q.next() || q.value(0).isNull()) return -1;
    const int year = q.value(0).toInt();
    if (year <= 0) return -1;
    // Only the year is stored, so count conservatively: someone born in 2011
    // is treated as 14 throughout 2026, never as older than they might be.
    return yearInPrague(QDateTime::currentDateTimeUtc()) - year - 1;
}

int SafetyService::maxJobAgeFor(int userId, const QString& role)
{
    if (role != QLatin1String("worker")) return 999;
    const int age = ageOf(userId);
    return age < 0 ? 999 : age;
}

bool SafetyService::meUnder18() const
{
    const int me = m_session ? m_session->currentUserId() : 0;
    return me > 0 && isMinor(me);
}

QString SafetyService::privateProfileHelp(bool online) const
{
    // Under 18 there is nothing to choose: the profile is always private.
    if (meUnder18())
        return tr("You're under 18, so your profile is always private: only people you've applied to, "
                  "chatted with or reviewed see it.");
    if (!online) return tr("Other people see only your first name and initial, for example Eva N.");
    return tr("Off (public profile): signed-in members see your full name, profile text, skills, location, "
              "experience, reviews and posts, and if you're 18 or over, so can anyone on the web without "
              "signing in. On (private profile): everyone sees only your first name and initial, for example "
              "Eva N., and people who aren't signed in don't see your profile at all. People who aren't "
              "signed in never see the profile of anyone under 18, whatever this setting says.")
           + QLatin1Char(' ')
           + tr("New profiles start private. Turn it off to show your full name and profile to signed-in members.");
}

bool SafetyService::isMinor(int userId)
{
    const int age = ageOf(userId);
    return age >= 0 && age < 18;
}

bool SafetyService::isMinorSender(int userId)
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT role FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), userId);
    return q.exec() && q.next() && q.value(0).toString() == QLatin1String("worker") && isMinor(userId);
}

QString SafetyService::contactRefusal(int sender, int other, bool newConversation)
{
    if (!isMinor(other)) return {};
    // The limit after reports holds whatever the sender's own age: an
    // account that counts as under 18 (a self-declared birth year) is
    // limited too (server: 20261227000000_safety_highs.sql).
    if (accountReporters(sender) >= kRestrictReports) return QStringLiteral("restricted");
    if (isMinorSender(sender)) return {};
    if (!newConversation) return {};
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT EXISTS(SELECT 1 FROM applications a JOIN jobs j ON j.id = a.job_id "
        "              WHERE a.worker_id = :other AND j.employer_id = :sender AND a.status <> 'withdrawn') "
        "    OR EXISTS(SELECT 1 FROM messages m JOIN conversations c ON c.id = m.conversation_id "
        "              WHERE m.sender_id = :other "
        "                AND ((c.user_a = :sender AND c.user_b = :other) OR (c.user_a = :other AND c.user_b = :sender)))"));
    q.bindValue(QStringLiteral(":sender"), sender);
    q.bindValue(QStringLiteral(":other"), other);
    if (q.exec() && q.next() && q.value(0).toInt() != 0) return {};
    return QStringLiteral("minor_contact");
}

int SafetyService::accountReporters(int userId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT COUNT(DISTINCT r.reporter_id) FROM reports r "
        "WHERE r.reporter_id <> :u "
        "  AND ((r.target_kind = 'user' AND r.target_id = :u) "
        "    OR (r.target_kind = 'message' AND r.target_id IN (SELECT id FROM messages WHERE sender_id = :u)))"));
    q.bindValue(QStringLiteral(":u"), userId);
    return q.exec() && q.next() ? q.value(0).toInt() : 0;
}

bool SafetyService::jobHiddenByReports(int jobId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT j.hidden, (SELECT COUNT(DISTINCT rp.reporter_id) FROM reports rp "
        "                  WHERE rp.target_kind = 'job' AND rp.target_id = j.id AND rp.reporter_id <> j.employer_id) "
        "FROM jobs j WHERE j.id = :id"));
    q.bindValue(QStringLiteral(":id"), jobId);
    return q.exec() && q.next() && (q.value(0).toInt() != 0 || q.value(1).toInt() >= kAutoHideReports);
}

bool SafetyService::repostsHiddenJob(int employerId, int exceptJobId, const QString& title,
                                     const QString& description)
{
    const auto key = [](const QString& text) {
        QString out;
        for (const QChar c : text)
            if (c.isLetterOrNumber()) out += c.toLower();
        return out;
    };
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, title, description FROM jobs WHERE employer_id = :emp AND id <> :except"));
    q.bindValue(QStringLiteral(":emp"), employerId);
    q.bindValue(QStringLiteral(":except"), exceptJobId);
    if (!q.exec()) return false;
    // Empty text (nothing but punctuation, say) is never "the same".
    const QString t = key(title), d = key(description);
    while (q.next()) {
        const bool same = (!t.isEmpty() && key(q.value(1).toString()) == t)
                          || (!d.isEmpty() && key(q.value(2).toString()) == d);
        if (same && jobHiddenByReports(q.value(0).toInt())) return true;
    }
    return false;
}

QString SafetyService::refusalText(const QString& hint)
{
    if (hint == QLatin1String("minor_contact"))
        return tr("To keep young people safe, adults can only start a chat with someone under 18 "
                  "who applied to one of their jobs or wrote to them first.");
    if (hint == QLatin1String("minor_reply_needed"))
        return tr("Your year of birth was corrected, so you now count as an adult here. To keep young people "
                  "safe, you can write to this person again once they write to you.");
    if (hint == QLatin1String("restricted"))
        return tr("Several people reported this account, so it can't message anyone under 18 "
                  "until a Gigvanta moderator has reviewed the reports.");
    if (hint == QLatin1String("rate_limit"))
        return tr("You're sending a lot in a short time. The rest waits here and goes out later, as the limit allows.");
    if (hint == QLatin1String("contact_rate_limit"))
        return tr("You're starting a lot of chats in a short time. Wait a little and try again.");
    if (hint == QLatin1String("job_hidden"))
        return tr("This job was hidden after reports. Nobody can be hired for it until a moderator has reviewed it.");
    if (hint == QLatin1String("job_hidden_locked"))
        return tr("This job was hidden after reports. It can't be edited or deleted until a moderator has "
                  "reviewed it, but you can close it.");
    if (hint == QLatin1String("repost"))
        return tr("A job with this title or description was hidden after reports, so it can't be posted again "
                  "until a moderator has reviewed it.");
    if (hint == QLatin1String("blocked"))
        return tr("One of you has blocked the other, so this application can't go ahead.");
    // A Gigvanta admin suspended the account (20261227100100_suspension.sql).
    if (hint == QLatin1String("suspended"))
        return tr("Your account is suspended, so you can't post, message, apply or change your profile. "
                  "To ask about it, write to Gigvanta support on gigvanta.eu/#/support.");
    // When the work is (20261217000000_job_schedules.sql, 20261217000100_ended_jobs.sql).
    if (hint == QLatin1String("youth_hours"))
        return tr("Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for "
                  "people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.");
    // The same hours while someone under 18 is working on the job, whatever
    // its minimum age (20261218000000_youth_hours_started.sql).
    if (hint == QLatin1String("youth_hours_started"))
        return tr("Someone under 18 is working on this job, so it can't ask for work between 22:00 and 06:00, "
                  "shifts over 8 hours or over 40 hours a week. Change the times, or confirm completion first.");
    if (hint == QLatin1String("job_ended"))
        return tr("This job's last day has passed. Change the dates before you open it again.");
    if (hint == QLatin1String("bad_schedule"))
        return tr("The dates or times of this job can't be saved. Check them and try again.");
    // Listing quality (20261229000000_listing_quality.sql).
    if (hint == QLatin1String("job_title_short"))
        return tr("The title is too short. Use at least 8 characters and 2 words that say what the work is.");
    if (hint == QLatin1String("job_description_short"))
        return tr("The description is too short. Write at least 120 letters and digits (spaces count, punctuation doesn't) and 20 words: the tasks, the place, "
                  "who the job suits and what to bring.");
    if (hint == QLatin1String("job_description_repetitive"))
        return tr("The description repeats itself or the title. Describe the tasks, the place, who the job suits "
                  "and what to bring.");
    if (hint == QLatin1String("job_schedule_incomplete"))
        return tr("Say when the work is: the date or the days with start and end times, or for a flexible job how "
                  "much time it takes.");
    if (hint == QLatin1String("job_schedule_unrealistic"))
        return tr("A job can ask for at most 48 hours of work in any 7 days.");
    if (hint == QLatin1String("job_pay_unrealistic"))
        return tr("Check the pay: hourly pay must be at least the Czech minimum wage and at most 2000 Kč; "
                  "a fixed pay at least the minimum wage for all the hours of work (for a flexible job, the hours "
                  "its schedule details start with) and at most 200000 Kč.");
    // Employers are 18 or over (20261224100000_minor_privacy.sql).
    if (hint == QLatin1String("adult_unconfirmed"))
        return tr("Employers on Gigvanta must be 18 or over. Confirm your year of birth in Settings first.");
    if (hint == QLatin1String("employer_under_18"))
        return tr("Employers on Gigvanta must be 18 or over.");
    if (hint == QLatin1String("birth_year_set"))
        return tr("Your year of birth is already saved.");
    if (hint == QLatin1String("bad_year"))
        return tr("Enter the year you were born, e.g. 1990.");
    // Work and reviews (20261224200000_review_safety.sql).
    if (hint == QLatin1String("before_start"))
        return tr("This job hasn't reached its first day yet. The work can be started, and confirmed complete, "
                  "from that day.");
    if (hint == QLatin1String("not_confirmed"))
        return tr("You can review this person once they confirm the job happened.");
    if (hint == QLatin1String("reason_refused"))
        return tr("You can't write to this person, so the work can only be cancelled without a reason. "
                  "Clear the reason and try again.");
    // A job waiting for a moderator's review (20261229000500_review_hold_fixes.sql).
    if (hint == QLatin1String("job_under_review"))
        return tr("This job is waiting for a moderator's review. You can accept applications and start work once "
                  "it is approved.");
    // At most 3 listings waiting at once before an employer is trusted (20261229000600_review_followups.sql).
    if (hint == QLatin1String("listing_pending_limit"))
        return tr("Three of your jobs are already waiting for a Gigvanta moderator. Once they are checked you can "
                  "publish more; until then, save this one as a draft.");
    // A limited account (20261227000000_safety_highs.sql).
    if (hint == QLatin1String("comment_refused"))
        return tr("You can't write to this person, so the review can only be left without a comment. "
                  "Clear the comment and try again.");
    if (hint == QLatin1String("restricted_comment"))
        return tr("Several people reported this account, so it can't comment on posts by anyone under 18 "
                  "until a Gigvanta moderator has reviewed the reports.");
    if (hint == QLatin1String("name_locked"))
        return tr("Several people reported this account, so its name can't be changed until a Gigvanta "
                  "moderator has reviewed the reports.");
    if (hint == QLatin1String("job_text_locked"))
        return tr("Several people reported this account, so a job that someone under 18 applied to or chats "
                  "about can't be changed (its text, pay, dates or other details) until a Gigvanta moderator has "
                  "reviewed the reports. You can still close the job, raise its minimum age or delete it.");
    // Profiles under 18, teens' chats, unavailable accounts, published jobs,
    // re-applying and a reported profile's text (stage 1 of the safety plan).
    if (hint == QLatin1String("minor_private"))
        return tr("People under 18 always have a private profile on Gigvanta.");
    if (hint == QLatin1String("teen_reply_needed"))
        return tr("You can send one message to someone under 18 you haven't talked to before. "
                  "Wait for their reply before you write again.");
    // A 429 with details "minor_chat": new chats between young people, per day.
    if (hint == QLatin1String("minor_chat"))
        return tr("You've started as many new chats with other young people as you can today. Try again tomorrow.");
    if (hint == QLatin1String("unavailable"))
        return tr("This person isn't available, so you can't start a chat with them.");
    if (hint == QLatin1String("no_back_to_draft"))
        return tr("A published job can't go back to being a draft. You can close it instead.");
    if (hint == QLatin1String("reopen_limit"))
        return tr("You've applied again to this job twice already, so you can't apply again.");
    if (hint == QLatin1String("profile_text_locked"))
        return tr("A Gigvanta moderator limited this account, so your profile text, location, skills and experience "
                  "are hidden and can't be changed until the limit is lifted.");
    // Moderators (20261223000000_admin_followups.sql, 20261227100100_suspension.sql).
    if (hint == QLatin1String("not_moderator"))
        return tr("Only Gigvanta moderators can do this.");
    if (hint == QLatin1String("moderator_minor"))
        return tr("Moderators must be 18 or over.");
    // 20261228000700_existence_and_ratings.sql
    if (hint == QLatin1String("moderator_year_missing"))
        return tr("This account has no year of birth, and moderators must have given one. The account holder can "
                  "add it, then try again.");
    return {};
}

bool SafetyService::hasContactDetails(const QString& text)
{
    static const QRegularExpression email(QStringLiteral("[\\w.%+-]+@[\\w-]+(\\.[\\w-]+)*\\.[A-Za-z]{2,}"));
    static const QRegularExpression link(QStringLiteral(
        "(https?://|www\\.)\\S+|\\b[\\w-]+\\.(com|cz|sk|eu|net|org|info|io|me|app|link|ly|gg|to)\\b"),
        QRegularExpression::CaseInsensitiveOption);
    // Nine or more digits in a row, give or take spaces, dots, dashes,
    // brackets and a leading +: a phone number, not a price or a date.
    static const QRegularExpression phone(QStringLiteral("\\+?\\d[\\d\\s().-]{7,}\\d"));
    if (email.match(text).hasMatch() || link.match(text).hasMatch()) return true;
    auto it = phone.globalMatch(text);
    while (it.hasNext()) {
        const QString run = it.next().captured(0);
        int digits = 0;
        for (const QChar c : run) digits += c.isDigit() ? 1 : 0;
        if (digits >= 9) return true;
    }
    return false;
}

QString SafetyService::jobVisibilityClause()
{
    return QStringLiteral(
        "  AND j.employer_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id=:me) "
        "  AND j.employer_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id=:me) "
        "  AND NOT EXISTS(SELECT 1 FROM reports rp WHERE rp.target_kind='job' AND rp.target_id=j.id "
        "                 AND rp.reporter_id=:me) "
        "  AND (SELECT COUNT(DISTINCT rp.reporter_id) FROM reports rp "
        "       WHERE rp.target_kind='job' AND rp.target_id=j.id) < :hideAt "
        "  AND j.min_age <= :maxAge "
        "  AND j.hidden = 0 "
        "  AND instr(COALESCE(:prohibited,''), '|' || COALESCE(j.category,'') || '|') = 0 ");
}

void SafetyService::bindJobVisibility(QSqlQuery& q, int viewerId, const QString& viewerRole)
{
    q.bindValue(QStringLiteral(":me"), viewerId);
    q.bindValue(QStringLiteral(":hideAt"), kAutoHideReports);
    q.bindValue(QStringLiteral(":maxAge"), maxJobAgeFor(viewerId, viewerRole));
    q.bindValue(QStringLiteral(":prohibited"), prohibitedCategoriesKey());
}

QString SafetyService::prohibitedCategoriesKey()
{
    // The categories this user chose not to see (Settings > Safety), as
    // "|A|B|" so one instr() in jobVisibilityClause() can test membership.
    AppContext* app = AppContext::instance();
    const QStringList cats = app && app->settings() ? app->settings()->prohibitedCategories()
                                                    : QStringList{};
    if (cats.isEmpty()) return QString();
    return QLatin1Char('|') + cats.join(QLatin1Char('|')) + QLatin1Char('|');
}

bool SafetyService::categoryProhibited(const QString& category)
{
    const QString key = prohibitedCategoriesKey();
    return !key.isEmpty() && key.contains(QLatin1Char('|') + category + QLatin1Char('|'));
}

QString SafetyService::contentVisibilityClause(const QString& alias, const QString& kind)
{
    // alias and kind come from code, never from users. `hidden` is the
    // server's moderation flag (online accounts, where other people's reports
    // never reach this database); the report count covers offline data.
    return QStringLiteral(
        "  AND %1.deleted = 0 "
        "  AND %1.hidden = 0 "
        "  AND %1.author_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id=:me) "
        "  AND %1.author_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id=:me) "
        "  AND NOT EXISTS(SELECT 1 FROM reports rc WHERE rc.target_kind='%2' AND rc.target_id=%1.id "
        "                 AND rc.reporter_id=:me) "
        "  AND (SELECT COUNT(DISTINCT rc.reporter_id) FROM reports rc "
        "       WHERE rc.target_kind='%2' AND rc.target_id=%1.id) < :hideAt ").arg(alias, kind);
}

QString SafetyService::visibleRatingExpr(const QString& target)
{
    // target comes from code, never from users.
    return QStringLiteral(
        "COALESCE((SELECT AVG(rv.rating) FROM reviews rv WHERE rv.target_id=%1 "
        "  AND rv.reviewer_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id=:me) "
        "  AND rv.reviewer_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id=:me) %2), 0)")
        .arg(target, reviewShownClause(QStringLiteral("rv")));
}

QString SafetyService::reviewShownClause(const QString& alias)
{
    // alias comes from code. `hidden` (after reports) and `deleted` (by a
    // moderator) are the server's; offline, three people reporting a review
    // here (not its writer) hide it, as for posts.
    return QStringLiteral(
        " AND %1.hidden = 0 AND %1.deleted = 0 "
        " AND (SELECT COUNT(DISTINCT rr.reporter_id) FROM reports rr WHERE rr.target_kind = 'review' "
        "      AND rr.target_id = %1.id AND rr.reporter_id <> %1.reviewer_id) < %2 ").arg(alias).arg(kAutoHideReports);
}

void SafetyService::bindContentVisibility(QSqlQuery& q, int viewerId)
{
    q.bindValue(QStringLiteral(":me"), viewerId);
    q.bindValue(QStringLiteral(":hideAt"), kAutoHideReports);
}

QString SafetyService::maskedName(const QString& fullName)
{
    const QStringList parts = fullName.split(QLatin1Char(' '), Qt::SkipEmptyParts);
    if (parts.size() < 2) return fullName;
    return parts.first() + QLatin1Char(' ') + fmt::firstCharacter(parts.last()) + QLatin1Char('.');
}

QString SafetyService::displayNameFor(int userId)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.full_name, COALESCE(p.private_profile, 0) "
        "FROM users u LEFT JOIN profiles p ON p.user_id = u.id WHERE u.id = :id"));
    q.bindValue(QStringLiteral(":id"), userId);
    if (!q.exec() || !q.next()) return QStringLiteral("Someone");
    const QString name = q.value(0).toString();
    return q.value(1).toInt() != 0 ? maskedName(name) : name;
}

} // namespace mw
