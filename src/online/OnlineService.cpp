#include "online/OnlineService.h"

#include "core/AppLinks.h"
#include "core/Session.h"
#include "database/Database.h"
#include "online/SupabaseClient.h"
#include "online/SyncEngine.h"
#include "utils/Formatting.h"

#include <QClipboard>
#include <QDate>
#include <QGuiApplication>
#include <QRegularExpression>
#include <QScopeGuard>
#include <QSettings>
#include <QSqlQuery>
#include <QUrl>

#ifndef MW_SUPABASE_URL
#define MW_SUPABASE_URL ""
#endif
#ifndef MW_SUPABASE_ANON_KEY
#define MW_SUPABASE_ANON_KEY ""
#endif
#ifndef MW_WEBSITE_URL
#define MW_WEBSITE_URL ""
#endif

namespace mw {

namespace {

QString config(const char* env, const char* compiled)
{
    const QByteArray v = qgetenv(env);
    return v.isEmpty() ? QString::fromUtf8(compiled) : QString::fromUtf8(v);
}

constexpr int kSyncEveryMs = 20000;
constexpr int kSyncAfterChangeMs = 1200;

} // namespace

OnlineService::OnlineService(Session* session, SwitchDatabase switchDatabase, QObject* parent)
    : QObject(parent)
    , m_session(session)
    , m_switchDatabase(std::move(switchDatabase))
    , m_client(new SupabaseClient(QUrl(config("MW_SUPABASE_URL", MW_SUPABASE_URL)),
                                  config("MW_SUPABASE_ANON_KEY", MW_SUPABASE_ANON_KEY), this))
    , m_engine(new SyncEngine(m_client, this))
{
    m_periodic.setInterval(kSyncEveryMs);
    connect(&m_periodic, &QTimer::timeout, this, &OnlineService::syncNow);
    m_debounce.setSingleShot(true);
    m_debounce.setInterval(kSyncAfterChangeMs);
    connect(&m_debounce, &QTimer::timeout, this, &OnlineService::syncNow);

    connect(m_engine, &SyncEngine::busyChanged, this, &OnlineService::changed);
    connect(m_engine, &SyncEngine::synced, this, [this] { m_offline = false; m_lastError.clear(); emit changed(); });
    connect(m_engine, &SyncEngine::failed, this, [this](const QString& reason) {
        m_offline = true;
        m_lastError = reason;
        emit changed();
    });
    connect(m_engine, &SyncEngine::rejected, this, [this](const QString& reason) {
        if (m_working) m_heldRejections << reason;   // the Sign in form is still showing
        else emit rejected(reason);
    });
    connect(m_client, &SupabaseClient::sessionChanged, this, [this] {
        // The server revoked the session (e.g. password changed elsewhere).
        if (m_active && !m_client->signedIn()) signOut();
        else if (m_client->signedIn()) {
            QSettings s;
            s.setValue("online/refreshToken", m_client->refreshToken());
        }
    });
}

bool OnlineService::available() const { return m_client->configured(); }
bool OnlineService::syncing() const { return m_engine->busy(); }
QString OnlineService::email() const { return m_client->email().isEmpty() ? QSettings().value("online/email").toString() : m_client->email(); }
QString OnlineService::websiteUrl() const { return config("MW_WEBSITE_URL", MW_WEBSITE_URL); }

QString OnlineService::status() const
{
    if (!m_active) return {};
    if (m_engine->busy()) return tr("Syncing…");
    if (m_offline) return tr("Offline. Changes will sync when you're back online.");
    if (!m_engine->lastSynced().isValid()) return tr("Waiting to sync");
    return tr("Synced %1").arg(fmt::relativeTime(m_engine->lastSynced().toSecsSinceEpoch()));
}

void OnlineService::setWorking(bool on)
{
    if (m_working == on) return;
    m_working = on;
    emit changed();
}

QString OnlineService::friendlyAuthError(int status, const QString& error) const
{
    if (status == 0) return tr("Can't reach Gigvanta. Check your internet connection.");
    if (error.contains(QLatin1String("Invalid login"), Qt::CaseInsensitive))
        return tr("That email and password don't match an account.");
    if (error.contains(QLatin1String("already registered"), Qt::CaseInsensitive))
        return tr("There's already an account with that email. Sign in instead.");
    if (error.contains(QLatin1String("Email not confirmed"), Qt::CaseInsensitive))
        return tr("Confirm your email address first: open the link we sent you.");
    if (error.contains(QLatin1String("Password should be"), Qt::CaseInsensitive))
        return tr("Choose a longer password (at least 8 characters).");
    if (status >= 500) return tr("Gigvanta couldn't create the account. Check your details and try again.");
    return error;
}

// ---- Accounts -------------------------------------------------------------------

void OnlineService::signIn(const QString& email, const QString& password)
{
    if (!available() || m_working) return;
    setWorking(true);
    m_client->signIn(email, password, [this, email, password](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            setWorking(false);
            const bool unknownHere = r.status == 0
                                     || r.error.contains(QLatin1String("Invalid login"), Qt::CaseInsensitive);
            if (unknownHere && m_localSignIn && m_localSignIn(email, password)) {
                emit signedInLocally();
                return;
            }
            emit signInFailed(friendlyAuthError(r.status, r.error));
            return;
        }
        enterAccount(false);
    });
}

