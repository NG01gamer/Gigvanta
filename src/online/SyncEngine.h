#pragma once

#include <QDateTime>
#include <QHash>
#include <QJsonObject>
#include <QVariantMap>
#include <QList>
#include <QObject>
#include <QSet>
#include <QString>
#include <functional>
#include <memory>

class QSqlQuery;

namespace mw {

class SupabaseClient;

// Two-way sync between an online account's local SQLite copy and Supabase.
//
// Push: rows the app changed locally (marked dirty by SQLite triggers, see
// Migrations::schemaV4) are sent in dependency order, translating local
// integer foreign keys to server uuids. Rows the server refuses are rolled
// back locally and reported through rejected().
// Pull: per table, rows with updated_at after the stored cursor are upserted
// by remote_id; non-dirty local rows always take the server's version.
// Reconcile: jobs and posts that row-level security no longer shows (hidden
// after reports, blocked, closed) are dropped from the local copy.
class SyncEngine : public QObject
{
    Q_OBJECT
public:
    explicit SyncEngine(SupabaseClient* client, QObject* parent = nullptr);

    // Local users.id of the signed-in account, once its copy is open. A copy
    // upgraded to keep the server's values (sync_base) gets them now, from
    // what it last synced, before anything can be changed in it.
    // Another account (or none) abandons a run still on its way: it never
    // goes on, and never reports synced() or failed().
    void setLocalUserId(int id);
    // Whether this run of the app has read the account's private details
    // from the server, so the local copy of them is the server's (not just
    // what this computer had when it last synced).
    bool heardDetails() const { return m_heardDetails; }

    // Push, then pull. Calls made while a sync runs are coalesced into one
    // more run afterwards.
    void sync();
    bool busy() const { return m_busy; }
    QDateTime lastSynced() const { return m_lastSynced; }

    // Server → local helpers, public for tests.
    static qint64 parseTime(const QString& iso);

    // A reconcile of `table`: reads every id of it the server returns for
    // this account, then reconcileLocal(). done(false) when a read failed.
    // Public for tests.
    void reconcile(const QString& table, std::function<void(bool ok)> done);

    // The local half of a reconcile: drops rows of `local` the server no
    // longer returns (not in serverIds), keeping what this account owns or
    // still references, and hides someone else's job kept that way.
    // Returns whether anything changed. Public for tests.
    // For "profiles": someone else's profile the server no longer returns
    // goes back to the placeholder (the row stays, others refer to it).
    bool reconcileLocal(const QString& local, const QSet<QString>& serverIds);
    // The remote ids shown here as the placeholder whose profile the server
    // returns (in serverIds), to fetch. Public for tests.
    QStringList placeholdersShown(const QSet<QString>& serverIds) const;

    // Local changes that a sync would send: new rows, edits, deletions and
    // profile changes of the signed-in account (its local users.id is set).
    int pendingChanges() const;

signals:
    void busyChanged();
    void synced();                 // a full run finished
    void failed(QString reason);   // the run stopped early (offline, signed out)
    void rejected(QString reason); // the server refused a local change; it was undone
    // A sent message the server refused (e.g. the other person blocked you),
    // with its text, which would otherwise be lost with the undone row.
    void messageRefused(int conversationId, QString body);
    void changed();                // local data changed because of a pull

public:
    // OptText: text that may be absent (JSON null <-> SQL NULL; an empty
    // value here is sent as null, never ""). OptTime: a time that may be
    // absent (JSON null <-> NULL, never read as "now"). IntList: a list of
    // numbers kept here as text ("1,3,5" <-> [1,3,5], NULL <-> null).
    enum class Type { Text, Int, Real, Bool, Time, Ref, OptText, OptTime, IntList };
    struct Col {
        QString local, remote;
        Type type = Type::Text;
        QString ref;          // local table a Ref points to
        bool insert = true;   // sent when creating the row on the server
        bool update = false;  // sent when pushing a local edit
        // created_at of something written here (a message, post, comment):
        // sent as how long ago it was written, by this computer's clock, so
        // the server dates it by its own clock (see SyncEngine.cpp, writtenAt()).
        bool written = false;
    };
    struct RowSpec {
        QString local, remote;
        QString ownerSql;     // SQL condition (with :me) for rows this account may create; empty = never create
        QList<Col> cols;
    };
    struct PairSpec {
        QString local, remote;
        Col a, b;             // the two key columns (both Ref)
        QString localTime;    // local timestamp column (saved_at / created_at)
        QString owner;        // which key column holds the owner (local name)
    };

private:
    using Next = std::function<void(bool ok)>;
    using Step = std::function<void(Next)>;

    void run(QList<Step> steps, int index);
    void finish(bool ok, const QString& error);

