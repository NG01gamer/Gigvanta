#include "database/Migrations.h"

#include "database/Database.h"
#include "services/SeedData.h"

#include <QSqlDatabase>
#include <QSqlQuery>
#include <QSqlError>
#include <QRegularExpression>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QDebug>

namespace mw {

namespace {

// Canonical initial schema (v1). Keep EXACTLY in sync with seed/schema.sql.
// No semicolons appear inside string literals here, so a simple split on ';'
// is safe.
constexpr const char* kSchemaV1 = R"SQL(
CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  email TEXT UNIQUE NOT NULL,
  full_name TEXT NOT NULL,
  password_hash TEXT NOT NULL,
  role TEXT NOT NULL CHECK(role IN ('worker','employer')),
  avatar_color TEXT DEFAULT '#7A8B2E',
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS profiles (
  user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  bio TEXT DEFAULT '',
  location TEXT DEFAULT 'Prague',
  skills TEXT DEFAULT '',
  birth_year INTEGER,
  phone TEXT DEFAULT ''
);
CREATE TABLE IF NOT EXISTS jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  employer_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  description TEXT NOT NULL,
  category TEXT NOT NULL,
  location TEXT NOT NULL,
  payment_type TEXT NOT NULL CHECK(payment_type IN ('hourly','fixed')),
  payment REAL NOT NULL,
  duration TEXT NOT NULL,
  remote INTEGER NOT NULL DEFAULT 0,
  skills TEXT DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','closed','draft')),
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_jobs_category ON jobs(category);
CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status);
CREATE TABLE IF NOT EXISTS applications (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  job_id INTEGER NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
  worker_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  cover_message TEXT DEFAULT '',
  status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','accepted','rejected','in_progress','completed','withdrawn')),
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE(job_id, worker_id)
);
CREATE INDEX IF NOT EXISTS idx_apps_worker ON applications(worker_id);
CREATE INDEX IF NOT EXISTS idx_apps_job ON applications(job_id);
CREATE TABLE IF NOT EXISTS conversations (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_a INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  user_b INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  job_id INTEGER REFERENCES jobs(id) ON DELETE SET NULL,
  last_message_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_conv_pair ON conversations(user_a, user_b, COALESCE(job_id, 0));
CREATE TABLE IF NOT EXISTS messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_id INTEGER NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  sender_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body TEXT NOT NULL,
  read INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, created_at);
CREATE TABLE IF NOT EXISTS reviews (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  job_id INTEGER NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
  reviewer_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  target_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  rating INTEGER NOT NULL CHECK(rating BETWEEN 1 AND 5),
  comment TEXT DEFAULT '',
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_reviews_target ON reviews(target_id);
CREATE TABLE IF NOT EXISTS saved_jobs (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  job_id INTEGER NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
  saved_at INTEGER NOT NULL,
  PRIMARY KEY(user_id, job_id)
);
CREATE TABLE IF NOT EXISTS notifications (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT DEFAULT '',
  link_id INTEGER DEFAULT 0,
  read INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_notif_user ON notifications(user_id, read);
CREATE TABLE IF NOT EXISTS reports (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  reporter_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  target_kind TEXT NOT NULL,
  target_id INTEGER NOT NULL,
  reason TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS transactions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  application_id INTEGER NOT NULL REFERENCES applications(id) ON DELETE CASCADE,
  amount REAL NOT NULL,
  completed_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS meta (
  key TEXT PRIMARY KEY,
  value TEXT
);
)SQL";

// Split the schema blob on ';' at statement boundaries. The schema contains no
// semicolons inside string literals, so this is safe here.
QStringList splitStatements(const QString& blob)
{
    QStringList out;
    const QStringList parts = blob.split(QLatin1Char(';'), Qt::SkipEmptyParts);
    out.reserve(parts.size());
    for (const QString& p : parts) {
        const QString trimmed = p.trimmed();
        if (!trimmed.isEmpty()) {
            out.append(trimmed);
        }
    }
    return out;
}

} // namespace

bool Migrations::ensureMetaTable()
{
    QSqlQuery q = Database::exec(QStringLiteral(
        "CREATE TABLE IF NOT EXISTS meta ("
        " key TEXT PRIMARY KEY,"
        " value TEXT"
        ")"));
    if (q.lastError().isValid()) {
        qWarning() << "mw::Migrations: ensureMetaTable failed:"
                   << q.lastError().text();
        return false;
    }
    return true;
}

int Migrations::readSchemaVersion()
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT value FROM meta WHERE key = :k"));
    q.bindValue(QStringLiteral(":k"), QStringLiteral("schema_version"));
    if (!q.exec()) {
        qWarning() << "mw::Migrations: readSchemaVersion failed:"
                   << q.lastError().text();
        return 0;
    }
    if (!q.next()) {
        return 0;
    }
    bool ok = false;
    const int v = q.value(0).toString().toInt(&ok);
    return ok ? v : 0;
}

bool Migrations::writeSchemaVersion(int version)
{
    QSqlQuery q = Database::prepared(QStringLiteral(
        "INSERT INTO meta(key, value) VALUES(:k, :v) "
        "ON CONFLICT(key) DO UPDATE SET value = excluded.value"));
    q.bindValue(QStringLiteral(":k"), QStringLiteral("schema_version"));
    q.bindValue(QStringLiteral(":v"), QString::number(version));
    if (!q.exec()) {
        qWarning() << "mw::Migrations: writeSchemaVersion failed:"
                   << q.lastError().text();
        return false;
    }
    return true;
}

// v2: canonical category names (UI filters match on these), job age limits,
// private profiles and user blocking.
constexpr const char* kSchemaV2 = R"SQL(
UPDATE jobs SET category = CASE category
    WHEN 'Pet care'           THEN 'Pet sitting'
    WHEN 'Tech / Web'         THEN 'Programming'
    WHEN 'Events'             THEN 'Event assistance'
    WHEN 'Design'             THEN 'Graphic design'
    WHEN 'Marketing / Social' THEN 'Social media'
    WHEN 'Hospitality'        THEN 'Retail assistance'
    WHEN 'Cleaning'           THEN 'Household assistance'
    WHEN 'Delivery / Errands' THEN 'Freelancing'
    ELSE category END;
CREATE TABLE IF NOT EXISTS blocked_users (
    blocker_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    blocked_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    PRIMARY KEY(blocker_id, blocked_id)
);
CREATE INDEX IF NOT EXISTS idx_blocked_blocked ON blocked_users(blocked_id);
CREATE INDEX IF NOT EXISTS idx_reports_target ON reports(target_kind, target_id);
ALTER TABLE jobs ADD COLUMN min_age INTEGER NOT NULL DEFAULT 15;
ALTER TABLE profiles ADD COLUMN private_profile INTEGER NOT NULL DEFAULT 0
)SQL";