void OnlineService::createAccount(const QString& fullName, const QString& email, const QString& password,
                                  const QString& role, int birthYear)
{
    if (!available() || m_working) return;
    // The server enforces these too, but only says "Database error" when it
    // refuses, so check here to give a clear reason.
    const int thisYear = QDate::currentDate().year();
    if (fullName.trimmed().size() < 2) { emit accountCreationFailed(tr("Enter your full name.")); return; }
    if (password.size() < 8) { emit accountCreationFailed(tr("Use at least 8 characters for your password.")); return; }
    if (role == QLatin1String("worker") && (birthYear <= 0 || thisYear - birthYear - 1 < 15)) {
        emit accountCreationFailed(tr("You need to be at least 15 to join Gigvanta as a worker."));
        return;
    }
    setWorking(true);
    QVariantMap meta{ { "full_name", fullName.trimmed() }, { "role", role } };
    if (birthYear > 0) meta.insert("birth_year", birthYear);
    m_client->signUp(email, password, meta, [this, email](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            setWorking(false);
            emit accountCreationFailed(friendlyAuthError(r.status, r.error));
            return;
        }
        if (!m_client->signedIn()) {
            // The project requires email confirmation before the first sign-in.
            setWorking(false);
            emit confirmEmail(email);
            return;
        }
        enterAccount(true);
    });
}

int OnlineService::ensureLocalUser()
{
    const QString uid = m_client->userId();
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT id FROM users WHERE remote_id = :r"));
    q.bindValue(QStringLiteral(":r"), uid);
    if (q.exec() && q.next()) return q.value(0).toInt();
    // A placeholder until the first sync brings the real profile. Written under
    // the sync guard so it isn't mistaken for an edit and pushed over the
    // person's real name on the server.
    Database::exec(QStringLiteral("UPDATE sync_guard SET active = 1"));
    auto unguard = qScopeGuard([] { Database::exec(QStringLiteral("UPDATE sync_guard SET active = 0")); });
    QSqlQuery ins = Database::prepared(QStringLiteral(
        "INSERT INTO users(email, full_name, password_hash, role, avatar_color, created_at, remote_id) "
        "VALUES(:email, :name, '!', 'worker', :color, :now, :r)"));
    ins.bindValue(QStringLiteral(":email"), m_client->email());
    ins.bindValue(QStringLiteral(":name"), m_client->email().section('@', 0, 0));
    ins.bindValue(QStringLiteral(":color"), fmt::stableColor(uid));
    ins.bindValue(QStringLiteral(":now"), Database::now());
    ins.bindValue(QStringLiteral(":r"), uid);
    if (!ins.exec()) return 0;
    const int id = ins.lastInsertId().toInt();
    QSqlQuery p = Database::prepared(QStringLiteral("INSERT OR IGNORE INTO profiles(user_id) VALUES(:id)"));
    p.bindValue(QStringLiteral(":id"), id);
    p.exec();
    return id;
}

