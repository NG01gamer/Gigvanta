#include "online/SyncEngine.h"

#include "database/Database.h"
#include "online/SupabaseClient.h"
#include "services/JobsService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"

#include <QJsonArray>
#include <QRegularExpression>
#include <QSet>
#include <QSqlError>
#include <QSqlQuery>
#include <QSqlRecord>
#include <QTimer>
#include <QUuid>

namespace mw {

namespace {

constexpr int kPageSize = 500;
constexpr int kPushBatch = 200;
// A pull counts the server's rows complete up to its clock at the first
// page less this. A row's updated_at is when it was written, not when its
// transaction committed: a long server transaction (a migration, a
// moderation job going through many rows) commits rows stamped earlier, and
// a pull that read past them before the commit never reads them again
// (until a full pull). Two minutes covers such transactions, with room for
// a difference between the gateway's clock and the database's; an idle
// copy then stops re-reading recent rows two minutes after the last change.
constexpr int kSettleSecs = 120;
// How long to wait before asking a server without verification again.
constexpr qint64 kVerificationRetryMs = 60 * 60 * 1000;
const QString kEpoch = QStringLiteral("1970-01-01T00:00:00+00:00");
// The name of someone whose profile this copy doesn't have (or may no
// longer show).
constexpr const char* kPlaceholderName = "Gigvanta user";
// At most this often (seconds), being unblocked by someone makes this copy
// pull everything again (see pullMyDetails).
constexpr qint64 kOthersUnblockedPullEvery = 10 * 60;

using Type = SyncEngine::Type;
using Col = SyncEngine::Col;

Col text(const char* name, bool update = false) { return { name, name, Type::Text, {}, true, update }; }
Col integer(const char* name, bool update = false) { return { name, name, Type::Int, {}, true, update }; }
Col real(const char* name, bool update = false) { return { name, name, Type::Real, {}, true, update }; }
Col boolean(const char* name, bool update = false) { return { name, name, Type::Bool, {}, true, update }; }
Col time(const char* name) { return { name, name, Type::Time, {}, false, false }; }
// Pulled only: kept as the server has it, never sent.
Col pulled(const char* name, Type type) { return { name, name, type, {}, false, false }; }
// Sent with a new row and with an edit of it.
Col edited(const char* name, Type type) { return { name, name, type, {}, true, true }; }
// When the row was written here. This computer's clock may be off, so the
// time itself is never sent: the insert says how long ago it was written
// (X-Written-Ago, in seconds by the same clock), and the server counts that
// back from its own time (at most a week). Written offline, it keeps the
// time it was written; sent right away, it gets the server's now.
Col writtenAt()
{
    Col c{ "created_at", "created_at", Type::Time, {}, false, false };
    c.written = true;
    return c;
}

// The X-Written-Ago header for a new row, if it has a written time.
SupabaseClient::Headers writtenAgo(const SyncEngine::RowSpec& spec, const QMap<QString, QVariant>& row)
{
    for (const Col& c : spec.cols) {
        if (!c.written) continue;
        const qint64 at = row.value(c.local).toLongLong();
        if (at <= 0) return {};
        const qint64 agoMs = qMax<qint64>(0, Database::nowMSecs() - at * 1000);
        return { { QByteArrayLiteral("X-Written-Ago"), QByteArray::number(agoMs / 1000.0, 'f', 3) } };
    }
    return {};
}
Col ref(const char* name, const char* table) { return { name, name, Type::Ref, table, true, false }; }

// Report targets live in different tables depending on their kind.
QString reportTargetTable(const QString& kind)
{
    static const QHash<QString, QString> map = {
        { "job", "jobs" }, { "user", "users" }, { "message", "messages" },
        { "post", "posts" }, { "comment", "post_comments" }, { "review", "reviews" } };
    return map.value(kind);
}

// A notification links to the conversation for "message", the post for
// "comment" and for a moderator's "Comment removed by a moderator" (kind
// "moderation", 20261222000000_admins.sql), otherwise the job.
QString notificationLinkTable(const QString& kind, const QString& title)
{
    if (kind == QLatin1String("message")) return QStringLiteral("conversations");
    if (kind == QLatin1String("comment")) return QStringLiteral("posts");
    if (kind == QLatin1String("moderation") && title == QLatin1String("Comment removed by a moderator"))
        return QStringLiteral("posts");
    return QStringLiteral("jobs");
}

// Which local table a polymorphic reference points into for this row.
QString refTable(const QString& ref, const QString& targetKind, const QString& notificationKind,
                 const QString& notificationTitle)
{
    if (ref == QLatin1String("*report")) return reportTargetTable(targetKind);
    if (ref == QLatin1String("*notify")) return notificationLinkTable(notificationKind, notificationTitle);
    return ref;
}

// Columns that may legitimately point at nothing.
bool nullableRef(const QString& table, const QString& col)
{
    return (table == QLatin1String("conversations") && col == QLatin1String("job_id"))
        || (table == QLatin1String("notifications")
            && (col == QLatin1String("link_id") || col == QLatin1String("actor_id")));
}

// Server-side unique keys: when an insert collides, the row already exists on
// the server (e.g. the other person opened the same conversation first), so
// adopt it instead of discarding the local copy.
QStringList uniqueKey(const QString& table)
{
    static const QHash<QString, QStringList> keys = {
        { "applications", { "job_id", "worker_id" } },
        { "reviews", { "job_id", "reviewer_id", "target_id" } },
        { "reports", { "reporter_id", "target_kind", "target_id" } },
        { "conversations", { "user_a", "user_b", "job_id" } },
    };
    return keys.value(table);
}

// The server stamps updated_at itself; re-reading the last few seconds makes
// sure nothing committed at the same moment is skipped (upserts are idempotent).
QString overlapped(const QString& cursor)
{
    QDateTime t = QDateTime::fromSecsSinceEpoch(SyncEngine::parseTime(cursor)).toUTC();
    if (cursor == kEpoch) return cursor;
    return t.addSecs(-5).toString(Qt::ISODate);
}

// A job over the server's limits (jobs_duration_check, jobs_skills_check,
// jobs_location_check) would be refused, and a new one deleted with it. The
// form keeps new jobs within them, but a job saved by an earlier version may
// not be: it is kept here, unsent, and this says what to shorten (empty
// when it is within them).
QString jobTooLongMessage(const QMap<QString, QVariant>& row, bool published)
{
    struct Limit { const char* column; int max; const char* what; };
    static const Limit limits[] = {
        { "duration", JobsService::kMaxDurationLength, QT_TRANSLATE_NOOP("SyncEngine", "schedule details") },
        { "skills", JobsService::kMaxSkillsLength, QT_TRANSLATE_NOOP("SyncEngine", "skills") },
        { "location", JobsService::kMaxLocationLength, QT_TRANSLATE_NOOP("SyncEngine", "location") },
    };
    for (const Limit& l : limits) {
        if (row.value(QString::fromLatin1(l.column)).toString().size() <= l.max) continue;
        const QString title = row.value(QStringLiteral("title")).toString();
        const QString what = SyncEngine::tr(l.what);
        return published
            ? SyncEngine::tr("Your changes to \"%1\" weren't sent: its %2 field is over %3 characters. "
                             "Shorten them in My jobs to send them.").arg(title, what).arg(l.max)
            : SyncEngine::tr("Your job \"%1\" isn't published yet: its %2 field is over %3 characters. "
                             "Shorten them in My jobs to publish it.").arg(title, what).arg(l.max);
    }
    return {};
}

// The `hint` of a refusal from one of the server's safety rules
// (20261211000000_youth_safety.sql), empty for any other.
QString safetyHint(const SupabaseClient::Reply& r)
{
    return r.json.object().value(QStringLiteral("hint")).toString();
}

// The same for a refused write to `table`: a limited account's comment on a
// post by someone under 18 is refused with `restricted` too
// (private.post_comments_safety, 20261227000000_safety_highs.sql), and says
// so, not that it can't message them.
QString safetyHint(const SupabaseClient::Reply& r, const QString& table)
{
    const QString hint = safetyHint(r);
    if (hint == QLatin1String("restricted") && table == QLatin1String("post_comments"))
        return QStringLiteral("restricted_comment");
    return hint;
}

// What to tell the person when the server refuses something they did.
QString refusalMessage(const QString& table)
{
    static const QHash<QString, const char*> text = {
        { "messages", QT_TRANSLATE_NOOP("SyncEngine", "Your message couldn't be delivered. Its text is back in the message box.") },
        { "applications", QT_TRANSLATE_NOOP("SyncEngine", "Your application couldn't be sent. The job may no longer be available.") },
        { "jobs", QT_TRANSLATE_NOOP("SyncEngine", "Your job couldn't be published.") },
        { "posts", QT_TRANSLATE_NOOP("SyncEngine", "Your post couldn't be published.") },
        { "post_comments", QT_TRANSLATE_NOOP("SyncEngine", "Your comment couldn't be published.") },
        { "reviews", QT_TRANSLATE_NOOP("SyncEngine", "Your review couldn't be saved.") },
        { "conversations", QT_TRANSLATE_NOOP("SyncEngine", "That conversation couldn't be started.") },
    };
    return SyncEngine::tr(text.value(table, QT_TRANSLATE_NOOP("SyncEngine", "A change couldn't be saved online and was undone.")));
}

// A value as text, so a number read back from SQLite or JSON (250, 250.0)
// compares equal however it was stored.
QString comparable(const QVariant& v)
{
    if (!v.isValid() || v.isNull()) return {};
    switch (v.typeId()) {
    case QMetaType::Double: case QMetaType::Float: case QMetaType::Int: case QMetaType::LongLong:
    case QMetaType::UInt: case QMetaType::ULongLong: case QMetaType::Bool:
        return QString::number(v.toDouble(), 'g', 15);
    default:
        return v.toString();
    }
}

bool sameValue(const QVariant& a, const QVariant& b) { return comparable(a) == comparable(b); }

} // namespace

qint64 SyncEngine::parseTime(const QString& iso)
{
    // Postgres sends microseconds; Qt parses milliseconds.
    static const QRegularExpression extraDigits(QStringLiteral("(\\.\\d{3})\\d+"));
    QString s = iso;
    s.replace(extraDigits, QStringLiteral("\\1"));
    const QDateTime dt = QDateTime::fromString(s, Qt::ISODateWithMs);
    return dt.isValid() ? dt.toSecsSinceEpoch() : QDateTime::currentSecsSinceEpoch();
}

SyncEngine::SyncEngine(SupabaseClient* client, QObject* parent)
    : QObject(parent)
    , m_client(client)
{
    // Order matters: parents before children, for both push and pull.
    m_rows = {
        { "jobs", "jobs", "employer_id = :me",
          { ref("employer_id", "users"), text("title", true), text("description", true),
            text("category", true), text("location", true), text("payment_type", true),
            real("payment", true), text("duration", true), boolean("remote", true),
            text("skills", true), text("status", true), integer("min_age", true),
            text("duration_kind", true), text("experience_level", true),
            { "hidden", "hidden", Type::Bool, {}, false, false }, time("created_at"),
            // When the work is (all null for a job without a schedule; an
            // empty value here goes as null).
            edited("schedule_kind", Type::OptText), edited("start_date", Type::OptText),
            edited("end_date", Type::OptText), edited("weekdays", Type::IntList),
            edited("start_time", Type::OptText), edited("end_time", Type::OptText),
            // Set by the server: a new employer's first listing waits for a
            // moderator ('pending'), or was declined with a reason
            // (20261229000100_listing_review.sql). Never sent.
            pulled("review_state", Type::OptText), pulled("review_reason", Type::OptText) } },
        { "applications", "applications", "worker_id = :me",
          { ref("job_id", "jobs"), ref("worker_id", "users"), text("cover_message", true),
            text("status", true), real("hours", true), time("created_at"), time("updated_at"),
            // Set by the employer on the website (null when not shortlisted).
            pulled("shortlisted_at", Type::OptTime),
            // Set by the server when the worker confirms the job happened
            // (rpc/confirm_completed): an employer's review waits for it.
            pulled("worker_confirmed_at", Type::OptTime),
            // Cancelled work: the reason goes with the cancel (never on an
            // insert); who cancelled is the server's.
            { "cancel_reason", "cancel_reason", Type::OptText, {}, false, true },
            pulled("cancelled_by", Type::OptText) } },
        { "conversations", "conversations", "user_a = :me OR user_b = :me",
          { ref("user_a", "users"), ref("user_b", "users"), ref("job_id", "jobs"),
            time("last_message_at"),
            // Set by the server: one of the two is under 18, the other not.
            { "minor_adult", "minor_adult", Type::Bool, {}, false, false },
            // Set by the server: the chat was about this job, since deleted
            // (20261227000000_safety_highs.sql). Not the pair's general chat.
            pulled("former_job_id", Type::OptText) } },
        { "messages", "messages", "sender_id = :me",
          { ref("conversation_id", "conversations"), ref("sender_id", "users"), text("body"),
            boolean("read", true), writtenAt() } },
        { "reviews", "reviews", "reviewer_id = :me",
          { ref("job_id", "jobs"), ref("reviewer_id", "users"), ref("target_id", "users"),
            integer("rating"), text("comment"), time("created_at"),
            // Set by the server: the worker confirmed the job happened.
            pulled("confirmed_job", Type::Bool),
            // Set by the server: hidden after reports, removed by a moderator.
            // Only the reviewer still reads such a review (reconcile drops
            // the others'); no list shows it.
            pulled("hidden", Type::Bool), pulled("deleted", Type::Bool) } },
        { "transactions", "transactions", {},
          { ref("application_id", "applications"), real("amount"), time("completed_at") } },
        { "reports", "reports", "reporter_id = :me",
          { ref("reporter_id", "users"), text("target_kind"),
            { "target_id", "target_id", Type::Ref, "*report", true, false },
            text("reason"), time("created_at") } },
        { "posts", "posts", "author_id = :me",
          { ref("author_id", "users"), text("body", true), boolean("deleted", true),
            { "hidden", "hidden", Type::Bool, {}, false, false }, writtenAt() } },
        { "post_comments", "post_comments", "author_id = :me",
          { ref("post_id", "posts"), ref("author_id", "users"), text("body", true),
            boolean("deleted", true), { "hidden", "hidden", Type::Bool, {}, false, false },
            writtenAt() } },
        { "notifications", "notifications", {},
          { ref("user_id", "users"), text("kind"), text("title"), text("body"),
            boolean("read", true), time("created_at"),
            // Pulled only: the job, the conversation for a message, or the
            // post for a comment (so after posts: it may arrive in the same pull).
            { "link_id", "link_id", Type::Ref, "*notify", false, false },
            // Who an "applied", "withdrew" or "rated you" is from (none for
            // the other kinds, older rows, or a deleted account).
            { "actor_id", "actor_id", Type::Ref, "users", false, false } } },
    };
    m_pairs = {
        { "saved_jobs", "saved_jobs", ref("user_id", "users"), ref("job_id", "jobs"), "saved_at", "user_id" },
        { "blocked_users", "blocked_users", ref("blocker_id", "users"), ref("blocked_id", "users"),
          "created_at", "blocker_id" },
        { "post_likes", "post_likes", ref("post_id", "posts"), ref("user_id", "users"), "created_at", "user_id" },
    };
}

// ---- Run loop -----------------------------------------------------------------

void SyncEngine::sync()
{
    if (m_busy) { m_again = true; return; }
    if (!m_client->signedIn() || m_me <= 0) return;
    m_busy = true;
    m_pulledSomething = false;
    m_profilesFullPull = false;
    m_foundVerification = false;
    m_rateLimitedThisRun = false;
    emit busyChanged();
    setGuard(false);   // in case a previous run was interrupted

    QList<Step> steps;
    steps << [this](Next n) { backfillV6(n); };
    steps << [this](Next n) { backfillV16(n); };
    steps << [this](Next n) { seedBases(); n(true); };
    steps << [this](Next n) { pushProfile(n); };
    for (const RowSpec& s : m_rows) {
        if (s.local == QLatin1String("reports") || s.local == QLatin1String("posts")
            || s.local == QLatin1String("post_comments"))
            continue;   // pushed after the pairs below (they may target posts)
        if (s.local == QLatin1String("notifications"))
            steps << [this, s](Next n) { pushNotificationReads(s, n); };
        steps << [this, s](Next n) { pushRows(s, n); };
    }
    for (const RowSpec& s : m_rows) {
        if (s.local == QLatin1String("posts") || s.local == QLatin1String("post_comments"))
            steps << [this, s](Next n) { pushRows(s, n); };
    }
    for (const PairSpec& p : m_pairs) steps << [this, p](Next n) { pushPairs(p, n); };
    for (const RowSpec& s : m_rows) {
        if (s.local == QLatin1String("reports")) steps << [this, s](Next n) { pushRows(s, n); };
    }
    steps << [this](Next n) { pushTombstones(n); };

    const QStringList byId{ QStringLiteral("id") };
    steps << [this, byId](Next n) {
        m_profilesFullPull = cursor(QStringLiteral("profiles")) == kEpoch;
        pullTable("profiles", byId, [this](const QJsonObject& r) { return applyProfile(r); }, n);
    };
    steps << [this](Next n) { pullMyDetails(n); };
    steps << [this](Next n) { pullOwnVerification(n); };
    for (const RowSpec& s : m_rows) {
        steps << [this, s, byId](Next n) {
            pullTable(s.remote, byId, [this, s](const QJsonObject& r) { return applyRow(s, r); }, n);
        };
    }
    for (const PairSpec& p : m_pairs) {
        steps << [this, p](Next n) {
            pullTable(p.remote, { p.a.remote, p.b.remote }, [this, p](const QJsonObject& r) { return applyPair(p, r); }, n);
        };
    }
    // Drop what RLS no longer lets this account see (hidden, blocked, closed),
    // keeping anything the account owns or still references. Applications
    // go when their job was deleted (the server cascades), before the jobs
    // they would otherwise keep.
    // The account's own jobs go too when they are gone from the server
    // (deleted on another device or on the website); the owner always sees
    // their jobs otherwise.
    // Reviews go when hidden after reports or removed by a moderator (only
    // their reviewer still reads them), before the jobs they would keep.
    // Profiles the server no longer shows go back to the placeholder, and
    // placeholders it now shows are fetched.
    for (const char* table : { "applications", "reviews", "jobs", "posts", "post_comments", "profiles" })
        steps << [this, table](Next n) { reconcile(QString::fromLatin1(table), n); };
    run(steps, 0);
}

void SyncEngine::run(QList<Step> steps, int index)
{
    if (index >= steps.size()) { finish(true, {}); return; }
    Step step = steps.at(index);
    step([this, steps, index, gen = m_run](bool ok) {
        if (gen != m_run) return;   // abandoned: another account (or none) is open now
        if (!ok) { finish(false, m_lastError); return; }
        run(steps, index + 1);
    });
}

void SyncEngine::finish(bool ok, const QString& error)
{
    setGuard(false);
    if (m_foundVerification) {
        // The first time this server answered with verification: noted with
        // the "pull every profile again" it needs (unless this run just did),
        // both only here, so a run cut short finds it again next time.
        m_foundVerification = false;
        if (!serverHasVerification()) {
            Database::exec(QStringLiteral("INSERT OR REPLACE INTO meta(key, value) VALUES('verification_seen', '1')"));
            if (!m_profilesFullPull) setCursor(QStringLiteral("profiles"), kEpoch);
        }
    }
    m_busy = false;
    if (ok && !m_rateLimitedThisRun) { m_toldRateLimit = false; m_toldMinorChat = false; }
    if (ok) {
        m_lastSynced = QDateTime::currentDateTime();
        emit synced();
    } else {
        emit failed(error);
    }
    if (m_pulledSomething) emit changed();
    emit busyChanged();
    if (m_again) {
        m_again = false;
        QTimer::singleShot(0, this, &SyncEngine::sync);
    }
}

// ---- Mapping ------------------------------------------------------------------

QString SyncEngine::remoteIdOf(const QString& table, int localId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT remote_id FROM %1 WHERE id = :id").arg(table));
    q.bindValue(QStringLiteral(":id"), localId);
    return (q.exec() && q.next()) ? q.value(0).toString() : QString();
}

std::shared_ptr<QSqlQuery> SyncEngine::statement(const QString& sql) const
{
    if (!m_pageStatements) return std::make_shared<QSqlQuery>(Database::prepared(sql));
    std::shared_ptr<QSqlQuery>& q = (*m_pageStatements)[sql];
    if (q) q->finish();
    else q = std::make_shared<QSqlQuery>(Database::prepared(sql));
    return q;
}

int SyncEngine::localIdOf(const QString& table, const QString& remoteId) const
{
    if (remoteId.isEmpty()) return 0;
    const auto q = statement(QStringLiteral("SELECT id FROM %1 WHERE remote_id = :r").arg(table));
    q->bindValue(QStringLiteral(":r"), remoteId);
    return (q->exec() && q->next()) ? q->value(0).toInt() : 0;
}

int SyncEngine::ensureUser(const QString& remoteId)
{
    if (remoteId.isEmpty()) return 0;
    if (const int id = localIdOf("users", remoteId)) return id;
    // A placeholder until the profile arrives; it can't sign in locally.
    const auto q = statement(QStringLiteral(
        "INSERT INTO users(email, full_name, password_hash, role, avatar_color, created_at, remote_id) "
        "VALUES(:email, :placeholder, '!', 'worker', :color, :now, :r)"));
    q->bindValue(QStringLiteral(":placeholder"), QString::fromLatin1(kPlaceholderName));
    q->bindValue(QStringLiteral(":color"), fmt::stableColor(remoteId));
    q->bindValue(QStringLiteral(":email"), remoteId + QStringLiteral("@users.gigvanta.invalid"));
    q->bindValue(QStringLiteral(":now"), Database::now());
    q->bindValue(QStringLiteral(":r"), remoteId);
    if (!q->exec()) return 0;
    const int id = q->lastInsertId().toInt();
    const auto p = statement(QStringLiteral("INSERT OR IGNORE INTO profiles(user_id) VALUES(:id)"));
    p->bindValue(QStringLiteral(":id"), id);
    p->exec();
    return id;
}

QString SyncEngine::cursor(const QString& table) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT cursor FROM sync_state WHERE table_name = :t"));
    q.bindValue(QStringLiteral(":t"), table);
    return (q.exec() && q.next()) ? q.value(0).toString() : kEpoch;
}