// v3: community feed (posts, likes, comments).
constexpr const char* kSchemaV3 = R"SQL(
CREATE TABLE IF NOT EXISTS posts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    author_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    body TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_posts_created ON posts(created_at);
CREATE INDEX IF NOT EXISTS idx_posts_author ON posts(author_id);
CREATE TABLE IF NOT EXISTS post_likes (
    post_id INTEGER NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    PRIMARY KEY(post_id, user_id)
);
CREATE TABLE IF NOT EXISTS post_comments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    post_id INTEGER NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
    author_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    body TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_comments_post ON post_comments(post_id, created_at)
)SQL";

// v5: server moderation flag for community posts and comments (3+ distinct
// reporters hide them on the server; the sync engine pulls the flag).
constexpr const char* kSchemaV5 = R"SQL(
ALTER TABLE posts ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0;
ALTER TABLE post_comments ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0
)SQL";

// v6: spec fields (duration kind, experience level, worker experience), one
// review per reviewer/target/job, the spec's category name, and "(Demo) "
// labels on the seeded reviews. Changes to existing rows run with the sync
// guard on: the server migration makes the same changes, so they must not be
// pushed back as local edits.
QStringList Migrations::schemaV6()
{
    // A quoted SQLite string literal (the demo titles are our own constants).
    const auto lit = [](QString v) { return QLatin1Char('\'') + v.replace(QLatin1Char('\''), QLatin1String("''"))
                                            + QLatin1Char('\''); };

    QStringList s = {
        QStringLiteral("ALTER TABLE jobs ADD COLUMN duration_kind TEXT NOT NULL DEFAULT 'hours'"),
        QStringLiteral("ALTER TABLE jobs ADD COLUMN experience_level TEXT NOT NULL DEFAULT 'none'"),
        QStringLiteral("ALTER TABLE profiles ADD COLUMN experience TEXT DEFAULT ''"),
        QStringLiteral("UPDATE sync_guard SET active = 1"),
        QStringLiteral("UPDATE jobs SET category = 'Social media management' WHERE category = 'Social media'"),
        // A best guess for existing local jobs from their free-text duration
        // ("weekend" before "week", which would otherwise swallow it).
        QStringLiteral("UPDATE jobs SET duration_kind = CASE "
                       " WHEN lower(duration) LIKE '%weekend%' OR lower(duration) LIKE '%days%' THEN 'days' "
                       " WHEN lower(duration) LIKE '%week%' OR lower(duration) LIKE '%month%' "
                       "   OR lower(duration) LIKE '%retainer%' OR lower(duration) LIKE '%ongoing%' THEN 'ongoing' "
                       " WHEN lower(duration) LIKE '%day%' THEN 'day' "
                       " ELSE 'hours' END WHERE remote_id IS NULL"),
    };
    // The seeded demo jobs get exactly the values a fresh install seeds.
    for (const SeedData::DemoJobFields& j : SeedData::demoJobFields()) {
        s << QStringLiteral("UPDATE jobs SET duration_kind = %1, experience_level = %2 "
                            "WHERE remote_id IS NULL AND title = %3 "
                            "  AND employer_id IN (SELECT id FROM users WHERE email LIKE '%@demo.cz')")
                 .arg(lit(j.durationKind), lit(j.experienceLevel), lit(j.title));
    }
    s << QStringLiteral(
        // Seeded reviews predate the demo accounts (they are back-dated).
        "UPDATE reviews SET comment = '(Demo) ' || comment "
        "WHERE remote_id IS NULL AND comment NOT LIKE '(Demo)%' "
        "  AND reviewer_id IN (SELECT id FROM users WHERE email LIKE '%@demo.cz') "
        "  AND target_id IN (SELECT id FROM users WHERE email LIKE '%@demo.cz') "
        "  AND created_at < (SELECT MIN(created_at) FROM users WHERE email LIKE '%@demo.cz')")
      // Keep the oldest of any duplicate reviews before adding the unique key.
      << QStringLiteral("DELETE FROM reviews WHERE id NOT IN "
                        "(SELECT MIN(id) FROM reviews GROUP BY reviewer_id, target_id, job_id)")
      // Rows pulled from the server by the previous version lost the new
      // columns (it didn't map them), and the pull is incremental: start the
      // jobs and profiles pulls over so they are filled in, and have the next
      // sync fetch them for rows with unsent edits before pushing those edits
      // (see SyncEngine::backfillV6), so the defaults set here never
      // overwrite the server's values.
      << QStringLiteral("DELETE FROM sync_state WHERE table_name IN ('jobs', 'profiles')")
      << QStringLiteral("INSERT OR REPLACE INTO meta(key, value) VALUES('sync_backfill_v6', '1')")
      << QStringLiteral("UPDATE sync_guard SET active = 0")
      << QStringLiteral("CREATE UNIQUE INDEX IF NOT EXISTS idx_reviews_once "
                        "ON reviews(reviewer_id, target_id, job_id)");
    return s;
}

