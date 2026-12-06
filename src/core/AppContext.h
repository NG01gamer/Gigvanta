#pragma once

#include <QObject>
#include <QtQml/qqmlregistration.h>
#include <QtQml/QQmlEngine>
#include <QtQml/QJSEngine>

#include "core/InputModality.h"
#include "core/Session.h"
#include "core/Settings.h"
#include "services/AccountService.h"
#include "services/AuthService.h"
#include "services/JobsService.h"
#include "services/ApplicationsService.h"
#include "services/MessagingService.h"
#include "services/SavedJobsService.h"
#include "services/ReviewsService.h"
#include "services/NotificationsService.h"
#include "services/SafetyService.h"
#include "services/PostsService.h"
#include "services/ProfilesService.h"
#include "models/FeedListModel.h"
#include "online/OnlineService.h"
#include "online/SyncEngine.h"
#include "models/JobsListModel.h"
#include "models/CategoriesListModel.h"
#include "models/ApplicationsListModel.h"
#include "models/SavedJobsListModel.h"
#include "models/ConversationsListModel.h"
#include "models/NotificationsListModel.h"

namespace mw {

// AppContext is a QML_SINGLETON exposed to QML as `App`. It owns every service
// and every shared model the UI binds to. Pages reach it via `App.*`.
class AppContext : public QObject
{
    Q_OBJECT
    QML_SINGLETON
    QML_NAMED_ELEMENT(App)

    Q_PROPERTY(mw::Session*              session            READ session            CONSTANT)
    Q_PROPERTY(mw::Settings*             settings           READ settings           CONSTANT)
    Q_PROPERTY(mw::AuthService*          auth               READ auth               CONSTANT)
    Q_PROPERTY(mw::JobsService*          jobs               READ jobs               CONSTANT)
    Q_PROPERTY(mw::ApplicationsService*  applications       READ applications       CONSTANT)
    Q_PROPERTY(mw::MessagingService*     messaging          READ messaging          CONSTANT)
    Q_PROPERTY(mw::SavedJobsService*     saved              READ saved              CONSTANT)
    Q_PROPERTY(mw::ReviewsService*       reviews            READ reviews            CONSTANT)
    Q_PROPERTY(mw::NotificationsService* notifications      READ notifications      CONSTANT)
    Q_PROPERTY(mw::SafetyService*        safety             READ safety             CONSTANT)
    Q_PROPERTY(mw::PostsService*         posts              READ posts              CONSTANT)
    Q_PROPERTY(mw::ProfilesService*      profiles           READ profiles           CONSTANT)
    Q_PROPERTY(mw::FeedListModel*        feed               READ feed               CONSTANT)
    Q_PROPERTY(mw::OnlineService*        online             READ online             CONSTANT)
    Q_PROPERTY(mw::AccountService*       account            READ account            CONSTANT)
    Q_PROPERTY(mw::InputModality*        input              READ input              CONSTANT)

    Q_PROPERTY(mw::JobsListModel*            allJobs            READ allJobs            CONSTANT)
    Q_PROPERTY(mw::JobsListModel*            myPostedJobs       READ myPostedJobs       CONSTANT)
    Q_PROPERTY(mw::JobsListModel*            recommended        READ recommended        CONSTANT)
    // Every visible open job, newest first, never filtered (Home "Recently published").
    Q_PROPERTY(mw::JobsListModel*            recentJobs         READ recentJobs         CONSTANT)
    Q_PROPERTY(mw::CategoriesListModel*      categories         READ categories         CONSTANT)
    Q_PROPERTY(mw::ApplicationsListModel*    myApplications     READ myApplications     CONSTANT)
    Q_PROPERTY(mw::ApplicationsListModel*    receivedApps       READ receivedApps       CONSTANT)
    Q_PROPERTY(mw::SavedJobsListModel*       savedJobs          READ savedJobs          CONSTANT)
    Q_PROPERTY(mw::ConversationsListModel*   conversations      READ conversations      CONSTANT)
    Q_PROPERTY(mw::NotificationsListModel*   notificationsModel READ notificationsModel CONSTANT)

public:
    // QML_SINGLETON factory. Returns the same instance across QML engines.
    static AppContext* create(QQmlEngine*, QJSEngine*);
    static AppContext* instance();

    ~AppContext() override;