void SyncEngine::setCursor(const QString& table, const QString& value)
{
    // Back to the epoch means everything again: how far back the rows were
    // known to be complete (settled) no longer holds, or the pull would
    // still start from there.
    QSqlQuery q = Database::prepared(value == kEpoch
        ? QStringLiteral("INSERT INTO sync_state(table_name, cursor) VALUES(:t, :c) "
                         "ON CONFLICT(table_name) DO UPDATE SET cursor = excluded.cursor, settled = NULL")
        : QStringLiteral("INSERT INTO sync_state(table_name, cursor) VALUES(:t, :c) "
                         "ON CONFLICT(table_name) DO UPDATE SET cursor = excluded.cursor"));
    q.bindValue(QStringLiteral(":t"), table);
    q.bindValue(QStringLiteral(":c"), value);
    q.exec();
}

QString SyncEngine::settled(const QString& table) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT settled FROM sync_state WHERE table_name = :t"));
    q.bindValue(QStringLiteral(":t"), table);
    return (q.exec() && q.next()) ? q.value(0).toString() : QString();
}

void SyncEngine::setSettled(const QString& table, const QString& value)
{
    // Only ever forward (ISO times in UTC compare as text).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO sync_state(table_name, cursor, settled) VALUES(:t, :epoch, :s) "
        "ON CONFLICT(table_name) DO UPDATE SET settled = excluded.settled "
        "WHERE sync_state.settled IS NULL OR sync_state.settled < excluded.settled"));
    q.bindValue(QStringLiteral(":t"), table);
    q.bindValue(QStringLiteral(":epoch"), kEpoch);
    q.bindValue(QStringLiteral(":s"), value);
    q.exec();
}

void SyncEngine::setGuard(bool on)
{
    Database::exec(QStringLiteral("UPDATE sync_guard SET active = %1").arg(on ? 1 : 0));
}

// ---- What the server had ------------------------------------------------------

// The server's values of a row's editable fields when this copy last saw
// them. A push sends only the fields that differ from these (the ones
// changed here), and a pull fills in a field changed elsewhere unless it was
// changed here too, so two devices editing different fields of one job or
// profile no longer undo each other. Empty when unknown (then a push sends
// every field, as before).
QVariantMap SyncEngine::base(const QString& table, const QString& remoteId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT data FROM sync_base WHERE table_name = :t AND remote_id = :r"));
    q.bindValue(QStringLiteral(":t"), table);
    q.bindValue(QStringLiteral(":r"), remoteId);
    if (!q.exec() || !q.next()) return {};
    return QJsonDocument::fromJson(q.value(0).toString().toUtf8()).object().toVariantMap();
}

void SyncEngine::setBase(const QString& table, const QString& remoteId, const QVariantMap& values)
{
    if (remoteId.isEmpty()) return;
    const auto q = statement(QStringLiteral(
        "INSERT INTO sync_base(table_name, remote_id, data) VALUES(:t, :r, :d) "
        "ON CONFLICT(table_name, remote_id) DO UPDATE SET data = excluded.data"));
    q->bindValue(QStringLiteral(":t"), table);
    q->bindValue(QStringLiteral(":r"), remoteId);
    q->bindValue(QStringLiteral(":d"), QString::fromUtf8(QJsonDocument(QJsonObject::fromVariantMap(values))
                                                             .toJson(QJsonDocument::Compact)));
    q->exec();
}

void SyncEngine::dropBase(const QString& table, const QString& remoteId)
{
    QSqlQuery q = Database::prepared(QStringLiteral("DELETE FROM sync_base WHERE table_name = :t AND remote_id = :r"));
    q.bindValue(QStringLiteral(":t"), table);
    q.bindValue(QStringLiteral(":r"), remoteId);
    q.exec();
}

QVariantMap SyncEngine::takeFromServer(const QString& table, const QString& remoteId, bool dirty,
                                       const QVariantMap& local, const QVariantMap& server) const
{
    if (!dirty) return server;
    const QVariantMap known = base(table, remoteId);
    QVariantMap out;
    for (auto it = server.cbegin(); it != server.cend(); ++it) {
        // Unchanged here since the server's last version: take the new one.
        if (known.contains(it.key()) && sameValue(local.value(it.key()), known.value(it.key())))
            out.insert(it.key(), it.value());
    }
    return out;
}