// v7: hours worked on an hourly job, entered by the employer when confirming
// completion; the payment recorded is the rate times these hours (NULL for
// fixed-price jobs and work completed before v7).
static const char* kSchemaV7 = R"SQL(
ALTER TABLE applications ADD COLUMN hours REAL
)SQL";

// v8: a job's conversations go with the job, as on the server
// (conversations.job_id ON DELETE CASCADE there). Here job_id was ON DELETE
// SET NULL, which turned the job's conversation into a second general one
// between the same two people: the unique pair index refused it, and the job
// couldn't be deleted. A trigger, since SQLite can't change a foreign key in
// place; it runs before the cascade, for every way a job is deleted.
static const char* kSchemaV8 = R"SQL(
CREATE TRIGGER IF NOT EXISTS jobs_delete_conversations BEFORE DELETE ON jobs BEGIN
  DELETE FROM conversations WHERE job_id = OLD.id;
END
)SQL";

// v9: sync between one account's devices. sync_base keeps, per synced row,
// the server's values the copy last saw, so a push sends only the fields
// changed here and a pull fills in the fields changed elsewhere (see
// SyncEngine). Rows synced before v9 get theirs on the next sync
// (sync_seed_base). profiles.hidden_categories mirrors the worker's hidden
// categories for an online account (a JSON array; NULL = never chosen).
static const char* kSchemaV9 = R"SQL(
CREATE TABLE IF NOT EXISTS sync_base (
    table_name TEXT NOT NULL,
    remote_id TEXT NOT NULL,
    data TEXT NOT NULL,
    PRIMARY KEY (table_name, remote_id)
);
ALTER TABLE profiles ADD COLUMN hidden_categories TEXT;
INSERT OR REPLACE INTO meta(key, value) VALUES('sync_seed_base', '1')
)SQL";

