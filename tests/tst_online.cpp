// Online accounts end to end, against a running Supabase stack:
//   supabase/dev/stack.sh up && eval "$(supabase/dev/stack.sh env)"
//   MW_SUPABASE_URL=$SUPABASE_URL MW_SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY ./tst_online
// Two accounts take turns on this "device", each with its own local copy,
// exactly as two people on two computers would. Skipped without a server.

#include <QDate>
#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QProcess>
#include <QScopeGuard>
#include <QSettings>
#include <QSignalSpy>
#include <QSqlError>
#include <QSqlQuery>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QThread>
#include <QUrlQuery>
#include <QUuid>
#include <QtTest>

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <thread>

#include "core/AppContext.h"
#include "core/Settings.h"
#include "models/ReviewsListModel.h"
#include "database/Database.h"
#include "database/Migrations.h"
#include "online/OnlineService.h"
#include "online/SupabaseClient.h"
#include "services/SafetyService.h"
#include "utils/Schedule.h"

using namespace mw;

namespace {

// Qt Test stops a test function that runs longer than 5 minutes, but Qt 6.4
// (Ubuntu 24.04's, as on CI) counts them from the start of the whole run:
// its watchdog can miss a test function ending and the next one starting,
// so this suite was stopped 5 minutes in, whichever test was running. With
// many accounts' first sign-ins on a server that holds a lot, the suite
// takes longer than that. Each test function here gets its own 5 minutes
// instead (FunctionTimeLimit below), and Qt's limit only ends a run that
// went on for a day, unless QTEST_FUNCTION_TIMEOUT says otherwise.
[[maybe_unused]] const bool kWholeRunLimit = [] {
    if (!qEnvironmentVariableIsSet("QTEST_FUNCTION_TIMEOUT")) qputenv("QTEST_FUNCTION_TIMEOUT", "86400000");
    return true;
}();

// Ends the run when one test function takes longer than `limit`: start()
// as it begins, stop() as it ends. Both change the deadline under the lock
// the watching thread waits with, so it never misses one.
class FunctionTimeLimit
{
public:
    explicit FunctionTimeLimit(std::chrono::seconds limit) : m_limit(limit), m_thread([this] { watch(); }) {}
    ~FunctionTimeLimit()
    {
        {
            std::lock_guard lock(m_mutex);
            m_quit = true;
        }
        m_changed.notify_all();
        m_thread.join();
    }
    void start() { set(std::chrono::steady_clock::now() + m_limit); }
    void stop() { set(std::nullopt); }

private:
    void set(std::optional<std::chrono::steady_clock::time_point> deadline)
    {
        {
            std::lock_guard lock(m_mutex);
            m_deadline = deadline;
            ++m_generation;
        }
        m_changed.notify_all();
    }
    void watch()
    {
        std::unique_lock lock(m_mutex);
        while (!m_quit) {
            const quint64 generation = m_generation;
            const auto changed = [&] { return m_quit || m_generation != generation; };
            if (!m_deadline) {
                m_changed.wait(lock, changed);
            } else if (!m_changed.wait_until(lock, *m_deadline, changed)) {
                qFatal("A test function ran longer than %lld s", static_cast<long long>(m_limit.count()));
            }
        }
    }

    const std::chrono::seconds m_limit;
    std::mutex m_mutex;
    std::condition_variable m_changed;
    std::optional<std::chrono::steady_clock::time_point> m_deadline;
    quint64 m_generation = 0;
    bool m_quit = false;
    std::thread m_thread;   // last: starts once the rest is set up
};

}   // namespace

// A TCP relay to the real server that can be switched off and on, to play a
// network that goes away and comes back. It can also fail the requests
// whose first line and headers contain all of `failMatching`: by dropping
// the connection (a network error) or answering 400 itself.
class Relay : public QTcpServer
{
public:
    // DropReply passes the request on but drops the connection once the
    // server has answered: the server has done it, the app never hears.
    // Status answers failStatus itself, as an older or newer server might.
    enum class Failure { DropConnection, BadRequest, DropReply, Status };
    QUrl target;
    QList<QTcpSocket*> sockets;
    QList<QByteArray> failMatching;
    Failure failure = Failure::DropConnection;
    int failStatus = 404;
    // The hint a Status answer carries, as a refusal from one of the
    // server's rules does (empty: none).
    QByteArray failHint;
    int failed = 0;
    // What the app sent, as it reached the relay (request lines, headers
    // and bodies).
    QList<QByteArray> sent;
    // Requests containing all of `delayMatching` reach the server only
    // after delayMs: a slow network.
    QList<QByteArray> delayMatching;
    int delayMs = 0;
    int delayed = 0;
    // Replies have each `first` replaced by its `second` (same length).
    QList<QPair<QByteArray, QByteArray>> rewriteReplies;
    void stop()
    {
        close();
        for (QTcpSocket* s : std::as_const(sockets)) s->abort();
        qDeleteAll(sockets);
        sockets.clear();
    }

private:
    // A reply arrives in reads of any size, so a text to rewrite can be
    // split between two of them (a page of 500 profiles takes many). The
    // end of a read that may be the start of one waits for the next read;
    // a whole reply never ends that way (its last byte isn't a '"').
    QByteArray rewritten(QTcpSocket* in, QByteArray data) const
    {
        data.prepend(in->property("heldBack").toByteArray());
        for (const auto& [from, to] : rewriteReplies) data.replace(from, to);
        qsizetype keep = 0;
        for (const auto& [from, to] : rewriteReplies)
            for (qsizetype k = std::min(from.size() - 1, data.size()); k > keep; --k)
                if (data.endsWith(from.left(k))) { keep = k; break; }
        in->setProperty("heldBack", data.right(keep));
        data.chop(keep);
        return data;
    }

protected:
    void incomingConnection(qintptr fd) override
    {
        auto* in = new QTcpSocket;
        auto* out = new QTcpSocket;
        in->setSocketDescriptor(fd);
        out->connectToHost(target.host(), target.port());
        sockets << in << out;
        connect(in, &QTcpSocket::readyRead, out, [this, in, out] {
            const QByteArray data = in->readAll();
            sent << data;
            bool slow = !delayMatching.isEmpty();
            for (const QByteArray& m : std::as_const(delayMatching)) slow = slow && data.contains(m);
            if (slow) {
                ++delayed;
                QTimer::singleShot(delayMs, out, [out, data] { out->write(data); });
                return;
            }
            bool fail = !failMatching.isEmpty();
            for (const QByteArray& m : std::as_const(failMatching)) fail = fail && data.contains(m);
            if (!fail) { out->write(data); return; }
            ++failed;
            if (failure == Failure::DropReply) {
                in->setProperty("dropReply", true);
                out->write(data);
                return;
            }
            // The app's side must not close with the server's (below) before
            // the answer is written: the app would see a connection closed
            // without a reply, send the request again, and could end with
            // no status at all.
            QObject::disconnect(out, nullptr, in, nullptr);
            out->abort();
            if (failure == Failure::DropConnection) { in->abort(); return; }
            if (failure == Failure::Status) {
                const QByteArray body = "{\"code\":\"" + QByteArray(failStatus == 403 ? "42501" : "PGRST")
                                        + "\",\"message\":\"failed by the test relay\""
                                        + (failHint.isEmpty() ? QByteArray() : ",\"hint\":\"" + failHint + "\"")
                                        + "}";
                in->write("HTTP/1.1 " + QByteArray::number(failStatus) + " Failed\r\nContent-Type: application/json\r\n"
                          "Content-Length: " + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
                in->disconnectFromHost();
                return;
            }
            in->write("HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: 39\r\n"
                      "Connection: close\r\n\r\n{\"message\":\"failed by the test relay\"}");
            in->disconnectFromHost();
        });
        connect(out, &QTcpSocket::readyRead, in, [this, in, out] {
            QByteArray data = out->readAll();
            if (in->property("dropReply").toBool()) { in->abort(); out->abort(); return; }
            in->write(rewritten(in, data));
        });
        connect(in, &QTcpSocket::disconnected, out, &QTcpSocket::disconnectFromHost);
        connect(out, &QTcpSocket::disconnected, in, &QTcpSocket::disconnectFromHost);
    }
};

// Plays Supabase Auth (and answers the rest of the API with nothing) for the
// bot-check tests: no real server, and no Cloudflare. `captcha` says when
// the sign-in calls are refused with GoTrue's captcha_failed: never, until
// one carries gotrue_meta_security.captcha_token == "tok", or always.
class FakeAuth : public QTcpServer
{
public:
    enum class Captcha { Never, UntilToken, Always };
    Captcha captcha = Captcha::Never;
    // GoTrue 2.164 (the local stack, checked with CAPTCHA=1) answers a call
    // with no token at all with a 500 "captcha verification process failed",
    // and only a token Cloudflare rejects with 400 captcha_failed.
    bool likeGoTrue = false;
    struct Request { QByteArray method; QString path; QJsonObject body; };
    QList<Request> requests;
    const QString userId = QStringLiteral("0b6f7a5e-8a3c-4d0e-9a51-3f2b6c1d9e70");
    QString email = QStringLiteral("bot.check@example.com");
    // A suspended account: a password sign-in gets GoTrue's 400 user_banned.
    bool banned = false;
    // Answers the rest of the API (by request path) when it has an answer;
    // otherwise there is nothing there.
    std::function<std::optional<QByteArray>(const QString& path)> rest;

    // The sign-in calls the bot check is about, as they reached the server.
    QList<Request> authCalls() const
    {
        QList<Request> out;
        for (const Request& r : requests)
            if (r.path.startsWith("/auth/v1/signup") || r.path.startsWith("/auth/v1/recover")
                || r.path.startsWith("/auth/v1/token?grant_type=password"))
                out << r;
        return out;
    }
    static QString tokenOf(const Request& r)
    {
        return r.body.value("gotrue_meta_security").toObject().value("captcha_token").toString();
    }

protected:
    void incomingConnection(qintptr fd) override
    {
        auto* socket = new QTcpSocket(this);
        socket->setSocketDescriptor(fd);
        connect(socket, &QTcpSocket::readyRead, this, [this, socket] {
            QByteArray data = socket->property("buffer").toByteArray() + socket->readAll();
            const qsizetype end = data.indexOf("\r\n\r\n");
            if (end < 0) { socket->setProperty("buffer", data); return; }
            const QByteArray head = data.left(end);
            qsizetype length = 0;
            for (const QByteArray& line : head.split('\n'))
                if (line.toLower().startsWith("content-length:")) length = line.mid(15).trimmed().toLongLong();
            if (data.size() < end + 4 + length) { socket->setProperty("buffer", data); return; }
            socket->setProperty("buffer", QByteArray());
            const QList<QByteArray> first = head.left(head.indexOf("\r\n")).split(' ');
            Request req{ first.value(0), QString::fromLatin1(first.value(1)),
                         QJsonDocument::fromJson(data.mid(end + 4, length)).object() };
            requests << req;
            const auto [status, body] = answer(req);
            socket->write("HTTP/1.1 " + QByteArray::number(status) + " X\r\nContent-Type: application/json\r\n"
                          "Content-Length: " + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
            socket->disconnectFromHost();
        });
        connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
    }

private:
    QPair<int, QByteArray> answer(const Request& req)
    {
        const bool gated = req.path.startsWith("/auth/v1/signup") || req.path.startsWith("/auth/v1/recover")
                           || req.path.startsWith("/auth/v1/token?grant_type=password");
        const bool refused = gated && (captcha == Captcha::Always
                                       || (captcha == Captcha::UntilToken && tokenOf(req) != "tok"));
        if (refused && likeGoTrue && tokenOf(req).isEmpty())
            return { 500, R"x({"code":500,"error_code":"unexpected_failure","msg":"captcha verification process failed","error_id":"c4dca25d"})x" };
        if (refused)
            return { 400, R"x({"code":400,"error_code":"captcha_failed","msg":"captcha protection: request disallowed (no captcha response)"})x" };
        if (banned && req.path.startsWith("/auth/v1/token?grant_type=password"))
            return { 400, R"x({"code":400,"error_code":"user_banned","msg":"User is banned"})x" };
        const QJsonObject user{ { "id", userId }, { "email", email }, { "aud", "authenticated" } };
        const QJsonObject session{ { "access_token", "fake-access" }, { "token_type", "bearer" }, { "expires_in", 3600 },
                                   { "refresh_token", "fake-refresh" }, { "user", user } };
        if (req.path.startsWith("/auth/v1/token")) return { 200, QJsonDocument(session).toJson(QJsonDocument::Compact) };
        if (req.path.startsWith("/auth/v1/signup")) return { 200, QJsonDocument(user).toJson(QJsonDocument::Compact) };
        if (req.path.startsWith("/auth/v1/user")) return { 200, QJsonDocument(user).toJson(QJsonDocument::Compact) };
        if (req.path.startsWith("/auth/v1/logout")) return { 204, {} };
        if (req.path.startsWith("/auth/v1/")) return { 200, "{}" };
        if (rest)
            if (const auto body = rest(req.path)) return { 200, *body };
        return { 200, "[]" };   // the rest of the API: nothing there
    }
};

class TestOnline : public QObject
{
    Q_OBJECT

    FunctionTimeLimit timeLimit{ std::chrono::minutes(5) };
    AppContext* app = nullptr;
    QString employerEmail, workerEmail;
    const QString password = "correct horse battery";
    QString jobTitle, adultJobTitle, runTag, wandaEmail;

    bool waitUntil(const std::function<bool()>& cond, int ms = 20000)
    {
        QElapsedTimer t;
        t.start();
        while (!cond() && t.elapsed() < ms) QTest::qWait(50);
        return cond();
    }
    // An account's first sign-in here pulls every row it can see, so it
    // takes longer the more the server holds (the local stack the suites
    // share is never reset: each server or website run adds hundreds of
    // jobs and profiles). What this waits out is a sign-in that stopped, so
    // it gives up when no answer from the server came for 20 s, not after
    // 20 s in all. The overall limit only ends a run that keeps asking but
    // never finishes.
    bool waitForAccount(OnlineService* svc, const std::function<bool()>& done)
    {
        QElapsedTimer quiet, all;
        quiet.start();
        all.start();
        QList<QMetaObject::Connection> answers;
        for (QNetworkAccessManager* net : svc->findChildren<QNetworkAccessManager*>())
            answers << connect(net, &QNetworkAccessManager::finished, this, [&quiet] { quiet.restart(); });
        while (!done() && quiet.elapsed() < 20000 && all.elapsed() < 180000) QTest::qWait(50);
        for (const QMetaObject::Connection& c : std::as_const(answers)) disconnect(c);
        return done();
    }
    bool waitForAccount()
    {
        return waitForAccount(app->online(), [this] { return !app->online()->working() && app->session()->loggedIn(); });
    }
    bool sync()
    {
        // A run already under way would answer for this one before it has
        // pushed what was just changed.
        if (!waitUntil([this] { return !app->online()->engine()->busy(); })) return false;
        QSignalSpy done(app->online()->engine(), &SyncEngine::synced);
        app->online()->syncNow();
        return done.wait(20000);
    }
    void signIn(const QString& email)
    {
        app->online()->signOut();
        QSignalSpy signedIn(app->online(), &OnlineService::signedIn);
        app->online()->signIn(email, password);
        QVERIFY(waitForAccount());
        QCOMPARE(app->online()->email(), email);
        QTRY_COMPARE(signedIn.count(), 1);
        QCOMPARE(signedIn.first().at(0).toBool(), false);
    }
    QString remoteId(const QString& table, int id)
    {
        QSqlQuery q = Database::prepared(QStringLiteral("SELECT remote_id FROM %1 WHERE id = :id").arg(table));
        q.bindValue(":id", id);
        return (q.exec() && q.next()) ? q.value(0).toString() : QString();
    }
    int jobIdByTitle(const QString& title)
    {
        QSqlQuery q = Database::prepared("SELECT id FROM jobs WHERE title = :t");
        q.bindValue(":t", title);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    }
    QStringList titles(JobsListModel* m)
    {
        m->refresh();
        QStringList out;
        for (int i = 0; i < m->rowCount(); ++i) out << m->get(i).value("title").toString();
        return out;
    }
    int localIdByRemote(const QString& table, const QString& rid)
    {
        QSqlQuery q = Database::prepared(QStringLiteral("SELECT id FROM %1 WHERE remote_id = :r").arg(table));
        q.bindValue(":r", rid);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    }
    bool feedHasPost(int localId)
    {
        app->feed()->refresh();
        for (int i = 0; i < app->feed()->rowCount(); ++i)
            if (app->feed()->get(i).value("id").toInt() == localId) return true;
        return false;
    }
    int userIdByRemote(const QString& rid)
    {
        QSqlQuery q = Database::prepared("SELECT id FROM users WHERE remote_id = :r");
        q.bindValue(":r", rid);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    }
    // Someone this copy can't see (a young person's profile is shown only to
    // people they have something to do with), as an older copy may still
    // hold them: a local row under the sync guard, so nothing is pushed.
    int standIn(const QString& rid, const QString& name)
    {
        Database::exec(QStringLiteral("UPDATE sync_guard SET active = 1"));
        QSqlQuery ins = Database::prepared(QStringLiteral(
            "INSERT INTO users(email, full_name, password_hash, role, avatar_color, created_at, remote_id) "
            "VALUES(:email, :name, '!', 'worker', '#888888', :now, :r)"));
        ins.bindValue(":email", rid + "@stand.in");
        ins.bindValue(":name", name);
        ins.bindValue(":now", Database::now());
        ins.bindValue(":r", rid);
        const int id = ins.exec() ? ins.lastInsertId().toInt() : 0;
        if (id > 0) Database::exec(QStringLiteral("INSERT OR IGNORE INTO profiles(user_id) VALUES(%1)").arg(id));
        Database::exec(QStringLiteral("UPDATE sync_guard SET active = 0"));
        return id;
    }
    int postIdByBody(const QString& body)
    {
        QSqlQuery q = Database::prepared("SELECT id FROM posts WHERE body = :b");
        q.bindValue(":b", body);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    }
    QString myRemoteId()
    {
        return remoteId("users", app->session()->currentUserId());
    }
    // The account's "other device" (or the website): a change made straight
    // on the server, with the service key (it skips row-level security).
    QNetworkAccessManager net;
    QJsonArray server(const QByteArray& method, const QString& table, const QString& query,
                      const QJsonObject& body = {})
    {
        return server(net, method, table, query, body);
    }
    // The same, without running this thread's events until the answer is
    // in: nothing the app has waiting (a sync about to start, or the next
    // step of one under way) happens before the server has made the change.
    QJsonArray serverBeforeTheApp(const QByteArray& method, const QString& table, const QString& query,
                                  const QJsonObject& body = {})
    {
        QJsonArray out;
        std::unique_ptr<QThread> call(QThread::create([&] {
            QNetworkAccessManager own;
            out = server(own, method, table, query, body);
        }));
        call->start();
        call->wait();
        return out;
    }
    static QJsonArray server(QNetworkAccessManager& net, const QByteArray& method, const QString& table,
                             const QString& query, const QJsonObject& body)
    {
        QUrl url(qEnvironmentVariable("MW_SUPABASE_URL") + "/rest/v1/" + table);
        url.setQuery(query);
        QNetworkRequest req(url);
        const QByteArray key = qgetenv("MW_SUPABASE_SERVICE_KEY");
        req.setRawHeader("apikey", key);
        req.setRawHeader("Authorization", "Bearer " + key);
        req.setRawHeader("Content-Type", "application/json");
        req.setRawHeader("Prefer", "return=representation");
        QNetworkReply* reply = net.sendCustomRequest(req, method, body.isEmpty() ? QByteArray()
                                                                     : QJsonDocument(body).toJson());
        QSignalSpy done(reply, &QNetworkReply::finished);
        if (!reply->isFinished()) done.wait(20000);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray data = reply->readAll();
        reply->deleteLater();
        if (status >= 300) qWarning("server %s %s: %d %s", method.constData(), qPrintable(table), status, data.constData());
        return QJsonDocument::fromJson(data).array();
    }
    bool haveServiceKey() { return !qEnvironmentVariableIsEmpty("MW_SUPABASE_SERVICE_KEY"); }
    // Opens employer verification in the dev stack's database (docker, as the
    // server tests do), past the owner's readiness check; on a stack where
    // the switch can open it, the switch does.
    // Runs SQL in the test stack's database (supabase/dev/stack.sh's container).
    static bool stackSql(const QString& sql)
    {
        const QString container = qEnvironmentVariableIsEmpty("MICROWORK_DB_CONTAINER")
            ? QStringLiteral("microwork-db") : qEnvironmentVariable("MICROWORK_DB_CONTAINER");
        QProcess psql;
        psql.start("docker", { "exec", "-i", "-e", "PGPASSWORD=postgres", container, "psql", "-X", "-qtA",
                               "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres", "-c",
                               sql });
        return psql.waitForFinished(30000) && psql.exitStatus() == QProcess::NormalExit && psql.exitCode() == 0;
    }
    void openVerificationOnTheTestStack()
    {
        if (!stackSql("insert into private.verification_settings as s (id, open, changed_at) "
                      "values (true, true, now()) on conflict (id) do update set open = true"))
            server("POST", "rpc/set_verification_open", {}, QJsonObject{ { "p_open", true } });
    }
    // Every synced table's row count and latest updated_at, as the person
    // whose access token this is sees them: the same twice means nothing
    // they can see was written in between.
    QString serverState(const QByteArray& token)
    {
        QString state;
        for (const char* table : { "profiles", "private_details", "jobs", "applications", "conversations",
                                   "messages", "reviews", "transactions", "reports", "posts", "post_comments",
                                   "notifications", "saved_jobs", "blocked_users", "post_likes" }) {
            QUrl url(qEnvironmentVariable("MW_SUPABASE_URL") + "/rest/v1/" + table);
            url.setQuery("select=updated_at&order=updated_at.desc&limit=1");
            QNetworkRequest req(url);
            req.setRawHeader("apikey", qgetenv("MW_SUPABASE_ANON_KEY"));
            req.setRawHeader("Authorization", "Bearer " + token);
            req.setRawHeader("Prefer", "count=exact");
            QNetworkReply* reply = net.get(req);
            QSignalSpy done(reply, &QNetworkReply::finished);
            if (!reply->isFinished()) done.wait(20000);
            state += QString::fromLatin1(table) + QLatin1Char(' ') + QString::fromLatin1(reply->rawHeader("Content-Range"))
                     + QLatin1Char(' ') + QString::fromUtf8(reply->readAll()) + QLatin1Char('\n');
            reply->deleteLater();
        }
        return state;
    }
    // Many rows in one statement, as a migration or a moderation job writes
    // them: they all get the same updated_at.
    bool serverInsertMany(const QString& table, const QJsonArray& rows)
    {
        QNetworkRequest req(QUrl(qEnvironmentVariable("MW_SUPABASE_URL") + "/rest/v1/" + table));
        const QByteArray key = qgetenv("MW_SUPABASE_SERVICE_KEY");
        req.setRawHeader("apikey", key);
        req.setRawHeader("Authorization", "Bearer " + key);
        req.setRawHeader("Content-Type", "application/json");
        req.setRawHeader("Prefer", "return=minimal");
        QNetworkReply* reply = net.post(req, QJsonDocument(rows).toJson(QJsonDocument::Compact));
        QSignalSpy done(reply, &QNetworkReply::finished);
        if (!reply->isFinished()) done.wait(20000);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status >= 300) qWarning("server POST %s: %d %s", qPrintable(table), status, reply->readAll().constData());
        reply->deleteLater();
        return status >= 200 && status < 300;
    }
    bool run(const QString& sql)
    {
        QSqlQuery q(Database::db());
        return q.exec(sql);
    }
    int localCount(const QString& sql)
    {
        QSqlQuery q(sql, Database::db());
        return q.next() ? q.value(0).toInt() : -1;
    }
    int scalar(const QString& sql)
    {
        QSqlQuery q = Database::prepared(sql);
        return (q.exec() && q.next()) ? q.value(0).toInt() : -1;
    }
    // Another device of the same person: a GoTrue call with the anon key.
    QJsonObject auth(const QString& path, const QJsonObject& body, const QByteArray& token = {}, int* status = nullptr)
    {
        QNetworkRequest req(QUrl(qEnvironmentVariable("MW_SUPABASE_URL") + "/auth/v1/" + path));
        const QByteArray key = qgetenv("MW_SUPABASE_ANON_KEY");
        req.setRawHeader("apikey", key);
        req.setRawHeader("Authorization", "Bearer " + (token.isEmpty() ? key : token));
        req.setRawHeader("Content-Type", "application/json");
        QNetworkReply* reply = net.post(req, QJsonDocument(body).toJson());
        QSignalSpy done(reply, &QNetworkReply::finished);
        if (!reply->isFinished()) done.wait(20000);
        if (status) *status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray data = reply->readAll();
        reply->deleteLater();
        return QJsonDocument::fromJson(data).object();
    }
    // An OnlineService of its own that reaches the server through `relay`.
    std::unique_ptr<OnlineService> serviceThrough(Relay& relay)
    {
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        if (!relay.isListening() && !relay.listen(QHostAddress::LocalHost)) return {};
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(relay.serverPort()).toUtf8());
        std::unique_ptr<OnlineService> svc(new OnlineService(app->session(), [this](const QString& file, bool online) {
            app->switchDatabase(file, online);
        }));
        qputenv("MW_SUPABASE_URL", realUrl);
        return svc;
    }