QVariant SyncEngine::fromJson(const Col& c, const QJsonValue& v)
{
    switch (c.type) {
    case Type::Text: return v.toString();
    case Type::Int:  return v.toInteger();
    case Type::Real: return v.isNull() ? QVariant() : QVariant(v.toDouble());
    case Type::Bool: return v.toBool() ? 1 : 0;
    case Type::Time: return parseTime(v.toString());
    case Type::OptText: return v.isString() && !v.toString().isEmpty() ? QVariant(v.toString()) : QVariant();
    case Type::OptTime:
        return v.isString() && !v.toString().isEmpty() ? QVariant(parseTime(v.toString())) : QVariant();
    case Type::IntList: {
        if (!v.isArray()) return {};
        QStringList items;
        for (const QJsonValue& x : v.toArray()) items << QString::number(x.toInteger());
        return items.isEmpty() ? QVariant() : QVariant(items.join(QLatin1Char(',')));
    }
    case Type::Ref:  break;
    }
    return {};
}

// Rows synced before schema v8 have no record of the server's values: a row
// without unsent edits matches the server, so it is the record.
void SyncEngine::setLocalUserId(int id)
{
    if (id != m_me && m_busy) {
        // The run belongs to the account that was open; its replies must not
        // reach the next one's copy (SupabaseClient::signOut drops them too).
        ++m_run;
        m_busy = false;
        m_again = false;
        emit busyChanged();
    }
    if (id != m_me) {
        // What the last account's pulls read, and which of its jobs it was
        // told are too long, say nothing about the next copy (local ids and
        // server rows repeat across copies).
        m_seen.clear();
        m_toldTooLong.clear();
    }
    m_me = id;
    m_heardDetails = false;
    if (id > 0) seedBases();
}

void SyncEngine::seedBases()
{
    QSqlQuery flag = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = 'sync_seed_base'"));
    if (!flag.exec() || !flag.next()) return;
    QSqlDatabase db = Database::db();
    db.transaction();
    for (const RowSpec& spec : std::as_const(m_rows)) {
        QStringList cols;
        for (const Col& c : spec.cols)
            if (c.update) cols << c.local;
        if (cols.isEmpty()) continue;
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT remote_id, %1 FROM %2 WHERE remote_id IS NOT NULL AND dirty = 0 "
            "AND NOT EXISTS (SELECT 1 FROM sync_base b WHERE b.table_name = '%2' AND b.remote_id = %2.remote_id)")
                .arg(cols.join(", "), spec.local));
        if (!q.exec()) continue;
        while (q.next()) {
            QVariantMap values;
            for (int i = 0; i < cols.size(); ++i) values.insert(cols.at(i), q.value(1 + i));
            setBase(spec.local, q.value(0).toString(), values);
        }
    }
    // Keyed like pushProfile's base: the account's server id, here read from
    // the copy (offline, the client may not know it yet).
    const QString uid = remoteIdOf(QStringLiteral("users"), m_me);
    bool dirty = true;
    const QVariantMap mine = myProfile(&dirty);
    if (!dirty && !uid.isEmpty()) {
        setBase(QStringLiteral("profiles"), uid, profilePart(mine, false));
        setBase(QStringLiteral("private_details"), uid, profilePart(mine, true));
    }
    Database::exec(QStringLiteral("DELETE FROM meta WHERE key = 'sync_seed_base'"));
    db.commit();
}

int SyncEngine::pendingChanges() const
{
    auto count = [this](const QString& sql) {
        QSqlQuery q = Database::prepared(sql);
        q.bindValue(QStringLiteral(":me"), m_me);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    };
    int n = 0;
    for (const RowSpec& spec : m_rows) {
        // New rows this account may create, and its edits of synced rows.
        bool editable = false;
        for (const Col& c : spec.cols) editable = editable || c.update;
        QStringList which;
        if (!spec.ownerSql.isEmpty()) which << QStringLiteral("(remote_id IS NULL AND (%1))").arg(spec.ownerSql);
        if (editable) which << QStringLiteral("remote_id IS NOT NULL");
        if (which.isEmpty()) continue;
        n += count(QStringLiteral("SELECT COUNT(*) FROM %1 WHERE dirty = 1 AND (%2)").arg(spec.local, which.join(" OR ")));
    }
    QStringList pairTables;
    for (const PairSpec& p : m_pairs) {
        n += count(QStringLiteral("SELECT COUNT(*) FROM %1 WHERE dirty = 1 AND %2 = :me").arg(p.local, p.owner));
        pairTables << QLatin1Char('\'') + p.local + QLatin1Char('\'');
    }
    n += count(QStringLiteral("SELECT COUNT(*) FROM users u LEFT JOIN profiles p ON p.user_id = u.id "
                              "WHERE u.id = :me AND (u.dirty = 1 OR COALESCE(p.dirty, 0) = 1)"));
    n += count(QStringLiteral("SELECT COUNT(*) FROM sync_tombstones WHERE (table_name = 'jobs' AND remote_id IS NOT NULL) "
                              "OR table_name IN (%1)").arg(pairTables.join(", ")));
    return n;
}

// ---- Push ---------------------------------------------------------------------

// The server id a new row is sent with: chosen once, before it is first
// sent, and kept with the row, so sending it again (after a timeout, a
// crash, or from a second window on this copy) can only find the row the
// server already has. Whoever stores it first wins; both then send that one.
QString SyncEngine::insertIdFor(const RowSpec& spec, int localId)
{
    setGuard(true);
    QSqlQuery u = Database::prepared(QStringLiteral(
        "UPDATE %1 SET insert_id = :u WHERE id = :id AND insert_id IS NULL").arg(spec.local));
    u.bindValue(QStringLiteral(":u"), QUuid::createUuid().toString(QUuid::WithoutBraces));
    u.bindValue(QStringLiteral(":id"), localId);
    u.exec();
    setGuard(false);
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT insert_id FROM %1 WHERE id = :id").arg(spec.local));
    q.bindValue(QStringLiteral(":id"), localId);
    return (q.exec() && q.next()) ? q.value(0).toString() : QString();
}

// Schema v6 added jobs.duration_kind/experience_level and profiles.experience
// with local defaults, and the previous version had pulled rows without them.
// Migrations v6 restarts the jobs and profiles pulls, which fills in every row
// without unsent edits; rows with unsent edits are pushed before that pull
// (and a pull never overwrites them), so fetch just their new fields first.
// A field the user has set since the upgrade (no longer the default) is kept.
void SyncEngine::backfillV6(Next next)
{
    QSqlQuery flag = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = 'sync_backfill_v6'"));
    if (!flag.exec() || !flag.next() || flag.value(0).toString() != QLatin1String("1")) { next(true); return; }

    QStringList jobIds;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT remote_id FROM jobs WHERE dirty = 1 AND remote_id IS NOT NULL"));
    if (q.exec()) {
        while (q.next()) jobIds << q.value(0).toString();
    }
    QSqlQuery me = Database::prepared(QStringLiteral(
        "SELECT 1 FROM users u JOIN profiles p ON p.user_id = u.id "
        "WHERE u.id = :me AND (u.dirty = 1 OR p.dirty = 1) AND COALESCE(p.experience, '') = ''"));
    me.bindValue(QStringLiteral(":me"), m_me);
    const bool profileToo = me.exec() && me.next();

    auto finishBackfill = [this, next] {
        Database::exec(QStringLiteral("DELETE FROM meta WHERE key = 'sync_backfill_v6'"));
        next(true);
    };
    auto profileStep = [this, profileToo, next, finishBackfill] {
        if (!profileToo) { finishBackfill(); return; }
        m_client->request("GET", "profiles", "select=experience&id=eq." + SupabaseClient::enc(m_client->userId()),
                          {}, {}, [this, next, finishBackfill](const SupabaseClient::Reply& r) {
            if (!r.ok()) { m_lastError = r.error; next(false); return; }
            const QJsonArray rows = r.json.array();
            if (!rows.isEmpty()) {
                setGuard(true);
                QSqlQuery u = Database::prepared(QStringLiteral(
                    "UPDATE profiles SET experience = :e WHERE user_id = :me AND COALESCE(experience, '') = ''"));
                u.bindValue(QStringLiteral(":e"), rows.first().toObject().value("experience").toString());
                u.bindValue(QStringLiteral(":me"), m_me);
                u.exec();
                setGuard(false);
            }
            finishBackfill();
        });
    };

    constexpr int kChunk = 100;
    auto step = std::make_shared<std::function<void(int)>>();
    *step = [=, this](int from) {
        if (from >= jobIds.size()) { profileStep(); return; }
        QStringList ids;
        for (const QString& id : jobIds.mid(from, kChunk)) ids << SupabaseClient::enc(id);
        m_client->request("GET", "jobs", "select=id,duration_kind,experience_level&id=in.(" + ids.join(',') + ")",
                          {}, {}, [=, this](const SupabaseClient::Reply& r) {
            if (!r.ok()) { m_lastError = r.error; next(false); return; }
            setGuard(true);
            for (const QJsonValue& v : r.json.array()) {
                const QJsonObject row = v.toObject();
                QSqlQuery u = Database::prepared(QStringLiteral(
                    "UPDATE jobs SET "
                    "  duration_kind = CASE WHEN duration_kind = 'hours' THEN :d ELSE duration_kind END, "
                    "  experience_level = CASE WHEN experience_level = 'none' THEN :x ELSE experience_level END "
                    "WHERE remote_id = :r"));
                u.bindValue(QStringLiteral(":d"), row.value("duration_kind").toString(QStringLiteral("hours")));
                u.bindValue(QStringLiteral(":x"), row.value("experience_level").toString(QStringLiteral("none")));
                u.bindValue(QStringLiteral(":r"), row.value("id").toString());
                u.exec();
            }
            setGuard(false);
            (*step)(from + kChunk);
        });
    };
    (*step)(0);
}

// Schema v16 added the job schedule columns, empty, and restarted the jobs
// pull, which fills them in for every row without unsent edits. A job with
// unsent edits is pushed before that pull, and with no record of the
// server's schedule its push would send the empty one over it (or a pull
// would keep the empty one as changed here). So fetch the schedules of
// those jobs first: into the row, unless the schedule was set here since
// the upgrade, and into the record of the server's values when there is one.
void SyncEngine::backfillV16(Next next)
{
    QSqlQuery flag = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = 'sync_backfill_v16'"));
    if (!flag.exec() || !flag.next() || flag.value(0).toString() != QLatin1String("1")) { next(true); return; }

    QStringList jobIds;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT remote_id FROM jobs WHERE dirty = 1 AND remote_id IS NOT NULL"));
    if (q.exec()) {
        while (q.next()) jobIds << q.value(0).toString();
    }
    const RowSpec* jobs = rowSpec(QStringLiteral("jobs"));
    static const QStringList fields{ "schedule_kind", "start_date", "end_date", "weekdays", "start_time", "end_time" };
    QList<Col> cols;
    for (const Col& c : jobs->cols)
        if (fields.contains(c.local)) cols << c;

    constexpr int kChunk = 100;
    auto step = std::make_shared<std::function<void(int)>>();
    *step = [=, this](int from) {
        if (from >= jobIds.size()) {
            Database::exec(QStringLiteral("DELETE FROM meta WHERE key = 'sync_backfill_v16'"));
            next(true);
            return;
        }
        QStringList ids;
        for (const QString& id : jobIds.mid(from, kChunk)) ids << SupabaseClient::enc(id);
        m_client->request("GET", "jobs", "select=id," + fields.join(',') + "&id=in.(" + ids.join(',') + ")",
                          {}, {}, [=, this](const SupabaseClient::Reply& r) {
            if (!r.ok()) { m_lastError = r.error; next(false); return; }
            setGuard(true);
            for (const QJsonValue& v : r.json.array()) {
                const QJsonObject row = v.toObject();
                const QString rid = row.value("id").toString();
                QVariantMap values;
                QStringList sets;
                for (const Col& c : cols) {
                    values.insert(c.local, fromJson(c, row.value(c.remote)));
                    sets << c.local + " = :" + c.local;
                }
                QSqlQuery u = Database::prepared(QStringLiteral(
                    "UPDATE jobs SET %1 WHERE remote_id = :r AND schedule_kind IS NULL AND start_date IS NULL "
                    "AND end_date IS NULL AND weekdays IS NULL AND start_time IS NULL AND end_time IS NULL")
                                                     .arg(sets.join(", ")));
                for (auto it = values.cbegin(); it != values.cend(); ++it) u.bindValue(":" + it.key(), it.value());
                u.bindValue(QStringLiteral(":r"), rid);
                u.exec();
                // Without a record a push sends every field, the server's
                // schedule now among them. A record of these six alone
                // would make it leave out every other field left empty.
                QVariantMap known = base(QStringLiteral("jobs"), rid);
                if (!known.isEmpty()) {
                    known.insert(values);
                    setBase(QStringLiteral("jobs"), rid, known);
                }
            }
            setGuard(false);
            (*step)(from + kChunk);
        });
    };
    (*step)(0);
}

// The signed-in person's own profile, by server field name: the public
// part (profiles) and the private part (private_details).
QVariantMap SyncEngine::myProfile(bool* dirty) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.full_name, u.dirty, COALESCE(p.dirty, 0), COALESCE(p.bio,''), COALESCE(p.skills,''), "
        "       COALESCE(p.location,''), COALESCE(p.private_profile,0), COALESCE(p.phone,''), "
        "       COALESCE(p.birth_year,0), COALESCE(p.experience,''), p.hidden_categories "
        "FROM users u LEFT JOIN profiles p ON p.user_id = u.id WHERE u.id = :me"));
    q.bindValue(QStringLiteral(":me"), m_me);
    if (!q.exec() || !q.next()) { *dirty = false; return {}; }
    *dirty = q.value(1).toInt() != 0 || q.value(2).toInt() != 0;
    const int birthYear = q.value(8).toInt();
    return { { "full_name", q.value(0).toString() }, { "bio", q.value(3).toString() },
             { "skills", q.value(4).toString() }, { "location", q.value(5).toString() },
             { "private_profile", q.value(6).toInt() != 0 ? 1 : 0 }, { "phone", q.value(7).toString() },
             { "birth_year", birthYear > 0 ? QVariant(birthYear) : QVariant() },
             { "experience", q.value(9).toString() }, { "hidden_categories", q.value(10) } };
}

