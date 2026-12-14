#include "online/OnlineService.h"

#include "core/AppContext.h"
#include "core/AppLinks.h"
#include "core/Session.h"
#include "database/Database.h"
#include "online/SupabaseClient.h"
#include "online/SyncEngine.h"
#include "services/ApplicationsService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QClipboard>
#include <QDateTime>
#include <QGuiApplication>
#include <QJsonObject>
#include <QLocale>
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
    connect(m_engine, &SyncEngine::synced, this, [this] {
        m_offline = false;
        m_lastError.clear();
        refreshSessionFromCopy();
        emit changed();
    });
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
        if (m_active && !m_client->signedIn()) {
            QString why = tr("Your session ended: you signed out everywhere on another device, or your "
                             "password was changed. Sign in again.");
            if (m_engine->pendingChanges() > 0)
                why += QLatin1Char(' ') + tr("Changes not synced yet are kept on this computer and are sent "
                                             "the next time you sign in to this account here.");
            signOut();
            emit rejected(why);
        }
        else if (m_client->signedIn()) {
            QSettings s;
            s.setValue("online/refreshToken", m_client->refreshToken());
            // A new email (changed here, or confirmed since) is the one to show.
            if (m_active && !m_client->email().isEmpty() && s.value("online/email").toString() != m_client->email()) {
                s.setValue("online/email", m_client->email());
                emit changed();
            }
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

QString OnlineService::suspendedText(const QString& contact)
{
    if (contact.trimmed().isEmpty())
        return tr("Your account is suspended. To ask about it, write to Gigvanta support on gigvanta.eu/#/support.");
    return tr("Your account is suspended. To ask about it, write to %1.").arg(contact.trimmed());
}

// ---- Cloudflare's bot check ---------------------------------------------------

QString OnlineService::humanCheckText(const QString& reason)
{
    if (reason == QLatin1String("no_site"))
        return tr("The bot check can't be shown in this build.");
    if (reason == QLatin1String("browser"))
        return tr("Gigvanta couldn't open your web browser for the bot check. Make sure you have a default "
                  "browser, then try again.");
    if (reason == QLatin1String("timeout"))
        return tr("The bot check wasn't finished in time. Try again.");
    if (reason == QLatin1String("cancelled"))
        return tr("You cancelled the bot check. Try again when you're ready.");
    if (reason == QLatin1String("captcha_failed"))
        return tr("Gigvanta couldn't confirm that you're not a bot. Try again.");
    return tr("Gigvanta couldn't start the bot check on this computer. Try again.");
}

QUrl OnlineService::humanCheckPage() const
{
    QString site = websiteUrl().trimmed();
    if (site.contains(QLatin1Char('#'))) site = site.section(QLatin1Char('#'), 0, 0);
    if (site.contains(QLatin1Char('?'))) site = site.section(QLatin1Char('?'), 0, 0);
    if (site.isEmpty()) return {};
    QUrl base(site);
    // ".../gigvanta" is a folder, ".../index.html" a page in one.
    if (!base.path().endsWith(QLatin1Char('/')) && !base.path().section(QLatin1Char('/'), -1).contains(QLatin1Char('.')))
        base.setPath(base.path() + QLatin1Char('/'));
    const QUrl page = base.resolved(QUrl(QStringLiteral("check.html")));
    return page.isValid() && !page.host().isEmpty() ? page : QUrl();
}

void OnlineService::checkHuman(HumanCheckDone done)
{
    if (m_humanCheck) cancelHumanCheck();   // only one check at a time
    const QUrl page = humanCheckPage();
    if (page.isEmpty()) {
        done({}, QStringLiteral("no_site"));
        return;
    }
    auto* check = new HumanCheck(this, m_humanCheckOpener);
    check->setTimeoutMs(m_humanCheckTimeoutMs);
    m_humanCheck = check;
    m_humanCheckDone = std::move(done);
    auto end = [this, check](const QString& token, const QString& problem) {
        if (m_humanCheck != check) return;
        m_humanCheck = nullptr;
        check->deleteLater();
        const HumanCheckDone finished = std::exchange(m_humanCheckDone, {});
        emit humanCheckChanged();
        if (finished) finished(token, problem);
    };
    connect(check, &HumanCheck::tokenReceived, this, [end](const QString& token) { end(token, {}); });
    connect(check, &HumanCheck::failed, this, [end](const QString& reason) { end({}, reason); });
    emit humanCheckChanged();
    const QString lang = QLocale::system().language() == QLocale::Czech ? QStringLiteral("cs") : QStringLiteral("en");
    check->start(page, lang);
}

void OnlineService::cancelHumanCheck()
{
    if (m_humanCheck) m_humanCheck->cancel();
}

void OnlineService::withHumanCheck(AuthAttempt attempt, SupabaseClient::Callback done)
{
    attempt({}, [this, attempt, done](const SupabaseClient::Reply& first) {
        if (!SupabaseClient::needsHumanCheck(first)) { done(first); return; }
        checkHuman([attempt, done, first](const QString& token, const QString& problem) {
            if (!problem.isEmpty()) {
                SupabaseClient::Reply r = first;
                r.json = QJsonDocument(QJsonObject{ { "error_code", "human_check" }, { "reason", problem } });
                r.error = humanCheckText(problem);
                done(r);
                return;
            }
            // Once: a second refusal is shown (humanCheckProblem), not
            // another trip to the browser.
            attempt(token, done);
        });
    });
}

QString OnlineService::humanCheckProblem(const SupabaseClient::Reply& r)
{
    if (r.ok()) return {};
    if (r.json.object().value(QStringLiteral("error_code")).toString() == QLatin1String("human_check")) return r.error;
    if (SupabaseClient::needsHumanCheck(r)) return humanCheckText(QStringLiteral("captcha_failed"));
    return {};
}

// ---- Accounts -------------------------------------------------------------------

void OnlineService::signIn(const QString& email, const QString& password)
{
    if (!available() || m_working) return;
    setWorking(true);
    withHumanCheck([this, email, password](const QString& token, SupabaseClient::Callback done) {
        m_client->signIn(email, password, std::move(done), token);
    }, [this, email, password](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            setWorking(false);
            if (const QString why = humanCheckProblem(r); !why.isEmpty()) {
                emit signInFailed(why);
                return;
            }
            const bool unknownHere = r.status == 0
                                     || r.error.contains(QLatin1String("Invalid login"), Qt::CaseInsensitive);
            // The demo accounts have their own buttons on the sign-in page
            // and aren't accounts kept from MicroWork: opening one from here
            // and calling it "kept only on this computer, as in MicroWork"
            // misled, so say where they are instead.
            if (unknownHere && Session::isDemoEmail(email)) {
                emit signInFailed(tr("%1 is a demo account with sample data. To explore with it, choose it "
                                     "under “Or explore offline with a demo account” below.")
                                      .arg(email.trimmed().toLower()));
                return;
            }
            if (unknownHere && m_localSignIn && m_localSignIn(email, password)) {
                emit signedInLocally();
                return;
            }
            // Suspended by a Gigvanta admin (20261227100100_suspension.sql):
            // say so, with the address to write to.
            if (r.json.object().value(QStringLiteral("error_code")).toString() == QLatin1String("user_banned")
                || r.error.contains(QLatin1String("User is banned"), Qt::CaseInsensitive)) {
                m_client->publicRequest("POST", QStringLiteral("rpc/suspension_contact"), QJsonDocument(QJsonObject{}),
                                        [this](const SupabaseClient::Reply& c) {
                    // A JSON string (or null), which QJsonDocument doesn't take on its own.
                    const QString contact = c.ok()
                        ? QJsonDocument::fromJson("[" + c.body + "]").array().at(0).toString().trimmed()
                        : QString();
                    emit signInFailed(suspendedText(contact));
                });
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
    const int thisYear = SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());   // as the server counts
    if (fullName.trimmed().size() < 2) { emit accountCreationFailed(tr("Enter your full name.")); return; }
    if (password.size() < 8) { emit accountCreationFailed(tr("Use at least 8 characters for your password.")); return; }
    if (role == QLatin1String("worker") && (birthYear <= 0 || thisYear - birthYear - 1 < 15)) {
        emit accountCreationFailed(tr("You need to be at least 15 to join Gigvanta as a worker."));
        return;
    }
    // Employers are 18 or over (Czech law); the server refuses a sign-up
    // without such a year (20261224100000_minor_privacy.sql).
    if (role == QLatin1String("employer") && (birthYear <= 0 || thisYear - birthYear - 1 < 18)) {
        emit accountCreationFailed(tr("Employers on Gigvanta must be 18 or over."));
        return;
    }
    setWorking(true);
    QVariantMap meta{ { "full_name", fullName.trimmed() }, { "role", role } };
    if (birthYear > 0) meta.insert("birth_year", birthYear);
    withHumanCheck([this, email, password, meta](const QString& token, SupabaseClient::Callback done) {
        m_client->signUp(email, password, meta, std::move(done), token);
    }, [this, email](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            setWorking(false);
            const QString why = humanCheckProblem(r);
            emit accountCreationFailed(why.isEmpty() ? friendlyAuthError(r.status, r.error) : why);
            return;
        }
        if (!m_client->signedIn()) {
            // The project requires email confirmation before the first sign-in.
            setWorking(false);
            emit confirmEmail(email);
            return;
        }
        // A sign-up can hand back the session of an account a Gigvanta admin
        // suspended (20261227100100_suspension.sql): ask before opening it.
        // Suspended, the session is ended here (logout?scope=local) and the
        // sign-in page's sentence is shown, with the address to write to.
        m_client->request("POST", QStringLiteral("rpc/my_suspension"), {}, QJsonDocument(QJsonObject{}), {},
                          [this](const SupabaseClient::Reply& s) {
            if (s.ok() && s.json.isObject() && !s.json.object().isEmpty()) {
                const QString contact = s.json.object().value(QStringLiteral("contact")).toString();
                signOut();
                emit accountCreationFailed(suspendedText(contact));
                return;
            }
            // Not suspended, or not known: the server still refuses every write.
            enterAccount(true);
        });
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

void OnlineService::refreshSessionFromCopy()
{
    if (!m_active) return;
    // This copy has had the account's own profile from the server.
    Database::exec(QStringLiteral("INSERT OR IGNORE INTO meta(key, value) VALUES('account_loaded', '1')"));
    // A first sync that failed opened the account from what the copy had; a
    // later one may bring a changed name (from another device).
    const int me = m_session->currentUserId();
    if (me <= 0) return;
    QSqlQuery u = Database::prepared(QStringLiteral("SELECT full_name, role FROM users WHERE id = :id"));
    u.bindValue(QStringLiteral(":id"), me);
    if (!u.exec() || !u.next()) return;
    const QString name = u.value(0).toString();
    const QString role = u.value(1).toString();
    if (name != m_session->currentUserName() || role != m_session->currentUserRole())
        m_session->setCurrentUser(me, name, m_session->currentUserEmail(), role);
}

bool OnlineService::copyHasAccount()
{
    // Whether the open copy has ever had the account's profile from the
    // server (copies from before 'account_loaded' have synced something).
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT EXISTS(SELECT 1 FROM meta WHERE key = 'account_loaded') OR EXISTS(SELECT 1 FROM sync_state)"));
    return q.exec() && q.next() && q.value(0).toBool();
}

void OnlineService::stopWaitingForFirstSync()
{
    disconnect(m_firstSynced);
    disconnect(m_firstFailed);
}

void OnlineService::enterAccount(bool firstTime, bool announce)
{
    m_completedJobs.clear();   // local ids are another copy's
    m_reviewStats.clear();
    stopWaitingForLink();   // never resolve a link against another account's copy
    stopWaitingForFirstSync();
    const QString uid = m_client->userId();
    QSettings s;
    s.setValue("online/userId", uid);
    s.setValue("online/email", m_client->email());
    s.setValue("online/refreshToken", m_client->refreshToken());

    m_switchDatabase(QStringLiteral("online-%1.db").arg(uid), true);
    const bool loaded = copyHasAccount();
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
    m_firstSynced = connect(m_engine, &SyncEngine::synced, this, [=, this] {
        stopWaitingForFirstSync();
        openUi();
    });
    m_firstFailed = connect(m_engine, &SyncEngine::failed, this, [=, this] {
        stopWaitingForFirstSync();
        if (loaded) { openUi(); return; }   // work offline from the cached copy
        // Nothing of the account here yet, only a placeholder (no name, and
        // no role: it would open an employer as a worker). Don't open it.
        signOut();
        if (firstTime)
            emit accountCreationFailed(tr("Your account was created, but Gigvanta couldn't load it. "
                                          "Check your internet connection and sign in."));
        else
            emit signInFailed(tr("Couldn't load your account. Check your internet connection and try again."));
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
        if (!copyHasAccount()) {
            // The app was closed before the first sign-in loaded the account:
            // the copy has only a placeholder (no name, and no role: it would
            // open an employer as a worker). Don't open it; ask to sign in.
            m_switchDatabase(QString::fromLatin1(Database::kDemoFile), false);
            const QString link = m_pendingLink;
            signOut();
            m_pendingLink = link;   // still opens after the sign-in
            emit signInFailed(tr("Gigvanta couldn't load your account without an internet connection. "
                                 "Connect to the internet and sign in."));
            if (!m_pendingLink.isEmpty()) askToSignInForLink();
            return;
        }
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
    m_completedJobs.clear();
    m_reviewStats.clear();
    // A request waiting for the bot check ends with it (as cancelled).
    cancelHumanCheck();
    stopWaitingForLink();
    stopWaitingForFirstSync();
    m_resumeToken.clear();
    m_resuming = false;   // its reply is dropped with the session (SupabaseClient::signOut)
    m_pendingLink.clear();
    m_heldRejections.clear();
    m_periodic.stop();
    m_debounce.stop();
    const bool wasActive = m_active;
    m_active = false;
    m_engine->setLocalUserId(0);   // nothing heard from the server for whoever is next
    // Also when not signed in yet: drops a sign-in still on its way, and
    // every reply of this account's sync, so none reaches the next copy.
    m_client->signOut();
    QSettings s;
    s.remove("online/refreshToken");
    s.remove("online/userId");
    if (wasActive) {
        m_session->clear();
        m_switchDatabase(QString::fromLatin1(Database::kDemoFile), false);
    }
    setWorking(false);
    emit changed();
}

void OnlineService::leaveOnlineMode()
{
    m_pendingLink.clear();   // a link from before must not open after a later sign-in
    if (m_working && !m_active) signOut();   // a sign-in still on its way must not open afterwards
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

// ---- The account's own settings ---------------------------------------------

namespace {
constexpr int kMinPasswordLength = 8;
}

void OnlineService::changePassword(const QString& current, const QString& next, Done done)
{
    if (!m_active || !m_client->signedIn()) {
        done(false, tr("Connect to the internet to change your password."));
        return;
    }
    if (next.size() < kMinPasswordLength) {
        done(false, tr("Use at least 8 characters for your new password."));
        return;
    }
    if (next == current) {
        done(false, tr("Choose a password different from the one you have now."));
        return;
    }
    withHumanCheck([this, current](const QString& token, SupabaseClient::Callback then) {
        m_client->signInAgain(current, std::move(then), token);
    }, [this, next, done](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            if (const QString why = humanCheckProblem(r); !why.isEmpty()) { done(false, why); return; }
            done(false, r.status == 0 || r.status >= 500 || r.status == 429 ? friendlyAuthError(r.status, r.error)
                                                                              : tr("Your current password isn't right."));
            return;
        }
        m_client->updateUser({ { "password", next } }, [this, done](const SupabaseClient::Reply& u) {
            if (!u.ok()) { done(false, friendlyAuthError(u.status, u.error)); return; }
            done(true, tr("Password changed. Other computers signed in to your account have to sign in again "
                          "with the new one."));
        });
    });
}

void OnlineService::changeEmail(const QString& email, const QString& password, Done done)
{
    const QString wanted = email.trimmed().toLower();
    if (!m_active || !m_client->signedIn()) {
        done(false, tr("Connect to the internet to change your email."));
        return;
    }
    const int at = wanted.indexOf(QLatin1Char('@'));
    if (at <= 0 || at == wanted.size() - 1 || wanted.contains(QLatin1Char(' '))) {
        done(false, tr("Enter a valid email address."));
        return;
    }
    if (wanted == m_client->email().toLower()) {
        done(false, tr("That's the email you have now."));
        return;
    }
    withHumanCheck([this, password](const QString& token, SupabaseClient::Callback then) {
        m_client->signInAgain(password, std::move(then), token);
    }, [this, wanted, done](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            if (const QString why = humanCheckProblem(r); !why.isEmpty()) { done(false, why); return; }
            done(false, r.status == 0 || r.status >= 500 || r.status == 429 ? friendlyAuthError(r.status, r.error)
                                                                              : tr("Your password isn't right."));
            return;
        }
        m_client->updateUser({ { "email", wanted } }, [this, wanted, done](const SupabaseClient::Reply& u) {
            if (!u.ok()) {
                if (u.error.contains(QLatin1String("already been registered"), Qt::CaseInsensitive)
                    || u.error.contains(QLatin1String("already registered"), Qt::CaseInsensitive)
                    || u.error.contains(QLatin1String("email_exists"), Qt::CaseInsensitive))
                    done(false, tr("There's already an account with that email."));
                else
                    done(false, friendlyAuthError(u.status, u.error));
                return;
            }
            if (m_client->email().compare(wanted, Qt::CaseInsensitive) == 0) {
                QSettings().setValue("online/email", m_client->email());
                emit changed();
                done(true, tr("Your email is now %1. Use it to sign in.").arg(wanted));
                return;
            }
            // The server asks for the change to be confirmed first.
            done(true, tr("Almost done: open the link we sent to %1 (and, if asked, the one sent to your "
                          "current email). Until then, sign in with your current email.").arg(wanted));
        });
    });
}

void OnlineService::deleteAccount(const QString& password, Done done)
{
    if (!m_active || !m_client->signedIn()) {
        done(false, tr("Connect to the internet to delete your account."));
        return;
    }
    if (password.isEmpty()) {
        done(false, tr("Enter your password."));
        return;
    }
    m_client->request("POST", QStringLiteral("rpc/delete_my_account"), {},
                      QJsonDocument(QJsonObject{ { "p_password", password } }), {},
                      [this, done](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            done(false, r.status == 0 ? friendlyAuthError(0, r.error)
                                      : tr("Gigvanta couldn't delete your account. Try again later."));
            return;
        }
        // The function answers a JSON string ("deleted", "wrong_password", ...).
        const QString result = QString::fromUtf8(r.body.trimmed()).remove(QLatin1Char('"'));
        if (result == QLatin1String("wrong_password")) {
            done(false, tr("That password isn't right."));
            return;
        }
        if (result == QLatin1String("too_many_attempts")) {
            done(false, tr("Too many wrong passwords. Wait 15 minutes, then try again."));
            return;
        }
        if (result == QLatin1String("password_changed_recently")) {
            done(false, tr("Your password was changed less than a day ago. To keep your account safe, it can "
                           "be deleted a day after that change. Try again tomorrow."));
            return;
        }
        if (result != QLatin1String("deleted")) {
            done(false, tr("Gigvanta couldn't delete your account. Try again later."));
            return;
        }
        // Gone on the server: sign out here and remove this computer's copy.
        const QString uid = m_client->userId();
        const QString email = m_client->email();
        // Sign in no longer offers the email of an account that is gone.
        if (auto* settings = AppContext::instance()->settings();
            settings && settings->lastEmail().compare(email, Qt::CaseInsensitive) == 0)
            settings->setLastEmail(QString());
        if (auto* settings = AppContext::instance()->settings()) settings->forgetAccount(email);
        signOut();
        QSettings s;
        if (s.value("online/email").toString().compare(email, Qt::CaseInsensitive) == 0) s.remove("online/email");
        Database::removeFile(QStringLiteral("online-%1.db").arg(uid));
        done(true, tr("Your account and everything in it has been deleted."));
    });
}

void OnlineService::exportData(std::function<void(bool, const QByteArray&, const QString&)> done)
{
    if (!m_active || !m_client->signedIn()) {
        done(false, {}, tr("Connect to the internet to download your data: it's kept on Gigvanta's server."));
        return;
    }
    m_client->request("POST", QStringLiteral("rpc/export_my_data"), {}, QJsonDocument(QJsonObject{}), {},
                      [done](const SupabaseClient::Reply& r) {
        if (!r.ok() || !r.json.isObject()) {
            done(false, {}, r.status == 0 ? tr("Can't reach Gigvanta. Check your internet connection.")
                                          : tr("Gigvanta couldn't put your data together. Try again later."));
            return;
        }
        done(true, r.json.toJson(QJsonDocument::Indented), {});
    });
}

void OnlineService::sendPasswordReset(const QString& email, Done done)
{
    const QString address = email.trimmed().toLower();
    const int at = address.indexOf(QLatin1Char('@'));
    if (!available() || at <= 0 || at == address.size() - 1) {
        done(false, tr("Enter the email address you signed up with."));
        return;
    }
    if (Session::isDemoEmail(address)) {
        done(false, tr("%1 is a demo account: it has no password to reset. Choose it under “Or explore "
                       "offline with a demo account”.").arg(address));
        return;
    }
    withHumanCheck([this, address](const QString& token, SupabaseClient::Callback then) {
        m_client->recover(address, std::move(then), token);
    }, [this, address, done](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            const QString why = humanCheckProblem(r);
            done(false, why.isEmpty() ? friendlyAuthError(r.status, r.error) : why);
            return;
        }
        // The server answers the same whether or not there is such an account.
        done(true, tr("If %1 has a Gigvanta account, we've sent it an email with a code. It can take a "
                      "minute or two to arrive.").arg(address));
    });
}

void OnlineService::resetPassword(const QString& email, const QString& code, const QString& next, Done done)
{
    if (!available() || m_working) { done(false, tr("Wait until the sign-in under way has finished.")); return; }
    if (code.trimmed().isEmpty()) { done(false, tr("Enter the code from the email.")); return; }
    if (next.size() < kMinPasswordLength) {
        done(false, tr("Use at least 8 characters for your new password."));
        return;
    }
    if (m_active) signOut();
    setWorking(true);
    m_client->verifyRecovery(email.trimmed().toLower(), code, [this, next, done](const SupabaseClient::Reply& r) {
        if (!r.ok() || !m_client->signedIn()) {
            setWorking(false);
            done(false, r.status == 0 ? friendlyAuthError(0, r.error)
                                      : tr("That code isn't right or has expired. Ask for a new one."));
            return;
        }
        m_client->updateUser({ { "password", next } }, [this, done](const SupabaseClient::Reply& u) {
            if (!u.ok()) {
                // Signed in with the code, but the new password was refused:
                // nothing is open yet, so leave it at that.
                const QString why = friendlyAuthError(u.status, u.error);
                m_client->signOut();
                setWorking(false);
                done(false, why);
                return;
            }
            done(true, tr("Password changed. You're signed in."));
            enterAccount(false);
        });
    });
}

// ---- Sharing ----------------------------------------------------------------

QString OnlineService::remoteIdFor(const QString& table, int localId) const
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT remote_id FROM %1 WHERE id = :id").arg(table));
    q.bindValue(QStringLiteral(":id"), localId);
    return (q.exec() && q.next()) ? q.value(0).toString() : QString();
}

// A chat with them without a job: the one the profile's Message opens. With
// only a job's chat it opens a new one, which the limit stops (and the
// server's contact_check answers 429 then too).
bool OnlineService::hasChatWith(int localUserId) const
{
    const int me = m_session->currentUserId();
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT 1 FROM conversations WHERE ((user_a = :a AND user_b = :b) OR (user_a = :b AND user_b = :a)) "
        "AND COALESCE(job_id, 0) = 0 AND former_job_id IS NULL LIMIT 1"));
    q.bindValue(QStringLiteral(":a"), qMin(me, localUserId));
    q.bindValue(QStringLiteral(":b"), qMax(me, localUserId));
    return q.exec() && q.next();
}

void OnlineService::checkContact(int localUserId)
{
    const QString rid = m_active && m_client->signedIn() ? remoteIdFor(QStringLiteral("users"), localUserId) : QString();
    if (rid.isEmpty()) {
        emit contactChecked(localUserId, {});
        return;
    }
    m_client->request("POST", "rpc/contact_check", {}, QJsonDocument(QJsonObject{ { "p_other", rid } }), {},
                      [this, localUserId](const SupabaseClient::Reply& r) {
        // New chats are limited on the server: over the limit, say so, unless
        // the chat is already here (the limit is about starting new ones).
        // Any other failure (offline, say) leaves the server to decide when
        // the chat syncs.
        // The daily limit on new chats between young people (details minor_chat) is named.
        const bool minorChat = r.json.object().value(QStringLiteral("details")).toString() == QLatin1String("minor_chat");
        const QString hint = r.status == 429 ? (hasChatWith(localUserId) ? QString()
                                                : minorChat ? QStringLiteral("minor_chat")
                                                            : QStringLiteral("contact_rate_limit"))
                             : r.ok()        ? r.json.object().value(QStringLiteral("refusal")).toString()
                                             : QString();
        emit contactChecked(localUserId, SafetyService::refusalText(hint));
    });
}

void OnlineService::fetchCompletedJobs(int localUserId)
{
    const QString rid = m_active && m_client->signedIn() ? remoteIdFor(QStringLiteral("users"), localUserId) : QString();
    if (rid.isEmpty()) return;
    m_client->request("POST", "rpc/profile_completed_jobs", {}, QJsonDocument(QJsonObject{ { "p_user", rid } }), {},
                      [this, localUserId](const SupabaseClient::Reply& r) {
        // A server without the function (404), offline, or no number: the
        // profile keeps the copy's own count.
        if (!r.ok()) return;
        bool ok = false;
        const int n = QString::fromUtf8(r.body).trimmed().toInt(&ok);
        if (!ok || n < 0) return;
        if (m_completedJobs.value(localUserId, -1) == n) return;
        m_completedJobs.insert(localUserId, n);
        emit completedJobsChanged(localUserId, n);
    });
}

void OnlineService::fetchReviewStats(int localUserId)
{
    const QString rid = m_active && m_client->signedIn() ? remoteIdFor(QStringLiteral("users"), localUserId) : QString();
    if (rid.isEmpty()) return;
    m_client->request("POST", "rpc/profile_review_stats", {}, QJsonDocument(QJsonObject{ { "p_user", rid } }), {},
                      [this, localUserId](const SupabaseClient::Reply& r) {
        // A server without the function (404), offline, or a profile the
        // server shows no figures for: the profile keeps the copy's own.
        if (!r.ok() || !r.json.isArray() || r.json.array().isEmpty()) return;
        const QJsonObject row = r.json.array().first().toObject();
        const int n = row.value(QStringLiteral("review_count")).toInt(-1);
        if (n < 0) return;
        const double avg = n > 0 ? row.value(QStringLiteral("avg_rating")).toDouble() : 0.0;
        const QPair<double, int> now{ avg, n };
        if (m_reviewStats.value(localUserId, { 0.0, -1 }) == now) return;
        m_reviewStats.insert(localUserId, now);
        emit reviewStatsChanged(localUserId);
    });
}

void OnlineService::confirmBirthYear(int year)
{
    if (!m_active || !m_client->signedIn()) {
        emit birthYearFailed(tr("Sign in to your online account first."));
        return;
    }
    const int thisYear = SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());   // as the server counts
    if (year < thisYear - 100 || year > thisYear) {
        emit birthYearFailed(SafetyService::refusalText(QStringLiteral("bad_year")));
        return;
    }
    if (thisYear - year - 1 < 18) {
        emit birthYearFailed(SafetyService::refusalText(QStringLiteral("employer_under_18")));
        return;
    }
    m_client->request("POST", "rpc/confirm_birth_year", {}, QJsonDocument(QJsonObject{ { "p_birth_year", year } }), {},
                      [this, year](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            const QString why = SafetyService::refusalText(r.json.object().value(QStringLiteral("hint")).toString());
            emit birthYearFailed(!why.isEmpty() ? why
                                 : r.status == 0 ? tr("Can't reach Gigvanta. Check your internet connection.")
                                                 : tr("Your year of birth couldn't be saved. Try again."));
            return;
        }
        // The copy has it at once (the next sync brings the server's row);
        // written under the sync guard, so it isn't sent back as an edit.
        const int me = m_session ? m_session->currentUserId() : 0;
        if (me > 0) {
            Database::exec(QStringLiteral("UPDATE sync_guard SET active = 1"));
            QSqlQuery u = Database::prepared(QStringLiteral(
                "UPDATE profiles SET birth_year = :y WHERE user_id = :me AND birth_year IS NULL"));
            u.bindValue(QStringLiteral(":y"), year);
            u.bindValue(QStringLiteral(":me"), me);
            u.exec();
            Database::exec(QStringLiteral("UPDATE sync_guard SET active = 0"));
        }
        emit birthYearConfirmed();
        scheduleSync();
    });
}