// v10: a deleted job's conversations do what the server does with them
// (private.jobs_before_delete): one about the job between two people who
// have no general conversation becomes their general one, messages and all;
// the rest go with the job. v8 deleted them all, so an online copy lost chat
// history the server still had.
static const char* kSchemaV10 = R"SQL(
DROP TRIGGER IF EXISTS jobs_delete_conversations;
CREATE TRIGGER IF NOT EXISTS jobs_delete_conversations BEFORE DELETE ON jobs BEGIN
  DELETE FROM conversations
   WHERE job_id = OLD.id
     AND EXISTS (SELECT 1 FROM conversations g
                  WHERE g.job_id IS NULL
                    AND ((g.user_a = conversations.user_a AND g.user_b = conversations.user_b)
                      OR (g.user_a = conversations.user_b AND g.user_b = conversations.user_a)));
  UPDATE conversations SET job_id = NULL WHERE job_id = OLD.id;
END
)SQL";

// v11: sync_state.settled, how far back the server's rows are known to be
// complete, so a pull no longer re-reads (and re-downloads) the last
// seconds before its cursor once a later sync has seen them
// (SyncEngine::pullTable).
static const char* kSchemaV11 = R"SQL(
ALTER TABLE sync_state ADD COLUMN settled TEXT
)SQL";

// v12: insert_id, the server id a new row is sent with, chosen here before
// it is first sent. Sending it again (after a timeout, a crash, or from a
// second window on the same copy) finds the row the server already has
// instead of storing it twice (SyncEngine::pushRows).
static QStringList schemaV12()
{
    QStringList s;
    for (const char* t : { "jobs", "applications", "conversations", "messages", "reviews", "reports",
                           "posts", "post_comments" }) {
        s << QStringLiteral("ALTER TABLE %1 ADD COLUMN insert_id TEXT").arg(QLatin1String(t))
          << QStringLiteral("CREATE UNIQUE INDEX IF NOT EXISTS idx_%1_insert ON %1(insert_id) "
                            "WHERE insert_id IS NOT NULL").arg(QLatin1String(t));
    }
    return s;
}

// v13: notifications.actor_id, the person an "applied", "withdrew" or
// "rated you" notification is from, so blocking them hides it (and only it).
// It was guessed from the application or review nearest in time, which
// applying again after a withdrawal throws off. Older rows keep the guess
// (NotificationsService::visibleSql). A user id; it only ever matches the
// people in blocked_users, so it needs no foreign key.
static const char* kSchemaV13 = R"SQL(
ALTER TABLE notifications ADD COLUMN actor_id INTEGER
)SQL";

// v14: conversations.minor_adult, the server's flag for a conversation
// between someone under 18 and an adult (20261211000000_youth_safety.sql):
// the thread shows a safety note and warns about contact details. Pulled
// only. Conversations pulled before v14 are pulled again to get it.
static const char* kSchemaV14 = R"SQL(
ALTER TABLE conversations ADD COLUMN minor_adult INTEGER NOT NULL DEFAULT 0;
DELETE FROM sync_state WHERE table_name = 'conversations'
)SQL";

// v15: employer verification (server: 20261214000100_verification.sql).
// users.verification is the server's profiles.verification: NULL while not
// known (an older server, demo data: no badge), '' when the server says not
// verified, else 'company' or 'person'; verified_company_name goes with a
// company's badge. Every job, card and profile reads them through its
// employer's row. own_verification is the account's own request
// (employer_verifications), one row once the server has answered (state
// 'unverified' when it holds none). All pulled only, never sent. Profiles
// pulled before v15 are pulled again to get the badge.
static const char* kSchemaV15 = R"SQL(
ALTER TABLE users ADD COLUMN verification TEXT;
ALTER TABLE users ADD COLUMN verified_company_name TEXT;
CREATE TABLE IF NOT EXISTS own_verification (
    user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    kind TEXT,
    state TEXT NOT NULL,
    company_name TEXT,
    reject_reason TEXT,
    rejected_by TEXT,
    name_changed_from TEXT,
    updated_at INTEGER
);
DELETE FROM sync_state WHERE table_name = 'profiles'
)SQL";