QVariantMap SyncEngine::profilePart(const QVariantMap& all, bool details)
{
    static const QStringList privateFields = { "full_name", "phone", "birth_year", "hidden_categories" };
    QVariantMap out;
    for (auto it = all.cbegin(); it != all.cend(); ++it)
        if (privateFields.contains(it.key()) == details) out.insert(it.key(), it.value());
    return out;
}

void SyncEngine::writeMyProfile(const QVariantMap& fields)
{
    QStringList users, profiles;
    for (auto it = fields.cbegin(); it != fields.cend(); ++it)
        (it.key() == QLatin1String("full_name") ? users : profiles) << it.key() + " = :" + it.key();
    auto write = [this, &fields](const QString& sql) {
        QSqlQuery q = Database::prepared(sql);
        for (auto it = fields.cbegin(); it != fields.cend(); ++it)
            if (sql.contains(":" + it.key())) q.bindValue(":" + it.key(), it.value());
        q.bindValue(QStringLiteral(":me"), m_me);
        q.exec();
    };
    if (!users.isEmpty()) write(QStringLiteral("UPDATE users SET %1 WHERE id = :me").arg(users.join(", ")));
    if (!profiles.isEmpty())
        write(QStringLiteral("UPDATE profiles SET %1 WHERE user_id = :me").arg(profiles.join(", ")));
}

void SyncEngine::pushProfile(Next next)
{
    bool dirty = false;
    const QVariantMap mine = myProfile(&dirty);
    if (!dirty) { next(true); return; }

    const QString uid = m_client->userId();
    // Only the fields changed here: another device may have changed others.
    auto changed = [this, &mine, &uid](bool details) {
        const QVariantMap part = profilePart(mine, details);
        const QVariantMap known = base(details ? QStringLiteral("private_details") : QStringLiteral("profiles"), uid);
        QJsonObject body;
        for (auto it = part.cbegin(); it != part.cend(); ++it) {
            const QString& k = it.key();
            const QVariant& v = it.value();
            if (!known.isEmpty() && sameValue(v, known.value(k))) continue;
            if (k == QLatin1String("hidden_categories")) {
                if (!v.isNull()) body.insert(k, QJsonDocument::fromJson(v.toString().toUtf8()).array());
            } else if (k == QLatin1String("private_profile")) {
                body.insert(k, v.toInt() != 0);
            } else if (k == QLatin1String("birth_year")) {
                body.insert(k, v.isNull() ? QJsonValue() : QJsonValue(v.toInt()));
            } else {
                body.insert(k, v.toString());
            }
        }
        return body;
    };
    const QJsonObject profile = changed(false);
    const QJsonObject details = changed(true);

    auto done = [this, next, mine, uid](const SupabaseClient::Reply& r) {
        if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
        setGuard(true);
        Database::exec(QStringLiteral("UPDATE users SET dirty = 0 WHERE id = %1").arg(m_me));
        Database::exec(QStringLiteral("UPDATE profiles SET dirty = 0 WHERE user_id = %1").arg(m_me));
        setGuard(false);
        if (r.ok()) {
            setBase(QStringLiteral("profiles"), uid, profilePart(mine, false));
            setBase(QStringLiteral("private_details"), uid, profilePart(mine, true));
            next(true);
            return;
        }
        // A safety rule's refusal says why: a limited account's new name
        // (name_locked) or profile text (profile_text_locked), or a profile
        // that must stay private (minor_private).
        const QString why = SafetyService::refusalText(safetyHint(r));
        emit rejected(why.isEmpty() ? tr("Your profile couldn't be saved: %1").arg(r.error) : why);
        // The server's profile replaces the refused edit here (its updated_at
        // didn't move, so an incremental pull wouldn't bring it); the name
        // comes back with the details pull.
        m_client->request("GET", "profiles", "select=*&id=eq." + SupabaseClient::enc(uid), {}, {},
                          [this, next](const SupabaseClient::Reply& p) {
            if (p.ok() && p.json.isArray() && !p.json.array().isEmpty()) {
                setGuard(true);
                if (applyProfile(p.json.array().first().toObject())) m_pulledSomething = true;
                setGuard(false);
            }
            next(true);
        });
    };
    auto sendDetails = [this, uid, details, done] {
        if (details.isEmpty()) { done(SupabaseClient::Reply{ 200, {}, {} }); return; }
        m_client->request("PATCH", "private_details", "user_id=eq." + SupabaseClient::enc(uid),
                          QJsonDocument(details), "return=minimal", done);
    };
    if (profile.isEmpty()) { sendDetails(); return; }
    m_client->request("PATCH", "profiles", "id=eq." + SupabaseClient::enc(uid), QJsonDocument(profile),
                      "return=minimal", [done, sendDetails](const SupabaseClient::Reply& r) {
        if (!r.ok()) { done(r); return; }
        sendDetails();
    });
}

bool SyncEngine::buildBody(const RowSpec& spec, const QMap<QString, QVariant>& row, bool forInsert,
                           QJsonObject* body)
{
    for (const Col& c : spec.cols) {
        if (forInsert ? !c.insert : !c.update) continue;
        const QVariant v = row.value(c.local);
        switch (c.type) {
        case Type::Text: body->insert(c.remote, v.toString()); break;
        case Type::Int:  body->insert(c.remote, v.toLongLong()); break;
        case Type::Real: body->insert(c.remote, v.isNull() ? QJsonValue() : QJsonValue(v.toDouble())); break;
        case Type::Bool: body->insert(c.remote, v.toInt() != 0); break;
        case Type::Time:
            if (v.toLongLong() > 0)
                body->insert(c.remote, QDateTime::fromSecsSinceEpoch(v.toLongLong()).toUTC().toString(Qt::ISODate));
            break;
        case Type::OptText:
            body->insert(c.remote, v.isNull() || v.toString().isEmpty() ? QJsonValue() : QJsonValue(v.toString()));
            break;
        case Type::OptTime:
            body->insert(c.remote, v.isNull() || v.toLongLong() <= 0
                                       ? QJsonValue()
                                       : QJsonValue(QDateTime::fromSecsSinceEpoch(v.toLongLong()).toUTC()
                                                        .toString(Qt::ISODate)));
            break;
        case Type::IntList: {
            QJsonArray list;
            for (const QString& x : v.toString().split(QLatin1Char(','), Qt::SkipEmptyParts))
                list.append(x.trimmed().toInt());
            body->insert(c.remote, list.isEmpty() ? QJsonValue() : QJsonValue(list));
            break;
        }
        case Type::Ref: {
            const QString table = refTable(c.ref, row.value("target_kind").toString(),
                                           row.value("kind").toString(), row.value("title").toString());
            const int localId = v.toInt();
            if (localId <= 0) {
                if (!nullableRef(spec.local, c.local)) return false;
                body->insert(c.remote, QJsonValue());
                break;
            }
            const QString rid = remoteIdOf(table, localId);
            if (rid.isEmpty()) return false;   // parent not on the server yet
            body->insert(c.remote, rid);
            break;
        }
        }
    }
    // The server stores each pair once, with user_a < user_b.
    if (forInsert && spec.local == QLatin1String("conversations")
        && body->value("user_a").toString() > body->value("user_b").toString()) {
        const QJsonValue a = body->value("user_a");
        body->insert("user_a", body->value("user_b"));
        body->insert("user_b", a);
    }
    return true;
}

// Read marks on notifications, many rows to one request. "Mark all read"
// on a few thousand notifications went up one request per row, a couple of
// hundred per sync, so another device kept its badge for minutes. `read` is
// the only field the app changes on a notification. Rows the server doesn't
// return (gone, or refused) stay to be sent one by one by pushRows, which
// finds out which.
void SyncEngine::pushNotificationReads(const RowSpec& spec, Next next)
{
    constexpr int kIdsPerRequest = 100;   // keeps the URL short
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, remote_id, read FROM notifications "
        "WHERE dirty = 1 AND COALESCE(remote_id, '') <> '' ORDER BY id"));
    if (!q.exec()) { next(true); return; }

    struct Batch { bool read; QStringList remoteIds; };
    auto batches = std::make_shared<QList<Batch>>();
    auto localIds = std::make_shared<QHash<QString, int>>();
    QStringList byValue[2];
    QList<int> unchanged;
    while (q.next()) {
        const int id = q.value(0).toInt();
        const QString rid = q.value(1).toString();
        const bool read = q.value(2).toInt() != 0;
        // Already so on the server (as last seen): nothing to send.
        const QVariantMap known = base(spec.local, rid);
        if (known.contains(QStringLiteral("read")) && sameValue(known.value(QStringLiteral("read")), q.value(2))) {
            unchanged << id;
            continue;
        }
        localIds->insert(rid, id);
        byValue[read ? 1 : 0] << rid;
    }
    if (!unchanged.isEmpty()) {
        QSqlDatabase db = Database::db();
        const bool inTx = db.transaction();
        setGuard(true);
        for (int id : std::as_const(unchanged)) {
            QSqlQuery u = Database::prepared(QStringLiteral("UPDATE notifications SET dirty = 0 WHERE id = :id"));
            u.bindValue(QStringLiteral(":id"), id);
            u.exec();
        }
        setGuard(false);
        if (inTx) db.commit();
    }
    for (int v = 0; v < 2; ++v)
        for (qsizetype i = 0; i < byValue[v].size(); i += kIdsPerRequest)
            batches->append({ v == 1, byValue[v].mid(i, kIdsPerRequest) });

    auto step = std::make_shared<std::function<void(int)>>();
    *step = [=, this](int i) {
        if (i >= batches->size()) { next(true); return; }
        const Batch b = batches->at(i);
        QJsonObject body;
        body.insert(QStringLiteral("read"), b.read);
        m_client->request("PATCH", spec.remote,
                          "select=id,read&id=in.(" + SupabaseClient::enc(b.remoteIds.join(QLatin1Char(','))) + ")",
                          QJsonDocument(body), "return=representation",
                          [=, this](const SupabaseClient::Reply& r) {
            if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
            if (r.ok()) {
                QSqlDatabase db = Database::db();
                const bool inTx = db.transaction();
                setGuard(true);
                for (const QJsonValue& v : r.json.array()) {
                    const QJsonObject row = v.toObject();
                    rememberServer(spec, row);
                    // A read mark changed back meanwhile stays to be sent.
                    QSqlQuery u = Database::prepared(QStringLiteral(
                        "UPDATE notifications SET dirty = 0 WHERE id = :id AND read = :read"));
                    u.bindValue(QStringLiteral(":id"), localIds->value(row.value("id").toString()));
                    u.bindValue(QStringLiteral(":read"), b.read ? 1 : 0);
                    u.exec();
                }
                setGuard(false);
                if (inTx) db.commit();
            } else {
                qInfo("SyncEngine: server refused notifications read marks: %s", qUtf8Printable(r.error));
            }
            (*step)(i + 1);
        });
    };
    (*step)(0);
}

