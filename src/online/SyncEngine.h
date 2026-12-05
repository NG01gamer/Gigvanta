#pragma once

#include <QDateTime>
#include <QJsonObject>
#include <QList>
#include <QObject>
#include <QSet>
#include <QString>
#include <functional>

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

    // Local users.id of the signed-in account.
    void setLocalUserId(int id) { m_me = id; }

    // Push, then pull. Calls made while a sync runs are coalesced into one
    // more run afterwards.
    void sync();
    bool busy() const { return m_busy; }
    QDateTime lastSynced() const { return m_lastSynced; }

    // Server → local helpers, public for tests.
    static qint64 parseTime(const QString& iso);

    // The local half of a reconcile: drops rows of `local` the server no
    // longer returns (not in serverIds), keeping what this account owns or
    // still references, and hides someone else's job kept that way.
    // Returns whether anything changed. Public for tests.
    bool reconcileLocal(const QString& local, const QSet<QString>& serverIds);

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
    enum class Type { Text, Int, Real, Bool, Time, Ref };
    struct Col {
        QString local, remote;
        Type type = Type::Text;
        QString ref;          // local table a Ref points to
        bool insert = true;   // sent when creating the row on the server
        bool update = false;  // sent when pushing a local edit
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
    void pushProfile(Next next);
    void pushRows(const RowSpec& spec, Next next);
    void pushPairs(const PairSpec& spec, Next next);
    void pushTombstones(Next next);
    void adoptExisting(const RowSpec& spec, int localId, const QJsonObject& body, std::function<void()> then);
    bool buildBody(const RowSpec& spec, const QMap<QString, QVariant>& row, bool forInsert, QJsonObject* body);

    // Pull
    void pullTable(const QString& remote, std::function<bool(const QJsonObject&)> apply, Next next);
    bool applyProfile(const QJsonObject& r);
    bool applyRow(const RowSpec& spec, const QJsonObject& r);
    bool applyPair(const PairSpec& spec, const QJsonObject& r);
    void pullMyDetails(Next next);
    void reconcile(const QString& table, Next next);
    static QString keepSqlFor(const QString& local);

    // Mapping
    QString remoteIdOf(const QString& table, int localId) const;
    int localIdOf(const QString& table, const QString& remoteId) const;
    int ensureUser(const QString& remoteId);
    QString cursor(const QString& table) const;
    void setCursor(const QString& table, const QString& value);
    void setGuard(bool on);
    bool isNetworkError(int status) const { return status == 0 || status >= 500; }

    SupabaseClient* m_client = nullptr;
    QList<RowSpec> m_rows;
    QList<PairSpec> m_pairs;
    int m_me = 0;
    bool m_busy = false;
    bool m_again = false;
    bool m_pulledSomething = false;
    QDateTime m_lastSynced;
    QString m_lastError;
};

} // namespace mw