// v16: when the work is, shortlists and confirmed reviews (server:
// 20261217000000_job_schedules.sql, 20261217000200_shortlist_and_confirm.sql).
// jobs gets the six schedule columns as the server sends them: schedule_kind
// ('once', 'dates', 'weekly', 'flexible'), start_date and end_date
// ('YYYY-MM-DD'), weekdays ('1,3,5', ISO: 1 = Monday), start_time and
// end_time ('HH:MM:SS'), all NULL when not set (an older job has none).
// applications.shortlisted_at is when the employer shortlisted it (NULL when
// not); reviews.confirmed_job says the worker confirmed the job happened.
// Those two are pulled only. Rows pulled by the previous version lack them
// and the pulls are incremental: the jobs, applications and reviews pulls
// start over, and the next sync first fetches the schedules of jobs with
// unsent edits (SyncEngine::backfillV16), so those edits never send an empty
// schedule over the one the server has.
static const char* kSchemaV16 = R"SQL(
ALTER TABLE jobs ADD COLUMN schedule_kind TEXT;
ALTER TABLE jobs ADD COLUMN start_date TEXT;
ALTER TABLE jobs ADD COLUMN end_date TEXT;
ALTER TABLE jobs ADD COLUMN weekdays TEXT;
ALTER TABLE jobs ADD COLUMN start_time TEXT;
ALTER TABLE jobs ADD COLUMN end_time TEXT;
ALTER TABLE applications ADD COLUMN shortlisted_at INTEGER;
ALTER TABLE reviews ADD COLUMN confirmed_job INTEGER NOT NULL DEFAULT 0;
DELETE FROM sync_state WHERE table_name IN ('jobs', 'applications', 'reviews');
INSERT OR REPLACE INTO meta(key, value) VALUES('sync_backfill_v16', '1')
)SQL";

// v17: cancelled work and moderated reviews (server:
// 20261224200000_review_safety.sql). applications.status takes 'cancelled'
// (work under way that either side cancelled), with cancel_reason and
// cancelled_by ('worker' or 'employer'); worker_confirmed_at is when the
// worker said the job happened (pulled, or set here offline), which an
// employer's review waits for. reviews.hidden (after reports) and
// reviews.deleted (by a moderator) keep a review out of every list, average
// and count. SQLite can't change a CHECK in place: applications is copied
// into a table with the wider check (same columns, rows, indexes and
// triggers; transactions keep pointing at it). The applications and reviews
// pulls start over so the new columns come in.
static const char* kSchemaV17 = R"SQL(
ALTER TABLE applications ADD COLUMN worker_confirmed_at INTEGER;
ALTER TABLE applications ADD COLUMN cancel_reason TEXT;
ALTER TABLE applications ADD COLUMN cancelled_by TEXT;
ALTER TABLE reviews ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0;
ALTER TABLE reviews ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0;
DELETE FROM sync_state WHERE table_name IN ('applications', 'reviews')
)SQL";

// v18: a deleted job's chats are all kept (server:
// 20261227000000_safety_highs.sql). One between two people who already have
// a general chat stays as it is, without its job, and remembers it in
// former_job_id (the job's server id, or "local:<id>" for a job that never
// reached the server); one between two people with no general chat becomes
// their general chat, as since v10. So a pair has one general chat and one
// chat per job among the chats whose former_job_id is NULL. The
// conversations pull starts over so the server's former_job_id comes in.
QStringList Migrations::schemaV18()
{
    return {
        QStringLiteral("ALTER TABLE conversations ADD COLUMN former_job_id TEXT"),
        QStringLiteral("DROP INDEX IF EXISTS idx_conv_pair"),
        QStringLiteral("CREATE UNIQUE INDEX IF NOT EXISTS idx_conv_pair ON conversations(user_a, user_b, "
                       "COALESCE(job_id, 0)) WHERE former_job_id IS NULL"),
        QStringLiteral("DROP TRIGGER IF EXISTS jobs_delete_conversations"),
        QStringLiteral(
            "CREATE TRIGGER IF NOT EXISTS jobs_delete_conversations BEFORE DELETE ON jobs BEGIN "
            "  UPDATE conversations SET former_job_id = COALESCE(OLD.remote_id, 'local:' || OLD.id), job_id = NULL "
            "   WHERE job_id = OLD.id "
            "     AND EXISTS (SELECT 1 FROM conversations g "
            "                  WHERE g.job_id IS NULL AND g.former_job_id IS NULL "
            "                    AND ((g.user_a = conversations.user_a AND g.user_b = conversations.user_b) "
            "                      OR (g.user_a = conversations.user_b AND g.user_b = conversations.user_a))); "
            "  UPDATE conversations SET job_id = NULL WHERE job_id = OLD.id; "
            "END"),
        QStringLiteral("DELETE FROM sync_state WHERE table_name = 'conversations'"),
    };
}