    // A call to the server's API as a person (their access token), as the
    // website makes it.
    QJsonDocument rpcAs(const QByteArray& token, const QString& function, const QJsonObject& body,
                        int* status = nullptr)
    {
        QNetworkRequest req(QUrl(qEnvironmentVariable("MW_SUPABASE_URL") + "/rest/v1/rpc/" + function));
        req.setRawHeader("apikey", qgetenv("MW_SUPABASE_ANON_KEY"));
        req.setRawHeader("Authorization", "Bearer " + token);
        req.setRawHeader("Content-Type", "application/json");
        QNetworkReply* reply = net.post(req, QJsonDocument(body).toJson(QJsonDocument::Compact));
        QSignalSpy done(reply, &QNetworkReply::finished);
        if (!reply->isFinished()) done.wait(20000);
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status) *status = code;
        const QByteArray data = reply->readAll();
        if (code >= 300) qWarning("rpc %s: %d %s", qPrintable(function), code, data.constData());
        reply->deleteLater();
        return QJsonDocument::fromJson(data);
    }
    QJsonObject passwordSignIn(const QString& email)
    {
        return auth("token?grant_type=password", { { "email", email }, { "password", password } });
    }
    // A new account made a moderator with the service key, as the owner does
    // in SQL; its access token.
    QByteArray moderatorToken()
    {
        const QString email = "moderator." + runTag + "@example.com";
        QJsonObject session = passwordSignIn(email);
        if (session.value("access_token").toString().isEmpty()) {
            auth("signup", { { "email", email }, { "password", password },
                             { "data", QJsonObject{ { "full_name", "Mira Moderator" }, { "role", "employer" },
                                                             { "birth_year", QDate::currentDate().year() - 41 } } } });
            session = passwordSignIn(email);
            const QString id = session.value("user").toObject().value("id").toString();
            if (id.isEmpty()) return {};
            server("POST", "moderators", {}, QJsonObject{ { "user_id", id }, { "note", "tst_online" } });
        }
        return session.value("access_token").toString().toUtf8();
    }
    // The same for an admin (public.admins, as the owner names one in SQL).
    QByteArray adminToken()
    {
        const QString email = "admin." + runTag + "@example.com";
        QJsonObject session = passwordSignIn(email);
        if (session.value("access_token").toString().isEmpty()) {
            auth("signup", { { "email", email }, { "password", password },
                             { "data", QJsonObject{ { "full_name", "Ada Admin" }, { "role", "employer" },
                                                             { "birth_year", QDate::currentDate().year() - 41 } } } });
            session = passwordSignIn(email);
            const QString id = session.value("user").toObject().value("id").toString();
            if (id.isEmpty()) return {};
            server("POST", "admins", {}, QJsonObject{ { "user_id", id }, { "note", "tst_online" } });
        }
        return session.value("access_token").toString().toUtf8();
    }
    // The signed-in account's notification of this kind and title: its link
    // (0 for none), or -1 when there isn't exactly one.
    int linkOfOnly(const QString& kind, const QString& title)
    {
        app->notificationsModel()->refresh();
        int found = 0, link = -1;
        for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
            const QVariantMap n = app->notificationsModel()->get(i);
            if (n.value("kind").toString() != kind || n.value("title").toString() != title) continue;
            ++found;
            link = n.value("linkId").toInt();
        }
        return found == 1 ? link : -1;
    }
    bool syncOn(OnlineService& svc)
    {
        if (!waitUntil([&] { return !svc.engine()->busy(); })) return false;
        QSignalSpy done(svc.engine(), &SyncEngine::synced);
        svc.syncNow();
        return done.wait(20000);
    }

    // Slots that ran to the end in this run. The slots build on each other
    // (the employer and worker accounts, the job, the application); one run
    // on its own (tst_online <slot>) first runs the earlier slots it builds
    // on with need(), which do nothing when the whole suite already ran them.
    QSet<QByteArray> finished;
    bool need(const char* slot)
    {
        if (finished.contains(slot)) return true;
        if (!QMetaObject::invokeMethod(this, slot, Qt::DirectConnection)) {
            qWarning("need: no slot %s", slot);
            return false;
        }
        if (QTest::currentTestFailed()) {
            qWarning("need: %s, which this test builds on, failed", slot);
            return false;
        }
        finished.insert(slot);
        return true;
    }

    // A new worker account of its own, signed in.
    QString freshAccount(const QString& tag, int age = 16)
    {
        app->online()->signOut();
        const QString email = tag + "." + runTag + "@example.com";
        app->online()->createAccount("Self Service " + tag, email, password, "worker",
                                     QDate::currentDate().year() - age - 1);
        if (!waitForAccount()) return {};
        return email;
    }
    // The action and message of the account call that ends next.
    QPair<bool, QStringList> accountCall(const std::function<void()>& call)
    {
        QSignalSpy done(app->account(), &AccountService::done);
        QSignalSpy failed(app->account(), &AccountService::failed);
        call();
        waitUntil([&] { return done.count() + failed.count() > 0; });
        if (done.count() == 1 && failed.isEmpty())
            return { true, { done.first().at(0).toString(), done.first().at(1).toString() } };
        if (failed.count() == 1 && done.isEmpty())
            return { false, { failed.first().at(0).toString(), failed.first().at(1).toString() } };
        return { false, { "none", QString::number(done.count() + failed.count()) } };
    }

    // ---- Cloudflare's bot check, against FakeAuth --------------------------------

    // An OnlineService of its own on `fake`, with a website (unless
    // `website` is empty) and a browser that `browse` plays: it gets the
    // check page and returns whether the browser opened.
    QNetworkAccessManager browserNet;
    QList<QUrl> opened;
    std::unique_ptr<OnlineService> serviceOn(FakeAuth& fake, std::function<bool(const QUrl&)> browse,
                                             const QByteArray& website = "https://example.invalid/gigvanta/")
    {
        if (!fake.isListening() && !fake.listen(QHostAddress::LocalHost)) return {};
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(fake.serverPort()).toUtf8());
        std::unique_ptr<OnlineService> svc(new OnlineService(app->session(), [this](const QString& file, bool online) {
            app->switchDatabase(file, online);
        }));
        qputenv("MW_SUPABASE_URL", realUrl);
        if (website.isEmpty()) qunsetenv("MW_WEBSITE_URL");
        else qputenv("MW_WEBSITE_URL", website);
        opened.clear();
        svc->setHumanCheckOpener([this, browse](const QUrl& url) {
            opened << url;
            return browse(url);
        });
        return svc;
    }
    // The person passes the check: the page sends the browser back to the app.
    std::function<bool(const QUrl&)> passingBrowser(const QString& token = "tok")
    {
        return [this, token](const QUrl& page) {
            const QUrlQuery q(page);
            QUrl back(QStringLiteral("http://127.0.0.1:%1/turnstile").arg(q.queryItemValue("port")));
            back.setQuery(QStringLiteral("state=%1&token=%2").arg(q.queryItemValue("state"), token));
            QTimer::singleShot(10, this, [this, back] {
                QNetworkReply* reply = browserNet.get(QNetworkRequest(back));
                connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
            });
            return true;
        };
    }
    void forgetBotCheckSetup()
    {
        qunsetenv("MW_WEBSITE_URL");
    }

    // ---- Schedules and shortlists ------------------------------------------------

    // A worker of its own for these, signed in: earlier slots leave the
    // usual worker blocked from the employer's jobs.
    QString scheduleWorker;
    bool signInScheduleWorker()
    {
        if (scheduleWorker.isEmpty()) {
            scheduleWorker = freshAccount("schedule-worker");
            return !scheduleWorker.isEmpty();
        }
        signIn(scheduleWorker);
        return !QTest::currentTestFailed();
    }
    // A new job of the employer's and a worker's application to it, both on
    // the server; signed in as that worker afterwards. Their server ids.
    QPair<QString, QString> jobWithApplication(const QString& title, const QVariantMap& extra = {})
    {
        signIn(employerEmail);
        if (QTest::currentTestFailed()) return {};
        QVariantMap fields{ { "title", title }, { "description", "Help with " + title },
                            { "category", "Retail assistance" }, { "location", "Praha 2" },
                            { "paymentType", "hourly" }, { "payment", 200 }, { "duration", "4 h" } };
        fields.insert(extra);
        const int job = app->jobs()->createJob(fields);
        if (job <= 0 || !sync()) return {};
        const QString jobRid = remoteId("jobs", job);
        if (!signInScheduleWorker() || !sync()) return {};
        QSignalSpy created(app->applications(), &ApplicationsService::applicationCreated);
        app->applications()->apply(localIdByRemote("jobs", jobRid), "I can help");
        if (created.count() != 1 || !sync()) return {};
        return { jobRid, remoteId("applications", created.first().first().toInt()) };
    }
    // The open copy as 1.2 leaves it (schema v15): no schedule, shortlist or
    // confirmation columns, and every pull where it stopped.
    bool downgradeToV15()
    {
        for (const char* sql : { "ALTER TABLE jobs DROP COLUMN schedule_kind", "ALTER TABLE jobs DROP COLUMN start_date",
                                 "ALTER TABLE jobs DROP COLUMN end_date", "ALTER TABLE jobs DROP COLUMN weekdays",
                                 "ALTER TABLE jobs DROP COLUMN start_time", "ALTER TABLE jobs DROP COLUMN end_time",
                                 "ALTER TABLE applications DROP COLUMN shortlisted_at",
                                 "ALTER TABLE reviews DROP COLUMN confirmed_job",
                                 // v17's, which a 1.2 copy doesn't have either.
                                 "ALTER TABLE applications DROP COLUMN worker_confirmed_at",
                                 "ALTER TABLE applications DROP COLUMN cancel_reason",
                                 "ALTER TABLE applications DROP COLUMN cancelled_by",
                                 "ALTER TABLE reviews DROP COLUMN hidden", "ALTER TABLE reviews DROP COLUMN deleted",
                                 // v18's, which an older copy doesn't have either.
                                 // Nor chats kept from deleted jobs: its pair index refused
                                 // them (the server's former_job_id was unknown to it).
                                 "DELETE FROM conversations WHERE former_job_id IS NOT NULL",
                                 "DROP TRIGGER jobs_delete_conversations",
                                 "DROP INDEX idx_conv_pair",
                                 "ALTER TABLE conversations DROP COLUMN former_job_id",
                                 "CREATE UNIQUE INDEX idx_conv_pair ON conversations(user_a, user_b, COALESCE(job_id, 0))",
                                 // v19's: the review of a new employer's first listing.
                                 "ALTER TABLE jobs DROP COLUMN review_state", "ALTER TABLE jobs DROP COLUMN review_reason",
                                 "UPDATE meta SET value = '15' WHERE key = 'schema_version'" }) {
            if (!run(QString::fromLatin1(sql))) {
                qWarning("downgradeToV15: %s failed", sql);
                return false;
            }
        }
        return true;
    }
    QString localText(const QString& sql)
    {
        QSqlQuery q = Database::prepared(sql);
        if (!q.exec() || !q.next()) return QStringLiteral("(no row)");
        return q.value(0).isNull() ? QStringLiteral("(null)") : q.value(0).toString();
    }
    // The JSON bodies of the requests that reached `relay` and start with
    // `start` (e.g. "PATCH /rest/v1/jobs?"). A sync sends one request at a
    // time, so a body that came in a read of its own is the next read.
    static QList<QJsonObject> requestBodies(const Relay& relay, const QByteArray& start)
    {
        QList<QJsonObject> out;
        for (qsizetype i = 0; i < relay.sent.size(); ++i) {
            const QByteArray& data = relay.sent.at(i);
            if (!data.startsWith(start)) continue;
            const qsizetype head = data.indexOf("\r\n\r\n");
            if (head < 0) continue;
            static const QRegularExpression length(QStringLiteral("(?i)content-length:\\s*(\\d+)"));
            const QRegularExpressionMatch m = length.match(QString::fromLatin1(data.left(head)));
            const qsizetype size = m.hasMatch() ? m.captured(1).toLongLong() : 0;
            QByteArray body = data.mid(head + 4);
            for (qsizetype k = i + 1; body.size() < size && k < relay.sent.size(); ++k) body += relay.sent.at(k);
            out << QJsonDocument::fromJson(body.left(size)).object();
        }
        return out;
    }

    // An OnlineService of its own through `relay`, signed in as `email`.
    std::unique_ptr<OnlineService> signedInThrough(Relay& relay, const QString& email)
    {
        app->online()->signOut();
        auto svc = serviceThrough(relay);
        if (!svc) return {};
        svc->signIn(email, password);
        if (!waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); })) return {};
        return svc;
    }
    // The body of the one request to `start` the relay saw; {} unless exactly one.
    static QJsonObject onlyBody(const Relay& relay, const QByteArray& start)
    {
        const QList<QJsonObject> all = requestBodies(relay, start);
        if (all.size() != 1) qWarning("%lld requests to %s", static_cast<long long>(all.size()), start.constData());
        return all.size() == 1 ? all.first() : QJsonObject();
    }
    // The POST of the new job titled `title`.
    static QJsonObject postedJob(const Relay& relay, const QString& title)
    {
        for (const QJsonObject& b : requestBodies(relay, "POST /rest/v1/jobs"))
            if (b.value("title").toString() == title) return b;
        return {};
    }
    static QJsonObject fieldsOf(const QJsonObject& body, const QStringList& keys)
    {
        QJsonObject out;
        for (const QString& k : keys)
            if (body.contains(k)) out.insert(k, body.value(k));
        return out;
    }
    const QStringList scheduleKeys{ "schedule_kind", "start_date", "end_date", "weekdays", "start_time", "end_time" };

