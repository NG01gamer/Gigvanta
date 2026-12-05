#include "online/SyncEngine.h"

#include "database/Database.h"
#include "online/SupabaseClient.h"
#include "utils/Formatting.h"

#include <QJsonArray>
#include <QRegularExpression>
#include <QSet>
#include <QSqlError>
#include <QSqlQuery>
#include <QSqlRecord>
#include <QTimer>

namespace mw {

namespace {

constexpr int kPageSize = 500;
constexpr int kPushBatch = 200;
const QString kEpoch = QStringLiteral("1970-01-01T00:00:00+00:00");

using Type = SyncEngine::Type;
using Col = SyncEngine::Col;

Col text(const char* name, bool update = false) { return { name, name, Type::Text, {}, true, update }; }
Col integer(const char* name, bool update = false) { return { name, name, Type::Int, {}, true, update }; }
Col real(const char* name, bool update = false) { return { name, name, Type::Real, {}, true, update }; }
Col boolean(const char* name, bool update = false) { return { name, name, Type::Bool, {}, true, update }; }
Col time(const char* name) { return { name, name, Type::Time, {}, false, false }; }
Col ref(const char* name, const char* table) { return { name, name, Type::Ref, table, true, false }; }

// Report targets live in different tables depending on their kind.
QString reportTargetTable(const QString& kind)
{
    static const QHash<QString, QString> map = {
        { "job", "jobs" }, { "user", "users" }, { "message", "messages" },
        { "post", "posts" }, { "comment", "post_comments" } };
    return map.value(kind);
}

// A notification links to the conversation for "message", the post for
// "comment", otherwise the job.
QString notificationLinkTable(const QString& kind)
{
    if (kind == QLatin1String("message")) return QStringLiteral("conversations");
    if (kind == QLatin1String("comment")) return QStringLiteral("posts");
    return QStringLiteral("jobs");
}

// Which local table a polymorphic reference points into for this row.
QString refTable(const QString& ref, const QString& targetKind, const QString& notificationKind)
{
    if (ref == QLatin1String("*report")) return reportTargetTable(targetKind);
    if (ref == QLatin1String("*notify")) return notificationLinkTable(notificationKind);
    return ref;
}

// Columns that may legitimately point at nothing.
bool nullableRef(const QString& table, const QString& col)
{
    return (table == QLatin1String("conversations") && col == QLatin1String("job_id"))
        || (table == QLatin1String("notifications") && col == QLatin1String("link_id"));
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
            { "hidden", "hidden", Type::Bool, {}, false, false }, time("created_at") } },
        { "applications", "applications", "worker_id = :me",
          { ref("job_id", "jobs"), ref("worker_id", "users"), text("cover_message", true),
            text("status", true), real("hours", true), time("created_at"), time("updated_at") } },
        { "conversations", "conversations", "user_a = :me OR user_b = :me",
          { ref("user_a", "users"), ref("user_b", "users"), ref("job_id", "jobs"),
            time("last_message_at") } },
        { "messages", "messages", "sender_id = :me",
          { ref("conversation_id", "conversations"), ref("sender_id", "users"), text("body"),
            boolean("read", true), time("created_at") } },
        { "reviews", "reviews", "reviewer_id = :me",
          { ref("job_id", "jobs"), ref("reviewer_id", "users"), ref("target_id", "users"),
            integer("rating"), text("comment"), time("created_at") } },
        { "transactions", "transactions", {},
          { ref("application_id", "applications"), real("amount"), time("completed_at") } },
        { "reports", "reports", "reporter_id = :me",
          { ref("reporter_id", "users"), text("target_kind"),
            { "target_id", "target_id", Type::Ref, "*report", true, false },
            text("reason"), time("created_at") } },
        { "posts", "posts", "author_id = :me",
          { ref("author_id", "users"), text("body", true), boolean("deleted", true),
            { "hidden", "hidden", Type::Bool, {}, false, false }, time("created_at") } },
        { "post_comments", "post_comments", "author_id = :me",
          { ref("post_id", "posts"), ref("author_id", "users"), text("body", true),
            boolean("deleted", true), { "hidden", "hidden", Type::Bool, {}, false, false },
            time("created_at") } },
        { "notifications", "notifications", {},
          { ref("user_id", "users"), text("kind"), text("title"), text("body"),
            boolean("read", true), time("created_at"),
            // Pulled only: the job, the conversation for a message, or the
            // post for a comment (so after posts: it may arrive in the same pull).
            { "link_id", "link_id", Type::Ref, "*notify", false, false } } },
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
    emit busyChanged();
    setGuard(false);   // in case a previous run was interrupted