    // Push
    void backfillV6(Next next);
    void backfillV16(Next next);
    void pushProfile(Next next);
    void pushRows(const RowSpec& spec, Next next);
    void pushNotificationReads(const RowSpec& spec, Next next);
    void pushPairs(const PairSpec& spec, Next next);
    void pushTombstones(Next next);
    QString insertIdFor(const RowSpec& spec, int localId);
    void adoptExisting(const RowSpec& spec, int localId, const QJsonObject& body, std::function<void()> then);
    bool buildBody(const RowSpec& spec, const QMap<QString, QVariant>& row, bool forInsert, QJsonObject* body);
    QString updateRefusalMessage(const RowSpec& spec, const QMap<QString, QVariant>& row,
                                 const QJsonObject& current, const QString& serverError) const;
    void fetchAgeClosures(int jobId, const QString& jobRemoteId, int refusedAge,
                          std::function<void(const QHash<int, QJsonObject>&)> then, Next next);
    const RowSpec* rowSpec(const QString& local) const;
    QString goneMessage(const RowSpec& spec, const QMap<QString, QVariant>& row) const;
    QString userName(int localId) const;

    // The server's values this copy last saw (see SyncEngine.cpp, base()).
    QVariantMap base(const QString& table, const QString& remoteId) const;
    void setBase(const QString& table, const QString& remoteId, const QVariantMap& values);
    void dropBase(const QString& table, const QString& remoteId);
    void rememberServer(const RowSpec& spec, const QJsonObject& row);
    void seedBases();
    // The server fields to take into a local row: all of them without
    // unsent edits, otherwise those not changed here since `base`.
    QVariantMap takeFromServer(const QString& table, const QString& remoteId, bool dirty,
                               const QVariantMap& local, const QVariantMap& server) const;
    static QVariant fromJson(const Col& c, const QJsonValue& v);

    // The signed-in person's profile by server field name; *dirty when it
    // has unsent edits.
    QVariantMap myProfile(bool* dirty) const;
    static QVariantMap profilePart(const QVariantMap& all, bool details);
    void writeMyProfile(const QVariantMap& fields);

    // Pull
    // Pages through `remote` by (updated_at, keys) from the stored cursor.
    void pullTable(const QString& remote, const QStringList& keys,
                   std::function<bool(const QJsonObject&)> apply, Next next);
    bool applyProfile(const QJsonObject& r);
    bool reconcileProfiles(const QSet<QString>& serverIds);
    void fetchProfiles(QStringList ids, Next next);
    bool applyRow(const RowSpec& spec, const QJsonObject& r);
    bool applyPair(const PairSpec& spec, const QJsonObject& r);
    void pullMyDetails(Next next);
    // The account's own verification request (see SyncEngine.cpp).
    void pullOwnVerification(Next next);
    // This server has verification: the first time, have the next sync pull
    // every profile again, unless this run already pulled them all.
    void noteServerHasVerification();
    bool serverHasVerification() const;   // meta.verification_seen
    static QString keepSqlFor(const QString& local);

    // The statement for `sql`. While a pull applies a page (pullTable), one
    // statement per text serves all the page's rows; otherwise a new one.
    // Asking for the same text again resets it, so a caller is done with it
    // before it (or what it calls) asks again.
    std::shared_ptr<QSqlQuery> statement(const QString& sql) const;

    // Mapping
    QString remoteIdOf(const QString& table, int localId) const;
    int localIdOf(const QString& table, const QString& remoteId) const;
    int ensureUser(const QString& remoteId);
    QString cursor(const QString& table) const;
    void setCursor(const QString& table, const QString& value);
    QString settled(const QString& table) const;
    void setSettled(const QString& table, const QString& value);
    void setGuard(bool on);
    bool isNetworkError(int status) const { return status == 0 || status >= 500; }

    SupabaseClient* m_client = nullptr;
    QList<RowSpec> m_rows;
    QList<PairSpec> m_pairs;
    int m_me = 0;
    bool m_busy = false;
    bool m_again = false;
    bool m_pulledSomething = false;
    bool m_heardDetails = false;
    // This run's profiles pull started from the beginning (every profile).
    bool m_profilesFullPull = false;
    // This run found verification on a server not yet known to have it
    // (noted, with a full profiles pull, when the run ends).
    bool m_foundVerification = false;
    // Per table, the rows the last complete pull read (key -> updated_at):
    // read again unchanged, they are no change.
    QHash<QString, QHash<QString, QString>> m_seen;
    // Jobs too long for the server whose owner has been told so (local ids).
    QSet<int> m_toldTooLong;
    // The server's per-account rate limit (HTTP 429) stopped a push this run;
    // the person has been told, once until a run gets everything through.
    bool m_rateLimitedThisRun = false;
    bool m_toldRateLimit = false;
    bool m_toldMinorChat = false;   // the same, for the daily limit on chats between young people
    quint64 m_run = 0;   // bumped to abandon the run under way (setLocalUserId)
    // The statements of the page being applied (statement()); null between pages.
    QHash<QString, std::shared_ptr<QSqlQuery>>* m_pageStatements = nullptr;
    QDateTime m_lastSynced;
    QString m_lastError;
};

} // namespace mw
