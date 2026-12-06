#include "core/AppContext.h"
#include "utils/Formatting.h"

#include "core/Session.h"
#include "core/Settings.h"
#include "database/Database.h"
#include "database/Migrations.h"

#include "services/AuthService.h"
#include "services/JobsService.h"
#include "services/ApplicationsService.h"
#include "services/MessagingService.h"
#include "services/SavedJobsService.h"
#include "services/ReviewsService.h"
#include "services/NotificationsService.h"
#include "services/SeedData.h"

#include "models/JobsListModel.h"
#include "models/CategoriesListModel.h"
#include "models/ApplicationsListModel.h"
#include "models/SavedJobsListModel.h"
#include "models/ConversationsListModel.h"
#include "models/NotificationsListModel.h"

#include <QDebug>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSqlQuery>

namespace mw {

static AppContext* s_instance = nullptr;

AppContext* AppContext::create(QQmlEngine*, QJSEngine*)
{
    if (!s_instance) {
        s_instance = new AppContext();
    }
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

AppContext* AppContext::instance()
{
    if (!s_instance) {
        s_instance = new AppContext();
    }
    return s_instance;
}

AppContext::AppContext(QObject* parent)
    : QObject(parent)
{
    // Register first: models built below call AppContext::instance() while
    // this constructor is still running.
    s_instance = this;

    // Ensure the database is open and migrated BEFORE services query it.
    // main() opens the DB before engine startup; Migrations is idempotent.
    if (!Migrations::migrate()) {
        qWarning() << "AppContext: migration failed; services may be unusable";
    }

    m_settings = new Settings(this);
    m_input = new InputModality(this);
    m_session  = new Session(this);
    // Hidden categories belong to the signed-in worker. Connected before any
    // model, so their refresh on a change of account already sees that
    // account's choice.
    QObject::connect(m_session, &Session::changed, m_settings, [this] {
        m_loadingHidden = true;   // this computer's list for the account, not a choice made now
        m_settings->setAccount(m_session->loggedIn() ? m_session->currentUserEmail() : QString(),
                               m_session->currentUserRole());
        m_loadingHidden = false;
        loadHiddenCategories();
    });
    QObject::connect(m_settings, &Settings::prohibitedCategoriesChanged, this, [this] { storeHiddenCategories(); });

    m_auth          = new AuthService(m_session, this);
    m_jobs          = new JobsService(m_session, this);
    m_applications  = new ApplicationsService(m_session, this);
    m_messaging     = new MessagingService(m_session, this);
    m_saved         = new SavedJobsService(m_session, this);
    m_reviews       = new ReviewsService(m_session, this);
    m_notifications = new NotificationsService(m_session, this);
    m_safety        = new SafetyService(m_session, this);
    m_posts         = new PostsService(m_session, this);
    m_profiles      = new ProfilesService(m_session, this);

    m_allJobs        = new JobsListModel(JobsListModel::AllOpen,    m_session, m_jobs, this);
    m_myPostedJobs   = new JobsListModel(JobsListModel::MyPosted,   m_session, m_jobs, this);
    m_recommended    = new JobsListModel(JobsListModel::Recommended,m_session, m_jobs, this);
    m_recentJobs     = new JobsListModel(JobsListModel::AllOpen,    m_session, m_jobs, this);
    m_categories     = new CategoriesListModel(this);
    m_myApplications = new ApplicationsListModel(ApplicationsListModel::Mine,         m_session, m_applications, this);
    m_receivedApps   = new ApplicationsListModel(ApplicationsListModel::ReceivedByMe, m_session, m_applications, this);
    m_savedJobs      = new SavedJobsListModel(m_session, m_saved, this);
    m_conversations  = new ConversationsListModel(m_session, m_messaging, this);
    m_notifications_model = new NotificationsListModel(m_session, m_notifications, this);
    m_feed                = new FeedListModel(this);   // refreshes itself on posts/safety/session changes

    // Populate the schema with demo accounts + 30 Prague jobs if this is the
    // very first launch. Idempotent — subsequent launches skip it.
    SeedData::populateIfEmpty(m_auth);

    // When session changes, refresh everything that depends on current user.
    QObject::connect(m_session, &Session::changed, this, &AppContext::refreshAll);
    // Refused message text kept for its message box belongs to the account
    // that wrote it: a shared computer's next user must never find it.
    QObject::connect(m_session, &Session::changed, this, [this] {
        if (!m_session->loggedIn()) m_messaging->forgetUnsent();
    });

    // Online accounts. Sync pulls change data underneath the UI, so refresh
    // everything; local changes are pushed shortly after they happen.
    m_online = new OnlineService(m_session, [this](const QString& file, bool online) {
        switchDatabase(file, online);
    }, this);
    m_online->setLocalSignIn([this](const QString& email, const QString& password) {
        return m_auth->loginLocalAccount(email, password);
    });
    m_account = new AccountService(m_session, m_online, this);
    QObject::connect(m_online->engine(), &SyncEngine::changed, this, [this] { loadHiddenCategories(); });
    // A sync that changed nothing here still tells whether the account has a
    // list yet (see loadHiddenCategories).
    QObject::connect(m_online->engine(), &SyncEngine::synced, this, [this] { loadHiddenCategories(); });
    QObject::connect(m_online->engine(), &SyncEngine::changed, this, &AppContext::refreshAll);
    QObject::connect(m_online->engine(), &SyncEngine::messageRefused, m_messaging, &MessagingService::keepUnsent);
    auto push = [this] { m_online->scheduleSync(); };
    QObject::connect(m_jobs, &JobsService::jobsChanged, this, push);
    QObject::connect(m_applications, &ApplicationsService::applicationsChanged, this, push);
    QObject::connect(m_messaging, &MessagingService::messagesChanged, this, push);
    QObject::connect(m_saved, &SavedJobsService::changed, this, push);
    QObject::connect(m_reviews, &ReviewsService::changed, this, push);
    QObject::connect(m_notifications, &NotificationsService::changed, this, push);
    QObject::connect(m_safety, &SafetyService::changed, this, push);
    QObject::connect(m_posts, &PostsService::changed, this, push);
    QObject::connect(m_auth, &AuthService::profileUpdated, this, push);

    // Cross-service refreshes.
    QObject::connect(m_jobs, &JobsService::jobsChanged, this, [this] {
        m_allJobs->refresh();
        m_myPostedJobs->refresh();
        m_recommended->refresh();
        // Application rows carry their job's title, pay and status, and an
        // edit can close applications (a raised age limit).
        m_myApplications->refresh();
        m_receivedApps->refresh();
    });
    QObject::connect(m_applications, &ApplicationsService::applicationsChanged, this, [this] {
        m_myApplications->refresh();
        m_receivedApps->refresh();
        m_recommended->refresh();   // jobs the worker applied to drop out
    });
    QObject::connect(m_messaging, &MessagingService::messagesChanged, this, [this] {
        m_conversations->refresh();
    });
    QObject::connect(m_saved, &SavedJobsService::changed, this, [this] {
        m_savedJobs->refresh();
        m_allJobs->refresh();
        m_recommended->refresh();
        m_recentJobs->refresh();
    });
    // Blocking, reporting and privacy change what other lists may show.
    QObject::connect(m_safety, &SafetyService::changed, this, [this] {
        m_allJobs->refresh();
        m_recommended->refresh();
        m_recentJobs->refresh();
        m_savedJobs->refresh();
        m_receivedApps->refresh();
        m_conversations->refresh();
        emit m_messaging->unreadCountChanged();
        // A blocked person's notifications are left out (and come back).
        m_notifications_model->refresh();
        emit m_notifications->unreadCountChanged();
    });
    QObject::connect(m_settings, &Settings::prohibitedCategoriesChanged, this, [this] {
        m_allJobs->refresh();
        m_recommended->refresh();
        m_recentJobs->refresh();
        m_savedJobs->refresh();
    });
    QObject::connect(m_notifications, &NotificationsService::changed, this, [this] {
        m_notifications_model->refresh();
    });
}

bool AppContext::onlineWorker() const
{
    if (!m_session->loggedIn() || m_session->currentUserRole() != QLatin1String("worker")) return false;
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT value FROM meta WHERE key = 'online'"));
    return q.exec() && q.next() && q.value(0).toString() == QLatin1String("1");
}

// Whether this computer's own list (from before lists were kept with the
// account) has been brought into the account's. Kept in the account's copy.
static bool hiddenMerged()
{
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT 1 FROM meta WHERE key = 'hidden_categories_merged'"));
    return q.exec() && q.next();
}

static void setHiddenMerged()
{
    Database::exec(QStringLiteral("INSERT OR IGNORE INTO meta(key, value) VALUES('hidden_categories_merged', '1')"));
}

void AppContext::loadHiddenCategories()
{
    if (!onlineWorker()) return;
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT hidden_categories FROM profiles WHERE user_id = :me"));
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    if (!q.exec() || !q.next()) return;
    const bool merged = hiddenMerged();
    // Bringing this computer's list in waits until this run has heard from
    // the server: a copy opened offline may be out of date (another device
    // may have changed the list since), and until its first sync it has no
    // record of the server's profile, so the change would send the whole
    // profile over the other device's.
    if (!merged && (!m_online || !m_online->engine()->heardDetails())) return;
    const QStringList here = m_settings->prohibitedCategories();
    if (q.value(0).isNull()) {
        // Never chosen for the account yet: this computer's list becomes the
        // account's.
        setHiddenMerged();
        if (!here.isEmpty()) storeHiddenCategories();
        return;
    }
    QStringList list;
    for (const QJsonValue& v : QJsonDocument::fromJson(q.value(0).toString().toUtf8()).array()) list << v.toString();
    if (!merged) {
        // The first time, categories hidden on this computer stay hidden: they
        // are added to the account's list rather than shown again.
        setHiddenMerged();
        QStringList both = list;
        for (const QString& c : here)
            if (!both.contains(c)) both << c;
        if (both != list) {
            m_settings->setProhibitedCategories(both);   // stored with the account too
            storeHiddenCategories();                     // in case it was already this list here
            return;
        }
    }
    if (list == here) return;
    m_loadingHidden = true;
    m_settings->setProhibitedCategories(list);
    m_loadingHidden = false;
}

void AppContext::storeHiddenCategories()
{
    if (m_loadingHidden || !onlineWorker()) return;
    // A change made before this computer's list has gone into the account
    // (an upgraded copy that hasn't heard from the server yet) stays in
    // this computer's list: loadHiddenCategories adds it to the account's
    // once the server has been heard, rather than this list replacing one
    // another device may have changed meanwhile.
    if (!hiddenMerged() && (!m_online || !m_online->engine()->heardDetails())) return;
    setHiddenMerged();   // chosen for the account from now on
    const QString value = QString::fromUtf8(
        QJsonDocument(QJsonArray::fromStringList(m_settings->prohibitedCategories())).toJson(QJsonDocument::Compact));
    QSqlQuery q = Database::prepared(QStringLiteral(
        "UPDATE profiles SET hidden_categories = :v WHERE user_id = :me AND hidden_categories IS NOT :v"));
    q.bindValue(QStringLiteral(":v"), value);
    q.bindValue(QStringLiteral(":me"), m_session->currentUserId());
    if (q.exec() && q.numRowsAffected() > 0 && m_online) m_online->scheduleSync();
}

void AppContext::resetPreferences()
{
    m_settings->resetToDefaults();
    if (m_session->currentUserRole() == QLatin1String("worker"))
        m_safety->setPrivateProfile(false);
}

QString AppContext::initials(const QString& fullName, int max) const
{
    return fmt::initials(fullName, max);
}

QVariant AppContext::wholeNumber(const QString& typed) const
{
    bool ok = false;
    const int n = fmt::wholeNumber(typed, QLocale(), &ok);
    return ok ? QVariant(n) : QVariant();
}

void AppContext::refreshAll()
{
    // A message that arrives (by sync) in the conversation open on screen is
    // read there and then; it used to stay unread, keeping the inbox dot and
    // the Messages badge on until the conversation was opened again.
    if (m_conversations->openId() > 0)
        m_messaging->markRead(m_conversations->openId());
    m_allJobs->refresh();
    m_myPostedJobs->refresh();
    m_recommended->refresh();
    m_recentJobs->refresh();
    m_myApplications->refresh();
    m_receivedApps->refresh();
    m_savedJobs->refresh();
    m_conversations->refresh();
    m_notifications_model->refresh();
    m_feed->refresh();
    emit m_messaging->unreadCountChanged();
    emit m_notifications->unreadCountChanged();
    emit dataRefreshed();
}

void AppContext::switchDatabase(const QString& fileName, bool online)
{
    if (!Database::instance().open(fileName) || !Migrations::migrate()) {
        qWarning("AppContext: could not open %s", qUtf8Printable(fileName));
        return;
    }
    m_messaging->forgetUnsent();   // another account's copy (see MessagingService::unsentKey)
    if (online) {
        // Turns on the sync triggers for this database (see Migrations::schemaV4).
        Database::exec(QStringLiteral(
            "INSERT INTO meta(key, value) VALUES('online', '1') "
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value"));
    } else {
        SeedData::populateIfEmpty(m_auth);
    }
    refreshAll();
}

AppContext::~AppContext()
{
    if (s_instance == this) s_instance = nullptr;
}

} // namespace mw