void OnlineService::confirmCompleted(int localApplicationId, std::function<void(bool, const QString&)> done)
{
    const QString rid = m_active && m_client->signedIn() ? remoteIdFor(QStringLiteral("applications"), localApplicationId)
                                                         : QString();
    if (rid.isEmpty()) {
        done(false, tr("This job isn't on Gigvanta's server yet. Try again once it has synced."));
        return;
    }
    m_client->request("POST", "rpc/confirm_completed", {}, QJsonDocument(QJsonObject{ { "p_application", rid } }), {},
                      [this, localApplicationId, done](const SupabaseClient::Reply& r) {
        if (!r.ok()) {
            const QString hint = r.json.object().value(QStringLiteral("hint")).toString();
            done(false, hint == QLatin1String("not_completed") ? tr("This job isn't marked completed yet.")
                        : r.status == 0 ? tr("You're offline. Try again once you're connected.")
                                        : tr("Couldn't save that. Please try again."));
            return;
        }
        ApplicationsService::markConfirmed(localApplicationId);
        scheduleSync();
        done(true, {});
    });
}

QString OnlineService::websitePage(const QString& route) const
{
    // The site's address without a #part; the pages are #-routes on it.
    const QString base = websiteUrl().trimmed().section(QLatin1Char('#'), 0, 0);
    if (base.isEmpty() || route.isEmpty()) return base;
    return base + QStringLiteral("#/") + route;
}

QString OnlineService::shareLink(const QString& kind, int localId) const
{
    const QString base = websitePage(QString());
    if (!m_active || base.isEmpty()) return {};
    const QString rid = remoteIdFor(kind == QLatin1String("job") ? "jobs" : "users", localId);
    if (rid.isEmpty()) return {};
    // The website's own routes; it still opens the older #job-<uuid> and
    // #profile-<uuid> links shared before 1.2.
    return base + (kind == QLatin1String("job") ? "#/job/" : "#/profile/") + rid;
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
