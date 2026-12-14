#pragma once

#include <QHash>
#include <QObject>
#include <QPair>
#include <QPointer>
#include <QTimer>
#include <QtQml/qqmlregistration.h>
#include <functional>

#include "online/HumanCheck.h"
#include "online/SupabaseClient.h"

namespace mw {

class Session;
class SyncEngine;

// Online accounts: sign-in / sign-up against Supabase, the per-account local
// database, background sync, and share links.
//
// The server address comes from the CMake variables MW_SUPABASE_URL and
// MW_SUPABASE_ANON_KEY (or the same-named environment variables, which win).
// Without them the app runs offline with demo data only.
class OnlineService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.online.")

    Q_PROPERTY(bool available READ available CONSTANT)
    Q_PROPERTY(bool active READ active NOTIFY changed)
    Q_PROPERTY(bool working READ working NOTIFY changed)
    Q_PROPERTY(bool syncing READ syncing NOTIFY changed)
    // Signed in from the cached copy, but the server can't be reached.
    Q_PROPERTY(bool offline READ offline NOTIFY changed)
    Q_PROPERTY(QString status READ status NOTIFY changed)
    Q_PROPERTY(QString email READ email NOTIFY changed)
    Q_PROPERTY(QString websiteUrl READ websiteUrl CONSTANT)
    // Waiting for the person to pass Cloudflare's bot check in their
    // browser (a sign-in, sign-up, password check or reset the server only
    // takes with it). cancelHumanCheck() stops waiting.
    Q_PROPERTY(bool humanCheckPending READ humanCheckPending NOTIFY humanCheckChanged)

public:
    // switchDatabase(fileName, online) opens that local database and refreshes the UI.
    using SwitchDatabase = std::function<void(const QString& fileName, bool online)>;
    OnlineService(Session* session, SwitchDatabase switchDatabase, QObject* parent = nullptr);

    bool available() const;
    bool active() const { return m_active; }
    bool working() const { return m_working; }
    bool syncing() const;
    bool offline() const { return m_active && m_offline; }
    QString status() const;
    QString email() const;
    QString websiteUrl() const;
    bool humanCheckPending() const { return !m_humanCheck.isNull(); }

    Q_INVOKABLE void signIn(const QString& email, const QString& password);
    Q_INVOKABLE void createAccount(const QString& fullName, const QString& email, const QString& password,
                                   const QString& role, int birthYear);
    Q_INVOKABLE void signOut();
    Q_INVOKABLE void syncNow();
    // Local changes of the open account that haven't reached the server yet.
    Q_INVOKABLE int unsyncedChanges() const;
    // Ends the wait for the bot check; the request waiting for it fails
    // with humanCheckText("cancelled").
    Q_INVOKABLE void cancelHumanCheck();

    // Copies a web link to a job ("job") or person ("user") to the clipboard.
    // Returns false when there's nothing shareable yet (offline/demo data, not synced).
    Q_INVOKABLE bool copyShareLink(const QString& kind, int localId);
    Q_INVOKABLE QString shareLink(const QString& kind, int localId) const;
    // A page of the website (MW_WEBSITE_URL): "verification" gives
    // "<site>#/verification", an empty route the site itself; empty when this
    // build has no website.
    Q_INVOKABLE QString websitePage(const QString& route) const;

    // Asks the server whether this account may start a new chat with the
    // person (local id): online the copy doesn't know other people's ages.
    // Answers with contactChecked(localUserId, why not), the reason empty
    // when it may (also offline, or when the server can't be asked: then
    // the next sync decides, as before). The server counts checks about
    // new chats; over its limit the reason says to wait, unless a chat with
    // the person is already here.
    Q_INVOKABLE void checkContact(int localUserId);
    // The worker says a completed job happened (rpc/confirm_completed). On
    // success the copy here is marked as the server is, and done(true, "").
    void confirmCompleted(int localApplicationId, std::function<void(bool ok, const QString& message)> done);