void SyncEngine::pushRows(const RowSpec& spec, Next next)
{
    QStringList cols;
    for (const Col& c : spec.cols) cols << c.local;
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT id, COALESCE(remote_id,''), %1 FROM %2 "
                                                    "WHERE dirty = 1 ORDER BY id LIMIT %3")
                                         .arg(cols.join(", "), spec.local).arg(kPushBatch));
    if (!q.exec()) { next(true); return; }

    struct Item { int id; QString remoteId; QMap<QString, QVariant> row; };
    auto items = std::make_shared<QList<Item>>();
    while (q.next()) {
        Item it{ q.value(0).toInt(), q.value(1).toString(), {} };
        for (int i = 0; i < cols.size(); ++i) it.row.insert(cols.at(i), q.value(2 + i));
        items->append(it);
    }

    auto clearDirtyIfUnchanged = [this, spec, cols](const Item& it) {
        // An edit made while the request was in flight stays dirty.
        QSqlQuery now = Database::prepared(QStringLiteral("SELECT %1 FROM %2 WHERE id = :id")
                                               .arg(cols.join(", "), spec.local));
        now.bindValue(QStringLiteral(":id"), it.id);
        bool same = now.exec() && now.next();
        for (int i = 0; same && i < cols.size(); ++i) same = now.value(i) == it.row.value(cols.at(i));
        if (!same) return;
        setGuard(true);
        QSqlQuery u = Database::prepared(QStringLiteral("UPDATE %1 SET dirty = 0 WHERE id = :id").arg(spec.local));
        u.bindValue(QStringLiteral(":id"), it.id);
        u.exec();
        setGuard(false);
    };

    auto step = std::make_shared<std::function<void(int)>>();
    *step = [=, this](int i) {
        if (i >= items->size()) { next(true); return; }
        const Item it = items->at(i);
        auto continueWith = [step, i] { (*step)(i + 1); };

        if (spec.local == QLatin1String("jobs")) {
            const QString tooLong = jobTooLongMessage(it.row, !it.remoteId.isEmpty());
            if (!tooLong.isEmpty()) {
                // Stays unsent (and unchanged) until it is shortened; said once.
                if (!m_toldTooLong.contains(it.id)) {
                    m_toldTooLong.insert(it.id);
                    emit rejected(tooLong);
                }
                continueWith();
                return;
            }
            m_toldTooLong.remove(it.id);
        }

        if (it.remoteId.isEmpty()) {
            // A new row: only rows this account may create are sent.
            bool owner = false;
            if (!spec.ownerSql.isEmpty()) {
                QSqlQuery o = Database::prepared(QStringLiteral("SELECT 1 FROM %1 WHERE id = :id AND (%2)")
                                                     .arg(spec.local, spec.ownerSql));
                o.bindValue(QStringLiteral(":id"), it.id);
                o.bindValue(QStringLiteral(":me"), m_me);
                owner = o.exec() && o.next();
            }
            QJsonObject body;
            if (!owner) { clearDirtyIfUnchanged(it); continueWith(); return; }
            if (!buildBody(spec, it.row, true, &body)) { continueWith(); return; }   // retry later
            const QString insertId = insertIdFor(spec, it.id);
            if (insertId.isEmpty()) { continueWith(); return; }   // gone meanwhile
            body.insert("id", insertId);
            const SupabaseClient::Headers ago = writtenAgo(spec, it.row);
            // Refused (permissions, limits): undo it locally. A message's
            // text is handed back first, so it can go back into the message
            // box instead of vanishing.
            auto refuse = [=, this](const SupabaseClient::Reply& r, const QString& said = {}) {
                const bool message = spec.local == QLatin1String("messages");
                int conversationId = 0;
                QString text;
                if (message) {
                    QSqlQuery m = Database::prepared(QStringLiteral(
                        "SELECT conversation_id, body FROM messages WHERE id = :id"));
                    m.bindValue(QStringLiteral(":id"), it.id);
                    if (m.exec() && m.next()) { conversationId = m.value(0).toInt(); text = m.value(1).toString(); }
                }
                setGuard(true);
                QSqlQuery d = Database::prepared(QStringLiteral("DELETE FROM %1 WHERE id = :id").arg(spec.local));
                d.bindValue(QStringLiteral(":id"), it.id);
                d.exec();
                setGuard(false);
                m_pulledSomething = true;
                qInfo("SyncEngine: server refused %s insert: %s", qUtf8Printable(spec.remote), qUtf8Printable(r.error));
                if (conversationId > 0) emit messageRefused(conversationId, text);
                // A safety rule says which (and the text still goes back).
                QString why = said.isEmpty() ? SafetyService::refusalText(safetyHint(r, spec.remote)) : said;
                if (why.isEmpty()) why = refusalMessage(spec.remote);
                else if (message && said.isEmpty()) why += QLatin1Char(' ') + tr("Your message is back in the message box.");
                emit rejected(why);
                // Show it gone now, with the message saying so, rather
                // than as "sent" until the end of the run.
                if (message) emit changed();
            };
            // The server's row, now this one's.
            auto adopt = [=, this](const QJsonObject& row) {
                setGuard(true);
                QSqlQuery u = Database::prepared(QStringLiteral("UPDATE %1 SET remote_id = :r WHERE id = :id")
                                                     .arg(spec.local));
                u.bindValue(QStringLiteral(":r"), row.value("id").toString());
                u.bindValue(QStringLiteral(":id"), it.id);
                u.exec();
                setGuard(false);
                rememberServer(spec, row);
                clearDirtyIfUnchanged(it);
            };
            m_client->request("POST", spec.remote, {}, QJsonDocument(body), "return=representation",
                              [=, this](const SupabaseClient::Reply& r) {
                if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
                if (r.ok()) {
                    adopt(r.json.array().first().toObject());
                } else if (r.status == 429) {
                    // Over the account's rate limit (sent too much too
                    // quickly, e.g. a backlog written offline): nothing is
                    // lost. This row and the rest of the table stay here,
                    // unsent, for the next run (every 20 s), which sends
                    // what the limit allows by then. Said once.
                    qInfo("SyncEngine: rate limited on %s: %s", qUtf8Printable(spec.remote), qUtf8Printable(r.error));
                    m_rateLimitedThisRun = true;
                    // New chats between young people have a daily limit of
                    // their own (details "minor_chat"): that one is named.
                    const bool minorChat = r.json.isObject()
                        && r.json.object().value(QStringLiteral("details")).toString() == QLatin1String("minor_chat");
                    if (minorChat && !m_toldMinorChat) {
                        m_toldMinorChat = true;
                        emit rejected(SafetyService::refusalText(QStringLiteral("minor_chat")));
                    } else if (!minorChat && !m_toldRateLimit) {
                        m_toldRateLimit = true;
                        emit rejected(SafetyService::refusalText(QStringLiteral("rate_limit")));
                    }
                    next(true);
                    return;
                } else if (r.status == 409 && !uniqueKey(spec.remote).isEmpty()) {
                    adoptExisting(spec, it.id, body, continueWith);
                    return;
                } else if (r.status == 409) {
                    // Most likely sent before, by a run that never heard
                    // back, or by another window: then it is there under
                    // this id. Anything else is refused as before.
                    m_client->request("GET", spec.remote, "select=*&id=eq." + SupabaseClient::enc(insertId), {}, {},
                                      [=, this](const SupabaseClient::Reply& now) {
                        if (!now.ok()) { m_lastError = now.error; next(false); return; }
                        const QJsonObject row = now.json.array().first().toObject();
                        if (!row.isEmpty()) adopt(row);
                        // A job sent before, never heard back about, and
                        // deleted meanwhile (the website, another device, a
                        // moderator): its id is never a job's again
                        // (20261227000000_safety_highs.sql), so it goes here too.
                        else if (spec.local == QLatin1String("jobs")
                                 && r.json.object().value(QStringLiteral("message")).toString()
                                        .contains(QLatin1String("deleted job")))
                            refuse(r, goneMessage(spec, it.row));
                        else refuse(r);
                        continueWith();
                    });
                    return;
                } else {
                    refuse(r);
                }
                continueWith();
            }, ago);
            return;
        }

        // Only the fields changed here (see base()): sending the others
        // would put back what another device has changed since.
        QJsonObject body;
        buildBody(spec, it.row, false, &body);
        const QVariantMap known = base(spec.local, it.remoteId);
        if (!known.isEmpty()) {
            for (const Col& c : spec.cols)
                if (c.update && sameValue(it.row.value(c.local), known.value(c.local))) body.remove(c.remote);
        }
        if (body.isEmpty()) { clearDirtyIfUnchanged(it); continueWith(); return; }
        m_client->request("PATCH", spec.remote, "id=eq." + SupabaseClient::enc(it.remoteId), QJsonDocument(body),
                          "return=representation", [=, this](const SupabaseClient::Reply& r) {
            if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
            const QJsonArray rows = r.json.array();
            if (r.ok() && !rows.isEmpty()) {
                rememberServer(spec, rows.first().toObject());
                clearDirtyIfUnchanged(it);
                continueWith();
                return;
            }
            // Refused, or the row is gone: see which, and take the server's
            // version (if any) now.
            qInfo("SyncEngine: server refused %s update: %s", qUtf8Printable(spec.remote), qUtf8Printable(r.error));
            m_client->request("GET", spec.remote, "select=*&id=eq." + SupabaseClient::enc(it.remoteId), {}, {},
                              [=, this](const SupabaseClient::Reply& now) {
                if (isNetworkError(now.status)) { m_lastError = now.error; next(false); return; }
                // Any other failure says nothing about the row: it isn't
                // taken as gone. The edit stays to try again next time.
                if (!now.ok()) { m_lastError = now.error; next(false); return; }
                const QJsonObject current = now.json.array().first().toObject();
                // The message is worded before the row is replaced or removed.
                // A refused pay: the server's own sentence names the exact amount
                // (20261229000400_listing_support_checks.sql, private.listing_pay_problem).
                const QString hint = safetyHint(r, spec.remote);
                const QString serverText = r.json.object().value(QStringLiteral("message")).toString();
                const QString safety = hint == QLatin1String("job_pay_unrealistic") && !serverText.isEmpty()
                                       ? serverText : SafetyService::refusalText(hint);
                const QString message = current.isEmpty() ? goneMessage(spec, it.row)
                                        : !safety.isEmpty() ? safety
                                                            : updateRefusalMessage(spec, it.row, current, r.error);
                // Takes the server's version (or removes the row), together
                // with the server's version of the applications `closed`
                // (local id -> server row), in one go.
                auto settle = [=, this](const QHash<int, QJsonObject>& closed) {
                    QSqlDatabase db = Database::db();
                    db.transaction();
                    setGuard(true);
                    if (current.isEmpty()) {
                        // Deleted on another device (or no longer this account's
                        // to see): it goes here too.
                        QSqlQuery d = Database::prepared(QStringLiteral("DELETE FROM %1 WHERE id = :id").arg(spec.local));
                        d.bindValue(QStringLiteral(":id"), it.id);
                        d.exec();
                        dropBase(spec.local, it.remoteId);
                    } else {
                        QSqlQuery u = Database::prepared(QStringLiteral("UPDATE %1 SET dirty = 0 WHERE id = :id").arg(spec.local));
                        u.bindValue(QStringLiteral(":id"), it.id);
                        u.exec();
                        applyRow(spec, current);
                    }
                    if (!closed.isEmpty()) {
                        const RowSpec* apps = rowSpec(QStringLiteral("applications"));
                        for (auto c = closed.cbegin(); c != closed.cend(); ++c) {
                            QSqlQuery u = Database::prepared(QStringLiteral("UPDATE applications SET dirty = 0 WHERE id = :id"));
                            u.bindValue(QStringLiteral(":id"), c.key());
                            u.exec();
                            applyRow(*apps, c.value());
                        }
                    }
                    setGuard(false);
                    db.commit();
                    m_pulledSomething = true;
                    if (!message.isEmpty()) emit rejected(message);
                    continueWith();
                };
                // A refused job edit that raised the age limit: the
                // applications that edit closed here go back too, before
                // they are pushed (applications come after jobs) as the
                // employer's own decline. Nothing is undone until the
                // server's version of them is in hand: should that fail, the
                // job stays as edited, and so do they, and this run stops
                // before the applications; the next run tries the job again.
                const int refusedAge = it.row.value(QStringLiteral("min_age")).toInt();
                if (spec.local == QLatin1String("jobs") && !current.isEmpty()
                    && refusedAge > current.value("min_age").toInt()) {
                    fetchAgeClosures(it.id, it.remoteId, refusedAge, settle, next);
                    return;
                }
                settle({});
            });
        });
    };
    (*step)(0);
}

// The applications of a job that its refused edit closed for the raised age
// limit (JobsService::updateJob): rejected here, unsent, from a worker this
// copy knows to be under that limit, and still pending or accepted on the
// server. They take the server's version again, as the job does: `then` gets
// them (local id -> server row) to apply with it. (A decline of such a
// worker made here before the same sync goes back with them; the application
// is still there to decline again.) When the server's version can't be had,
// the run stops (`next(false)`) and `then` isn't called, so nothing is undone
// and the applications aren't pushed this run.
void SyncEngine::fetchAgeClosures(int jobId, const QString& jobRemoteId, int refusedAge,
                                  std::function<void(const QHash<int, QJsonObject>&)> then, Next next)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, worker_id, remote_id FROM applications "
        "WHERE job_id = :j AND dirty = 1 AND status = 'rejected' AND remote_id IS NOT NULL"));
    q.bindValue(QStringLiteral(":j"), jobId);
    QHash<QString, int> closed;   // remote id -> local id
    if (q.exec()) {
        while (q.next())
            if (SafetyService::maxJobAgeFor(q.value(1).toInt(), QStringLiteral("worker")) < refusedAge)
                closed.insert(q.value(2).toString(), q.value(0).toInt());
    }
    if (closed.isEmpty() || !rowSpec(QStringLiteral("applications"))) { then({}); return; }
    m_client->request("GET", "applications", "select=*&job_id=eq." + SupabaseClient::enc(jobRemoteId), {}, {},
                      [=, this](const SupabaseClient::Reply& r) {
        if (!r.ok() || !r.json.isArray()) {
            m_lastError = r.error.isEmpty() ? tr("Gigvanta didn't answer as expected.") : r.error;
            next(false);
            return;
        }
        QHash<int, QJsonObject> back;
        for (const QJsonValue& v : r.json.array()) {
            const QJsonObject row = v.toObject();
            const int localId = closed.value(row.value("id").toString());
            const QString status = row.value("status").toString();
            if (localId && (status == QLatin1String("pending") || status == QLatin1String("accepted")))
                back.insert(localId, row);
        }
        then(back);
    });
}

const SyncEngine::RowSpec* SyncEngine::rowSpec(const QString& local) const
{
    for (const RowSpec& s : m_rows)
        if (s.local == local) return &s;
    return nullptr;
}

void SyncEngine::rememberServer(const RowSpec& spec, const QJsonObject& row)
{
    QVariantMap values;
    for (const Col& c : spec.cols)
        if (c.update) values.insert(c.local, fromJson(c, row.value(c.remote)));
    if (!values.isEmpty()) setBase(spec.local, row.value("id").toString(), values);
}

QString SyncEngine::userName(int localId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT full_name FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), localId);
    return (q.exec() && q.next()) ? q.value(0).toString() : QString();
}