// v19: a new employer's first listing waits for a moderator (server:
// 20261229000100_listing_review.sql). jobs.review_state is 'pending',
// 'approved' or 'declined' (NULL for a job not pulled since: read as
// approved), review_reason the moderator's reason for a decline. Both are
// pulled only, never sent. The jobs pull starts over so they come in.
static const char* kSchemaV19 = R"SQL(
ALTER TABLE jobs ADD COLUMN review_state TEXT;
ALTER TABLE jobs ADD COLUMN review_reason TEXT;
DELETE FROM sync_state WHERE table_name = 'jobs'
)SQL";

bool Migrations::applyV17()
{
    QSqlDatabase conn = Database::db();
    QStringList statements;
    {
        QSqlQuery def(conn);
        def.exec(QStringLiteral("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'applications'"));
        const QString old = def.next() ? def.value(0).toString() : QString();
        const QString narrow = QStringLiteral("'withdrawn')");
        // A table made before v17 has the old check; anything else is left as it is.
        if (old.contains(narrow) && !old.contains(QStringLiteral("'cancelled'"))) {
            QString wide = old;
            wide.replace(narrow, QStringLiteral("'withdrawn','cancelled')"));
            wide.replace(QRegularExpression(QStringLiteral("^CREATE TABLE\\s+(IF NOT EXISTS\\s+)?\"?applications\"?")),
                         QStringLiteral("CREATE TABLE applications_v17"));
            QSqlQuery extra(conn);
            extra.exec(QStringLiteral("SELECT sql FROM sqlite_master WHERE tbl_name = 'applications' "
                                      "AND type IN ('index', 'trigger') AND sql IS NOT NULL ORDER BY type, name"));
            QStringList again;
            while (extra.next()) again << extra.value(0).toString();
            // The id counter moves with the table, so an id used before
            // (also by a row since deleted) is never given out again.
            QSqlQuery seq(conn);
            seq.exec(QStringLiteral("SELECT seq FROM sqlite_sequence WHERE name = 'applications'"));
            const qlonglong lastId = seq.next() ? seq.value(0).toLongLong() : 0;
            statements << wide
                       << QStringLiteral("INSERT INTO applications_v17 SELECT * FROM applications")
                       << QStringLiteral("DROP TABLE applications")
                       << QStringLiteral("ALTER TABLE applications_v17 RENAME TO applications")
                       << again;
            if (lastId > 0) {
                statements << QStringLiteral("INSERT INTO sqlite_sequence(name, seq) SELECT 'applications', %1 "
                                             "WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'applications')")
                                  .arg(lastId)
                           << QStringLiteral("UPDATE sqlite_sequence SET seq = %1 WHERE name = 'applications' AND seq < %1")
                                  .arg(lastId);
            }
        }
    }
    statements << splitStatements(QString::fromUtf8(kSchemaV17));
    // Foreign keys off (outside the transaction, where the pragma works), so
    // dropping the old table doesn't take the transactions with it.
    QSqlQuery pragma(conn);
    pragma.exec(QStringLiteral("PRAGMA foreign_keys = OFF"));
    bool ok = applyStatements(17, statements);
    if (ok) {
        QSqlQuery check(conn);
        if (check.exec(QStringLiteral("PRAGMA foreign_key_check")) && check.next()) {
            qWarning() << "mw::Migrations: v17 left a broken foreign key in" << check.value(0).toString();
        }
    }
    pragma.exec(QStringLiteral("PRAGMA foreign_keys = ON"));
    return ok;
}

bool Migrations::applyStatements(int version, const char* sql)
{
    return applyStatements(version, splitStatements(QString::fromUtf8(sql)));
}