void OnlineService::enterAccount(bool firstTime, bool announce)
{
    stopWaitingForLink();   // never resolve a link against another account's copy
    const QString uid = m_client->userId();
    QSettings s;
    s.setValue("online/userId", uid);
    s.setValue("online/email", m_client->email());
    s.setValue("online/refreshToken", m_client->refreshToken());

    m_switchDatabase(QStringLiteral("online-%1.db").arg(uid), true);
    const int me = ensureLocalUser();
    m_engine->setLocalUserId(me);
    m_active = true;
    emit changed();

    // First sync pulls our profile (name, role) before the UI opens.
    auto openUi = [this, me, firstTime, announce] {
        QSqlQuery u = Database::prepared(QStringLiteral("SELECT full_name, email, role FROM users WHERE id = :id"));
        u.bindValue(QStringLiteral(":id"), me);
        if (u.exec() && u.next())
            m_session->setCurrentUser(me, u.value(0).toString(), m_client->email(), u.value(2).toString());
        setWorking(false);
        m_periodic.start();
        if (announce) emit signedIn(firstTime);
        for (const QString& reason : std::exchange(m_heldRejections, {})) emit rejected(reason);
        if (!m_pendingLink.isEmpty()) openLink(std::exchange(m_pendingLink, {}));
    };
    auto once = std::make_shared<QMetaObject::Connection>();
    auto failOnce = std::make_shared<QMetaObject::Connection>();
    *once = connect(m_engine, &SyncEngine::synced, this, [=] {
        disconnect(*once); disconnect(*failOnce); openUi();
    });
    *failOnce = connect(m_engine, &SyncEngine::failed, this, [=] {
        disconnect(*once); disconnect(*failOnce); openUi();   // work offline from the cached copy
    });
    m_engine->sync();
}

void OnlineService::resumeOnStartup()
{
    QSettings s;
    const QString uid = s.value("online/userId").toString();
    const QString token = s.value("online/refreshToken").toString();
    if (!available() || uid.isEmpty() || token.isEmpty()) return;

    setWorking(true);
    m_client->resume(token, [this, uid](const SupabaseClient::Reply& r) {
        if (r.ok()) { enterAccount(false, false); return; }
        if (r.status >= 400 && r.status < 500) {
            // The session ended (signed out elsewhere, password changed).
            QSettings().remove("online/refreshToken");
            setWorking(false);
            if (!m_pendingLink.isEmpty()) askToSignInForLink();
            return;
        }
        // Offline: open the cached copy and sync once the network is back.
        m_switchDatabase(QStringLiteral("online-%1.db").arg(uid), true);
        QSqlQuery u = Database::prepared(QStringLiteral(
            "SELECT id, full_name, email, role FROM users WHERE remote_id = :r"));
        u.bindValue(QStringLiteral(":r"), uid);
        if (u.exec() && u.next()) {
            m_active = true;
            m_offline = true;
            m_engine->setLocalUserId(u.value(0).toInt());
            m_session->setCurrentUser(u.value(0).toInt(), u.value(1).toString(),
                                      QSettings().value("online/email").toString(), u.value(3).toString());
            // Keep trying: the periodic sync (and Sync now) resume the session
            // once the server can be reached, then push what was done offline.
            m_resumeToken = QSettings().value("online/refreshToken").toString();
            m_periodic.start();
        }
        setWorking(false);
        emit changed();
        if (!m_pendingLink.isEmpty()) {
            if (m_active) openLink(std::exchange(m_pendingLink, {}));   // from the cached copy, if it's there
            else askToSignInForLink();
        }
    });
}

void OnlineService::retryResume()
{
    if (m_resuming || m_resumeToken.isEmpty()) return;
    m_resuming = true;
    m_client->resume(m_resumeToken, [this](const SupabaseClient::Reply& r) {
        m_resuming = false;
        if (!m_active) return;   // signed out meanwhile
        if (r.ok()) {
            m_resumeToken.clear();
            QSettings().setValue("online/refreshToken", m_client->refreshToken());
            m_engine->sync();
            return;
        }
        if (r.status >= 400 && r.status < 500) {
            // The session ended while we were offline: sign in again.
            m_resumeToken.clear();
            emit rejected(tr("Your online session has ended. Sign in again to sync your changes."));
            signOut();
            return;
        }
        // Still offline; the next periodic sync tries again.
        m_lastError = r.error;
        emit changed();
    });
}

void OnlineService::signOut()
{
    stopWaitingForLink();
    m_resumeToken.clear();
    m_pendingLink.clear();
    m_heldRejections.clear();
    m_periodic.stop();
    m_debounce.stop();
    const bool wasActive = m_active;
    m_active = false;
    m_engine->setLocalUserId(0);   // nothing heard from the server for whoever is next
    if (m_client->signedIn()) m_client->signOut();
    QSettings s;
    s.remove("online/refreshToken");
    s.remove("online/userId");
    if (wasActive) {
        m_session->clear();
        m_switchDatabase(QString::fromLatin1(Database::kDemoFile), false);
    }
    emit changed();
}