// An edit the server refused (the row changed in a way that no longer allows
// it). Not the messages for a new row (refusalMessage): an employer's
// decision was told "Your application couldn't be sent".
QString SyncEngine::updateRefusalMessage(const RowSpec& spec, const QMap<QString, QVariant>& row,
                                         const QJsonObject& current, const QString& serverError) const
{
    const QString table = spec.local;
    if (table == QLatin1String("applications")) {
        const int worker = row.value("worker_id").toInt();
        if (worker == m_me)
            return tr("Your application changed on Gigvanta before your change reached it, so it wasn't saved.");
        const QString name = userName(worker);
        // Accepting or starting work with someone under the job's age limit
        // (20261206010000_employer_rules.sql): only the server knows their
        // age, and it names the limit.
        static const QRegularExpression underAge(QStringLiteral("minimum age of (\\d+)"));
        const QRegularExpressionMatch age = underAge.match(serverError);
        if (age.hasMatch()) {
            QSqlQuery job = Database::prepared(QStringLiteral("SELECT title FROM jobs WHERE id = :id"));
            job.bindValue(QStringLiteral(":id"), row.value("job_id").toInt());
            const QString title = (job.exec() && job.next()) ? job.value(0).toString() : QString();
            return tr("\"%1\" is only open to people aged %2 or over, and %3 is younger, so your decision wasn't saved.")
                .arg(title, age.captured(1), name);
        }
        if (current.value("status").toString() == QLatin1String("withdrawn"))
            return tr("%1 withdrew their application before your decision reached Gigvanta, so it wasn't saved.")
                .arg(name);
        return tr("%1's application changed before your decision reached Gigvanta, so it wasn't saved.").arg(name);
    }
    if (table == QLatin1String("jobs")) {
        // Lowering the pay, or switching it between hourly and fixed, after
        // someone was accepted (maybe on another device).
        if (serverError.contains(QLatin1String("pay can't go down")))
            return tr("Your changes to \"%1\" weren't saved: you've accepted someone for this job, so its pay "
                      "can't go down or change between hourly and fixed. You can still raise it.")
                .arg(current.value("title").toString());
        return tr("Your changes to \"%1\" couldn't be saved.").arg(current.value("title").toString());
    }
    if (table == QLatin1String("posts")) return tr("Your changes to your post couldn't be saved.");
    if (table == QLatin1String("post_comments")) return tr("Your changes to your comment couldn't be saved.");
    // Read marks on messages and notifications: nothing to tell.
    if (table == QLatin1String("messages") || table == QLatin1String("notifications")) return {};
    return tr("A change couldn't be saved online and was undone.");
}

// An edit of a row that is gone from the server.
QString SyncEngine::goneMessage(const RowSpec& spec, const QMap<QString, QVariant>& row) const
{
    const QString table = spec.local;
    if (table == QLatin1String("jobs"))
        return tr("\"%1\" was deleted on another device, so your changes to it weren't saved.")
            .arg(row.value("title").toString());
    if (table == QLatin1String("applications"))
        return tr("That job was removed, so your change to the application wasn't saved.");
    if (table == QLatin1String("posts")) return tr("That post was deleted, so your changes to it weren't saved.");
    if (table == QLatin1String("post_comments"))
        return tr("That comment was deleted, so your changes to it weren't saved.");
    if (table == QLatin1String("messages") || table == QLatin1String("notifications")) return {};
    return tr("That was removed on Gigvanta, so your change to it wasn't saved.");
}

void SyncEngine::adoptExisting(const RowSpec& spec, int localId, const QJsonObject& body,
                               std::function<void()> then)
{
    QStringList filters{ QStringLiteral("select=id") };
    for (const QString& k : uniqueKey(spec.remote)) {
        const QJsonValue v = body.value(k);
        filters << (v.isNull() ? k + "=is.null" : k + "=eq." + SupabaseClient::enc(v.toVariant().toString()));
    }
    // A chat kept from a deleted job is never the one a new chat collided with.
    if (spec.remote == QLatin1String("conversations")) filters << QStringLiteral("former_job_id=is.null");
    m_client->request("GET", spec.remote, filters.join('&'), {}, {}, [=, this](const SupabaseClient::Reply& r) {
        // Not answered: it stays to be sent again (and found) next time.
        if (!r.ok()) { then(); return; }
        const QString rid = r.json.array().first().toObject().value("id").toString();
        // Already this row's when a pull (here or in another window) took
        // the server's row for it meanwhile.
        const int already = localIdOf(spec.local, rid);
        setGuard(true);
        if (!rid.isEmpty() && (!already || already == localId)) {
            QSqlQuery u = Database::prepared(QStringLiteral("UPDATE %1 SET remote_id = :r, dirty = 0 WHERE id = :id")
                                                 .arg(spec.local));
            u.bindValue(QStringLiteral(":r"), rid);
            u.bindValue(QStringLiteral(":id"), localId);
            u.exec();
        } else {
            // Already present locally under its server id: drop the duplicate.
            QSqlQuery d = Database::prepared(QStringLiteral("DELETE FROM %1 WHERE id = :id").arg(spec.local));
            d.bindValue(QStringLiteral(":id"), localId);
            d.exec();
            m_pulledSomething = true;
        }
        setGuard(false);
        then();
    });
}

void SyncEngine::pushPairs(const PairSpec& spec, Next next)
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT %1, %2, (%3 = :me) FROM %4 WHERE dirty = 1")
                                         .arg(spec.a.local, spec.b.local, spec.owner, spec.local));
    q.bindValue(QStringLiteral(":me"), m_me);
    if (!q.exec()) { next(true); return; }
    auto rows = std::make_shared<QList<QPair<int, int>>>();
    while (q.next()) {
        if (q.value(2).toInt()) rows->append({ q.value(0).toInt(), q.value(1).toInt() });
    }
    // Rows that aren't ours (cached from the server) need no push.
    setGuard(true);
    QSqlQuery c = Database::prepared(QStringLiteral("UPDATE %1 SET dirty = 0 WHERE dirty = 1 AND %2 <> :me")
                                         .arg(spec.local, spec.owner));
    c.bindValue(QStringLiteral(":me"), m_me);
    c.exec();
    setGuard(false);

    auto step = std::make_shared<std::function<void(int)>>();
    *step = [=, this](int i) {
        if (i >= rows->size()) { next(true); return; }
        const auto [a, b] = rows->at(i);
        const QString ra = remoteIdOf(spec.a.ref, a), rb = remoteIdOf(spec.b.ref, b);
        if (ra.isEmpty() || rb.isEmpty()) { (*step)(i + 1); return; }
        const QJsonObject body{ { spec.a.remote, ra }, { spec.b.remote, rb }, { "deleted", false } };
        m_client->request("POST", spec.remote,
                          "on_conflict=" + spec.a.remote + "," + spec.b.remote, QJsonDocument(body),
                          "resolution=merge-duplicates,return=minimal", [=, this](const SupabaseClient::Reply& r) {
            if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
            setGuard(true);
            QSqlQuery u = Database::prepared(QString::fromLatin1(r.ok() ? "UPDATE %1 SET dirty = 0 WHERE %2 = :a AND %3 = :b"
                                                                        : "DELETE FROM %1 WHERE %2 = :a AND %3 = :b")
                                                 .arg(spec.local, spec.a.local, spec.b.local));
            u.bindValue(QStringLiteral(":a"), a);
            u.bindValue(QStringLiteral(":b"), b);
            u.exec();
            setGuard(false);
            if (!r.ok()) { m_pulledSomething = true; emit rejected(r.error); }
            (*step)(i + 1);
        });
    };
    (*step)(0);
}

void SyncEngine::pushTombstones(Next next)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, table_name, COALESCE(key_a, 0), COALESCE(key_b, 0), COALESCE(remote_id, '') "
        "FROM sync_tombstones ORDER BY id"));
    if (!q.exec()) { next(true); return; }
    struct Tomb { int id; QString table; int a, b; QString remote; };
    auto tombs = std::make_shared<QList<Tomb>>();
    while (q.next())
        tombs->append({ q.value(0).toInt(), q.value(1).toString(), q.value(2).toInt(), q.value(3).toInt(),
                        q.value(4).toString() });

    auto drop = [](int id) {
        QSqlQuery d = Database::prepared(QStringLiteral("DELETE FROM sync_tombstones WHERE id = :id"));
        d.bindValue(QStringLiteral(":id"), id);
        d.exec();
    };
    auto step = std::make_shared<std::function<void(int)>>();
    *step = [=, this](int i) {
        if (i >= tombs->size()) { next(true); return; }
        const Tomb t = tombs->at(i);
        // An employer deleting their own job deletes it on the server too
        // (the server only allows it while no work is under way or done, and
        // tells the workers who had applied). If it refuses, the job comes
        // back with the next pull of jobs.
        if (t.table == QLatin1String("jobs") && !t.remote.isEmpty()) {
            m_client->request("DELETE", "jobs", "id=eq." + SupabaseClient::enc(t.remote), {},
                              "return=representation", [=, this](const SupabaseClient::Reply& r) {
                if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
                if (r.ok() && !r.json.array().isEmpty()) {
                    dropBase(QStringLiteral("jobs"), t.remote);
                    drop(t.id);
                    (*step)(i + 1);
                    return;
                }
                // Nothing deleted: already gone (deleted on another device),
                // or refused because work on it has started.
                m_client->request("GET", "jobs", "select=id&id=eq." + SupabaseClient::enc(t.remote), {}, {},
                                  [=, this](const SupabaseClient::Reply& now) {
                    if (isNetworkError(now.status)) { m_lastError = now.error; next(false); return; }
                    if (!now.json.array().isEmpty()) {
                        // It comes back with the next pull of jobs (and its
                        // applications, conversations and messages, which
                        // went with it here; they do on the server too, once
                        // a delete goes through).
                        for (const char* table : { "jobs", "applications", "conversations", "messages" })
                            setCursor(QString::fromLatin1(table), kEpoch);
                        emit rejected(tr("Your job couldn't be deleted online, so it is back in My jobs."));
                    } else {
                        dropBase(QStringLiteral("jobs"), t.remote);
                    }
                    drop(t.id);
                    (*step)(i + 1);
                });
            });
            return;
        }
        const PairSpec* spec = nullptr;
        for (const PairSpec& p : m_pairs) if (p.local == t.table) spec = &p;
        // Other server rows of ordinary tables are never deleted by clients.
        if (!spec) { drop(t.id); (*step)(i + 1); return; }
        const QString ra = remoteIdOf(spec->a.ref, t.a), rb = remoteIdOf(spec->b.ref, t.b);
        if (ra.isEmpty() || rb.isEmpty()) { drop(t.id); (*step)(i + 1); return; }
        const QString query = spec->a.remote + "=eq." + SupabaseClient::enc(ra) + "&"
                              + spec->b.remote + "=eq." + SupabaseClient::enc(rb);
        m_client->request("PATCH", spec->remote, query, QJsonDocument(QJsonObject{ { "deleted", true } }),
                          "return=minimal", [=, this](const SupabaseClient::Reply& r) {
            if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
            drop(t.id);
            (*step)(i + 1);
        });
    };
    (*step)(0);
}

// ---- Pull ---------------------------------------------------------------------

void SyncEngine::pullTable(const QString& remote, const QStringList& keys,
                           std::function<bool(const QJsonObject&)> apply, Next next)
{
    const QString stored = cursor(remote);
    if (stored == kEpoch) m_seen.remove(remote);   // everything again: it all counts
    // From the cursor less the overlap, unless a later sync has already
    // read past that (settled): then from there.
    QString from = overlapped(stored);
    const QString settledAt = settled(remote);
    if (!settledAt.isEmpty() && (from == kEpoch || parseTime(settledAt) > parseTime(from))) from = settledAt;

    const QString order = [&] {
        QString o = QStringLiteral("updated_at.asc");
        for (const QString& k : keys) o += QLatin1Char(',') + k + QStringLiteral(".asc");
        return o;
    }();
    auto seen = std::make_shared<QHash<QString, QString>>();   // key -> updated_at read in this run
    auto firstAnswer = std::make_shared<QDateTime>();
    auto page = std::make_shared<std::function<void(const QJsonObject&)>>();
    *page = [=, this](const QJsonObject& after) {
        // The first page starts at `from`; each next one right after the
        // last row read, by (updated_at, keys), so pages always move on,
        // however many rows share one updated_at (one statement stamps all
        // the rows it writes with the same time).
        QString filter;
        if (after.isEmpty()) {
            filter = "updated_at=gt." + SupabaseClient::enc(from);
        } else {
            auto quoted = [](const QJsonValue& v) {
                return QLatin1Char('"') + v.toVariant().toString() + QLatin1Char('"');
            };
            const QString t = quoted(after.value("updated_at"));
            QStringList any{ "updated_at.gt." + t };
            QStringList same{ "updated_at.eq." + t };
            for (const QString& k : keys) {
                any << QStringLiteral("and(%1,%2.gt.%3)").arg(same.join(','), k, quoted(after.value(k)));
                same << k + ".eq." + quoted(after.value(k));
            }
            // The same rows, with their lower bound also given on its own:
            // the database then starts reading at the page in the index on
            // updated_at, instead of reading every row from the start and
            // leaving out the ones before it (a cost that grew with each
            // page, so pulling a table cost the square of its size).
            filter = "updated_at=gte." + SupabaseClient::enc(after.value("updated_at").toString()) + "&or="
                     + SupabaseClient::enc(QLatin1Char('(') + any.join(',') + QLatin1Char(')'));
        }
        const QString query = "select=*&" + filter + "&order=" + order + "&limit=" + QString::number(kPageSize);
        m_client->request("GET", remote, query, {}, {}, [=, this](const SupabaseClient::Reply& r) {
            if (!r.ok()) { *page = nullptr; m_lastError = r.error; next(false); return; }
            if (after.isEmpty()) *firstAnswer = r.date;
            const QJsonArray rows = r.json.array();
            if (!rows.isEmpty()) {
                // Rows read again unchanged (the overlap re-reads the last
                // few seconds) are applied again but change nothing.
                const QHash<QString, QString> before = m_seen.value(remote);
                bool changed = false;
                QSqlDatabase db = Database::db();
                db.transaction();
                setGuard(true);
                // The page's rows share their statements: preparing one
                // costs more than running it (an insert or update compiles
                // the table's triggers in), and a first sync applies every
                // job and profile the account can see.
                QHash<QString, std::shared_ptr<QSqlQuery>> statements;
                m_pageStatements = &statements;
                for (const QJsonValue& v : rows) {
                    const QJsonObject o = v.toObject();
                    QStringList parts;
                    for (const QString& k : keys) parts << o.value(k).toVariant().toString();
                    const QString key = parts.join(QLatin1Char('/'));
                    const QString at = o.value("updated_at").toString();
                    // Only a row stored here counts as seen: one that
                    // couldn't be (its parent not here yet) counts as a
                    // change when a later pull stores it.
                    if (!apply(o)) continue;
                    if (before.value(key) != at) changed = true;
                    seen->insert(key, at);
                }
                m_pageStatements = nullptr;
                statements.clear();   // finished before the commit
                setGuard(false);
                db.commit();
                setCursor(remote, rows.last().toObject().value("updated_at").toString());
                if (changed) m_pulledSomething = true;
            }
            if (rows.size() == kPageSize) { (*page)(rows.last().toObject()); return; }   // more pages
            *page = nullptr;
            m_seen.insert(remote, *seen);
            // Everything written before the server's clock at the first
            // page, less the time a write may take to commit and a clock
            // difference between the gateway and the database, is now here.
            if (firstAnswer->isValid())
                setSettled(remote, firstAnswer->toUTC().addSecs(-kSettleSecs).toString(Qt::ISODate));
            next(true);
        });
    };
    (*page)({});
}