QStringList Migrations::schemaV4()
{
    // Tables with their own integer id that map 1:1 to a server row.
    const QStringList rowTables = { "users", "jobs", "applications", "conversations", "messages",
                                    "reviews", "reports", "notifications", "transactions",
                                    "posts", "post_comments" };
    // Join tables keyed by two ids (server rows use a `deleted` flag).
    const QList<QPair<QString, QPair<QString, QString>>> pairTables = {
        { "saved_jobs",    { "user_id",    "job_id" } },
        { "blocked_users", { "blocker_id", "blocked_id" } },
        { "post_likes",    { "post_id",    "user_id" } },
    };
    // Triggers only act in an online-account database and not while the sync
    // engine itself is applying server changes.
    const QString when = QStringLiteral(
        "(SELECT value FROM meta WHERE key='online') = '1' AND (SELECT active FROM sync_guard) = 0");

    QStringList s;
    s << "CREATE TABLE IF NOT EXISTS sync_state (table_name TEXT PRIMARY KEY, cursor TEXT NOT NULL)"
      << "CREATE TABLE IF NOT EXISTS sync_guard (active INTEGER NOT NULL)"
      << "INSERT INTO sync_guard(active) SELECT 0 WHERE NOT EXISTS (SELECT 1 FROM sync_guard)"
      << "CREATE TABLE IF NOT EXISTS sync_tombstones (id INTEGER PRIMARY KEY AUTOINCREMENT, "
         "table_name TEXT NOT NULL, remote_id TEXT, key_a INTEGER, key_b INTEGER)"
      << "ALTER TABLE jobs ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0"
      << "ALTER TABLE profiles ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0"
      << QStringLiteral("CREATE TRIGGER IF NOT EXISTS profiles_dirty_upd AFTER UPDATE ON profiles "
                        "WHEN %1 AND NEW.dirty = OLD.dirty BEGIN "
                        "UPDATE profiles SET dirty = 1 WHERE user_id = NEW.user_id; END").arg(when);

    for (const QString& t : rowTables) {
        s << QStringLiteral("ALTER TABLE %1 ADD COLUMN remote_id TEXT").arg(t)
          << QStringLiteral("ALTER TABLE %1 ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0").arg(t)
          << QStringLiteral("CREATE UNIQUE INDEX IF NOT EXISTS idx_%1_remote ON %1(remote_id) "
                            "WHERE remote_id IS NOT NULL").arg(t)
          << QStringLiteral("CREATE TRIGGER IF NOT EXISTS %1_dirty_ins AFTER INSERT ON %1 WHEN %2 BEGIN "
                            "UPDATE %1 SET dirty = 1 WHERE id = NEW.id; END").arg(t, when)
          << QStringLiteral("CREATE TRIGGER IF NOT EXISTS %1_dirty_upd AFTER UPDATE ON %1 "
                            "WHEN %2 AND NEW.dirty = OLD.dirty BEGIN "
                            "UPDATE %1 SET dirty = 1 WHERE id = NEW.id; END").arg(t, when)
          << QStringLiteral("CREATE TRIGGER IF NOT EXISTS %1_tombstone AFTER DELETE ON %1 "
                            "WHEN %2 AND OLD.remote_id IS NOT NULL BEGIN "
                            "INSERT INTO sync_tombstones(table_name, remote_id) VALUES('%1', OLD.remote_id); END")
                 .arg(t, when);
    }
    for (const auto& p : pairTables) {
        const QString& t = p.first;
        const QString& a = p.second.first;
        const QString& b = p.second.second;
        s << QStringLiteral("ALTER TABLE %1 ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0").arg(t)
          << QStringLiteral("CREATE TRIGGER IF NOT EXISTS %1_dirty_ins AFTER INSERT ON %1 WHEN %2 BEGIN "
                            "UPDATE %1 SET dirty = 1 WHERE %3 = NEW.%3 AND %4 = NEW.%4; END").arg(t, when, a, b)
          << QStringLiteral("CREATE TRIGGER IF NOT EXISTS %1_tombstone AFTER DELETE ON %1 WHEN %2 BEGIN "
                            "INSERT INTO sync_tombstones(table_name, key_a, key_b) VALUES('%1', OLD.%3, OLD.%4); END")
                 .arg(t, when, a, b);
    }
    return s;
}

bool Migrations::applyStatements(int version, const QStringList& statements)
{
    QSqlDatabase conn = Database::db();
    if (!conn.isOpen() || !conn.transaction()) {
        qWarning() << "mw::Migrations: cannot start v" << version << "transaction";
        return false;
    }
    for (const QString& stmt : statements) {
        QSqlQuery q(conn);
        if (!q.exec(stmt)) {
            qWarning() << "mw::Migrations: v" << version << "statement failed:"
                       << q.lastError().text() << "sql:" << stmt;
            conn.rollback();
            return false;
        }
    }
    if (!writeSchemaVersion(version) || !conn.commit()) {
        qWarning() << "mw::Migrations: v" << version << "commit failed:" << conn.lastError().text();
        conn.rollback();
        return false;
    }
    return true;
}