void OnlineService::leaveOnlineMode()
{
    m_pendingLink.clear();   // a link from before must not open after a later sign-in
    if (m_active || Database::instance().fileName() != QLatin1String(Database::kDemoFile)) {
        if (m_active) signOut();
        else m_switchDatabase(QString::fromLatin1(Database::kDemoFile), false);
    }
}

void OnlineService::syncNow()
{
    if (!m_active) return;
    if (!m_client->signedIn() && !m_resumeToken.isEmpty()) { retryResume(); return; }
    m_engine->sync();
}

int OnlineService::unsyncedChanges() const
{
    return m_active ? m_engine->pendingChanges() : 0;
}

void OnlineService::scheduleSync()
{
    if (m_active) m_debounce.start();
}

// ---- Sharing ----------------------------------------------------------------

QString OnlineService::remoteIdFor(const QString& table, int localId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT remote_id FROM %1 WHERE id = :id").arg(table));
    q.bindValue(QStringLiteral(":id"), localId);
    return (q.exec() && q.next()) ? q.value(0).toString() : QString();
}

QString OnlineService::shareLink(const QString& kind, int localId) const
{
    const QString site = websiteUrl();
    if (!m_active || site.isEmpty()) return {};
    const QString rid = remoteIdFor(kind == QLatin1String("job") ? "jobs" : "users", localId);
    if (rid.isEmpty()) return {};
    QString base = site;
    if (base.contains('#')) base = base.section('#', 0, 0);
    return base + (kind == QLatin1String("job") ? "#job-" : "#profile-") + rid;
}

bool OnlineService::copyShareLink(const QString& kind, int localId)
{
    const QString link = shareLink(kind, localId);
    if (link.isEmpty()) return false;
    QGuiApplication::clipboard()->setText(link);
    return true;
}

void OnlineService::askToSignInForLink()
{
    emit rejected(tr("Sign in to your online account to open this link."));
}

void OnlineService::stopWaitingForLink()
{
    disconnect(m_linkSynced);
    disconnect(m_linkFailed);
}

void OnlineService::openLink(const QString& url)
{
    // gigvanta://, or microwork:// for links shared before the rename.
    const auto m = links::match(url.trimmed());
    if (!m.hasMatch()) { emit rejected(tr("That link isn't valid.")); return; }
    if (!available()) { emit rejected(tr("This copy of Gigvanta can't open shared links.")); return; }
    if (!m_active) {
        m_pendingLink = url.trimmed();   // opens after sign-in
        if (!m_working) askToSignInForLink();   // otherwise a sign-in is already on its way
        return;
    }

    const bool job = m.captured(1).compare(QLatin1String("job"), Qt::CaseInsensitive) == 0;
    const QString table = job ? QStringLiteral("jobs") : QStringLiteral("users");
    const QString remoteId = m.captured(2).toLower();
    auto findLocal = [table, remoteId] {
        QSqlQuery q = Database::prepared(QStringLiteral("SELECT id FROM %1 WHERE remote_id = :r").arg(table));
        q.bindValue(QStringLiteral(":r"), remoteId);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    };
    auto show = [this, job](int id) {
        emit navigateRequested((job ? QStringLiteral("jobDetail:") : QStringLiteral("user:")) + QString::number(id));
    };
    if (const int id = findLocal()) { show(id); return; }

    // Not in the local copy yet: sync, then look again.
    stopWaitingForLink();   // only the latest link waits
    if (!m_client->signedIn()) {
        emit rejected(tr("You're offline, so this link can't be opened yet. Try again when you're back online."));
        return;
    }
    // A sync that's already running started before this link and may not
    // bring its row; wait for the run queued after it.
    auto skip = std::make_shared<int>(m_engine->busy() ? 1 : 0);
    m_linkSynced = connect(m_engine, &SyncEngine::synced, this, [this, skip, findLocal, show] {
        if ((*skip)-- > 0) return;
        stopWaitingForLink();
        if (const int id = findLocal()) show(id);
        else emit rejected(tr("That link isn't available to you."));
    });
    m_linkFailed = connect(m_engine, &SyncEngine::failed, this, [this, skip] {
        if ((*skip)-- > 0) return;
        stopWaitingForLink();
        emit rejected(tr("Couldn't reach Gigvanta to open this link. Check your internet connection."));
    });
    m_engine->sync();
}

} // namespace mw