    // The completed jobs on someone's profile (local user id) as the server
    // counts them (rpc/profile_completed_jobs): what this copy has is only
    // what the account may read, so a stranger's count would be 0. Answers
    // with completedJobsChanged; completedJobs() is the last answer, or -1.
    Q_INVOKABLE void fetchCompletedJobs(int localUserId);
    Q_INVOKABLE int completedJobs(int localUserId) const { return m_completedJobs.value(localUserId, -1); }
    // The rating and review count on someone's profile as the server counts
    // them (rpc/profile_review_stats): every shown review, as the job card
    // counts them, also those this copy holds none of (a young reviewer's,
    // which only the two people see). Answers with reviewStatsChanged;
    // reviewCount() is the last count, or -1, and reviewRating() its average.
    Q_INVOKABLE void fetchReviewStats(int localUserId);
    Q_INVOKABLE int reviewCount(int localUserId) const { return m_reviewStats.value(localUserId, { 0.0, -1 }).second; }
    Q_INVOKABLE double reviewRating(int localUserId) const { return m_reviewStats.value(localUserId, { 0.0, -1 }).first; }

    // An online employer without a year of birth (an account from before
    // sign-up asked employers for one) confirms it, once, 18 or over
    // (rpc/confirm_birth_year). Until then the server publishes none of
    // their jobs and starts no chat with anyone under 18. Answers with
    // birthYearConfirmed() or birthYearFailed(why).
    Q_INVOKABLE void confirmBirthYear(int year);

    // Handles gigvanta://job/<uuid> and gigvanta://profile/<uuid> (and the same
    // links with microwork://, shared before the rename). Without an
    // open online account the link waits until the person signs in.
    Q_INVOKABLE void openLink(const QString& url);

    // Called once at startup: reopens the last online account, if any.
    void resumeOnStartup();
    // Called by local (demo) sign-in so it never writes into an online account's copy.
    void leaveOnlineMode();
    // Debounced sync after the app changed something locally.
    void scheduleSync();

    // The open online account's own settings (Settings > Online account),
    // and a forgotten password from the Sign in page. Each calls done once,
    // with whether it worked and what to tell the person.
    using Done = std::function<void(bool ok, const QString& message)>;
    void changePassword(const QString& current, const QString& next, Done done);
    void changeEmail(const QString& email, const QString& password, Done done);
    // Deletes the account on the server (it checks the password), then
    // signs out and removes this computer's copy of it.
    void deleteAccount(const QString& password, Done done);
    // Everything the server keeps about the account, as JSON.
    void exportData(std::function<void(bool ok, const QByteArray& json, const QString& error)> done);
    // Emails a code to reset a forgotten password; then resetPassword sets
    // the new one with that code and opens the account (signedIn).
    void sendPasswordReset(const QString& email, Done done);
    void resetPassword(const QString& email, const QString& code, const QString& next, Done done);

    SyncEngine* engine() const { return m_engine; }
    SupabaseClient* client() const { return m_client; }

    // Accounts kept only on this computer (made without a server, as in
    // MicroWork 1.0.0, and carried over) aren't on the server. When the
    // server doesn't know the email and password, or can't be reached,
    // signIn tries them here: localSignIn(email, password) signs in to such
    // an account and returns true, or returns false and changes nothing.
    using LocalSignIn = std::function<bool(const QString& email, const QString& password)>;
    void setLocalSignIn(LocalSignIn localSignIn) { m_localSignIn = std::move(localSignIn); }