bool Migrations::applyV1()
{
    QSqlDatabase conn = Database::db();
    if (!conn.isValid() || !conn.isOpen()) {
        qWarning() << "mw::Migrations: applyV1 called with no open connection";
        return false;
    }

    if (!conn.transaction()) {
        qWarning() << "mw::Migrations: applyV1 could not start transaction:"
                   << conn.lastError().text();
        return false;
    }

    const QStringList statements =
        splitStatements(QString::fromUtf8(kSchemaV1));

    for (const QString& stmt : statements) {
        QSqlQuery q(conn);
        if (!q.exec(stmt)) {
            qWarning() << "mw::Migrations: applyV1 statement failed:"
                       << q.lastError().text()
                       << "sql:" << stmt;
            conn.rollback();
            return false;
        }
    }

    {
        QSqlQuery q(conn);
        q.prepare(QStringLiteral(
            "INSERT INTO meta(key, value) VALUES(:k, :v) "
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value"));
        q.bindValue(QStringLiteral(":k"), QStringLiteral("schema_version"));
        q.bindValue(QStringLiteral(":v"), QStringLiteral("1"));
        if (!q.exec()) {
            qWarning() << "mw::Migrations: applyV1 version bump failed:"
                       << q.lastError().text();
            conn.rollback();
            return false;
        }
    }

    if (!conn.commit()) {
        qWarning() << "mw::Migrations: applyV1 commit failed:"
                   << conn.lastError().text();
        conn.rollback();
        return false;
    }
    return true;
}

bool Migrations::migrate()
{
    if (!ensureMetaTable()) {
        return false;
    }

    int current = readSchemaVersion();

    if (current < 1) {
        if (!applyV1()) {
            return false;
        }
        current = 1;
    }

    if (current < 2) {
        if (!applyStatements(2, kSchemaV2)) {
            return false;
        }
        current = 2;
    }
    if (current < 3) {
        if (!applyStatements(3, kSchemaV3)) {
            return false;
        }
        current = 3;
    }
    if (current < 4) {
        if (!applyStatements(4, schemaV4())) {
            return false;
        }
        current = 4;
    }
    if (current < 5) {
        if (!applyStatements(5, kSchemaV5)) {
            return false;
        }
        current = 5;
    }
    if (current < 6) {
        if (!applyStatements(6, schemaV6())) {
            return false;
        }
        current = 6;
    }

    if (current < 7) {
        if (!applyStatements(7, kSchemaV7)) {
            return false;
        }
        current = 7;
    }

    if (current < 8) {
        // One statement with a semicolon inside: not for splitStatements().
        if (!applyStatements(8, QStringList{ QString::fromUtf8(kSchemaV8).trimmed() })) {
            return false;
        }
        current = 8;
    }

    if (current < 9) {
        if (!applyStatements(9, kSchemaV9)) {
            return false;
        }
        current = 9;
    }

    if (current < 10) {
        // The trigger has semicolons inside: not for splitStatements().
        const QString sql = QString::fromUtf8(kSchemaV10).trimmed();
        const int split = sql.indexOf(QLatin1Char(';'));
        if (!applyStatements(10, QStringList{ sql.left(split), sql.mid(split + 1).trimmed() })) {
            return false;
        }
        current = 10;
    }

    if (current < 11) {
        if (!applyStatements(11, kSchemaV11)) {
            return false;
        }
        current = 11;
    }

    if (current < 12) {
        if (!applyStatements(12, schemaV12())) {
            return false;
        }
        current = 12;
    }

    if (current < 13) {
        if (!applyStatements(13, kSchemaV13)) {
            return false;
        }
        current = 13;
    }

    if (current < 14) {
        if (!applyStatements(14, kSchemaV14)) {
            return false;
        }
        current = 14;
    }

    if (current < 15) {
        if (!applyStatements(15, kSchemaV15)) {
            return false;
        }
        current = 15;
    }

    if (current < 16) {
        if (!applyStatements(16, kSchemaV16)) {
            return false;
        }
        current = 16;
    }

    if (current < 17) {
        if (!applyV17()) {
            return false;
        }
        current = 17;
    }

    if (current < 18) {
        if (!applyStatements(18, schemaV18())) {
            return false;
        }
        current = 18;
    }

    if (current < 19) {
        if (!applyStatements(19, kSchemaV19)) {
            return false;
        }
        current = 19;
    }

    if (current != kCurrentVersion) {
        qWarning() << "mw::Migrations: unexpected schema_version after migrate:"
                   << current;
        return false;
    }
    return true;
}

} // namespace mw