private slots:
    void init()
    {
        // A new employer may post 10 jobs an hour (20261229000600_review_followups.sql,
        // rate limit `job`); this run's employers post more, so each test starts
        // with the count of this run's accounts cleared.
        if (haveServiceKey() && !runTag.isEmpty())
            stackSql("delete from private.rate_events where kind = 'job' and user_id in "
                     "(select id from auth.users where email like '%." + runTag + "@example.com')");
        timeLimit.start();
    }
    void cleanup()
    {
        timeLimit.stop();
        if (!QTest::currentTestFailed()) finished.insert(QTest::currentTestFunction());
    }

    void initTestCase()
    {
        if (qEnvironmentVariableIsEmpty("MW_SUPABASE_URL"))
            QSKIP("Set MW_SUPABASE_URL and MW_SUPABASE_ANON_KEY to run the online tests");
        QCoreApplication::setOrganizationName("GigvantaTest");
        QCoreApplication::setApplicationName("GigvantaOnlineTest");
        QStandardPaths::setTestModeEnabled(true);
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)).removeRecursively();
        QVERIFY(Database::instance().open());
        app = AppContext::instance();
        QVERIFY(app->online()->available());

        const QString run = QString::number(QDateTime::currentMSecsSinceEpoch());
        runTag = run;
        employerEmail = "employer." + run + "@example.com";
        workerEmail = "worker." + run + "@example.com";
        jobTitle = "Online test job " + run;
        adultJobTitle = "Evening bar help " + run;
        // Employer verification is closed on the server until the owner opens
        // it (20261224100000_minor_privacy.sql); open it on the test stack.
        // The owner's switch refuses on a stack without the Vault secrets and
        // a moderator (20261229000300_verification_ready.sql), so the setting
        // is written in the stack's database (supabase/dev/stack.sh's container).
        if (haveServiceKey())
            openVerificationOnTheTestStack();
        // The listing rules (20261229000000_listing_quality.sql) are off on the
        // test stack: these tests post short jobs to test the sync, and the
        // server's, the website's and tst_listing_quality's tests cover the rules.
        if (haveServiceKey())
            server("POST", "rpc/set_listing_rules", {}, QJsonObject{ { "p_checks_on", false }, { "p_trusted_after", 0 }, { "p_youth_review", false } });
    }

    void cleanupTestCase()
    {
        if (app) app->online()->signOut();
    }

    void rejectsUnderageWorkersLocally()
    {
        QSignalSpy failed(app->online(), &OnlineService::accountCreationFailed);
        app->online()->createAccount("Kid", "kid@example.com", password, "worker", QDate::currentDate().year() - 13);
        QCOMPARE(failed.count(), 1);
    }

    void employerSignsUpAndPosts()
    {
        // Main.qml shows "Account created. Signed in as ..." on this signal;
        // the online path used to emit nothing, so no toast appeared.
        QSignalSpy signedIn(app->online(), &OnlineService::signedIn);
        app->online()->createAccount("Online Café", employerEmail, password, "employer", QDate::currentDate().year() - 31);
        QVERIFY(waitForAccount());
        QTRY_COMPARE(signedIn.count(), 1);
        QCOMPARE(signedIn.first().at(0).toBool(), true);
        QVERIFY(app->online()->active());
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("employer"));
        QVERIFY(Database::instance().fileName().startsWith("online-"));

        const QVariantMap fields{ { "description", "Help in the café" }, { "category", "Retail assistance" },
                                  { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 220 },
                                  { "duration", "4 h" } };
        QVariantMap job = fields; job.insert("title", jobTitle);
        job.insert("durationKind", "days"); job.insert("experienceLevel", "some");
        QVariantMap adult = fields; adult.insert("title", adultJobTitle); adult.insert("minAge", 18);
        const int id = app->jobs()->createJob(job);
        const int adultId = app->jobs()->createJob(adult);
        QVERIFY(id > 0 && adultId > 0);
        QVERIFY(sync());
        QVERIFY(!remoteId("jobs", id).isEmpty());
        QVERIFY(!remoteId("jobs", adultId).isEmpty());
    }

    // A device that pulled this job before it knew about the spec fields keeps
    // the local defaults after upgrading. Its next edit must not overwrite the
    // server's values with them (Migrations v6 + SyncEngine::backfillV6).
    void upgradedDeviceKeepsServerJobFields()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        const int id = jobIdByTitle(jobTitle);
        QVERIFY(id > 0);
        // What the v6 upgrade leaves behind on such a device ...
        Database::exec("UPDATE sync_guard SET active = 1");
        QSqlQuery reset = Database::prepared(
            "UPDATE jobs SET duration_kind = 'hours', experience_level = 'none' WHERE id = :id");
        reset.bindValue(":id", id);
        QVERIFY(reset.exec());
        Database::exec("DELETE FROM sync_state WHERE table_name IN ('jobs', 'profiles')");
        Database::exec("INSERT OR REPLACE INTO meta(key, value) VALUES('sync_backfill_v6', '1')");
        Database::exec("UPDATE sync_guard SET active = 0");
        // ... and an edit made before the first sync after the upgrade.
        QSqlQuery edit = Database::prepared("UPDATE jobs SET description = 'Help in the café, 2 people' WHERE id = :id");
        edit.bindValue(":id", id);
        QVERIFY(edit.exec());

        QVERIFY(sync());
        const QVariantMap job = app->jobs()->jobById(id);
        QCOMPARE(job.value("description").toString(), QStringLiteral("Help in the café, 2 people"));
        QCOMPARE(job.value("durationKind").toString(), QStringLiteral("days"));
        QCOMPARE(job.value("experienceLevel").toString(), QStringLiteral("some"));
        QSqlQuery flag = Database::prepared("SELECT COUNT(*) FROM meta WHERE key = 'sync_backfill_v6'");
        QVERIFY(flag.exec() && flag.next());
        QCOMPARE(flag.value(0).toInt(), 0);
    }

    void workerSeesJobsAndApplies()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        app->online()->signOut();
        QVERIFY(!app->session()->loggedIn());
        QCOMPARE(Database::instance().fileName(), QStringLiteral("gigvanta.db"));

        app->online()->createAccount("Ema Testová", workerEmail, password, "worker", QDate::currentDate().year() - 17);
        QVERIFY(waitForAccount());
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("worker"));

        const QStringList visible = titles(app->allJobs());
        QVERIFY2(visible.contains(jobTitle), "the employer's job reached the worker");
        // The employer's real name (not a placeholder) is what others see.
        QCOMPARE(app->jobs()->jobById(jobIdByTitle(jobTitle)).value("employerName").toString(),
                 QStringLiteral("Online Café"));
        // The spec job fields travel through the server.
        QCOMPARE(app->jobs()->jobById(jobIdByTitle(jobTitle)).value("durationKind").toString(), QStringLiteral("days"));
        QCOMPARE(app->jobs()->jobById(jobIdByTitle(jobTitle)).value("experienceLevel").toString(), QStringLiteral("some"));
        QVERIFY2(!visible.contains(adultJobTitle), "the server hides 18+ jobs from a 16-year-old");

        QSignalSpy created(app->applications(), &ApplicationsService::applicationCreated);
        app->applications()->apply(jobIdByTitle(jobTitle), "I can help on weekends");
        QCOMPARE(created.count(), 1);
        QVERIFY(sync());
        QVERIFY(!remoteId("applications", created.first().first().toInt()).isEmpty());
        // The server tells the employer; the worker's copy used to keep its own
        // never-synced "New application" row for the employer as well.
        QSqlQuery others = Database::prepared(
            "SELECT COUNT(*) FROM notifications WHERE user_id <> :me AND remote_id IS NULL");
        others.bindValue(":me", app->session()->currentUserId());
        QVERIFY(others.exec() && others.next());
        QCOMPARE(others.value(0).toInt(), 0);

        QVERIFY(app->auth()->updateProfile({ { "bio", "Student in Praha 2" }, { "skills", "coffee, english" },
                                             { "experience", "Two summers in a café" } }));
        QVERIFY(app->posts()->createPost("Hello from the online test!") > 0);
        QVERIFY(sync());
    }

    // "Open in Gigvanta" links, and microwork:// links shared before the
    // rename, open the job for a signed-in person.
    void sharedLinksOpenInBothSchemes()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        const int id = jobIdByTitle(jobTitle);
        const QString rid = remoteId("jobs", id);
        QVERIFY(id > 0 && !rid.isEmpty());
        for (const QString& scheme : { QStringLiteral("gigvanta"), QStringLiteral("microwork") }) {
            QSignalSpy navigate(app->online(), &OnlineService::navigateRequested);
            QSignalSpy rejected(app->online(), &OnlineService::rejected);
            app->online()->openLink(scheme + "://job/" + rid);
            QVERIFY2(navigate.count() == 1 || navigate.wait(20000), qPrintable(scheme));
            QCOMPARE(navigate.first().first().toString(), QStringLiteral("jobDetail:%1").arg(id));
            QCOMPARE(rejected.count(), 0);
        }

        // Copy link to share gives the website's own page for the job or the
        // person (#/job/<uuid>, #/profile/<uuid>), not an old #job- link
        // that the website has to redirect.
        const QByteArray saved = qgetenv("MW_WEBSITE_URL");
        auto restore = qScopeGuard([saved] {
            if (saved.isEmpty()) qunsetenv("MW_WEBSITE_URL"); else qputenv("MW_WEBSITE_URL", saved);
        });
        qputenv("MW_WEBSITE_URL", "https://example.invalid/site/");
        QCOMPARE(app->online()->shareLink("job", id), "https://example.invalid/site/#/job/" + rid);
        const int me = app->session()->currentUserId();
        QCOMPARE(app->online()->shareLink("user", me),
                 "https://example.invalid/site/#/profile/" + remoteId("users", me));
    }

    void employerAcceptsAndMessages()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(employerEmail);
        app->receivedApps()->refresh();
        QCOMPARE(app->receivedApps()->rowCount(), 1);
        const QVariantMap application = app->receivedApps()->get(0);
        // She is 16, so her profile started private (the server's
        // 20261224100000_minor_privacy.sql): the employer sees "Ema T.".
        QCOMPARE(application.value("workerName").toString(), QStringLiteral("Ema T."));

        app->applications()->acceptApplication(application.value("id").toInt());
        const int workerId = application.value("workerId").toInt();
        const int conv = app->messaging()->openConversation(workerId, application.value("jobId").toInt());
        QVERIFY(conv > 0);
        app->messaging()->sendMessage(conv, "Welcome aboard! See you on Saturday.");
        QVERIFY(sync());

        // The worker's profile edit and post arrived too.
        QCOMPARE(app->profiles()->publicProfile(workerId).value("bio").toString(), QStringLiteral("Student in Praha 2"));
        QCOMPARE(app->profiles()->publicProfile(workerId).value("experience").toString(),
                 QStringLiteral("Two summers in a café"));
        app->feed()->refresh();
        bool sawPost = false;
        for (int i = 0; i < app->feed()->rowCount(); ++i) {
            if (app->feed()->get(i).value("body").toString() == "Hello from the online test!") {
                sawPost = true;
                QVERIFY(app->posts()->toggleLike(app->feed()->get(i).value("id").toInt()));
            }
        }
        QVERIFY(sawPost);
        QVERIFY(sync());
    }

    void workerSeesAcceptanceMessageAndNotifications()
    {
        QVERIFY(need("employerAcceptsAndMessages"));
        signIn(workerEmail);
        app->myApplications()->refresh();
        QCOMPARE(app->myApplications()->rowCount(), 1);
        QCOMPARE(app->myApplications()->get(0).value("status").toString(), QStringLiteral("accepted"));

        app->conversations()->refresh();
        QCOMPARE(app->conversations()->rowCount(), 1);
        QCOMPARE(app->conversations()->get(0).value("lastMessage").toString(),
                 QStringLiteral("Welcome aboard! See you on Saturday."));

        app->notificationsModel()->refresh();
        QVERIFY2(app->notificationsModel()->rowCount() >= 2, "server triggers notified the worker");
        // Pulled notifications keep their link: the job for a status change,
        // the conversation for a message.
        bool sawStatus = false, sawMessage = false;
        for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
            const QVariantMap n = app->notificationsModel()->get(i);
            const QString kind = n.value("kind").toString();
            const int link = n.value("linkId").toInt();
            if (kind == QLatin1String("application_status")) {
                sawStatus = true;
                QCOMPARE(link, app->myApplications()->get(0).value("jobId").toInt());
            } else if (kind == QLatin1String("message")) {
                sawMessage = true;
                QCOMPARE(link, app->conversations()->get(0).value("id").toInt());
            }
        }
        QVERIFY(sawStatus);
        QVERIFY(sawMessage);

        app->feed()->refresh();
        for (int i = 0; i < app->feed()->rowCount(); ++i)
            if (app->feed()->get(i).value("mine").toBool())
                QCOMPARE(app->feed()->get(i).value("likeCount").toInt(), 1);
    }

    void employerCompletesAndBothReview()
    {
        QVERIFY(need("workerSeesAcceptanceMessageAndNotifications"));
        // Employer starts and confirms the job (twice: a double click). The
        // employer's review waits for the worker to say the job happened
        // (the server: 20261224200000_review_safety.sql); the worker confirms
        // and reviews the employer, then the employer reviews the worker.
        // The server accepts all of it, and records a single transaction.
        signIn(employerEmail);
        app->receivedApps()->refresh();
        const QVariantMap application = app->receivedApps()->get(0);
        const int appId = application.value("id").toInt();
        const int jobId = application.value("jobId").toInt();
        const int workerId = application.value("workerId").toInt();
        QVERIFY(!app->reviews()->canReview(workerId, jobId));
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->markCompleted(appId, 2);            // accepted -> completed is refused
        QCOMPARE(failed.count(), 1);
        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 2);
        app->applications()->markCompleted(appId, 2);
        QCOMPARE(failed.count(), 1);
        QVERIFY(!app->reviews()->canReview(workerId, jobId));    // not until the worker confirms
        QVERIFY(!app->applications()->confirmedByWorker(appId));
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);

        signIn(workerEmail);
        QVERIFY(sync());
        app->myApplications()->refresh();
        QCOMPARE(app->myApplications()->get(0).value("status").toString(), QStringLiteral("completed"));
        QCOMPARE(app->myApplications()->get(0).value("workerConfirmed").toBool(), false);
        const int myApp = app->myApplications()->get(0).value("id").toInt();
        const int localJob = app->myApplications()->get(0).value("jobId").toInt();
        QSqlQuery e("SELECT employer_id FROM jobs WHERE id = " + QString::number(localJob), Database::db());
        QVERIFY(e.next());
        const int employerId = e.value(0).toInt();
        // "Yes, it happened": the server sets it, and the copy here follows.
        QSignalSpy confirmFailed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->confirmCompleted(myApp);
        QVERIFY(waitUntil([this, myApp] { return app->applications()->confirmedByWorker(myApp); }));
        QCOMPARE(confirmFailed.count(), 0);
        if (haveServiceKey()) {
            const QJsonArray confirmed = server("GET", "applications", "select=worker_confirmed_at&id=eq."
                                                                       + remoteId("applications", myApp));
            QCOMPARE(confirmed.size(), 1);
            QVERIFY(!confirmed.at(0).toObject().value("worker_confirmed_at").isNull());
        }
        QVERIFY(app->reviews()->canReview(employerId, localJob));
        app->reviews()->addReview(employerId, localJob, 4, "Clear instructions");
        QVERIFY(!app->reviews()->canReview(employerId, localJob));
        QSignalSpy rejected2(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected2.count(), 0);
        QSqlQuery r("SELECT remote_id FROM reviews WHERE reviewer_id = "
                    + QString::number(app->session()->currentUserId()), Database::db());
        QVERIFY(r.next() && !r.value(0).toString().isEmpty());

        // The employer's copy learns of the confirmation and may review now.
        signIn(employerEmail);
        QVERIFY(sync());
        app->receivedApps()->refresh();
        const QVariantMap again = app->receivedApps()->get(0);
        QCOMPARE(again.value("workerConfirmed").toBool(), true);
        const int workerNow = again.value("workerId").toInt();
        const int jobNow = again.value("jobId").toInt();
        QVERIFY(app->reviews()->canReview(workerNow, jobNow));
        app->reviews()->addReview(workerNow, jobNow, 5, "Reliable and friendly");
        QVERIFY(!app->reviews()->canReview(workerNow, jobNow));
        QSignalSpy rejected3(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected3.count(), 0);

        signIn(workerEmail);
        QVERIFY(sync());
        ReviewsListModel mine;
        mine.setTargetUserId(app->session()->currentUserId());
        mine.refresh();
        QCOMPARE(mine.rowCount(), 1);
        QCOMPARE(mine.get(0).value("comment").toString(), QStringLiteral("Reliable and friendly"));
        QCOMPARE(mine.get(0).value("confirmedJob").toBool(), true);
        QSqlQuery t("SELECT COUNT(*) FROM transactions", Database::db());
        QVERIFY(t.next());
        QCOMPARE(t.value(0).toInt(), 1);
    }

    void blockingIsEnforcedByTheServer()
    {
        QVERIFY(need("employerCompletesAndBothReview"));
        // The worker blocks the employer; the employer's next message is refused
        // by the server and rolled back on the employer's device.
        app->conversations()->refresh();
        const int employerId = app->conversations()->get(0).value("otherUserId").toInt();
        QVERIFY(app->safety()->block(employerId));
        QVERIFY(sync());

        signIn(employerEmail);
        // Block lists are private to the blocker, so the employer's copy can't
        // know; the server refuses the message and the app undoes it.
        QSqlQuery b("SELECT COUNT(*) FROM blocked_users", Database::db());
        QVERIFY(b.next() && b.value(0).toInt() == 0);
        QSqlQuery c("SELECT id FROM conversations", Database::db());
        QVERIFY(c.next());
        const int conv = c.value(0).toInt();
        auto messageCount = [conv] {
            QSqlQuery m(QString("SELECT COUNT(*) FROM messages WHERE conversation_id = %1").arg(conv), Database::db());
            return m.next() ? m.value(0).toInt() : -1;
        };
        const int before = messageCount();
        app->messaging()->sendMessage(conv, "Are you still coming?");
        QCOMPARE(messageCount(), before + 1);            // shown straight away…
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);                   // …refused by the server…
        QCOMPARE(rejected.first().first().toString(),
                 QStringLiteral("Your message couldn't be delivered. Its text is back in the message box."));
        QCOMPARE(messageCount(), before);                // …and removed again.
        // Its text isn't lost: it is kept for the conversation's message box.
        QCOMPARE(app->messaging()->takeUnsent(conv), QStringLiteral("Are you still coming?"));
        QCOMPARE(app->messaging()->takeUnsent(conv), QString());
    }

    void reportedPostIsHiddenByTheServer()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        // Three other people report the worker's post: the server hides it, so
        // it leaves every other device and the author's own copy is flagged.
        signIn(workerEmail);
        const int postId = app->posts()->createPost("Please report me " + runTag);
        QVERIFY(postId > 0);
        QVERIFY(sync());
        const QString rid = remoteId("posts", postId);
        QVERIFY(!rid.isEmpty());

        for (int i = 0; i < 3; ++i) {
            const QString email = QStringLiteral("reporter%1.%2@example.com").arg(i).arg(runTag);
            app->online()->signOut();
            app->online()->createAccount(QStringLiteral("Reporter %1").arg(i), email, password, "worker",
                                         QDate::currentDate().year() - 18);
            QVERIFY(waitForAccount());
            const int local = localIdByRemote("posts", rid);
            QVERIFY2(local > 0, "the post reached the reporter before it was hidden");
            QVERIFY(feedHasPost(local));
            QVERIFY(app->safety()->report("post", local, "Spam", {}));
            QVERIFY(!feedHasPost(local));                // hidden for the reporter straight away
            QVERIFY(sync());
        }
        // The last reporter's sync ran after the third report: the post is gone.
        QCOMPARE(localIdByRemote("posts", rid), 0);

        signIn(workerEmail);
        QVERIFY(sync());
        const int own = localIdByRemote("posts", rid);
        QVERIFY(own > 0);
        QSqlQuery h = Database::prepared("SELECT hidden FROM posts WHERE id = :id");
        h.bindValue(":id", own);
        QVERIFY(h.exec() && h.next());
        QCOMPARE(h.value(0).toInt(), 1);
        QVERIFY2(!feedHasPost(own), "the server's moderation flag hides it locally too");
    }

    // A comment on someone's post told its author offline only: online, the
    // server wrote no notification, and a pulled one had no way to link to
    // the post.
    void commentNotifiesThePostAuthor()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(workerEmail);
        const int postId = app->posts()->createPost("Anyone free on Saturday? " + runTag);
        QVERIFY(postId > 0);
        QVERIFY(sync());
        const QString rid = remoteId("posts", postId);
        QVERIFY(!rid.isEmpty());

        app->online()->signOut();
        app->online()->createAccount("Comment Writer", "commenter." + runTag + "@example.com", password,
                                     "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        const int theirs = localIdByRemote("posts", rid);
        QVERIFY(theirs > 0);
        QVERIFY(app->posts()->addComment(theirs, "Count me in, message me") > 0);
        QVERIFY(sync());

        // The author's other device, which has neither the post nor the
        // notification yet: both arrive in the same pull.
        signIn(workerEmail);
        Database::exec("UPDATE sync_guard SET active = 1");
        Database::exec("DELETE FROM notifications");
        Database::exec("DELETE FROM post_comments");
        Database::exec("DELETE FROM posts");
        Database::exec("DELETE FROM sync_state WHERE table_name IN ('notifications', 'posts', 'post_comments')");
        Database::exec("UPDATE sync_guard SET active = 0");
        QVERIFY(sync());

        const int own = localIdByRemote("posts", rid);
        QVERIFY(own > 0);
        app->notificationsModel()->refresh();
        int comments = 0;
        for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
            const QVariantMap n = app->notificationsModel()->get(i);
            if (n.value("kind").toString() != QLatin1String("comment")) continue;
            ++comments;
            QCOMPARE(n.value("title").toString(), QStringLiteral("New comment on your post"));
            // 17 by the year, so private from the start: "Comment W.".
            QVERIFY(n.value("body").toString().startsWith("Comment W.: Count me in"));
            QCOMPARE(n.value("linkId").toInt(), own);
        }
        QCOMPARE(comments, 1);
    }

    // An admin's notices (kind "moderation", the server's
    // 20261222000000_admins.sql) keep their link: an edit to the job, a
    // removed comment to its post. The post was looked for among the jobs,
    // so the notice came without one and opened Community at the top.
    void moderationNoticesKeepTheirLinks()
    {
        QVERIFY(need("commentNotifiesThePostAuthor"));
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to name an admin");
        const QByteArray admin = adminToken();
        QVERIFY(!admin.isEmpty());

        // The comment written on the worker's post in commentNotifiesThePostAuthor.
        signIn("commenter." + runTag + "@example.com");
        QVERIFY(sync());
        const int post = postIdByBody("Anyone free on Saturday? " + runTag);
        QVERIFY(post > 0);
        const int comment = scalar(QStringLiteral("SELECT id FROM post_comments WHERE post_id = %1").arg(post));
        QVERIFY(comment > 0);
        int status = 0;
        rpcAs(admin, "admin_delete_comment", { { "p_comment", remoteId("post_comments", comment) },
                                               { "p_reason", "No contact details, please." } }, &status);
        QCOMPARE(status, 204);
        QVERIFY(sync());
        QCOMPARE(linkOfOnly("moderation", "Comment removed by a moderator"), post);

        // An employer's job an admin edits.
        signIn(employerEmail);
        const QString title = "Edited by an admin " + runTag;
        const int job = app->jobs()->createJob({ { "title", title }, { "description", "Help with boxes" },
                                                 { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                 { "paymentType", "fixed" }, { "payment", 400 },
                                                 { "duration", "1 day" } });
        QVERIFY(job > 0);
        QVERIFY(sync());
        rpcAs(admin, "admin_update_job", { { "p_job", remoteId("jobs", job) },
                                           { "p_patch", QJsonObject{ { "skills", "lifting" } } },
                                           { "p_reason", QJsonValue() } }, &status);
        QCOMPARE(status, 200);
        QVERIFY(sync());
        QCOMPARE(linkOfOnly("moderation", "Job edited by a moderator"), job);
    }

    // Deleting a job used to happen on the employer's device only: the job
    // stayed open on the server and came back with the next sync.
    void deletedJobIsDeletedOnTheServer()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Delete me " + runTag;
        const QString applicant = "applicant." + runTag + "@example.com";
        signIn(employerEmail);
        const int jobId = app->jobs()->createJob({ { "title", title }, { "description", "Soon gone" },
                                                   { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                   { "paymentType", "fixed" }, { "payment", 500 },
                                                   { "duration", "1 day" } });
        QVERIFY(jobId > 0);
        QVERIFY(sync());

        app->online()->signOut();
        app->online()->createAccount("Applicant Test", applicant, password, "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Count me in"));
        QVERIFY(sync());

        signIn(employerEmail);
        QVERIFY(sync());
        const int local = jobIdByTitle(title);
        app->receivedApps()->refresh();
        int appId = 0;
        for (int i = 0; i < app->receivedApps()->rowCount(); ++i)
            if (app->receivedApps()->get(i).value("jobId").toInt() == local)
                appId = app->receivedApps()->get(i).value("id").toInt();
        QVERIFY(appId > 0);
        app->applications()->acceptApplication(appId);
        QVERIFY(sync());
        app->jobs()->deleteJob(local);
        QCOMPARE(jobIdByTitle(title), 0);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);
        QCOMPARE(jobIdByTitle(title), 0);   // it doesn't come back

        // The accepted worker is told, and their application is gone.
        signIn(applicant);
        QVERIFY(sync());
        QCOMPARE(jobIdByTitle(title), 0);
        app->myApplications()->refresh();
        QCOMPARE(app->myApplications()->rowCount(), 0);
        app->notificationsModel()->refresh();
        bool told = false;
        for (int i = 0; i < app->notificationsModel()->rowCount(); ++i)
            told = told || app->notificationsModel()->get(i).value("kind").toString() == QLatin1String("job_removed");
        QVERIFY(told);
    }

    // Two devices of one account edit different fields of the same job (or
    // profile). This copy used to send every field it had, so the other
    // device's edits were silently put back on the server and then there.
    void editsOnTwoDevicesMergeFieldByField()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the account's other device");
        QVERIFY(need("employerSignsUpAndPosts"));
        signIn(employerEmail);
        const QString title = "Dishwashing helper " + runTag;
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Washing up after lunch" },
                                                { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                { "paymentType", "hourly" }, { "payment", 250 },
                                                { "duration", "Saturday 18-22" } });
        QVERIFY(id > 0);
        QVERIFY(sync());
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());

        // This device, offline for now, changes only the title ...
        app->jobs()->updateJob(id, { { "title", title + " (B)" } });
        // ... while the other device changes the description and the pay.
        QCOMPARE(server("PATCH", "jobs", "id=eq." + rid,
                        { { "description", "Washing up after lunch. Bring an apron (A)." }, { "payment", 300 } }).size(), 1);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);

        const QJsonObject row = server("GET", "jobs", "id=eq." + rid).first().toObject();
        QCOMPARE(row.value("title").toString(), title + " (B)");
        QCOMPARE(row.value("description").toString(), QStringLiteral("Washing up after lunch. Bring an apron (A)."));
        QCOMPARE(row.value("payment").toDouble(), 300.0);
        const QVariantMap job = app->jobs()->jobById(id);
        QCOMPARE(job.value("title").toString(), title + " (B)");
        QCOMPARE(job.value("description").toString(), QStringLiteral("Washing up after lunch. Bring an apron (A)."));
        QCOMPARE(job.value("payment").toDouble(), 300.0);

        // The same for the profile: bio here, skills on the other device.
        QVERIFY(app->auth()->updateProfile({ { "bio", "Family café since 1998" } }));
        const QString me = myRemoteId();
        QCOMPARE(server("PATCH", "profiles", "id=eq." + me, { { "skills", "baking, coffee (A)" } }).size(), 1);
        QVERIFY(sync());
        const QJsonObject profile = server("GET", "profiles", "id=eq." + me).first().toObject();
        QCOMPARE(profile.value("bio").toString(), QStringLiteral("Family café since 1998"));
        QCOMPARE(profile.value("skills").toString(), QStringLiteral("baking, coffee (A)"));
        QCOMPARE(app->auth()->profile().value("skills").toString(), QStringLiteral("baking, coffee (A)"));
    }

    // A new employer's first listing waits for a moderator
    // (20261229000100_listing_review.sql): the employer's app pulls the
    // review state and the reason of a decline, never sends them, and a
    // changed declined job goes back for review. The stack keeps the review
    // off (trusted_after 0), so the state is set as a moderator's decision
    // would set it, with the service key.
    void heldFirstListingShowsItsReviewState()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the moderator");
        QVERIFY(need("employerSignsUpAndPosts"));
        signIn(employerEmail);
        const QString title = "Garden helper " + runTag;
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Raking leaves in the garden" },
                                                { "category", "Gardening" }, { "location", "Praha 6" },
                                                { "paymentType", "hourly" }, { "payment", 200 },
                                                { "duration", "Saturday 9-12" } });
        QVERIFY(id > 0);
        QVERIFY(sync());
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());
        QCOMPARE(app->jobs()->jobById(id).value("reviewState").toString(), QStringLiteral("approved"));

        QCOMPARE(server("PATCH", "jobs", "id=eq." + rid, { { "review_state", "pending" } }).size(), 1);
        QVERIFY(sync());
        QCOMPARE(app->jobs()->jobById(id).value("reviewState").toString(), QStringLiteral("pending"));

        QCOMPARE(server("PATCH", "jobs", "id=eq." + rid,
                        { { "review_state", "declined" }, { "review_reason", "Say what the work is." } }).size(), 1);
        QVERIFY(sync());
        QVariantMap job = app->jobs()->jobById(id);
        QCOMPARE(job.value("reviewState").toString(), QStringLiteral("declined"));
        QCOMPARE(job.value("reviewReason").toString(), QStringLiteral("Say what the work is."));

        // The employer changes the text: back to the queue, without the reason.
        app->jobs()->updateJob(id, { { "description", "Raking leaves and sweeping the path, tools are there" } });
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);
        const QJsonObject row = server("GET", "jobs", "id=eq." + rid).first().toObject();
        QCOMPARE(row.value("review_state").toString(), QStringLiteral("pending"));
        QVERIFY(row.value("review_reason").isNull());
        QVERIFY(sync());
        job = app->jobs()->jobById(id);
        QCOMPARE(job.value("reviewState").toString(), QStringLiteral("pending"));
        QCOMPARE(job.value("reviewReason").toString(), QString());
    }

    // A job deleted on the employer's other device (or the website) stayed
    // here for good, and editing or deleting it showed contradictory errors.
    void jobDeletedOnAnotherDeviceLeavesThisOne()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the account's other device");
        QVERIFY(need("employerSignsUpAndPosts"));
        signIn(employerEmail);
        QList<int> ids;
        for (const char* name : { "untouched", "edited", "deleted" }) {
            ids << app->jobs()->createJob({ { "title", QStringLiteral("Flyers (%1) %2").arg(name, runTag) },
                                            { "description", "Hand out flyers" }, { "category", "Retail assistance" },
                                            { "location", "Praha 2" }, { "paymentType", "fixed" }, { "payment", 400 },
                                            { "duration", "Sunday morning" } });
            QVERIFY(ids.last() > 0);
        }
        QVERIFY(sync());
        for (int id : ids) {
            const QString rid = remoteId("jobs", id);
            QVERIFY(!rid.isEmpty());
            server("DELETE", "jobs", "id=eq." + rid);
            QVERIFY(server("GET", "jobs", "id=eq." + rid).isEmpty());
        }
        // Meanwhile this device edits one and deletes another.
        app->jobs()->updateJob(ids.at(1), { { "description", "Hand out flyers, 200 of them" } });
        app->jobs()->deleteJob(ids.at(2));

        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QVERIFY(sync());
        for (const char* name : { "untouched", "edited", "deleted" })
            QCOMPARE(jobIdByTitle(QStringLiteral("Flyers (%1) %2").arg(name, runTag)), 0);
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(),
                 QStringLiteral("\"Flyers (edited) %1\" was deleted on another device, so your changes to it weren't saved.")
                     .arg(runTag));
    }

    // An employer's decision that the server refused (the worker withdrew
    // first) said "Your application couldn't be sent", the worker's message,
    // and showed over the Sign in form when it came with the first sync.
    void refusedDecisionSaysWhatHappened()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the worker's device");
        QVERIFY(need("employerSignsUpAndPosts"));
        signIn(employerEmail);
        const QString title = "Leaflet drop " + runTag;
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Leaflets" },
                                         { "category", "Retail assistance" }, { "location", "Praha 2" },
                                         { "paymentType", "fixed" }, { "payment", 300 }, { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        app->online()->signOut();
        wandaEmail = "wanda." + runTag + "@example.com";
        // 17 by her year of birth, so her profile started private: others see "Wanda W."
        // (the server's 20261224100000_minor_privacy.sql).
        app->online()->createAccount("Wanda Worker", wandaEmail, password, "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "I can do it"));
        QVERIFY(sync());

        signIn(employerEmail);
        const int jobId = jobIdByTitle(title);
        int appId = 0;
        app->receivedApps()->refresh();
        for (int i = 0; i < app->receivedApps()->rowCount(); ++i)
            if (app->receivedApps()->get(i).value("jobId").toInt() == jobId)
                appId = app->receivedApps()->get(i).value("id").toInt();
        QVERIFY(appId > 0);
        const QString rid = remoteId("applications", appId);
        auto status = [appId] {
            QSqlQuery q = Database::prepared("SELECT status FROM applications WHERE id = :id");
            q.bindValue(":id", appId);
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        const QString expected =
            QStringLiteral("Wanda W. withdrew their application before your decision reached Gigvanta, "
                           "so it wasn't saved.");

        // The worker withdraws while this device is offline; it accepts.
        server("PATCH", "applications", "id=eq." + rid, { { "status", "withdrawn" } });
        app->applications()->acceptApplication(appId);
        QCOMPARE(status(), QStringLiteral("accepted"));
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), expected);
        QCOMPARE(status(), QStringLiteral("withdrawn"));

        // Again with Decline, and the app restarted before it could sync:
        // the message waits until the account is open.
        server("PATCH", "applications", "id=eq." + rid, { { "status", "pending" } });
        QVERIFY(sync());
        QCOMPARE(status(), QStringLiteral("pending"));
        server("PATCH", "applications", "id=eq." + rid, { { "status", "withdrawn" } });
        app->applications()->rejectApplication(appId);
        QCOMPARE(status(), QStringLiteral("rejected"));
        app->online()->signOut();
        QStringList shown;
        QList<bool> signInShowing;
        const auto c = connect(app->online(), &OnlineService::rejected, this, [&](const QString& reason) {
            shown << reason;
            signInShowing << app->online()->working();
        });
        app->online()->signIn(employerEmail, password);
        QVERIFY(waitForAccount());
        QTRY_COMPARE(shown.size(), 1);
        disconnect(c);
        QCOMPARE(shown.first(), expected);
        QCOMPARE(signInShowing.first(), false);
        QCOMPARE(status(), QStringLiteral("withdrawn"));
    }

    // Raising a job's age limit, changing its pay, closing it and cancelling
    // an accepted worker's place followed the app's rules only on the
    // employer's own device, and told the workers nothing online. The server
    // now keeps the rules (it alone knows the worker's age) and tells the
    // workers in the app's words, once.
    void employerRulesAreKeptByTheServer()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the employer's other device");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());   // 17 by the server's count
        signIn(employerEmail);
        const QString titleA = "Stock count " + runTag, titleB = "Flyer design " + runTag;
        const QVariantMap base{ { "description", "Counting" }, { "category", "Retail assistance" },
                                { "location", "Praha 2" }, { "paymentType", "fixed" }, { "payment", 300 },
                                { "duration", "1 day" } };
        for (const QString& t : { titleA, titleB }) {
            QVariantMap job = base;
            job.insert("title", t);
            QVERIFY(app->jobs()->createJob(job) > 0);
        }
        QVERIFY(sync());

        signIn(wandaEmail);
        QVERIFY(app->applications()->apply(jobIdByTitle(titleA), "Happy to count"));
        QVERIFY(app->applications()->apply(jobIdByTitle(titleB), "I draw a lot"));
        QVERIFY(sync());

        signIn(employerEmail);
        const int jobA = jobIdByTitle(titleA), jobB = jobIdByTitle(titleB);
        auto appFor = [](int jobId) {
            QSqlQuery q = Database::prepared("SELECT id FROM applications WHERE job_id = :j");
            q.bindValue(":j", jobId);
            return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
        };
        auto status = [](int appId) {
            QSqlQuery q = Database::prepared("SELECT status FROM applications WHERE id = :id");
            q.bindValue(":id", appId);
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        const int appA = appFor(jobA), appB = appFor(jobB);
        QVERIFY(appA > 0 && appB > 0);
        auto othersNotes = [this] {
            QSqlQuery q = Database::prepared("SELECT COUNT(*) FROM notifications WHERE user_id <> :me");
            q.bindValue(":me", app->session()->currentUserId());
            return (q.exec() && q.next()) ? q.value(0).toInt() : -1;
        };

        // 18+ from now on: this device doesn't know Wanda's age; the server
        // closes her application and tells her.
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        app->jobs()->updateJob(jobA, { { "minAge", 18 } });
        QCOMPARE(status(appA), QStringLiteral("pending"));
        QVERIFY(sync());
        QCOMPARE(status(appA), QStringLiteral("rejected"));
        QCOMPARE(rejected.count(), 0);

        // However her application got back (here: the server's own hand),
        // accepting her is refused by the server, and the employer is told why.
        server("PATCH", "applications", "id=eq." + remoteId("applications", appA), { { "status", "pending" } });
        QVERIFY(sync());
        QCOMPARE(status(appA), QStringLiteral("pending"));
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->acceptApplication(appA);
        QCOMPARE(failed.count(), 0);                       // this device can't tell
        QCOMPARE(status(appA), QStringLiteral("accepted"));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(),
                 QStringLiteral("\"%1\" is only open to people aged 18 or over, and Wanda W. is younger, "
                                "so your decision wasn't saved.").arg(titleA));
        QCOMPARE(status(appA), QStringLiteral("pending"));

        // Accepted on another device: a pay cut made here before it synced
        // is refused, and the pay goes back.
        // (A sync started by the refusal before may still be under way: it
        // would tell this device.)
        QVERIFY(waitUntil([this] { return !app->online()->engine()->busy(); }));
        server("PATCH", "applications", "id=eq." + remoteId("applications", appB), { { "status", "accepted" } });
        app->jobs()->updateJob(jobB, { { "payment", 200 } });
        QCOMPARE(app->jobs()->jobById(jobB).value("payment").toDouble(), 200.0);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 2);
        QCOMPARE(rejected.last().first().toString(),
                 QStringLiteral("Your changes to \"%1\" weren't saved: you've accepted someone for this job, so its "
                                "pay can't go down or change between hourly and fixed. You can still raise it.")
                     .arg(titleB));
        QCOMPARE(app->jobs()->jobById(jobB).value("payment").toDouble(), 300.0);
        QCOMPARE(status(appB), QStringLiteral("accepted"));

        // A raise is fine; closing A and cancelling Wanda's place on B too
        // (jobs reach the server in the order they were posted).
        app->jobs()->updateJob(jobB, { { "payment", 350 } });
        QVERIFY(app->jobs()->setJobStatus(jobA, "closed"));
        app->applications()->rejectApplication(appB);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 2);
        QCOMPARE(othersNotes(), 0);   // the server tells the worker, this device doesn't

        signIn(wandaEmail);
        QVERIFY(sync());
        QStringList notes;
        QSqlQuery q = Database::prepared("SELECT kind || '|' || title || '|' || body FROM notifications "
                                         "WHERE user_id = :me AND link_id IN (:a, :b) ORDER BY created_at, id");
        q.bindValue(":me", app->session()->currentUserId());
        q.bindValue(":a", jobIdByTitle(titleA));
        q.bindValue(":b", jobIdByTitle(titleB));
        QVERIFY(q.exec());
        while (q.next()) notes << q.value(0).toString();
        const QStringList expected{
            QStringLiteral("application_status|Application closed|\"%1\" is now only open to people aged 18 or "
                           "over, so your application was closed.").arg(titleA),
            QStringLiteral("application_status|Application accepted|\"%1\": accepted").arg(titleB),
            QStringLiteral("job_closed|Job closed|\"%1\" is no longer taking applications. The employer can still "
                           "accept yours, or you can withdraw it from My applications.").arg(titleA),
            QStringLiteral("job|Pay changed|The pay for \"%1\" is now 350 Kč.").arg(titleB),
            QStringLiteral("application_status|Place cancelled|The employer cancelled your place on %1.").arg(titleB),
        };
        QCOMPARE(notes, expected);
    }

    // The employer's "applied"/"withdrew" notifications were put down to
    // the applicant whose application was made or changed nearest in time.
    // Applying again moves the application's time on, so a withdrawal
    // shortly after someone else applied went with them: blocking the worker
    // who withdrew left it showing, blocking the other applicant hid it.
    // The server now says who each one is from.
    void withdrawalBeforeApplyingAgainGoesWithTheWorker()
    {
        // Wanda's account is made by a test that needs the service key.
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to make the other applicant");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));   // Wanda
        // Ema blocked this employer earlier (blockingIsEnforcedByTheServer).
        const QString tomEmail = "tom." + runTag + "@example.com";
        app->online()->signOut();
        app->online()->createAccount("Tom Novy", tomEmail, password, "worker", QDate::currentDate().year() - 20);
        QVERIFY(waitForAccount());
        signIn(employerEmail);
        const QString title = "Shelf restock " + runTag;
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Restocking" },
                                         { "category", "Retail assistance" }, { "location", "Praha 3" },
                                         { "paymentType", "fixed" }, { "payment", 300 },
                                         { "duration", "1 day" } }) > 0);
        QVERIFY(sync());

        // Tom applies; a while later Wanda applies, and straight after Tom
        // withdraws; a while later Tom applies again.
        signIn(tomEmail);
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Weekends suit me"));
        QVERIFY(sync());
        const int tomApp = scalar("SELECT id FROM applications WHERE job_id = " + QString::number(jobIdByTitle(title)));
        QTest::qWait(3000);
        signIn(wandaEmail);
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "I know the shop"));
        QVERIFY(sync());
        signIn(tomEmail);
        app->applications()->withdraw(tomApp);
        QVERIFY(sync());
        QTest::qWait(3000);
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Can come after all"));
        QVERIFY(sync());

        signIn(employerEmail);
        QVERIFY(sync());
        const int job = jobIdByTitle(title);
        const int tom = scalar("SELECT worker_id FROM applications WHERE cover_message = 'Can come after all'");
        const int wanda = scalar("SELECT worker_id FROM applications WHERE cover_message = 'I know the shop'");
        QVERIFY(job > 0 && tom > 0 && wanda > 0 && tom != wanda);
        auto shown = [&] {
            app->notificationsModel()->refresh();
            QStringList bodies;
            for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
                const QVariantMap n = app->notificationsModel()->get(i);
                if (n.value("linkId").toInt() == job) bodies << n.value("body").toString();
            }
            bodies.sort();
            return bodies;
        };
        // New workers' profiles start private: "Tom N." (20261228000100_profile_visibility.sql).
        const QStringList toms{ QStringLiteral("Tom N. applied again to \"%1\"").arg(title),
                                QStringLiteral("Tom N. applied to \"%1\"").arg(title),
                                QStringLiteral("Tom N. withdrew from \"%1\"").arg(title) };
        const QStringList wandas{ QStringLiteral("Wanda W. applied to \"%1\"").arg(title) };
        QCOMPARE(shown(), QStringList(toms + wandas));

        QVERIFY(app->safety()->block(tom));
        QCOMPARE(shown(), wandas);
        QVERIFY(app->safety()->unblock(tom));
        QVERIFY(app->safety()->block(wanda));
        QCOMPARE(shown(), toms);
        QVERIFY(app->safety()->unblock(wanda));
        QVERIFY(sync());
    }

    // Raising the age past the only accepted worker frees the pay in the same
    // save (the app allows it when it knows the worker's age, as a copy
    // started offline can). The server refused the job and then took the
    // worker's place closed by it as a plain decline: the job stayed as it
    // was and the worker was told "The employer cancelled your place".
    void raisingTheAgePastTheOnlyAcceptedWorkerFreesThePay()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the employer's other device");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());   // 17 by the server's count
        signIn(employerEmail);
        const QString title = "Cellar tidy " + runTag;
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Boxes" },
                                         { "category", "Retail assistance" }, { "location", "Praha 2" },
                                         { "paymentType", "hourly" }, { "payment", 200 },
                                         { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        signIn(wandaEmail);
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "I'm tidy"));
        QVERIFY(sync());
        app->online()->signOut();
        const QString adamEmail = "adam." + runTag + "@example.com";
        app->online()->createAccount("Adam Adult", adamEmail, password, "worker", QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Strong back"));
        QVERIFY(sync());

        signIn(employerEmail);
        const int jobId = jobIdByTitle(title);
        int wandaApp = 0, adamApp = 0, wandaUser = 0;
        {
            QSqlQuery q = Database::prepared("SELECT a.id, a.worker_id, u.full_name FROM applications a "
                                             "JOIN users u ON u.id = a.worker_id WHERE a.job_id = :j");
            q.bindValue(":j", jobId);
            QVERIFY(q.exec());
            while (q.next()) {
                if (q.value(2).toString() == QLatin1String("Wanda W.")) {
                    wandaApp = q.value(0).toInt();
                    wandaUser = q.value(1).toInt();
                } else {
                    adamApp = q.value(0).toInt();
                }
            }
        }
        QVERIFY(wandaApp > 0 && adamApp > 0);
        auto status = [](int appId) {
            QSqlQuery q = Database::prepared("SELECT status FROM applications WHERE id = :id");
            q.bindValue(":id", appId);
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        auto serverStatus = [this](int appId) {
            return server("GET", "applications", "select=status&id=eq." + remoteId("applications", appId))
                .first().toObject().value("status").toString();
        };
        auto serverJob = [this, jobId] {
            const QJsonObject j = server("GET", "jobs", "select=*&id=eq." + remoteId("jobs", jobId)).first().toObject();
            return QStringLiteral("%1 %2 %3").arg(j.value("min_age").toInt()).arg(j.value("payment_type").toString())
                .arg(j.value("payment").toDouble());
        };
        app->applications()->acceptApplication(wandaApp);
        QVERIFY(sync());
        QCOMPARE(serverStatus(wandaApp), QStringLiteral("accepted"));
        // This copy knows Wanda's age, as one started offline can (the
        // server never sends it).
        Database::exec("UPDATE sync_guard SET active = 1");
        Database::exec(QStringLiteral("UPDATE profiles SET birth_year = %1 WHERE user_id = %2")
                           .arg(QDate::currentDate().year() - 18).arg(wandaUser));
        Database::exec("UPDATE sync_guard SET active = 0");
        QCOMPARE(app->jobs()->editWarnings(jobId, { { "minAge", 18 } }).value("payLocked").toBool(), false);

        // Adam is accepted on another device before this save reaches the
        // server: he keeps the pay locked, so the save is refused, and
        // Wanda's place, closed here by the same save, isn't cancelled
        // either.
        server("PATCH", "applications", "id=eq." + remoteId("applications", adamApp), { { "status", "accepted" } });
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        const QVariantMap edit{ { "minAge", 18 }, { "paymentType", "fixed" }, { "payment", 150 } };
        app->jobs()->updateJob(jobId, edit);
        QCOMPARE(failed.count(), 0);
        QCOMPARE(status(wandaApp), QStringLiteral("rejected"));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(),
                 QStringLiteral("Your changes to \"%1\" weren't saved: you've accepted someone for this job, so its "
                                "pay can't go down or change between hourly and fixed. You can still raise it.")
                     .arg(title));
        QCOMPARE(serverJob(), QStringLiteral("15 hourly 200"));
        QCOMPARE(serverStatus(wandaApp), QStringLiteral("accepted"));
        QCOMPARE(status(wandaApp), QStringLiteral("accepted"));
        QCOMPARE(app->jobs()->jobById(jobId).value("minAge").toInt(), 15);
        QCOMPARE(app->online()->unsyncedChanges(), 0);

        // Adam's place is cancelled on the other device: now the same save
        // goes through, the server cancels Wanda's place and tells her why.
        server("PATCH", "applications", "id=eq." + remoteId("applications", adamApp), { { "status", "pending" } });
        QVERIFY(sync());
        QCOMPARE(status(adamApp), QStringLiteral("pending"));
        app->jobs()->updateJob(jobId, edit);
        QCOMPARE(failed.count(), 0);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(serverJob(), QStringLiteral("18 fixed 150"));
        QCOMPARE(serverStatus(wandaApp), QStringLiteral("rejected"));
        QCOMPARE(serverStatus(adamApp), QStringLiteral("pending"));
        QCOMPARE(status(wandaApp), QStringLiteral("rejected"));

        auto notesOn = [this](const QString& jobTitle) {
            QStringList notes;
            QSqlQuery q = Database::prepared("SELECT title || '|' || body FROM notifications "
                                             "WHERE user_id = :me AND link_id = :j ORDER BY created_at, id");
            q.bindValue(":me", app->session()->currentUserId());
            q.bindValue(":j", jobIdByTitle(jobTitle));
            q.exec();
            while (q.next()) notes << q.value(0).toString();
            return notes;
        };
        // Told once each, in the app's words; Wanda hears nothing about the pay.
        signIn(wandaEmail);
        QVERIFY(sync());
        QCOMPARE(notesOn(title),
                 (QStringList{ QStringLiteral("Application accepted|\"%1\": accepted").arg(title),
                               QStringLiteral("Place cancelled|\"%1\" is now only open to people aged 18 or over, "
                                              "so your place was cancelled.").arg(title) }));
        signIn(adamEmail);
        QVERIFY(sync());
        QCOMPARE(notesOn(title),
                 (QStringList{ QStringLiteral("Application accepted|\"%1\": accepted").arg(title),
                               QStringLiteral("Pay changed|The pay for \"%1\" is now 150 Kč.").arg(title) }));
    }

    // The same refused save, when fetching the applications it closed here
    // fails (the network drops, or the server answers with an error). The job
    // used to be put back first: the next run no longer saw an edit to send,
    // and pushed Wanda's place, still closed here, as a plain decline.
    // Nothing is undone now until those applications are in hand.
    void refusedAgeRaiseSurvivesAFailedFetchOfItsApplications()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the employer's other device");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());   // 17 by the server's count
        signIn(employerEmail);
        const QString title = "Attic tidy " + runTag;
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Boxes" },
                                         { "category", "Retail assistance" }, { "location", "Praha 3" },
                                         { "paymentType", "hourly" }, { "payment", 200 },
                                         { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        signIn(wandaEmail);
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "I'm tidy"));
        QVERIFY(sync());
        app->online()->signOut();
        const QString beaEmail = "bea." + runTag + "@example.com";
        app->online()->createAccount("Bea Adult", beaEmail, password, "worker", QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Strong back"));
        QVERIFY(sync());
        app->online()->signOut();

        // The employer, through a relay that can fail one request.
        Relay relay;
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(relay.serverPort()).toUtf8());
        std::unique_ptr<OnlineService> svc(new OnlineService(app->session(), [this](const QString& file, bool online) {
            app->switchDatabase(file, online);
        }));
        qputenv("MW_SUPABASE_URL", realUrl);
        svc->signIn(employerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active() && app->session()->loggedIn(); }));
        auto syncVia = [&] {
            if (!waitUntil([&] { return !svc->engine()->busy(); })) return -1;
            QSignalSpy done(svc->engine(), &SyncEngine::synced);
            QSignalSpy failed(svc->engine(), &SyncEngine::failed);
            svc->syncNow();
            if (!waitUntil([&] { return done.count() + failed.count() > 0; })) return -1;
            return done.count() > 0 ? 1 : 0;
        };
        QCOMPARE(syncVia(), 1);

        const int jobId = jobIdByTitle(title);
        int wandaApp = 0, beaApp = 0, wandaUser = 0;
        {
            QSqlQuery q = Database::prepared("SELECT a.id, a.worker_id, u.full_name FROM applications a "
                                             "JOIN users u ON u.id = a.worker_id WHERE a.job_id = :j");
            q.bindValue(":j", jobId);
            QVERIFY(q.exec());
            while (q.next()) {
                if (q.value(2).toString() == QLatin1String("Wanda W.")) {
                    wandaApp = q.value(0).toInt();
                    wandaUser = q.value(1).toInt();
                } else {
                    beaApp = q.value(0).toInt();
                }
            }
        }
        QVERIFY(wandaApp > 0 && beaApp > 0);
        auto status = [](int appId) {
            QSqlQuery q = Database::prepared("SELECT status FROM applications WHERE id = :id");
            q.bindValue(":id", appId);
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        auto serverStatus = [this](int appId) {
            return server("GET", "applications", "select=status&id=eq." + remoteId("applications", appId))
                .first().toObject().value("status").toString();
        };
        auto serverJob = [this, jobId] {
            const QJsonObject j = server("GET", "jobs", "select=*&id=eq." + remoteId("jobs", jobId)).first().toObject();
            return QStringLiteral("%1 %2 %3").arg(j.value("min_age").toInt()).arg(j.value("payment_type").toString())
                .arg(j.value("payment").toDouble());
        };
        app->applications()->acceptApplication(wandaApp);
        QCOMPARE(syncVia(), 1);
        QCOMPARE(serverStatus(wandaApp), QStringLiteral("accepted"));
        Database::exec("UPDATE sync_guard SET active = 1");
        Database::exec(QStringLiteral("UPDATE profiles SET birth_year = %1 WHERE user_id = %2")
                           .arg(QDate::currentDate().year() - 18).arg(wandaUser));
        Database::exec("UPDATE sync_guard SET active = 0");

        // Bea is accepted on another device, so the save will be refused.
        server("PATCH", "applications", "id=eq." + remoteId("applications", beaApp), { { "status", "accepted" } });
        QSignalSpy rejected(svc->engine(), &SyncEngine::rejected);
        app->jobs()->updateJob(jobId, { { "minAge", 18 }, { "paymentType", "fixed" }, { "payment", 150 } });
        QCOMPARE(status(wandaApp), QStringLiteral("rejected"));

        // Fetching the job's applications fails: first the network drops,
        // then the server answers with an error. Each time the run stops,
        // nothing is undone or sent, and Wanda keeps her place.
        relay.failMatching = { "GET /rest/v1/applications?", "job_id=eq." + remoteId("jobs", jobId).toUtf8() };
        for (const Relay::Failure f : { Relay::Failure::DropConnection, Relay::Failure::BadRequest }) {
            relay.failure = f;
            const int before = relay.failed;
            QCOMPARE(syncVia(), 0);
            QVERIFY(relay.failed > before);
            QCOMPARE(rejected.count(), 0);
            QCOMPARE(serverStatus(wandaApp), QStringLiteral("accepted"));
            QCOMPARE(serverJob(), QStringLiteral("15 hourly 200"));
            QCOMPARE(app->jobs()->jobById(jobId).value("minAge").toInt(), 18);
            QVERIFY(svc->unsyncedChanges() > 0);
        }

        // The fetch works again: the job and Wanda's place both go back.
        relay.failMatching.clear();
        QCOMPARE(syncVia(), 1);
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(serverStatus(wandaApp), QStringLiteral("accepted"));
        QCOMPARE(serverJob(), QStringLiteral("15 hourly 200"));
        QCOMPARE(status(wandaApp), QStringLiteral("accepted"));
        QCOMPARE(app->jobs()->jobById(jobId).value("minAge").toInt(), 15);
        QCOMPARE(svc->unsyncedChanges(), 0);
        QCOMPARE(syncVia(), 1);
        QCOMPARE(serverStatus(wandaApp), QStringLiteral("accepted"));
        svc->signOut();
        relay.stop();
    }

    // Messages, posts and comments written offline got the upload time, so
    // they moved after things said later.
    void offlineItemsKeepTheTimeTheyWereWritten()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());
        signIn(wandaEmail);
        const qint64 written = QDateTime::currentSecsSinceEpoch() - 180;
        auto backdate = [](const char* table, int id, qint64 at) {
            QSqlQuery q = Database::prepared(QStringLiteral("UPDATE %1 SET created_at = :t WHERE id = :id").arg(table));
            q.bindValue(":t", at);
            q.bindValue(":id", id);
            QVERIFY(q.exec());
        };
        const int post = app->posts()->createPost("Written on the bus " + runTag);
        QVERIFY(post > 0);
        backdate("posts", post, written);
        const int comment = app->posts()->addComment(post, "And a comment on it");
        QVERIFY(comment > 0);
        backdate("post_comments", comment, written + 10);
        app->myApplications()->refresh();
        QVERIFY(app->myApplications()->rowCount() > 0);
        const int jobId = app->myApplications()->get(0).value("jobId").toInt();
        QSqlQuery e("SELECT employer_id FROM jobs WHERE id = " + QString::number(jobId), Database::db());
        QVERIFY(e.next());
        // A message can't be older than its conversation (the server
        // refuses to date one before what was already said), so the
        // conversation exists first.
        const int conv = app->messaging()->openConversation(e.value(0).toInt(), jobId);
        QVERIFY(conv > 0);
        QVERIFY(sync());
        QVERIFY(!remoteId("conversations", conv).isEmpty());
        const qint64 began = SyncEngine::parseTime(
            server("GET", "conversations", "id=eq." + remoteId("conversations", conv)).first().toObject()
                .value("created_at").toString());
        QTest::qWait(3000);
        QVERIFY(app->messaging()->sendMessage(conv, "Sent from the bus"));
        QSqlQuery m("SELECT MAX(id) FROM messages", Database::db());
        QVERIFY(m.next());
        const int message = m.value(0).toInt();
        backdate("messages", message, began + 1);

        QVERIFY(sync());
        QVERIFY(sync());
        const QList<std::tuple<const char*, int, qint64>> items = {
            { "posts", post, written }, { "post_comments", comment, written + 10 }, { "messages", message, began + 1 } };
        for (const auto& [table, id, at] : items) {
            const QString rid = remoteId(table, id);
            QVERIFY2(!rid.isEmpty(), table);
            const QJsonObject row = server("GET", table, "id=eq." + rid).first().toObject();
            QVERIFY2(qAbs(SyncEngine::parseTime(row.value("created_at").toString()) - at) <= 1,
                     qPrintable(QStringLiteral("%1 on the server: %2").arg(table, row.value("created_at").toString())));
            QSqlQuery l(QStringLiteral("SELECT created_at FROM %1 WHERE id = %2").arg(table).arg(id), Database::db());
            QVERIFY(l.next());
            QVERIFY2(qAbs(l.value(0).toLongLong() - at) <= 1, table);
        }
    }

    // A computer whose clock ran slow dated everything it sent by that
    // clock, even what it sent right away: a message went hours back in the
    // other person's history, and didn't move the chat up their list.
    void slowClockDoesNotDateWhatIsSentNow()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("offlineItemsKeepTheTimeTheyWereWritten"));
        QVERIFY(!wandaEmail.isEmpty());
        signIn(wandaEmail);
        QSqlQuery c("SELECT conversation_id FROM messages WHERE body = 'Sent from the bus'", Database::db());
        QVERIFY(c.next());
        const int conv = c.value(0).toInt();
        Database::setClockSkewForTests(-3 * 3600);
        const bool sent = app->messaging()->sendMessage(conv, "I'm on my way " + runTag);
        const int post = app->posts()->createPost("Slow clock " + runTag);
        const bool synced = sync();
        Database::setClockSkewForTests(0);
        QVERIFY(sent && post > 0 && synced);
        QSqlQuery m("SELECT MAX(id) FROM messages", Database::db());
        QVERIFY(m.next());
        const qint64 now = QDateTime::currentSecsSinceEpoch();
        const QJsonObject message = server("GET", "messages", "id=eq." + remoteId("messages", m.value(0).toInt()))
                                        .first().toObject();
        QVERIFY2(qAbs(SyncEngine::parseTime(message.value("created_at").toString()) - now) < 30,
                 qPrintable(message.value("created_at").toString()));
        const QJsonObject chat = server("GET", "conversations", "id=eq." + remoteId("conversations", conv)).first().toObject();
        QCOMPARE(chat.value("last_message_at").toString(), message.value("created_at").toString());
        const QJsonObject p = server("GET", "posts", "id=eq." + remoteId("posts", post)).first().toObject();
        QVERIFY2(qAbs(SyncEngine::parseTime(p.value("created_at").toString()) - now) < 30,
                 qPrintable(p.value("created_at").toString()));
    }

    // Deleting a job deleted its chats here, but the server keeps a job's
    // chat (no longer about the job) unless the two people already have a
    // general one: the employer's copy lost messages the server still had.
    void deletedJobKeepsItsChatAsOnTheServer()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Chat stays " + runTag;
        const QString w = "chatter." + runTag + "@example.com";
        const QString body = "Employer evidence " + runTag;
        signIn(employerEmail);
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Short job" },
                                         { "category", "Retail assistance" }, { "location", "Praha 2" },
                                         { "paymentType", "fixed" }, { "payment", 300 }, { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        app->online()->signOut();
        app->online()->createAccount("Chat Worker", w, password, "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        const QString workerRid = myRemoteId();
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Hi"));
        QVERIFY(sync());

        signIn(employerEmail);
        const int job = jobIdByTitle(title);
        const int conv = app->messaging()->openConversation(userIdByRemote(workerRid), job);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, body));
        QVERIFY(sync());
        const QString convRid = remoteId("conversations", conv);
        QVERIFY(!convRid.isEmpty());
        auto here = [&] {
            QSqlQuery q = Database::prepared("SELECT COUNT(*) FROM messages WHERE body = :b AND conversation_id = :c");
            q.bindValue(":b", body);
            q.bindValue(":c", conv);
            return (q.exec() && q.next()) ? q.value(0).toInt() : -1;
        };
        app->jobs()->deleteJob(job);
        QCOMPARE(jobIdByTitle(title), 0);
        QCOMPARE(here(), 1);
        QVERIFY(sync());
        QVERIFY(sync());
        const QJsonArray onServer = server("GET", "conversations", "id=eq." + convRid);
        QCOMPARE(onServer.size(), 1);
        QVERIFY(onServer.first().toObject().value("job_id").isNull());
        QCOMPARE(server("GET", "messages", "conversation_id=eq." + convRid).size(), 1);
        QCOMPARE(localIdByRemote("conversations", convRid), conv);
        QCOMPARE(here(), 1);
    }

    // With a general chat between the two as well, the server deleted the
    // job's chat with the job, messages and all (a reported one too). Now it
    // keeps it as a chat about a deleted job (former_job_id), and so does
    // this copy (20261227000000_safety_highs.sql, Migrations v18).
    void deletedJobKeepsItsChatBesideTheGeneralOne()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Two chats " + runTag;
        const QString w = "twochats." + runTag + "@example.com";
        signIn(employerEmail);
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Short job, two chats" },
                                         { "category", "Retail assistance" }, { "location", "Praha 2" },
                                         { "paymentType", "fixed" }, { "payment", 300 }, { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        app->online()->signOut();
        app->online()->createAccount("Two Chats", w, password, "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        const QString workerRid = myRemoteId();
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Hi"));
        QVERIFY(sync());

        signIn(employerEmail);
        const int job = jobIdByTitle(title);
        const QString jobRid = remoteId("jobs", job);
        const int worker = userIdByRemote(workerRid);
        const int about = app->messaging()->openConversation(worker, job);
        const int general = app->messaging()->openConversation(worker, 0);
        QVERIFY(about > 0 && general > 0 && about != general);
        QVERIFY(app->messaging()->sendMessage(about, "About the job " + runTag));
        QVERIFY(app->messaging()->sendMessage(general, "In general " + runTag));
        QVERIFY(sync());
        const QString aboutRid = remoteId("conversations", about);
        QVERIFY(!aboutRid.isEmpty() && !jobRid.isEmpty());

        app->jobs()->deleteJob(job);
        QCOMPARE(jobIdByTitle(title), 0);
        QVERIFY(sync());
        QVERIFY(sync());
        const QJsonArray onServer = server("GET", "conversations", "id=eq." + aboutRid);
        QCOMPARE(onServer.size(), 1);
        QVERIFY(onServer.first().toObject().value("job_id").isNull());
        QCOMPARE(onServer.first().toObject().value("former_job_id").toString(), jobRid);
        QCOMPARE(server("GET", "messages", "conversation_id=eq." + aboutRid).size(), 1);
        QCOMPARE(localIdByRemote("conversations", aboutRid), about);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id = %1 AND job_id IS NULL "
                                       "AND former_job_id = '%2'").arg(about).arg(jobRid)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id = %1").arg(about)), 1);
        // The general chat is still their general chat.
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id = %1 AND job_id IS NULL "
                                       "AND former_job_id IS NULL").arg(general)), 1);
        const int me = app->session()->currentUserId();
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE job_id IS NULL AND former_job_id IS NULL "
                                       "AND ((user_a = %1 AND user_b = %2) OR (user_a = %2 AND user_b = %1))")
                            .arg(me).arg(worker)), 1);
    }

    // A limited account's new name would show in the chats of people under
    // 18 it wrote to: the server refuses it (hint name_locked), the app says
    // why, and the server's name comes back (20261227000000_safety_highs.sql).
    void limitedAccountsNewNameIsRefused()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to limit the account");
        const QString email = "lockedname." + runTag + "@example.com";
        app->online()->signOut();
        app->online()->createAccount("Locked Name", email, password, "worker", QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        const QString rid = myRemoteId();
        QVERIFY(!rid.isEmpty());
        auto decide = [&](const char* decision) {
            server("POST", "rpc/moderation_resolve", {},
                   QJsonObject{ { "p_target_kind", "user" }, { "p_target_id", rid }, { "p_decision", decision } });
        };
        decide("uphold");
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(app->auth()->updateProfile({ { "fullName", "Write me on IG locked_77" } }));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), SafetyService::refusalText(QStringLiteral("name_locked")));
        const QJsonArray details = server("GET", "private_details", "user_id=eq." + rid);
        QCOMPARE(details.size(), 1);
        QCOMPARE(details.first().toObject().value("full_name").toString(), QStringLiteral("Locked Name"));
        QVERIFY(sync());
        QCOMPARE(app->auth()->profile().value("fullName").toString(), QStringLiteral("Locked Name"));
        // Lifted, it can change its name again.
        decide("restore");
        QVERIFY(app->auth()->updateProfile({ { "fullName", "Unlocked Name" } }));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(server("GET", "private_details", "user_id=eq." + rid).first().toObject().value("full_name").toString(),
                 QStringLiteral("Unlocked Name"));
    }

    // While an account is limited, its profile text is held and can't be
    // changed (hint profile_text_locked, 20261228000100_profile_visibility.sql):
    // the app says why and takes the server's profile back at once, instead
    // of a raw error and the refused text staying on screen.
    void limitedAccountsProfileTextIsRefused()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to limit the account");
        const QString email = "lockedtext." + runTag + "@example.com";
        app->online()->signOut();
        app->online()->createAccount("Locked Text", email, password, "worker", QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        const QString rid = myRemoteId();
        QVERIFY(!rid.isEmpty());
        QVERIFY(app->auth()->updateProfile({ { "bio", "Puvodni text" } }));
        QVERIFY(sync());
        server("POST", "rpc/moderation_resolve", {},
               QJsonObject{ { "p_target_kind", "user" }, { "p_target_id", rid }, { "p_decision", "uphold" } });
        QVERIFY(sync());
        QCOMPARE(app->auth()->profile().value("bio").toString(), QString());
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(app->auth()->updateProfile({ { "bio", "Napis mi na IG locked_88" } }));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), SafetyService::refusalText(QStringLiteral("profile_text_locked")));
        QCOMPARE(app->auth()->profile().value("bio").toString(), QString());
        QCOMPARE(app->online()->engine()->pendingChanges(), 0);
        server("POST", "rpc/moderation_resolve", {},
               QJsonObject{ { "p_target_kind", "user" }, { "p_target_id", rid }, { "p_decision", "restore" } });
        QVERIFY(sync());
        QCOMPARE(app->auth()->profile().value("bio").toString(), QStringLiteral("Puvodni text"));
    }

    // A limited employer's job text is read live by its applicants under 18:
    // the server refuses a change to it (hint job_text_locked), the app says
    // why and takes the server's text back (20261227000000_safety_highs.sql).
    void limitedEmployersJobTextIsRefused()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to limit the account");
        const QString boss = "jobtext.boss." + runTag + "@example.com";
        const QString title = "Dog walk " + runTag;
        app->online()->signOut();
        app->online()->createAccount("Job Text Boss", boss, password, "employer", QDate::currentDate().year() - 40);
        QVERIFY(waitForAccount());
        const QString bossRid = myRemoteId();
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Walk the dog" },
                                         { "category", "Pet sitting" }, { "location", "Praha 2" },
                                         { "paymentType", "fixed" }, { "payment", 300 }, { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        app->online()->signOut();
        app->online()->createAccount("Job Text Teen", "jobtext.teen." + runTag + "@example.com", password, "worker",
                                     QDate::currentDate().year() - 16);
        QVERIFY(waitForAccount());
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "Hi"));
        QVERIFY(sync());

        signIn(boss);
        server("POST", "rpc/moderation_resolve", {},
               QJsonObject{ { "p_target_kind", "user" }, { "p_target_id", bossRid }, { "p_decision", "uphold" } });
        const int job = jobIdByTitle(title);
        QVERIFY(job > 0);
        const QString jobRid = remoteId("jobs", job);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        app->jobs()->updateJob(job, { { "title", "Write me on IG x_" + runTag } });
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), SafetyService::refusalText(QStringLiteral("job_text_locked")));
        QCOMPARE(server("GET", "jobs", "id=eq." + jobRid).first().toObject().value("title").toString(), title);
        QCOMPARE(jobIdByTitle(title), job);
        // The pay is refused too (777 123 shown on the job's page reads as
        // part of a phone number), and the server's comes back.
        app->jobs()->updateJob(job, { { "payment", 777123 } });
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 2);
        QCOMPARE(rejected.at(1).first().toString(), SafetyService::refusalText(QStringLiteral("job_text_locked")));
        QCOMPARE(server("GET", "jobs", "id=eq." + jobRid).first().toObject().value("payment").toDouble(), 300.0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id = %1 AND payment = 300").arg(job)), 1);
        // Closing still goes.
        QVERIFY(app->jobs()->setJobStatus(job, "closed"));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 2);
        QCOMPARE(server("GET", "jobs", "id=eq." + jobRid).first().toObject().value("status").toString(),
                 QStringLiteral("closed"));
    }

    // A limited account's comment on a post by someone under 18 is refused by
    // the server with hint restricted; the app says it can't comment there,
    // not that it can't message them (20261227000000_safety_highs.sql).
    void limitedCommentOnAMinorsPostSaysSo()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to limit the account");
        app->online()->signOut();
        app->online()->createAccount("Teen Poster", "teenposter." + runTag + "@example.com", password, "worker",
                                     QDate::currentDate().year() - 16);
        QVERIFY(waitForAccount());
        const int postId = app->posts()->createPost("Teen post " + runTag);
        QVERIFY(postId > 0);
        QVERIFY(sync());
        const QString postRid = remoteId("posts", postId);
        QVERIFY(!postRid.isEmpty());
        app->online()->signOut();
        app->online()->createAccount("Limited Commenter", "limcomm." + runTag + "@example.com", password, "worker",
                                     QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        server("POST", "rpc/moderation_resolve", {},
               QJsonObject{ { "p_target_kind", "user" }, { "p_target_id", myRemoteId() }, { "p_decision", "uphold" } });
        QVERIFY(sync());
        const int theirs = localIdByRemote("posts", postRid);
        QVERIFY(theirs > 0);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(app->posts()->addComment(theirs, "Write me on IG x_" + runTag) > 0);   // not known here
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), SafetyService::refusalText(QStringLiteral("restricted_comment")));
        QCOMPARE(server("GET", "post_comments", "post_id=eq." + postRid).size(), 0);
    }

    // The hidden categories are the worker's own choice, kept with their
    // account: they used to stay on the computer they were chosen on.
    void hiddenCategoriesFollowTheAccount()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the account's other device");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());
        signIn(wandaEmail);
        const QString me = myRemoteId();
        app->settings()->setProhibitedCategories({ "Pet sitting" });
        QVERIFY(sync());
        QJsonObject details = server("GET", "private_details", "user_id=eq." + me).first().toObject();
        QCOMPARE(details.value("hidden_categories").toArray(), QJsonArray({ "Pet sitting" }));

        // Changed on the other device ...
        server("PATCH", "private_details", "user_id=eq." + me,
               { { "hidden_categories", QJsonArray({ "Gardening", "Pet sitting" }) } });
        QVERIFY(sync());
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Gardening", "Pet sitting" }));

        // ... and a computer that has never seen the account gets the list too.
        app->online()->signOut();
        QSettings().remove("safety/prohibited/" + QString::fromLatin1(wandaEmail.toLower().toUtf8().toHex()));
        QFile::remove(QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
                          .filePath("online-" + me + ".db"));
        signIn(wandaEmail);
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Gardening", "Pet sitting" }));
    }

    // A computer upgraded to account-wide hidden lists that started offline
    // took its own list into the account before it had heard from the
    // server. That made the profile look edited here, and with no record yet
    // of the server's values the first sync sent the whole profile, undoing
    // the other device's bio and replacing the account's list.
    void upgradedCopyStartedOfflineKeepsOtherDeviceEdits()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the account's other device");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());
        app->online()->signOut();
        Relay relay;
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const quint16 port = relay.serverPort();
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(port).toUtf8());
        auto make = [this] {
            return new OnlineService(app->session(), [this](const QString& file, bool online) {
                app->switchDatabase(file, online);
            });
        };
        std::unique_ptr<OnlineService> first(make());
        first->signIn(wandaEmail, password);
        QVERIFY(waitForAccount(first.get(), [&] { return !first->working() && first->active(); }));
        const QString me = myRemoteId();
        const int meLocal = app->session()->currentUserId();
        first.reset();
        app->session()->clear();
        // This computer's own list, from before lists went with the account.
        QSettings().setValue("safety/prohibited/" + QString::fromLatin1(wandaEmail.toLower().toUtf8().toHex()),
                             QStringList({ "Gardening", "Pet sitting" }));

        // The copy as the upgrade left it ...
        Database::exec("UPDATE sync_guard SET active = 1");
        Database::exec(QStringLiteral("UPDATE profiles SET hidden_categories = NULL, dirty = 0 WHERE user_id = %1").arg(meLocal));
        Database::exec(QStringLiteral("UPDATE users SET dirty = 0 WHERE id = %1").arg(meLocal));
        Database::exec("DELETE FROM sync_base");
        Database::exec("INSERT OR REPLACE INTO meta(key, value) VALUES('sync_seed_base', '1')");
        Database::exec("DELETE FROM meta WHERE key = 'hidden_categories_merged'");
        Database::exec("UPDATE sync_guard SET active = 0");
        // ... while the other device changed the bio and the hidden list.
        server("PATCH", "profiles", "id=eq." + me, { { "bio", "Bio from the other device" } });
        server("PATCH", "private_details", "user_id=eq." + me,
               { { "hidden_categories", QJsonArray({ "Tutoring" }) } });

        // Next start: the network is down, then comes back.
        relay.stop();
        std::unique_ptr<OnlineService> offline(make());
        qputenv("MW_SUPABASE_URL", realUrl);
        offline->resumeOnStartup();
        QVERIFY(waitUntil([&] { return !offline->working(); }));
        QVERIFY(offline->active());
        QVERIFY(app->session()->loggedIn());
        QVERIFY(relay.listen(QHostAddress::LocalHost, port));
        QSignalSpy synced(offline->engine(), &SyncEngine::synced);
        offline->syncNow();
        QVERIFY(synced.wait(20000));

        QCOMPARE(server("GET", "profiles", "id=eq." + me).first().toObject().value("bio").toString(),
                 QStringLiteral("Bio from the other device"));
        QCOMPARE(server("GET", "private_details", "user_id=eq." + me).first().toObject().value("hidden_categories").toArray(),
                 QJsonArray({ "Tutoring" }));
        offline->signOut();
        relay.stop();

        // Online again in the app: the categories hidden on this computer
        // stay hidden, added to the account's rather than replaced by it
        // (the safer way round for a young worker).
        signIn(wandaEmail);
        QTRY_COMPARE(app->settings()->prohibitedCategories(),
                     QStringList({ "Tutoring", "Gardening", "Pet sitting" }));
        QVERIFY(sync());
        QCOMPARE(server("GET", "private_details", "user_id=eq." + me).first().toObject().value("hidden_categories").toArray(),
                 QJsonArray({ "Tutoring", "Gardening", "Pet sitting" }));
        QCOMPARE(server("GET", "profiles", "id=eq." + me).first().toObject().value("bio").toString(),
                 QStringLiteral("Bio from the other device"));

        // From then on the account's list is the one: a category shown again
        // on the other device is shown here too.
        server("PATCH", "private_details", "user_id=eq." + me,
               { { "hidden_categories", QJsonArray({ "Tutoring" }) } });
        QVERIFY(sync());
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Tutoring" }));
    }

    // The same upgraded computer, started offline, but the worker changes
    // things before it reaches the server: hides one more category and
    // edits their skills. The hidden list went into the account at once,
    // and the first sync sent the whole profile: the other device's bio was
    // undone and its hidden categories dropped.
    void upgradedCopyEditedOfflineKeepsOtherDeviceEdits()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the account's other device");
        QVERIFY(need("refusedDecisionSaysWhatHappened"));
        QVERIFY(!wandaEmail.isEmpty());
        app->online()->signOut();
        Relay relay;
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const quint16 port = relay.serverPort();
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(port).toUtf8());
        auto make = [this] {
            return new OnlineService(app->session(), [this](const QString& file, bool online) {
                app->switchDatabase(file, online);
            });
        };
        std::unique_ptr<OnlineService> first(make());
        first->signIn(wandaEmail, password);
        QVERIFY(waitForAccount(first.get(), [&] { return !first->working() && first->active(); }));
        const QString me = myRemoteId();
        const int meLocal = app->session()->currentUserId();
        first.reset();
        app->session()->clear();
        QSettings().setValue("safety/prohibited/" + QString::fromLatin1(wandaEmail.toLower().toUtf8().toHex()),
                             QStringList({ "Gardening" }));
        Database::exec("UPDATE sync_guard SET active = 1");
        Database::exec(QStringLiteral("UPDATE profiles SET hidden_categories = NULL, dirty = 0 WHERE user_id = %1").arg(meLocal));
        Database::exec(QStringLiteral("UPDATE users SET dirty = 0 WHERE id = %1").arg(meLocal));
        Database::exec("DELETE FROM sync_base");
        Database::exec("INSERT OR REPLACE INTO meta(key, value) VALUES('sync_seed_base', '1')");
        Database::exec("DELETE FROM meta WHERE key = 'hidden_categories_merged'");
        Database::exec("UPDATE sync_guard SET active = 0");
        const QString bio = "Bio B from the other device " + runTag;
        server("PATCH", "profiles", "id=eq." + me, { { "bio", bio } });
        server("PATCH", "private_details", "user_id=eq." + me,
               { { "hidden_categories", QJsonArray({ "Tutoring" }) } });

        relay.stop();
        std::unique_ptr<OnlineService> offline(make());
        qputenv("MW_SUPABASE_URL", realUrl);
        offline->resumeOnStartup();
        QVERIFY(waitUntil([&] { return !offline->working(); }));
        QVERIFY(offline->active());
        // Offline, the worker hides one more category and edits their skills.
        app->settings()->setProhibitedCategories({ "Gardening", "Cleaning" });
        const QString skills = "Skills edited offline " + runTag;
        QVERIFY(app->auth()->updateProfile({ { "skills", skills } }));

        QVERIFY(relay.listen(QHostAddress::LocalHost, port));
        QSignalSpy synced(offline->engine(), &SyncEngine::synced);
        offline->syncNow();
        QVERIFY(synced.wait(20000));
        const QJsonObject profile = server("GET", "profiles", "id=eq." + me).first().toObject();
        const QJsonArray hidden = server("GET", "private_details", "user_id=eq." + me).first().toObject()
                                      .value("hidden_categories").toArray();
        offline->signOut();
        relay.stop();
        QCOMPARE(profile.value("bio").toString(), bio);
        QCOMPARE(profile.value("skills").toString(), skills);
        QCOMPARE(hidden, QJsonArray({ "Tutoring" }));

        // Back online in the app: the account's list and this computer's,
        // with the category hidden offline, are all hidden.
        signIn(wandaEmail);
        QTRY_COMPARE(app->settings()->prohibitedCategories(), QStringList({ "Tutoring", "Gardening", "Cleaning" }));
        QVERIFY(sync());
        QCOMPARE(server("GET", "private_details", "user_id=eq." + me).first().toObject().value("hidden_categories").toArray(),
                 QJsonArray({ "Tutoring", "Gardening", "Cleaning" }));
        QCOMPARE(server("GET", "profiles", "id=eq." + me).first().toObject().value("bio").toString(), bio);
    }

    // The one list a computer kept before 1.0.1 (MicroWork 1.0.0's) never
    // reached the account: it was lost on the worker's first sign-in, and
    // the account was marked as merged with nothing hidden.
    void hiddenCategoriesFromBeforeAccountsReachTheAccount()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the account on the server");
        app->online()->signOut();
        const QString email = "hana." + runTag + "@example.com";
        app->online()->createAccount("Hana Hidden", email, password, "worker", QDate::currentDate().year() - 16);
        QVERIFY(waitForAccount());
        QVERIFY(sync());
        const QString me = myRemoteId();
        app->online()->signOut();
        QSettings().remove("safety/prohibited/" + QString::fromLatin1(email.toLower().toUtf8().toHex()));
        QSettings().setValue("safety/prohibited", QStringList({ "Gardening", "Pet sitting" }));
        QFile::remove(QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
                          .filePath("online-" + me + ".db"));   // a computer new to the account

        signIn(email);
        QTRY_COMPARE(app->settings()->prohibitedCategories(), QStringList({ "Gardening", "Pet sitting" }));
        QVERIFY(!QSettings().contains("safety/prohibited"));
        QVERIFY(sync());
        QCOMPARE(server("GET", "private_details", "user_id=eq." + me).first().toObject().value("hidden_categories").toArray(),
                 QJsonArray({ "Gardening", "Pet sitting" }));
    }

    // An account made in MicroWork 1.0.0 without a server (kept on the
    // computer, carried over to Gigvanta) could not sign in once Gigvanta
    // had a server: the form only asked the server, which has never heard
    // of it, so the account and its work were out of reach.
    void localAccountFromMicroWorkStillSignsIn()
    {
        app->online()->signOut();
        app->online()->leaveOnlineMode();
        const QString email = "upg.local." + runTag + "@example.com";
        QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
        app->auth()->registerUser("Lena Local", email, password, "worker", QDate::currentDate().year() - 17);
        QCOMPARE(registered.count(), 1);
        const int localId = app->session()->currentUserId();
        app->auth()->logout();
        QVERIFY(!app->session()->loggedIn());

        // A wrong password is still refused, with the server's words.
        QSignalSpy failed(app->online(), &OnlineService::signInFailed);
        app->online()->signIn(email, "not the password");
        QTRY_COMPARE_WITH_TIMEOUT(failed.count(), 1, 20000);
        QVERIFY(!app->session()->loggedIn());

        QSignalSpy local(app->online(), &OnlineService::signedInLocally);
        app->online()->signIn(email, password);
        QTRY_COMPARE_WITH_TIMEOUT(local.count(), 1, 20000);
        QCOMPARE(failed.count(), 1);
        QVERIFY(app->session()->loggedIn());
        QCOMPARE(app->session()->currentUserId(), localId);
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));
        QVERIFY(!app->online()->active());
        QVERIFY(!app->online()->working());
        // It is a real account, not the demo: Settings and Home say so.
        QVERIFY(!app->session()->demoAccount());
        app->auth()->logout();
    }

    // A demo account typed into the sign-in form opened through the same
    // fallback and was announced as "kept only on this computer, as it was
    // in MicroWork". It isn't: it has its own button, which the form points to.
    void demoAccountTypedIntoTheFormPointsToItsButton()
    {
        app->online()->signOut();
        QSignalSpy failed(app->online(), &OnlineService::signInFailed);
        QSignalSpy local(app->online(), &OnlineService::signedInLocally);
        app->online()->signIn(" Worker1@demo.cz", "demo1234");
        QTRY_COMPARE_WITH_TIMEOUT(failed.count(), 1, 20000);
        QCOMPARE(local.count(), 0);
        QVERIFY(!app->session()->loggedIn());
        QVERIFY(failed.first().at(0).toString().contains("demo account"));
        QVERIFY(failed.first().at(0).toString().contains("worker1@demo.cz"));
        QVERIFY(!app->online()->working());
        // The demo button still opens it.
        app->auth()->loginAsDemo("worker1");
        QVERIFY(app->session()->loggedIn());
        QVERIFY(app->session()->demoAccount());
        app->auth()->logout();
    }

    // After unblocking someone their posts never came back: the pull only
    // asks for rows changed since last time, and theirs hadn't changed.
    void unblockingBringsTheirPostsBack()
    {
        const QString authorEmail = "author." + runTag + "@example.com";
        const QString blockerEmail = "blocker." + runTag + "@example.com";
        const QString p1 = "Author's first post " + runTag, p2 = "Author's later post " + runTag;
        const QString b0 = "Blocker's first post " + runTag, b1 = "Blocker's later post " + runTag;

        app->online()->signOut();
        app->online()->createAccount("Author Test", authorEmail, password, "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        QVERIFY(app->posts()->createPost(p1) > 0);
        QVERIFY(sync());
        const QString authorRid = myRemoteId();

        app->online()->signOut();
        app->online()->createAccount("Blocker Test", blockerEmail, password, "worker", QDate::currentDate().year() - 18);
        QVERIFY(waitForAccount());
        QVERIFY(postIdByBody(p1) > 0);
        QVERIFY(app->posts()->createPost(b0) > 0);
        QVERIFY(sync());

        signIn(authorEmail);
        QVERIFY(postIdByBody(b0) > 0);

        signIn(blockerEmail);
        QVERIFY(app->safety()->block(userIdByRemote(authorRid)));
        QVERIFY(sync());
        QCOMPARE(postIdByBody(p1), 0);

        // Both copies move on past the hidden posts (the pull re-reads the
        // last few seconds).
        signIn(authorEmail);
        QCOMPARE(postIdByBody(b0), 0);
        QTest::qWait(6000);
        QVERIFY(app->posts()->createPost(p2) > 0);
        QVERIFY(sync());

        signIn(blockerEmail);
        QVERIFY(app->posts()->createPost(b1) > 0);
        QVERIFY(sync());
        QCOMPARE(postIdByBody(p2), 0);

        // Unblocking brings the author's posts back here ...
        QVERIFY(app->safety()->unblock(userIdByRemote(authorRid)));
        QVERIFY(sync());
        QVERIFY(postIdByBody(p1) > 0);
        QVERIFY(postIdByBody(p2) > 0);

        // ... and the blocker's on the author's copy, which can't see blocks.
        signIn(authorEmail);
        QVERIFY(postIdByBody(b0) > 0);
        QVERIFY(postIdByBody(b1) > 0);
    }

    // Being unblocked made this account's devices pull everything again, at
    // once: someone blocking and unblocking it in a loop made them do that
    // on every sync. Now at most every few minutes; the account's own
    // unblocking still brings things back straight away.
    void unblockedByOthersPullsAgainAtMostEveryFewMinutes()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the server");
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(workerEmail);
        QVERIFY(sync());
        const QString me = myRemoteId();
        const int post = postIdByBody("Hello from the online test!");
        QVERIFY(post > 0);
        const QString rid = remoteId("posts", post);
        // Dropped here, unknown to the server: only a full pull brings it back.
        auto drop = [&] {
            Database::exec("UPDATE sync_guard SET active = 1");
            QSqlQuery d = Database::prepared("DELETE FROM posts WHERE remote_id = :r");
            d.bindValue(":r", rid);
            QVERIFY(d.exec());
            Database::exec("UPDATE sync_guard SET active = 0");
        };
        auto stamp = [&](const char* column) {
            QTest::qWait(20);
            server("PATCH", "private_details", "user_id=eq." + me,
                   { { column, QDateTime::currentDateTimeUtc().toString(Qt::ISODateWithMs) } });
        };
        Database::exec("DELETE FROM meta WHERE key = 'full_pull_at'");
        drop();
        QVERIFY(sync());
        QCOMPARE(localIdByRemote("posts", rid), 0);

        stamp("unblocked_by_others_at");          // the first time: right away
        QVERIFY(sync());
        QVERIFY(localIdByRemote("posts", rid) > 0);

        drop();
        stamp("unblocked_by_others_at");          // again soon after: it waits
        QVERIFY(sync());
        QVERIFY(sync());
        QCOMPARE(localIdByRemote("posts", rid), 0);
        Database::exec("UPDATE meta SET value = CAST(value AS INTEGER) - 601 WHERE key = 'full_pull_at'");
        QVERIFY(sync());                          // a few minutes on: done
        QVERIFY(localIdByRemote("posts", rid) > 0);

        drop();
        stamp("unblocked_by_others_at");
        QVERIFY(sync());
        QCOMPARE(localIdByRemote("posts", rid), 0);
        stamp("blocks_changed_at");               // this account unblocked someone
        QVERIFY(sync());
        QVERIFY(localIdByRemote("posts", rid) > 0);
    }

    // 500 or more rows changed in one moment (here 1200 notifications from
    // one statement, as a migration or moderation job writes them) made
    // every page of the pull the same 500 rows: the pull never ended, sign-in
    // stayed on "Signing in..." and only 500 arrived.
    void burstOfChangesIsPulledInFull()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the server");
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(workerEmail);
        QVERIFY(sync());
        const QString me = myRemoteId();
        const QString tag = "Burst " + runTag + " ";
        QJsonArray rows;
        for (int i = 0; i < 1200; ++i)
            rows.append(QJsonObject{ { "user_id", me }, { "kind", "application_status" },
                                     { "title", tag + QString::number(i) }, { "body", "Scale test" } });
        QVERIFY(serverInsertMany("notifications", rows));
        QVERIFY(sync());
        QCOMPARE(localCount("SELECT COUNT(DISTINCT remote_id) FROM notifications WHERE title LIKE '" + tag + "%'"), 1200);
    }

    // "Mark all read" sent one request per notification, a couple of
    // hundred per sync, so with many notifications the other device kept
    // its badge for minutes. Read marks go up a batch at a time: one sync
    // carries them all.
    void markAllReadReachesTheServerInOneSync()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the server");
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(workerEmail);
        QVERIFY(sync());
        const QString me = myRemoteId();
        const QString tag = "Read all " + runTag + " ";
        QJsonArray rows;
        for (int i = 0; i < 700; ++i)
            rows.append(QJsonObject{ { "user_id", me }, { "kind", "application_status" },
                                     { "title", tag + QString::number(i) }, { "body", "Read test" } });
        QVERIFY(serverInsertMany("notifications", rows));
        QVERIFY(sync());
        QCOMPARE(localCount("SELECT COUNT(*) FROM notifications WHERE read = 0 AND title LIKE '" + tag + "%'"), 700);
        // One read on its own too, and one notification gone from the server
        // meanwhile (another device's account clean-up): neither holds up the rest.
        const int one = scalar("SELECT id FROM notifications WHERE title = '" + tag + "0'");
        app->notifications()->markRead(one);
        const QString goneRid = remoteId("notifications", scalar("SELECT id FROM notifications WHERE title = '" + tag + "1'"));
        server("DELETE", "notifications", "id=eq." + goneRid);

        app->notifications()->markAllRead();
        QVERIFY(sync());
        const QJsonArray unread = server("GET", "notifications",
                                         "select=id&read=eq.false&user_id=eq." + me + "&title=like." + tag + "*");
        QCOMPARE(unread.size(), 0);
        QCOMPARE(server("GET", "notifications", "select=id&read=eq.true&user_id=eq." + me + "&title=like." + tag + "*").size(), 699);
        QCOMPARE(app->online()->unsyncedChanges(), 0);
        // Taken as the server has them: nothing to send again.
        QVERIFY(sync());
        QCOMPARE(app->online()->unsyncedChanges(), 0);
    }

    // Every sync re-read the last few seconds before its cursor and counted
    // that as a change, so the whole app reloaded every 20 seconds while
    // nothing changed at all.
    void syncWithoutChangesChangesNothing()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the server");
        QVERIFY(need("burstOfChangesIsPulledInFull"));
        signIn(workerEmail);
        // Anyone's write to what this worker can see (open jobs, posts,
        // profiles) is a change for it too, and others may be using the test
        // server meanwhile. So each round notes what the worker sees on the
        // server before and after, and a round in which that moved is tried
        // again: a round in which it didn't must change nothing.
        const QByteArray token = auth("token?grant_type=password", { { "email", workerEmail }, { "password", password } })
                                     .value("access_token").toString().toUtf8();
        QVERIFY(!token.isEmpty());
        constexpr int kRounds = 10;
        const char* busy = "What the worker sees on the server kept changing: someone else is using it";
        int changes = -1;
        for (int round = 0; round < kRounds && changes < 0; ++round) {
            if (round > 0) QTest::qWait(500);
            const QString seen = serverState(token);
            QVERIFY(sync());
            QSignalSpy changed(app->online()->engine(), &SyncEngine::changed);
            QVERIFY(sync());
            QVERIFY(sync());
            if (serverState(token) == seen) changes = int(changed.count());
            else qInfo("Someone else wrote to what the worker sees: again");
        }
        if (changes < 0) QSKIP(busy);
        QCOMPARE(changes, 0);

        // A real change counts, once.
        const QString tag = "Burst " + runTag + " 7";
        QSqlQuery q("SELECT remote_id FROM notifications WHERE title = '" + tag + "'", Database::db());
        QVERIFY(q.next());
        const QString rid = q.value(0).toString();
        QList<int> counted;
        for (int round = 0; round < kRounds && counted.isEmpty(); ++round) {
            if (round > 0) QTest::qWait(500);
            const bool read = round % 2 == 0;
            // Listening from before the change: the app's own periodic sync
            // may pull it while the test is still looking at the server.
            QSignalSpy changed(app->online()->engine(), &SyncEngine::changed);
            server("PATCH", "notifications", "id=eq." + rid, { { "read", read } });
            const QString seen = serverState(token);
            QVERIFY(sync());
            const int afterOne = int(changed.count());
            QCOMPARE(localCount("SELECT read FROM notifications WHERE remote_id = '" + rid + "'"), read ? 1 : 0);
            QVERIFY(sync());
            if (serverState(token) == seen) counted = { afterOne, int(changed.count()) };
            else qInfo("Someone else wrote to what the worker sees: again");
        }
        if (counted.isEmpty()) QSKIP(busy);
        QCOMPARE(counted, QList<int>({ 1, 1 }));
        // Nor is it read again once the server's clock is past it: the
        // pull keeps how far back the server's rows are complete.
        QSqlQuery settled("SELECT settled FROM sync_state WHERE table_name = 'notifications'", Database::db());
        QVERIFY(settled.next() && !settled.value(0).toString().isEmpty());
        // Two minutes back: a long transaction on the server (a migration,
        // a moderation job) may commit its rows well after it stamped them.
        const qint64 behind = QDateTime::currentSecsSinceEpoch() - SyncEngine::parseTime(settled.value(0).toString());
        QVERIFY2(behind >= 110 && behind < 200, qPrintable(QString::number(behind)));
    }

    // A job whose delete the server refused (work on it has started) is
    // put back by pulling jobs, applications, conversations and messages
    // again from the start. An idle copy knew the server's rows complete up
    // to a recent time and pulled only from there, so the job never came
    // back, although the app said it was back in My jobs.
    void refusedJobDeleteBringsItBack()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the server");
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Comes back " + runTag;
        signIn(employerEmail);
        const int jobId = app->jobs()->createJob({ { "title", title }, { "description", "Stays" },
                                                   { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                   { "paymentType", "fixed" }, { "payment", 400 },
                                                   { "duration", "1 day" } });
        QVERIFY(jobId > 0);
        QVERIFY(sync());
        const QString jobRid = remoteId("jobs", jobId);
        QVERIFY(!jobRid.isEmpty());
        const QString me = myRemoteId();
        // Idle for a while: every pull knows the server's rows up to now.
        const QString now = QDateTime::currentDateTimeUtc().toString(Qt::ISODate);
        for (const char* table : { "jobs", "applications", "conversations", "messages" }) {
            QSqlQuery s = Database::prepared(
                "INSERT INTO sync_state(table_name, cursor, settled) VALUES(:t, :now, :now) "
                "ON CONFLICT(table_name) DO UPDATE SET settled = :now");
            s.bindValue(":t", QString::fromLatin1(table));
            s.bindValue(":now", now);
            QVERIFY(s.exec());
        }

        const QJsonArray other = server("GET", "profiles", "select=id&id=neq." + me + "&limit=1");
        QCOMPARE(other.size(), 1);
        // From here on, any sync may send the delete: one the change asked
        // for, or one already under way.
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        app->jobs()->deleteJob(jobId);
        QCOMPARE(jobIdByTitle(title), 0);
        // Meanwhile it was reviewed: the server won't delete it now. The
        // app runs nothing until the review is in, so no sync sends the
        // delete before it.
        QCOMPARE(serverBeforeTheApp("POST", "reviews", {}, { { "job_id", jobRid },
                                                             { "reviewer_id", other.first().toObject().value("id").toString() },
                                                             { "target_id", me }, { "rating", 5 } }).size(), 1);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QVERIFY(sync());
        QVERIFY2(jobIdByTitle(title) > 0, "job told to be back in My jobs is missing");
        QCOMPARE(localIdByRemote("jobs", jobRid), jobIdByTitle(title));
    }

    // A row the pull couldn't store the first time it read it was taken as
    // seen: stored by a later pull, it didn't count as a change, so the app
    // didn't show it until something else changed.
    void rowStoredOnASecondTryCountsAsAChange()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the server");
        QVERIFY(need("employerAcceptsAndMessages"));
        signIn(employerEmail);
        const QString employerRid = myRemoteId();
        signIn(workerEmail);
        QVERIFY(sync());
        QSqlQuery c("SELECT c.remote_id FROM conversations c JOIN users u ON u.id IN (c.user_a, c.user_b) "
                    "WHERE c.remote_id IS NOT NULL AND u.remote_id = '" + employerRid + "' LIMIT 1", Database::db());
        QVERIFY(c.next());
        const QString body = "Second try " + runTag;
        QCOMPARE(server("POST", "messages", {}, { { "conversation_id", c.value(0).toString() },
                                                  { "sender_id", employerRid }, { "body", body } }).size(), 1);
        // The first time it can't be stored here.
        QVERIFY(run("CREATE TEMP TRIGGER refuse_once BEFORE INSERT ON messages WHEN NEW.body = '"
                               + body + "' BEGIN SELECT RAISE(ABORT, 'not now'); END"));
        QTest::ignoreMessage(QtWarningMsg, QRegularExpression("could not store messages"));
        QVERIFY(sync());
        QCOMPARE(localCount("SELECT COUNT(*) FROM messages WHERE body = '" + body + "'"), 0);
        QVERIFY(run("DROP TRIGGER refuse_once"));
        QVERIFY(run("UPDATE sync_state SET settled = NULL WHERE table_name = 'messages'"));

        QSignalSpy changed(app->online()->engine(), &SyncEngine::changed);
        QVERIFY(sync());
        QCOMPARE(localCount("SELECT COUNT(*) FROM messages WHERE body = '" + body + "'"), 1);
        QCOMPARE(changed.count(), 1);
    }

    // A job saved by an earlier version with Schedule details over the
    // server's 100 characters, and not sent yet, was refused on the first
    // sync and deleted with everything typed. It now stays here, unsent,
    // and the employer is told once what to shorten; an edit of a published
    // job that is too long stays too, instead of being undone.
    void tooLongJobFromAnEarlierVersionIsKept()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Long schedule " + runTag;
        const QString tooLong(150, QLatin1Char('x'));
        signIn(employerEmail);
        const int jobId = app->jobs()->createJob({ { "title", title }, { "description", "Typed before" },
                                                   { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                   { "paymentType", "fixed" }, { "payment", 300 },
                                                   { "duration", "1 day" } });
        QVERIFY(jobId > 0);
        QVERIFY(run(QStringLiteral("UPDATE jobs SET duration = '%1' WHERE id = %2").arg(tooLong).arg(jobId)));
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(jobIdByTitle(title), jobId);
        QVERIFY(remoteId("jobs", jobId).isEmpty());
        QCOMPARE(server("GET", "jobs", "select=id&title=eq." + QUrl::toPercentEncoding(title)).size(), 0);
        QCOMPARE(rejected.count(), 1);
        QVERIFY(rejected.first().at(0).toString().contains(title));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);   // once is enough
        QCOMPARE(jobIdByTitle(title), jobId);

        app->jobs()->updateJob(jobId, { { "duration", "Saturday morning" } });
        QVERIFY(sync());
        const QString rid = remoteId("jobs", jobId);
        QVERIFY(!rid.isEmpty());
        QCOMPARE(rejected.count(), 1);

        // An edit made too long the same way: kept, not undone.
        QVERIFY(run(QStringLiteral("UPDATE jobs SET duration = '%1' WHERE id = %2").arg(tooLong).arg(jobId)));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 2);
        QCOMPARE(localCount(QStringLiteral("SELECT LENGTH(duration) FROM jobs WHERE id = %1").arg(jobId)), 150);
        QCOMPARE(server("GET", "jobs", "select=duration&id=eq." + rid).first().toObject().value("duration").toString(),
                 QStringLiteral("Saturday morning"));
        app->jobs()->updateJob(jobId, { { "duration", "Sunday" } });
        QVERIFY(sync());
        QCOMPARE(server("GET", "jobs", "select=duration&id=eq." + rid).first().toObject().value("duration").toString(),
                 QStringLiteral("Sunday"));
        QCOMPARE(rejected.count(), 2);
    }

    // Two windows on one profile both sent the same new post (or job) and
    // the server stored it twice.
    void twoWindowsSendANewRowOnce()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(workerEmail);
        QVERIFY(sync());
        SyncEngine other(app->online()->client());   // the second window
        other.setLocalUserId(app->session()->currentUserId());
        const QString body = "Two windows " + runTag;
        const int post = app->posts()->createPost(body);
        QVERIFY(post > 0);
        QSignalSpy firstDone(app->online()->engine(), &SyncEngine::synced);
        QSignalSpy otherDone(&other, &SyncEngine::synced);
        QVERIFY(waitUntil([this] { return !app->online()->engine()->busy(); }));
        app->online()->engine()->sync();
        other.sync();
        QVERIFY(firstDone.count() > 0 || firstDone.wait(20000));
        QVERIFY(otherDone.count() > 0 || otherDone.wait(20000));
        QCOMPARE(server("GET", "posts", "select=id&body=eq." + QUrl::toPercentEncoding(body)).size(), 1);
        QCOMPARE(localCount("SELECT COUNT(*) FROM posts WHERE body = '" + body + "'"), 1);
        QVERIFY(!remoteId("posts", post).isEmpty());
        QCOMPARE(app->online()->unsyncedChanges(), 0);
    }

    // Signing out drops nothing, but changes that haven't reached the server
    // only go once this account signs in here again, online: the app counts
    // them so Sign out can warn first.
    void unsyncedChangesAreCounted()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        signIn(workerEmail);
        QVERIFY(sync());
        QCOMPARE(app->online()->unsyncedChanges(), 0);
        QVERIFY(app->posts()->createPost("Not sent yet " + runTag) > 0);
        QVERIFY(app->online()->unsyncedChanges() > 0);
        QVERIFY(sync());
        QCOMPARE(app->online()->unsyncedChanges(), 0);
    }

    // Started while the server was unreachable, the app opened the cached copy
    // but never resumed the session: it stayed "Offline" and changes made
    // meanwhile were only pushed after a restart.
    void startedOfflineResyncsWhenTheNetworkIsBack()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        app->online()->signOut();
        Relay relay;
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const quint16 port = relay.serverPort();
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(port).toUtf8());
        auto make = [this] {
            return new OnlineService(app->session(), [this](const QString& file, bool online) {
                app->switchDatabase(file, online);
            });
        };

        // Sign in through the relay, as on a normal day ...
        std::unique_ptr<OnlineService> first(make());
        first->signIn(workerEmail, password);
        QVERIFY(waitForAccount(first.get(), [&] { return !first->working() && first->active(); }));
        first.reset();   // ... and quit (the session stays saved).

        // Next start: the network is down.
        relay.stop();
        std::unique_ptr<OnlineService> offline(make());
        qputenv("MW_SUPABASE_URL", realUrl);
        offline->resumeOnStartup();
        QVERIFY(waitUntil([&] { return !offline->working(); }));
        QVERIFY(offline->active());
        QVERIFY(app->session()->loggedIn());
        QVERIFY(offline->status().startsWith("Offline"));
        const int postId = app->posts()->createPost("Written offline " + runTag);
        QVERIFY(postId > 0);
        offline->syncNow();                       // still down: nothing to do yet
        QTest::qWait(500);
        QVERIFY(remoteId("posts", postId).isEmpty());

        // The network comes back: Sync now (or the periodic sync) resumes the
        // session and pushes the post.
        QVERIFY(relay.listen(QHostAddress::LocalHost, port));
        QSignalSpy synced(offline->engine(), &SyncEngine::synced);
        offline->syncNow();
        QVERIFY(synced.wait(20000));
        QVERIFY(!remoteId("posts", postId).isEmpty());
        QVERIFY(!offline->status().startsWith("Offline"));
        offline->signOut();
        relay.stop();
    }
    // The server saved a new message (or post) but the answer never came
    // back (a timeout, the app killed): the next sync sent it again and it
    // was stored, and shown, two or three times.
    void unansweredSendIsNotStoredTwice()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("workerSeesJobsAndApplies"));
        app->online()->signOut();
        Relay relay;
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(relay.serverPort()).toUtf8());
        std::unique_ptr<OnlineService> svc(new OnlineService(app->session(), [this](const QString& file, bool online) {
            app->switchDatabase(file, online);
        }));
        qputenv("MW_SUPABASE_URL", realUrl);
        svc->signIn(workerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));

        const QString body = "Answer lost " + runTag;
        relay.failure = Relay::Failure::DropReply;
        relay.failMatching = { "POST /rest/v1/posts" };
        const int post = app->posts()->createPost(body);
        QVERIFY(post > 0);
        QSignalSpy failed(svc->engine(), &SyncEngine::failed);
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        svc->syncNow();
        QVERIFY(failed.count() > 0 || failed.wait(30000));
        QVERIFY(relay.failed > 0);
        QCOMPARE(server("GET", "posts", "select=id&body=eq." + QUrl::toPercentEncoding(body)).size(), 1);
        QVERIFY(remoteId("posts", post).isEmpty());   // it never heard back

        relay.failMatching.clear();
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        QSignalSpy synced(svc->engine(), &SyncEngine::synced);
        svc->syncNow();
        QVERIFY(synced.wait(20000));
        QCOMPARE(server("GET", "posts", "select=id&body=eq." + QUrl::toPercentEncoding(body)).size(), 1);
        QCOMPARE(localCount("SELECT COUNT(*) FROM posts WHERE body = '" + body + "'"), 1);
        QVERIFY(!remoteId("posts", post).isEmpty());
        svc->signOut();
        relay.stop();
    }

    // A new job the server stored, but whose answer never came back, deleted
    // meanwhile (the website, another device, a moderator). Sent again under
    // the same id, it is refused (a deleted job's id is never a job's again,
    // 20261227000000_safety_highs.sql): it goes here too, saying it was
    // deleted, and nothing comes back on the server.
    void unansweredJobDeletedMeanwhileGoesHereToo()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read and delete the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        app->online()->signOut();
        Relay relay;
        relay.target = QUrl(qEnvironmentVariable("MW_SUPABASE_URL"));
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(relay.serverPort()).toUtf8());
        std::unique_ptr<OnlineService> svc(new OnlineService(app->session(), [this](const QString& file, bool online) {
            app->switchDatabase(file, online);
        }));
        qputenv("MW_SUPABASE_URL", realUrl);
        svc->signIn(employerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));

        const QString title = "Lost answer " + runTag;
        relay.failure = Relay::Failure::DropReply;
        relay.failMatching = { "POST /rest/v1/jobs" };
        const int job = app->jobs()->createJob({ { "title", title }, { "description", "Hand out flyers" },
                                                 { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                 { "paymentType", "fixed" }, { "payment", 400 },
                                                 { "duration", "Sunday morning" } });
        QVERIFY(job > 0);
        QSignalSpy failed(svc->engine(), &SyncEngine::failed);
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        svc->syncNow();
        QVERIFY(failed.count() > 0 || failed.wait(30000));
        QVERIFY(relay.failed > 0);
        const QJsonArray stored = server("GET", "jobs", "select=id&title=eq." + QUrl::toPercentEncoding(title));
        QCOMPARE(stored.size(), 1);
        QVERIFY(remoteId("jobs", job).isEmpty());   // it never heard back
        const QString rid = stored.first().toObject().value("id").toString();
        server("DELETE", "jobs", "id=eq." + rid);

        relay.failMatching.clear();
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        QSignalSpy rejected(svc->engine(), &SyncEngine::rejected);
        QSignalSpy synced(svc->engine(), &SyncEngine::synced);
        svc->syncNow();
        QVERIFY(synced.wait(20000));
        QVERIFY(server("GET", "jobs", "id=eq." + rid).isEmpty());
        QCOMPARE(jobIdByTitle(title), 0);
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(),
                 QStringLiteral("\"%1\" was deleted on another device, so your changes to it weren't saved.").arg(title));
        svc->signOut();
        relay.stop();
    }

    // Signing out while a new post was on its way: the server stored it, but
    // its reply was dropped with the session (it must not reach the next
    // copy), so the post still looks unsent here. Sent again at the next
    // sign-in, it must find the row the server already has, not store a
    // second one.
    void signingOutDuringASendDoesNotStoreItTwice()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("workerSeesJobsAndApplies"));
        app->online()->signOut();
        Relay relay;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        svc->signIn(workerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));

        const QString body = "Sent while signing out " + runTag;
        const auto onServer = [&] {
            return server("GET", "posts", "select=id&body=eq." + QUrl::toPercentEncoding(body)).size();
        };
        relay.delayMatching = { "POST /rest/v1/posts" };
        relay.delayMs = 2000;
        const int post = app->posts()->createPost(body);
        QVERIFY(post > 0);
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        svc->syncNow();
        QVERIFY(waitUntil([&] { return relay.delayed > 0; }));
        svc->signOut();
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));
        QVERIFY(waitUntil([&] { return onServer() == 1; }));   // stored, unheard
        QCOMPARE(localCount("SELECT COUNT(*) FROM posts WHERE body = '" + body + "'"), 0);   // not in the demo data

        relay.delayMatching.clear();
        svc->signIn(workerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        QSignalSpy synced(svc->engine(), &SyncEngine::synced);
        svc->syncNow();
        QVERIFY(synced.wait(20000));
        QCOMPARE(onServer(), 1);
        QCOMPARE(localCount("SELECT COUNT(*) FROM posts WHERE body = '" + body + "'"), 1);
        QVERIFY(!remoteId("posts", post).isEmpty());
        svc->signOut();
        relay.stop();
    }

    // A sync still on its way when the account signed out wrote that
    // account's server rows (and its sync cursors) into whichever copy was
    // open when the replies came: the demo data, or the next account's copy.
    void signingOutDropsTheSyncStillOnItsWay()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        app->online()->signOut();
        Relay relay;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        svc->signIn(workerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));

        // The first page of a pull of every job: late, but the pages after
        // it are not, so a first sync takes as long here whatever the
        // server holds.
        relay.delayMatching = { "GET /rest/v1/jobs?select=*&updated_at=gt." };
        relay.delayMs = 3000;
        QVERIFY(!Database::exec("DELETE FROM sync_state WHERE table_name = 'jobs'").lastError().isValid());
        svc->syncNow();
        QVERIFY(waitUntil([&] { return relay.delayed > 0; }));
        QSignalSpy synced(svc->engine(), &SyncEngine::synced);
        QSignalSpy failed(svc->engine(), &SyncEngine::failed);
        svc->signOut();
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));
        QVERIFY(!svc->engine()->busy());
        QCOMPARE(scalar("SELECT COUNT(*) FROM jobs WHERE remote_id IS NOT NULL"), 0);

        QTest::qWait(relay.delayMs + 1500);   // the old reply arrives
        QCOMPARE(scalar("SELECT COUNT(*) FROM jobs WHERE remote_id IS NOT NULL"), 0);
        QCOMPARE(scalar("SELECT COUNT(*) FROM users WHERE remote_id IS NOT NULL"), 0);
        QCOMPARE(scalar("SELECT COUNT(*) FROM sync_state"), 0);
        QCOMPARE(synced.count() + failed.count(), 0);

        // Signing straight into another (new) account: its first sync is its
        // own, and the account opens with its own name and role, not those
        // of the placeholder the previous account's late run found.
        relay.delayed = 0;
        svc->signIn(workerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        QVERIFY(!Database::exec("DELETE FROM sync_state WHERE table_name = 'jobs'").lastError().isValid());
        svc->syncNow();
        QVERIFY(waitUntil([&] { return relay.delayed > 0; }));
        svc->signOut();
        const QString email = "m_switch." + runTag + "@example.com";
        QSignalSpy signedIn(svc.get(), &OnlineService::signedIn);
        svc->createAccount("M Switch Employer", email, password, "employer", QDate::currentDate().year() - 31);
        QVERIFY(waitForAccount(svc.get(), [&] { return signedIn.count() == 1; }));
        QCOMPARE(app->session()->currentUserName(), QStringLiteral("M Switch Employer"));
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("employer"));
        QTest::qWait(relay.delayMs);   // the worker's late jobs reply
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("employer"));
        svc->signOut();
        relay.stop();
    }

    // Choosing a demo account while an online sign-in was still on its way:
    // the sign-in finished afterwards and opened the online copy under the
    // demo account.
    void demoAccountCancelsASignInOnItsWay()
    {
        app->online()->signOut();
        Relay relay;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        relay.delayMatching = { "grant_type=password" };
        relay.delayMs = 1500;
        svc->signIn(workerEmail, password);
        QVERIFY(waitUntil([&] { return relay.delayed > 0; }));
        svc->leaveOnlineMode();   // what choosing a demo account does
        QVERIFY(!svc->working());
        QTest::qWait(relay.delayMs + 1500);
        QVERIFY(!svc->active());
        QVERIFY(!svc->working());
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));
        QVERIFY(QSettings().value("online/refreshToken").toString().isEmpty());
        relay.stop();
    }

    // When the first sync after signing in failed, the account opened as a
    // "worker" named after the email address, and stayed that way after
    // later syncs brought the real profile.
    void accountOpensOnlyWithItsOwnProfile()
    {
        app->online()->signOut();
        Relay relay;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        const QString email = "m_slow." + runTag + "@example.com";
        int status = 0;
        auth("signup", { { "email", email }, { "password", password },
                         { "data", QJsonObject{ { "full_name", "M Slow Employer" }, { "role", "employer" },
                                                             { "birth_year", QDate::currentDate().year() - 41 } } } },
             {}, &status);
        QCOMPARE(status, 200);

        // The profile can't be fetched: the account doesn't open half-made.
        relay.failMatching = { "GET /rest/v1/profiles?select=*" };
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        svc->signIn(email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }, 30000));
        QCOMPARE(failed.count(), 1);
        QVERIFY(!svc->active());
        QVERIFY(!app->session()->loggedIn());
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));

        // Once it can, it opens as the employer it is.
        relay.failMatching.clear();
        svc->signIn(email, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QCOMPARE(app->session()->currentUserName(), QStringLiteral("M Slow Employer"));
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("employer"));

        // A copy that has the profile opens from it when the network is
        // slow, and a later sync brings what changed on another device.
        svc->signOut();
        relay.failMatching = { "GET /rest/v1/profiles?select=*" };
        svc->signIn(email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }, 30000));
        QVERIFY(svc->active());
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("employer"));
        relay.failMatching.clear();
        if (haveServiceKey()) {
            const QString uid = remoteId("users", app->session()->currentUserId());
            server("PATCH", "private_details", "user_id=eq." + uid, { { "full_name", "M Renamed Employer" } });
            QSignalSpy synced(svc->engine(), &SyncEngine::synced);
            QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
            svc->syncNow();
            QVERIFY(synced.wait(20000));
            QCOMPARE(app->session()->currentUserName(), QStringLiteral("M Renamed Employer"));
        }
        svc->signOut();
        relay.stop();
    }

    // Quit (or killed) while the first sign-in was still loading the
    // account, then started offline: the copy held only the placeholder made
    // for the sign-in, and the account opened as a "worker" named after the
    // email address, even for an employer.
    void neverLoadedCopyDoesNotOpenOffline()
    {
        app->online()->signOut();
        const QString email = "m_unloaded." + runTag + "@example.com";
        int status = 0;
        auth("signup", { { "email", email }, { "password", password },
                         { "data", QJsonObject{ { "full_name", "M Unloaded Employer" }, { "role", "employer" },
                                                             { "birth_year", QDate::currentDate().year() - 41 } } } },
             {}, &status);
        QCOMPARE(status, 200);

        Relay relay;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        const quint16 port = relay.serverPort();
        relay.delayMatching = { "GET /rest/v1/profiles?select=*" };
        relay.delayMs = 30000;
        svc->signIn(email, password);
        QVERIFY(waitUntil([&] { return relay.delayed > 0; }, 30000));
        QVERIFY(svc->working());
        QVERIFY(!app->session()->loggedIn());
        svc.reset();   // the app is closed while it still says "Signing in..."
        relay.stop();

        // Next start: the network is down.
        const QByteArray realUrl = qgetenv("MW_SUPABASE_URL");
        qputenv("MW_SUPABASE_URL", QStringLiteral("http://127.0.0.1:%1").arg(port).toUtf8());
        std::unique_ptr<OnlineService> offline(new OnlineService(app->session(), [this](const QString& file, bool online) {
            app->switchDatabase(file, online);
        }));
        qputenv("MW_SUPABASE_URL", realUrl);
        QSignalSpy failed(offline.get(), &OnlineService::signInFailed);
        offline->resumeOnStartup();
        QVERIFY(waitUntil([&] { return !offline->working(); }));
        QVERIFY(!offline->active());
        QVERIFY(!app->session()->loggedIn());
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));
        QCOMPARE(failed.count(), 1);
        const QString message = failed.first().at(0).toString();
        QVERIFY2(message.contains("internet"), qPrintable(message));
        // Nothing is left to open the placeholder on a later start either.
        QVERIFY(QSettings().value("online/refreshToken").toString().isEmpty());
        QVERIFY(QSettings().value("online/userId").toString().isEmpty());
    }

    // Choosing a demo account while the saved online session is still being
    // resumed at startup signs that account out on this computer, as choosing
    // a demo account does once it is open: it doesn't open afterwards, or on
    // the next start.
    void demoAccountCancelsAResumeOnItsWay()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        app->online()->signOut();
        Relay relay;
        auto first = serviceThrough(relay);
        QVERIFY(first);
        first->signIn(workerEmail, password);
        QVERIFY(waitForAccount(first.get(), [&] { return !first->working() && first->active(); }));
        QVERIFY(waitUntil([&] { return !first->engine()->busy(); }));
        first.reset();   // quit; the session stays saved
        QVERIFY(!QSettings().value("online/refreshToken").toString().isEmpty());

        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        relay.delayMatching = { "grant_type=refresh_token" };
        relay.delayMs = 1500;
        svc->resumeOnStartup();
        QVERIFY(waitUntil([&] { return relay.delayed > 0; }));
        QVERIFY(svc->working());
        svc->leaveOnlineMode();   // what choosing a demo account does
        QVERIFY(!svc->working());
        QTest::qWait(relay.delayMs + 1500);
        QVERIFY(!svc->active());
        QCOMPARE(Database::instance().fileName(), QString::fromLatin1(Database::kDemoFile));
        QVERIFY(QSettings().value("online/refreshToken").toString().isEmpty());
        QVERIFY(QSettings().value("online/userId").toString().isEmpty());
        relay.stop();
    }

    // Sign out here ended the session on every computer: the logout had no
    // scope, which the server takes as all of the person's sessions.
    void signingOutHereKeepsOtherDevicesSignedIn()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        const QJsonObject other = auth("token?grant_type=password", { { "email", workerEmail }, { "password", password } });
        const QString otherRefresh = other.value("refresh_token").toString();
        QVERIFY(!otherRefresh.isEmpty());
        signIn(workerEmail);
        app->online()->signOut();
        QTest::qWait(500);   // the logout reaches the server
        int status = 0;
        auth("token?grant_type=refresh_token", { { "refresh_token", otherRefresh } }, {}, &status);
        QCOMPARE(status, 200);
    }

    // When the session ended elsewhere (password changed, signed out
    // everywhere), the app dropped to the Sign in page without a word.
    void sessionEndedElsewhereSaysSo()
    {
        QVERIFY(need("workerSeesJobsAndApplies"));
        app->online()->signOut();
        Relay relay;
        // Tokens that need refreshing almost at once.
        relay.rewriteReplies = { { "\"expires_in\":3600", "\"expires_in\":  61" } };
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        svc->signIn(workerEmail, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        QVERIFY(app->posts()->createPost("Written before the session ended " + runTag) > 0);

        // Another device signs out of every session.
        const QJsonObject other = auth("token?grant_type=password", { { "email", workerEmail }, { "password", password } });
        int status = 0;
        auth("logout?scope=global", {}, other.value("access_token").toString().toUtf8(), &status);
        QCOMPARE(status, 204);

        QSignalSpy rejected(svc.get(), &OnlineService::rejected);
        QTest::qWait(1200);
        svc->syncNow();
        QVERIFY(waitUntil([&] { return !svc->active(); }));
        QCOMPARE(rejected.count(), 1);
        const QString message = rejected.first().at(0).toString();
        QVERIFY2(message.contains("session ended"), qPrintable(message));
        QVERIFY2(message.contains("not synced"), qPrintable(message));
        relay.stop();
    }

    // Any adult account could open a private chat with a 15-year-old. The
    // server refuses it (the copy can't know other people's ages), and the
    // app says why and takes the empty chat back. Once the young person
    // applies to the adult's job, the chat about it works, and both sides'
    // copies know it is between someone under 18 and an adult.
    void adultsCantStartAChatWithSomeoneUnder18()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Young chat " + runTag;
        signIn(employerEmail);
        QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Leaflets" },
                                         { "category", "Retail assistance" }, { "location", "Praha 2" },
                                         { "paymentType", "fixed" }, { "payment", 300 }, { "duration", "1 day" } }) > 0);
        QVERIFY(sync());
        const QString kidEmail = "young." + runTag + "@example.com";
        app->online()->signOut();
        app->online()->createAccount("Young Tester", kidEmail, password, "worker", QDate::currentDate().year() - 16);
        QVERIFY(waitForAccount());
        const QString kidRid = myRemoteId();
        QVERIFY(sync());

        signIn(employerEmail);
        QVERIFY(sync());
        // The young person's profile isn't shown to an employer they have
        // nothing to do with (20261228000100_profile_visibility.sql), so the
        // copy doesn't have them. One kept from before is refused all the same.
        QCOMPARE(userIdByRemote(kidRid), 0);
        const int kid = standIn(kidRid, "Young Tester");
        QVERIFY(kid > 0);
        const int general = app->messaging()->openConversation(kid, 0);
        QVERIFY(general > 0);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QVERIFY2(rejected.first().at(0).toString().contains(SafetyService::refusalText(QStringLiteral("unavailable"))),
                 qPrintable(rejected.first().at(0).toString()));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id = %1").arg(general)), 0);

        signIn(kidEmail);
        QVERIFY(sync());
        QVERIFY(app->applications()->apply(jobIdByTitle(title), "I can do it"));
        QVERIFY(sync());
        signIn(employerEmail);
        QVERIFY(sync());
        const int conv = app->messaging()->openConversation(userIdByRemote(kidRid), jobIdByTitle(title));
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, "Thanks for applying " + runTag));
        rejected.clear();
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);
        QVERIFY(!remoteId("conversations", conv).isEmpty());
        QCOMPARE(app->messaging()->safetyNote(conv), QStringLiteral("otherIsMinor"));
        const QString convRid = remoteId("conversations", conv);

        signIn(kidEmail);
        QVERIFY(sync());
        QCOMPARE(app->messaging()->safetyNote(localIdByRemote("conversations", convRid)), QStringLiteral("youAreMinor"));
    }

    // The server limits how fast an account sends. Messages written offline
    // past that limit weren't lost or refused: they stay, unsent, said once,
    // and go when the limit allows (here an operator resets it rather than
    // the test waiting a minute).
    void aBacklogOverTheRateLimitIsSentLater()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to reset the rate limit as an operator");
        const QString listener = "listener." + runTag + "@example.com";
        app->online()->signOut();
        app->online()->createAccount("Lisa Listener", listener, password, "worker", QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        const QString listenerRid = myRemoteId();
        QVERIFY(sync());
        app->online()->signOut();
        app->online()->createAccount("Chatty Writer", "chatty." + runTag + "@example.com", password, "worker",
                                     QDate::currentDate().year() - 30);
        QVERIFY(waitForAccount());
        const QString me = myRemoteId();
        QVERIFY(sync());
        const int conv = app->messaging()->openConversation(userIdByRemote(listenerRid), 0);
        QVERIFY(conv > 0);
        for (int i = 0; i < 20; ++i) QVERIFY(app->messaging()->sendMessage(conv, QStringLiteral("Backlog %1").arg(i)));

        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        const QString convRid = remoteId("conversations", conv);
        QVERIFY(!convRid.isEmpty());
        QCOMPARE(server("GET", "messages", "select=id&conversation_id=eq." + convRid).size(), 15);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id = %1").arg(conv)), 20);
        QCOMPARE(app->online()->unsyncedChanges(), 5);
        QCOMPARE(rejected.count(), 1);
        QVERIFY2(rejected.first().at(0).toString().contains("a lot"), qPrintable(rejected.first().at(0).toString()));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);   // said once
        QCOMPARE(app->online()->unsyncedChanges(), 5);

        server("POST", "rpc/moderation_reset_rate_limits", {}, QJsonObject{ { "p_user", me } });
        QVERIFY(sync());
        QCOMPARE(server("GET", "messages", "select=id&conversation_id=eq." + convRid).size(), 20);
        QCOMPARE(app->online()->unsyncedChanges(), 0);
        QCOMPARE(rejected.count(), 1);
    }

    // Online the copy can't know other people's ages: an adult could open an
    // empty chat with a 15-year-old, type into it, and see the chat and the
    // text vanish at the next sync. The app now asks the server first.
    void theAppAsksBeforeOpeningAChatWithSomeone()
    {
        QVERIFY(need("adultsCantStartAChatWithSomeoneUnder18"));
        app->online()->signOut();
        app->online()->createAccount("Other Young", "young2." + runTag + "@example.com", password, "worker",
                                     QDate::currentDate().year() - 16);
        QVERIFY(waitForAccount());
        const QString kidRid = myRemoteId();
        QVERIFY(sync());

        signIn(employerEmail);
        QVERIFY(sync());
        // Not shown to this employer (see above): a copy that still has them
        // is told the person isn't available, as for an account that doesn't exist.
        QCOMPARE(userIdByRemote(kidRid), 0);
        const int kid = standIn(kidRid, "Other Young");
        QVERIFY(kid > 0);
        QSignalSpy checked(app->online(), &OnlineService::contactChecked);
        app->online()->checkContact(kid);
        QVERIFY(waitUntil([&] { return checked.count() == 1; }));
        QCOMPARE(checked.first().at(0).toInt(), kid);
        QCOMPARE(checked.first().at(1).toString(), SafetyService::refusalText(QStringLiteral("unavailable")));

        // Someone who applied to one of the employer's jobs: fine.
        const int applied = scalar(QStringLiteral("SELECT a.worker_id FROM applications a JOIN jobs j ON j.id = a.job_id "
                                                  "WHERE j.title = '%1'").arg("Young chat " + runTag));
        QVERIFY(applied > 0);
        app->online()->checkContact(applied);
        QVERIFY(waitUntil([&] { return checked.count() == 2; }));
        QCOMPARE(checked.last().at(0).toInt(), applied);
        QCOMPARE(checked.last().at(1).toString(), QString());
    }

    // The server counts every check (it says whether someone is under 18).
    // Over the limit the app says so, rather than opening the chat or
    // showing the server's error.
    void tooManyContactChecksSaySoInsteadOfOpeningTheChat()
    {
        QVERIFY(need("theAppAsksBeforeOpeningAChatWithSomeone"));
        QVERIFY(!freshAccount("checks", 30).isEmpty());
        QVERIFY(sync());
        const int other = scalar(QStringLiteral("SELECT id FROM users WHERE remote_id IS NOT NULL AND remote_id <> '%1' "
                                                "ORDER BY id LIMIT 1").arg(myRemoteId()));
        QVERIFY(other > 0);
        QSignalSpy checked(app->online(), &OnlineService::contactChecked);
        QString last;   // until the limit's answer (the person may be under 18: a refusal of its own)
        for (int i = 0; i < 12 && !last.contains("short time"); ++i) {
            app->online()->checkContact(other);
            QVERIFY(waitUntil([&] { return checked.count() == i + 1; }));
            last = checked.last().at(1).toString();
        }
        // A new account: ten an hour.
        QCOMPARE(checked.count(), 11);
        QVERIFY2(last.contains("short time"), qPrintable(last));

        // A chat that already exists here still opens: the limit is about
        // starting new ones. A job's chat with them doesn't: the profile's
        // Message opens a new chat without a job, which the limit stops.
        const int me = app->session()->currentUserId();
        const int job = scalar(QStringLiteral("SELECT id FROM jobs ORDER BY id LIMIT 1"));
        QVERIFY(job > 0);
        QVERIFY(!Database::exec(QStringLiteral("INSERT INTO conversations(user_a, user_b, job_id, last_message_at) "
                                               "VALUES(%1, %2, %3, 0)").arg(qMin(me, other)).arg(qMax(me, other)).arg(job))
                     .lastError().isValid());
        app->online()->checkContact(other);
        QVERIFY(waitUntil([&] { return checked.count() == 12; }));
        const QString withJobChat = checked.last().at(1).toString();
        Database::exec(QStringLiteral("DELETE FROM conversations WHERE job_id = %1 AND remote_id IS NULL").arg(job));
        QVERIFY2(withJobChat.contains("short time"), qPrintable(withJobChat));
        QVERIFY(app->messaging()->openConversation(other, 0) > 0);
        app->online()->checkContact(other);
        QVERIFY(waitUntil([&] { return checked.count() == 13; }));
        QCOMPARE(checked.last().at(1).toString(), QString());
    }

    // ---- The account's own settings (Settings > Online account) ----------------

    void changingThePasswordOnline()
    {
        const QString email = freshAccount("password");
        QVERIFY(!email.isEmpty());
        // Another computer of the same person.
        const QJsonObject other = auth("token?grant_type=password", { { "email", email }, { "password", password } });
        QVERIFY(!other.value("refresh_token").toString().isEmpty());

        auto r = accountCall([&] { app->account()->changePassword("not my password", "a new password 1"); });
        QVERIFY2(!r.first && r.second.at(0) == "password", qPrintable(r.second.join(" / ")));
        QVERIFY2(r.second.at(1).contains("current password"), qPrintable(r.second.at(1)));
        const QString before = QSettings().value("online/refreshToken").toString();
        QVERIFY(!before.isEmpty());
        r = accountCall([&] { app->account()->changePassword(password, "a new password 1"); });
        QVERIFY2(r.first && r.second.at(0) == "password", qPrintable(r.second.join(" / ")));
        // Still signed in here, and still syncing.
        QVERIFY(app->online()->active());
        QVERIFY(sync());
        // In a new session: the server lets only a recent sign-in change the
        // password, so the change signed in again first and ended the old one.
        const QString after = QSettings().value("online/refreshToken").toString();
        QVERIFY(!after.isEmpty() && after != before);
        int refreshed = 0;
        auth("token?grant_type=refresh_token", { { "refresh_token", before } }, {}, &refreshed);
        QCOMPARE(refreshed, 400);
        // Deleting the account waits a day after a password change.
        r = accountCall([&] { app->account()->deleteAccount("a new password 1"); });
        QVERIFY2(!r.first && r.second.at(0) == "delete" && r.second.at(1).contains("a day"),
                 qPrintable(r.second.join(" / ")));
        QVERIFY(app->online()->active());
        // The new password signs in; the old one doesn't.
        int status = 0;
        auth("token?grant_type=password", { { "email", email }, { "password", password } }, {}, &status);
        QCOMPARE(status, 400);
        auth("token?grant_type=password", { { "email", email }, { "password", "a new password 1" } }, {}, &status);
        QCOMPARE(status, 200);
        app->online()->signOut();
    }

    void changingTheEmailOnline()
    {
        const QString email = freshAccount("email");
        QVERIFY(!email.isEmpty());
        const QString wanted = "email.changed." + runTag + "@example.com";
        auto r = accountCall([&] { app->account()->changeEmail(wanted, "not my password"); });
        QVERIFY2(!r.first && r.second.at(0) == "email", qPrintable(r.second.join(" / ")));
        r = accountCall([&] { app->account()->changeEmail(email, password); });
        QVERIFY2(!r.first, qPrintable(r.second.join(" / ")));   // the email it has
        r = accountCall([&] { app->account()->changeEmail(wanted, password); });
        QVERIFY2(r.first && r.second.at(0) == "email", qPrintable(r.second.join(" / ")));
        // Either changed at once, or (as on this server) once the link in
        // the email is opened; until then the old email still signs in.
        int status = 0;
        if (r.second.at(1).contains("is now")) {
            QCOMPARE(app->online()->email(), wanted);
            auth("token?grant_type=password", { { "email", wanted }, { "password", password } }, {}, &status);
        } else {
            QVERIFY2(r.second.at(1).contains(wanted), qPrintable(r.second.at(1)));
            QCOMPARE(app->online()->email(), email);
            auth("token?grant_type=password", { { "email", email }, { "password", password } }, {}, &status);
        }
        QCOMPARE(status, 200);
        app->online()->signOut();
    }

    void downloadingMyDataOnline()
    {
        const QString email = freshAccount("export", 15);
        QVERIFY(!email.isEmpty());
        QVERIFY(app->posts()->createPost("Exported post " + runTag) > 0);
        QVERIFY(sync());
        const QString file = QDir(QStandardPaths::writableLocation(QStandardPaths::TempLocation))
                                 .filePath("gigvanta-online-export.json");
        QFile::remove(file);
        auto r = accountCall([&] { app->account()->exportData(QUrl::fromLocalFile(file)); });
        QVERIFY2(r.first && r.second.at(0) == "export", qPrintable(r.second.join(" / ")));
        QFile f(file);
        QVERIFY(f.open(QIODevice::ReadOnly));
        const QJsonObject data = QJsonDocument::fromJson(f.readAll()).object();
        f.close();
        QFile::remove(file);
        QCOMPARE(data.value("format").toString(), QStringLiteral("gigvanta-export-1"));
        QCOMPARE(data.value("account").toObject().value("email").toString(), email);
        QCOMPARE(data.value("private_details").toObject().value("birth_year").toInt(),
                 QDate::currentDate().year() - 16);
        QCOMPARE(data.value("posts").toArray().first().toObject().value("body").toString(), "Exported post " + runTag);
        app->online()->signOut();
    }

    void deletingTheAccountOnline()
    {
        const QString email = freshAccount("delete", 15);
        QVERIFY(!email.isEmpty());
        const QString uid = app->online()->client()->userId();
        QVERIFY(app->posts()->createPost("Soon gone " + runTag) > 0);
        QVERIFY(sync());
        const QString copy = QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
                                 .filePath("online-" + uid + ".db");
        QVERIFY(QFile::exists(copy));

        auto r = accountCall([&] { app->account()->deleteAccount("not my password"); });
        QVERIFY2(!r.first && r.second.at(0) == "delete", qPrintable(r.second.join(" / ")));
        QVERIFY(app->online()->active());

        app->settings()->setLastEmail(email);   // as Sign in left it
        r = accountCall([&] { app->account()->deleteAccount(password); });
        QVERIFY2(r.first && r.second.at(0) == "delete", qPrintable(r.second.join(" / ")));
        QVERIFY2(app->settings()->lastEmail().isEmpty(), "Sign in doesn't offer the deleted account's email");
        QVERIFY(!app->online()->active());
        QVERIFY(!app->session()->loggedIn());
        QCOMPARE(Database::instance().fileName(), QStringLiteral("gigvanta.db"));
        QVERIFY2(!QFile::exists(copy), "this computer's copy of the account is removed too");
        QVERIFY(QSettings().value("online/userId").toString().isEmpty());
        int status = 0;
        auth("token?grant_type=password", { { "email", email }, { "password", password } }, {}, &status);
        QCOMPARE(status, 400);
    }

    // A forgotten password: a code by email, then a new password, from the
    // Sign in page. The test reads the code the way the email would carry
    // it, with the service key.
    void resettingAForgottenPassword()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the code the reset email carries");
        const QString email = freshAccount("reset");
        QVERIFY(!email.isEmpty());
        app->online()->signOut();

        auto r = accountCall([&] { app->account()->sendPasswordReset(email); });
        QVERIFY2(r.first && r.second.at(0) == "resetSent", qPrintable(r.second.join(" / ")));

        r = accountCall([&] { app->account()->resetPassword(email, "000000", "a fresh password 2"); });
        QVERIFY2(!r.first && r.second.at(0) == "reset", qPrintable(r.second.join(" / ")));
        QVERIFY(!app->online()->active());

        QNetworkRequest req(QUrl(qEnvironmentVariable("MW_SUPABASE_URL") + "/auth/v1/admin/generate_link"));
        const QByteArray key = qgetenv("MW_SUPABASE_SERVICE_KEY");
        req.setRawHeader("apikey", key);
        req.setRawHeader("Authorization", "Bearer " + key);
        req.setRawHeader("Content-Type", "application/json");
        QNetworkReply* reply = net.post(req, QJsonDocument(QJsonObject{ { "type", "recovery" }, { "email", email } }).toJson());
        QSignalSpy finished(reply, &QNetworkReply::finished);
        QVERIFY(reply->isFinished() || finished.wait(20000));
        const QString code = QJsonDocument::fromJson(reply->readAll()).object().value("email_otp").toString();
        reply->deleteLater();
        QVERIFY(!code.isEmpty());

        QSignalSpy signedIn(app->online(), &OnlineService::signedIn);
        r = accountCall([&] { app->account()->resetPassword(email, code, "a fresh password 2"); });
        QVERIFY2(r.first && r.second.at(0) == "reset", qPrintable(r.second.join(" / ")));
        QVERIFY(waitForAccount());
        QTRY_COMPARE(signedIn.count(), 1);
        QCOMPARE(app->online()->email(), email);
        int status = 0;
        auth("token?grant_type=password", { { "email", email }, { "password", "a fresh password 2" } }, {}, &status);
        QCOMPARE(status, 200);
        app->online()->signOut();
    }

    // ---- Cloudflare's bot check (FakeAuth plays the server) ----------------------

    void aBotCheckIsAskedForOnlyWhenTheServerWantsOne()
    {
        FakeAuth fake;
        auto svc = serviceOn(fake, passingBrowser());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        QSignalSpy signedIn(svc.get(), &OnlineService::signedIn);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }));
        QCOMPARE(signedIn.count(), 1);
        QCOMPARE(opened.size(), 0);
        QCOMPARE(fake.authCalls().size(), 1);
        QVERIFY(!fake.authCalls().first().body.contains("gotrue_meta_security"));
        QVERIFY(!svc->humanCheckPending());
    }

    // A suspended account (20261227100100_suspension.sql) is told so on the
    // sign-in page, with the address to write to (rpc/suspension_contact,
    // asked as nobody), and stays signed out.
    void aSuspendedAccountIsToldSoWithTheContactAddress()
    {
        FakeAuth fake;
        fake.banned = true;
        QByteArray contact = "\"pomoc@example.org\"";
        fake.rest = [&contact](const QString& path) -> std::optional<QByteArray> {
            if (path == QLatin1String("/rest/v1/rpc/suspension_contact")) return contact;
            return std::nullopt;
        };
        auto svc = serviceOn(fake, passingBrowser());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        QSignalSpy signedIn(svc.get(), &OnlineService::signedIn);
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return failed.count() > 0; }));
        QCOMPARE(failed.first().at(0).toString(),
                 QStringLiteral("Your account is suspended. To ask about it, write to pomoc@example.org."));
        QCOMPARE(signedIn.count(), 0);
        QVERIFY(!svc->client()->signedIn());
        QVERIFY(!svc->working());
        bool asked = false;
        for (const auto& r : fake.requests) asked = asked || (r.path == "/rest/v1/rpc/suspension_contact" && r.method == "POST");
        QVERIFY(asked);

        // No address set (null), or none to be had: the private support page (20261229000200_support.sql).
        for (const QByteArray& none : { QByteArray("null"), QByteArray("\"  \"") }) {
            contact = none;
            failed.clear();
            svc->signIn(fake.email, password);
            QVERIFY(waitUntil([&] { return failed.count() > 0; }));
            QCOMPARE(failed.first().at(0).toString(),
                     QStringLiteral("Your account is suspended. To ask about it, write to Gigvanta support on gigvanta.eu/#/support."));
        }
        // A refused write says it too (the outbox's and the dialogs' refusals).
        QVERIFY(SafetyService::refusalText(QStringLiteral("suspended")).startsWith("Your account is suspended"));
    }

    void signInRetriesOnceWithTheBotCheckPass()
    {
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::UntilToken;
        auto svc = serviceOn(fake, passingBrowser());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        QSignalSpy signedIn(svc.get(), &OnlineService::signedIn);
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        QSignalSpy pending(svc.get(), &OnlineService::humanCheckChanged);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }));
        QVERIFY2(failed.isEmpty(), failed.isEmpty() ? "" : qPrintable(failed.first().at(0).toString()));
        QCOMPARE(signedIn.count(), 1);
        QVERIFY(svc->client()->signedIn());
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().path(), QStringLiteral("/gigvanta/check.html"));
        QVERIFY(pending.count() >= 2);
        QVERIFY(!svc->humanCheckPending());
        const auto calls = fake.authCalls();
        QCOMPARE(calls.size(), 2);
        QCOMPARE(FakeAuth::tokenOf(calls.at(0)), QString());
        QCOMPARE(FakeAuth::tokenOf(calls.at(1)), QStringLiteral("tok"));
        // The same request again, only with the pass.
        QCOMPARE(calls.at(1).path, calls.at(0).path);
        QCOMPARE(calls.at(1).body.value("email"), calls.at(0).body.value("email"));
        QCOMPARE(calls.at(1).body.value("password").toString(), password);
    }

    // What the real server says when the bot check is on and no token came.
    void goTruesAnswerToAMissingTokenAlsoAsksForTheCheck_data()
    {
        QTest::addColumn<QString>("call");
        QTest::newRow("sign in") << "signIn";
        QTest::newRow("sign up") << "signUp";
        QTest::newRow("password reset") << "recover";
    }
    void goTruesAnswerToAMissingTokenAlsoAsksForTheCheck()
    {
        QFETCH(QString, call);
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::UntilToken;
        fake.likeGoTrue = true;
        auto svc = serviceOn(fake, passingBrowser());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        bool finished = false, ok = false;
        QString message;
        auto done = [&](bool success, const QString& text) { finished = true; ok = success; message = text; };
        QSignalSpy signedIn(svc.get(), &OnlineService::signedIn);
        QSignalSpy signInFailed(svc.get(), &OnlineService::signInFailed);
        QSignalSpy confirm(svc.get(), &OnlineService::confirmEmail);
        QSignalSpy creationFailed(svc.get(), &OnlineService::accountCreationFailed);
        if (call == "signIn") {
            svc->signIn(fake.email, password);
            QVERIFY(waitUntil([&] { return signedIn.count() + signInFailed.count() > 0; }));
            ok = signedIn.count() == 1;
            message = signInFailed.isEmpty() ? QString() : signInFailed.first().at(0).toString();
        } else if (call == "signUp") {
            svc->createAccount("Bot Check", fake.email, password, "employer", QDate::currentDate().year() - 31);
            QVERIFY(waitUntil([&] { return confirm.count() + creationFailed.count() > 0; }));
            ok = confirm.count() == 1;
            message = creationFailed.isEmpty() ? QString() : creationFailed.first().at(0).toString();
        } else {
            svc->sendPasswordReset(fake.email, done);
            QVERIFY(waitUntil([&] { return finished; }));
        }
        QVERIFY2(ok, qPrintable(message));
        QCOMPARE(opened.size(), 1);
        QVERIFY(!svc->humanCheckPending());
        const auto calls = fake.authCalls();
        QCOMPARE(calls.size(), 2);
        QCOMPARE(FakeAuth::tokenOf(calls.at(0)), QString());
        QCOMPARE(FakeAuth::tokenOf(calls.at(1)), QStringLiteral("tok"));
        // Any other server error is not taken for a bot check.
        SupabaseClient::Reply other;
        other.status = 500;
        other.json = QJsonDocument(QJsonObject{ { "code", 500 }, { "error_code", "unexpected_failure" },
                                                { "msg", "Database error saving new user" } });
        other.error = QStringLiteral("Database error saving new user");
        QVERIFY(!SupabaseClient::needsHumanCheck(other));
    }

    void theOtherAuthCallsRetryOnceWithTheBotCheckPass_data()
    {
        QTest::addColumn<QString>("call");
        QTest::newRow("sign up") << "signUp";
        QTest::newRow("password reset") << "recover";
        QTest::newRow("password check (change password)") << "signInAgain";
    }
    void theOtherAuthCallsRetryOnceWithTheBotCheckPass()
    {
        QFETCH(QString, call);
        FakeAuth fake;
        auto svc = serviceOn(fake, passingBrowser());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        if (call == "signInAgain") {
            // Signed in before the server started asking for the check.
            svc->signIn(fake.email, password);
            QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
            fake.requests.clear();
        }
        fake.captcha = FakeAuth::Captcha::UntilToken;

        bool finished = false, ok = false;
        QString message;
        auto done = [&](bool success, const QString& text) { finished = true; ok = success; message = text; };
        QSignalSpy confirm(svc.get(), &OnlineService::confirmEmail);
        QSignalSpy creationFailed(svc.get(), &OnlineService::accountCreationFailed);
        if (call == "signUp") {
            svc->createAccount("Bot Check", fake.email, password, "employer", QDate::currentDate().year() - 31);
            QVERIFY(waitUntil([&] { return confirm.count() + creationFailed.count() > 0; }));
            ok = confirm.count() == 1;
            message = creationFailed.isEmpty() ? QString() : creationFailed.first().at(0).toString();
        } else if (call == "recover") {
            svc->sendPasswordReset(fake.email, done);
            QVERIFY(waitUntil([&] { return finished; }));
        } else {
            svc->changePassword(password, "a new password 1", done);
            QVERIFY(waitUntil([&] { return finished; }));
        }
        QVERIFY2(ok, qPrintable(message));
        QCOMPARE(opened.size(), 1);
        QVERIFY(!svc->humanCheckPending());
        const auto calls = fake.authCalls();
        QCOMPARE(calls.size(), 2);
        QCOMPARE(FakeAuth::tokenOf(calls.at(0)), QString());
        QCOMPARE(FakeAuth::tokenOf(calls.at(1)), QStringLiteral("tok"));
        QCOMPARE(calls.at(1).path, calls.at(0).path);
    }

    void aSecondBotCheckFailureIsShownNotLooped()
    {
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::Always;
        auto svc = serviceOn(fake, passingBrowser());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }));
        QTest::qWait(200);   // no second trip to the browser on its way
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.first().at(0).toString(), OnlineService::humanCheckText("captcha_failed"));
        QCOMPARE(opened.size(), 1);
        QCOMPARE(fake.authCalls().size(), 2);
        QVERIFY(!svc->client()->signedIn());
        QVERIFY(!svc->humanCheckPending());
    }

    void noWebsiteMeansNoBrowser()
    {
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::Always;
        auto svc = serviceOn(fake, passingBrowser(), QByteArray());
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        if (!svc->websiteUrl().isEmpty()) QSKIP("This build has a website built in (MW_WEBSITE_URL)");
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }));
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.first().at(0).toString(), QStringLiteral("The bot check can't be shown in this build."));
        QCOMPARE(opened.size(), 0);
        QCOMPARE(fake.authCalls().size(), 1);
        QVERIFY(!svc->humanCheckPending());
    }

    void cancellingTheBotCheckEndsTheSignIn()
    {
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::UntilToken;
        // The browser opens, but the person never finishes the check.
        auto svc = serviceOn(fake, [](const QUrl&) { return true; });
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return svc->humanCheckPending(); }));
        QVERIFY(svc->working());
        const QUrlQuery q(opened.value(0));
        const QString port = q.queryItemValue("port");
        svc->cancelHumanCheck();
        QVERIFY(!svc->humanCheckPending());
        QVERIFY(!svc->working());
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.first().at(0).toString(), OnlineService::humanCheckText("cancelled"));
        QVERIFY(!svc->client()->signedIn());
        QCOMPARE(fake.authCalls().size(), 1);
        // The local port is closed: the pass arriving now changes nothing.
        QNetworkReply* late = browserNet.get(QNetworkRequest(QUrl(
            QStringLiteral("http://127.0.0.1:%1/turnstile?state=%2&token=tok").arg(port, q.queryItemValue("state")))));
        QSignalSpy lateDone(late, &QNetworkReply::finished);
        QVERIFY(lateDone.wait(5000));
        QCOMPARE(late->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt(), 0);
        late->deleteLater();
        QTest::qWait(100);
        QCOMPARE(fake.authCalls().size(), 1);
        QVERIFY(!svc->client()->signedIn());
    }

    void anUnfinishedBotCheckTimesOut()
    {
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::UntilToken;
        auto svc = serviceOn(fake, [](const QUrl&) { return true; });
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        svc->setHumanCheckTimeoutMs(150);
        bool finished = false, ok = true;
        QString message;
        svc->sendPasswordReset(fake.email, [&](bool success, const QString& text) {
            finished = true; ok = success; message = text;
        });
        QVERIFY(waitUntil([&] { return finished; }, 5000));
        QVERIFY(!ok);
        QCOMPARE(message, OnlineService::humanCheckText("timeout"));
        QVERIFY(!svc->humanCheckPending());
        QCOMPARE(fake.authCalls().size(), 1);
    }

    void aBrowserThatWontOpenSaysSo()
    {
        FakeAuth fake;
        fake.captcha = FakeAuth::Captcha::UntilToken;
        auto svc = serviceOn(fake, [](const QUrl&) { return false; });
        QVERIFY(svc);
        auto cleanup = qScopeGuard([&] { svc->signOut(); forgetBotCheckSetup(); });
        QSignalSpy failed(svc.get(), &OnlineService::signInFailed);
        svc->signIn(fake.email, password);
        QVERIFY(waitUntil([&] { return !svc->working(); }, 5000));
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.first().at(0).toString(), OnlineService::humanCheckText("browser"));
        QCOMPARE(opened.size(), 1);
        QVERIFY(!svc->humanCheckPending());
        QCOMPARE(fake.authCalls().size(), 1);
    }

    // Private profile left the full name in the employer's notification
    // when the name had been changed after it was written.
    void privateProfileMasksANameChangedSinceTheNotification()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        app->online()->signOut();
        app->online()->createAccount("Petra Mladikova", "petra.rename." + runTag + "@example.com", password,
                                     "worker", QDate::currentDate().year() - 17);
        QVERIFY(waitForAccount());
        QVERIFY(sync());
        QVERIFY(app->applications()->apply(jobIdByTitle(jobTitle), "Hello"));
        QVERIFY(sync());
        QVERIFY(app->auth()->updateProfile({ { "fullName", "Petra Mladikova-Nova" } }));
        QVERIFY(sync());
        app->safety()->setPrivateProfile(true);
        QVERIFY(sync());

        signIn(employerEmail);
        QVERIFY(sync());
        QCOMPARE(scalar("SELECT COUNT(*) FROM notifications WHERE title || body LIKE '%Mladikova%'"), 0);
        QSqlQuery q = Database::prepared("SELECT COUNT(*) FROM notifications WHERE body = :b");
        q.bindValue(":b", QStringLiteral("Petra M. applied to \"%1\"").arg(jobTitle));
        QVERIFY(q.exec() && q.next());
        QCOMPARE(q.value(0).toInt(), 1);
        app->online()->signOut();
    }

    // Jobs outside Prague and online reach the server with their names as
    // stored (accents and all) and an online job stays remote there, even
    // after an edit that unticks it. A worker finds them by area.
    void placesOutsidePragueAndOnlineReachTheServer()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the jobs on the server");
        QVERIFY(need("employerSignsUpAndPosts"));
        signIn(employerEmail);
        const QVariantMap base{ { "description", "Somewhere new" }, { "category", "Retail assistance" },
                                { "paymentType", "hourly" }, { "payment", 200 }, { "duration", "3 h" },
                                { "remote", false } };
        const QString cityTitle = "Budějovice shift " + runTag, onlineTitle = "Online help " + runTag,
                      elsewhereTitle = "Village fair " + runTag, pragueTitle = "Karlín shift " + runTag;
        const QList<QPair<QString, QString>> jobs{ { cityTitle, QString::fromUtf8("České Budějovice") },
                                                   { onlineTitle, "Online" },
                                                   { elsewhereTitle, QString::fromUtf8("Jinde v ČR") },
                                                   { pragueTitle, "Praha 8" } };
        for (const auto& [title, place] : jobs) {
            QVariantMap job = base;
            job.insert("title", title);
            job.insert("location", place);
            QVERIFY(app->jobs()->createJob(job) > 0);
        }
        QVERIFY(sync());
        auto onServer = [this](const QString& title) {
            return server("GET", "jobs", "select=location,remote&id=eq." + remoteId("jobs", jobIdByTitle(title)))
                .first().toObject();
        };
        for (const auto& [title, place] : jobs) {
            QVERIFY2(!remoteId("jobs", jobIdByTitle(title)).isEmpty(), qPrintable(title));
            QCOMPARE(onServer(title).value("location").toString(), place);
            QCOMPARE(onServer(title).value("remote").toBool(), title == onlineTitle);
        }

        const int onlineId = jobIdByTitle(onlineTitle);
        app->jobs()->updateJob(onlineId, { { "remote", false }, { "duration", "4 h" } });
        QVERIFY(sync());
        QVERIFY(onServer(onlineTitle).value("remote").toBool());
        QVERIFY(app->jobs()->jobById(onlineId).value("remote").toBool());

        // A new worker: the first one blocked this employer earlier on.
        app->online()->signOut();
        app->online()->createAccount("Lada Places", "lada.places." + runTag + "@example.com", password,
                                     "worker", QDate::currentDate().year() - 17);
        QVERIFY(waitForAccount());
        QVERIFY(sync());
        JobsListModel* m = app->allJobs();
        m->resetFilters();
        m->setLocation("outside");
        QStringList seen = titles(m);
        QVERIFY(seen.contains(cityTitle) && seen.contains(elsewhereTitle) && !seen.contains(onlineTitle));
        QVERIFY(!seen.contains(pragueTitle));
        m->setLocation("prague");
        seen = titles(m);
        QVERIFY(seen.contains(pragueTitle) && !seen.contains(cityTitle) && !seen.contains(onlineTitle));
        m->setLocation("Online");
        QCOMPARE(titles(m).filter(runTag), QStringList{ onlineTitle });
        m->setLocation("");
        m->setRemoteOnly(true);
        QVERIFY(titles(m).contains(onlineTitle));
        m->resetFilters();
        app->online()->signOut();
    }

    // Employers are 18 or over (20261224100000_minor_privacy.sql): the app
    // asks for the year before the server would refuse the sign-up.
    void employerSignUpNeedsAYearOf18OrOver()
    {
        app->online()->signOut();
        QSignalSpy failed(app->online(), &OnlineService::accountCreationFailed);
        const int year = QDate::currentDate().year();
        app->online()->createAccount("Kavárna Bez Roku", "noyear." + runTag + "@example.com", password, "employer", 0);
        app->online()->createAccount("Kavárna Mladá", "young." + runTag + "@example.com", password, "employer", year - 18);
        QCOMPARE(failed.count(), 2);
        QCOMPARE(failed.at(0).at(0).toString(), QStringLiteral("Employers on Gigvanta must be 18 or over."));
        QVERIFY(!app->online()->active());
        // And the server, asked directly, refuses it too.
        int status = 0;
        auth("signup", { { "email", "young.direct." + runTag + "@example.com" }, { "password", password },
                         { "data", QJsonObject{ { "full_name", "Mladý Šéf" }, { "role", "employer" },
                                                { "birth_year", year - 17 } } } }, {}, &status);
        QVERIFY2(status >= 400, qPrintable(QString::number(status)));
    }

    // "N completed jobs" on someone else's profile is the server's count:
    // this copy holds only what the viewer may read, so a stranger had 0.
    void strangerSeesTheServersCompletedJobs()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to make the finished jobs");
        app->online()->signOut();
        const int year = QDate::currentDate().year();
        const QJsonObject e = auth("signup", { { "email", "done.employer." + runTag + "@example.com" }, { "password", password },
                                               { "data", QJsonObject{ { "full_name", "Hotovo Firma" }, { "role", "employer" },
                                                                      { "birth_year", year - 41 } } } });
        const QJsonObject w = auth("signup", { { "email", "done.worker." + runTag + "@example.com" }, { "password", password },
                                               { "data", QJsonObject{ { "full_name", "Pilný Pracant" }, { "role", "worker" },
                                                                      { "birth_year", year - 26 } } } });
        const QString eid = e.value("user").toObject().value("id").toString();
        const QString wid = w.value("user").toObject().value("id").toString();
        QVERIFY(!eid.isEmpty() && !wid.isEmpty());
        for (int i = 0; i < 2; ++i) {
            const QJsonArray job = server("POST", "jobs", {}, QJsonObject{
                { "employer_id", eid }, { "title", QStringLiteral("Hotová práce %1 %2").arg(i).arg(runTag) },
                { "payment", 150 }, { "category", "Gardening" }, { "location", "Praha 4" } });
            QVERIFY(!job.isEmpty());
            const QJsonArray app_ = server("POST", "applications", {}, QJsonObject{
                { "job_id", job.first().toObject().value("id").toString() }, { "worker_id", wid } });
            QVERIFY(!app_.isEmpty());
            for (const char* st : { "accepted", "in_progress", "completed" })
                server("PATCH", "applications", "id=eq." + app_.first().toObject().value("id").toString(),
                       { { "status", st } });
        }

        app->online()->createAccount("Cizí Člověk", "stranger." + runTag + "@example.com", password, "worker", year - 30);
        QVERIFY(waitForAccount());
        QVERIFY(sync());
        const int worker = userIdByRemote(wid);
        const int employer = userIdByRemote(eid);
        QVERIFY(worker > 0 && employer > 0);
        QSignalSpy counted(app->online(), &OnlineService::completedJobsChanged);
        app->online()->fetchCompletedJobs(worker);
        app->online()->fetchCompletedJobs(employer);
        QTRY_COMPARE(counted.count(), 2);
        QCOMPARE(app->profiles()->publicProfile(worker).value("completedJobs").toInt(), 2);
        QCOMPARE(app->profiles()->publicProfile(employer).value("completedJobs").toInt(), 2);
        app->online()->signOut();
    }

    // An employer's rating on their profile is the job card's: a young
    // worker's review, which this copy never holds, counts too
    // (rpc/profile_review_stats, 20261228000700_existence_and_ratings.sql).
    void profileRatingIsTheJobCardsRating()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to make the finished jobs");
        app->online()->signOut();
        const int year = QDate::currentDate().year();
        const QJsonObject e = auth("signup", { { "email", "rated.employer." + runTag + "@example.com" }, { "password", password },
                                               { "data", QJsonObject{ { "full_name", "Hodnocena Firma" }, { "role", "employer" },
                                                                      { "birth_year", year - 41 } } } });
        const QString eid = e.value("user").toObject().value("id").toString();
        QVERIFY(!eid.isEmpty());
        const QList<QPair<int, int>> people{ { 17, 1 }, { 26, 5 } };   // age, stars
        int n = 0;
        for (const auto& [age, stars] : people) {
            const QJsonObject w = auth("signup", { { "email", QStringLiteral("rating.worker.%1.").arg(n) + runTag + "@example.com" },
                                                   { "password", password },
                                                   { "data", QJsonObject{ { "full_name", "Hodnotici Pracant" },
                                                                          { "role", "worker" }, { "birth_year", year - age } } } });
            const QString wid = w.value("user").toObject().value("id").toString();
            QVERIFY(!wid.isEmpty());
            const QJsonArray job = server("POST", "jobs", {}, QJsonObject{
                { "employer_id", eid }, { "title", QStringLiteral("Hodnocena prace %1 %2").arg(n).arg(runTag) },
                { "payment", 150 }, { "category", "Gardening" }, { "location", "Praha 4" } });
            QVERIFY(!job.isEmpty());
            const QString jid = job.first().toObject().value("id").toString();
            const QJsonArray app_ = server("POST", "applications", {}, QJsonObject{ { "job_id", jid }, { "worker_id", wid } });
            QVERIFY(!app_.isEmpty());
            for (const char* st : { "accepted", "in_progress", "completed" })
                server("PATCH", "applications", "id=eq." + app_.first().toObject().value("id").toString(),
                       { { "status", st } });
            QVERIFY(!server("POST", "reviews", {}, QJsonObject{ { "job_id", jid }, { "reviewer_id", wid },
                                                              { "target_id", eid }, { "rating", stars },
                                                              { "comment", "x" } }).isEmpty());
            ++n;
        }

        app->online()->createAccount("Cizi Hodnotitel", "rating.stranger." + runTag + "@example.com", password, "worker",
                                     year - 30);
        QVERIFY(waitForAccount());
        QVERIFY(sync());
        const int employer = userIdByRemote(eid);
        QVERIFY(employer > 0);
        // The copy holds the adult's review only.
        QCOMPARE(app->profiles()->publicProfile(employer).value("reviewCount").toInt(), 1);
        QSignalSpy counted(app->online(), &OnlineService::reviewStatsChanged);
        app->online()->fetchReviewStats(employer);
        QTRY_COMPARE(counted.count(), 1);
        QCOMPARE(app->profiles()->publicProfile(employer).value("reviewCount").toInt(), 2);
        QCOMPARE(app->profiles()->publicProfile(employer).value("rating").toDouble(), 3.0);
        app->online()->signOut();
        QCOMPARE(app->online()->reviewCount(employer), -1);
    }

    // An employer from before sign-up asked for a year of birth: the app
    // publishes nothing (the server would refuse it, and the job would go)
    // until they confirm 18 or over, once; a draft is fine.
    void employerWithoutAYearConfirmsItBeforePublishing()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to clear the year, as for an older account");
        app->online()->signOut();
        const int year = QDate::currentDate().year();
        const QString email = "legacy.employer." + runTag + "@example.com";
        app->online()->createAccount("Stará Firma", email, password, "employer", year - 41);
        QVERIFY(waitForAccount());
        const QString me = myRemoteId();
        QVERIFY(!me.isEmpty());
        QCOMPARE(app->profiles()->adultCheck().value("needed").toBool(), false);
        server("PATCH", "private_details", "user_id=eq." + me, QJsonObject{ { "birth_year", QJsonValue::Null } });
        QVERIFY(sync());
        QCOMPARE(app->profiles()->adultCheck().value("needed").toBool(), true);

        const QVariantMap job{ { "title", "Bez roku " + runTag }, { "description", "Zahrada" },
                               { "category", "Gardening" }, { "location", "Praha 4" }, { "paymentType", "hourly" },
                               { "payment", 150 }, { "duration", "2 h" } };
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QCOMPARE(app->jobs()->createJob(job), -1);
        QCOMPARE(failed.last().at(0).toString(),
                 QStringLiteral("Employers on Gigvanta must be 18 or over. Confirm your year of birth in Settings first."));
        QVariantMap draft = job; draft.insert("status", "draft");
        const int draftId = app->jobs()->createJob(draft);
        QVERIFY(draftId > 0);
        QVERIFY(!app->jobs()->setJobStatus(draftId, "open"));

        // Under 18 is refused here; 18 or over is saved once.
        QSignalSpy refused(app->online(), &OnlineService::birthYearFailed);
        QSignalSpy confirmed(app->online(), &OnlineService::birthYearConfirmed);
        app->online()->confirmBirthYear(year - 18);
        QCOMPARE(refused.count(), 1);
        QCOMPARE(refused.first().at(0).toString(), QStringLiteral("Employers on Gigvanta must be 18 or over."));
        app->online()->confirmBirthYear(year - 45);
        QTRY_COMPARE(confirmed.count(), 1);
        QCOMPARE(app->profiles()->adultCheck().value("needed").toBool(), false);
        QCOMPARE(server("GET", "private_details", "select=birth_year&user_id=eq." + me, {})
                     .first().toObject().value("birth_year").toInt(), year - 45);
        // Once: the server says the year is saved.
        app->online()->confirmBirthYear(year - 50);
        QTRY_COMPARE(refused.count(), 2);
        QCOMPARE(refused.last().at(0).toString(), QStringLiteral("Your year of birth is already saved."));

        QVERIFY(app->jobs()->setJobStatus(draftId, "open"));
        QVERIFY(sync());
        QCOMPARE(server("GET", "jobs", "select=status&id=eq." + remoteId("jobs", draftId), {})
                     .first().toObject().value("status").toString(), QStringLiteral("open"));
        app->online()->signOut();
    }

    // An employer verified on the server (they ask on the website, a
    // moderator approves) shows the badge with the company name on their job
    // in a worker's copy. The employer's own copy gets the status and the
    // notification, which opens Settings.
    void pullsVerificationFields()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to make a moderator");
        app->online()->signOut();
        const QString email = "verified." + runTag + "@example.com";
        app->online()->createAccount("Verified Bakery", email, password, "employer", QDate::currentDate().year() - 31);
        QVERIFY(waitForAccount());
        const QString title = "Bread rounds " + runTag;
        const int job = app->jobs()->createJob({ { "title", title }, { "description", "Bread to the neighbours" },
                                                 { "category", "Retail assistance" }, { "location", "Brno" },
                                                 { "paymentType", "hourly" }, { "payment", 180 },
                                                 { "duration", "2 h" } });
        QVERIFY(job > 0);
        QVERIFY(sync());
        const QString jobRid = remoteId("jobs", job);
        const QString me = myRemoteId();
        QVERIFY(!jobRid.isEmpty() && !me.isEmpty());
        // Not verified yet: the server says so, and the own status is known.
        QCOMPARE(app->profiles()->publicProfile(app->session()->currentUserId()).value("verification").toString(),
                 QStringLiteral("none"));
        QCOMPARE(app->profiles()->ownVerification().value("state").toString(), QStringLiteral("unverified"));

        const QString company = QString::fromUtf8("Pekárna Ověřená s.r.o.");
        int status = 0;
        rpcAs(passwordSignIn(email).value("access_token").toString().toUtf8(), "request_verification",
              { { "p_kind", "company" }, { "p_company_name", company }, { "p_ico", "25596641" },
                { "p_business_email", "info@pekarnaoverena.cz" } }, &status);
        QCOMPARE(status, 200);
        const QByteArray moderator = moderatorToken();
        QVERIFY(!moderator.isEmpty());
        // A company's approval says how the link was confirmed and gives the registered name
        // (20261229000400_listing_support_checks.sql).
        rpcAs(moderator, "mod_decide_verification",
              { { "p_user", me }, { "p_decision", "verify" }, { "p_link", "business_email" },
                { "p_registered_name", company } },
              &status);
        QCOMPARE(status, 200);

        QVERIFY(sync());
        const QVariantMap own = app->profiles()->ownVerification();
        QCOMPARE(own.value("state").toString(), QStringLiteral("verified"));
        QCOMPARE(own.value("text").toString(), QString::fromUtf8("Verified company · ") + company);
        QCOMPARE(app->jobs()->jobById(job).value("employerVerification").toString(), QStringLiteral("company"));
        QCOMPARE(scalar("SELECT COUNT(*) FROM notifications WHERE kind = 'verification' "
                        "AND title = 'Verification approved'"), 1);

        // A worker's copy.
        app->online()->signOut();
        app->online()->createAccount("Vera Badges", "vera.badges." + runTag + "@example.com", password,
                                     "worker", QDate::currentDate().year() - 17);
        QVERIFY(waitForAccount());
        QVERIFY(sync());
        const int seen = jobIdByTitle(title);
        QVERIFY(seen > 0);
        const QVariantMap pulled = app->jobs()->jobById(seen);
        QCOMPARE(pulled.value("employerVerification").toString(), QStringLiteral("company"));
        QCOMPARE(pulled.value("employerCompanyName").toString(), company);
        QCOMPARE(app->profiles()->badgeOf(pulled.value("employerId").toInt()).value("companyName").toString(), company);
        // Nobody else's request is kept here, and a worker has no status.
        QCOMPARE(scalar("SELECT COUNT(*) FROM own_verification WHERE kind IS NOT NULL"), 0);
        app->online()->signOut();
    }

    // The employer's own request comes from employer_verifications, asked
    // for by its columns: the table has column rights, so select=* is
    // refused there (403, 42501).
    void ownVerificationStatusSyncs()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to open verification on the server");
        app->online()->signOut();
        Relay relay;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        const QString email = "pending." + runTag + "@example.com";
        svc->createAccount("Waiting Workshop", email, password, "employer", QDate::currentDate().year() - 31);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        int status = 0;
        rpcAs(passwordSignIn(email).value("access_token").toString().toUtf8(), "request_verification",
              { { "p_kind", "company" }, { "p_company_name", QString::fromUtf8("Dílna Čeká s.r.o.") },
                { "p_ico", "25596641" } }, &status);
        QCOMPARE(status, 200);

        relay.sent.clear();
        QVERIFY(syncOn(*svc));
        const QVariantMap own = app->profiles()->ownVerification();
        QCOMPARE(own.value("state").toString(), QStringLiteral("pending"));
        QCOMPARE(own.value("text").toString(), QStringLiteral("Waiting for a moderator"));
        QCOMPARE(scalar("SELECT COUNT(*) FROM own_verification WHERE kind = 'company' AND state = 'pending'"), 1);
        QByteArrayList asked;
        for (const QByteArray& data : std::as_const(relay.sent))
            if (data.startsWith("GET /rest/v1/employer_verifications")) asked << data.left(data.indexOf(' ', 4));
        QCOMPARE(asked.size(), 1);
        QVERIFY2(asked.first().contains("select=user_id,kind,state,company_name,"), asked.first().constData());
        QVERIFY(asked.first().contains("reject_reason") && asked.first().contains("name_changed_from"));
        QVERIFY(!asked.first().contains("select=*") && !asked.first().contains("decided_by"));
        svc->signOut();
        relay.stop();
    }

    // The app may come out before the server has verification: profiles
    // without the badge keys, and employer_verifications missing (404),
    // unknown to the server's schema cache (400) or refused (403). Everything
    // else keeps syncing, nothing is shown as a failure, and there is no
    // badge and no status; a status this copy already had stays. The badge
    // fields are never sent back.
    void oldServerWithoutVerificationStillSyncs()
    {
        app->online()->signOut();
        Relay relay;
        relay.rewriteReplies = { { "\"verification\":", "\"xerification\":" },
                                 { "\"verified_company_name\":", "\"xerified_company_name\":" } };
        relay.failMatching = { "/rest/v1/employer_verifications" };
        relay.failure = Relay::Failure::Status;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        QSignalSpy told(svc.get(), &OnlineService::rejected);
        const QString email = "oldserver." + runTag + "@example.com";
        svc->createAccount("Old Server Shop", email, password, "employer", QDate::currentDate().year() - 31);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        const int me = app->session()->currentUserId();
        // After such an answer the request waits an hour (kept in the copy,
        // so restarting the app doesn't ask again sooner): an old server
        // isn't asked something it doesn't have on every sync. Here the hour
        // has passed when the next answer is tried.
        const auto hourPassed = [] {
            Database::exec(QStringLiteral("UPDATE meta SET value = '%1' WHERE key = 'verification_retry_at'")
                               .arg(QDateTime::currentMSecsSinceEpoch() - 1000));
        };
        for (int code : { 404, 400, 403 }) {
            hourPassed();
            relay.failStatus = code;
            relay.failed = 0;
            const QString title = QStringLiteral("Old server job %1 %2").arg(code).arg(runTag);
            const int job = app->jobs()->createJob({ { "title", title }, { "description", "Shelves" },
                                                     { "category", "Retail assistance" }, { "location", "Praha 3" },
                                                     { "paymentType", "fixed" }, { "payment", 500 },
                                                     { "duration", "1 day" } });
            QVERIFY(job > 0);
            QSignalSpy failed(svc->engine(), &SyncEngine::failed);
            QVERIFY2(syncOn(*svc), qPrintable(QString::number(code)));
            QCOMPARE(failed.count(), 0);
            // Asked once, and answered with the code.
            QCOMPARE(relay.failed, 1);
            QVERIFY(!remoteId("jobs", job).isEmpty());
            QCOMPARE(scalar("SELECT COUNT(*) FROM users WHERE verification IS NOT NULL "
                            "OR verified_company_name IS NOT NULL"), 0);
            QCOMPARE(app->jobs()->jobById(job).value("employerVerification").toString(), QString());
            QVERIFY(!app->profiles()->ownVerification().value("known").toBool());
            // Within the hour it isn't asked again, and syncing goes on.
            QVERIFY(syncOn(*svc));
            QVERIFY(syncOn(*svc));
            QCOMPARE(relay.failed, 1);
        }
        QCOMPARE(told.count(), 0);

        // A status this copy already had stays as it was.
        QVERIFY(!Database::exec(QStringLiteral(
                    "INSERT INTO own_verification(user_id, kind, state, company_name, updated_at) "
                    "VALUES(%1, 'company', 'pending', 'Old Shop s.r.o.', 0)").arg(me)).lastError().isValid());
        QVERIFY(syncOn(*svc));
        QCOMPARE(app->profiles()->ownVerification().value("state").toString(), QStringLiteral("pending"));

        // An edit to the profile is sent without the badge fields.
        relay.sent.clear();
        QVERIFY(app->auth()->updateProfile({ { "bio", "Shelves since 2001" } }));
        QVERIFY(syncOn(*svc));
        // Each PATCH of the profile, headers and body (by its Content-Length).
        const QByteArray all = relay.sent.join();
        int patched = 0;
        for (qsizetype at = all.indexOf("PATCH /rest/v1/profiles"); at >= 0;
             at = all.indexOf("PATCH /rest/v1/profiles", at + 1)) {
            const qsizetype headEnd = all.indexOf("\r\n\r\n", at);
            QVERIFY(headEnd > at);
            const QByteArray head = all.mid(at, headEnd - at).toLower();
            const qsizetype lengthAt = head.indexOf("content-length:");
            const int length = lengthAt < 0 ? 0 : head.mid(lengthAt + 15, head.indexOf("\r\n", lengthAt) - lengthAt - 15)
                                                       .trimmed().toInt();
            const QByteArray body = all.mid(headEnd + 4, length);
            QVERIFY2(body.contains("Shelves since 2001"), body.constData());
            QVERIFY2(!body.contains("verification") && !body.contains("verified_company_name"), body.constData());
            ++patched;
        }
        QVERIFY(patched > 0);

        // The server gets verification: the own status comes once the hour
        // is over, and as profiles don't change when it does, the next sync
        // pulls them all again for their badges (once).
        relay.rewriteReplies.clear();
        relay.failMatching.clear();
        hourPassed();
        QVERIFY(syncOn(*svc));
        QCOMPARE(scalar("SELECT COUNT(*) FROM meta WHERE key = 'verification_retry_at'"), 0);
        QCOMPARE(app->profiles()->ownVerification().value("state").toString(), QStringLiteral("unverified"));
        const auto profilesCursor = [this] {
            QSqlQuery q = Database::prepared("SELECT cursor FROM sync_state WHERE table_name = 'profiles'");
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        QCOMPARE(profilesCursor(), QStringLiteral("1970-01-01T00:00:00+00:00"));
        QVERIFY(syncOn(*svc));
        QVERIFY(profilesCursor().startsWith(QString::number(QDate::currentDate().year())));
        QCOMPARE(app->profiles()->publicProfile(me).value("verification").toString(), QStringLiteral("none"));
        QVERIFY(syncOn(*svc));
        QVERIFY(profilesCursor().startsWith(QString::number(QDate::currentDate().year())));
        svc->signOut();
        relay.stop();
    }

    // The first sync that finds verification on the server is cut short (the
    // person signs out, or closes the app) after the own request answered:
    // the next runs still pull every profile again for its badge.
    void verificationFoundInARunCutShort()
    {
        app->online()->signOut();
        Relay relay;
        relay.rewriteReplies = { { "\"verification\":", "\"xerification\":" },
                                 { "\"verified_company_name\":", "\"xerified_company_name\":" } };
        relay.failMatching = { "/rest/v1/employer_verifications" };
        relay.failure = Relay::Failure::Status;
        relay.failStatus = 404;
        auto svc = serviceThrough(relay);
        QVERIFY(svc);
        const QString email = "cutshort." + runTag + "@example.com";
        svc->createAccount("Cut Short Shop", email, password, "employer", QDate::currentDate().year() - 31);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        QVERIFY(syncOn(*svc));
        QCOMPARE(app->profiles()->publicProfile(app->session()->currentUserId()).value("verification").toString(),
                 QString());

        // The server gets verification (and the hour after the 404 is over);
        // the jobs pull, after the own request, hangs, and the person signs out.
        relay.rewriteReplies.clear();
        relay.failMatching.clear();
        Database::exec(QStringLiteral("DELETE FROM meta WHERE key = 'verification_retry_at'"));
        relay.delayMatching = { "GET /rest/v1/jobs" };
        relay.delayMs = 8000;
        QVERIFY(waitUntil([&] { return !svc->engine()->busy(); }));
        svc->syncNow();
        QVERIFY(waitUntil([&] { return scalar("SELECT COUNT(*) FROM own_verification") == 1; }, 20000));
        QVERIFY(svc->engine()->busy());
        svc->signOut();
        relay.delayMatching.clear();
        QTest::qWait(8500);

        relay.sent.clear();
        svc->signIn(email, password);
        QVERIFY(waitForAccount(svc.get(), [&] { return !svc->working() && svc->active(); }));
        for (int i = 0; i < 3; ++i) QVERIFY(syncOn(*svc));
        // Every profile was pulled again (from the start), not only those
        // changed lately, which a pull reads anyway.
        bool fromStart = false;
        for (const QByteArray& data : std::as_const(relay.sent))
            fromStart = fromStart || (data.startsWith("GET /rest/v1/profiles?") && data.contains("updated_at=gt.1970-01-01"));
        QVERIFY(fromStart);
        QCOMPARE(app->profiles()->publicProfile(app->session()->currentUserId()).value("verification").toString(),
                 QStringLiteral("none"));
        svc->signOut();
        relay.stop();
    }

    // The reconcile reads every job id this account can see, 1000 a request.
    // It paged by offset: a job hidden on the server between two requests
    // moved the next page back by one, so that page's first id was never
    // read, and its job was deleted here although the server still had it.
    void reconcileReadsEveryIdWhenAJobGoesBetweenPages()
    {
        QStringList ids;
        for (int i = 0; i < 1500; ++i) ids << QUuid::createUuid().toString(QUuid::WithoutBraces);
        std::sort(ids.begin(), ids.end());   // as the server orders uuids
        const QString hiddenMeanwhile = ids.at(10), firstOfPageTwo = ids.at(1000);
        FakeAuth fake;
        int pages = 0;
        fake.rest = [&](const QString& path) -> std::optional<QByteArray> {
            if (!path.startsWith("/rest/v1/jobs?")) return std::nullopt;
            const QUrlQuery q(QUrl(path).query());
            if (q.queryItemValue("select") != "id" || q.queryItemValue("order") != "id") return std::nullopt;
            // The first page is read with the job there; it is hidden before the next.
            const bool first = q.queryItemValue("offset").toInt() == 0 && !q.hasQueryItem("id");
            QStringList visible = ids;
            if (!first) visible.removeOne(hiddenMeanwhile);
            const QString after = q.queryItemValue("id", QUrl::FullyDecoded);
            if (after.startsWith("gt."))
                visible.erase(visible.begin(), std::upper_bound(visible.begin(), visible.end(), after.mid(3)));
            visible = visible.mid(q.queryItemValue("offset").toInt(), q.queryItemValue("limit").toInt());
            ++pages;
            QJsonArray rows;
            for (const QString& id : std::as_const(visible)) rows.append(QJsonObject{ { "id", id } });
            return QJsonDocument(rows).toJson(QJsonDocument::Compact);
        };
        QVERIFY(fake.listen(QHostAddress::LocalHost));
        SupabaseClient client(QUrl(QStringLiteral("http://127.0.0.1:%1").arg(fake.serverPort())), QStringLiteral("anon"));
        bool signedIn = false;
        client.signIn(fake.email, password, [&](const SupabaseClient::Reply& r) { signedIn = r.ok(); });
        QVERIFY(waitUntil([&] { return signedIn; }));

        // Someone else's job, synced, that nothing here refers to.
        const QString owner = QUuid::createUuid().toString(QUuid::WithoutBraces);
        QSqlQuery u = Database::prepared(QStringLiteral(
            "INSERT INTO users(email, full_name, password_hash, role, created_at, remote_id) "
            "VALUES(:e, 'Page Two Employer', '!', 'employer', 0, :r)"));
        u.bindValue(QStringLiteral(":e"), owner + QStringLiteral("@users.gigvanta.invalid"));
        u.bindValue(QStringLiteral(":r"), owner);
        QVERIFY2(u.exec(), qPrintable(u.lastError().text()));
        const int employerId = u.lastInsertId().toInt();
        QSqlQuery j = Database::prepared(QStringLiteral(
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, duration, "
            "created_at, remote_id, dirty) VALUES(:e, 'Page two job', 'x', 'Other', 'Praha', 'fixed', 100, '1 h', 0, :r, 0)"));
        j.bindValue(QStringLiteral(":e"), employerId);
        j.bindValue(QStringLiteral(":r"), firstOfPageTwo);
        QVERIFY2(j.exec(), qPrintable(j.lastError().text()));
        auto cleanup = qScopeGuard([&] {
            Database::exec(QStringLiteral("DELETE FROM jobs WHERE remote_id = '%1'").arg(firstOfPageTwo));
            Database::exec(QStringLiteral("DELETE FROM users WHERE id = %1").arg(employerId));
            client.signOut();
        });

        SyncEngine engine(&client);
        engine.setLocalUserId(-1);
        bool done = false, ok = false;
        engine.reconcile(QStringLiteral("jobs"), [&](bool r) { ok = r; done = true; });
        QVERIFY(waitUntil([&] { return done; }));
        QVERIFY(ok);
        QCOMPARE(pages, 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE remote_id = '%1'").arg(firstOfPageTwo)), 1);
    }
    // Nothing set on the server is nothing here: no shortlist, no
    // confirmation and no schedule, never '' or the time of the pull.
    void nullShortlistStaysEmpty()
    {
        QVERIFY(need("employerCompletesAndBothReview"));
        signIn(workerEmail);
        QVERIFY(sync());
        const QString job = QString::number(jobIdByTitle(jobTitle));
        QCOMPARE(scalar("SELECT COUNT(*) FROM applications WHERE shortlisted_at IS NULL AND job_id = " + job), 1);
        const int reviews = scalar("SELECT COUNT(*) FROM reviews WHERE job_id = " + job);
        QVERIFY(reviews > 0);
        // The worker confirmed this job (the employer's review waited for
        // it), so its reviews are marked; work never confirmed stays empty
        // (cancelledWorkReachesTheServerAndTheOtherSide).
        QCOMPARE(scalar("SELECT COUNT(*) FROM reviews WHERE confirmed_job = 1 AND job_id = " + job), reviews);
        QCOMPARE(scalar("SELECT COUNT(*) FROM applications WHERE cancel_reason IS NULL AND cancelled_by IS NULL "
                        "AND job_id = " + job), 1);
        QCOMPARE(scalar("SELECT COUNT(*) FROM jobs WHERE schedule_kind IS NULL AND start_date IS NULL "
                        "AND end_date IS NULL AND weekdays IS NULL AND start_time IS NULL AND end_time IS NULL "
                        "AND id = " + job), 1);
    }

    // A copy that 1.2 synced holds no schedules or shortlists, and its pulls
    // went past the rows that have them: after the upgrade, one sync brings
    // them in.
    void upgradeRepullsSchedules()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to change the server's copy");
        QVERIFY(need("workerSeesJobsAndApplies"));
        const auto [jobRid, appRid] = jobWithApplication("Saturday garden " + runTag);
        QVERIFY(!jobRid.isEmpty() && !appRid.isEmpty());
        // On the website: the employer says when the work is and shortlists the worker.
        QCOMPARE(server("PATCH", "jobs", "id=eq." + jobRid,
                        { { "schedule_kind", "weekly" }, { "weekdays", QJsonArray{ 6 } },
                          { "start_time", "09:00" }, { "end_time", "13:00" } }).size(), 1);
        QCOMPARE(server("PATCH", "applications", "id=eq." + appRid,
                        { { "shortlisted_at", QDateTime::currentDateTimeUtc().toString(Qt::ISODate) } }).size(), 1);
        // 1.2 pulls both rows and keeps neither field.
        QVERIFY(sync());
        QVERIFY(downgradeToV15());

        QVERIFY(Migrations::migrate());
        QVERIFY(sync());
        const QString job = QString::number(localIdByRemote("jobs", jobRid));
        QCOMPARE(localText("SELECT schedule_kind FROM jobs WHERE id = " + job), QStringLiteral("weekly"));
        QCOMPARE(localText("SELECT weekdays FROM jobs WHERE id = " + job), QStringLiteral("6"));
        QCOMPARE(localText("SELECT start_time FROM jobs WHERE id = " + job), QStringLiteral("09:00:00"));
        QCOMPARE(localText("SELECT end_time FROM jobs WHERE id = " + job), QStringLiteral("13:00:00"));
        QCOMPARE(localText("SELECT start_date FROM jobs WHERE id = " + job), QStringLiteral("(null)"));
        QCOMPARE(localText("SELECT end_date FROM jobs WHERE id = " + job), QStringLiteral("(null)"));
        QCOMPARE(scalar("SELECT COUNT(*) FROM applications WHERE shortlisted_at > 0 AND remote_id = '" + appRid + "'"), 1);
        QCOMPARE(scalar("SELECT COUNT(*) FROM meta WHERE key = 'sync_backfill_v16'"), 0);
    }

    // A shortlisted application is still pending; the shortlist is a mark
    // on it, at the server's time.
    void shortlistedStaysPending()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to change the server's copy");
        QVERIFY(need("workerSeesJobsAndApplies"));
        const auto [jobRid, appRid] = jobWithApplication("Shortlist check " + runTag);
        QVERIFY(!appRid.isEmpty());
        const QJsonArray rows = server("PATCH", "applications", "id=eq." + appRid,
                                       { { "shortlisted_at", QDateTime::currentDateTimeUtc().toString(Qt::ISODate) } });
        QCOMPARE(rows.size(), 1);
        const qint64 at = SyncEngine::parseTime(rows.first().toObject().value("shortlisted_at").toString());
        QVERIFY(sync());
        const QString local = QString::number(localIdByRemote("applications", appRid));
        QCOMPARE(localText("SELECT status FROM applications WHERE id = " + local), QStringLiteral("pending"));
        QCOMPARE(localText("SELECT shortlisted_at FROM applications WHERE id = " + local), QString::number(at));
    }
    // A schedule set in the app reaches the server as the server keeps it;
    // one changed on the website reaches the app; an edit of something else
    // sends only that.
    void scheduleRoundTrip()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        Relay relay;
        auto svc = signedInThrough(relay, employerEmail);
        QVERIFY(svc);
        auto done = qScopeGuard([&] { svc->signOut(); relay.stop(); });
        const QString title = "Saturday stocktaking " + runTag;
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Counting the shelves" },
                                                { "category", "Retail assistance" }, { "location", "Praha 2" },
                                                { "paymentType", "hourly" }, { "payment", 210 },
                                                { "duration", "Every Saturday, 9:00–13:00" } });
        QVERIFY(id > 0);
        QVERIFY(run(QStringLiteral("UPDATE jobs SET schedule_kind = 'weekly', weekdays = '6', start_time = '09:00:00', "
                                   "end_time = '13:00:00' WHERE id = %1").arg(id)));
        QVERIFY(syncOn(*svc));
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());
        const QJsonObject stored = server("GET", "jobs", "select=*&id=eq." + rid).first().toObject();
        QCOMPARE(stored.value("schedule_kind").toString(), QStringLiteral("weekly"));
        QCOMPARE(stored.value("weekdays").toArray(), QJsonArray{ 6 });
        QCOMPARE(stored.value("start_time").toString(), QStringLiteral("09:00:00"));
        QCOMPARE(stored.value("end_time").toString(), QStringLiteral("13:00:00"));
        QVERIFY(stored.value("start_date").isNull() && stored.value("end_date").isNull());

        // On the website: the work now ends at 14:00.
        QCOMPARE(server("PATCH", "jobs", "id=eq." + rid, { { "end_time", "14:00" } }).size(), 1);
        QVERIFY(syncOn(*svc));
        QCOMPARE(localText(QStringLiteral("SELECT end_time FROM jobs WHERE id = %1").arg(id)), QStringLiteral("14:00:00"));

        app->jobs()->updateJob(id, { { "title", title + " and tidying" } });
        relay.sent.clear();
        QVERIFY(syncOn(*svc));
        QCOMPARE(onlyBody(relay, "PATCH /rest/v1/jobs?"), (QJsonObject{ { "title", title + " and tidying" } }));
        QCOMPARE(server("GET", "jobs", "select=end_time&id=eq." + rid).first().toObject().value("end_time").toString(),
                 QStringLiteral("14:00:00"));
    }

    // A job without times is sent with nulls, never "": Flexible has only
    // its kind, and a draft from before the upgrade has none of the six.
    void postWithoutScheduleSendsNulls()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        Relay relay;
        auto svc = signedInThrough(relay, employerEmail);
        QVERIFY(svc);
        auto done = qScopeGuard([&] { svc->signOut(); relay.stop(); });
        QSignalSpy rejected(svc->engine(), &SyncEngine::rejected);
        const QString flexible = "Flexible errands " + runTag;
        const int id = app->jobs()->createJob({ { "title", flexible }, { "description", "Errands when it suits you" },
                                                { "category", "Freelancing" }, { "location", "Praha 3" },
                                                { "paymentType", "fixed" }, { "payment", 400 },
                                                { "duration", "Flexible hours" } });
        QVERIFY(id > 0);
        QVERIFY(run(QStringLiteral("UPDATE jobs SET schedule_kind = 'flexible' WHERE id = %1").arg(id)));
        relay.sent.clear();
        QVERIFY(syncOn(*svc));
        QVERIFY(!remoteId("jobs", id).isEmpty());
        QCOMPARE(fieldsOf(postedJob(relay, flexible), scheduleKeys),
                 (QJsonObject{ { "schedule_kind", "flexible" }, { "start_date", QJsonValue() },
                               { "end_date", QJsonValue() }, { "weekdays", QJsonValue() },
                               { "start_time", QJsonValue() }, { "end_time", QJsonValue() } }));

        // A draft that 1.2 saved, published after the upgrade.
        const QString draft = "Draft from before " + runTag;
        QVERIFY(downgradeToV15());
        QSqlQuery insert = Database::prepared(QStringLiteral(
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, duration, "
            "status, created_at) VALUES(:e, :t, 'Saved as a draft in 1.2', 'Tutoring', 'Praha 1', 'hourly', 250, "
            "'2 h', 'draft', :c)"));
        insert.bindValue(":e", app->session()->currentUserId());
        insert.bindValue(":t", draft);
        insert.bindValue(":c", QDateTime::currentSecsSinceEpoch());
        QVERIFY2(insert.exec(), qPrintable(insert.lastError().text()));
        const int draftId = insert.lastInsertId().toInt();
        QVERIFY(Migrations::migrate());
        QVERIFY(app->jobs()->setJobStatus(draftId, "open"));
        relay.sent.clear();
        QVERIFY(syncOn(*svc));
        QVERIFY(!remoteId("jobs", draftId).isEmpty());
        QJsonObject nulls;
        for (const QString& k : scheduleKeys) nulls.insert(k, QJsonValue());
        QCOMPARE(fieldsOf(postedJob(relay, draft), scheduleKeys), nulls);
        QCOMPARE(rejected.count(), 0);
    }

    // An edit made in 1.2 and not yet sent, of a job whose schedule was then
    // set on the website: after the upgrade it sends the edit alone, and the
    // schedule stays (and shows here).
    void offlineEditFromBeforeTheUpgradeKeepsTheSchedule()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to change the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        Relay relay;
        auto svc = signedInThrough(relay, employerEmail);
        QVERIFY(svc);
        auto done = qScopeGuard([&] { svc->signOut(); relay.stop(); });
        const QString title = "Weekend shelf filling " + runTag;
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Filling shelves" },
                                                { "category", "Retail assistance" }, { "location", "Praha 4" },
                                                { "paymentType", "hourly" }, { "payment", 190 },
                                                { "duration", "Weekends" } });
        QVERIFY(id > 0);
        QVERIFY(syncOn(*svc));
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());

        QVERIFY(downgradeToV15());
        QVERIFY(run(QStringLiteral("UPDATE jobs SET title = '%1, 2 people' WHERE id = %2").arg(title).arg(id)));
        QCOMPARE(server("PATCH", "jobs", "id=eq." + rid,
                        { { "schedule_kind", "weekly" }, { "weekdays", QJsonArray{ 6, 7 } },
                          { "start_time", "08:00" }, { "end_time", "12:00" } }).size(), 1);

        QVERIFY(Migrations::migrate());
        relay.sent.clear();
        QVERIFY(syncOn(*svc));
        QCOMPARE(onlyBody(relay, "PATCH /rest/v1/jobs?"), (QJsonObject{ { "title", title + ", 2 people" } }));
        const QJsonObject stored = server("GET", "jobs", "select=*&id=eq." + rid).first().toObject();
        QCOMPARE(stored.value("title").toString(), title + ", 2 people");
        QCOMPARE(stored.value("schedule_kind").toString(), QStringLiteral("weekly"));
        QCOMPARE(stored.value("weekdays").toArray(), (QJsonArray{ 6, 7 }));
        QCOMPARE(localText(QStringLiteral("SELECT schedule_kind || ' ' || weekdays || ' ' || start_time || '-' || end_time "
                                          "FROM jobs WHERE id = %1").arg(id)),
                 QStringLiteral("weekly 6,7 08:00:00-12:00:00"));
        QCOMPARE(scalar("SELECT COUNT(*) FROM jobs WHERE dirty = 1 AND id = " + QString::number(id)), 0);
    }

    // The same, for a job whose edit is older than the record of the
    // server's values (a copy from before 1.1 that never sent it): with no
    // record, the push sends every field, so an emptied field gets there
    // too, and the schedule set on the website goes back as it is.
    void unsentEditWithoutAServerRecordStillEmptiesAField()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to change the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        Relay relay;
        auto svc = signedInThrough(relay, employerEmail);
        QVERIFY(svc);
        auto done = qScopeGuard([&] { svc->signOut(); relay.stop(); });
        const QString title = "Shop window cleaning " + runTag;
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Cleaning the shop windows" },
                                                { "category", "Retail assistance" }, { "location", "Praha 5" },
                                                { "paymentType", "hourly" }, { "payment", 180 },
                                                { "skills", "Ladder work" }, { "duration", "Weekends" } });
        QVERIFY(id > 0);
        QVERIFY(syncOn(*svc));
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());
        QCOMPARE(server("GET", "jobs", "select=skills&id=eq." + rid).first().toObject().value("skills").toString(),
                 QStringLiteral("Ladder work"));

        QVERIFY(downgradeToV15());
        QVERIFY(run("DELETE FROM sync_base WHERE table_name = 'jobs' AND remote_id = '" + rid + "'"));
        QVERIFY(run(QStringLiteral("UPDATE jobs SET skills = '' WHERE id = %1").arg(id)));
        QCOMPARE(server("PATCH", "jobs", "id=eq." + rid,
                        { { "schedule_kind", "weekly" }, { "weekdays", QJsonArray{ 6, 7 } },
                          { "start_time", "08:00" }, { "end_time", "12:00" } }).size(), 1);

        QVERIFY(Migrations::migrate());
        QVERIFY(syncOn(*svc));
        const QJsonObject stored = server("GET", "jobs", "select=*&id=eq." + rid).first().toObject();
        QVERIFY2(stored.value("skills").toString().isEmpty(),
                 qPrintable("skills on the server: " + stored.value("skills").toString()));
        QCOMPARE(stored.value("schedule_kind").toString(), QStringLiteral("weekly"));
        QCOMPARE(stored.value("weekdays").toArray(), (QJsonArray{ 6, 7 }));
        QCOMPARE(stored.value("start_time").toString(), QStringLiteral("08:00:00"));
        QCOMPARE(stored.value("end_time").toString(), QStringLiteral("12:00:00"));
        QCOMPARE(localText(QStringLiteral("SELECT schedule_kind || ' ' || weekdays || ' ' || start_time || '-' || end_time "
                                          "FROM jobs WHERE id = %1").arg(id)),
                 QStringLiteral("weekly 6,7 08:00:00-12:00:00"));
        QCOMPARE(scalar("SELECT COUNT(*) FROM jobs WHERE dirty = 1 AND id = " + QString::number(id)), 0);
    }
    // A job open to under-18s with an evening shift past 22:00: the form
    // marks it, and should one get past it (a copy without that check), the
    // server refuses it (youth_hours) and the app says why.
    void youthRefusalShowsItsText()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        signIn(employerEmail);
        const QString title = "Late kitchen shift " + runTag;
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVariantMap fields{ { "title", title }, { "description", "Washing up after dinner" },
                            { "category", "Retail assistance" }, { "location", "Praha 2" },
                            { "paymentType", "hourly" }, { "payment", 220 }, { "minAge", 15 },
                            { "scheduleKind", "once" },
                            { "startDate", schedule::pragueToday().addDays(10).toString(Qt::ISODate) },
                            { "startTime", "18:00" }, { "endTime", "23:00" } };
        QCOMPARE(app->jobs()->fieldErrors(fields).value("endTime").toString(),
                 SafetyService::refusalText(QStringLiteral("youth_hours")));
        QCOMPARE(app->jobs()->createJob(fields), -1);
        fields.insert("endTime", "22:00");
        const int id = app->jobs()->createJob(fields);
        QVERIFY(id > 0);
        QVERIFY(run(QStringLiteral("UPDATE jobs SET end_time = '23:00:00' WHERE id = %1").arg(id)));
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), SafetyService::refusalText(QStringLiteral("youth_hours")));
        QVERIFY(rejected.first().first().toString().contains(QLatin1String("18 or over")));
        QCOMPARE(jobIdByTitle(title), 0);
    }

    // Opening again a job whose last day has passed: the server refuses
    // (job_ended), the job stays closed, and the app says to move its dates.
    void endedReopenShowsItsText()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        Relay relay;
        auto svc = signedInThrough(relay, employerEmail);
        QVERIFY(svc);
        auto done = qScopeGuard([&] { svc->signOut(); relay.stop(); });
        const QString title = "Christmas market stall " + runTag;
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Selling mulled wine" },
                                                { "category", "Retail assistance" }, { "location", "Praha 1" },
                                                { "paymentType", "hourly" }, { "payment", 230 }, { "minAge", 18 },
                                                { "scheduleKind", "once" },
                                                { "startDate", schedule::pragueToday().addDays(2).toString(Qt::ISODate) },
                                                { "startTime", "10:00" }, { "endTime", "14:00" } });
        QVERIFY(id > 0);
        QVERIFY(app->jobs()->setJobStatus(id, "closed"));
        QVERIFY(syncOn(*svc));
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());

        // Its day has passed by the time it is opened again.
        relay.failMatching = { "PATCH /rest/v1/jobs?id=eq." + rid.toUtf8() };
        relay.failure = Relay::Failure::Status;
        relay.failStatus = 403;
        relay.failHint = "job_ended";
        QSignalSpy rejected(svc->engine(), &SyncEngine::rejected);
        QVERIFY(app->jobs()->setJobStatus(id, "open"));
        QVERIFY(syncOn(*svc));
        QCOMPARE(relay.failed, 1);
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(),
                 QStringLiteral("This job's last day has passed. Change the dates before you open it again."));
        QCOMPARE(localText(QStringLiteral("SELECT status FROM jobs WHERE id = %1").arg(id)), QStringLiteral("closed"));
    }

    // New times for a job someone under 18 is working on: the server refuses
    // them whatever the minimum age (youth_hours_started), and the app says
    // why and what to do instead of only "couldn't be saved".
    void startedYouthRefusalShowsItsText()
    {
        QVERIFY(need("employerSignsUpAndPosts"));
        Relay relay;
        auto svc = signedInThrough(relay, employerEmail);
        QVERIFY(svc);
        auto done = qScopeGuard([&] { svc->signOut(); relay.stop(); });
        const QString title = "Stocktaking evening " + runTag;
        const QString day = schedule::pragueToday().addDays(3).toString(Qt::ISODate);
        const int id = app->jobs()->createJob({ { "title", title }, { "description", "Counting the shelves" },
                                                { "category", "Retail assistance" }, { "location", "Praha 1" },
                                                { "paymentType", "hourly" }, { "payment", 230 }, { "minAge", 18 },
                                                { "scheduleKind", "once" }, { "startDate", day },
                                                { "startTime", "14:00" }, { "endTime", "18:00" } });
        QVERIFY(id > 0);
        QVERIFY(syncOn(*svc));
        const QString rid = remoteId("jobs", id);
        QVERIFY(!rid.isEmpty());

        relay.failMatching = { "PATCH /rest/v1/jobs?id=eq." + rid.toUtf8() };
        relay.failure = Relay::Failure::Status;
        relay.failStatus = 403;
        relay.failHint = "youth_hours_started";
        QSignalSpy rejected(svc->engine(), &SyncEngine::rejected);
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(id, { { "scheduleKind", "once" }, { "startDate", day },
                                     { "startTime", "18:00" }, { "endTime", "23:00" } });
        QCOMPARE(failed.count(), 0);
        QVERIFY(syncOn(*svc));
        QCOMPARE(relay.failed, 1);
        QCOMPARE(rejected.count(), 1);
        QCOMPARE(rejected.first().first().toString(), SafetyService::refusalText(QStringLiteral("youth_hours_started")));
        QVERIFY(rejected.first().first().toString().contains(QLatin1String("confirm completion")));
        QCOMPARE(localText(QStringLiteral("SELECT end_time FROM jobs WHERE id = %1").arg(id)), QStringLiteral("18:00:00"));
    }

    // Work under way that the worker cancels here reaches the server with
    // its reason; the server says who cancelled, records no payment and
    // tells the employer, whose copy shows it (the server's
    // 20261224200000_review_safety.sql).
    void cancelledWorkReachesTheServerAndTheOtherSide()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to read the server's copy");
        QVERIFY(need("employerSignsUpAndPosts"));
        const QString title = "Cancelled stock run " + runTag;
        const auto ids = jobWithApplication(title);
        QVERIFY(!ids.first.isEmpty() && !ids.second.isEmpty());

        signIn(employerEmail);
        QVERIFY(sync());
        const int appId = localIdByRemote("applications", ids.second);
        QVERIFY(appId > 0);
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        QVERIFY(sync());

        QVERIFY(signInScheduleWorker());
        QVERIFY(sync());
        const int mine = localIdByRemote("applications", ids.second);
        QVERIFY(mine > 0);
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->cancelWork(mine, "  I fell\n ill ");
        QCOMPARE(failed.count(), 0);
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);
        const QJsonObject row = server("GET", "applications", "id=eq." + ids.second).first().toObject();
        QCOMPARE(row.value("status").toString(), QStringLiteral("cancelled"));
        QCOMPARE(row.value("cancel_reason").toString(), QStringLiteral("I fell ill"));
        QCOMPARE(row.value("cancelled_by").toString(), QStringLiteral("worker"));
        QVERIFY(server("GET", "transactions", "application_id=eq." + ids.second).isEmpty());
        // Cancelled is final here too, and nobody reviews it.
        app->applications()->cancelWork(mine, "");
        QCOMPARE(failed.count(), 1);
        QVERIFY(sync());
        QCOMPARE(localText(QStringLiteral("SELECT status || ':' || cancelled_by FROM applications WHERE id = %1").arg(mine)),
                 QStringLiteral("cancelled:worker"));

        signIn(employerEmail);
        QVERIFY(sync());
        app->receivedApps()->refresh();
        bool seen = false;
        for (int i = 0; i < app->receivedApps()->rowCount(); ++i) {
            const QVariantMap a = app->receivedApps()->get(i);
            if (a.value("jobTitle").toString() != title) continue;
            QCOMPARE(a.value("status").toString(), QStringLiteral("cancelled"));
            QCOMPARE(a.value("cancelledBy").toString(), QStringLiteral("worker"));
            QCOMPARE(a.value("cancelReason").toString(), QStringLiteral("I fell ill"));
            QCOMPARE(a.value("workerConfirmed").toBool(), false);
            QCOMPARE(localText(QStringLiteral("SELECT worker_confirmed_at FROM applications WHERE id = %1")
                                   .arg(a.value("id").toInt())), QStringLiteral("(null)"));
            QVERIFY(!app->reviews()->canReview(a.value("workerId").toInt(), a.value("jobId").toInt()));
            seen = true;
        }
        QVERIFY(seen);
        QCOMPARE(localText(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE title = 'Work cancelled' "
                                          "AND kind = 'application_withdrawn' AND body LIKE '%cancelled the work on \"")
                           + title + QStringLiteral("\". Reason: I fell ill'")),
                 QStringLiteral("1"));
    }

    // A review hidden after reports (or removed by a moderator) leaves the
    // copy of everyone but its writer, who keeps it flagged and shown in no
    // list; shown again by a moderator, it comes back.
    void hiddenReviewLeavesTheOtherCopies()
    {
        if (!haveServiceKey()) QSKIP("Set MW_SUPABASE_SERVICE_KEY to play the moderators");
        QVERIFY(need("employerCompletesAndBothReview"));
        signIn(workerEmail);
        QVERIFY(sync());
        const int me = app->session()->currentUserId();
        const QString rid = localText(QStringLiteral("SELECT remote_id FROM reviews WHERE target_id = %1").arg(me));
        QVERIFY(rid.size() > 30);
        // The copies of it here, and those of them a list would show.
        const QString copies = QStringLiteral("SELECT COUNT(*) FROM reviews r WHERE r.remote_id = '%1'").arg(rid);
        const QString listed = copies + SafetyService::reviewShownClause(QStringLiteral("r"));
        QCOMPARE(localText(listed), QStringLiteral("1"));
        auto restore = qScopeGuard([&] { server("PATCH", "reviews", "id=eq." + rid, { { "hidden", false } }); });

        QCOMPARE(server("PATCH", "reviews", "id=eq." + rid, { { "hidden", true } }).size(), 1);
        QVERIFY(sync());
        QCOMPARE(localText(copies), QStringLiteral("0"));       // the person it is about no longer has it

        // Its writer still has it, flagged, and no list of theirs shows it.
        signIn(employerEmail);
        QVERIFY(sync());
        QCOMPARE(localText(QStringLiteral("SELECT hidden FROM reviews WHERE remote_id = '%1'").arg(rid)),
                 QStringLiteral("1"));
        QCOMPARE(localText(listed), QStringLiteral("0"));

        // A moderator's Restore shows it again, on both copies.
        QCOMPARE(server("PATCH", "reviews", "id=eq." + rid, { { "hidden", false } }).size(), 1);
        QVERIFY(sync());
        QCOMPARE(localText(listed), QStringLiteral("1"));
        signIn(workerEmail);
        QVERIFY(sync());
        QCOMPARE(localText(listed), QStringLiteral("1"));
    }
};

QTEST_MAIN(TestOnline)
#include "tst_online.moc"