bool SyncEngine::applyProfile(const QJsonObject& r)
{
    const int id = ensureUser(r.value("id").toString());
    if (!id) return false;
    // Our own full name comes from private_details; others get the public name.
    const auto u = statement(QStringLiteral(
        "UPDATE users SET role = :role, avatar_color = :color, created_at = :created %1 WHERE id = :id")
            .arg(id == m_me ? QString() : QStringLiteral(", full_name = :name")));
    u->bindValue(QStringLiteral(":role"), r.value("role").toString());
    u->bindValue(QStringLiteral(":color"), r.value("avatar_color").toString(fmt::stableColor(r.value("id").toString())));
    u->bindValue(QStringLiteral(":created"), parseTime(r.value("created_at").toString()));
    if (id != m_me) u->bindValue(QStringLiteral(":name"), r.value("display_name").toString());
    u->bindValue(QStringLiteral(":id"), id);
    u->exec();
    // The badge, from a server that has it (an older one sends neither key,
    // and the row stays "not known"). Only the server sets it: it is never
    // sent back.
    if (r.contains(QLatin1String("verification"))) {
        const QString kind = r.value("verification").toString();
        const bool verified = kind == QLatin1String("company") || kind == QLatin1String("person");
        const QString company = kind == QLatin1String("company") ? r.value("verified_company_name").toString().trimmed()
                                                                 : QString();
        const auto v = statement(QStringLiteral(
            "UPDATE users SET verification = :v, verified_company_name = :n WHERE id = :id"));
        v->bindValue(QStringLiteral(":v"), verified ? kind : QString(QLatin1String("")));
        v->bindValue(QStringLiteral(":n"), company.isEmpty() ? QVariant() : QVariant(company));
        v->bindValue(QStringLiteral(":id"), id);
        v->exec();
        noteServerHasVerification();
    }
    const QVariantMap server{ { "bio", r.value("bio").toString() }, { "skills", r.value("skills").toString() },
                              { "location", r.value("location").toString() },
                              { "private_profile", r.value("private_profile").toBool() ? 1 : 0 },
                              { "experience", r.value("experience").toString() } };
    if (id == m_me) {
        // Edits made here and not yet sent stay; the rest is the server's.
        bool dirty = false;
        const QVariantMap mine = myProfile(&dirty);
        writeMyProfile(takeFromServer(QStringLiteral("profiles"), r.value("id").toString(), dirty,
                                      profilePart(mine, false), server));
        setBase(QStringLiteral("profiles"), r.value("id").toString(), server);
        return true;
    }
    const auto p = statement(QStringLiteral(
        "UPDATE profiles SET bio = :bio, skills = :skills, location = :location, private_profile = :private_profile, "
        "experience = :experience WHERE user_id = :id AND dirty = 0"));
    for (auto it = server.cbegin(); it != server.cend(); ++it) p->bindValue(":" + it.key(), it.value());
    p->bindValue(QStringLiteral(":id"), id);
    return p->exec();
}

// The account's own verification request (employer_verifications), for the
// status in Settings and My jobs. The columns are named: the table grants
// each column but the deciding moderator, so select=* is refused (403,
// 42501). Only what the status needs is asked for, not the IČO, legal name
// or contact details. A server without verification (404: no such table;
// 400: a column it doesn't know; 403: not allowed) leaves the status as it
// was, and so does any other failure: this never stops a sync or shows an
// error. After one of those three answers the request waits an hour
// (meta.verification_retry_at, so restarts don't ask sooner), or until a
// profile comes with the badge: an old server isn't asked on every sync. A
// worker has no request; a worker's copy asks only until it knows whether
// the server has verification at all.
void SyncEngine::pullOwnVerification(Next next)
{
    QSqlQuery role = Database::prepared(QStringLiteral("SELECT role FROM users WHERE id = :me"));
    role.bindValue(QStringLiteral(":me"), m_me);
    const bool employer = role.exec() && role.next() && role.value(0).toString() == QLatin1String("employer");
    if (!employer && (m_foundVerification || serverHasVerification())) {
        next(true);
        return;
    }
    QSqlQuery wait = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = 'verification_retry_at'"));
    if (wait.exec() && wait.next()) {
        // Not after an hour from now either: a clock set back doesn't make it wait longer.
        const qint64 at = wait.value(0).toLongLong(), now = QDateTime::currentMSecsSinceEpoch();
        if (at > now && at <= now + kVerificationRetryMs) {
            next(true);
            return;
        }
    }
    static const QString columns = QStringLiteral(
        "user_id,kind,state,company_name,reject_reason,rejected_by,name_changed_from,updated_at");
    m_client->request("GET", "employer_verifications",
                      "select=" + columns + "&user_id=eq." + SupabaseClient::enc(m_client->userId()), {}, {},
                      [this, next, employer](const SupabaseClient::Reply& r) {
        if (r.status == 404 || r.status == 400 || r.status == 403) {
            Database::exec(QStringLiteral("INSERT OR REPLACE INTO meta(key, value) VALUES('verification_retry_at', '%1')")
                               .arg(QDateTime::currentMSecsSinceEpoch() + kVerificationRetryMs));
        }
        if (!r.ok() || !r.json.isArray()) { next(true); return; }   // keeps what it had
        noteServerHasVerification();
        if (!employer) { next(true); return; }
        const QJsonObject row = r.json.array().first().toObject();
        const QString kind = row.value("kind").toString();
        const auto text = [&row](const char* key) {
            const QString v = row.value(QLatin1String(key)).toString().trimmed();
            return v.isEmpty() ? QVariant() : QVariant(v);
        };
        const QVariantList values{
            kind == QLatin1String("company") || kind == QLatin1String("person") ? QVariant(kind) : QVariant(),
            row.isEmpty() ? QVariant(QStringLiteral("unverified")) : text("state"),
            text("company_name"), text("reject_reason"), text("rejected_by"), text("name_changed_from"),
            row.contains(QLatin1String("updated_at")) ? QVariant(parseTime(row.value("updated_at").toString()))
                                                      : QVariant() };
        if (!values.at(1).isValid()) { next(true); return; }   // a row without a state: not one to show
        QSqlQuery before = Database::prepared(QStringLiteral(
            "SELECT kind, state, company_name, reject_reason, rejected_by, name_changed_from, updated_at "
            "FROM own_verification WHERE user_id = :me"));
        before.bindValue(QStringLiteral(":me"), m_me);
        bool same = before.exec() && before.next();
        for (int i = 0; same && i < values.size(); ++i)
            same = sameValue(before.value(i), values.at(i)) && before.value(i).isNull() == values.at(i).isNull();
        if (!same) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "INSERT INTO own_verification(user_id, kind, state, company_name, reject_reason, rejected_by, "
                "                             name_changed_from, updated_at) "
                "VALUES(:me, :kind, :state, :company, :reason, :by, :renamed, :at) "
                "ON CONFLICT(user_id) DO UPDATE SET kind = excluded.kind, state = excluded.state, "
                "  company_name = excluded.company_name, reject_reason = excluded.reject_reason, "
                "  rejected_by = excluded.rejected_by, name_changed_from = excluded.name_changed_from, "
                "  updated_at = excluded.updated_at"));
            q.bindValue(QStringLiteral(":me"), m_me);
            const char* names[] = { ":kind", ":state", ":company", ":reason", ":by", ":renamed", ":at" };
            for (int i = 0; i < values.size(); ++i) q.bindValue(QLatin1String(names[i]), values.at(i));
            if (q.exec()) m_pulledSomething = true;
        }
        next(true);
    });
}

bool SyncEngine::serverHasVerification() const
{
    QSqlQuery known = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = 'verification_seen'"));
    return known.exec() && known.next() && known.value(0).toString() == QLatin1String("1");
}

void SyncEngine::noteServerHasVerification()
{
    if (m_foundVerification || serverHasVerification()) return;
    m_foundVerification = true;
    // The server has it now: no more waiting to ask for the own request.
    Database::exec(QStringLiteral("DELETE FROM meta WHERE key = 'verification_retry_at'"));
    // Profiles pulled from a server without verification have no badge,
    // and the server adding it didn't change them: the next sync pulls them
    // all again. Noted when this run ends (finish()), after the profiles
    // pull has moved its cursor on.
}

void SyncEngine::pullMyDetails(Next next)
{
    // select=* so a server without the newer columns still answers.
    m_client->request("GET", "private_details", "select=*&user_id=eq." + SupabaseClient::enc(m_client->userId()),
                      {}, {}, [this, next](const SupabaseClient::Reply& r) {
        if (!r.ok()) { m_lastError = r.error; next(false); return; }
        const QJsonObject d = r.json.array().first().toObject();
        if (!d.isEmpty()) {
            const QJsonValue year = d.value("birth_year");
            QVariantMap server{ { "full_name", d.value("full_name").toString() },
                                { "phone", d.value("phone").toString() },
                                { "birth_year", year.isDouble() ? QVariant(year.toInt()) : QVariant() } };
            if (d.contains("hidden_categories")) {
                const QJsonValue hidden = d.value("hidden_categories");
                server.insert("hidden_categories",
                              hidden.isArray() ? QVariant(QString::fromUtf8(QJsonDocument(hidden.toArray())
                                                                                .toJson(QJsonDocument::Compact)))
                                               : QVariant());
            }
            bool dirty = false;
            const QVariantMap mine = myProfile(&dirty);
            QVariantMap take = takeFromServer(QStringLiteral("private_details"), m_client->userId(), dirty,
                                              profilePart(mine, true), server);
            for (auto it = take.begin(); it != take.end();) {
                if (sameValue(it.value(), mine.value(it.key())) && it.value().isNull() == mine.value(it.key()).isNull())
                    it = take.erase(it);
                else
                    ++it;
            }
            if (!take.isEmpty()) {
                setGuard(true);
                writeMyProfile(take);
                setGuard(false);
                m_pulledSomething = true;
            }
            setBase(QStringLiteral("private_details"), m_client->userId(), server);
            m_heardDetails = true;

            // A block between this account and someone was lifted: what it
            // hid comes back only with a full pull, as nothing in it has
            // changed. When this account lifted it (here or on another
            // device: blocks_changed_at), at once. When someone lifted a
            // block on this account (unblocked_by_others_at), at most every
            // few minutes: they alone decide how often that happens, and
            // could otherwise make this copy pull everything on every sync.
            // Until then the stamp stays unhandled, so the pull still comes.
            auto handled = [](const char* key) {
                QSqlQuery q = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = :k"));
                q.bindValue(QStringLiteral(":k"), QString::fromLatin1(key));
                return (q.exec() && q.next()) ? q.value(0).toString() : QString();
            };
            auto setHandled = [](const char* key, const QString& value) {
                QSqlQuery w = Database::prepared(QStringLiteral("INSERT OR REPLACE INTO meta(key, value) VALUES(:k, :v)"));
                w.bindValue(QStringLiteral(":k"), QString::fromLatin1(key));
                w.bindValue(QStringLiteral(":v"), value);
                w.exec();
            };
            const QString own = d.value("blocks_changed_at").toString();
            const QString others = d.value("unblocked_by_others_at").toString();
            const bool ownChanged = !own.isEmpty() && own != handled("blocks_changed_at");
            bool othersChanged = !others.isEmpty() && others != handled("unblocked_by_others_at");
            if (othersChanged && !ownChanged) {
                const qint64 last = handled("full_pull_at").toLongLong();
                const qint64 now = Database::now();
                othersChanged = last <= 0 || now < last || now - last >= kOthersUnblockedPullEvery;
            }
            if (ownChanged || othersChanged) {
                Database::exec(QStringLiteral("DELETE FROM sync_state"));
                if (ownChanged) setHandled("blocks_changed_at", own);
                if (othersChanged) setHandled("unblocked_by_others_at", others);
                setHandled("full_pull_at", QString::number(Database::now()));
            }
        }
        next(true);
    });
}