    Session*              session() const { return m_session; }
    Settings*             settings() const { return m_settings; }
    AuthService*          auth() const { return m_auth; }
    JobsService*          jobs() const { return m_jobs; }
    ApplicationsService*  applications() const { return m_applications; }
    MessagingService*     messaging() const { return m_messaging; }
    SavedJobsService*     saved() const { return m_saved; }
    ReviewsService*       reviews() const { return m_reviews; }
    NotificationsService* notifications() const { return m_notifications; }
    SafetyService*        safety() const { return m_safety; }
    PostsService*         posts() const { return m_posts; }
    ProfilesService*      profiles() const { return m_profiles; }
    FeedListModel*        feed() const { return m_feed; }
    OnlineService*        online() const { return m_online; }
    AccountService*       account() const { return m_account; }
    InputModality*        input() const { return m_input; }

    // Opens another local database ("gigvanta.db" for demo data, or an
    // online account's copy) and refreshes every model.
    void switchDatabase(const QString& fileName, bool online);
    void refreshAll();

    // Settings > Reset preferences: theme, minimum age and hidden categories,
    // and for a worker the private-profile flag stored on their profile.
    Q_INVOKABLE void resetPreferences();

    // Avatar initials for a name (fmt::initials): whole letters, at most `max`.
    Q_INVOKABLE QString initials(const QString& fullName, int max = 2) const;

    // A whole number typed in a field (fmt::wholeNumber) with the locale its
    // IntValidator uses: "1 500" in Czech is 1500, never 1. Undefined in QML
    // when the text isn't one.
    Q_INVOKABLE QVariant wholeNumber(const QString& typed) const;

    JobsListModel*            allJobs() const { return m_allJobs; }
    JobsListModel*            myPostedJobs() const { return m_myPostedJobs; }
    JobsListModel*            recommended() const { return m_recommended; }
    JobsListModel*            recentJobs() const { return m_recentJobs; }
    CategoriesListModel*      categories() const { return m_categories; }
    ApplicationsListModel*    myApplications() const { return m_myApplications; }
    ApplicationsListModel*    receivedApps() const { return m_receivedApps; }
    SavedJobsListModel*       savedJobs() const { return m_savedJobs; }
    ConversationsListModel*   conversations() const { return m_conversations; }
    NotificationsListModel*   notificationsModel() const { return m_notifications_model; }

signals:
    // Every model was refreshed (sign-in, database switch, or a sync that
    // pulled other people's changes). Values QML computes from service calls
    // re-run on this, since a sync doesn't emit the per-service signals.
    void dataRefreshed();

private:
    // Private so QML must use create() and share the single instance with C++.
    explicit AppContext(QObject* parent = nullptr);

    // An online worker's hidden categories travel with the account: the
    // local copy's profiles.hidden_categories (synced) is the account's list,
    // Settings the one in use.
    bool onlineWorker() const;
    void loadHiddenCategories();    // account → Settings
    void storeHiddenCategories();   // Settings → account
    bool m_loadingHidden = false;

    Session*              m_session   = nullptr;
    Settings*             m_settings  = nullptr;
    AuthService*          m_auth      = nullptr;
    JobsService*          m_jobs      = nullptr;
    ApplicationsService*  m_applications = nullptr;
    MessagingService*     m_messaging = nullptr;
    SavedJobsService*     m_saved     = nullptr;
    ReviewsService*       m_reviews   = nullptr;
    NotificationsService* m_notifications = nullptr;
    SafetyService*        m_safety    = nullptr;
    PostsService*         m_posts     = nullptr;
    ProfilesService*      m_profiles  = nullptr;
    FeedListModel*        m_feed      = nullptr;
    OnlineService*        m_online    = nullptr;
    AccountService*       m_account   = nullptr;
    InputModality*        m_input     = nullptr;

    JobsListModel*            m_allJobs       = nullptr;
    JobsListModel*            m_myPostedJobs  = nullptr;
    JobsListModel*            m_recommended   = nullptr;
    JobsListModel*            m_recentJobs    = nullptr;
    CategoriesListModel*      m_categories    = nullptr;
    ApplicationsListModel*    m_myApplications= nullptr;
    ApplicationsListModel*    m_receivedApps  = nullptr;
    SavedJobsListModel*       m_savedJobs     = nullptr;
    ConversationsListModel*   m_conversations = nullptr;
    NotificationsListModel*   m_notifications_model = nullptr;
};

} // namespace mw