    QList<Step> steps;
    steps << [this](Next n) { backfillV6(n); };
    steps << [this](Next n) { pushProfile(n); };
    for (const RowSpec& s : m_rows) {
        if (s.local == QLatin1String("reports") || s.local == QLatin1String("posts")
            || s.local == QLatin1String("post_comments"))
            continue;   // pushed after the pairs below (they may target posts)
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

    steps << [this](Next n) { pullTable("profiles", [this](const QJsonObject& r) { return applyProfile(r); }, n); };
    steps << [this](Next n) { pullMyDetails(n); };
    for (const RowSpec& s : m_rows) {
        steps << [this, s](Next n) { pullTable(s.remote, [this, s](const QJsonObject& r) { return applyRow(s, r); }, n); };
    }
    for (const PairSpec& p : m_pairs) {
        steps << [this, p](Next n) { pullTable(p.remote, [this, p](const QJsonObject& r) { return applyPair(p, r); }, n); };
    }
    // Drop what RLS no longer lets this account see (hidden, blocked, closed),
    // keeping anything the account owns or still references. Applications
    // go when their job was deleted (the server cascades), before the jobs
    // they would otherwise keep.
    for (const char* table : { "applications", "jobs", "posts", "post_comments" })
        steps << [this, table](Next n) { reconcile(QString::fromLatin1(table), n); };
    run(steps, 0);
}

void SyncEngine::run(QList<Step> steps, int index)
{
    if (index >= steps.size()) { finish(true, {}); return; }
    Step step = steps.at(index);
    step([this, steps, index](bool ok) {
        if (!ok) { finish(false, m_lastError); return; }
        run(steps, index + 1);
    });
}

void SyncEngine::finish(bool ok, const QString& error)
{
    setGuard(false);
    m_busy = false;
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

int SyncEngine::localIdOf(const QString& table, const QString& remoteId) const
{
    if (remoteId.isEmpty()) return 0;
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT id FROM %1 WHERE remote_id = :r").arg(table));
    q.bindValue(QStringLiteral(":r"), remoteId);
    return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
}

int SyncEngine::ensureUser(const QString& remoteId)
{
    if (remoteId.isEmpty()) return 0;
    if (const int id = localIdOf("users", remoteId)) return id;
    // A placeholder until the profile arrives; it can't sign in locally.
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO users(email, full_name, password_hash, role, avatar_color, created_at, remote_id) "
        "VALUES(:email, 'Gigvanta user', '!', 'worker', :color, :now, :r)"));
    q.bindValue(QStringLiteral(":color"), fmt::stableColor(remoteId));
    q.bindValue(QStringLiteral(":email"), remoteId + QStringLiteral("@users.gigvanta.invalid"));
    q.bindValue(QStringLiteral(":now"), Database::now());
    q.bindValue(QStringLiteral(":r"), remoteId);
    if (!q.exec()) return 0;
    const int id = q.lastInsertId().toInt();
    QSqlQuery p = Database::prepared(QStringLiteral("INSERT OR IGNORE INTO profiles(user_id) VALUES(:id)"));
    p.bindValue(QStringLiteral(":id"), id);
    p.exec();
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
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO sync_state(table_name, cursor) VALUES(:t, :c) "
        "ON CONFLICT(table_name) DO UPDATE SET cursor = excluded.cursor"));
    q.bindValue(QStringLiteral(":t"), table);
    q.bindValue(QStringLiteral(":c"), value);
    q.exec();
}

void SyncEngine::setGuard(bool on)
{
    Database::exec(QStringLiteral("UPDATE sync_guard SET active = %1").arg(on ? 1 : 0));
}