    // Cloudflare's bot check (see HumanCheck). The page is the website's
    // check.html; without a website (MW_WEBSITE_URL) it can't be shown.
    // checkHuman opens it in the browser and calls done(token, problem)
    // once: the pass, or a reason ("no_site", "browser", "timeout",
    // "cancelled", "listen") and no token. A new check cancels the one
    // before. The auth calls use it when the server asks for the check.
    using HumanCheckDone = std::function<void(const QString& token, const QString& problem)>;
    void checkHuman(HumanCheckDone done);
    // What to tell the person when the check didn't happen (a reason
    // above), or "captcha_failed": the server refused the pass too.
    static QString humanCheckText(const QString& reason);
    // What a suspended account is told when it signs in (GoTrue's
    // user_banned): with the address it can write to
    // (rpc/suspension_contact), or the website's contact details.
    static QString suspendedText(const QString& contact);
    // Tests and the smoke test: how the browser is opened, and how long the
    // check waits (5 minutes).
    void setHumanCheckOpener(HumanCheck::Opener opener) { m_humanCheckOpener = std::move(opener); }
    void setHumanCheckTimeoutMs(int ms) { m_humanCheckTimeoutMs = ms; }

signals:
    void changed();
    void signInFailed(QString reason);
    void accountCreationFailed(QString reason);
    void confirmEmail(QString email);
    void rejected(QString reason);
    void navigateRequested(QString target);
    // Sign-in or sign-up (newAccount) finished and the account is open. Not
    // emitted when a saved session is resumed at startup.
    void signedIn(bool newAccount);
    // signIn opened an account kept only on this computer (see setLocalSignIn).
    void signedInLocally();
    void contactChecked(int localUserId, QString refusal);
    void completedJobsChanged(int localUserId, int count);
    void reviewStatsChanged(int localUserId);
    void birthYearConfirmed();
    void birthYearFailed(QString reason);
    void humanCheckChanged();

private:
    // Runs attempt({}, ...); when the server asks for the bot check, has
    // the person pass it and runs attempt(token, ...) once more. done gets
    // the last reply; humanCheckProblem(reply) says when the check failed.
    using AuthAttempt = std::function<void(const QString& captchaToken, SupabaseClient::Callback done)>;
    void withHumanCheck(AuthAttempt attempt, SupabaseClient::Callback done);
    // The text for a reply that ended in a failed bot check, else empty.
    static QString humanCheckProblem(const SupabaseClient::Reply& reply);
    QUrl humanCheckPage() const;
    QPointer<HumanCheck> m_humanCheck;
    HumanCheckDone m_humanCheckDone;
    HumanCheck::Opener m_humanCheckOpener;
    int m_humanCheckTimeoutMs = 5 * 60 * 1000;

    void enterAccount(bool firstTime, bool announce = true);
    int ensureLocalUser();
    void setWorking(bool on);
    QString friendlyAuthError(int status, const QString& error) const;
    QString remoteIdFor(const QString& table, int localId) const;
    bool hasChatWith(int localUserId) const;
    void askToSignInForLink();
    void stopWaitingForLink();

    Session* m_session = nullptr;
    SwitchDatabase m_switchDatabase;
    LocalSignIn m_localSignIn;
    SupabaseClient* m_client = nullptr;
    SyncEngine* m_engine = nullptr;
    QTimer m_periodic;
    QTimer m_debounce;
    QString m_pendingLink;               // opens after the next sign-in
    QHash<int, int> m_completedJobs;     // local user id -> the server's count (fetchCompletedJobs)
    QHash<int, QPair<double, int>> m_reviewStats;   // local user id -> the server's rating and count
    QMetaObject::Connection m_linkSynced; // a link waiting for a sync to bring its row
    QMetaObject::Connection m_linkFailed;
    QMetaObject::Connection m_firstSynced;   // a sign-in waiting for its first sync
    QMetaObject::Connection m_firstFailed;
    void stopWaitingForFirstSync();
    bool copyHasAccount();
    // After a sync: the account's own name and role from its copy.
    void refreshSessionFromCopy();
    QString m_lastError;
    // Refusals from a sign-in's first sync, shown once the account is open
    // (they used to show over the Sign in form).
    QStringList m_heldRejections;
    bool m_active = false;
    bool m_working = false;
    bool m_offline = false;
    // Started offline: the saved session to resume once the server answers.
    QString m_resumeToken;
    bool m_resuming = false;
    void retryResume();
};

} // namespace mw