bool SyncEngine::applyRow(const RowSpec& spec, const QJsonObject& r)
{
    const QString rid = r.value("id").toString();
    QStringList updatable;
    for (const Col& c : spec.cols)
        if (c.update) updatable << c.local;
    // A row this copy created matches by the id it was sent with
    // (insert_id), until the answer to its insert gives it the server id:
    // it may come back in a pull first (sent by another window, or by a
    // run that never heard back).
    int localId = 0;
    bool dirty = false;
    QVariantMap mine;   // this copy's editable fields, when it has unsent edits
    {
        const auto existing = statement(QStringLiteral("SELECT id, dirty%1 FROM %2 WHERE remote_id = :r%3")
                                            .arg(updatable.isEmpty() ? QString() : ", " + updatable.join(", "),
                                                 spec.local,
                                                 spec.ownerSql.isEmpty()
                                                     ? QString()
                                                     : QStringLiteral(" OR (remote_id IS NULL AND insert_id = :r)")));
        existing->bindValue(QStringLiteral(":r"), rid);
        if (existing->exec() && existing->next()) {
            localId = existing->value(0).toInt();
            dirty = existing->value(1).toInt() != 0;
            for (int i = 0; i < updatable.size(); ++i) mine.insert(updatable.at(i), existing->value(2 + i));
        }
    }

    QStringList cols;
    QVariantList values;
    QVariantMap server;   // the server's editable fields
    for (const Col& c : spec.cols) {
        const QJsonValue v = r.value(c.remote);
        QVariant out;
        switch (c.type) {
        case Type::Text: case Type::Int: case Type::Real: case Type::Bool: case Type::Time:
        case Type::OptText: case Type::OptTime: case Type::IntList:
            out = fromJson(c, v);
            if (c.update) server.insert(c.local, out);
            break;
        case Type::Ref: {
            if (v.isNull() || v.toString().isEmpty()) {
                if (!nullableRef(spec.local, c.local)) return false;
                out = QVariant();
                break;
            }
            const QString table = refTable(c.ref, r.value("target_kind").toString(),
                                           r.value("kind").toString(), r.value("title").toString());
            const int id = table == QLatin1String("users") ? ensureUser(v.toString()) : localIdOf(table, v.toString());
            if (!id) {
                if (!nullableRef(spec.local, c.local)) return false;   // parent not visible to us
                out = QVariant();
                break;
            }
            out = id;
            break;
        }
        }
        cols << c.local;
        values << out;
    }
    if (dirty) {
        // Unsent edits here win for the fields they changed; the fields
        // changed on another device since are taken.
        const QVariantMap take = takeFromServer(spec.local, rid, true, mine, server);
        for (const QString& c : updatable) {
            if (take.contains(c)) continue;
            const qsizetype i = cols.indexOf(c);
            cols.removeAt(i);
            values.removeAt(i);
        }
    }

    // A transaction recorded locally before the server's arrived: adopt it.
    if (!localId && spec.local == QLatin1String("transactions")) {
        const auto adopt = statement(QStringLiteral(
            "SELECT id FROM transactions WHERE remote_id IS NULL AND application_id = :a"));
        adopt->bindValue(QStringLiteral(":a"), values.at(cols.indexOf("application_id")));
        if (adopt->exec() && adopt->next()) localId = adopt->value(0).toInt();
    }

    std::shared_ptr<QSqlQuery> q;
    if (localId) {
        QStringList sets;
        for (const QString& c : cols) sets << c + " = :" + c;
        q = statement(QStringLiteral("UPDATE %1 SET %2, remote_id = :rid WHERE id = :id")
                          .arg(spec.local, sets.join(", ")));
        q->bindValue(QStringLiteral(":id"), localId);
    } else {
        QStringList params;
        for (const QString& c : cols) params << ":" + c;
        q = statement(QStringLiteral("INSERT INTO %1(%2, remote_id) VALUES(%3, :rid)")
                          .arg(spec.local, cols.join(", "), params.join(", ")));
    }
    for (int i = 0; i < cols.size(); ++i) q->bindValue(":" + cols.at(i), values.at(i));
    q->bindValue(QStringLiteral(":rid"), rid);
    if (!q->exec()) {
        qWarning("SyncEngine: could not store %s %s: %s", qUtf8Printable(spec.local), qUtf8Printable(rid),
                 qUtf8Printable(q->lastError().text()));
        return false;
    }
    if (!updatable.isEmpty()) setBase(spec.local, rid, server);
    return true;
}

bool SyncEngine::applyPair(const PairSpec& spec, const QJsonObject& r)
{
    auto mapKey = [this](const Col& c, const QString& rid) {
        return c.ref == QLatin1String("users") ? ensureUser(rid) : localIdOf(c.ref, rid);
    };
    const int a = mapKey(spec.a, r.value(spec.a.remote).toString());
    const int b = mapKey(spec.b, r.value(spec.b.remote).toString());
    if (!a || !b) return false;
    std::shared_ptr<QSqlQuery> q;
    if (r.value("deleted").toBool()) {
        q = statement(QStringLiteral("DELETE FROM %1 WHERE %2 = :a AND %3 = :b AND dirty = 0")
                          .arg(spec.local, spec.a.local, spec.b.local));
    } else {
        q = statement(QStringLiteral("INSERT OR IGNORE INTO %1(%2, %3, %4) VALUES(:a, :b, :t)")
                          .arg(spec.local, spec.a.local, spec.b.local, spec.localTime));
        q->bindValue(QStringLiteral(":t"), parseTime(r.value("created_at").toString()));
    }
    q->bindValue(QStringLiteral(":a"), a);
    q->bindValue(QStringLiteral(":b"), b);
    return q->exec();
}

QString SyncEngine::keepSqlFor(const QString& local)
{
    // A job stays while anything here still points at it: the account's
    // applications and reviews, and its conversations about someone else's
    // job (a worker can message about a job without applying, and the chat
    // must outlive the job leaving their view: it may be needed for a
    // report). The account's own job is not kept for its chats: the owner
    // always sees it, so gone means deleted (on another device or the
    // website). Deleting it here does to its chats what the server did
    // (Migrations v18): each is kept, as the pair's general chat or, when
    // they have one, as a chat about a deleted job.
    // job_id is never NULL in these tables except conversations, where a
    // NULL in the IN list would keep every job.
    if (local == QLatin1String("jobs"))
        return QStringLiteral("id IN (SELECT job_id FROM applications) "
                              "OR id IN (SELECT job_id FROM reviews) "
                              "OR (employer_id <> :me "
                              "AND id IN (SELECT job_id FROM conversations WHERE job_id IS NOT NULL))");
    if (local == QLatin1String("posts") || local == QLatin1String("post_comments"))
        return QStringLiteral("author_id = :me");
    if (local == QLatin1String("reviews"))
        return QStringLiteral("reviewer_id = :me");
    return QStringLiteral("0");
}

void SyncEngine::reconcile(const QString& table, Next next)
{
    // 1000 ids a request (the server's db-max-rows), each page starting after
    // the last id read. Paged by offset, a row hidden on the server between
    // two requests moved the next page back by one: its first id was never
    // read, and that row was dropped here although the server still had it.
    auto ids = std::make_shared<QSet<QString>>();
    auto page = std::make_shared<std::function<void(const QString&)>>();
    *page = [=, this](const QString& after) {
        QString query = QStringLiteral("select=id&order=id&limit=1000");
        if (!after.isEmpty()) query += QStringLiteral("&id=gt.") + SupabaseClient::enc(after);
        m_client->request("GET", table, query, {}, {}, [=, this](const SupabaseClient::Reply& r) {
            if (!r.ok()) { m_lastError = r.error; next(false); return; }
            const QJsonArray rows = r.json.array();
            for (const QJsonValue& v : rows) ids->insert(v.toObject().value("id").toString());
            if (rows.size() == 1000) { (*page)(rows.last().toObject().value("id").toString()); return; }
            if (reconcileLocal(table, *ids)) m_pulledSomething = true;
            if (table == QLatin1String("profiles")) { fetchProfiles(placeholdersShown(*ids), next); return; }
            next(true);
        });
    };
    (*page)(QString());
}

// Someone else's profile kept here that the server no longer shows this
// account (20261228000100_profile_visibility.sql: someone who may be under
// 18 and has nothing to do with it, or has blocked it) goes back to the
// placeholder ensureUser() writes: the row stays, since chats, applications
// and reviews refer to it. Accounts signed in on this computer keep theirs.
bool SyncEngine::reconcileProfiles(const QSet<QString>& serverIds)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.id, u.remote_id FROM users u LEFT JOIN profiles p ON p.user_id = u.id "
        "WHERE u.remote_id IS NOT NULL AND u.id <> :me AND u.password_hash = '!' "
        "AND (u.full_name <> :placeholder OR COALESCE(p.bio, '') <> '' OR COALESCE(p.location, '') <> '' "
        "OR COALESCE(p.skills, '') <> '' OR COALESCE(p.experience, '') <> '')"));
    q.bindValue(QStringLiteral(":me"), m_me);
    q.bindValue(QStringLiteral(":placeholder"), QString::fromLatin1(kPlaceholderName));
    QList<int> gone;
    if (q.exec()) {
        while (q.next())
            if (!serverIds.contains(q.value(1).toString())) gone << q.value(0).toInt();
    }
    if (gone.isEmpty()) return false;
    setGuard(true);
    for (int id : gone) {
        QSqlQuery u = Database::prepared(QStringLiteral("UPDATE users SET full_name = :placeholder WHERE id = :id"));
        u.bindValue(QStringLiteral(":placeholder"), QString::fromLatin1(kPlaceholderName));
        u.bindValue(QStringLiteral(":id"), id);
        u.exec();
        QSqlQuery p = Database::prepared(QStringLiteral(
            "UPDATE profiles SET bio = '', location = '', skills = '', experience = '' WHERE user_id = :id"));
        p.bindValue(QStringLiteral(":id"), id);
        p.exec();
    }
    setGuard(false);
    return true;
}

QStringList SyncEngine::placeholdersShown(const QSet<QString>& serverIds) const
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT remote_id FROM users WHERE remote_id IS NOT NULL AND id <> :me AND password_hash = '!' "
        "AND full_name = :placeholder ORDER BY remote_id"));
    q.bindValue(QStringLiteral(":me"), m_me);
    q.bindValue(QStringLiteral(":placeholder"), QString::fromLatin1(kPlaceholderName));
    QStringList out;
    if (q.exec()) {
        while (q.next())
            if (serverIds.contains(q.value(0).toString())) out << q.value(0).toString();
    }
    return out;
}

// The profiles of these ids, 100 a request: someone shown as the placeholder
// whose profile the server now shows (it became visible without its
// updated_at moving past this copy's cursor).
void SyncEngine::fetchProfiles(QStringList ids, Next next)
{
    if (ids.isEmpty()) { next(true); return; }
    const QStringList batch = ids.mid(0, 100);
    ids = ids.mid(batch.size());
    m_client->request("GET", "profiles",
                      "select=*&id=in." + SupabaseClient::enc(QLatin1Char('(') + batch.join(',') + QLatin1Char(')')),
                      {}, {}, [this, ids, next](const SupabaseClient::Reply& r) {
        if (!r.ok()) { m_lastError = r.error; next(false); return; }
        setGuard(true);
        for (const QJsonValue& v : r.json.array())
            if (applyProfile(v.toObject())) m_pulledSomething = true;
        setGuard(false);
        fetchProfiles(ids, next);
    });
}

bool SyncEngine::reconcileLocal(const QString& local, const QSet<QString>& serverIds)
{
    if (local == QLatin1String("profiles")) return reconcileProfiles(serverIds);
    const QString keepSql = keepSqlFor(local);
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, remote_id FROM %1 WHERE remote_id IS NOT NULL AND dirty = 0 AND NOT (%2)")
            .arg(local, keepSql));
    q.bindValue(QStringLiteral(":me"), m_me);
    QList<QPair<int, QString>> gone;
    if (q.exec()) {
        while (q.next())
            if (!serverIds.contains(q.value(1).toString())) gone.append({ q.value(0).toInt(), q.value(1).toString() });
    }
    // Someone else's job kept for those references is still out of this
    // account's view on the server (closed, hidden after reports, over
    // their age): hide it here too, so Find work and the job's page don't
    // offer it.
    QList<int> hide;
    if (local == QLatin1String("jobs")) {
        QSqlQuery k = Database::prepared(QStringLiteral(
            "SELECT id, remote_id FROM jobs WHERE remote_id IS NOT NULL AND dirty = 0 AND hidden = 0 "
            "AND employer_id <> :me AND (%1)").arg(keepSql));
        k.bindValue(QStringLiteral(":me"), m_me);
        if (k.exec()) {
            while (k.next()) if (!serverIds.contains(k.value(1).toString())) hide << k.value(0).toInt();
        }
    }
    if (gone.isEmpty() && hide.isEmpty()) return false;
    setGuard(true);
    for (const auto& [id, rid] : gone) {
        QSqlQuery d = Database::prepared(QStringLiteral("DELETE FROM %1 WHERE id = :id").arg(local));
        d.bindValue(QStringLiteral(":id"), id);
        d.exec();
        dropBase(local, rid);
    }
    for (int id : hide) {
        QSqlQuery h = Database::prepared(QStringLiteral("UPDATE jobs SET hidden = 1 WHERE id = :id"));
        h.bindValue(QStringLiteral(":id"), id);
        h.exec();
    }
    setGuard(false);
    return true;
}

} // namespace mw