// ---- Push ---------------------------------------------------------------------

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

void SyncEngine::pushProfile(Next next)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.full_name, u.dirty, p.dirty, COALESCE(p.bio,''), COALESCE(p.skills,''), "
        "       COALESCE(p.location,''), COALESCE(p.private_profile,0), COALESCE(p.phone,''), "
        "       COALESCE(p.birth_year,0), COALESCE(p.experience,'') "
        "FROM users u LEFT JOIN profiles p ON p.user_id = u.id WHERE u.id = :me"));
    q.bindValue(QStringLiteral(":me"), m_me);
    if (!q.exec() || !q.next() || (q.value(1).toInt() == 0 && q.value(2).toInt() == 0)) { next(true); return; }

    const QString uid = m_client->userId();
    const QJsonObject profile{ { "bio", q.value(3).toString() }, { "skills", q.value(4).toString() },
                               { "location", q.value(5).toString() },
                               { "experience", q.value(9).toString() },
                               { "private_profile", q.value(6).toInt() != 0 } };
    const int birthYear = q.value(8).toInt();
    const QJsonObject details{ { "full_name", q.value(0).toString() }, { "phone", q.value(7).toString() },
                               { "birth_year", birthYear > 0 ? QJsonValue(birthYear) : QJsonValue() } };

    auto done = [this, next](const SupabaseClient::Reply& r) {
        if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
        setGuard(true);
        Database::exec(QStringLiteral("UPDATE users SET dirty = 0 WHERE id = %1").arg(m_me));
        Database::exec(QStringLiteral("UPDATE profiles SET dirty = 0 WHERE user_id = %1").arg(m_me));
        setGuard(false);
        if (!r.ok()) emit rejected(tr("Your profile couldn't be saved: %1").arg(r.error));
        next(true);
    };
    m_client->request("PATCH", "profiles", "id=eq." + SupabaseClient::enc(uid), QJsonDocument(profile),
                      "return=minimal", [this, uid, details, done](const SupabaseClient::Reply& r) {
        if (!r.ok()) { done(r); return; }
        m_client->request("PATCH", "private_details", "user_id=eq." + SupabaseClient::enc(uid),
                          QJsonDocument(details), "return=minimal", done);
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
        case Type::Time: break;
        case Type::Ref: {
            const QString table = refTable(c.ref, row.value("target_kind").toString(),
                                           row.value("kind").toString());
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
            m_client->request("POST", spec.remote, {}, QJsonDocument(body), "return=representation",
                              [=, this](const SupabaseClient::Reply& r) {
                if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
                if (r.ok()) {
                    const QString rid = r.json.array().first().toObject().value("id").toString();
                    setGuard(true);
                    QSqlQuery u = Database::prepared(QStringLiteral("UPDATE %1 SET remote_id = :r WHERE id = :id")
                                                         .arg(spec.local));
                    u.bindValue(QStringLiteral(":r"), rid);
                    u.bindValue(QStringLiteral(":id"), it.id);
                    u.exec();
                    setGuard(false);
                    clearDirtyIfUnchanged(it);
                } else if (r.status == 409 && !uniqueKey(spec.remote).isEmpty()) {
                    adoptExisting(spec, it.id, body, continueWith);
                    return;
                } else {
                    // Refused (permissions, limits): undo it locally. A
                    // message's text is handed back first, so it can go back
                    // into the message box instead of vanishing.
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
                    emit rejected(refusalMessage(spec.remote));
                    // Show it gone now, with the message saying so, rather
                    // than as "sent" until the end of the run.
                    if (message) emit changed();
                }
                continueWith();
            });
            return;
        }

        QJsonObject body;
        buildBody(spec, it.row, false, &body);
        if (body.isEmpty()) { clearDirtyIfUnchanged(it); continueWith(); return; }
        m_client->request("PATCH", spec.remote, "id=eq." + SupabaseClient::enc(it.remoteId), QJsonDocument(body),
                          "return=representation", [=, this](const SupabaseClient::Reply& r) {
            if (isNetworkError(r.status)) { m_lastError = r.error; next(false); return; }
            const QJsonArray rows = r.json.array();
            if (r.ok() && !rows.isEmpty()) {
                clearDirtyIfUnchanged(it);
            } else {
                // Refused or not visible any more: take the server's version (if any).
                setGuard(true);
                QSqlQuery u = Database::prepared(QStringLiteral("UPDATE %1 SET dirty = 0 WHERE id = :id").arg(spec.local));
                u.bindValue(QStringLiteral(":id"), it.id);
                u.exec();
                setGuard(false);
                setCursor(spec.remote, kEpoch);   // re-pull to restore the server's state
                qInfo("SyncEngine: server refused %s update: %s", qUtf8Printable(spec.remote), qUtf8Printable(r.error));
                emit rejected(refusalMessage(spec.remote));
            }
            continueWith();
        });
    };
    (*step)(0);
}

void SyncEngine::adoptExisting(const RowSpec& spec, int localId, const QJsonObject& body,
                               std::function<void()> then)
{
    QStringList filters{ QStringLiteral("select=id") };
    for (const QString& k : uniqueKey(spec.remote)) {
        const QJsonValue v = body.value(k);
        filters << (v.isNull() ? k + "=is.null" : k + "=eq." + SupabaseClient::enc(v.toVariant().toString()));
    }
    m_client->request("GET", spec.remote, filters.join('&'), {}, {}, [=, this](const SupabaseClient::Reply& r) {
        const QString rid = r.json.array().first().toObject().value("id").toString();
        setGuard(true);
        if (r.ok() && !rid.isEmpty() && !localIdOf(spec.local, rid)) {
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
                if (!r.ok() || r.json.array().isEmpty()) {
                    // The job's conversations and messages went with it
                    // here (they do on the server too, once a delete goes
                    // through): pull them again along with the job.
                    for (const char* table : { "jobs", "conversations", "messages" })
                        setCursor(QString::fromLatin1(table), kEpoch);
                    emit rejected(tr("Your job couldn't be deleted online, so it is back in My jobs."));
                }
                drop(t.id);
                (*step)(i + 1);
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

void SyncEngine::pullTable(const QString& remote, std::function<bool(const QJsonObject&)> apply, Next next)
{
    const QString from = overlapped(cursor(remote));
    const QString query = "select=*&updated_at=gt." + SupabaseClient::enc(from)
                          + "&order=updated_at.asc&limit=" + QString::number(kPageSize);
    m_client->request("GET", remote, query, {}, {}, [=, this](const SupabaseClient::Reply& r) {
        if (!r.ok()) { m_lastError = r.error; next(false); return; }
        const QJsonArray rows = r.json.array();
        if (!rows.isEmpty()) {
            QSqlDatabase db = Database::db();
            db.transaction();
            setGuard(true);
            for (const QJsonValue& v : rows) apply(v.toObject());
            setGuard(false);
            db.commit();
            setCursor(remote, rows.last().toObject().value("updated_at").toString());
            m_pulledSomething = true;
        }
        if (rows.size() == kPageSize) pullTable(remote, apply, next);   // more pages
        else next(true);
    });
}

bool SyncEngine::applyProfile(const QJsonObject& r)
{
    const int id = ensureUser(r.value("id").toString());
    if (!id) return false;
    // Our own full name comes from private_details; others get the public name.
    QSqlQuery u = Database::prepared(QStringLiteral(
        "UPDATE users SET role = :role, avatar_color = :color, created_at = :created %1 WHERE id = :id")
            .arg(id == m_me ? QString() : QStringLiteral(", full_name = :name")));
    u.bindValue(QStringLiteral(":role"), r.value("role").toString());
    u.bindValue(QStringLiteral(":color"), r.value("avatar_color").toString(fmt::stableColor(r.value("id").toString())));
    u.bindValue(QStringLiteral(":created"), parseTime(r.value("created_at").toString()));
    if (id != m_me) u.bindValue(QStringLiteral(":name"), r.value("display_name").toString());
    u.bindValue(QStringLiteral(":id"), id);
    u.exec();
    QSqlQuery p = Database::prepared(QStringLiteral(
        "UPDATE profiles SET bio = :bio, skills = :skills, location = :loc, private_profile = :priv, "
        "experience = :exp WHERE user_id = :id AND dirty = 0"));
    p.bindValue(QStringLiteral(":bio"), r.value("bio").toString());
    p.bindValue(QStringLiteral(":skills"), r.value("skills").toString());
    p.bindValue(QStringLiteral(":loc"), r.value("location").toString());
    p.bindValue(QStringLiteral(":priv"), r.value("private_profile").toBool() ? 1 : 0);
    p.bindValue(QStringLiteral(":exp"), r.value("experience").toString());
    p.bindValue(QStringLiteral(":id"), id);
    return p.exec();
}

void SyncEngine::pullMyDetails(Next next)
{
    m_client->request("GET", "private_details",
                      "select=full_name,phone,birth_year&user_id=eq." + SupabaseClient::enc(m_client->userId()),
                      {}, {}, [this, next](const SupabaseClient::Reply& r) {
        if (!r.ok()) { m_lastError = r.error; next(false); return; }
        const QJsonObject d = r.json.array().first().toObject();
        if (!d.isEmpty()) {
            setGuard(true);
            QSqlQuery u = Database::prepared(QStringLiteral(
                "UPDATE users SET full_name = :name WHERE id = :me AND dirty = 0"));
            u.bindValue(QStringLiteral(":name"), d.value("full_name").toString());
            u.bindValue(QStringLiteral(":me"), m_me);
            u.exec();
            QSqlQuery p = Database::prepared(QStringLiteral(
                "UPDATE profiles SET phone = :phone, birth_year = :year WHERE user_id = :me AND dirty = 0"));
            p.bindValue(QStringLiteral(":phone"), d.value("phone").toString());
            const QJsonValue year = d.value("birth_year");
            p.bindValue(QStringLiteral(":year"), year.isDouble() ? QVariant(year.toInt()) : QVariant());
            p.bindValue(QStringLiteral(":me"), m_me);
            p.exec();
            setGuard(false);
        }
        next(true);
    });
}

bool SyncEngine::applyRow(const RowSpec& spec, const QJsonObject& r)
{
    const QString rid = r.value("id").toString();
    QSqlQuery existing = Database::prepared(QStringLiteral("SELECT id, dirty FROM %1 WHERE remote_id = :r").arg(spec.local));
    existing.bindValue(QStringLiteral(":r"), rid);
    int localId = 0;
    if (existing.exec() && existing.next()) {
        if (existing.value(1).toInt()) return true;   // local edit wins until pushed
        localId = existing.value(0).toInt();
    }

    QStringList cols;
    QVariantList values;
    for (const Col& c : spec.cols) {
        const QJsonValue v = r.value(c.remote);
        QVariant out;
        switch (c.type) {
        case Type::Text: out = v.toString(); break;
        case Type::Int:  out = v.toInteger(); break;
        case Type::Real: out = v.isNull() ? QVariant() : QVariant(v.toDouble()); break;
        case Type::Bool: out = v.toBool() ? 1 : 0; break;
        case Type::Time: out = parseTime(v.toString()); break;
        case Type::Ref: {
            if (v.isNull() || v.toString().isEmpty()) {
                if (!nullableRef(spec.local, c.local)) return false;
                out = QVariant();
                break;
            }
            const QString table = refTable(c.ref, r.value("target_kind").toString(),
                                           r.value("kind").toString());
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

    // A transaction recorded locally before the server's arrived: adopt it.
    if (!localId && spec.local == QLatin1String("transactions")) {
        QSqlQuery adopt = Database::prepared(QStringLiteral(
            "SELECT id FROM transactions WHERE remote_id IS NULL AND application_id = :a"));
        adopt.bindValue(QStringLiteral(":a"), values.at(cols.indexOf("application_id")));
        if (adopt.exec() && adopt.next()) localId = adopt.value(0).toInt();
    }

    QSqlQuery q;
    if (localId) {
        QStringList sets;
        for (const QString& c : cols) sets << c + " = :" + c;
        q = Database::prepared(QStringLiteral("UPDATE %1 SET %2, remote_id = :rid WHERE id = :id")
                                   .arg(spec.local, sets.join(", ")));
        q.bindValue(QStringLiteral(":id"), localId);
    } else {
        QStringList params;
        for (const QString& c : cols) params << ":" + c;
        q = Database::prepared(QStringLiteral("INSERT INTO %1(%2, remote_id) VALUES(%3, :rid)")
                                   .arg(spec.local, cols.join(", "), params.join(", ")));
    }
    for (int i = 0; i < cols.size(); ++i) q.bindValue(":" + cols.at(i), values.at(i));
    q.bindValue(QStringLiteral(":rid"), rid);
    if (!q.exec()) {
        qWarning("SyncEngine: could not store %s %s: %s", qUtf8Printable(spec.local), qUtf8Printable(rid),
                 qUtf8Printable(q.lastError().text()));
        return false;
    }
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
    QSqlQuery q;
    if (r.value("deleted").toBool()) {
        q = Database::prepared(QStringLiteral("DELETE FROM %1 WHERE %2 = :a AND %3 = :b AND dirty = 0")
                                   .arg(spec.local, spec.a.local, spec.b.local));
    } else {
        q = Database::prepared(QStringLiteral("INSERT OR IGNORE INTO %1(%2, %3, %4) VALUES(:a, :b, :t)")
                                   .arg(spec.local, spec.a.local, spec.b.local, spec.localTime));
        q.bindValue(QStringLiteral(":t"), parseTime(r.value("created_at").toString()));
    }
    q.bindValue(QStringLiteral(":a"), a);
    q.bindValue(QStringLiteral(":b"), b);
    return q.exec();
}

QString SyncEngine::keepSqlFor(const QString& local)
{
    // A job stays while anything here still points at it: the account's
    // applications and reviews, and its conversations about the job (a
    // worker can message about a job without applying, and the chat must
    // outlive the job leaving their view: it may be needed for a report).
    // job_id is never NULL in these tables except conversations, where a
    // NULL in the IN list would keep every job.
    if (local == QLatin1String("jobs"))
        return QStringLiteral("employer_id = :me OR id IN (SELECT job_id FROM applications) "
                              "OR id IN (SELECT job_id FROM reviews) "
                              "OR id IN (SELECT job_id FROM conversations WHERE job_id IS NOT NULL)");
    if (local == QLatin1String("posts") || local == QLatin1String("post_comments"))
        return QStringLiteral("author_id = :me");
    return QStringLiteral("0");
}

void SyncEngine::reconcile(const QString& table, Next next)
{
    auto ids = std::make_shared<QSet<QString>>();
    auto page = std::make_shared<std::function<void(int)>>();
    *page = [=, this](int offset) {
        m_client->request("GET", table, "select=id&order=id&limit=1000&offset=" + QString::number(offset), {}, {},
                          [=, this](const SupabaseClient::Reply& r) {
            if (!r.ok()) { m_lastError = r.error; next(false); return; }
            const QJsonArray rows = r.json.array();
            for (const QJsonValue& v : rows) ids->insert(v.toObject().value("id").toString());
            if (rows.size() == 1000) { (*page)(offset + 1000); return; }
            if (reconcileLocal(table, *ids)) m_pulledSomething = true;
            next(true);
        });
    };
    (*page)(0);
}

bool SyncEngine::reconcileLocal(const QString& local, const QSet<QString>& serverIds)
{
    const QString keepSql = keepSqlFor(local);
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT id, remote_id FROM %1 WHERE remote_id IS NOT NULL AND dirty = 0 AND NOT (%2)")
            .arg(local, keepSql));
    q.bindValue(QStringLiteral(":me"), m_me);
    QList<int> gone;
    if (q.exec()) {
        while (q.next()) if (!serverIds.contains(q.value(1).toString())) gone << q.value(0).toInt();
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
    for (int id : gone) {
        QSqlQuery d = Database::prepared(QStringLiteral("DELETE FROM %1 WHERE id = :id").arg(local));
        d.bindValue(QStringLiteral(":id"), id);
        d.exec();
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
