// End-to-end tests of the service layer against a fresh, isolated database:
// migrations, demo seeding, registration and login, the full job workflow,
// and the safety rules (age limits, blocking, reporting, hidden categories,
// private profiles).

#include <QDate>
#include <QTimeZone>
#include <QDir>
#include <QSignalSpy>
#include <QSettings>
#include <QSqlError>
#include <QSqlQuery>
#include <limits>
#include <QStandardPaths>
#include <QStringListModel>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QFile>
#include <QtTest>

#include "core/AppContext.h"
#include "models/ApplicationsListModel.h"
#include "models/ConversationsListModel.h"
#include "models/FeedListModel.h"
#include "models/FirstRowsModel.h"
#include "models/MessagesListModel.h"
#include "models/SavedJobsListModel.h"
#include "models/ReviewsListModel.h"
#include "database/Database.h"
#include "database/Migrations.h"
#include "online/SupabaseClient.h"
#include "online/SyncEngine.h"
#include "services/SafetyService.h"
#include "services/SeedData.h"
#include "utils/Formatting.h"
#include "utils/Schedule.h"

using namespace mw;

class TestWorkflow : public QObject
{
    Q_OBJECT

private:
    AppContext* app = nullptr;

    void loginAs(const QString& demoKey)
    {
        app->auth()->logout();
        QSignalSpy ok(app->auth(), &AuthService::loginSucceeded);
        app->auth()->loginAsDemo(demoKey);
        QCOMPARE(ok.count(), 1);
    }

    int userId(const QString& email)
    {
        QSqlQuery q = Database::prepared(QStringLiteral("SELECT id FROM users WHERE email=:e"));
        q.bindValue(QStringLiteral(":e"), email);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    }

    int jobIdByTitle(const QString& title)
    {
        QSqlQuery q = Database::prepared(QStringLiteral("SELECT id FROM jobs WHERE title=:t"));
        q.bindValue(QStringLiteral(":t"), title);
        return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
    }

    QStringList visibleTitles(JobsListModel* model)
    {
        model->refresh();
        QStringList out;
        for (int i = 0; i < model->rowCount(); ++i)
            out << model->get(i).value(QStringLiteral("title")).toString();
        return out;
    }

    int scalar(const QString& sql)
    {
        QSqlQuery q = Database::prepared(sql);
        return (q.exec() && q.next()) ? q.value(0).toInt() : -1;
    }

    QString appStatus(int appId)
    {
        QSqlQuery q = Database::prepared(QStringLiteral("SELECT status FROM applications WHERE id=:id"));
        q.bindValue(QStringLiteral(":id"), appId);
        return (q.exec() && q.next()) ? q.value(0).toString() : QString();
    }

    // employer1 posts a job, worker1 applies; returns the application id.
    int applyToNewJob(const QString& title, int* jobIdOut = nullptr)
    {
        loginAs("employer1");
        const int jobId = postJob(title);
        if (jobIdOut) *jobIdOut = jobId;
        loginAs("worker1");
        QSignalSpy created(app->applications(), &ApplicationsService::applicationCreated);
        app->applications()->apply(jobId, "Happy to help");
        if (created.count() != 1) return 0;
        return created.first().at(0).toInt();
    }

    // Employer posts a job and returns its id.
    int postJob(const QString& title, int minAge = 15, const QString& category = QStringLiteral("Tutoring"))
    {
        return app->jobs()->createJob({
            // Each its own description: an employer can't repeat that of a
            // job hidden after reports.
            { "title", title }, { "description", "Test job: " + title }, { "category", category },
            { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 300 },
            { "duration", "2 h" }, { "remote", false }, { "skills", "testing" }, { "minAge", minAge } });
    }

    // Registers a local account (logged in afterwards) and returns its id.
    int newAccount(const QString& name, const QString& email, const QString& role, int birthYear)
    {
        app->auth()->logout();
        app->auth()->registerUser(name, email, QStringLiteral("longenough"), role, birthYear);
        return app->session()->currentUserId() > 0 && app->session()->currentUserId() == userId(email)
                   ? userId(email) : 0;
    }

    void loginEmail(const QString& email)
    {
        app->auth()->logout();
        app->auth()->login(email, QStringLiteral("longenough"));
        QCOMPARE(app->session()->currentUserId(), userId(email));
    }

private slots:
    void initTestCase()
    {
        QCoreApplication::setOrganizationName(QStringLiteral("GigvantaTest"));
        QCoreApplication::setApplicationName(QStringLiteral("GigvantaTest"));
        QStandardPaths::setTestModeEnabled(true);
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)).removeRecursively();
        QVERIFY(Database::instance().open());
        app = AppContext::instance();
        app->settings()->resetToDefaults();
    }

    void cleanupTestCase()
    {
        app->settings()->resetToDefaults();
    }

    void migrationsAreIdempotent()
    {
        QVERIFY(Migrations::migrate());
        QVERIFY(Migrations::migrate());
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key='schema_version'")),
                 Migrations::kCurrentVersion);
    }

    void demoDataIsSeeded()
    {
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM users")), 4);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs")), 30);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(DISTINCT password_hash) FROM users")), 4); // unique salts
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE description NOT LIKE '(Demo)%'")), 0);
        // Seeded reviews are labelled as demonstration data too.
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews")) > 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE comment NOT LIKE '(Demo) %'")), 0);
        // An unread "New message" is for a conversation with an unread message
        // from the other person: Café Novák's bell said 1 while Messages,
        // where Café Novák had already replied, said 0.
        QCOMPARE(scalar(QStringLiteral(
            "SELECT COUNT(*) FROM notifications n WHERE n.kind='message' AND n.read=0 "
            "AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.conversation_id=n.link_id "
            "                AND m.sender_id<>n.user_id AND m.read=0)")), 0);
        // Spec category name, and the spec job fields are filled in.
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE category='Social media'")), 0);
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE category='Social media management'")) > 0);
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(DISTINCT duration_kind) FROM jobs")) >= 3);
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(DISTINCT experience_level) FROM jobs")) >= 2);
        // Completed demo jobs come with their (demo) earnings.
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM transactions")),
                 scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE status='completed'")));
        // A seeded "New message" notification opens the conversation it is about.
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE kind='message'")) > 0);
        QCOMPARE(scalar(QStringLiteral(
                     "SELECT COUNT(*) FROM notifications n WHERE n.kind='message' AND NOT EXISTS ("
                     " SELECT 1 FROM conversations c WHERE c.id = n.link_id"
                     " AND n.user_id IN (c.user_a, c.user_b))")), 0);
        // Demo reviews only for completed jobs between the two people, as the
        // app allows (one was seeded for a job still "accepted").
        QCOMPARE(scalar(QStringLiteral(
                     "SELECT COUNT(*) FROM reviews r WHERE NOT EXISTS ("
                     " SELECT 1 FROM applications a JOIN jobs j ON j.id = a.job_id"
                     " WHERE a.job_id = r.job_id AND a.status = 'completed'"
                     " AND ((a.worker_id = r.reviewer_id AND j.employer_id = r.target_id)"
                     "   OR (j.employer_id = r.reviewer_id AND a.worker_id = r.target_id)))")), 0);
        // A demo conversation's job belongs to one of the two people in it
        // (Café Novák's thread was about Prague Language School's piano job).
        QCOMPARE(scalar(QStringLiteral(
                     "SELECT COUNT(*) FROM conversations c JOIN jobs j ON j.id = c.job_id"
                     " WHERE j.employer_id NOT IN (c.user_a, c.user_b)")), 0);
        // Notification texts name real job titles.
        QCOMPARE(scalar(QStringLiteral(
                     "SELECT COUNT(*) FROM notifications n JOIN jobs j ON j.id = n.link_id"
                     " WHERE n.kind = 'new_application' AND instr(n.body, j.title) = 0")), 0);
    }

    // Demo data reads as a believable story: accounts exist before anything
    // they did, people apply after a job is posted, and reviews come after
    // the job was completed.
    void demoTimelineIsInOrder()
    {
        // Runs straight after seeding, before other tests add their own rows.
        const qint64 now = Database::now();
        QStringList outOfOrder;
        auto zero = [&](const char* what, const QString& sql) {
            if (const int n = scalar(sql); n != 0)
                outOfOrder << QStringLiteral("%1 (%2)").arg(QString::fromLatin1(what)).arg(n);
        };
        // Accounts are older than this month's activity.
        zero("users created today", QStringLiteral(
            "SELECT COUNT(*) FROM users WHERE email LIKE '%@demo.cz' AND created_at > %1").arg(now - 7 * 86400));
        zero("jobs before their employer", QStringLiteral(
            "SELECT COUNT(*) FROM jobs j JOIN users u ON u.id=j.employer_id WHERE j.created_at <= u.created_at"));
        zero("posts before their author", QStringLiteral(
            "SELECT COUNT(*) FROM posts p JOIN users u ON u.id=p.author_id WHERE p.created_at <= u.created_at"));
        zero("applications before the job", QStringLiteral(
            "SELECT COUNT(*) FROM applications a JOIN jobs j ON j.id=a.job_id "
            "WHERE a.created_at <= j.created_at OR a.updated_at < a.created_at OR a.updated_at > %1").arg(now));
        zero("applications before the worker", QStringLiteral(
            "SELECT COUNT(*) FROM applications a JOIN users u ON u.id=a.worker_id WHERE a.created_at <= u.created_at"));
        zero("reviews before completion", QStringLiteral(
            "SELECT COUNT(*) FROM reviews r JOIN applications a ON a.job_id=r.job_id AND a.status='completed' "
            "WHERE r.created_at <= a.updated_at OR r.created_at > %1").arg(now));
        zero("earnings before acceptance", QStringLiteral(
            "SELECT COUNT(*) FROM transactions t JOIN applications a ON a.id=t.application_id "
            "WHERE t.completed_at <= a.created_at OR t.completed_at > %1").arg(now));
        zero("messages before the job", QStringLiteral(
            "SELECT COUNT(*) FROM messages m JOIN conversations c ON c.id=m.conversation_id "
            "JOIN jobs j ON j.id=c.job_id WHERE m.created_at <= j.created_at"));
        zero("saved before posted", QStringLiteral(
            "SELECT COUNT(*) FROM saved_jobs s JOIN jobs j ON j.id=s.job_id WHERE s.saved_at <= j.created_at"));
        zero("comments before the post", QStringLiteral(
            "SELECT COUNT(*) FROM post_comments c JOIN posts p ON p.id=c.post_id WHERE c.created_at <= p.created_at"));
        // A conversation that thanks Eva for applying comes after she applied.
        zero("thanks before applying", QStringLiteral(
            "SELECT COUNT(*) FROM messages m JOIN conversations c ON c.id=m.conversation_id "
            "JOIN applications a ON a.job_id=c.job_id AND a.worker_id IN (c.user_a, c.user_b) "
            "WHERE m.created_at <= a.created_at"));
        // "accepted your application" / "applied to your" notices match the
        // application they are about.
        zero("status notice before the change", QStringLiteral(
            "SELECT COUNT(*) FROM notifications n JOIN applications a ON a.job_id=n.link_id AND a.worker_id=n.user_id "
            "WHERE n.kind='application_status' AND n.created_at < a.updated_at"));
        zero("new-application notice before applying", QStringLiteral(
            "SELECT COUNT(*) FROM notifications n JOIN applications a ON a.job_id=n.link_id "
            "WHERE n.kind='new_application' AND n.created_at < a.created_at"));
        // A "New message" notice arrives with the other person's message it
        // is about, not after the notified person has already replied.
        zero("message notice apart from its message", QStringLiteral(
            "SELECT COUNT(*) FROM notifications n WHERE n.kind='message' AND NOT EXISTS ("
            " SELECT 1 FROM messages m WHERE m.conversation_id=n.link_id AND m.sender_id<>n.user_id"
            " AND m.created_at <= n.created_at AND n.created_at <= m.created_at + 60)"));
        zero("message notice after own reply", QStringLiteral(
            "SELECT COUNT(*) FROM notifications n JOIN messages m ON m.conversation_id=n.link_id "
            "WHERE n.kind='message' AND m.sender_id=n.user_id AND m.created_at < n.created_at "
            "AND m.created_at > (SELECT MAX(o.created_at) FROM messages o WHERE o.conversation_id=n.link_id "
            " AND o.sender_id<>n.user_id AND o.created_at <= n.created_at)"));
        // Home's "earned this month" only counts from midnight on the 1st, so
        // seeded earnings are from the last few hours: the demo shows 0 Kc
        // this month only in the first hours of a month.
        zero("earnings older than 12 hours", QStringLiteral(
            "SELECT COUNT(*) FROM transactions WHERE completed_at < %1").arg(now - 12 * 3600));
        QVERIFY2(outOfOrder.isEmpty(), qPrintable(outOfOrder.join(QStringLiteral(", "))));
    }

    void registrationValidatesInput()
    {
        QSignalSpy failed(app->auth(), &AuthService::registerFailed);
        const int year = QDate::currentDate().year();
        app->auth()->registerUser("A", "a@test.cz", "longenough", "worker", year - 20);       // name too short
        app->auth()->registerUser("Ann Lee", "not-an-email", "longenough", "worker", year - 20);
        app->auth()->registerUser("Ann Lee", "ann@test.cz", "short", "worker", year - 20);
        app->auth()->registerUser("Ann Lee", "ann@test.cz", "longenough", "worker", 0);        // no birth year
        app->auth()->registerUser("Ann Lee", "ann@test.cz", "longenough", "worker", year - 12); // too young
        app->auth()->registerUser("Ann Lee", "worker1@demo.cz", "longenough", "worker", year - 20); // taken
        QCOMPARE(failed.count(), 6);
        // Employers are 18 or over: a year that says under 18 is refused.
        app->auth()->registerUser("Young Boss", "young.boss@test.cz", "longenough", "employer", year - 17);
        QCOMPARE(failed.count(), 7);
        QCOMPARE(failed.last().at(0).toString(), QStringLiteral("Employers on Gigvanta must be 18 or over."));
        QCOMPARE(userId("young.boss@test.cz"), 0);
    }

    // Settings says what a public profile shows, and that signed-out visitors
    // never see anyone under 18 whatever the switch says (the server's
    // 20261224100000_minor_privacy.sql). Under 18 the profile is always private:
    // the help says so, and the switch can't turn it off.
    void privateProfileHelpSaysWhoSeesWhat()
    {
        const int year = QDate::currentDate().year();
        QVERIFY(newAccount("Ema Mala", "ema.help@test.cz", "worker", year - 17) > 0);
        QVERIFY(app->safety()->meUnder18());
        const QString always = QStringLiteral("You're under 18, so your profile is always private: only people "
                                              "you've applied to, chatted with or reviewed see it.");
        QCOMPARE(app->safety()->privateProfileHelp(true), always);
        QCOMPARE(app->safety()->privateProfileHelp(false), always);
        app->safety()->setPrivateProfile(true);
        QVERIFY(app->safety()->privateProfile());
        QSignalSpy failed(app->safety(), &SafetyService::failed);
        app->safety()->setPrivateProfile(false);
        QVERIFY(app->safety()->privateProfile());
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.at(0).at(0).toString(), SafetyService::refusalText(QStringLiteral("minor_private")));

        QVERIFY(newAccount("Olga Velka", "olga.help@test.cz", "worker", year - 30) > 0);
        QVERIFY(!app->safety()->meUnder18());
        const QString adult = app->safety()->privateProfileHelp(true);
        QVERIFY2(adult.contains("signed-in members see your full name, profile text, skills, location, experience, "
                                "reviews and posts"), qPrintable(adult));
        QVERIFY(adult.contains("People who aren't signed in never see the profile of anyone under 18, whatever this "
                               "setting says."));
        QVERIFY(adult.contains("New profiles start private."));
        QVERIFY(!adult.contains("You're under 18"));
        // An account kept on this computer only: nothing about the website.
        QCOMPARE(app->safety()->privateProfileHelp(false),
                 QStringLiteral("Other people see only your first name and initial, for example Eva N."));
        app->auth()->logout();
    }

    void registerThenLogin()
    {
        QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
        app->auth()->registerUser("Ann Lee", "ann@test.cz", "correct horse", "worker",
                                  QDate::currentDate().year() - 17);
        QCOMPARE(registered.count(), 1);
        QVERIFY(app->session()->loggedIn());   // a new account is signed in straight away
        QCOMPARE(app->session()->currentUserName(), QStringLiteral("Ann Lee"));
        app->auth()->logout();

        QSignalSpy bad(app->auth(), &AuthService::loginFailed);
        app->auth()->login("ann@test.cz", "wrong password");
        QCOMPARE(bad.count(), 1);
        QVERIFY(!app->session()->loggedIn());

        QSignalSpy ok(app->auth(), &AuthService::loginSucceeded);
        app->auth()->login("ANN@test.cz ", "correct horse");   // email is case/space-insensitive
        QCOMPARE(ok.count(), 1);
        QCOMPARE(app->session()->currentUserRole(), QStringLiteral("worker"));

        app->auth()->logout();
        QVERIFY(!app->session()->loggedIn());
    }

    void fullJobWorkflow()
    {
        loginAs("employer1");
        const int jobId = postJob("Workflow test job");
        QVERIFY(jobId > 0);

        loginAs("worker1");
        QSignalSpy created(app->applications(), &ApplicationsService::applicationCreated);
        app->applications()->apply(jobId, "I'd love to help");
        QCOMPARE(created.count(), 1);
        const int appId = created.takeFirst().at(0).toInt();
        QVERIFY(app->applications()->hasApplied(jobId));

        QSignalSpy dup(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->apply(jobId, "again");
        QCOMPARE(dup.count(), 1);

        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 2);
        QSqlQuery st = Database::prepared(QStringLiteral("SELECT status FROM applications WHERE id=:id"));
        st.bindValue(QStringLiteral(":id"), appId);
        QVERIFY(st.exec() && st.next());
        QCOMPARE(st.value(0).toString(), QStringLiteral("completed"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM transactions WHERE application_id=%1").arg(appId)), 1);

        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");
        loginAs("worker1");
        app->applications()->confirmCompleted(appId);
        app->reviews()->addReview(employer1, jobId, 4, "Clear instructions");
        loginAs("employer1");
        app->reviews()->addReview(worker1, jobId, 5, "Excellent");
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE job_id=%1").arg(jobId)), 2);
        loginAs("worker1");

        QSignalSpy badRating(app->reviews(), &ReviewsService::reviewFailed);
        app->reviews()->addReview(employer1, jobId, 6, "off the scale");
        QCOMPARE(badRating.count(), 1);
    }

    void draftJobsStayOutOfTheMarketplace()
    {
        loginAs("employer1");
        const int id = app->jobs()->createJob({
            { "title", "Draft only" }, { "description", "x" }, { "category", "Tutoring" },
            { "location", "Praha 1" }, { "paymentType", "fixed" }, { "payment", 500 },
            { "duration", "1 day" }, { "status", "draft" } });
        QVERIFY(id > 0);
        loginAs("worker1");
        QVERIFY(!visibleTitles(app->allJobs()).contains("Draft only"));
    }

    void ageLimitsHideAndBlockJobs()
    {
        // Seeded worker2 is 16: 18+ jobs are hidden and applying is refused.
        loginAs("worker2");
        const QStringList titles = visibleTitles(app->allJobs());
        QVERIFY(!titles.contains("Christmas-market helper"));
        QVERIFY(titles.contains("Café barista — weekend shifts"));   // 16+

        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->apply(jobIdByTitle("Christmas-market helper"), "please");
        QCOMPARE(failed.count(), 1);

        loginAs("worker1");   // 18: sees it
        QVERIFY(visibleTitles(app->allJobs()).contains("Christmas-market helper"));
    }

    void blockingHidesJobsAndStopsMessages()
    {
        loginAs("worker1");
        const int employer2 = userId("employer2@demo.cz");
        const int before = visibleTitles(app->allJobs()).size();
        const int conv = app->messaging()->openConversation(employer2, 0);
        QVERIFY(conv > 0);

        const int savedJob = jobIdByTitle("Dog walking in Letná park");   // posted by employer2
        app->saved()->toggle(savedJob);
        app->savedJobs()->refresh();
        const int savedBefore = app->savedJobs()->rowCount();

        QVERIFY(app->safety()->block(employer2));
        QVERIFY(app->safety()->isBlocked(employer2));
        QVERIFY(visibleTitles(app->allJobs()).size() < before);
        app->savedJobs()->refresh();
        QVERIFY(app->savedJobs()->rowCount() < savedBefore);        // saved jobs respect blocks too
        for (int i = 0; i < app->savedJobs()->rowCount(); ++i)
            QVERIFY(app->savedJobs()->get(i).value("employerId").toInt() != employer2);

        QSignalSpy failed(app->messaging(), &MessagingService::messagingFailed);
        app->messaging()->sendMessage(conv, "hello?");
        QCOMPARE(failed.count(), 1);

        // The block works in both directions, and hides worker1's applications from employer2.
        loginAs("employer2");
        QCOMPARE(app->messaging()->openConversation(userId("worker1@demo.cz"), 0), 0);
        app->receivedApps()->refresh();
        for (int i = 0; i < app->receivedApps()->rowCount(); ++i)
            QVERIFY(app->receivedApps()->get(i).value("workerId").toInt() != userId("worker1@demo.cz"));

        loginAs("worker1");
        QVERIFY(app->safety()->unblock(employer2));
        QCOMPARE(visibleTitles(app->allJobs()).size(), before);
    }

    void reportedJobsAreModerated()
    {
        loginAs("employer2");
        const int jobId = postJob("Suspicious offer");
        QVERIFY(jobId > 0);

        loginAs("worker1");
        QVERIFY(app->safety()->report("job", jobId, "Scam or suspicious", ""));
        QVERIFY(!visibleTitles(app->allJobs()).contains("Suspicious offer"));   // hidden for the reporter
        QVERIFY(!app->safety()->report("job", jobId, "Scam or suspicious", "")); // no duplicates

        loginAs("worker2");
        QVERIFY(visibleTitles(app->allJobs()).contains("Suspicious offer"));    // 1 report: still listed
        QVERIFY(app->safety()->report("job", jobId, "Unsafe", ""));

        // A third reporter hides it for everyone.
        app->auth()->logout();
        app->auth()->login("ann@test.cz", "correct horse");
        QVERIFY(app->safety()->report("job", jobId, "Unsafe", ""));
        loginAs("employer1");
        QVERIFY(!visibleTitles(app->allJobs()).contains("Suspicious offer"));

        // A worker with a stale view can't apply to it either.
        app->auth()->logout();
        app->auth()->login("ann@test.cz", "correct horse");
        QSignalSpy refused(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->apply(jobId, "hello");
        QCOMPARE(refused.count(), 1);
    }

    void hiddenCategoriesAreFiltered()
    {
        loginAs("worker1");
        QVERIFY(visibleTitles(app->allJobs()).contains("Dog walking in Letná park"));
        app->settings()->setProhibitedCategories({ "Pet sitting" });
        QVERIFY(!visibleTitles(app->allJobs()).contains("Dog walking in Letná park"));
        app->settings()->setProhibitedCategories({});
        QVERIFY(visibleTitles(app->allJobs()).contains("Dog walking in Letná park"));
    }

    void prohibitedCategoriesBlockSavedAndDirectAccess()
    {
        loginAs("worker1");
        const int dog = jobIdByTitle(QString::fromUtf8("Dog walking in Letná park"));
        QVERIFY(dog > 0);
        if (!app->saved()->isSaved(dog)) app->saved()->toggle(dog);
        QVERIFY(app->saved()->isSaved(dog));

        auto savedTitles = [this] {
            app->savedJobs()->refresh();
            QStringList out;
            for (int i = 0; i < app->savedJobs()->rowCount(); ++i)
                out << app->savedJobs()->get(i).value(QStringLiteral("title")).toString();
            return out;
        };
        QVERIFY(savedTitles().contains(QString::fromUtf8("Dog walking in Letná park")));

        app->settings()->setProhibitedCategories({ "Pet sitting" });
        QVERIFY(!savedTitles().contains(QString::fromUtf8("Dog walking in Letná park")));
        QVERIFY(app->jobs()->jobById(dog).value("unavailable").toBool());
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        QSignalSpy created(app->applications(), &ApplicationsService::applicationCreated);
        app->applications()->apply(dog, "please");
        QCOMPARE(failed.count(), 1);
        QCOMPARE(created.count(), 0);

        app->settings()->setProhibitedCategories({});
        QVERIFY(savedTitles().contains(QString::fromUtf8("Dog walking in Letná park")));
        QVERIFY(!app->jobs()->jobById(dog).value("unavailable").toBool());
        app->saved()->toggle(dog);
        QVERIFY(!app->saved()->isSaved(dog));
    }

    void privateProfilesAreMaskedForEmployers()
    {
        loginAs("worker1");
        app->safety()->setPrivateProfile(true);
        QVERIFY(app->safety()->privateProfile());

        loginAs("employer1");
        ApplicationsListModel* received = app->receivedApps();
        received->refresh();
        bool sawMasked = false;
        for (int i = 0; i < received->rowCount(); ++i) {
            const QString name = received->get(i).value("workerName").toString();
            QVERIFY(name != QStringLiteral("Eva Novák"));
            if (name == QStringLiteral("Eva N.")) sawMasked = true;
        }
        QVERIFY(sawMasked);

        loginAs("worker1");
        app->safety()->setPrivateProfile(false);
    }

    void communityFeed()
    {
        loginAs("worker1");
        FeedListModel* feed = app->feed();
        feed->refresh();
        QCOMPARE(feed->rowCount(), 5);                       // seeded demo posts

        QSignalSpy failed(app->posts(), &PostsService::failed);
        QCOMPARE(app->posts()->createPost("   "), 0);
        QCOMPARE(app->posts()->createPost(QString(PostsService::kMaxPostLength + 1, 'x')), 0);
        QCOMPARE(failed.count(), 2);

        const int mine = app->posts()->createPost("Looking for weekend tutoring in Praha 2");
        QVERIFY(mine > 0);
        feed->refresh();
        QCOMPARE(feed->get(0).value("id").toInt(), mine);  // newest first
        QVERIFY(feed->get(0).value("mine").toBool());

        QVERIFY(app->posts()->toggleLike(mine));
        QVERIFY(!app->posts()->toggleLike(mine));            // unlike
        QVERIFY(app->posts()->addComment(mine, "Me too!") > 0);
        feed->refresh();
        QCOMPARE(feed->get(0).value("commentCount").toInt(), 1);

        // Only the author can delete.
        loginAs("employer1");
        QVERIFY(!app->posts()->deletePost(mine));
        loginAs("worker1");
        QVERIFY(app->posts()->deletePost(mine));
        feed->refresh();
        QCOMPARE(feed->rowCount(), 5);

        // Blocking hides the other person's posts.
        const int employer2 = userId("employer2@demo.cz");
        QVERIFY(app->safety()->block(employer2));
        feed->refresh();
        for (int i = 0; i < feed->rowCount(); ++i)
            QVERIFY(feed->get(i).value("authorId").toInt() != employer2);
        QVERIFY(app->safety()->unblock(employer2));

        // Three reporters hide a post for everyone.
        loginAs("employer2");
        const int spam = app->posts()->createPost("Buy followers cheap!!!");
        for (const char* who : { "worker1", "worker2", "employer1" }) {
            loginAs(who);
            QVERIFY(app->safety()->report("post", spam, "Spam", ""));
        }
        loginAs("worker1");
        feed->refresh();
        for (int i = 0; i < feed->rowCount(); ++i)
            QVERIFY(feed->get(i).value("id").toInt() != spam);

        // The server's moderation flag (synced for online accounts, where other
        // people's reports never arrive) hides posts and comments as well.
        const int flagged = app->posts()->createPost("Flagged by the server");
        const int other = app->posts()->createPost("Has a flagged comment");
        const int flaggedComment = app->posts()->addComment(other, "Flagged comment");
        QVERIFY(flagged > 0 && other > 0 && flaggedComment > 0);
        QSqlQuery hp = Database::prepared(QStringLiteral("UPDATE posts SET hidden=1 WHERE id=:id"));
        hp.bindValue(QStringLiteral(":id"), flagged);
        QVERIFY(hp.exec());
        QSqlQuery hc = Database::prepared(QStringLiteral("UPDATE post_comments SET hidden=1 WHERE id=:id"));
        hc.bindValue(QStringLiteral(":id"), flaggedComment);
        QVERIFY(hc.exec());
        feed->refresh();
        bool sawOther = false;
        for (int i = 0; i < feed->rowCount(); ++i) {
            QVERIFY(feed->get(i).value("id").toInt() != flagged);
            sawOther = sawOther || feed->get(i).value("id").toInt() == other;
        }
        QVERIFY(sawOther);
        CommentsListModel comments;
        comments.setPostId(other);
        comments.refresh();
        QCOMPARE(comments.rowCount(), 0);
    }

    void publicProfiles()
    {
        loginAs("worker1");
        const QVariantMap employer = app->profiles()->publicProfile(userId("employer1@demo.cz"));
        QCOMPARE(employer.value("name").toString(), QStringLiteral("Prague Language School"));
        QCOMPARE(employer.value("role").toString(), QStringLiteral("employer"));
        QVERIFY(employer.value("openJobs").toInt() > 0);
        QVERIFY(!employer.value("isMe").toBool());
        QCOMPARE(app->profiles()->openJobsBy(userId("employer1@demo.cz")).size(),
                 employer.value("openJobs").toInt());

        // Private profiles show "First L." to others but the full name to the owner.
        app->safety()->setPrivateProfile(true);
        QCOMPARE(app->profiles()->publicProfile(userId("worker1@demo.cz")).value("name").toString(),
                 QStringLiteral("Eva Novák"));
        loginAs("employer1");
        QCOMPARE(app->profiles()->publicProfile(userId("worker1@demo.cz")).value("name").toString(),
                 QStringLiteral("Eva N."));
        loginAs("worker1");
        app->safety()->setPrivateProfile(false);

        // Blocked either way: the profile is unavailable.
        QVERIFY(app->safety()->block(userId("employer1@demo.cz")));
        QVERIFY(app->profiles()->publicProfile(userId("employer1@demo.cz")).value("unavailable").toBool());
        loginAs("employer1");
        QVERIFY(app->profiles()->publicProfile(userId("worker1@demo.cz")).value("unavailable").toBool());
        loginAs("worker1");
        QVERIFY(app->safety()->unblock(userId("employer1@demo.cz")));
    }
    void employerCompletesWorkflowOnce()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Complete once job", &jobId);
        QVERIFY(appId > 0);
        loginAs("employer1");
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 2);
        app->applications()->markCompleted(appId, 2);   // double click
        QCOMPARE(failed.count(), 0);
        QCOMPARE(appStatus(appId), QStringLiteral("completed"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM transactions WHERE application_id=%1").arg(appId)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE title='Job completed' AND link_id=%1")
                            .arg(jobId)), 1);
    }

    void invalidTransitionsRefused()
    {
        const int appId = applyToNewJob("Transition rules job");
        QVERIFY(appId > 0);
        loginAs("employer1");
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->markCompleted(appId, 2);      // pending -> completed
        QCOMPARE(failed.count(), 1);
        app->applications()->markInProgress(appId);     // pending -> in_progress
        QCOMPARE(failed.count(), 2);
        QCOMPARE(appStatus(appId), QStringLiteral("pending"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM transactions WHERE application_id=%1").arg(appId)), 0);

        app->applications()->acceptApplication(appId);
        QCOMPARE(failed.count(), 2);
        app->applications()->markCompleted(appId, 2);      // accepted -> completed skips "in progress"
        QCOMPARE(failed.count(), 3);
        QCOMPARE(appStatus(appId), QStringLiteral("accepted"));

        loginAs("worker1");
        app->applications()->withdraw(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("withdrawn"));
        loginAs("employer1");
        QSignalSpy failed2(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->acceptApplication(appId);  // withdrawn is final
        app->applications()->rejectApplication(appId);
        QCOMPARE(failed2.count(), 2);
        QCOMPARE(appStatus(appId), QStringLiteral("withdrawn"));

        // A worker can't withdraw once the job is under way.
        const int appId2 = applyToNewJob("Transition rules job 2");
        loginAs("employer1");
        app->applications()->acceptApplication(appId2);
        app->applications()->markInProgress(appId2);
        loginAs("worker1");
        QSignalSpy failed3(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->withdraw(appId2);
        QCOMPARE(failed3.count(), 1);
        QCOMPARE(appStatus(appId2), QStringLiteral("in_progress"));
    }

    void reviewRules()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Review rules job", &jobId);
        QVERIFY(appId > 0);
        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");

        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        QVERIFY(!app->reviews()->canReview(worker1, jobId));          // not completed yet
        QSignalSpy failed(app->reviews(), &ReviewsService::reviewFailed);
        app->reviews()->addReview(worker1, jobId, 5, "Too early");
        QCOMPARE(failed.count(), 1);

        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 2);
        QVERIFY(!app->reviews()->canReview(worker1, jobId));          // the worker hasn't confirmed yet
        loginAs("worker1");
        app->applications()->confirmCompleted(appId);
        loginAs("employer1");
        QVERIFY(app->reviews()->canReview(worker1, jobId));
        app->reviews()->addReview(worker1, jobId, 6, "off the scale");    // bad rating
        QCOMPARE(failed.count(), 2);
        app->reviews()->addReview(worker1, jobId, 5, QString(1001, 'x')); // comment too long
        QCOMPARE(failed.count(), 3);
        app->reviews()->addReview(worker1, jobId, 5, "Great work");
        QCOMPARE(failed.count(), 3);
        QVERIFY(!app->reviews()->canReview(worker1, jobId));          // already reviewed
        app->reviews()->addReview(worker1, jobId, 1, "Changed my mind");
        QCOMPARE(failed.count(), 4);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE job_id=%1 AND reviewer_id=%2")
                            .arg(jobId).arg(employer1)), 1);

        // Someone who never worked on the job can't review it.
        loginAs("worker2");
        QVERIFY(!app->reviews()->canReview(employer1, jobId));
        QSignalSpy stranger(app->reviews(), &ReviewsService::reviewFailed);
        app->reviews()->addReview(employer1, jobId, 1, "Never worked here");
        QCOMPARE(stranger.count(), 1);

        loginAs("worker1");
        QVERIFY(app->reviews()->canReview(employer1, jobId));
        QVERIFY(!app->reviews()->canReview(worker1, jobId));          // not yourself

        // The database refuses duplicates as well.
        QSqlQuery dup = Database::prepared(QStringLiteral(
            "INSERT INTO reviews(job_id, reviewer_id, target_id, rating, comment, created_at) "
            "VALUES(:j, :r, :t, 3, '', 0)"));
        dup.bindValue(QStringLiteral(":j"), jobId);
        dup.bindValue(QStringLiteral(":r"), employer1);
        dup.bindValue(QStringLiteral(":t"), worker1);
        QVERIFY(!dup.exec());
    }

    void deleteKeepsFinishedWork()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Delete guard job", &jobId);
        QVERIFY(appId > 0);
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->deleteJob(jobId);                     // work under way
        QCOMPARE(failed.count(), 1);
        app->applications()->markCompleted(appId, 2);
        loginAs("worker1");
        app->applications()->confirmCompleted(appId);
        loginAs("employer1");
        app->reviews()->addReview(userId("worker1@demo.cz"), jobId, 5, "Great");
        app->jobs()->deleteJob(jobId);                     // finished and reviewed
        QCOMPARE(failed.count(), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(jobId)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE job_id=%1").arg(jobId)), 1);

        // A job with only pending applications can still be deleted.
        int job2 = 0;
        QVERIFY(applyToNewJob("Delete guard job 2", &job2) > 0);
        loginAs("employer1");
        app->jobs()->deleteJob(job2);
        QCOMPARE(failed.count(), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(job2)), 0);
    }

    void jobByIdRespectsSafety()
    {
        const int adultJob = jobIdByTitle("Event assistant for weekend tasting");   // 18+, employer2
        const int barista = jobIdByTitle(QString::fromUtf8("Café barista — weekend shifts"));
        QVERIFY(adultJob > 0 && barista > 0);

        loginAs("worker2");   // 16
        QVariantMap j = app->jobs()->jobById(adultJob);
        QVERIFY(j.value("unavailable").toBool());
        QVERIFY(!j.contains("title"));
        QVERIFY(!app->jobs()->jobById(barista).value("unavailable").toBool());
        QCOMPARE(app->jobs()->jobById(barista).value("title").toString(),
                 QString::fromUtf8("Café barista — weekend shifts"));
        app->saved()->toggle(adultJob);                           // can't save what you can't see
        QVERIFY(!app->saved()->isSaved(adultJob));

        QVERIFY(app->safety()->block(userId("employer2@demo.cz")));
        QVERIFY(app->jobs()->jobById(barista).value("unavailable").toBool());
        QVERIFY(app->safety()->unblock(userId("employer2@demo.cz")));

        loginAs("worker1");   // 18
        QVERIFY(!app->jobs()->jobById(adultJob).value("unavailable").toBool());

        // Other employers' drafts are not available; the owner always sees theirs.
        loginAs("employer1");
        const int draft = app->jobs()->createJob({
            { "title", "Secret draft" }, { "description", "x" }, { "category", "Tutoring" },
            { "location", "Praha 1" }, { "paymentType", "fixed" }, { "payment", 500 },
            { "duration", "1 day" }, { "status", "draft" } });
        QVERIFY(draft > 0);
        QCOMPARE(app->jobs()->jobById(draft).value("title").toString(), QStringLiteral("Secret draft"));
        loginAs("worker1");
        QVERIFY(app->jobs()->jobById(draft).value("unavailable").toBool());
        loginAs("employer2");
        QVERIFY(!app->jobs()->jobById(adultJob).value("unavailable").toBool());
    }

    void setJobStatus()
    {
        loginAs("employer1");
        const int jobId = postJob("Status toggle job");
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));
        QCOMPARE(app->jobs()->jobById(jobId).value("status").toString(), QStringLiteral("closed"));
        QVERIFY(!app->jobs()->setJobStatus(jobId, "deleted"));
        QCOMPARE(failed.count(), 1);
        QVERIFY(app->jobs()->setJobStatus(jobId, "open"));
        loginAs("employer2");
        QSignalSpy failed2(app->jobs(), &JobsService::jobFailed);
        QVERIFY(!app->jobs()->setJobStatus(jobId, "closed"));
        QCOMPARE(failed2.count(), 1);
        loginAs("employer1");
        QCOMPARE(app->jobs()->jobById(jobId).value("status").toString(), QStringLiteral("open"));
    }

    void lengthLimits()
    {
        loginAs("employer1");
        const int jobId = postJob("Length limits job");
        loginAs("worker1");
        QSignalSpy appFailed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->apply(jobId, QString(5000, 'x'));
        QCOMPARE(appFailed.count(), 1);
        QVERIFY(!app->applications()->hasApplied(jobId));

        QSignalSpy profFailed(app->auth(), &AuthService::profileFailed);
        QVERIFY(!app->auth()->updateProfile({ { "bio", QString(1001, 'x') } }));
        QVERIFY(!app->auth()->updateProfile({ { "experience", QString(2001, 'x') } }));
        QCOMPARE(profFailed.count(), 2);
        QVERIFY(app->auth()->updateProfile({ { "bio", QString(1000, 'x') } }));
        QVERIFY(app->auth()->updateProfile({ { "bio", "Maths & English tutor" } }));

        const int conv = app->messaging()->openConversation(userId("employer1@demo.cz"), 0);
        QVERIFY(conv > 0);
        QSignalSpy msgFailed(app->messaging(), &MessagingService::messagingFailed);
        app->messaging()->sendMessage(conv, QString(4001, 'x'));
        QCOMPARE(msgFailed.count(), 1);

        loginAs("employer1");
        QSignalSpy jobFailed(app->jobs(), &JobsService::jobFailed);
        QVariantMap fields{ { "title", "Fine" }, { "description", "Fine" }, { "category", "Tutoring" },
                            { "location", "Praha 1" }, { "paymentType", "fixed" }, { "payment", 500 },
                            { "duration", "1 day" } };
        QVariantMap longTitle = fields; longTitle["title"] = QString(121, 'x');
        QVariantMap longDesc = fields; longDesc["description"] = QString(5001, 'x');
        QVariantMap nanPay = fields; nanPay["payment"] = std::numeric_limits<double>::quiet_NaN();
        QCOMPARE(app->jobs()->createJob(longTitle), -1);
        QCOMPARE(app->jobs()->createJob(longDesc), -1);
        QCOMPARE(app->jobs()->createJob(nanPay), -1);
        QCOMPARE(jobFailed.count(), 3);
        app->jobs()->updateJob(jobId, { { "title", QString(121, 'x') } });
        QCOMPARE(jobFailed.count(), 4);
        QCOMPARE(app->jobs()->jobById(jobId).value("title").toString(), QStringLiteral("Length limits job"));
    }

    void newJobFieldsAndFilters()
    {
        loginAs("employer1");
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QVariantMap fields{ { "title", "Several days fixed job" }, { "description", "x" },
                            { "category", "Tutoring" }, { "location", "Praha 2" },
                            { "paymentType", "fixed" }, { "payment", 900 }, { "duration", "3 days" },
                            { "durationKind", "days" }, { "experienceLevel", "some" } };
        const int id = app->jobs()->createJob(fields);
        QVERIFY(id > 0);
        QVariantMap bad = fields; bad["durationKind"] = "forever";
        QCOMPARE(app->jobs()->createJob(bad), -1);
        bad = fields; bad["experienceLevel"] = "guru";
        QCOMPARE(app->jobs()->createJob(bad), -1);
        QCOMPARE(failed.count(), 2);

        QVariantMap job = app->jobs()->jobById(id);
        QCOMPARE(job.value("durationKind").toString(), QStringLiteral("days"));
        QCOMPARE(job.value("experienceLevel").toString(), QStringLiteral("some"));
        // Defaults.
        const int plain = postJob("Plain defaults job");
        QCOMPARE(app->jobs()->jobById(plain).value("durationKind").toString(), QStringLiteral("hours"));
        QCOMPARE(app->jobs()->jobById(plain).value("experienceLevel").toString(), QStringLiteral("none"));
        app->jobs()->updateJob(plain, { { "durationKind", "ongoing" }, { "experienceLevel", "experienced" } });
        QCOMPARE(app->jobs()->jobById(plain).value("durationKind").toString(), QStringLiteral("ongoing"));
        QCOMPARE(app->jobs()->jobById(plain).value("experienceLevel").toString(), QStringLiteral("experienced"));
        app->jobs()->updateJob(plain, { { "durationKind", "forever" } });
        QCOMPARE(failed.count(), 3);
        QCOMPARE(app->jobs()->jobById(plain).value("durationKind").toString(), QStringLiteral("ongoing"));

        loginAs("worker1");
        JobsListModel* m = app->allJobs();
        auto allRows = [&](const char* key, const QString& value) {
            m->refresh();
            for (int i = 0; i < m->rowCount(); ++i)
                if (m->get(i).value(key).toString() != value) return false;
            return m->rowCount() > 0;
        };
        QVERIFY(m->roleNames().values().contains("durationKind"));
        QVERIFY(m->roleNames().values().contains("experienceLevel"));

        m->setProperty("durationKind", "days");
        QVERIFY(visibleTitles(m).contains("Several days fixed job"));
        QVERIFY(allRows("durationKind", "days"));
        m->setProperty("durationKind", "");
        m->setProperty("experienceLevel", "some");
        QVERIFY(visibleTitles(m).contains("Several days fixed job"));
        QVERIFY(allRows("experienceLevel", "some"));
        m->setProperty("experienceLevel", "");

        m->setProperty("paymentType", "fixed");
        QVERIFY(allRows("paymentType", "fixed"));
        QVERIFY(visibleTitles(m).contains("Several days fixed job"));
        // The minimum pay applies to the chosen pay type only.
        m->setProperty("paymentType", "hourly");
        m->setMinPayment(400);
        QVERIFY(allRows("paymentType", "hourly"));
        m->refresh();
        for (int i = 0; i < m->rowCount(); ++i)
            QVERIFY(m->get(i).value("payment").toDouble() >= 400);
        m->setProperty("paymentType", "fixed");
        QVERIFY(visibleTitles(m).contains("Several days fixed job"));   // 900 fixed, min 400 still
        m->setMinPayment(1000);
        QVERIFY(!visibleTitles(m).contains("Several days fixed job"));
        m->setMinPayment(0);
        m->setProperty("paymentType", "");

        // Location and "remote only" are independent.
        m->setLocation("Praha 2");
        m->setRemoteOnly(false);
        QVERIFY(allRows("location", "Praha 2"));
        m->setLocation("");
        const int all = visibleTitles(m).size();
        m->setRemoteOnly(true);
        QVERIFY(visibleTitles(m).size() < all);
        m->setRemoteOnly(false);
        QCOMPARE(visibleTitles(m).size(), all);
    }

    // Where a job can be: Praha 1..10, the places outside Prague (13 cities,
    // then "Jinde v ČR") and "Online", in that order, stored as they read.
    // Post a job and Find work both list them from JobsService.
    void locationChoicesInGroups()
    {
        const QStringList prague{ "Praha 1", "Praha 2", "Praha 3", "Praha 4", "Praha 5",
                                  "Praha 6", "Praha 7", "Praha 8", "Praha 9", "Praha 10" };
        const QStringList outside{ "Brno", "Ostrava", "Plzeň", "Liberec", "Olomouc", "České Budějovice",
                                   "Hradec Králové", "Ústí nad Labem", "Pardubice", "Zlín", "Jihlava",
                                   "Karlovy Vary", "Kladno", "Jinde v ČR" };
        auto column = [](const QVariantList& rows, const char* key) {
            QStringList out;
            for (const QVariant& r : rows) out << r.toMap().value(QString::fromLatin1(key)).toString();
            return out;
        };

        const QVariantList choices = app->jobs()->locationChoices();
        QCOMPARE(column(choices, "value"), prague + outside + QStringList{ "Online" });
        QCOMPARE(column(choices, "group"), QStringList(10, "Prague") + QStringList(14, "Outside Prague")
                                               + QStringList{ "Online" });
        // Shown as stored, except "Jinde v ČR" in the English app.
        QStringList shown = prague + outside + QStringList{ "Online" };
        shown[23] = "Elsewhere in Czechia";
        QCOMPARE(column(choices, "text"), shown);

        // Find work adds "Any location" and one option for each area.
        const QVariantList filters = app->jobs()->locationFilterChoices();
        const QStringList filterValues = QStringList{ "", "prague" } + prague + QStringList{ "outside" } + outside
                                         + QStringList{ "Online" };
        const QStringList filterTexts = QStringList{ "Any location", "All of Prague" } + prague
                                        + QStringList{ "Anywhere outside Prague" } + shown.mid(10);
        const QStringList filterGroups = QStringList{ "" } + QStringList(11, "Prague")
                                         + QStringList(15, "Outside Prague") + QStringList{ "Online" };
        QCOMPARE(column(filters, "value"), filterValues);
        QCOMPARE(column(filters, "text"), filterTexts);
        QCOMPARE(column(filters, "group"), filterGroups);

        QCOMPARE(app->jobs()->locationLabel("Jinde v ČR"), QStringLiteral("Elsewhere in Czechia"));
        QCOMPARE(app->jobs()->locationLabel("Online"), QStringLiteral("Online"));
        QCOMPARE(app->jobs()->locationLabel("Plzeň"), QStringLiteral("Plzeň"));
        QCOMPARE(app->jobs()->locationLabel("Praha 7"), QStringLiteral("Praha 7"));
        QCOMPARE(app->jobs()->locationLabel("Praha"), QStringLiteral("Praha"));   // older free text, as it is
        QCOMPARE(app->jobs()->locationFilterLabel("prague"), QStringLiteral("All of Prague"));
        QCOMPARE(app->jobs()->locationFilterLabel("outside"), QStringLiteral("Anywhere outside Prague"));
        QCOMPARE(app->jobs()->locationFilterLabel("Jinde v ČR"), QStringLiteral("Elsewhere in Czechia"));
        QCOMPARE(app->jobs()->locationFilterLabel("Brno"), QStringLiteral("Brno"));
        QCOMPARE(app->jobs()->locationFilterLabel(""), QString());
    }

    // An online job is always done remotely, as the server keeps it
    // (jobs_online_remote): ticked on create and on every edit, even one
    // that tries to untick it. Moving it elsewhere keeps the tick until the
    // employer takes it off. Locations the app took before stay accepted.
    void onlineJobsAreAlwaysRemote()
    {
        loginAs("employer1");
        const QVariantMap base{ { "description", "Online test job" }, { "category", "Programming" },
                                { "paymentType", "fixed" }, { "payment", 800 }, { "duration", "1 week" },
                                { "remote", false } };
        QVariantMap online = base;
        online.insert("title", "Online only job");
        online.insert("location", "Online");
        const int id = app->jobs()->createJob(online);
        QVERIFY(id > 0);
        QCOMPARE(app->jobs()->jobById(id).value("location").toString(), QStringLiteral("Online"));
        QVERIFY(app->jobs()->jobById(id).value("remote").toBool());

        app->jobs()->updateJob(id, { { "remote", false } });
        QVERIFY(app->jobs()->jobById(id).value("remote").toBool());
        app->jobs()->updateJob(id, { { "title", "Online only job, renamed" }, { "remote", false } });
        QVERIFY(app->jobs()->jobById(id).value("remote").toBool());

        // Moved away: the tick stays, and can then come off.
        app->jobs()->updateJob(id, { { "location", "Brno" } });
        QVERIFY(app->jobs()->jobById(id).value("remote").toBool());
        app->jobs()->updateJob(id, { { "remote", false } });
        QVERIFY(!app->jobs()->jobById(id).value("remote").toBool());
        // Moved back, with remote off in the same edit.
        app->jobs()->updateJob(id, { { "location", "Online" }, { "remote", false } });
        QVERIFY(app->jobs()->jobById(id).value("remote").toBool());

        // Places outside Prague are stored exactly, remote as chosen.
        QVariantMap city = base;
        city.insert("title", "Ústí job");
        city.insert("location", "Ústí nad Labem");
        const int cityId = app->jobs()->createJob(city);
        QVERIFY(cityId > 0);
        QCOMPARE(app->jobs()->jobById(cityId).value("location").toString(), QStringLiteral("Ústí nad Labem"));
        QVERIFY(!app->jobs()->jobById(cityId).value("remote").toBool());

        // Older free text the app accepted before still saves.
        QVariantMap legacy = base;
        legacy.insert("title", "Older place job");
        legacy.insert("location", "Praha");
        QVERIFY(app->jobs()->createJob(legacy) > 0);
    }

    // A shortlisted application shows as "Shortlisted" while it is
    // pending, and a review of a job the worker confirmed as "Confirmed by
    // both sides", from the rows a sync leaves.
    void shortlistedAndConfirmedShow()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Shortlist mark job", &jobId);
        QVERIFY(appId > 0);
        auto shortlistedOf = [this, appId] {
            app->myApplications()->refresh();
            for (int i = 0; i < app->myApplications()->rowCount(); ++i) {
                const QVariantMap row = app->myApplications()->get(i);
                if (row.value("id").toInt() == appId) return row;
            }
            return QVariantMap();
        };
        QCOMPARE(shortlistedOf().value("shortlisted").toBool(), false);
        Database::exec(QStringLiteral("UPDATE applications SET shortlisted_at = 1765000000 WHERE id = %1").arg(appId));
        QVariantMap row = shortlistedOf();
        QCOMPARE(row.value("status").toString(), QStringLiteral("pending"));
        QCOMPARE(row.value("shortlisted").toBool(), true);
        QCOMPARE(row.value("shortlistedAt").toLongLong(), 1765000000LL);
        // Once it has moved on, it isn't "Shortlisted" any more.
        Database::exec(QStringLiteral("UPDATE applications SET status = 'accepted' WHERE id = %1").arg(appId));
        QCOMPARE(shortlistedOf().value("shortlisted").toBool(), false);

        const int target = scalar(QStringLiteral("SELECT target_id FROM reviews GROUP BY target_id "
                                                 "ORDER BY COUNT(*) DESC, target_id LIMIT 1"));
        QVERIFY(target > 0);
        const int confirmed = scalar(QStringLiteral("SELECT MIN(id) FROM reviews WHERE target_id = %1").arg(target));
        // Jobs confirmed by earlier tests marked their reviews too: start from none.
        Database::exec(QStringLiteral("UPDATE reviews SET confirmed_job = 0"));
        Database::exec(QStringLiteral("UPDATE reviews SET confirmed_job = 1 WHERE id = %1").arg(confirmed));
        auto cleanup = qScopeGuard([] { Database::exec(QStringLiteral("UPDATE reviews SET confirmed_job = 0")); });
        ReviewsListModel reviews;
        reviews.setTargetUserId(target);
        reviews.refresh();
        QVERIFY(reviews.rowCount() >= 1);
        int marked = 0;
        for (int i = 0; i < reviews.rowCount(); ++i) {
            const QVariantMap r = reviews.get(i);
            QCOMPARE(r.value("confirmedJob").toBool(), r.value("id").toInt() == confirmed);
            marked += r.value("confirmedJob").toBool() ? 1 : 0;
        }
        QCOMPARE(marked, 1);
    }

    // A new job says when the work is, by the server's rules; "Schedule
    // details" left empty takes the schedule's text, and the duration kind
    // follows the schedule.
    void newJobNeedsWhenItIs()
    {
        loginAs("employer1");
        const QVariantMap base{ { "title", "Schedule rules job" }, { "description", "Schedule rules" },
                                { "category", "Gardening" }, { "location", "Praha 6" }, { "paymentType", "hourly" },
                                { "payment", 200 }, { "duration", "" }, { "scheduleKind", "" } };
        QVariantMap errors = app->jobs()->fieldErrors(base);
        QVERIFY(errors.contains("scheduleKind"));
        QVERIFY(errors.contains("duration"));

        const QDate today = schedule::pragueToday();
        QVariantMap weekly = base;
        weekly.insert("scheduleKind", "weekly");
        errors = app->jobs()->fieldErrors(weekly);
        QCOMPARE(errors.value("weekdays").toString(), QStringLiteral("Choose at least one day."));
        QVERIFY(!errors.contains("duration"));   // "Every week" fills it in
        weekly.insert("weekdays", QVariantList{ 6 });
        weekly.insert("startTime", "09:00");
        errors = app->jobs()->fieldErrors(weekly);
        QCOMPARE(errors.value("endTime").toString(), QStringLiteral("Choose the dates and times, or choose Flexible."));
        weekly.insert("endTime", "09:05");
        QCOMPARE(app->jobs()->fieldErrors(weekly).value("endTime").toString(),
                 QStringLiteral("A shift can be 15 minutes to 12 hours long."));
        weekly.insert("endTime", "13:00");
        QVariantMap once = base;
        once.insert("scheduleKind", "once");
        once.insert("startDate", today.addDays(-1).toString(Qt::ISODate));
        QCOMPARE(app->jobs()->fieldErrors(once).value("startDate").toString(), QStringLiteral("Choose a date from today on."));
        QVariantMap dates = base;
        dates.insert("scheduleKind", "dates");
        dates.insert("startDate", today.addDays(5).toString(Qt::ISODate));
        dates.insert("endDate", today.addDays(40).toString(Qt::ISODate));
        QVERIFY(app->jobs()->fieldErrors(dates).value("endDate").toString().startsWith("A run of dates can be at most 31 days"));
        QVERIFY(app->jobs()->fieldErrors(weekly).isEmpty());

        const int id = app->jobs()->createJob(weekly);
        QVERIFY(id > 0);
        auto cleanup = qScopeGuard([id] { Database::exec(QStringLiteral("DELETE FROM jobs WHERE id = %1").arg(id)); });
        const QVariantMap job = app->jobs()->jobById(id);
        QCOMPARE(job.value("duration").toString(), QStringLiteral("Every Saturday, 9:00–13:00"));
        QCOMPARE(job.value("durationKind").toString(), QStringLiteral("ongoing"));
        QCOMPARE(job.value("scheduleText").toString(), QStringLiteral("Every Saturday, 9:00–13:00"));
        QCOMPARE(job.value("durationDiffers").toBool(), false);
        QCOMPARE(job.value("weekdays").toList(), QVariantList{ 6 });
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id = %1 AND schedule_kind = 'weekly' "
                                       "AND weekdays = '6' AND start_time = '09:00:00' AND end_time = '13:00:00' "
                                       "AND start_date IS NULL AND end_date IS NULL").arg(id)), 1);
        // Flexible keeps only its kind, and the employer's duration kind.
        QVariantMap flexible = weekly;
        flexible.insert("scheduleKind", "flexible");
        flexible.insert("durationKind", "days");
        flexible.insert("title", "Schedule rules flexible");
        const int flex = app->jobs()->createJob(flexible);
        QVERIFY(flex > 0);
        auto cleanupFlex = qScopeGuard([flex] { Database::exec(QStringLiteral("DELETE FROM jobs WHERE id = %1").arg(flex)); });
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id = %1 AND schedule_kind = 'flexible' "
                                       "AND weekdays IS NULL AND start_time IS NULL AND end_time IS NULL "
                                       "AND duration_kind = 'days' AND duration = 'Flexible hours'").arg(flex)), 1);
    }

    // The employer's own "Schedule details" stay when the schedule changes;
    // the schedule's own text follows it. An edit of something else leaves
    // the schedule alone.
    void postFormKeepsOwnScheduleText()
    {
        loginAs("employer1");
        QVariantMap fields{ { "title", "Own details job" }, { "description", "Own schedule details" },
                            { "category", "Gardening" }, { "location", "Praha 6" }, { "paymentType", "hourly" },
                            { "payment", 200 }, { "duration", "Mornings, ask me first" }, { "scheduleKind", "weekly" },
                            { "weekdays", QVariantList{ 6 } }, { "startTime", "09:00" }, { "endTime", "13:00" } };
        const int own = app->jobs()->createJob(fields);
        fields.insert("title", "Generated details job");
        fields.insert("duration", "");
        const int generated = app->jobs()->createJob(fields);
        QVERIFY(own > 0 && generated > 0);
        auto cleanup = qScopeGuard([own, generated] {
            Database::exec(QStringLiteral("DELETE FROM jobs WHERE id IN (%1, %2)").arg(own).arg(generated));
        });
        const QVariantMap sunday{ { "scheduleKind", "weekly" }, { "weekdays", QVariantList{ 7 } },
                                  { "startTime", "09:00" }, { "endTime", "13:00" } };
        app->jobs()->updateJob(own, sunday);
        app->jobs()->updateJob(generated, sunday);
        QCOMPARE(app->jobs()->jobById(own).value("duration").toString(), QStringLiteral("Mornings, ask me first"));
        QCOMPARE(app->jobs()->jobById(own).value("durationDiffers").toBool(), true);
        QCOMPARE(app->jobs()->jobById(own).value("weekdays").toList(), QVariantList{ 7 });
        QCOMPARE(app->jobs()->jobById(generated).value("duration").toString(), QStringLiteral("Every Sunday, 9:00–13:00"));

        // The form's live rule says the same.
        const QVariantMap saturday{ { "scheduleKind", "weekly" }, { "weekdays", QVariantList{ 6 } },
                                    { "startTime", "09:00" }, { "endTime", "13:00" } };
        QVariantMap details = app->jobs()->scheduleDetails("Mornings, ask me first", saturday, sunday);
        QCOMPARE(details.value("own").toBool(), true);
        QCOMPARE(details.value("text").toString(), QStringLiteral("Mornings, ask me first"));
        details = app->jobs()->scheduleDetails("Every Saturday, 9:00–13:00", saturday, sunday);
        QCOMPARE(details.value("own").toBool(), false);
        QCOMPARE(details.value("text").toString(), QStringLiteral("Every Sunday, 9:00–13:00"));

        // An edit of the title only: the schedule and its text stay.
        app->jobs()->updateJob(generated, { { "title", "Generated details job, renamed" } });
        QCOMPARE(app->jobs()->jobById(generated).value("duration").toString(), QStringLiteral("Every Sunday, 9:00–13:00"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id = %1 AND weekdays = '7'").arg(generated)), 1);
    }

    // Post a job says before Publish that every job open to people under 18
    // waits for a moderator (server: private.listing_youth_review), whatever
    // its schedule details.
    void postFormSaysAYouthJobIsChecked()
    {
        const QVariantMap flexible{ { "scheduleKind", "flexible" }, { "duration", "Sobota dopoledne, asi 3 hodiny" },
                                    { "minAge", 15 } };
        QVERIFY(app->jobs()->youthReviewed(flexible));
        QVariantMap adult = flexible;
        adult.insert("minAge", 18);
        QVERIFY(!app->jobs()->youthReviewed(adult));
        QVariantMap weekly{ { "scheduleKind", "weekly" }, { "weekdays", QVariantList{ 6 } }, { "startTime", "09:00" },
                            { "endTime", "13:00" }, { "minAge", 16 } };
        weekly.insert("duration", app->jobs()->scheduleText(weekly));
        QVERIFY(app->jobs()->youthReviewed(weekly));
        weekly.insert("duration", QString());
        QVERIFY(app->jobs()->youthReviewed(weekly));
        weekly.insert("minAge", 18);
        QVERIFY(!app->jobs()->youthReviewed(weekly));
    }

    // "Schedule details" still in the Czech text of the stored schedule (as
    // the website writes it) is the schedule's own text too: a new schedule
    // gives it the new English text.
    void czechScheduleTextIsRegenerated()
    {
        loginAs("employer1");
        const int id = app->jobs()->createJob({ { "title", "Czech details job" }, { "description", "Czech details" },
                                                { "category", "Gardening" }, { "location", "Praha 6" },
                                                { "paymentType", "hourly" }, { "payment", 200 },
                                                { "duration", QStringLiteral("Každou sobotu, 9:00–13:00") },
                                                { "scheduleKind", "weekly" }, { "weekdays", QVariantList{ 6 } },
                                                { "startTime", "09:00" }, { "endTime", "13:00" } });
        QVERIFY(id > 0);
        auto cleanup = qScopeGuard([id] { Database::exec(QStringLiteral("DELETE FROM jobs WHERE id = %1").arg(id)); });
        QCOMPARE(app->jobs()->jobById(id).value("durationDiffers").toBool(), false);
        app->jobs()->updateJob(id, { { "duration", QStringLiteral("Každou sobotu, 9:00–13:00") },
                                     { "scheduleKind", "weekly" }, { "weekdays", QVariantList{ 7 } },
                                     { "startTime", "10:00" }, { "endTime", "13:00" } });
        QCOMPARE(app->jobs()->jobById(id).value("duration").toString(), QStringLiteral("Every Sunday, 10:00–13:00"));
    }

    // Find work's areas: "All of Prague" is any Praha N, "Anywhere outside
    // Prague" any city or "Jinde v ČR"; a place on its own is just that
    // place. "Remote only" includes online jobs.
    // Find work's When chips: each narrows to the jobs it fits, a job
    // without a schedule never fits, and a job whose last day has passed
    // leaves every list but its owner's. Each row reads its schedule.
    void whenChipsNarrowFindWork()
    {
        loginAs("employer1");
        const QDate today = schedule::pragueToday();
        // The next Saturday and the next Monday, as Prague counts days.
        const QDate saturday = today.addDays((6 - today.dayOfWeek() + 7) % 7 + 7);
        const QDate monday = today.addDays((1 - today.dayOfWeek() + 7) % 7 + 7);
        const QDate summer(today.year() + 1, 7, 6);
        struct Row { const char* title; QString kind, start, end, weekdays, from, to; };
        const QList<Row> rows{
            { "When test Saturdays", "weekly", {}, {}, "6", "09:00:00", "13:00:00" },
            { "When test one Saturday", "once", saturday.toString(Qt::ISODate), {}, {}, {}, {} },
            { "When test after school", "once", monday.toString(Qt::ISODate), {}, {}, "15:00:00", "19:00:00" },
            { "When test summer camp", "dates", summer.toString(Qt::ISODate), summer.addDays(4).toString(Qt::ISODate),
              {}, "08:00:00", "14:00:00" },
            { "When test flexible", "flexible", {}, {}, {}, {}, {} },
            { "When test no schedule", {}, {}, {}, {}, {}, {} },
            { "When test passed", "once", today.addDays(-1).toString(Qt::ISODate), {}, {}, "09:00:00", "12:00:00" },
        };
        for (const Row& r : rows) {
            const int id = app->jobs()->createJob({ { "title", r.title }, { "description", QStringLiteral("When test") },
                                                    { "category", "Gardening" }, { "location", "Praha 5" },
                                                    { "paymentType", "hourly" }, { "payment", 200 },
                                                    { "duration", "2 h" } });
            QVERIFY(id > 0);
            QSqlQuery u = Database::prepared(QStringLiteral(
                "UPDATE jobs SET schedule_kind = :k, start_date = :s, end_date = :e, weekdays = :w, "
                "start_time = :a, end_time = :b WHERE id = :id"));
            const auto orNull = [](const QString& v) { return v.isEmpty() ? QVariant() : QVariant(v); };
            u.bindValue(":k", orNull(r.kind));
            u.bindValue(":s", orNull(r.start));
            u.bindValue(":e", orNull(r.end));
            u.bindValue(":w", orNull(r.weekdays));
            u.bindValue(":a", orNull(r.from));
            u.bindValue(":b", orNull(r.to));
            u.bindValue(":id", id);
            QVERIFY(u.exec());
        }
        auto cleanup = qScopeGuard([] { Database::exec(QStringLiteral("DELETE FROM jobs WHERE title LIKE 'When test%'")); });
        app->myPostedJobs()->refresh();
        QStringList mine;
        for (int i = 0; i < app->myPostedJobs()->rowCount(); ++i) mine << app->myPostedJobs()->get(i).value("title").toString();
        QVERIFY2(mine.contains("When test passed"), "the owner still sees a job that has ended");

        loginAs("worker1");
        JobsListModel* m = app->allJobs();
        m->resetFilters();
        auto whenTitles = [&](const QStringList& when) {
            m->setWhen(when);
            QStringList out;
            for (const QString& t : visibleTitles(m))
                if (t.startsWith("When test")) out << t;
            out.sort();
            return out;
        };
        QCOMPARE(whenTitles({}), (QStringList{ "When test Saturdays", "When test after school", "When test flexible",
                                               "When test no schedule", "When test one Saturday",
                                               "When test summer camp" }));
        QCOMPARE(whenTitles({ "weekend" }), (QStringList{ "When test Saturdays", "When test one Saturday" }));
        QCOMPARE(whenTitles({ "afterschool" }), QStringList{ "When test after school" });
        QCOMPARE(whenTitles({ "summer" }), QStringList{ "When test summer camp" });
        QCOMPARE(whenTitles({ "summer", "weekend" }), QStringList());
        QCOMPARE(m->when(), (QStringList{ "weekend", "summer" }));
        m->resetFilters();
        QCOMPARE(m->when(), QStringList());

        m->refresh();
        for (int i = 0; i < m->rowCount(); ++i) {
            const QVariantMap row = m->get(i);
            if (row.value("title").toString() == QLatin1String("When test Saturdays")) {
                QCOMPARE(row.value("scheduleKind").toString(), QStringLiteral("weekly"));
                QCOMPARE(row.value("weekdays").toList(), QVariantList{ 6 });
                QCOMPARE(row.value("startTime").toString(), QStringLiteral("09:00"));
                QCOMPARE(row.value("endTime").toString(), QStringLiteral("13:00"));
                QCOMPARE(row.value("scheduleText").toString(), QStringLiteral("Every Saturday, 9:00–13:00"));
            } else if (row.value("title").toString() == QLatin1String("When test no schedule")) {
                QCOMPARE(row.value("scheduleKind").toString(), QString());
                QCOMPARE(row.value("weekdays").toList(), QVariantList());
                QCOMPARE(row.value("scheduleText").toString(), QString());
            }
        }
    }

    void locationAreasFilterJobs()
    {
        loginAs("employer1");
        const QList<QPair<QString, QString>> jobs{
            { "Area test Praha 3", "Praha 3" }, { "Area test Praha 10", "Praha 10" },
            { "Area test Brno", "Brno" }, { "Area test Karlovy Vary", "Karlovy Vary" },
            { "Area test elsewhere", "Jinde v ČR" }, { "Area test online", "Online" },
            { "Area test old Praha", "Praha" } };
        for (const auto& [title, place] : jobs)
            QVERIFY(app->jobs()->createJob({ { "title", title }, { "description", "Area test: " + title },
                                             { "category", "Gardening" }, { "location", place },
                                             { "paymentType", "hourly" }, { "payment", 200 },
                                             { "duration", "2 h" }, { "remote", false } }) > 0);
        // An online row from before the rule (e.g. written by an older copy).
        Database::exec("UPDATE jobs SET remote = 0 WHERE title = 'Area test online'");

        loginAs("worker1");
        JobsListModel* m = app->allJobs();
        m->resetFilters();
        auto areaTitles = [&](const QString& location) {
            m->setLocation(location);
            QStringList out;
            for (const QString& t : visibleTitles(m))
                if (t.startsWith("Area test")) out << t;
            out.sort();
            return out;
        };
        QCOMPARE(areaTitles("prague"), (QStringList{ "Area test Praha 10", "Area test Praha 3" }));
        QCOMPARE(areaTitles("outside"),
                 (QStringList{ "Area test Brno", "Area test Karlovy Vary", "Area test elsewhere" }));
        QCOMPARE(areaTitles("Karlovy Vary"), QStringList{ "Area test Karlovy Vary" });
        QCOMPARE(areaTitles("Jinde v ČR"), QStringList{ "Area test elsewhere" });
        QCOMPARE(areaTitles("Online"), QStringList{ "Area test online" });
        QCOMPARE(areaTitles("Praha 3"), QStringList{ "Area test Praha 3" });
        QCOMPARE(areaTitles("").size(), jobs.size());

        // Every job any area shows is also in the full list, and the areas
        // don't overlap.
        m->setLocation("prague");
        for (int i = 0; i < m->rowCount(); ++i)
            QVERIFY(m->get(i).value("location").toString().startsWith("Praha "));

        m->setLocation("");
        m->setRemoteOnly(true);
        QStringList remote = visibleTitles(m);
        QVERIFY(remote.contains("Area test online"));
        QVERIFY(!remote.contains("Area test Brno"));
        m->setLocation("outside");
        QVERIFY(!visibleTitles(m).contains("Area test Brno"));
        m->resetFilters();
    }

    void resetKeepsSession()
    {
        loginAs("worker1");
        QSettings raw;
        raw.setValue(QStringLiteral("online/userId"), QStringLiteral("kept"));
        app->settings()->setDark(false);
        app->settings()->setReduceMotion(true);
        QVERIFY(QSettings().value(QStringLiteral("ui/reduceMotion")).toBool());
        app->settings()->setMinAgeAllowed(18);
        app->settings()->setProhibitedCategories({ "Tutoring" });
        app->safety()->setPrivateProfile(true);
        QVERIFY(app->safety()->privateProfile());
        QSignalSpy dark(app->settings(), &Settings::darkChanged);
        app->resetPreferences();
        QVERIFY(dark.count() >= 1);
        QVERIFY(app->settings()->dark());
        QVERIFY(!app->settings()->reduceMotion());
        QCOMPARE(app->settings()->minAgeAllowed(), 15);
        QVERIFY(app->settings()->prohibitedCategories().isEmpty());
        // The Settings page promises workers their profile is no longer private.
        QVERIFY(!app->safety()->privateProfile());
        QVERIFY(app->session()->loggedIn());
        QSettings after;
        QCOMPARE(after.value(QStringLiteral("online/userId")).toString(), QStringLiteral("kept"));
        after.remove(QStringLiteral("online/userId"));
    }

    void privateNamesMasked()
    {
        const int employer1 = userId("employer1@demo.cz");
        const int worker1 = userId("worker1@demo.cz");
        loginAs("worker1");
        app->safety()->setPrivateProfile(true);

        loginAs("employer1");
        ReviewsListModel reviews;
        reviews.setTargetUserId(employer1);
        reviews.refresh();
        bool sawMasked = false;
        for (int i = 0; i < reviews.rowCount(); ++i) {
            const QString name = reviews.get(i).value("reviewerName").toString();
            QVERIFY(name != QString::fromUtf8("Eva Novák"));
            if (name == QStringLiteral("Eva N.")) sawMasked = true;
        }
        QVERIFY(sawMasked);

        // Notifications from a private profile carry the masked name.
        const int jobId = postJob("Masked notification job");
        loginAs("worker1");
        app->applications()->apply(jobId, "hello");
        QSqlQuery n = Database::prepared(QStringLiteral(
            "SELECT body FROM notifications WHERE user_id=:u AND link_id=:j ORDER BY id DESC LIMIT 1"));
        n.bindValue(QStringLiteral(":u"), employer1);
        n.bindValue(QStringLiteral(":j"), jobId);
        QVERIFY(n.exec() && n.next());
        QVERIFY2(n.value(0).toString().startsWith(QStringLiteral("Eva N.")), qPrintable(n.value(0).toString()));
        app->safety()->setPrivateProfile(false);

        // Reviews by someone you blocked (or who blocked you) are hidden.
        loginAs("employer1");
        QVERIFY(app->safety()->block(worker1));
        reviews.refresh();
        for (int i = 0; i < reviews.rowCount(); ++i)
            QVERIFY(reviews.get(i).value("reviewerId").toInt() != worker1);
        QVERIFY(app->safety()->unblock(worker1));
        reviews.refresh();
        bool sawWorker = false;
        for (int i = 0; i < reviews.rowCount(); ++i)
            sawWorker = sawWorker || reviews.get(i).value("reviewerId").toInt() == worker1;
        QVERIFY(sawWorker);
    }

    void profileExperience()
    {
        loginAs("worker1");
        QVERIFY(app->auth()->updateProfile({ { "experience", "Two years of tutoring" } }));
        QCOMPARE(app->auth()->profile().value("experience").toString(), QStringLiteral("Two years of tutoring"));
        loginAs("employer1");
        QCOMPARE(app->profiles()->publicProfile(userId("worker1@demo.cz")).value("experience").toString(),
                 QStringLiteral("Two years of tutoring"));
    }

    void dashboardHelpers()
    {
        loginAs("worker1");
        const QVariantList upcoming = app->applications()->upcomingJobs();
        QVERIFY(!upcoming.isEmpty());
        for (const QVariant& v : upcoming) {
            const QVariantMap m = v.toMap();
            QVERIFY(m.contains("id") && m.contains("jobId") && m.contains("jobTitle")
                    && m.contains("otherName") && m.contains("paymentDisplay"));
            const QString st = m.value("status").toString();
            QVERIFY(st == QLatin1String("accepted") || st == QLatin1String("in_progress"));
        }
        const QVariantMap w = app->applications()->earningsSummary();
        QVERIFY(w.value("total").toDouble() > 0);
        QVERIFY(w.value("completedCount").toInt() > 0);
        QVERIFY(w.contains("thisMonth"));
        QVERIFY(w.value("thisMonth").toDouble() <= w.value("total").toDouble());

        loginAs("employer1");
        QVERIFY(!app->applications()->upcomingJobs().isEmpty());
        const QVariantMap e = app->applications()->earningsSummary();
        QVERIFY(e.value("spent").toDouble() > 0);
        QVERIFY(e.value("completedCount").toInt() > 0);
        QVERIFY(e.contains("thisMonth"));
    }

    void demoListingsAreFlagged()
    {
        // Seeded jobs carry isDemo in every list that shows them; real ones don't.
        loginAs("worker1");
        bool upcomingDemo = false;
        for (const QVariant& v : app->applications()->upcomingJobs()) {
            QVERIFY(v.toMap().contains("isDemo"));
            upcomingDemo = upcomingDemo || v.toMap().value("isDemo").toBool();
        }
        QVERIFY(upcomingDemo);
        app->myApplications()->refresh();
        QVERIFY(app->myApplications()->rowCount() > 0);
        bool sawDemo = false;
        for (int i = 0; i < app->myApplications()->rowCount(); ++i)
            sawDemo = sawDemo || app->myApplications()->get(i).value("isDemo").toBool();
        QVERIFY(sawDemo);

        loginAs("employer1");
        const int real = postJob(QStringLiteral("Real listing for the demo flag"));
        QVERIFY(real > 0);
        app->myPostedJobs()->refresh();
        bool sawReal = false, sawSeeded = false;
        for (int i = 0; i < app->myPostedJobs()->rowCount(); ++i) {
            const QVariantMap j = app->myPostedJobs()->get(i);
            if (j.value("id").toInt() == real) { sawReal = true; QVERIFY(!j.value("isDemo").toBool()); }
            else if (j.value("isDemo").toBool()) sawSeeded = true;
        }
        QVERIFY(sawReal && sawSeeded);
        app->jobs()->deleteJob(real);
    }

    void employerAvatarColourTravelsWithJobs()
    {
        // Job cards and details use the employer's stored colour, the same one
        // Community posts and the public profile show.
        loginAs("worker1");
        const int dog = jobIdByTitle(QString::fromUtf8("Dog walking in Letná park"));
        QSqlQuery q(QStringLiteral("SELECT u.avatar_color FROM jobs j JOIN users u ON u.id = j.employer_id "
                                   "WHERE j.id = %1").arg(dog), Database::db());
        QVERIFY(q.next());
        const QString colour = q.value(0).toString();
        QVERIFY(!colour.isEmpty());
        QCOMPARE(app->jobs()->jobById(dog).value("employerAvatarColor").toString(), colour);
        app->allJobs()->refresh();
        bool seen = false;
        for (int i = 0; i < app->allJobs()->rowCount(); ++i) {
            const QVariantMap j = app->allJobs()->get(i);
            if (j.value("id").toInt() == dog) {
                seen = true;
                QCOMPARE(j.value("employerAvatarColor").toString(), colour);
            }
        }
        QVERIFY(seen);
        QSqlQuery me(QStringLiteral("SELECT avatar_color FROM users WHERE id = %1")
                         .arg(app->session()->currentUserId()), Database::db());
        QVERIFY(me.next());
        QCOMPARE(app->session()->currentUserAvatarColor(), me.value(0).toString());
    }

    void refreshAllAnnouncesNewData()
    {
        // A sync refreshes the models without the per-service signals; pages
        // recompute dashboard values (upcoming jobs, earnings) on this one.
        QSignalSpy refreshed(app, &AppContext::dataRefreshed);
        app->refreshAll();
        QCOMPARE(refreshed.count(), 1);
    }

    void categoryRename()
    {
        bool found = false;
        for (int i = 0; i < app->categories()->rowCount(); ++i) {
            const QString n = app->categories()->get(i).value("name").toString();
            QVERIFY(n != QStringLiteral("Social media"));
            found = found || n == QStringLiteral("Social media management");
        }
        QVERIFY(found);
    }

    void conversationSearch()
    {
        loginAs("worker1");
        const int employer1 = userId("employer1@demo.cz");
        const int employer2 = userId("employer2@demo.cz");
        const int a = app->messaging()->openConversation(employer1);
        const int b = app->messaging()->openConversation(employer2);
        QVERIFY(a > 0 && b > 0 && a != b);
        app->messaging()->sendMessage(a, QStringLiteral("Zebra crossing near the school"));
        app->messaging()->sendMessage(b, QStringLiteral("See you on Monday"));

        ConversationsListModel* convs = app->conversations();
        auto ids = [convs] {
            QList<int> out;
            for (int i = 0; i < convs->rowCount(); ++i)
                out << convs->get(i).value(QStringLiteral("id")).toInt();
            return out;
        };
        const int total = convs->rowCount();
        QVERIFY(ids().contains(a) && ids().contains(b));

        // Last message, case-insensitive.
        QSignalSpy termChanged(convs, &ConversationsListModel::searchTermChanged);
        convs->setSearchTerm(QStringLiteral("  zEBRA "));
        QCOMPARE(termChanged.count(), 1);
        QCOMPARE(ids(), QList<int>{ a });
        QCOMPARE(convs->property("count").toInt(), 1);

        // Other user's name.
        const QString otherName = convs->getById(b).value(QStringLiteral("otherUserName")).toString();
        QVERIFY(!otherName.isEmpty());
        convs->setSearchTerm(otherName.toUpper());
        QVERIFY(ids().contains(b));
        QVERIFY(!ids().contains(a));

        // Filtered-out conversations can still be looked up by id (chat header).
        QCOMPARE(convs->getById(a).value(QStringLiteral("id")).toInt(), a);

        convs->setSearchTerm(QStringLiteral("no conversation matches this"));
        QCOMPARE(convs->rowCount(), 0);

        // A refresh keeps the filter; clearing it shows everything again.
        convs->refresh();
        QCOMPARE(convs->rowCount(), 0);
        convs->setSearchTerm(QString());
        QCOMPARE(convs->rowCount(), total);
    }

    // A v5 database (demo data seeded before the spec fields existed) upgraded
    // to v6 ends up with the same filter values as a fresh install, and its
    // jobs/profiles pulls start over so rows pulled by v5 get the new fields.
    void upgradeFromV5MatchesFreshInstall()
    {
        const QString mainDb = Database::instance().fileName();
        QVERIFY(Database::instance().open(QStringLiteral("upgrade-v5.db")));
        QVERIFY(Migrations::migrate());
        SeedData::populateIfEmpty(nullptr);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs")), 30);
        const int emp = userId(QStringLiteral("employer1@demo.cz"));
        QVERIFY(emp > 0);

        // Back to what v5 had.
        for (const char* sql : {
                 "DROP INDEX idx_reviews_once",
                 "ALTER TABLE applications DROP COLUMN hours",
                 "ALTER TABLE jobs DROP COLUMN duration_kind",
                 "ALTER TABLE jobs DROP COLUMN experience_level",
                 "ALTER TABLE profiles DROP COLUMN experience",
                 "ALTER TABLE profiles DROP COLUMN hidden_categories",
                 "DROP TABLE sync_base",
                 "ALTER TABLE sync_state DROP COLUMN settled",
                 "DROP INDEX idx_jobs_insert", "ALTER TABLE jobs DROP COLUMN insert_id",
                 "DROP INDEX idx_applications_insert", "ALTER TABLE applications DROP COLUMN insert_id",
                 "DROP INDEX idx_conversations_insert", "ALTER TABLE conversations DROP COLUMN insert_id",
                 "DROP INDEX idx_messages_insert", "ALTER TABLE messages DROP COLUMN insert_id",
                 "DROP INDEX idx_reviews_insert", "ALTER TABLE reviews DROP COLUMN insert_id",
                 "DROP INDEX idx_reports_insert", "ALTER TABLE reports DROP COLUMN insert_id",
                 "DROP INDEX idx_posts_insert", "ALTER TABLE posts DROP COLUMN insert_id",
                 "DROP INDEX idx_post_comments_insert", "ALTER TABLE post_comments DROP COLUMN insert_id",
                 "ALTER TABLE notifications DROP COLUMN actor_id",
                 "ALTER TABLE conversations DROP COLUMN minor_adult",
                 "DROP TABLE own_verification",
                 "ALTER TABLE users DROP COLUMN verification",
                 "ALTER TABLE users DROP COLUMN verified_company_name",
                 "ALTER TABLE jobs DROP COLUMN schedule_kind", "ALTER TABLE jobs DROP COLUMN start_date",
                 "ALTER TABLE jobs DROP COLUMN end_date", "ALTER TABLE jobs DROP COLUMN weekdays",
                 "ALTER TABLE jobs DROP COLUMN start_time", "ALTER TABLE jobs DROP COLUMN end_time",
                 "ALTER TABLE applications DROP COLUMN shortlisted_at",
                 "ALTER TABLE reviews DROP COLUMN confirmed_job",
                 "ALTER TABLE applications DROP COLUMN worker_confirmed_at",
                 "ALTER TABLE applications DROP COLUMN cancel_reason",
                 "ALTER TABLE applications DROP COLUMN cancelled_by",
                 "ALTER TABLE reviews DROP COLUMN hidden", "ALTER TABLE reviews DROP COLUMN deleted",
                 "UPDATE jobs SET category = 'Social media' WHERE category = 'Social media management'",
                 "INSERT OR REPLACE INTO sync_state(table_name, cursor) VALUES "
                 "  ('jobs', '2026-12-01T00:00:00+00:00'), ('profiles', '2026-12-01T00:00:00+00:00'), "
                 "  ('messages', '2026-12-01T00:00:00+00:00')",
                 // v18's, which an older copy doesn't have either.
                 "DROP TRIGGER jobs_delete_conversations",
                 "DROP INDEX idx_conv_pair",
                 "ALTER TABLE conversations DROP COLUMN former_job_id",
                 // v19's (a new employer's first listing under review).
                 "ALTER TABLE jobs DROP COLUMN review_state", "ALTER TABLE jobs DROP COLUMN review_reason",
                 "CREATE UNIQUE INDEX idx_conv_pair ON conversations(user_a, user_b, COALESCE(job_id, 0))",
                 "UPDATE meta SET value = '5' WHERE key = 'schema_version'" }) {
            QSqlQuery q(Database::db());
            QVERIFY2(q.exec(QString::fromLatin1(sql)), sql);
        }
        // Jobs of the user's own (not seeded) and one pulled from the server.
        for (const auto& [title, duration, remote] : std::initializer_list<std::tuple<QString, QString, QString>>{
                 { "Own weekend job", "weekend", {} }, { "Own fortnight job", "2 weeks", {} },
                 { "Own day job", "1 day", {} }, { "Own short job", "3 h", {} },
                 { "Pulled weekend job", "weekend", "remote-1" } }) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, "
                "                 duration, remote, skills, status, min_age, created_at, remote_id) "
                "VALUES(:e, :t, 'x', 'Tutoring', 'Praha 1', 'hourly', 100, :d, 0, '', 'open', 15, 0, :r)"));
            q.bindValue(QStringLiteral(":e"), emp);
            q.bindValue(QStringLiteral(":t"), title);
            q.bindValue(QStringLiteral(":d"), duration);
            q.bindValue(QStringLiteral(":r"), remote.isEmpty() ? QVariant() : QVariant(remote));
            QVERIFY(q.exec());
        }

        QVERIFY(Migrations::migrate());
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key='schema_version'")),
                 Migrations::kCurrentVersion);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM pragma_table_info('applications') WHERE name='hours'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM pragma_table_info('profiles') WHERE name='hidden_categories'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM pragma_table_info('conversations') WHERE name='former_job_id'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sqlite_master WHERE name='sync_base'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM pragma_table_info('notifications') WHERE name='actor_id'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key='sync_seed_base'")), 1);

        const auto fieldsOf = [](const QString& title) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "SELECT duration_kind || '/' || experience_level FROM jobs WHERE title = :t"));
            q.bindValue(QStringLiteral(":t"), title);
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        const QList<SeedData::DemoJobFields> demo = SeedData::demoJobFields();
        QCOMPARE(demo.size(), 30);
        for (const SeedData::DemoJobFields& j : demo)
            QCOMPARE(fieldsOf(j.title), j.durationKind + QLatin1Char('/') + j.experienceLevel);
        QCOMPARE(fieldsOf(QStringLiteral("Dog-sitting over the weekend")), QStringLiteral("days/none"));

        QCOMPARE(fieldsOf(QStringLiteral("Own weekend job")), QStringLiteral("days/none"));
        QCOMPARE(fieldsOf(QStringLiteral("Own fortnight job")), QStringLiteral("ongoing/none"));
        QCOMPARE(fieldsOf(QStringLiteral("Own day job")), QStringLiteral("day/none"));
        QCOMPARE(fieldsOf(QStringLiteral("Own short job")), QStringLiteral("hours/none"));
        // Server rows are not guessed: the restarted pull brings their values.
        QCOMPARE(fieldsOf(QStringLiteral("Pulled weekend job")), QStringLiteral("hours/none"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE category = 'Social media'")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name IN ('jobs', 'profiles')")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = 'messages'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key = 'sync_backfill_v6'")), 1);

        QVERIFY(Database::instance().open(mainDb));
    }

    // A 1.1 database (v14) upgraded to v15 keeps every row. The badge columns
    // start out unknown (NULL: no badge until the server says), there is no
    // own verification status yet, and the profiles pull starts over so the
    // badges come in; the other pulls keep their place.
    void upgradeFromV14KeepsRows()
    {
        const QString mainDb = Database::instance().fileName();
        QVERIFY(Database::instance().open(QStringLiteral("upgrade-v14.db")));
        QVERIFY(Migrations::migrate());
        SeedData::populateIfEmpty(nullptr);
        const QStringList tables{ "users", "profiles", "jobs", "applications", "conversations", "messages",
                                  "reviews", "notifications", "saved_jobs" };
        QHash<QString, int> before;
        for (const QString& t : tables) before.insert(t, scalar(QStringLiteral("SELECT COUNT(*) FROM ") + t));
        QCOMPARE(before.value("jobs"), 30);

        // Back to what 1.1 had.
        for (const char* sql : {
                 "DROP TABLE own_verification",
                 "ALTER TABLE users DROP COLUMN verification",
                 "ALTER TABLE users DROP COLUMN verified_company_name",
                 "ALTER TABLE jobs DROP COLUMN schedule_kind", "ALTER TABLE jobs DROP COLUMN start_date",
                 "ALTER TABLE jobs DROP COLUMN end_date", "ALTER TABLE jobs DROP COLUMN weekdays",
                 "ALTER TABLE jobs DROP COLUMN start_time", "ALTER TABLE jobs DROP COLUMN end_time",
                 "ALTER TABLE applications DROP COLUMN shortlisted_at",
                 "ALTER TABLE reviews DROP COLUMN confirmed_job",
                 "ALTER TABLE applications DROP COLUMN worker_confirmed_at",
                 "ALTER TABLE applications DROP COLUMN cancel_reason",
                 "ALTER TABLE applications DROP COLUMN cancelled_by",
                 "ALTER TABLE reviews DROP COLUMN hidden", "ALTER TABLE reviews DROP COLUMN deleted",
                 "INSERT OR REPLACE INTO sync_state(table_name, cursor) VALUES "
                 "  ('profiles', '2026-12-01T00:00:00+00:00'), ('messages', '2026-12-01T00:00:00+00:00')",
                 // v18's, which an older copy doesn't have either.
                 "DROP TRIGGER jobs_delete_conversations",
                 "DROP INDEX idx_conv_pair",
                 "ALTER TABLE conversations DROP COLUMN former_job_id",
                 // v19's (a new employer's first listing under review).
                 "ALTER TABLE jobs DROP COLUMN review_state", "ALTER TABLE jobs DROP COLUMN review_reason",
                 "CREATE UNIQUE INDEX idx_conv_pair ON conversations(user_a, user_b, COALESCE(job_id, 0))",
                 "UPDATE meta SET value = '14' WHERE key = 'schema_version'" }) {
            QSqlQuery q(Database::db());
            QVERIFY2(q.exec(QString::fromLatin1(sql)), sql);
        }

        QVERIFY(Migrations::migrate());
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key='schema_version'")),
                 Migrations::kCurrentVersion);
        for (const QString& t : tables)
            QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM ") + t), before.value(t));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM users WHERE verification IS NOT NULL "
                                       "OR verified_company_name IS NOT NULL")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM own_verification")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = 'profiles'")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = 'messages'")), 1);

        QVERIFY(Database::instance().open(mainDb));
    }

    // A 1.2 database (v15) upgraded to v16 keeps every row. Jobs have no
    // schedule, applications no shortlist and reviews no confirmation (NULL,
    // not '', and 0) until the server says otherwise; the jobs, applications
    // and reviews pulls start over so those come in, and the next sync first
    // fetches the schedules of jobs with unsent edits. The other pulls keep
    // their place.
    void upgradeFromV15KeepsRows()
    {
        const QString mainDb = Database::instance().fileName();
        QVERIFY(Database::instance().open(QStringLiteral("upgrade-v15.db")));
        QVERIFY(Migrations::migrate());
        SeedData::populateIfEmpty(nullptr);
        const QStringList tables{ "users", "profiles", "jobs", "applications", "conversations", "messages",
                                  "reviews", "notifications", "saved_jobs" };
        QHash<QString, int> before;
        for (const QString& t : tables) before.insert(t, scalar(QStringLiteral("SELECT COUNT(*) FROM ") + t));
        QCOMPARE(before.value("jobs"), 30);
        QVERIFY(before.value("applications") > 0 && before.value("reviews") > 0);

        // Back to what 1.2 had.
        for (const char* sql : {
                 "ALTER TABLE jobs DROP COLUMN schedule_kind", "ALTER TABLE jobs DROP COLUMN start_date",
                 "ALTER TABLE jobs DROP COLUMN end_date", "ALTER TABLE jobs DROP COLUMN weekdays",
                 "ALTER TABLE jobs DROP COLUMN start_time", "ALTER TABLE jobs DROP COLUMN end_time",
                 "ALTER TABLE applications DROP COLUMN shortlisted_at",
                 "ALTER TABLE reviews DROP COLUMN confirmed_job",
                 "ALTER TABLE applications DROP COLUMN worker_confirmed_at",
                 "ALTER TABLE applications DROP COLUMN cancel_reason",
                 "ALTER TABLE applications DROP COLUMN cancelled_by",
                 "ALTER TABLE reviews DROP COLUMN hidden", "ALTER TABLE reviews DROP COLUMN deleted",
                 "INSERT OR REPLACE INTO sync_state(table_name, cursor) VALUES "
                 "  ('jobs', '2026-12-01T00:00:00+00:00'), ('applications', '2026-12-01T00:00:00+00:00'), "
                 "  ('reviews', '2026-12-01T00:00:00+00:00'), ('messages', '2026-12-01T00:00:00+00:00')",
                 // v18's, which an older copy doesn't have either.
                 "DROP TRIGGER jobs_delete_conversations",
                 "DROP INDEX idx_conv_pair",
                 "ALTER TABLE conversations DROP COLUMN former_job_id",
                 // v19's (a new employer's first listing under review).
                 "ALTER TABLE jobs DROP COLUMN review_state", "ALTER TABLE jobs DROP COLUMN review_reason",
                 "CREATE UNIQUE INDEX idx_conv_pair ON conversations(user_a, user_b, COALESCE(job_id, 0))",
                 "UPDATE meta SET value = '15' WHERE key = 'schema_version'" }) {
            QSqlQuery q(Database::db());
            QVERIFY2(q.exec(QString::fromLatin1(sql)), sql);
        }

        QVERIFY(Migrations::migrate());
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key='schema_version'")),
                 Migrations::kCurrentVersion);
        for (const QString& t : tables)
            QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM ") + t), before.value(t));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE schedule_kind IS NOT NULL "
                                       "OR start_date IS NOT NULL OR end_date IS NOT NULL OR weekdays IS NOT NULL "
                                       "OR start_time IS NOT NULL OR end_time IS NOT NULL")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE shortlisted_at IS NOT NULL")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE confirmed_job IS NOT 0")), 0);
        for (const char* t : { "jobs", "applications", "reviews" })
            QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = '%1'")
                                .arg(QLatin1String(t))), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = 'messages'")), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key = 'sync_backfill_v16'")), 1);

        QVERIFY(Database::instance().open(mainDb));
    }

    // Work under way can be cancelled by either side (server:
    // 20261224200000_review_safety.sql): no payment, no reviews, the other
    // side told with the reason, and cancelled is final.
    void eitherSideCancelsWorkUnderWay()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Cancelled by the worker", &jobId);
        QVERIFY(appId > 0);
        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->cancelWork(appId, "Too early");          // pending: decline instead
        QCOMPARE(failed.count(), 1);
        app->applications()->acceptApplication(appId);
        app->applications()->cancelWork(appId, "");                   // accepted: decline instead
        QCOMPARE(failed.count(), 2);
        app->applications()->markInProgress(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("in_progress"));

        loginAs("worker2");                                           // a stranger
        QSignalSpy stranger(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->cancelWork(appId, "");
        QCOMPARE(stranger.count(), 1);

        loginAs("worker1");
        QSignalSpy mine(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->cancelWork(appId, QString(151, 'x'));    // reason too long
        QCOMPARE(mine.count(), 1);
        QCOMPARE(appStatus(appId), QStringLiteral("in_progress"));
        app->applications()->cancelWork(appId, "  I fell\n ill  ");
        QCOMPARE(mine.count(), 1);
        QCOMPARE(appStatus(appId), QStringLiteral("cancelled"));
        QSqlQuery row = Database::prepared(QStringLiteral(
            "SELECT cancel_reason, cancelled_by FROM applications WHERE id = :id"));
        row.bindValue(QStringLiteral(":id"), appId);
        QVERIFY(row.exec() && row.next());
        QCOMPARE(row.value(0).toString(), QStringLiteral("I fell ill"));
        QCOMPARE(row.value(1).toString(), QStringLiteral("worker"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM transactions WHERE application_id=%1").arg(appId)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND kind='application_withdrawn' "
                                       "AND title='Work cancelled' AND link_id=%2 AND body LIKE '%cancelled the work on%' "
                                       "AND body LIKE '%Reason: I fell ill'").arg(employer1).arg(jobId)), 1);
        QVERIFY(!app->reviews()->canReview(employer1, jobId));
        app->applications()->confirmCompleted(appId);                // nothing to confirm
        QCOMPARE(mine.count(), 2);
        app->applications()->withdraw(appId);                        // final
        QCOMPARE(mine.count(), 3);
        loginAs("employer1");
        QVERIFY(!app->reviews()->canReview(worker1, jobId));
        QSignalSpy finalSpy(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->markCompleted(appId, 2);
        app->applications()->markInProgress(appId);
        QCOMPARE(finalSpy.count(), 2);
        QCOMPARE(appStatus(appId), QStringLiteral("cancelled"));

        // The employer cancels: the worker hears "Place cancelled".
        int jobId2 = 0;
        const int appId2 = applyToNewJob("Cancelled by the employer", &jobId2);
        loginAs("employer1");
        app->applications()->acceptApplication(appId2);
        app->applications()->markInProgress(appId2);
        app->applications()->cancelWork(appId2, "");
        QCOMPARE(appStatus(appId2), QStringLiteral("cancelled"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE id=%1 AND cancelled_by='employer' "
                                       "AND cancel_reason IS NULL").arg(appId2)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND title='Place cancelled' "
                                       "AND body = 'The employer cancelled the work on \"Cancelled by the employer\".'")
                            .arg(worker1)), 1);
        // My applications shows who cancelled and why.
        loginAs("worker1");
        app->myApplications()->refresh();
        bool seen = false;
        for (int i = 0; i < app->myApplications()->rowCount(); ++i) {
            const QVariantMap a = app->myApplications()->get(i);
            if (a.value("id").toInt() == appId) {
                QCOMPARE(a.value("status").toString(), QStringLiteral("cancelled"));
                QCOMPARE(a.value("cancelledBy").toString(), QStringLiteral("worker"));
                QCOMPARE(a.value("cancelReason").toString(), QStringLiteral("I fell ill"));
                seen = true;
            }
        }
        QVERIFY(seen);
        QCOMPARE(app->applications()->applicationCounts().value("cancelled").toInt() >= 2, true);
    }

    // Work starts, and is completed, no earlier than the job's first day.
    void workStartsOnTheFirstDay()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Starts later job", &jobId);
        QVERIFY(appId > 0);
        const QDate today = schedule::pragueToday();
        Database::exec(QStringLiteral("UPDATE jobs SET schedule_kind = 'once', start_date = '%1' WHERE id = %2")
                           .arg(today.addDays(3).toString(Qt::ISODate)).arg(jobId));
        loginAs("employer1");
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->acceptApplication(appId);
        QCOMPARE(failed.count(), 0);
        app->applications()->markInProgress(appId);
        QCOMPARE(failed.count(), 1);
        QVERIFY(failed.last().at(0).toString().contains(QStringLiteral("first day")));
        QCOMPARE(appStatus(appId), QStringLiteral("accepted"));
        QVERIFY(app->applications()->startsLater(appId));
        Database::exec(QStringLiteral("UPDATE jobs SET start_date = '%1' WHERE id = %2")
                           .arg(today.toString(Qt::ISODate)).arg(jobId));
        QVERIFY(!app->applications()->startsLater(appId));
        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 1);
        QCOMPARE(failed.count(), 1);
        QCOMPARE(appStatus(appId), QStringLiteral("completed"));
    }

    // An employer reviews a worker only once the worker said the job happened;
    // the worker's review of the employer is as before.
    void employerReviewsAfterTheWorkerConfirms()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Confirm before review", &jobId);
        QVERIFY(appId > 0);
        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 2);
        QVERIFY(!app->reviews()->canReview(worker1, jobId));
        QSignalSpy refused(app->reviews(), &ReviewsService::reviewFailed);
        app->reviews()->addReview(worker1, jobId, 1, "Never came");
        QCOMPARE(refused.count(), 1);
        QVERIFY(refused.last().at(0).toString().contains(QStringLiteral("confirm")));
        QCOMPARE(app->applications()->confirmedByWorker(appId), false);

        loginAs("worker1");
        QVERIFY(app->reviews()->canReview(employer1, jobId));
        QSignalSpy notYours(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->confirmCompleted(appId);
        QCOMPARE(notYours.count(), 0);
        QVERIFY(app->applications()->confirmedByWorker(appId));
        loginAs("employer1");
        app->applications()->confirmCompleted(appId);                // only the worker confirms
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE id=%1 AND worker_confirmed_at IS NOT NULL")
                            .arg(appId)), 1);
        QVERIFY(app->reviews()->canReview(worker1, jobId));
        app->reviews()->addReview(worker1, jobId, 4, "Did the work");
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE job_id=%1 AND reviewer_id=%2 AND confirmed_job=1")
                            .arg(jobId).arg(employer1)), 1);
    }

    // A review hidden after reports or removed by a moderator is in no list,
    // average or count; three people reporting it here hide it too.
    void hiddenAndRemovedReviewsLeaveEveryList()
    {
        const int target = scalar(QStringLiteral("SELECT target_id FROM reviews GROUP BY target_id "
                                                 "HAVING COUNT(*) >= 2 ORDER BY COUNT(*) DESC, target_id LIMIT 1"));
        QVERIFY(target > 0);
        auto cleanup = qScopeGuard([] {
            Database::exec(QStringLiteral("UPDATE reviews SET hidden = 0, deleted = 0"));
            Database::exec(QStringLiteral("DELETE FROM reports WHERE target_kind = 'review'"));
        });
        loginAs("worker2");
        auto shown = [target] {
            ReviewsListModel list;
            list.setTargetUserId(target);
            list.refresh();
            QList<int> ids;
            for (int i = 0; i < list.rowCount(); ++i) ids << list.get(i).value("id").toInt();
            return ids;
        };
        const QList<int> all = shown();
        QVERIFY(all.size() >= 2);
        const int first = all.at(0), second = all.at(1);
        const int countBefore = app->profiles()->publicProfile(target).value("reviewCount").toInt();
        QCOMPARE(countBefore, all.size());

        Database::exec(QStringLiteral("UPDATE reviews SET hidden = 1 WHERE id = %1").arg(first));
        Database::exec(QStringLiteral("UPDATE reviews SET deleted = 1 WHERE id = %1").arg(second));
        const QList<int> now = shown();
        QVERIFY(!now.contains(first) && !now.contains(second));
        QCOMPARE(now.size(), all.size() - 2);
        const QVariantMap profile = app->profiles()->publicProfile(target);
        QCOMPARE(profile.value("reviewCount").toInt(), all.size() - 2);
        QSqlQuery avg(QStringLiteral("SELECT COALESCE(AVG(rating), 0) FROM reviews WHERE target_id=%1 AND hidden=0 "
                                     "AND deleted=0").arg(target), Database::db());
        QVERIFY(avg.next());
        QCOMPARE(app->reviews()->averageRating(target), avg.value(0).toDouble());
        QCOMPARE(profile.value("rating").toDouble(), avg.value(0).toDouble());

        // Reports: anyone but its writer can report a review; three hide it.
        Database::exec(QStringLiteral("UPDATE reviews SET hidden = 0, deleted = 0"));
        for (int i = 1; i <= 3; ++i) {
            QVERIFY(newAccount(QStringLiteral("Review Reporter %1").arg(i),
                               QStringLiteral("review.reporter%1@test.cz").arg(i), QStringLiteral("worker"), 2000) > 0);
            QVERIFY(shown().contains(first));
            QVERIFY(app->safety()->report(QStringLiteral("review"), first, QStringLiteral("Inappropriate or offensive"), {}));
            QVERIFY(app->safety()->hasReported(QStringLiteral("review"), first));
        }
        QVERIFY(!shown().contains(first));
        QVERIFY(shown().contains(second));
    }

    // A 1.3 database (v16) upgraded to v17 keeps every row, its indexes and
    // triggers, and takes cancelled work.
    void upgradeFromV16TakesCancelledWork()
    {
        const QString mainDb = Database::instance().fileName();
        QVERIFY(Database::instance().open(QStringLiteral("upgrade-v16.db")));
        QVERIFY(Migrations::migrate());
        SeedData::populateIfEmpty(nullptr);
        const QStringList tables{ "users", "jobs", "applications", "reviews", "transactions", "notifications" };
        QHash<QString, int> before;
        for (const QString& t : tables) before.insert(t, scalar(QStringLiteral("SELECT COUNT(*) FROM ") + t));
        QVERIFY(before.value("applications") > 0 && before.value("transactions") > 0);
        const int extras = scalar(QStringLiteral("SELECT COUNT(*) FROM sqlite_master WHERE tbl_name = 'applications' "
                                                 "AND type IN ('index', 'trigger')"));
        QVERIFY(extras >= 5);

        // Back to what 1.3 had: the old status check, none of the new columns.
        QSqlQuery def(QStringLiteral("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'applications'"),
                      Database::db());
        QVERIFY(def.next());
        QString oldSql = def.value(0).toString();
        def.finish();   // SQLite drops no table while a read of it is still open
        QVERIFY(oldSql.contains(QStringLiteral(",'cancelled')")));
        oldSql.replace(QStringLiteral(",'cancelled')"), QStringLiteral(")"));
        // After the v17 rebuild SQLite keeps the name quoted.
        oldSql.replace(QRegularExpression(QStringLiteral("^CREATE TABLE\\s+\"?applications\"?")),
                       QStringLiteral("CREATE TABLE applications_v16"));
        QVERIFY(oldSql.startsWith(QStringLiteral("CREATE TABLE applications_v16")));
        QSqlQuery saved(QStringLiteral("SELECT sql FROM sqlite_master WHERE tbl_name = 'applications' "
                                       "AND type IN ('index', 'trigger') AND sql IS NOT NULL"), Database::db());
        QStringList again;
        while (saved.next()) again << saved.value(0).toString();
        QSqlQuery off(Database::db());
        QVERIFY(off.exec(QStringLiteral("PRAGMA foreign_keys = OFF")));
        for (const QString& sql : QStringList{ oldSql, QStringLiteral("INSERT INTO applications_v16 SELECT * FROM applications"),
                                               QStringLiteral("DROP TABLE applications"),
                                               QStringLiteral("ALTER TABLE applications_v16 RENAME TO applications") }
                                      + again
                                      + QStringList{
                 QStringLiteral("ALTER TABLE applications DROP COLUMN worker_confirmed_at"),
                 QStringLiteral("ALTER TABLE applications DROP COLUMN cancel_reason"),
                 QStringLiteral("ALTER TABLE applications DROP COLUMN cancelled_by"),
                 QStringLiteral("ALTER TABLE reviews DROP COLUMN hidden"),
                 QStringLiteral("ALTER TABLE reviews DROP COLUMN deleted"),
                 QStringLiteral("INSERT OR REPLACE INTO sync_state(table_name, cursor) VALUES "
                                "('applications', '2026-12-01T00:00:00+00:00'), ('reviews', '2026-12-01T00:00:00+00:00'), "
                                "('messages', '2026-12-01T00:00:00+00:00')"),
                 // v18's, which an older copy doesn't have either.
                 QStringLiteral("DROP TRIGGER jobs_delete_conversations"),
                 QStringLiteral("DROP INDEX idx_conv_pair"),
                 QStringLiteral("ALTER TABLE conversations DROP COLUMN former_job_id"),
                 QStringLiteral("ALTER TABLE jobs DROP COLUMN review_state"),
                 QStringLiteral("ALTER TABLE jobs DROP COLUMN review_reason"),
                 QStringLiteral("CREATE UNIQUE INDEX idx_conv_pair ON conversations(user_a, user_b, COALESCE(job_id, 0))"),
                 QStringLiteral("UPDATE meta SET value = '16' WHERE key = 'schema_version'") }) {
            QSqlQuery q(Database::db());
            QVERIFY2(q.exec(sql), qPrintable(sql + QStringLiteral(": ") + q.lastError().text()));
        }
        QVERIFY(off.exec(QStringLiteral("PRAGMA foreign_keys = ON")));
        QSqlQuery refused(Database::db());
        QVERIFY(!refused.exec(QStringLiteral("UPDATE applications SET status = 'cancelled' WHERE id = "
                                             "(SELECT MIN(id) FROM applications)")));
        // An application made and deleted since: its id is never given out again.
        const int lastId = scalar(QStringLiteral("SELECT MAX(id) FROM applications")) + 5;
        Database::exec(QStringLiteral("UPDATE sqlite_sequence SET seq = %1 WHERE name = 'applications'").arg(lastId));

        QVERIFY(Migrations::migrate());
        QCOMPARE(scalar(QStringLiteral("SELECT value FROM meta WHERE key='schema_version'")),
                 Migrations::kCurrentVersion);
        for (const QString& t : tables)
            QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM ") + t), before.value(t));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sqlite_master WHERE tbl_name = 'applications' "
                                       "AND type IN ('index', 'trigger')")), extras);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE worker_confirmed_at IS NOT NULL "
                                       "OR cancel_reason IS NOT NULL OR cancelled_by IS NOT NULL")), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE hidden <> 0 OR deleted <> 0")), 0);
        QSqlQuery takes(Database::db());
        QVERIFY2(takes.exec(QStringLiteral("UPDATE applications SET status = 'cancelled' WHERE id = "
                                           "(SELECT MIN(id) FROM applications)")), qPrintable(takes.lastError().text()));
        QSqlQuery fk(QStringLiteral("PRAGMA foreign_key_check"), Database::db());
        QVERIFY(!fk.next());
        QCOMPARE(scalar(QStringLiteral("SELECT seq FROM sqlite_sequence WHERE name = 'applications'")), lastId);
        for (const char* t : { "applications", "reviews" })
            QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = '%1'")
                                .arg(QLatin1String(t))), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM sync_state WHERE table_name = 'messages'")), 1);

        QVERIFY(Database::instance().open(mainDb));
    }

    // An employer's badge reaches their jobs (list rows and the job page) and
    // their profile. "" means not known (an older server, demo data): no
    // badge at all; "none" means the server says not verified.
    void verificationBadgeReachesJobsAndProfiles()
    {
        loginAs("worker1");
        const int emp = userId(QStringLiteral("employer1@demo.cz"));
        const int jobId = scalar(QStringLiteral("SELECT id FROM jobs WHERE status = 'open' AND employer_id = %1 "
                                                "ORDER BY id LIMIT 1").arg(emp));
        QVERIFY(emp > 0 && jobId > 0);
        auto cleanup = qScopeGuard([emp] {
            Database::exec(QStringLiteral("UPDATE users SET verification = NULL, verified_company_name = NULL "
                                          "WHERE id = %1").arg(emp));
        });
        const auto listed = [this, jobId](const char* field) {
            app->allJobs()->refresh();
            for (int i = 0; i < app->allJobs()->rowCount(); ++i) {
                const QVariantMap row = app->allJobs()->get(i);
                if (row.value(QStringLiteral("id")).toInt() == jobId) return row.value(QLatin1String(field)).toString();
            }
            return QStringLiteral("(not listed)");
        };

        QCOMPARE(app->jobs()->jobById(jobId).value("employerVerification").toString(), QString());
        QCOMPARE(app->profiles()->publicProfile(emp).value("verification").toString(), QString());
        QCOMPARE(listed("employerVerification"), QString());

        Database::exec(QStringLiteral("UPDATE users SET verification = 'company', "
                                      "verified_company_name = 'Prague Language School s.r.o.' WHERE id = %1").arg(emp));
        QVariantMap job = app->jobs()->jobById(jobId);
        QCOMPARE(job.value("employerVerification").toString(), QStringLiteral("company"));
        QCOMPARE(job.value("employerCompanyName").toString(), QStringLiteral("Prague Language School s.r.o."));
        QCOMPARE(listed("employerVerification"), QStringLiteral("company"));
        QCOMPARE(listed("employerCompanyName"), QStringLiteral("Prague Language School s.r.o."));
        const QVariantMap profile = app->profiles()->publicProfile(emp);
        QCOMPARE(profile.value("verification").toString(), QStringLiteral("company"));
        QCOMPARE(profile.value("companyName").toString(), QStringLiteral("Prague Language School s.r.o."));
        QCOMPARE(app->profiles()->badgeOf(emp).value("verification").toString(), QStringLiteral("company"));

        Database::exec(QStringLiteral("UPDATE users SET verification = '', verified_company_name = NULL "
                                      "WHERE id = %1").arg(emp));
        QCOMPARE(app->jobs()->jobById(jobId).value("employerVerification").toString(), QStringLiteral("none"));
        QCOMPARE(listed("employerVerification"), QStringLiteral("none"));
        QCOMPARE(app->profiles()->publicProfile(emp).value("verification").toString(), QStringLiteral("none"));

        // A worker never shows a badge, whatever a row says.
        const int worker = userId(QStringLiteral("worker2@demo.cz"));
        Database::exec(QStringLiteral("UPDATE users SET verification = 'person' WHERE id = %1").arg(worker));
        QCOMPARE(app->profiles()->badgeOf(worker).value("verification").toString(), QString());
        Database::exec(QStringLiteral("UPDATE users SET verification = NULL WHERE id = %1").arg(worker));
    }

    // The employer's own verification status, in the website's words, and
    // what the button next to it says. Nothing until the server has answered.
    // Asking (and uploading) on the website may not be open yet, so neither
    // the texts nor the button promise it: the website says what it offers.
    void ownVerificationStatusTexts()
    {
        loginAs("employer1");
        const int me = app->session()->currentUserId();
        auto cleanup = qScopeGuard([] { Database::exec(QStringLiteral("DELETE FROM own_verification")); });
        QVERIFY(!app->profiles()->ownVerification().value("known").toBool());

        struct Case {
            const char *kind, *state, *company, *reason, *rejectedBy, *renamedFrom;
            const char *shownState, *text, *action;
        };
        const Case cases[] = {
            { nullptr, "unverified", nullptr, nullptr, nullptr, nullptr,
              "unverified", "Not verified", "Open on the website" },
            { "company", "pending", "Prague Language School s.r.o.", nullptr, nullptr, nullptr,
              "pending", "Waiting for a moderator", "Open on the website" },
            { "person", "pending", nullptr, nullptr, nullptr, "Jana Nováková",
              "renamed", "You changed your name, so your badge is off until a moderator checks it again.",
              "Open on the website" },
            { "company", "verified", "Prague Language School s.r.o.", nullptr, nullptr, nullptr,
              "verified", "Verified company · Prague Language School s.r.o.", "Open on the website" },
            { "company", "verified", nullptr, nullptr, nullptr, nullptr,
              "verified", "Verified company", "Open on the website" },
            { "person", "verified", nullptr, nullptr, nullptr, nullptr,
              "verified", "Verified person", "Open on the website" },
            { "company", "rejected", "Prague Language School s.r.o.", "The IČO belongs to another company.",
              "moderator", nullptr,
              "rejected", "Not approved: The IČO belongs to another company.", "Open on the website" },
            { "person", "rejected", nullptr, nullptr, "expired", nullptr,
              "expired", "Nobody reviewed your request within 30 days, so it was closed and your documents will "
                         "be deleted.", "Open on the website" },
        };
        for (const Case& c : cases) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "INSERT OR REPLACE INTO own_verification(user_id, kind, state, company_name, reject_reason, "
                "rejected_by, name_changed_from, updated_at) VALUES(:me, :k, :s, :c, :r, :b, :n, 0)"));
            q.bindValue(QStringLiteral(":me"), me);
            const auto opt = [](const char* v) { return v ? QVariant(QString::fromUtf8(v)) : QVariant(); };
            q.bindValue(QStringLiteral(":k"), opt(c.kind));
            q.bindValue(QStringLiteral(":s"), opt(c.state));
            q.bindValue(QStringLiteral(":c"), opt(c.company));
            q.bindValue(QStringLiteral(":r"), opt(c.reason));
            q.bindValue(QStringLiteral(":b"), opt(c.rejectedBy));
            q.bindValue(QStringLiteral(":n"), opt(c.renamedFrom));
            QVERIFY(q.exec());
            const QVariantMap s = app->profiles()->ownVerification();
            QVERIFY(s.value("known").toBool());
            QCOMPARE(s.value("state").toString(), QString::fromUtf8(c.shownState));
            QCOMPARE(s.value("text").toString(), QString::fromUtf8(c.text));
            QCOMPARE(s.value("actionText").toString(), QString::fromUtf8(c.action));
            QCOMPARE(s.value("verified").toBool(), QByteArray(c.state) == "verified");
        }

        // Another account's row is not this one's status.
        loginAs("employer2");
        QVERIFY(!app->profiles()->ownVerification().value("known").toBool());
    }

    // Website pages the app links to (verification, privacy) come from the
    // one website address, as share links do.
    void websitePagesComeFromTheWebsiteAddress()
    {
        const QByteArray saved = qgetenv("MW_WEBSITE_URL");
        auto restore = qScopeGuard([saved] {
            if (saved.isEmpty()) qunsetenv("MW_WEBSITE_URL"); else qputenv("MW_WEBSITE_URL", saved);
        });
        qputenv("MW_WEBSITE_URL", "https://example.invalid/site/");
        QCOMPARE(app->online()->websitePage(QStringLiteral("verification")),
                 QStringLiteral("https://example.invalid/site/#/verification"));
        QCOMPARE(app->online()->websitePage(QStringLiteral("settings/emails")),
                 QStringLiteral("https://example.invalid/site/#/settings/emails"));
        // Help and support (Settings): the private support page, never a public issue tracker.
        QCOMPARE(app->online()->websitePage(QStringLiteral("support")),
                 QStringLiteral("https://example.invalid/site/#/support"));
        qputenv("MW_WEBSITE_URL", "https://example.invalid/site/#job-1");
        QCOMPARE(app->online()->websitePage(QStringLiteral("privacy")),
                 QStringLiteral("https://example.invalid/site/#/privacy"));
        QCOMPARE(app->online()->websitePage(QString()), QStringLiteral("https://example.invalid/site/"));
    }

    void homeAvatarColorsAndMonthlyEarnings()
    {
        // Home shows people in their stored avatar colour and earnings per month.
        const auto storedColor = [this](const QString& email) {
            QSqlQuery q = Database::prepared(QStringLiteral("SELECT avatar_color FROM users WHERE email=:e"));
            q.bindValue(QStringLiteral(":e"), email);
            return (q.exec() && q.next()) ? q.value(0).toString() : QString();
        };
        loginAs("employer1");
        const int workerId = userId("worker1@demo.cz");
        app->receivedApps()->refresh();
        bool sawWorker = false;
        for (int i = 0; i < app->receivedApps()->rowCount(); ++i) {
            const QVariantMap m = app->receivedApps()->get(i);
            QVERIFY(m.contains("workerAvatarColor") && m.contains("employerAvatarColor"));
            const QModelIndex idx = app->receivedApps()->index(i);
            QCOMPARE(app->receivedApps()->data(idx, ApplicationsListModel::WorkerAvatarColorRole).toString(),
                     m.value("workerAvatarColor").toString());
            if (m.value("workerId").toInt() == workerId) {
                sawWorker = true;
                QVERIFY(!m.value("workerAvatarColor").toString().isEmpty());
                QCOMPARE(m.value("workerAvatarColor").toString(), storedColor("worker1@demo.cz"));
                QCOMPARE(m.value("employerAvatarColor").toString(), storedColor("employer1@demo.cz"));
            }
        }
        QVERIFY(sawWorker);
        QVERIFY(app->receivedApps()->roleNames().values().contains("workerAvatarColor"));

        for (const QVariant& v : app->applications()->upcomingJobs()) {
            const QVariantMap m = v.toMap();
            QVERIFY(!m.value("otherAvatarColor").toString().isEmpty());
            QVERIFY(m.contains("paymentType"));
        }

        const QVariantList months = app->applications()->earningsByMonth(6);
        QCOMPARE(months.size(), 6);
        double sum = 0;
        for (const QVariant& v : months) {
            QVERIFY(!v.toMap().value("label").toString().isEmpty());
            sum += v.toMap().value("amount").toDouble();
        }
        // The last month holds this month's total (seeded earnings are under
        // 12 hours old; see demoTimelineIsInOrder).
        QCOMPARE(months.last().toMap().value("amount").toDouble(),
                 app->applications()->earningsSummary().value("thisMonth").toDouble());
        QVERIFY(sum > 0);
        QCOMPARE(app->applications()->earningsByMonth(0).size(), 1);
    }

    void avatarColoursComeFromTheBrandPalette()
    {
        // New and seeded avatars use Gigvanta's earth and olive tones; none of
        // the MicroWork 1.0 hues (violet, blue, pink) is handed out any more.
        const QStringList& palette = fmt::avatarPalette();
        QVERIFY(palette.contains(fmt::defaultAvatarColor()));
        for (const QString& old : {QStringLiteral("#7955F5"), QStringLiteral("#4F7CF5"),
                                   QStringLiteral("#B967FF"), QStringLiteral("#E17AA0")})
            QVERIFY(!palette.contains(old, Qt::CaseInsensitive));
        for (const QString& seed : {QStringLiteral("Eva"), QStringLiteral("x"), QStringLiteral("uuid-1")})
            QVERIFY(palette.contains(fmt::stableColor(seed)));
        QSqlQuery q(QStringLiteral("SELECT email, avatar_color FROM users"), Database::db());
        int n = 0;
        while (q.next()) {
            ++n;
            QVERIFY2(palette.contains(q.value(1).toString(), Qt::CaseInsensitive),
                     qPrintable(q.value(0).toString() + " " + q.value(1).toString()));
        }
        QVERIFY(n >= 4);
    }

    void categoriesHaveNoEmojiIcons()
    {
        // Categories are shown as plain names; the "icon" role stays for
        // existing delegates but carries no emoji glyph.
        CategoriesListModel* cats = app->categories();
        QVERIFY(cats->rowCount() > 0);
        const int iconRole = cats->roleNames().key(QByteArrayLiteral("icon"), -1);
        QVERIFY(iconRole >= 0);
        for (int i = 0; i < cats->rowCount(); ++i) {
            QVERIFY(cats->data(cats->index(i), iconRole).toString().isEmpty());
            QVERIFY(cats->get(i).value(QStringLiteral("icon")).toString().isEmpty());
            const QString name = cats->get(i).value(QStringLiteral("name")).toString();
            QVERIFY(!name.isEmpty());
            for (const QChar c : name)
                QVERIFY2(!c.isSurrogate() && c.unicode() < 0x2000, qPrintable(name));
        }
    }

    void applicationRowsCarryAvatarColours()
    {
        // My jobs and Home draw applicant avatars in the worker's stored
        // colour, and My applications the employer's.
        const auto colourOf = [](int userId) {
            QSqlQuery q(QStringLiteral("SELECT avatar_color FROM users WHERE id = %1").arg(userId),
                        Database::db());
            return q.next() ? q.value(0).toString() : QString();
        };
        const int appId = applyToNewJob(QStringLiteral("Avatar colour job"));
        QVERIFY(appId > 0);

        ApplicationsListModel* mine = app->myApplications();
        mine->refresh();
        bool seenMine = false;
        for (int i = 0; i < mine->rowCount(); ++i) {
            const QVariantMap a = mine->get(i);
            if (a.value("id").toInt() != appId) continue;
            seenMine = true;
            const QString colour = colourOf(a.value("employerId").toInt());
            QVERIFY(!colour.isEmpty());
            QCOMPARE(a.value("employerAvatarColor").toString(), colour);
            QCOMPARE(mine->data(mine->index(i), ApplicationsListModel::EmployerAvatarColorRole).toString(), colour);
        }
        QVERIFY(seenMine);

        loginAs("employer1");
        ApplicationsListModel* received = app->receivedApps();
        received->refresh();
        bool seenReceived = false;
        for (int i = 0; i < received->rowCount(); ++i) {
            const QVariantMap a = received->get(i);
            if (a.value("id").toInt() != appId) continue;
            seenReceived = true;
            const QString colour = colourOf(a.value("workerId").toInt());
            QVERIFY(!colour.isEmpty());
            QCOMPARE(a.value("workerAvatarColor").toString(), colour);
            QCOMPARE(received->data(received->index(i), ApplicationsListModel::WorkerAvatarColorRole).toString(), colour);
            QVERIFY(received->roleNames().values().contains("workerAvatarColor"));
        }
        QVERIFY(seenReceived);
    }

    void reviewersAndBlockedUsersCarryAvatarColour()
    {
        // Review rows and the blocked-users list show each person's stored colour.
        const auto colourOf = [](int id) {
            QSqlQuery q(QStringLiteral("SELECT avatar_color FROM users WHERE id = %1").arg(id), Database::db());
            return q.next() ? q.value(0).toString() : QString();
        };
        loginAs("worker1");
        ReviewsListModel reviews;
        reviews.setTargetUserId(userId("worker1@demo.cz"));
        QVERIFY(reviews.rowCount() > 0);
        for (int i = 0; i < reviews.rowCount(); ++i) {
            const QVariantMap r = reviews.get(i);
            const QString colour = colourOf(r.value("reviewerId").toInt());
            QVERIFY(!colour.isEmpty());
            QCOMPARE(r.value("reviewerAvatarColor").toString(), colour);
        }

        const int employer2 = userId("employer2@demo.cz");
        QVERIFY(app->safety()->block(employer2));
        const QVariantList blocked = app->safety()->blockedUsers();
        QCOMPARE(blocked.size(), 1);
        QCOMPARE(blocked.first().toMap().value("avatarColor").toString(), colourOf(employer2));
        QVERIFY(app->safety()->unblock(employer2));
    }

    // --- Find work sort order -------------------------------------------

private:
    // employer1 posts the "Sortcheck" jobs with fixed ages so every sort has
    // exactly one right answer.
    void postSortcheckJobs()
    {
        if (jobIdByTitle("Sortcheck H120") > 0) return;
        loginAs("employer1");
        struct Spec { const char* title; const char* type; double pay; const char* cat; int ageSec; };
        const Spec specs[] = {
            { "Sortcheck H120",      "hourly", 120,  "Tutoring", 600 },
            { "Sortcheck H450 old",  "hourly", 450,  "Tutoring", 500 },
            { "Sortcheck H450 new",  "hourly", 450,  "Gardening", 400 },
            { "Sortcheck F300",      "fixed",  300,  "Tutoring", 300 },
            { "Sortcheck F2000",     "fixed",  2000, "Gardening", 200 },
            { "Sortcheck Missing",   "fixed",  500,  "Tutoring", 100 },
        };
        const qint64 now = QDateTime::currentSecsSinceEpoch();
        for (const Spec& s : specs) {
            const int id = app->jobs()->createJob({
                { "title", s.title }, { "description", "Sort test" }, { "category", s.cat },
                { "location", "Praha 2" }, { "paymentType", s.type }, { "payment", s.pay },
                { "duration", "2 h" }, { "remote", false }, { "skills", "sorting" } });
            QVERIFY(id > 0);
            QSqlQuery q = Database::prepared(QStringLiteral("UPDATE jobs SET created_at=:t WHERE id=:id"));
            q.bindValue(QStringLiteral(":t"), now + 100000 - s.ageSec);   // newest jobs in the DB
            q.bindValue(QStringLiteral(":id"), id);
            QVERIFY(q.exec());
        }
        // A job without an amount (older rows / synced data can have none).
        QSqlQuery q = Database::prepared(QStringLiteral("UPDATE jobs SET payment=0 WHERE title='Sortcheck Missing'"));
        QVERIFY(q.exec());
        loginAs("worker1");
    }

    QStringList sortcheckTitles(JobsListModel* m)
    {
        QStringList out;
        for (const QString& t : visibleTitles(m))
            if (t.startsWith(QLatin1String("Sortcheck"))) out << t;
        return out;
    }

private slots:
    void sortOrderNewestIsDefault()
    {
        postSortcheckJobs();
        JobsListModel* m = app->allJobs();
        QCOMPARE(m->sortOrder(), QStringLiteral("newest"));
        QCOMPARE(sortcheckTitles(m), QStringList({ "Sortcheck Missing", "Sortcheck F2000",
            "Sortcheck F300", "Sortcheck H450 new", "Sortcheck H450 old", "Sortcheck H120" }));
        // The whole list is newest first.
        m->refresh();
        for (int i = 1; i < m->rowCount(); ++i)
            QVERIFY(m->get(i - 1).value("createdAt").toLongLong() >= m->get(i).value("createdAt").toLongLong());
    }

    void sortOrderPayHighAndLow()
    {
        postSortcheckJobs();
        JobsListModel* m = app->allJobs();
        QSignalSpy changed(m, &JobsListModel::filterChanged);
        m->setSortOrder(QStringLiteral("payHigh"));
        QCOMPARE(changed.count(), 1);
        // Hourly rates first, then fixed prices; equal pay -> newest first;
        // no amount -> last.
        QCOMPARE(sortcheckTitles(m), QStringList({ "Sortcheck H450 new", "Sortcheck H450 old",
            "Sortcheck H120", "Sortcheck F2000", "Sortcheck F300", "Sortcheck Missing" }));

        m->setSortOrder(QStringLiteral("payLow"));
        QCOMPARE(sortcheckTitles(m), QStringList({ "Sortcheck H120", "Sortcheck H450 new",
            "Sortcheck H450 old", "Sortcheck F300", "Sortcheck F2000", "Sortcheck Missing" }));

        // The rule holds for the whole list, seeded jobs included.
        for (const char* order : { "payHigh", "payLow" }) {
            m->setSortOrder(QString::fromLatin1(order));
            m->refresh();
            const bool high = qstrcmp(order, "payHigh") == 0;
            auto rank = [](const QVariantMap& r) {
                return (r.value("payment").toDouble() <= 0 ? 2 : 0)
                     + (r.value("paymentType").toString() == QLatin1String("hourly") ? 0 : 1);
            };
            for (int i = 1; i < m->rowCount(); ++i) {
                const QVariantMap a = m->get(i - 1), b = m->get(i);
                QVERIFY(rank(a) <= rank(b));
                if (rank(a) != rank(b)) continue;
                const double pa = a.value("payment").toDouble(), pb = b.value("payment").toDouble();
                QVERIFY(high ? pa >= pb : pa <= pb);
                if (qFuzzyCompare(pa, pb))
                    QVERIFY(a.value("createdAt").toLongLong() >= b.value("createdAt").toLongLong());
            }
        }
        m->setSortOrder(QStringLiteral("newest"));
    }

    void sortOrderUnknownFallsBackToNewest()
    {
        postSortcheckJobs();
        JobsListModel* m = app->allJobs();
        const QStringList newest = visibleTitles(m);
        for (const QString& bad : { QStringLiteral("j.payment DESC; DROP TABLE jobs"),
                                    QStringLiteral("PAYHIGH"), QString() }) {
            m->setSortOrder(bad);
            QCOMPARE(m->sortOrder(), bad);
            QCOMPARE(visibleTitles(m), newest);
        }
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs")) > 0);
        m->setSortOrder(QStringLiteral("newest"));
    }

    void sortOrderCombinesWithFilters()
    {
        postSortcheckJobs();
        JobsListModel* m = app->allJobs();
        m->setSortOrder(QStringLiteral("payHigh"));
        m->setPaymentType(QStringLiteral("fixed"));
        QCOMPARE(sortcheckTitles(m), QStringList({ "Sortcheck F2000", "Sortcheck F300", "Sortcheck Missing" }));
        m->setPaymentType(QStringLiteral("hourly"));
        m->setMinPayment(200);
        QCOMPARE(sortcheckTitles(m), QStringList({ "Sortcheck H450 new", "Sortcheck H450 old" }));
        m->setMinPayment(0);
        m->setPaymentType(QString());

        m->setCategory(QStringLiteral("Gardening"));
        m->setSortOrder(QStringLiteral("payLow"));
        QCOMPARE(sortcheckTitles(m), QStringList({ "Sortcheck H450 new", "Sortcheck F2000" }));
        m->setSearchTerm(QStringLiteral("Sortcheck"));
        QCOMPARE(visibleTitles(m), QStringList({ "Sortcheck H450 new", "Sortcheck F2000" }));
        m->setSearchTerm(QString());
        m->setCategory(QString());
        m->setSortOrder(QStringLiteral("newest"));
    }

    // ---- QA round fixes ------------------------------------------------------

    // Home's "applications" and "completed" figures came from the model that
    // My applications filters by tab, so they changed with the tab chosen.
    void applicationCountsIgnoreTheMyApplicationsTab()
    {
        loginAs("worker1");
        const int me = app->session()->currentUserId();
        const QVariantMap before = app->applications()->applicationCounts();
        QCOMPARE(before.value("total").toInt(),
                 scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE worker_id=%1").arg(me)));
        QCOMPARE(before.value("completed").toInt(),
                 scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE worker_id=%1 AND status='completed'").arg(me)));
        app->myApplications()->setStatusFilter(QStringLiteral("withdrawn"));
        QCOMPARE(app->applications()->applicationCounts(), before);
        app->myApplications()->setStatusFilter(QString());
        app->auth()->logout();
        QCOMPARE(app->applications()->applicationCounts().value("total").toInt(), 0);
    }

    // A refused save must be reported to the caller, so the dialog (or the
    // message box) can stay open with what was typed instead of losing it.
    void refusedSavesReportFailure()
    {
        loginAs("employer1");
        const int jobId = postJob("Refused saves job");
        loginAs("worker1");
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        QVERIFY(!app->applications()->apply(jobId, QString(ApplicationsService::kMaxCoverMessageLength + 1, 'x')));
        QCOMPARE(failed.count(), 1);
        QVERIFY(!app->applications()->hasApplied(jobId));
        QVERIFY(app->applications()->apply(jobId, "Short and sweet"));
        QVERIFY(!app->applications()->apply(jobId, "Again"));   // duplicate

        QSignalSpy profileFailed(app->auth(), &AuthService::profileFailed);
        const QString bioBefore = app->auth()->profile().value("bio").toString();
        QVERIFY(!app->auth()->updateProfile({ { "bio", "New bio" }, { "phone", "abc" } }));
        QCOMPARE(profileFailed.count(), 1);
        QCOMPARE(app->auth()->profile().value("bio").toString(), bioBefore);   // all or nothing

        const int conv = app->messaging()->openConversation(userId("employer1@demo.cz"), jobId);
        QVERIFY(conv > 0);
        QSignalSpy msgFailed(app->messaging(), &MessagingService::messagingFailed);
        QVERIFY(!app->messaging()->sendMessage(conv, "     "));
        QCOMPARE(msgFailed.takeFirst().at(0).toString(), QStringLiteral("Write a message first."));
        QVERIFY(!app->messaging()->sendMessage(conv, QString(MessagingService::kMaxMessageLength + 1, 'x')));
        QVERIFY(app->messaging()->sendMessage(conv, "Hello there"));
    }

    // Withdrawing used to be final: the job page said "Already applied" for
    // good and applying again hit the duplicate guard.
    void workerCanApplyAgainAfterWithdrawing()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Reapply job", &jobId);
        QVERIFY(appId > 0);
        app->applications()->withdraw(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("withdrawn"));
        QVERIFY(!app->applications()->hasApplied(jobId));

        QSignalSpy created(app->applications(), &ApplicationsService::applicationCreated);
        QVERIFY(app->applications()->apply(jobId, "Changed my mind"));
        QCOMPARE(created.count(), 1);
        QCOMPARE(created.first().at(0).toInt(), appId);   // the same application, reopened
        QCOMPARE(appStatus(appId), QStringLiteral("pending"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE job_id=%1").arg(jobId)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE id=%1 AND cover_message='Changed my mind'")
                            .arg(appId)), 1);
        QVERIFY(app->applications()->hasApplied(jobId));
        QVERIFY(!app->applications()->apply(jobId, "Twice"));   // pending again: duplicate

        // The employer hears about it and can accept it as usual.
        loginAs("employer1");
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND body LIKE '%applied again to Reapply job'")
                            .arg(app->session()->currentUserId())), 1);
        app->applications()->acceptApplication(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("accepted"));
    }

    // Deleting a job with an accepted (or pending) worker removed their
    // application silently; they kept an "accepted" notification for a job
    // that no longer existed.
    void deletingAJobTellsItsApplicants()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Job to delete", &jobId);
        QVERIFY(appId > 0);
        const int worker = app->session()->currentUserId();
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->jobs()->deleteJob(jobId);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(jobId)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM applications WHERE id=%1").arg(appId)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND kind='job_removed' "
                                       "AND body LIKE '%Job to delete%'").arg(worker)), 1);
    }

    // The open chat pane never showed messages that arrived by sync: its
    // model only listened to local sends.
    void openThreadFollowsSyncedMessages()
    {
        loginAs("worker1");
        const int conv = app->messaging()->openConversation(userId("employer2@demo.cz"), 0);
        QVERIFY(conv > 0);
        MessagesListModel pane;
        pane.setConversationId(conv);
        pane.refresh();
        const int before = pane.rowCount();
        // What a sync pull does: a row written underneath, then a refresh.
        QVERIFY(Database::exec(QStringLiteral(
            "INSERT INTO messages(conversation_id, sender_id, body, read, created_at) "
            "VALUES(%1, %2, 'Arrived by sync', 0, %3)").arg(conv).arg(userId("employer2@demo.cz")).arg(Database::now()))
                    .lastError().type() == QSqlError::NoError);
        QCOMPARE(pane.rowCount(), before);
        app->refreshAll();
        QCOMPARE(pane.rowCount(), before + 1);
    }

    // After an application was accepted the job page still said "Already
    // applied", and the notification had the new-application icon, as it
    // was stored with the kind "application" (online uses
    // "application_status").
    void acceptedApplicationShowsItsStatus()
    {
        loginAs("employer1");
        const int jobId = postJob("Status shown on the job page");
        loginAs("worker1");
        QVERIFY(app->applications()->apply(jobId, "Hello"));
        QCOMPARE(app->applications()->myApplicationStatus(jobId), QStringLiteral("pending"));
        const int appId = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id = %1").arg(jobId));
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        loginAs("worker1");
        QCOMPARE(app->applications()->myApplicationStatus(jobId), QStringLiteral("accepted"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id = %1 "
                                       "AND kind = 'application_status' AND link_id = %2")
                            .arg(userId("worker1@demo.cz")).arg(jobId)), 1);
        app->applications()->withdraw(appId);
        QCOMPARE(app->applications()->myApplicationStatus(jobId), QString());
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE kind = 'application_withdrawn' "
                                       "AND link_id = %1").arg(jobId)), 1);
    }

    // A message the server refused vanished with its text; it is now kept
    // for its conversation's message box, per account, and handed over once.
    // Signing out forgets it, so the next person on the computer never sees it.
    void refusedMessageTextIsKeptForTheMessageBox()
    {
        loginAs("worker1");
        QSignalSpy kept(app->messaging(), &MessagingService::unsentKept);
        app->messaging()->keepUnsent(7, QStringLiteral("First"));
        app->messaging()->keepUnsent(7, QStringLiteral("Second"));
        app->messaging()->keepUnsent(7, QStringLiteral("   "));
        QCOMPARE(kept.count(), 2);
        QCOMPARE(app->messaging()->takeUnsent(7), QStringLiteral("First\nSecond"));
        QCOMPARE(app->messaging()->takeUnsent(7), QString());
        app->messaging()->keepUnsent(7, QStringLiteral("Third"));
        loginAs("worker2");
        QCOMPARE(app->messaging()->takeUnsent(7), QString());   // another account's
        loginAs("worker1");
        QCOMPARE(app->messaging()->takeUnsent(7), QString());   // forgotten at sign-out
    }

    // A message synced into the conversation open on screen stayed unread:
    // the inbox kept its dot and the sidebar its Messages badge.
    void messageArrivingInTheOpenConversationIsRead()
    {
        loginAs("worker1");
        const int employer = userId("employer2@demo.cz");
        const int conv = app->messaging()->openConversation(employer, 0);
        QVERIFY(conv > 0);
        app->messaging()->markRead(conv);
        const int unreadBefore = app->messaging()->unreadCount();
        auto arrive = [&](const char* body) {
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO messages(conversation_id, sender_id, body, read, created_at) "
                "VALUES(%1, %2, '%3', 0, %4)").arg(conv).arg(employer).arg(QLatin1String(body)).arg(Database::now()))
                        .lastError().type() == QSqlError::NoError);
        };

        // Not open: the new message counts as unread.
        app->conversations()->setOpenId(0);
        arrive("While away");
        app->refreshAll();
        QCOMPARE(app->messaging()->unreadCount(), unreadBefore + 1);

        // Open on screen: read as it arrives, the earlier one too.
        app->conversations()->setOpenId(conv);
        arrive("While reading");
        app->refreshAll();
        QCOMPARE(app->messaging()->unreadCount(), unreadBefore);
        app->conversations()->setOpenId(0);
    }

    // Reading a conversation left its "New message" notifications unread, so
    // the bell kept counting a message already read on screen.
    void readingAConversationReadsItsMessageNotifications()
    {
        loginAs("worker1");
        const int me = app->session()->currentUserId();
        const int employer = userId("employer2@demo.cz");
        const int conv = app->messaging()->openConversation(employer, 0);
        const int other = app->messaging()->openConversation(userId("employer1@demo.cz"), 0);
        QVERIFY(conv > 0 && other > 0 && other != conv);
        // As the sync brings them in: the conversation is the link.
        auto notify = [&](int linkId) {
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
                "VALUES(%1, 'message', 'New message', 'Hi', %2, 0, %3)").arg(me).arg(linkId).arg(Database::now()))
                        .lastError().type() == QSqlError::NoError);
        };
        app->notifications()->markAllRead();
        notify(conv);
        notify(other);
        QCOMPARE(app->notifications()->unreadCount(), 2);

        // Opened: its notification is read, the other conversation's is not.
        // The message itself still tells the inbox and badge it was read.
        QVERIFY(Database::exec(QStringLiteral(
            "INSERT INTO messages(conversation_id, sender_id, body, read, created_at) "
            "VALUES(%1, %2, 'Hi', 0, %3)").arg(conv).arg(employer).arg(Database::now()))
                    .lastError().type() == QSqlError::NoError);
        QSignalSpy messagesRead(app->messaging(), &MessagingService::unreadCountChanged);
        app->messaging()->markRead(conv);
        QCOMPARE(app->notifications()->unreadCount(), 1);
        QCOMPARE(messagesRead.count(), 1);

        // Open on screen as another one arrives: read with the message.
        app->conversations()->setOpenId(conv);
        notify(conv);
        app->refreshAll();
        QCOMPARE(app->notifications()->unreadCount(), 1);
        app->conversations()->setOpenId(0);
        app->notifications()->markAllRead();
    }

    // After blocking someone, the bell still counted their unread "New
    // message" and the list showed its text, while Messages hid the
    // conversation; opening it led to an empty inbox. What blocking hides
    // in Messages and job lists is left out of the notifications too, and
    // comes back on unblocking.
    void blockedPeoplesNotificationsAreLeftOut()
    {
        loginAs("worker1");
        const int me = app->session()->currentUserId();
        const int employer = userId("employer2@demo.cz");
        const int conv = app->messaging()->openConversation(employer, 0);
        const int job = scalar(QStringLiteral("SELECT id FROM jobs WHERE employer_id=%1 LIMIT 1").arg(employer));
        QVERIFY(conv > 0 && job > 0);
        app->notifications()->markAllRead();
        auto notify = [&](const QString& kind, int linkId) {
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
                "VALUES(%1, '%2', 'From them', 'Hidden text', %3, 0, %4)")
                .arg(me).arg(kind).arg(linkId).arg(Database::now())).lastError().type() == QSqlError::NoError);
        };
        notify(QStringLiteral("message"), conv);
        notify(QStringLiteral("job"), job);
        app->notificationsModel()->refresh();
        QCOMPARE(app->notifications()->unreadCount(), 2);
        auto shown = [&] {
            int n = 0;
            for (int i = 0; i < app->notificationsModel()->rowCount(); ++i)
                if (app->notificationsModel()->get(i).value("title").toString() == QLatin1String("From them")) ++n;
            return n;
        };
        QCOMPARE(shown(), 2);

        QSignalSpy bell(app->notifications(), &NotificationsService::unreadCountChanged);
        QVERIFY(app->safety()->block(employer));
        QVERIFY(bell.count() >= 1);
        QCOMPARE(app->notifications()->unreadCount(), 0);
        QCOMPARE(shown(), 0);

        bell.clear();
        QVERIFY(app->safety()->unblock(employer));
        QVERIFY(bell.count() >= 1);
        QCOMPARE(app->notifications()->unreadCount(), 2);
        QCOMPARE(shown(), 2);
        app->notifications()->markAllRead();
        Database::exec(QStringLiteral("DELETE FROM notifications WHERE title='From them'"));
    }

    // The employer's side of the same: a blocked worker's "applied",
    // "withdrew" and "rated you" still counted on the bell and showed their
    // name, while Applications and Reviews hid that worker. Two workers on
    // one job: only the blocked one's notifications go.
    void blockedWorkersNotificationsAreLeftOutForTheEmployer()
    {
        loginAs("employer2");
        const int employer = app->session()->currentUserId();
        const int job = postJob("Two applicants, one blocked");
        QVERIFY(job > 0);
        const int blocked = userId("worker1@demo.cz");
        const int other = userId("worker2@demo.cz");
        loginAs("worker1");
        QVERIFY(app->applications()->apply(job, "Me first"));
        loginAs("worker2");
        QVERIFY(app->applications()->apply(job, "Me too"));
        loginAs("worker1");
        const int appId = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2").arg(job).arg(blocked));
        app->applications()->withdraw(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("withdrawn"));

        // A notification from before they said who they are from (actor_id)
        // names only the job, so who it is from is worked out from the
        // times: worker1 applied at t0 and withdrew at t0+20, worker2
        // applied at t0+10 (all within one second here).
        QVERIFY(Database::exec(QStringLiteral("UPDATE notifications SET actor_id=NULL WHERE link_id=%1 AND user_id=%2")
                                   .arg(job).arg(employer)).lastError().type() == QSqlError::NoError);
        const qint64 t0 = Database::now() + 3600;
        Database::exec(QStringLiteral("UPDATE applications SET created_at=%1, updated_at=%2 WHERE id=%3")
                           .arg(t0).arg(t0 + 20).arg(appId));
        Database::exec(QStringLiteral("UPDATE applications SET created_at=%1, updated_at=%1 WHERE job_id=%2 AND worker_id=%3")
                           .arg(t0 + 10).arg(job).arg(other));
        auto retime = [&](const QString& where, qint64 at) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "UPDATE notifications SET created_at=:at WHERE user_id=:me AND link_id=:job AND ") + where);
            q.bindValue(QStringLiteral(":at"), at);
            q.bindValue(QStringLiteral(":me"), employer);
            q.bindValue(QStringLiteral(":job"), job);
            q.bindValue(QStringLiteral(":name"), SafetyService::displayNameFor(blocked) + QStringLiteral(" %"));
            QVERIFY(q.exec());
            QCOMPARE(q.numRowsAffected(), 1);
        };
        retime(QStringLiteral("kind='application' AND body LIKE :name"), t0);
        retime(QStringLiteral("kind='application' AND body NOT LIKE :name"), t0 + 10);
        retime(QStringLiteral("kind='application_withdrawn' AND body LIKE :name"), t0 + 20);
        // Halfway between the two applications: it can't be told whose it is,
        // so it goes with either one blocked.
        QVERIFY(Database::exec(QStringLiteral(
            "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
            "VALUES(%1, 'application', 'New application', 'Unsure', %2, 0, %3)")
            .arg(employer).arg(job).arg(t0 + 5)).lastError().type() == QSqlError::NoError);

        // Ratings from both workers for the job, as the sync brings them in
        // (one second apart, the review and its notification together).
        const qint64 t = t0 + 100;
        auto review = [&](int reviewer, qint64 at, const char* name) {
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO reviews(job_id, reviewer_id, target_id, rating, comment, created_at) "
                "VALUES(%1, %2, %3, 5, '', %4)").arg(job).arg(reviewer).arg(employer).arg(at))
                        .lastError().type() == QSqlError::NoError);
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
                "VALUES(%1, 'review', 'New review', '%2 rated you 5/5', %3, 0, %4)")
                .arg(employer).arg(QLatin1String(name)).arg(job).arg(at)).lastError().type() == QSqlError::NoError);
        };
        review(blocked, t, "Blocked one");
        review(other, t + 1, "Other one");

        loginAs("employer2");
        app->notifications()->markAllRead();
        Database::exec(QStringLiteral("UPDATE notifications SET read=0 WHERE user_id=%1 AND link_id=%2").arg(employer).arg(job));
        app->notificationsModel()->refresh();
        auto kindsShown = [&] {
            QStringList kinds;
            for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
                const QVariantMap n = app->notificationsModel()->get(i);
                if (n.value("linkId").toInt() == job) kinds << n.value("kind").toString();
            }
            kinds.sort();
            return kinds;
        };
        // worker1 applied and withdrew, worker2 applied, both rated.
        QCOMPARE(kindsShown(), (QStringList{ "application", "application", "application", "application_withdrawn", "review", "review" }));
        QCOMPARE(app->notifications()->unreadCount(), 6);

        QSignalSpy bell(app->notifications(), &NotificationsService::unreadCountChanged);
        QVERIFY(app->safety()->block(blocked));
        QVERIFY(bell.count() >= 1);
        QCOMPARE(kindsShown(), (QStringList{ "application", "review" }));
        QCOMPARE(app->notifications()->unreadCount(), 2);
        for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
            const QVariantMap n = app->notificationsModel()->get(i);
            if (n.value("linkId").toInt() == job)
                QVERIFY2(!n.value("body").toString().contains(QLatin1String("Blocked one"))
                             && !n.value("body").toString().contains(SafetyService::displayNameFor(blocked))
                             && n.value("body").toString() != QLatin1String("Unsure"),
                         qPrintable(n.value("body").toString()));
        }

        QVERIFY(app->safety()->unblock(blocked));
        QCOMPARE(app->notifications()->unreadCount(), 6);
        app->notifications()->markAllRead();
        Database::exec(QStringLiteral("DELETE FROM reviews WHERE job_id=%1").arg(job));
        Database::exec(QStringLiteral("DELETE FROM notifications WHERE link_id=%1 AND user_id=%2").arg(job).arg(employer));
    }

    // Who an "applied" or "withdrew" notification was from was guessed from
    // the application nearest in time. Applying again reuses the application
    // and moves its time on, so the withdrawal before it went with whoever
    // else applied nearest: blocking the one who withdrew left it showing
    // their name, and blocking the other person hid it. A notification now
    // says who it is from.
    void reappliedWorkersWithdrawalGoesWithThem()
    {
        loginAs("employer2");
        const int employer = app->session()->currentUserId();
        const int job = postJob("Withdrawn and back again");
        QVERIFY(job > 0);
        const int a = userId("worker1@demo.cz");
        const int b = userId("worker2@demo.cz");
        loginAs("worker1");
        QVERIFY(app->applications()->apply(job, "First go"));
        const int appA = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2").arg(job).arg(a));
        loginAs("worker2");
        QVERIFY(app->applications()->apply(job, "Me too"));
        loginAs("worker1");
        app->applications()->withdraw(appA);
        QCOMPARE(appStatus(appA), QStringLiteral("withdrawn"));
        QVERIFY(app->applications()->apply(job, "Back again"));
        QCOMPARE(appStatus(appA), QStringLiteral("pending"));

        // As it happens over a few minutes: worker1 applies at t0, worker2 at
        // t0+10, worker1 withdraws at t0+12 and applies again at t0+50 (the
        // application now says created t0, changed t0+50).
        const qint64 t0 = Database::now() + 3600;
        Database::exec(QStringLiteral("UPDATE applications SET created_at=%1, updated_at=%2 WHERE id=%3")
                           .arg(t0).arg(t0 + 50).arg(appA));
        Database::exec(QStringLiteral("UPDATE applications SET created_at=%1, updated_at=%1 WHERE job_id=%2 AND worker_id=%3")
                           .arg(t0 + 10).arg(job).arg(b));
        auto retime = [&](const QString& kind, const QString& body, qint64 at) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "UPDATE notifications SET created_at=:at WHERE user_id=:me AND link_id=:job AND kind=:kind "
                "AND body LIKE :body"));
            q.bindValue(QStringLiteral(":at"), at);
            q.bindValue(QStringLiteral(":me"), employer);
            q.bindValue(QStringLiteral(":job"), job);
            q.bindValue(QStringLiteral(":kind"), kind);
            q.bindValue(QStringLiteral(":body"), body);
            QVERIFY(q.exec());
            QCOMPARE(q.numRowsAffected(), 1);
        };
        const QString nameA = SafetyService::displayNameFor(a), nameB = SafetyService::displayNameFor(b);
        retime(QStringLiteral("application"), nameA + QStringLiteral(" applied to %"), t0);
        retime(QStringLiteral("application"), nameB + QStringLiteral(" applied to %"), t0 + 10);
        retime(QStringLiteral("application_withdrawn"), nameA + QStringLiteral(" withdrew %"), t0 + 12);
        retime(QStringLiteral("application"), nameA + QStringLiteral(" applied again %"), t0 + 50);

        loginAs("employer2");
        auto shown = [&] {
            app->notificationsModel()->refresh();
            QStringList bodies;
            for (int i = 0; i < app->notificationsModel()->rowCount(); ++i) {
                const QVariantMap n = app->notificationsModel()->get(i);
                if (n.value("linkId").toInt() == job) bodies << n.value("body").toString();
            }
            return bodies;
        };
        auto from = [](const QStringList& bodies, const QString& name) {
            int n = 0;
            for (const QString& body : bodies) n += body.startsWith(name + QLatin1Char(' ')) ? 1 : 0;
            return n;
        };
        QCOMPARE(shown().size(), 4);

        QVERIFY(app->safety()->block(a));
        QStringList bodies = shown();
        QCOMPARE(from(bodies, nameA), 0);
        QCOMPARE(from(bodies, nameB), 1);
        QCOMPARE(bodies.size(), 1);
        QVERIFY(app->safety()->unblock(a));

        QVERIFY(app->safety()->block(b));
        bodies = shown();
        QCOMPARE(from(bodies, nameA), 3);   // applied, withdrew, applied again
        QCOMPARE(bodies.size(), 3);
        QVERIFY(app->safety()->unblock(b));

        app->notifications()->markAllRead();
        Database::exec(QStringLiteral("DELETE FROM notifications WHERE link_id=%1 AND user_id=%2").arg(job).arg(employer));
    }

    // Working out who an "applied" notification is from compared every
    // application on the job with every other one, for every notification:
    // with one job and a few hundred applicants the bell took seconds (a
    // thousand: minutes) once the employer was in any block at all.
    void notificationBlockFilterStaysQuickWithManyApplicants()
    {
        loginAs("employer2");
        const int employer = app->session()->currentUserId();
        const int job = postJob("Very popular job");
        QVERIFY(job > 0);
        const int n = 600;
        const qint64 t0 = Database::now() + 7200;
        QVERIFY(Database::db().transaction());
        for (int i = 0; i < n; ++i) {
            QSqlQuery u = Database::prepared(QStringLiteral(
                "INSERT INTO users(email, full_name, password_hash, role, created_at) "
                "VALUES(:e, :n, 'x', 'worker', :t)"));
            u.bindValue(QStringLiteral(":e"), QStringLiteral("crowd%1@example.com").arg(i));
            u.bindValue(QStringLiteral(":n"), QStringLiteral("Crowd %1").arg(i));
            u.bindValue(QStringLiteral(":t"), t0);
            QVERIFY(u.exec());
            const int w = u.lastInsertId().toInt();
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO applications(job_id, worker_id, created_at, updated_at) VALUES(%1, %2, %3, %3)")
                .arg(job).arg(w).arg(t0 + i * 10)).lastError().type() == QSqlError::NoError);
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
                "VALUES(%1, 'application', 'New application', 'Crowd %2 applied', %3, 0, %4)")
                .arg(employer).arg(i).arg(job).arg(t0 + i * 10)).lastError().type() == QSqlError::NoError);
        }
        QVERIFY(Database::db().commit());
        const int someone = scalar(QStringLiteral("SELECT id FROM users WHERE email='crowd%1@example.com'").arg(n / 2));
        // A block with someone unrelated is enough to make the filter run.
        QVERIFY(app->safety()->block(userId("worker1@demo.cz")));

        QElapsedTimer timer;
        timer.start();
        const int before = app->notifications()->unreadCount();
        QVERIFY(app->safety()->block(someone));
        const int after = app->notifications()->unreadCount();
        app->notificationsModel()->refresh();
        const qint64 ms = timer.elapsed();
        QVERIFY2(ms < 3000, qPrintable(QStringLiteral("took %1 ms").arg(ms)));
        QCOMPARE(before - after, 1);   // just the blocked applicant's

        QVERIFY(app->safety()->unblock(someone));
        QVERIFY(app->safety()->unblock(userId("worker1@demo.cz")));
        app->notifications()->markAllRead();
        Database::exec(QStringLiteral("DELETE FROM notifications WHERE link_id=%1 AND user_id=%2").arg(job).arg(employer));
        Database::exec(QStringLiteral("DELETE FROM applications WHERE job_id=%1").arg(job));
        Database::exec(QStringLiteral("DELETE FROM users WHERE email LIKE 'crowd%@example.com'"));
    }

    // Times ("4 min ago") were worked out when the list was built, so an
    // open Notifications page kept them while they went out of date.
    void notificationTimesMoveOn()
    {
        loginAs("worker1");
        app->notifications()->push(app->session()->currentUserId(), QStringLiteral("welcome"), QStringLiteral("Aging"), QString());
        NotificationsListModel* m = app->notificationsModel();
        QVERIFY(m->rowCount() > 0);
        auto* ages = m->findChild<QTimer*>(QStringLiteral("ageTimer"));
        QVERIFY(ages);
        QVERIFY(ages->isActive());
        QVERIFY(ages->interval() <= 60 * 1000);
        QSignalSpy reset(m, &QAbstractItemModel::modelReset);
        QSignalSpy changed(m, &QAbstractItemModel::dataChanged);
        ages->start(10);   // a minute, sooner
        QTRY_VERIFY(changed.count() >= 1);
        ages->start(60 * 1000);
        QCOMPARE(changed.first().at(0).toModelIndex().row(), 0);
        QCOMPARE(changed.first().at(1).toModelIndex().row(), m->rowCount() - 1);
        QCOMPARE(changed.first().at(2).value<QList<int>>(), QList<int>{ NotificationsListModel::CreatedAtDisplayRole });
        QCOMPARE(reset.count(), 0);
        Database::exec(QStringLiteral("DELETE FROM notifications WHERE title='Aging'"));
        m->refresh();
    }

    // Created times are whole seconds, and rows from the same second (an
    // employer's pay change, then closing a job, then a message) came out
    // oldest first. The list is strictly newest first.
    void notificationsFromOneSecondAreNewestFirst()
    {
        loginAs("worker1");
        const int me = app->session()->currentUserId();
        const qint64 t = Database::now() + 3600;   // above everything else
        for (const char* title : { "Same second 1", "Same second 2", "Same second 3" }) {
            QVERIFY(Database::exec(QStringLiteral(
                "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
                "VALUES(%1, 'job', '%2', '', 0, 1, %3)").arg(me).arg(QLatin1String(title)).arg(t))
                        .lastError().type() == QSqlError::NoError);
        }
        NotificationsListModel* m = app->notificationsModel();
        m->refresh();
        QCOMPARE(m->get(0).value("title").toString(), QStringLiteral("Same second 3"));
        QCOMPARE(m->get(1).value("title").toString(), QStringLiteral("Same second 2"));
        QCOMPARE(m->get(2).value("title").toString(), QStringLiteral("Same second 1"));
        Database::exec(QStringLiteral("DELETE FROM notifications WHERE title LIKE 'Same second %'"));
        m->refresh();
    }

    // "yesterday" meant 24 to 48 hours ago, so on Sunday morning Friday's
    // notification said "yesterday". It is the previous calendar day only.
    void yesterdayIsThePreviousCalendarDay()
    {
        // From a fixed "now", so the answer doesn't depend on when the
        // suite runs (just after midnight, "early yesterday" was under a day
        // ago and came out "23 h ago").
        const QTimeZone utc = QTimeZone::utc();
        const QDate today(2026, 3, 18);
        const qint64 now = QDateTime(today, QTime(0, 0, 10), utc).toSecsSinceEpoch();
        auto at = [&](int daysBack, QTime time) {
            return QDateTime(today.addDays(-daysBack), time, utc).toSecsSinceEpoch();
        };
        // Late on the day before yesterday: under 48 hours ago, but two days.
        QCOMPARE(fmt::relativeTime(at(2, QTime(23, 59, 59)), now, utc), QStringLiteral("2 d ago"));
        // Early yesterday, over a day ago.
        QCOMPARE(fmt::relativeTime(at(1, QTime(0, 0, 5)), now, utc), QStringLiteral("yesterday"));
        // Late yesterday, minutes ago.
        QCOMPARE(fmt::relativeTime(at(1, QTime(23, 58, 0)), now, utc), QStringLiteral("2 min ago"));
        QCOMPARE(fmt::relativeTime(at(7, QTime(23, 59, 59)), now, utc), QStringLiteral("7 d ago"));
        QCOMPARE(fmt::relativeTime(QDateTime::currentSecsSinceEpoch() - 2 * 3600), QStringLiteral("2 h ago"));

        // The day the clocks go back has 25 hours: just after midnight to
        // just before the next one is over 24 hours, but the same day.
        const QTimeZone prague("Europe/Prague");
        if (prague.isValid()) {
            const QDate autumn(2025, 10, 26);
            const qint64 early = QDateTime(autumn, QTime(0, 10), prague).toSecsSinceEpoch();
            const qint64 late = QDateTime(autumn, QTime(23, 30), prague).toSecsSinceEpoch();
            QVERIFY(late - early > 24 * 3600);
            QCOMPARE(fmt::relativeTime(early, late, prague), QStringLiteral("24 h ago"));
            const qint64 nextDay = QDateTime(autumn.addDays(1), QTime(0, 5), prague).toSecsSinceEpoch();
            QCOMPARE(fmt::relativeTime(early, nextDay, prague), QStringLiteral("yesterday"));
        }
    }

    // Post a job's pay field takes digit groups the way the system locale
    // writes them ("1,500" in English, "1 500" in Czech), but the pay was
    // read with parseFloat, which stops at the group: 1 Kč was published.
    // Typed whole numbers are read with the locale the field checks with.
    void typedWholeNumbersFollowTheLocale()
    {
        const QLocale english(QLocale::English, QLocale::UnitedStates);
        const QLocale czech(QLocale::Czech, QLocale::CzechRepublic);
        const QLocale german(QLocale::German, QLocale::Germany);
        struct Case { QLocale locale; const char* typed; int value; };   // value 0: not a whole number
        const Case cases[] = {
            { english, "1,500", 1500 }, { english, "1500", 1500 }, { english, "2,008", 2008 },
            { english, "1,5", 0 }, { english, "1.5", 0 }, { english, "", 0 }, { english, "abc", 0 },
            { czech, "1 500", 1500 }, { czech, "1 500", 1500 }, { czech, "1500", 1500 },
            { czech, "1,500", 0 }, { czech, "1,5", 0 },
            { german, "1.500", 1500 }, { german, "1,5", 0 },
            { QLocale::c(), "1,500", 1500 },
        };
        for (const Case& c : cases) {
            bool ok = true;
            const int n = fmt::wholeNumber(QString::fromUtf8(c.typed), c.locale, &ok);
            QVERIFY2(ok == (c.value != 0) && (!ok || n == c.value),
                     qPrintable(QStringLiteral("%1 \"%2\" read as %3 (ok %4)")
                                    .arg(c.locale.name(), QString::fromUtf8(c.typed)).arg(n).arg(ok)));
        }
        // What the pages call: the default locale, as their validators use.
        const QLocale before;
        QLocale::setDefault(czech);
        const QVariant czechPay = app->wholeNumber(QStringLiteral("1 500"));
        const QVariant czechHalf = app->wholeNumber(QStringLiteral("1,5"));
        QLocale::setDefault(english);
        const QVariant englishPay = app->wholeNumber(QStringLiteral("1,500"));
        QLocale::setDefault(before);
        QCOMPARE(czechPay, QVariant(1500));
        QVERIFY(!czechHalf.isValid());
        QCOMPARE(englishPay, QVariant(1500));
    }

    // Age rules counted the computer's local year, and the server counted
    // UTC's: from midnight to 1:00 on New Year's Day in Prague the app let a
    // 15-year-old sign up and the server refused them. Both count the year
    // in Prague.
    void ageRulesCountPraguesYear()
    {
        const QTimeZone utc = QTimeZone::utc();
        QCOMPARE(SafetyService::yearInPrague(QDateTime(QDate(2026, 12, 31), QTime(22, 59, 59), utc)), 2026);
        QCOMPARE(SafetyService::yearInPrague(QDateTime(QDate(2026, 12, 31), QTime(23, 0), utc)), 2027);
        QCOMPARE(SafetyService::yearInPrague(QDateTime(QDate(2027, 1, 1), QTime(0, 30), utc)), 2027);
        QCOMPARE(SafetyService::yearInPrague(QDateTime(QDate(2026, 6, 30), QTime(22, 30), utc)), 2026);
        // Los Angeles is still on New Year's Eve when Prague's year has turned.
        const QTimeZone la("America/Los_Angeles");
        if (la.isValid())
            QCOMPARE(SafetyService::yearInPrague(QDateTime(QDate(2026, 12, 31), QTime(16, 0), la)), 2027);
        const int year = SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());
        QCOMPARE(app->safety()->currentYear(), year);
        const int worker = userId("worker1@demo.cz");
        const int born = scalar(QStringLiteral("SELECT birth_year FROM profiles WHERE user_id=%1").arg(worker));
        QVERIFY(born > 0);
        QCOMPARE(SafetyService::ageOf(worker), year - born - 1);
    }

    // Relative times ("4 min ago") are worked out when a row is read. Jobs
    // and notifications told their views once a minute that the times moved
    // on; an open chat, the inbox and the other lists kept "just now" for
    // hours.
    void everyListsTimesMoveOn()
    {
        loginAs("worker1");
        const int employer1 = userId("employer1@demo.cz");
        const int conv = app->messaging()->openConversation(employer1, 0);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, QStringLiteral("Times move on")));
        MessagesListModel pane;
        pane.setConversationId(conv);
        pane.refresh();
        ReviewsListModel reviews;
        reviews.setTargetUserId(employer1);
        reviews.refresh();
        const int postId = scalar(QStringLiteral("SELECT post_id FROM post_comments ORDER BY id LIMIT 1"));
        QVERIFY(postId > 0);
        CommentsListModel comments;
        comments.setPostId(postId);
        comments.refresh();
        if (app->savedJobs()->rowCount() == 0)
            app->saved()->toggle(scalar(QStringLiteral("SELECT id FROM jobs WHERE status='open' ORDER BY id LIMIT 1")));
        app->feed()->refresh();

        struct Case { const char* name; QAbstractItemModel* model; QList<int> roles; };
        const auto check = [](const Case& c) {
            QVERIFY2(c.model->rowCount() > 0, c.name);
            auto* ages = c.model->findChild<QTimer*>(QStringLiteral("ageTimer"));
            QVERIFY2(ages && ages->isActive() && ages->interval() <= 60 * 1000, c.name);
            QSignalSpy reset(c.model, &QAbstractItemModel::modelReset);
            QSignalSpy changed(c.model, &QAbstractItemModel::dataChanged);
            ages->start(10);   // a minute, sooner
            QTRY_VERIFY2(changed.count() >= 1, c.name);
            ages->start(60 * 1000);
            QCOMPARE(changed.first().at(0).toModelIndex().row(), 0);
            QCOMPARE(changed.first().at(1).toModelIndex().row(), c.model->rowCount() - 1);
            QCOMPARE(changed.first().at(2).value<QList<int>>(), c.roles);
            QCOMPARE(reset.count(), 0);
        };
        check({ "messages", &pane, { MessagesListModel::CreatedAtDisplayRole } });
        check({ "conversations", app->conversations(), { ConversationsListModel::LastMessageDisplayRole } });
        check({ "my applications", app->myApplications(),
                { ApplicationsListModel::CreatedAtDisplayRole, ApplicationsListModel::UpdatedAtDisplayRole } });
        check({ "saved jobs", app->savedJobs(), { SavedJobsListModel::CreatedAtDisplayRole } });
        check({ "feed", app->feed(), { FeedListModel::CreatedAtDisplayRole } });
        check({ "comments", &comments, { CommentsListModel::CreatedAtDisplayRole } });
        check({ "reviews", &reviews, { ReviewsListModel::CreatedAtDisplayRole } });
        loginAs("employer1");
        check({ "received applications", app->receivedApps(),
                { ApplicationsListModel::CreatedAtDisplayRole, ApplicationsListModel::UpdatedAtDisplayRole } });
    }

    // A comment notification for a post older than the newest 200 (the
    // feed's first load) opened Community saying the post was gone, though
    // it was there. Whether a post is gone is asked of the database, and the
    // feed adds the older post asked for.
    void olderPostsAreNotGone()
    {
        loginAs("worker1");
        const int old = app->posts()->createPost(QStringLiteral("An older post of mine"));
        QVERIFY(old > 0);
        const qint64 then = Database::now() - 30 * 86400;
        Database::exec(QStringLiteral("UPDATE posts SET created_at=%1 WHERE id=%2").arg(then).arg(old));
        const int other = userId("employer1@demo.cz");
        Database::db().transaction();
        for (int i = 0; i < 205; ++i)
            Database::exec(QStringLiteral("INSERT INTO posts(author_id, body, created_at) VALUES(%1, 'Newer %2', %3)")
                               .arg(other).arg(i).arg(then + 1 + i));
        Database::db().commit();
        const int newer = scalar(QStringLiteral("SELECT MAX(id) FROM posts WHERE body LIKE 'Newer %'"));

        FeedListModel* feed = app->feed();
        feed->setIncludePostId(0);
        feed->refresh();
        auto inFeed = [&](int id) {
            for (int i = 0; i < feed->rowCount(); ++i)
                if (feed->get(i).value(QStringLiteral("id")).toInt() == id) return i;
            return -1;
        };
        QCOMPARE(inFeed(old), -1);                 // not in the first load
        QVERIFY(app->posts()->postVisible(old));   // but not gone
        feed->setIncludePostId(old);
        QCOMPARE(inFeed(old), feed->rowCount() - 1);   // added, after the newer ones
        QCOMPARE(feed->rowCount(), 201);

        // Gone: deleted, from someone blocked, or a post that never was.
        QVERIFY(app->safety()->block(other));
        QVERIFY(!app->posts()->postVisible(newer));
        QVERIFY(app->safety()->unblock(other));
        QVERIFY(app->posts()->postVisible(newer));
        QVERIFY(!app->posts()->postVisible(999999));
        QVERIFY(app->posts()->deletePost(old));
        QVERIFY(!app->posts()->postVisible(old));
        QCOMPARE(inFeed(old), -1);

        feed->setIncludePostId(0);
        Database::exec(QStringLiteral("DELETE FROM posts WHERE body LIKE 'Newer %'"));
        feed->refresh();
    }

    // Applying to a job that was deleted (or, online, closed and so removed
    // by the sync) said "Job not found." and logged a warning.
    void applyingToAJobThatIsGoneSaysSo()
    {
        loginAs("employer1");
        const int jobId = postJob("Gone before applying");
        app->jobs()->deleteJob(jobId);
        loginAs("worker1");
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        QTest::failOnWarning(QRegularExpression(".*"));
        QVERIFY(!app->applications()->apply(jobId, "Hello"));
        QCOMPARE(failed.takeFirst().at(0).toString(), QStringLiteral("This job is no longer available."));
    }

    // Hours only people 18 or over may work (youth_hours) are marked in the
    // form, so a job open to under-18s isn't refused by Gigvanta later and
    // lost with everything typed. Raising the minimum age clears it; an
    // edit of the times or of the age alone is checked against the rest.
    void youthHoursAreMarkedBeforeSaving()
    {
        loginAs("employer1");
        const QString youth = SafetyService::refusalText(QStringLiteral("youth_hours"));
        const QString day = schedule::pragueToday().addDays(10).toString(Qt::ISODate);
        QVariantMap fields{ { "title", "Late kitchen shift" }, { "description", "Washing up after dinner" },
                            { "category", "Gardening" }, { "location", "Praha 2" }, { "paymentType", "hourly" },
                            { "payment", 220 }, { "minAge", 15 }, { "scheduleKind", "once" }, { "startDate", day },
                            { "startTime", "18:00" }, { "endTime", "23:00" } };
        QCOMPARE(app->jobs()->fieldErrors(fields).value("endTime").toString(), youth);
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QCOMPARE(app->jobs()->createJob(fields), -1);
        QCOMPARE(failed.takeFirst().at(0).toString(), youth);

        fields.insert("minAge", 18);
        QVERIFY(!app->jobs()->fieldErrors(fields).contains("endTime"));
        const int id = app->jobs()->createJob(fields);
        QVERIFY(id > 0);
        auto cleanup = qScopeGuard([this, id] { app->jobs()->deleteJob(id); });
        // Open to 15-year-olds again, with the evening kept: refused.
        app->jobs()->updateJob(id, { { "minAge", 15 } });
        QCOMPARE(failed.takeFirst().at(0).toString(), youth);
        QCOMPARE(app->jobs()->jobById(id).value("minAge").toInt(), 18);
        // Earlier hours first, then the age: both fine.
        app->jobs()->updateJob(id, { { "scheduleKind", "once" }, { "startDate", day },
                                     { "startTime", "14:00" }, { "endTime", "22:00" } });
        app->jobs()->updateJob(id, { { "minAge", 15 } });
        QCOMPARE(failed.count(), 0);
        QCOMPARE(app->jobs()->jobById(id).value("minAge").toInt(), 15);
        // Back to the late hours while open to under-18s: refused.
        app->jobs()->updateJob(id, { { "scheduleKind", "once" }, { "startDate", day },
                                     { "startTime", "18:00" }, { "endTime", "23:00" } });
        QCOMPARE(failed.takeFirst().at(0).toString(), youth);
        QCOMPARE(app->jobs()->jobById(id).value("endTime").toString(), QStringLiteral("22:00"));
    }

    // Someone under 18 has started on the job: raising the minimum age to
    // 18 doesn't open the night or long shifts to it (the server's
    // youth_hours_started), in one save or in two, and the form says so
    // before saving. Other edits still go through, and once the work is
    // confirmed the times can change.
    void youthHoursHoldWhileSomeoneUnder18IsWorking()
    {
        const QString started = SafetyService::refusalText(QStringLiteral("youth_hours_started"));
        QVERIFY(!started.isEmpty());
        QVERIFY(started != SafetyService::refusalText(QStringLiteral("youth_hours")));
        // Today: work starts no earlier than the job's first day.
        const QString day = schedule::pragueToday().toString(Qt::ISODate);
        loginAs("employer1");
        const int id = app->jobs()->createJob({ { "title", "Afternoon stock count" },
                                                { "description", "Counting the shelves after school" },
                                                { "category", "Gardening" }, { "location", "Praha 2" },
                                                { "paymentType", "hourly" }, { "payment", 200 }, { "minAge", 15 },
                                                { "scheduleKind", "once" }, { "startDate", day },
                                                { "startTime", "14:00" }, { "endTime", "18:00" } });
        QVERIFY(id > 0);
        auto cleanup = qScopeGuard([this, id] { loginAs("employer1"); app->jobs()->deleteJob(id); });
        const int young = newAccount(QStringLiteral("Young Stocker"), QStringLiteral("young.stocker@demo.cz"),
                                     QStringLiteral("worker"), QDate::currentDate().year() - 16);
        QVERIFY(young > 0);
        QVERIFY(app->applications()->apply(id, "After school works for me"));
        const int appId = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2")
                                     .arg(id).arg(young));
        QVERIFY(appId > 0);
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("in_progress"));

        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        const QVariantMap night{ { "scheduleKind", "once" }, { "startDate", day },
                                 { "startTime", "18:00" }, { "endTime", "23:00" } };
        // One save: 18+ and the night together.
        QVariantMap both = night;
        both.insert("minAge", 18);
        app->jobs()->updateJob(id, both);
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.takeFirst().at(0).toString(), started);
        QCOMPARE(app->jobs()->jobById(id).value("endTime").toString(), QStringLiteral("18:00"));
        QCOMPARE(app->jobs()->jobById(id).value("minAge").toInt(), 15);
        // Two saves: the age goes through (work under way goes on), the night doesn't.
        app->jobs()->updateJob(id, { { "minAge", 18 } });
        QCOMPARE(failed.count(), 0);
        QCOMPARE(app->jobs()->jobById(id).value("minAge").toInt(), 18);
        QCOMPARE(appStatus(appId), QStringLiteral("in_progress"));
        app->jobs()->updateJob(id, night);
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.takeFirst().at(0).toString(), started);
        QCOMPARE(app->jobs()->jobById(id).value("endTime").toString(), QStringLiteral("18:00"));
        // A shift over 8 hours in the day, too.
        app->jobs()->updateJob(id, { { "scheduleKind", "once" }, { "startDate", day },
                                     { "startTime", "08:00" }, { "endTime", "17:00" } });
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.takeFirst().at(0).toString(), started);
        // The form marks it before saving, for the job being edited.
        QVariantMap form = app->jobs()->jobById(id);
        for (auto it = night.begin(); it != night.end(); ++it) form.insert(it.key(), it.value());
        form.insert("editJobId", id);
        QCOMPARE(app->jobs()->fieldErrors(form).value("endTime").toString(), started);
        // Times within the limits, and other fields, are fine.
        app->jobs()->updateJob(id, { { "scheduleKind", "once" }, { "startDate", day },
                                     { "startTime", "13:00" }, { "endTime", "18:00" } });
        app->jobs()->updateJob(id, { { "payment", 250 } });
        QCOMPARE(failed.count(), 0);
        QCOMPARE(app->jobs()->jobById(id).value("startTime").toString(), QStringLiteral("13:00"));
        // Work confirmed: the job is adults-only now, so the night is allowed.
        app->applications()->markCompleted(appId, 4);
        QCOMPARE(appStatus(appId), QStringLiteral("completed"));
        app->jobs()->updateJob(id, night);
        QCOMPARE(failed.count(), 0);
        QCOMPARE(app->jobs()->jobById(id).value("endTime").toString(), QStringLiteral("23:00"));
    }

    // A job whose last day has passed stays open until the night closes it,
    // and Gigvanta still takes applications to it till then. Opened from a
    // notification or a link, it isn't taking them here, as on the website.
    void applyingToAJobWhoseLastDayHasPassedSaysSo()
    {
        loginAs("employer1");
        const int jobId = postJob("Ended before applying");
        const QSqlQuery passed = Database::exec(QStringLiteral(
            "UPDATE jobs SET schedule_kind = 'once', start_date = '%1' WHERE id = %2")
                .arg(schedule::pragueToday().addDays(-1).toString(Qt::ISODate)).arg(jobId));
        QVERIFY2(!passed.lastError().isValid(), qPrintable(passed.lastError().text()));
        auto cleanup = qScopeGuard([jobId] { Database::exec(QStringLiteral("DELETE FROM jobs WHERE id = %1").arg(jobId)); });
        loginAs("worker1");
        const QVariantMap job = app->jobs()->jobById(jobId);
        QCOMPARE(job.value("status").toString(), QStringLiteral("open"));
        QVERIFY(job.value("ended").toBool());
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        QVERIFY(!app->applications()->apply(jobId, "Hello"));
        QCOMPARE(failed.takeFirst().at(0).toString(), QStringLiteral("This job is no longer accepting applications."));
        QCOMPARE(app->applications()->myApplicationStatus(jobId), QString());
    }

    // Hidden categories were one device-wide setting: one worker's choice
    // hid those jobs from every account on the computer, employers included
    // (even from their own listings).
    void hiddenCategoriesBelongToTheWorkerWhoChoseThem()
    {
        loginAs("worker1");
        app->settings()->setProhibitedCategories({ "Programming" });
        QVERIFY(!visibleTitles(app->allJobs()).contains("Website development for small school"));

        loginAs("worker2");
        QVERIFY(app->settings()->prohibitedCategories().isEmpty());
        QVERIFY(visibleTitles(app->allJobs()).contains("Website development for small school"));
        app->settings()->setProhibitedCategories({ "Gardening" });

        loginAs("employer1");
        QVERIFY(app->settings()->prohibitedCategories().isEmpty());
        app->settings()->setProhibitedCategories({ "Tutoring" });   // ignored: not a worker setting
        QVERIFY(app->settings()->prohibitedCategories().isEmpty());
        QVERIFY(visibleTitles(app->allJobs()).contains("Website development for small school"));

        loginAs("worker1");
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Programming" }));
        app->settings()->setProhibitedCategories({});
        loginAs("worker2");
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Gardening" }));
        app->settings()->setProhibitedCategories({});
        app->auth()->logout();
        QVERIFY(app->settings()->prohibitedCategories().isEmpty());
    }

    // The one list a computer kept before 1.0.1 (as MicroWork 1.0.0 did)
    // was lost on the first worker's sign-in: removing the old key also
    // removed the account's copy just made from it (it sits under that key).
    void hiddenCategoriesFromBeforeAccountsMoveToTheFirstWorker()
    {
        app->auth()->logout();
        const auto key = [](const QString& email) {
            return "safety/prohibited/" + QString::fromLatin1(email.toLower().toUtf8().toHex());
        };
        QSettings s;
        s.setValue(key("worker2@demo.cz"), QStringList{ "Tutoring" });   // another worker's own list
        s.setValue("safety/prohibited", QStringList{ "Gardening", "Pet sitting" });
        s.sync();

        loginAs("employer1");   // not a worker: the list waits
        QVERIFY(QSettings().contains("safety/prohibited"));
        loginAs("worker1");
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Gardening", "Pet sitting" }));
        QVERIFY(!QSettings().contains("safety/prohibited"));
        QVERIFY(!visibleTitles(app->allJobs()).contains("Garden cleanup before winter"));

        loginAs("worker2");
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Tutoring" }));
        app->settings()->setProhibitedCategories({});
        loginAs("worker1");
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList({ "Gardening", "Pet sitting" }));
        app->settings()->setProhibitedCategories({});
        app->auth()->logout();
    }

    // After a worker turned on Private profile, notifications others had
    // already received still showed their full name.
    void privateProfileMasksNameInOldNotifications()
    {
        loginAs("employer1");
        const int employer = app->session()->currentUserId();
        const int jobId = postJob("Privacy notification job");
        loginAs("worker2");
        QVERIFY(app->applications()->apply(jobId, "Hi"));
        const QString full = app->session()->currentUserName();
        const QString masked = SafetyService::maskedName(full);
        auto count = [&](const QString& name) {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND instr(body, '%2') > 0")
                              .arg(employer).arg(name));
        };
        QVERIFY(count(full) >= 1);
        app->safety()->setPrivateProfile(true);
        QCOMPARE(count(full), 0);
        QVERIFY(count(masked) >= 1);
        app->safety()->setPrivateProfile(false);
    }

    // Blocking an employer left the worker's application "Pending" forever
    // (the employer no longer saw it) and still offered a review.
    void blockingClosesOpenApplicationsAndReviews()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Block closes this", &jobId);   // worker1 -> employer1
        QVERIFY(appId > 0);
        int jobId2 = 0;
        const int appId2 = applyToNewJob("Block declines this", &jobId2);
        QVERIFY(appId2 > 0);
        const int employer = userId("employer1@demo.cz");
        const int worker = userId("worker1@demo.cz");

        // The worker blocks: their own pending application is withdrawn.
        loginAs("worker1");
        QVERIFY(app->safety()->block(employer));
        QCOMPARE(appStatus(appId), QStringLiteral("withdrawn"));
        QCOMPARE(appStatus(appId2), QStringLiteral("withdrawn"));
        QVERIFY(app->safety()->unblock(employer));
        QVERIFY(app->applications()->apply(jobId2, "Back"));

        // The employer blocks: the worker's application is declined.
        loginAs("employer1");
        QVERIFY(app->safety()->block(worker));
        QCOMPARE(appStatus(appId2), QStringLiteral("rejected"));
        QVERIFY(app->safety()->unblock(worker));

        // No reviews across a block, either way.
        int jobId3 = 0;
        const int appId3 = applyToNewJob("Review across a block", &jobId3);
        loginAs("employer1");
        app->applications()->acceptApplication(appId3);
        app->applications()->markInProgress(appId3);
        app->applications()->markCompleted(appId3, 2);
        loginAs("worker1");
        app->applications()->confirmCompleted(appId3);
        loginAs("employer1");
        QVERIFY(app->reviews()->canReview(worker, jobId3));
        loginAs("worker1");
        QVERIFY(app->safety()->block(employer));
        QVERIFY(!app->reviews()->canReview(employer, jobId3));
        QVERIFY(!app->reviews()->hasReviewed(employer, jobId3));   // so the row doesn't say "Reviewed"
        QCOMPARE(appStatus(appId3), QStringLiteral("completed"));   // finished work stays
        loginAs("employer1");
        QVERIFY(!app->reviews()->canReview(worker, jobId3));
        loginAs("worker1");
        QVERIFY(app->safety()->unblock(employer));
    }

    // The minimum age could be set to 13 or 14, but every job is open from
    // 15 at the youngest, so such workers got an empty marketplace.
    void minimumAgeSettingMatchesTheYoungestJobs()
    {
        const int before = app->settings()->minAgeAllowed();
        app->settings()->setMinAgeAllowed(13);
        QCOMPARE(app->settings()->minAgeAllowed(), 15);
        app->settings()->setMinAgeAllowed(30);
        QCOMPARE(app->settings()->minAgeAllowed(), 21);
        QSettings raw;
        raw.setValue(QStringLiteral("safety/minAge"), 13);   // saved by an older version
        QCOMPARE(app->settings()->minAgeAllowed(), 15);
        app->auth()->logout();
        QSignalSpy failed(app->auth(), &AuthService::registerFailed);
        app->auth()->registerUser("Young Kid", "young.kid@test.cz", "longenough", "worker",
                                  QDate::currentDate().year() - 14);
        QCOMPARE(failed.count(), 1);
        app->settings()->setMinAgeAllowed(before);
    }

    // A 280-character skill or a very long location was saved and then ran
    // off the profile page over the other columns.
    void profileLimitsSkillAndLocationLength()
    {
        loginAs("worker2");
        QSignalSpy failed(app->auth(), &AuthService::profileFailed);
        QVERIFY(!app->auth()->updateProfile({ { "skills", "ok, " + QString(AuthService::kMaxSkillLength + 1, 'x') } }));
        QVERIFY(!app->auth()->updateProfile({ { "location", QString(AuthService::kMaxLocationLength + 1, 'x') } }));
        QCOMPARE(failed.count(), 2);
        QVERIFY(app->auth()->updateProfile({ { "skills", QString(AuthService::kMaxSkillLength, 'x') },
                                             { "location", QString(AuthService::kMaxLocationLength, 'y') } }));
        QVERIFY(app->auth()->updateProfile({ { "skills", "" }, { "location", "Praha" } }));
    }

    // "Message employer" made a conversation before anything was sent, and
    // it stayed in the list for good as a blank row.
    void emptyConversationsAreListedOnlyWhileOpen()
    {
        loginAs("worker2");
        const int employer1 = userId("employer1@demo.cz");
        const int job = scalar(QStringLiteral("SELECT id FROM jobs WHERE employer_id=%1 ORDER BY id DESC LIMIT 1")
                                   .arg(employer1));
        const int conv = app->messaging()->openConversation(employer1, job);
        QVERIFY(conv > 0);
        ConversationsListModel* convs = app->conversations();
        convs->refresh();
        auto listed = [convs](int id) {
            for (int i = 0; i < convs->rowCount(); ++i)
                if (convs->get(i).value(QStringLiteral("id")).toInt() == id) return true;
            return false;
        };
        QVERIFY(!listed(conv));
        convs->setOpenId(conv);                 // the open thread is listed
        QVERIFY(listed(conv));
        QVERIFY(!convs->getById(conv).value(QStringLiteral("jobTitle")).toString().isEmpty());
        convs->setOpenId(0);
        QVERIFY(!listed(conv));
        QVERIFY(app->messaging()->sendMessage(conv, QStringLiteral("Hello")));
        convs->refresh();
        QVERIFY(listed(conv));                  // listed for good once it has a message
    }

    // A new comment, a like or a sync reset the whole feed model, which
    // rebuilt every post: an open comment thread closed and a draft was lost.
    // The comment count also counted comments the viewer can't see.
    void feedUpdatesInPlaceAndCountsVisibleComments()
    {
        loginAs("worker2");
        FeedListModel* feed = app->feed();
        feed->refresh();
        QVERIFY(feed->rowCount() > 0);
        const int post = feed->get(0).value(QStringLiteral("id")).toInt();
        QSignalSpy reset(feed, &QAbstractItemModel::modelReset);
        QSignalSpy changed(feed, &QAbstractItemModel::dataChanged);
        const int before = feed->get(0).value(QStringLiteral("commentCount")).toInt();
        QVERIFY(app->posts()->addComment(post, QStringLiteral("In place")) > 0);
        app->posts()->toggleLike(post);   // like and unlike (or the other way round)
        app->posts()->toggleLike(post);
        QCOMPARE(reset.count(), 0);
        QVERIFY(changed.count() > 0);
        QCOMPARE(feed->get(0).value(QStringLiteral("id")).toInt(), post);
        QCOMPARE(feed->get(0).value(QStringLiteral("commentCount")).toInt(), before + 1);
        // A new post is inserted, not a reset.
        const int fresh = app->posts()->createPost(QStringLiteral("A new post in place"));
        QVERIFY(fresh > 0);
        QCOMPARE(reset.count(), 0);
        QCOMPARE(feed->get(0).value(QStringLiteral("id")).toInt(), fresh);
        QVERIFY(app->posts()->deletePost(fresh));
        QCOMPARE(reset.count(), 0);

        // Comments from someone the viewer blocked aren't counted.
        loginAs("employer1");
        QVERIFY(app->posts()->addComment(post, QStringLiteral("From employer1")) > 0);
        loginAs("worker2");
        feed->refresh();
        int row = -1;
        for (int i = 0; i < feed->rowCount(); ++i)
            if (feed->get(i).value(QStringLiteral("id")).toInt() == post) row = i;
        QVERIFY(row >= 0);
        const int withEmployer = feed->get(row).value(QStringLiteral("commentCount")).toInt();
        CommentsListModel comments;
        comments.setPostId(post);
        QCOMPARE(withEmployer, comments.rowCount());
        QVERIFY(app->safety()->block(userId("employer1@demo.cz")));
        feed->refresh();
        comments.refresh();
        QCOMPARE(feed->get(row).value(QStringLiteral("commentCount")).toInt(), withEmployer - 1);
        QCOMPARE(feed->get(row).value(QStringLiteral("commentCount")).toInt(), comments.rowCount());
        QVERIFY(app->safety()->unblock(userId("employer1@demo.cz")));
    }

    // Completing an hourly job recorded one hour's rate as the whole payment
    // (280 Kč for an ongoing 280 Kč/h job). The employer now enters the hours
    // worked, and the payment is rate x hours; a fixed price is paid as is.
    void hourlyJobIsPaidForTheHoursWorked()
    {
        const int appId = applyToNewJob("Hourly pay test");   // 300 Kč/h
        QVERIFY(appId > 0);
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        QSignalSpy failed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->markCompleted(appId);            // no hours
        app->applications()->markCompleted(appId, -1);
        app->applications()->markCompleted(appId, ApplicationsService::kMaxHoursWorked + 1);
        QCOMPARE(failed.count(), 3);
        QCOMPARE(appStatus(appId), QStringLiteral("in_progress"));
        app->applications()->markCompleted(appId, 3.5);
        QCOMPARE(appStatus(appId), QStringLiteral("completed"));
        QCOMPARE(scalar(QStringLiteral("SELECT CAST(amount AS INTEGER) FROM transactions WHERE application_id=%1")
                            .arg(appId)), 1050);
        QCOMPARE(scalar(QStringLiteral("SELECT CAST(hours * 10 AS INTEGER) FROM applications WHERE id=%1").arg(appId)), 35);

        // Fixed price: paid the price, no hours needed.
        const int fixedJob = app->jobs()->createJob({
            { "title", "Fixed pay test" }, { "description", "Test job" }, { "category", "Tutoring" },
            { "location", "Praha 2" }, { "paymentType", "fixed" }, { "payment", 900 },
            { "duration", "2 h" }, { "remote", false }, { "skills", "" }, { "minAge", 15 } });
        loginAs("worker1");
        QVERIFY(app->applications()->apply(fixedJob, "Fixed"));
        const int fixedApp = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1").arg(fixedJob));
        loginAs("employer1");
        app->applications()->acceptApplication(fixedApp);
        app->applications()->markInProgress(fixedApp);
        app->applications()->markCompleted(fixedApp);
        QCOMPARE(appStatus(fixedApp), QStringLiteral("completed"));
        QCOMPARE(scalar(QStringLiteral("SELECT CAST(amount AS INTEGER) FROM transactions WHERE application_id=%1")
                            .arg(fixedApp)), 900);
        QCOMPARE(scalar(QStringLiteral("SELECT hours IS NULL FROM applications WHERE id=%1").arg(fixedApp)), 1);
    }

    // A draft said "Posted ..." and, once published, kept its draft time as
    // its posting time (and sorted as older than it is).
    void publishingADraftCountsAsPostingIt()
    {
        loginAs("employer1");
        const int draft = app->jobs()->createJob({
            { "title", "Draft publish test" }, { "description", "Test job" }, { "category", "Tutoring" },
            { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 300 },
            { "duration", "2 h" }, { "remote", false }, { "skills", "" }, { "minAge", 15 }, { "status", "draft" } });
        QVERIFY(draft > 0);
        QSqlQuery back(Database::db());
        QVERIFY(back.exec(QStringLiteral("UPDATE jobs SET created_at = created_at - 86400 WHERE id = %1").arg(draft)));
        const int before = scalar(QStringLiteral("SELECT created_at FROM jobs WHERE id = %1").arg(draft));
        QVERIFY(app->jobs()->setJobStatus(draft, QStringLiteral("open")));
        const int published = scalar(QStringLiteral("SELECT created_at FROM jobs WHERE id = %1").arg(draft));
        QVERIFY(published >= before + 86400 - 5);
        // Closing and reopening doesn't move it again.
        QVERIFY(back.exec(QStringLiteral("UPDATE jobs SET created_at = created_at - 100 WHERE id = %1").arg(draft)));
        QVERIFY(app->jobs()->setJobStatus(draft, QStringLiteral("closed")));
        app->jobs()->updateJob(draft, { { "status", "open" } });
        QCOMPARE(scalar(QStringLiteral("SELECT created_at FROM jobs WHERE id = %1").arg(draft)), published - 100);
        // Publishing through Edit job does the same.
        QVERIFY(back.exec(QStringLiteral("UPDATE jobs SET status = 'draft', created_at = 1000 WHERE id = %1").arg(draft)));
        app->jobs()->updateJob(draft, { { "status", "open" } });
        QVERIFY(scalar(QStringLiteral("SELECT created_at FROM jobs WHERE id = %1").arg(draft)) > 1000);
    }

    // A published job (open or closed) never goes back to a draft, here as on
    // the server (hint no_back_to_draft), by its status or through Edit job.
    void aPublishedJobNeverGoesBackToDraft()
    {
        loginAs("employer1");
        const int job = app->jobs()->createJob({
            { "title", "No way back test" }, { "description", "Test job" }, { "category", "Tutoring" },
            { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 300 },
            { "duration", "2 h" }, { "remote", false }, { "skills", "" }, { "minAge", 15 } });
        QVERIFY(job > 0);
        const QString status = QStringLiteral("SELECT status FROM jobs WHERE id = %1").arg(job);
        auto statusNow = [&] { QSqlQuery q(Database::db()); q.exec(status); q.next(); return q.value(0).toString(); };
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QVERIFY(!app->jobs()->setJobStatus(job, QStringLiteral("draft")));
        QCOMPARE(statusNow(), QStringLiteral("open"));
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.at(0).at(0).toString(), SafetyService::refusalText(QStringLiteral("no_back_to_draft")));
        QVERIFY(app->jobs()->setJobStatus(job, QStringLiteral("closed")));
        QVERIFY(!app->jobs()->setJobStatus(job, QStringLiteral("draft")));
        QCOMPARE(statusNow(), QStringLiteral("closed"));
        app->jobs()->updateJob(job, { { "status", "draft" } });
        QCOMPARE(statusNow(), QStringLiteral("closed"));
        QCOMPARE(failed.count(), 3);
        // Closed and open again is fine.
        QVERIFY(app->jobs()->setJobStatus(job, QStringLiteral("open")));
    }

    // Every hint of the stage 1 safety contract has its own sentence, never the
    // general one; a hint the app doesn't know gives nothing (the caller then
    // shows its general sentence).
    void everyStage1HintHasItsOwnSentence()
    {
        const QStringList hints{ "restricted", "minor_reply_needed", "teen_reply_needed", "rate_limit", "minor_chat",
                                 "minor_private", "suspended", "unavailable", "no_back_to_draft", "reopen_limit",
                                 "profile_text_locked", "moderator_minor", "not_moderator",
                                 "moderator_year_missing" };
        QSet<QString> seen;
        for (const QString& h : hints) {
            const QString text = SafetyService::refusalText(h);
            QVERIFY2(!text.isEmpty(), qPrintable(h));
            QVERIFY2(!seen.contains(text), qPrintable(h));
            seen.insert(text);
        }
        QVERIFY(SafetyService::refusalText(QStringLiteral("something_from_later")).isEmpty());
        QVERIFY(SafetyService::refusalText(QString()).isEmpty());
        QCOMPARE(SafetyService::refusalText(QStringLiteral("minor_chat")),
                 QStringLiteral("You've started as many new chats with other young people as you can today. "
                                "Try again tomorrow."));
        QCOMPARE(SafetyService::refusalText(QStringLiteral("teen_reply_needed")),
                 QStringLiteral("You can send one message to someone under 18 you haven't talked to before. "
                                "Wait for their reply before you write again."));
        QCOMPARE(SafetyService::refusalText(QStringLiteral("unavailable")),
                 QStringLiteral("This person isn't available, so you can't start a chat with them."));
        QCOMPARE(SafetyService::refusalText(QStringLiteral("reopen_limit")),
                 QStringLiteral("You've applied again to this job twice already, so you can't apply again."));
        // The adults' sentence after a birth-year correction stays as it was.
        QVERIFY(SafetyService::refusalText(QStringLiteral("minor_reply_needed")).contains("write to you"));
    }

    // Post a job said only "Please fill in every required field." without
    // naming the field, and reported over-long fields one per click with
    // "under 120" although 120 was accepted.
    void jobFieldErrorsNameEachField()
    {
        loginAs("employer1");
        QVariantMap fields{ { "title", "" }, { "description", "" }, { "category", "Tutoring" },
                            { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 0 },
                            { "duration", "" } };
        QVariantMap errors = app->jobs()->fieldErrors(fields);
        QCOMPARE(QSet<QString>(errors.keyBegin(), errors.keyEnd()),
                 QSet<QString>({ "title", "description", "payment", "duration" }));
        QVERIFY(errors.value("duration").toString().contains("schedule", Qt::CaseInsensitive));
        // Only Schedule details missing: that one is named.
        fields = { { "title", QString(JobsService::kMaxTitleLength, 'x') }, { "description", "Fine" },
                   { "category", "Tutoring" }, { "location", "Praha 2" }, { "paymentType", "hourly" },
                   { "payment", 300 }, { "duration", "" } };
        errors = app->jobs()->fieldErrors(fields);
        QCOMPARE(errors.keys(), QStringList({ "duration" }));   // exactly 120 characters is fine
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        QCOMPARE(app->jobs()->createJob(fields), -1);
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.first().at(0).toString(), errors.value("duration").toString());
        // Both too long at once: both reported, with the right wording.
        fields.insert("duration", "2 h");
        fields.insert("title", QString(JobsService::kMaxTitleLength + 1, 'x'));
        fields.insert("description", QString(JobsService::kMaxDescriptionLength + 1, 'x'));
        errors = app->jobs()->fieldErrors(fields);
        QCOMPARE(errors.size(), 2);
        QVERIFY(errors.value("title").toString().contains("or fewer"));
        fields.insert("title", "Valid title");
        fields.insert("description", "Valid");
        QVERIFY(app->jobs()->fieldErrors(fields).isEmpty());
    }

    // Publishing (status open) or editing a job that isn't a draft meets the
    // listing rules (utils/ListingQuality, the server's listing_check): a real
    // title and description, a complete schedule, plausible pay. A draft saves
    // without them, and an edit is checked only for what it changes.
    void jobFieldErrorsFollowTheListingRules()
    {
        loginAs("employer1");
        const QString good = QStringLiteral(
            "Raking leaves and sweeping paths in a family garden in Letná on Saturday morning. We lend gloves "
            "and rakes; bring sturdy shoes and clothes that can get dirty. Suits anyone who likes being outside.");
        const QDate day = schedule::pragueToday().addDays(5);
        QVariantMap fields{ { "title", "Garden help in Letná" }, { "description", good }, { "category", "Gardening" },
                            { "location", "Praha 7" }, { "paymentType", "hourly" }, { "payment", 200 },
                            { "duration", "" }, { "scheduleKind", "once" },
                            { "startDate", day.toString(Qt::ISODate) }, { "startTime", "09:00" },
                            { "endTime", "12:00" }, { "status", "open" } };
        QVERIFY2(app->jobs()->fieldErrors(fields).isEmpty(), qPrintable(app->jobs()->fieldErrors(fields).keys().join(',')));

        QVariantMap bad = fields;
        bad.insert("title", "Pes");
        bad.insert("description", "Short.");
        bad.insert("payment", 100);
        bad.remove("startTime");
        bad.remove("endTime");
        QVariantMap errors = app->jobs()->fieldErrors(bad);
        QCOMPARE(QSet<QString>(errors.keyBegin(), errors.keyEnd()),
                 QSet<QString>({ "title", "description", "payment", "startTime" }));
        QVERIFY(errors.value("description").toString().contains("120 letters and digits"));
        QVERIFY(errors.value("payment").toString().contains("minimum wage"));
        QCOMPARE(errors.value("startTime").toString(), QStringLiteral("Add the start and end times."));
        // A draft saves without them.
        bad.insert("status", "draft");
        QVERIFY(!app->jobs()->fieldErrors(bad).contains("description"));
        // Over 48 hours a week for adults.
        QVariantMap weekly = fields;
        weekly.insert("scheduleKind", "weekly");
        weekly.insert("weekdays", QVariantList{ 1, 2, 3, 4, 5, 6 });
        weekly.insert("startTime", "08:00");
        weekly.insert("endTime", "17:00");
        weekly.insert("minAge", 18);
        QVERIFY(app->jobs()->fieldErrors(weekly).value("endTime").toString().contains("48 hours"));
        weekly.insert("endTime", "16:00");
        QVERIFY(app->jobs()->fieldErrors(weekly).isEmpty());

        // An open job with a short description saves other changes as it is.
        fields.insert("status", "draft");
        fields.insert("title", "Pes a kocka");
        fields.insert("description", "Kratce.");
        const int id = app->jobs()->createJob(fields);
        QVERIFY(id > 0);
        Database::exec(QStringLiteral("UPDATE jobs SET status = 'open' WHERE id = %1").arg(id));
        QVariantMap edit = fields;
        edit.remove("status");
        edit.insert("editJobId", id);
        edit.insert("minAge", 16);
        QVERIFY2(app->jobs()->fieldErrors(edit).isEmpty(), qPrintable(app->jobs()->fieldErrors(edit).keys().join(',')));
        edit.insert("description", "Jiny kratky popis.");
        QVERIFY(app->jobs()->fieldErrors(edit).contains("description"));
    }

    // A Schedule details text over 100 characters (or skills over 1000) was
    // accepted here, then refused by the server, which deleted the whole job.
    // The form now keeps to the server's limits.
    void jobFieldErrorsKeepTheServerLimits()
    {
        loginAs("employer1");
        QVariantMap fields{ { "title", "Weekend help" }, { "description", "Fine" }, { "category", "Tutoring" },
                            { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 300 },
                            { "duration", QString(JobsService::kMaxDurationLength, 'x') },
                            { "skills", QStringList{ QString(JobsService::kMaxSkillsLength, 's') } } };
        QVERIFY(app->jobs()->fieldErrors(fields).isEmpty());   // exactly at the limits is fine
        QCOMPARE(JobsService::kMaxDurationLength, 100);         // the server's jobs_duration_check
        QCOMPARE(JobsService::kMaxSkillsLength, 1000);          // and jobs_skills_check

        fields.insert("duration", "Every Monday and Wednesday afternoon from 15:00 to 18:00, plus every second "
                                  "Saturday morning from 9:00 to 12:00, flexible in summer");
        // Joined with ", " as stored: 500 + 2 + 500 characters.
        fields.insert("skills", QStringList{ QString(500, 'a'), QString(500, 'b') });
        QVariantMap errors = app->jobs()->fieldErrors(fields);
        QCOMPARE(QSet<QString>(errors.keyBegin(), errors.keyEnd()), QSet<QString>({ "duration", "skills" }));
        QVERIFY(errors.value("duration").toString().contains("100"));
        QVERIFY(errors.value("skills").toString().contains("1000"));

        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        fields.insert("status", "draft");
        QCOMPARE(app->jobs()->createJob(fields), -1);
        QCOMPARE(failed.count(), 1);
        fields.insert("duration", "2 h");
        fields.insert("skills", "patience");
        const int id = app->jobs()->createJob(fields);
        QVERIFY(id > 0);
        // An edit keeps to them too.
        QSignalSpy editFailed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(id, { { "duration", QString(JobsService::kMaxDurationLength + 1, 'x') } });
        QCOMPARE(editFailed.count(), 1);
        QCOMPARE(app->jobs()->jobById(id).value("duration").toString(), QStringLiteral("2 h"));
    }

    // Settings > Blocked users showed a private user's full name, and a
    // profile's rating and review count included reviews from people blocked
    // either way, which its review list leaves out ("1 review" over "No
    // reviews yet").
    void blockedListMasksAndProfileStatsMatchReviews()
    {
        const int worker1 = userId("worker1@demo.cz");
        const int worker2 = userId("worker2@demo.cz");
        const int employer2 = userId("employer2@demo.cz");
        loginAs("worker1");
        app->safety()->setPrivateProfile(true);
        loginAs("worker2");
        QVERIFY(app->safety()->block(worker1));
        bool seen = false;
        for (const QVariant& v : app->safety()->blockedUsers()) {
            const QVariantMap m = v.toMap();
            if (m.value("id").toInt() != worker1) continue;
            seen = true;
            QCOMPARE(m.value("name").toString(), QStringLiteral("Eva N."));
        }
        QVERIFY(seen);
        QVERIFY(app->safety()->unblock(worker1));
        loginAs("worker1");
        app->safety()->setPrivateProfile(false);

        // worker2's only demo review is from employer2.
        loginAs("worker2");
        ReviewsListModel reviews;
        reviews.setTargetUserId(worker2);
        reviews.refresh();
        QVariantMap stats = app->profiles()->publicProfile(worker2);
        QCOMPARE(stats.value("reviewCount").toInt(), reviews.rowCount());
        QVERIFY(stats.value("reviewCount").toInt() >= 1);
        QVERIFY(app->safety()->block(employer2));
        reviews.refresh();
        stats = app->profiles()->publicProfile(worker2);
        QCOMPARE(stats.value("reviewCount").toInt(), reviews.rowCount());
        if (reviews.rowCount() == 0) QCOMPARE(stats.value("rating").toDouble(), 0.0);
        QVERIFY(app->safety()->unblock(employer2));
    }

    // Report details over 1000 characters were cut short without a word.
    void reportDetailsOverTheLimitAreRefused()
    {
        loginAs("worker2");
        const int target = userId("employer1@demo.cz");
        QSignalSpy failed(app->safety(), &SafetyService::failed);
        QVERIFY(!app->safety()->report("user", target, "Something else",
                                       QString(SafetyService::kMaxReportDetails + 1, 'x')));
        QCOMPARE(failed.count(), 1);
        QVERIFY(!app->safety()->hasReported("user", target));
        QVERIFY(app->safety()->report("user", target, "Something else",
                                      QString(SafetyService::kMaxReportDetails, 'x')));
        QVERIFY(app->safety()->hasReported("user", target));
        QCOMPARE(scalar(QStringLiteral("SELECT length(reason) FROM reports WHERE target_kind='user' AND target_id=%1 "
                                       "AND reporter_id=%2").arg(target).arg(userId("worker2@demo.cz"))),
                 int(QStringLiteral("Something else: ").size()) + SafetyService::kMaxReportDetails);
    }

    // The sign-in page's demo list kept the seeded name after a demo user
    // renamed themselves, then signed in as someone else's name.
    void demoAccountListShowsCurrentNames()
    {
        auto nameOf = [this](const QString& key) {
            for (const QVariant& v : app->auth()->demoAccounts())
                if (v.toMap().value("key").toString() == key) return v.toMap().value("name").toString();
            return QString();
        };
        QCOMPARE(app->auth()->demoAccounts().size(), 4);
        loginAs("worker2");
        const QString before = nameOf("worker2");
        QVERIFY(!before.isEmpty());
        QVERIFY(app->auth()->updateProfile({ { "fullName", "Jakub Renamed" } }));
        QCOMPARE(nameOf("worker2"), QStringLiteral("Jakub Renamed"));
        QVERIFY(app->auth()->updateProfile({ { "fullName", before } }));
        QCOMPARE(nameOf("worker2"), before);
    }

    // Job search used SQLite LIKE: "_" and "%" were wildcards ("_" listed
    // every job) and only ASCII letters matched case-insensitively ("CAFÉ"
    // didn't find "Café").
    void jobSearchIsLiteralAndUnicodeCaseInsensitive()
    {
        loginAs("worker2");
        JobsListModel* jobs = app->allJobs();
        jobs->setSearchTerm(QStringLiteral("_"));
        QCOMPARE(visibleTitles(jobs).size(), 0);
        jobs->setSearchTerm(QStringLiteral("%"));
        QCOMPARE(visibleTitles(jobs).size(), 0);
        jobs->setSearchTerm(QString::fromUtf8("CAFÉ BARISTA"));
        const QStringList cafe = visibleTitles(jobs);
        QVERIFY(!cafe.isEmpty());
        QVERIFY(cafe.first().startsWith(QString::fromUtf8("Café barista")));
        jobs->setSearchTerm(QString::fromUtf8("café"));
        QVERIFY(visibleTitles(jobs).contains(cafe.first()));
        jobs->setSearchTerm(QString());
        QVERIFY(visibleTitles(jobs).size() > cafe.size());
    }
    // Searching a category's name ("Programming") found nothing unless the
    // word was also in the job's title, description or skills.
    void jobSearchFindsTheCategory()
    {
        loginAs("employer1");
        const int jobId = postJob(QStringLiteral("Web pro kavarnu"), 15, QStringLiteral("Programming"));
        QVERIFY(jobId > 0);
        loginAs("worker2");
        JobsListModel* jobs = app->allJobs();
        jobs->setSearchTerm(QStringLiteral("programming"));
        QVERIFY(visibleTitles(jobs).contains(QStringLiteral("Web pro kavarnu")));
        jobs->setSearchTerm(QStringLiteral("Gardening"));
        QVERIFY(!visibleTitles(jobs).contains(QStringLiteral("Web pro kavarnu")));
        jobs->setSearchTerm(QString());
    }
    // Employer ratings on job cards and Job details averaged every review,
    // also those from people the viewer blocked (or who blocked them), so a
    // job said "1.0 average from 0 reviews" while the profile said none.
    void employerRatingsSkipBlockedReviewers()
    {
        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        const int jobId = postJob("Rating across a block");
        QVERIFY(jobId > 0);
        // A 1-star review from worker1, so the unfiltered average differs.
        QVERIFY(Database::exec(QStringLiteral(
            "INSERT INTO reviews(job_id, reviewer_id, target_id, rating, comment, created_at) "
            "VALUES(%1, %2, %3, 1, 'Meh', %4)").arg(jobId).arg(worker1).arg(employer1).arg(Database::now()))
                    .lastError().type() == QSqlError::NoError);

        loginAs("worker2");
        QVERIFY(app->safety()->block(worker1));
        const double expected = app->profiles()->publicProfile(employer1).value("rating").toDouble();
        const double unfiltered = scalar(QStringLiteral(
            "SELECT CAST(AVG(rating) * 1000 AS INTEGER) FROM reviews WHERE target_id=%1").arg(employer1)) / 1000.0;
        QVERIFY(qAbs(expected - unfiltered) > 0.01);

        QCOMPARE(app->jobs()->jobById(jobId).value("employerRating").toDouble(), expected);
        QCOMPARE(app->jobs()->employerRating(employer1), expected);
        // Job detail's Employer reputation reads it from the reviews service.
        QCOMPARE(app->reviews()->averageRating(employer1), expected);
        auto ratingIn = [&](auto* model) {
            model->refresh();
            for (int i = 0; i < model->rowCount(); ++i)
                if (model->get(i).value("id").toInt() == jobId)
                    return model->get(i).value("employerRating").toDouble();
            return -1.0;
        };
        QCOMPARE(ratingIn(app->allJobs()), expected);
        // Recommended lists the newest 24 only; check it when the job is there.
        const double recommended = ratingIn(app->recommended());
        if (recommended >= 0) QCOMPARE(recommended, expected);
        app->saved()->toggle(jobId);
        QVERIFY(app->saved()->isSaved(jobId));
        QCOMPARE(ratingIn(app->savedJobs()), expected);
        app->saved()->toggle(jobId);

        loginAs("employer1");
        const double ownUnfiltered = app->profiles()->publicProfile(employer1).value("rating").toDouble();
        QCOMPARE(ratingIn(app->myPostedJobs()), ownUnfiltered);
        QCOMPARE(app->reviews()->averageRating(employer1), ownUnfiltered);

        loginAs("worker2");
        QVERIFY(app->safety()->unblock(worker1));
        QVERIFY(Database::exec(QStringLiteral("DELETE FROM reviews WHERE job_id=%1").arg(jobId))
                    .lastError().type() == QSqlError::NoError);
    }

    // The Posts count on a profile counted posts the viewer reported (hidden
    // from them in the list), so it said 3 over a list of 2.
    void profilePostCountMatchesTheVisiblePosts()
    {
        const int worker1 = userId("worker1@demo.cz");
        loginAs("worker1");
        const int first = app->posts()->createPost("Visible to everyone");
        const int second = app->posts()->createPost("Going to be reported");
        QVERIFY(first > 0 && second > 0);

        loginAs("employer2");
        FeedListModel list;
        list.setAuthorFilter(worker1);
        list.refresh();
        QCOMPARE(app->profiles()->publicProfile(worker1).value("postCount").toInt(), list.rowCount());
        QVERIFY(app->safety()->report("post", second, "Something else", {}));
        list.refresh();
        QCOMPARE(app->profiles()->publicProfile(worker1).value("postCount").toInt(), list.rowCount());

        loginAs("worker1");
        QVERIFY(app->posts()->deletePost(first));
        QVERIFY(app->posts()->deletePost(second));
    }

    // Find work's filters lived on one model shared by every account, so
    // the next person to sign in on the computer saw the last one's search
    // ("piano"), category and sort. A new account starts with none; editing
    // your own profile keeps them.
    void jobFiltersStartCleanForEachAccount()
    {
        loginAs("worker2");
        JobsListModel* jobs = app->allJobs();
        jobs->setSearchTerm(QStringLiteral("piano"));
        jobs->setCategory(QStringLiteral("Tutoring"));
        jobs->setLocation(QStringLiteral("Praha 1"));
        jobs->setRemoteOnly(true);
        jobs->setDurationKind(QStringLiteral("hours"));
        jobs->setExperienceLevel(QStringLiteral("none"));
        jobs->setPaymentType(QStringLiteral("hourly"));
        jobs->setMinPayment(100);
        jobs->setSortOrder(QStringLiteral("payHigh"));

        // Same account, new name: the filters stay.
        const QString name = app->session()->currentUserName();
        QVERIFY(app->auth()->updateProfile({ { QStringLiteral("fullName"), name + QStringLiteral(" Jr") } }));
        QCOMPARE(jobs->searchTerm(), QStringLiteral("piano"));
        QCOMPARE(jobs->sortOrder(), QStringLiteral("payHigh"));
        QVERIFY(app->auth()->updateProfile({ { QStringLiteral("fullName"), name } }));

        QSignalSpy filterChanged(jobs, &JobsListModel::filterChanged);
        loginAs("worker1");
        QVERIFY(filterChanged.count() > 0);
        QCOMPARE(jobs->searchTerm(), QString());
        QCOMPARE(jobs->category(), QString());
        QCOMPARE(jobs->location(), QString());
        QCOMPARE(jobs->remoteOnly(), false);
        QCOMPARE(jobs->durationKind(), QString());
        QCOMPARE(jobs->experienceLevel(), QString());
        QCOMPARE(jobs->paymentType(), QString());
        QCOMPARE(jobs->minPayment(), 0.0);
        QCOMPARE(jobs->sortOrder(), QStringLiteral("newest"));
        // And the list shows every open job again.
        const int all = jobs->rowCount();
        jobs->setSearchTerm(QStringLiteral("piano"));
        QVERIFY(jobs->rowCount() < all);
        // resetFilters() (Home's category list) clears the filters but keeps
        // the chosen sort.
        jobs->setSortOrder(QStringLiteral("payLow"));
        jobs->resetFilters();
        QCOMPARE(jobs->searchTerm(), QString());
        QCOMPARE(jobs->rowCount(), all);
        QCOMPARE(jobs->sortOrder(), QStringLiteral("payLow"));
        jobs->setSortOrder(QStringLiteral("newest"));
    }

    // Search ignores Czech accents the way it ignores case: "cafe" finds
    // "Café", "letna" finds "Letná". Job search also looks at who posted it.
    void searchIgnoresAccents()
    {
        loginAs("worker1");
        JobsListModel* jobs = app->allJobs();
        jobs->setSearchTerm(QStringLiteral("cafe barista"));
        const QStringList cafe = visibleTitles(jobs);
        QVERIFY(!cafe.isEmpty());
        QVERIFY(cafe.first().startsWith(QString::fromUtf8("Café barista")));
        jobs->setSearchTerm(QStringLiteral("LETNA"));
        QVERIFY(visibleTitles(jobs).contains(QString::fromUtf8("Dog walking in Letná park")));
        // Accents typed where the text has none still match too.
        jobs->setSearchTerm(QString::fromUtf8("Dóg wálking"));
        QVERIFY(visibleTitles(jobs).contains(QString::fromUtf8("Dog walking in Letná park")));
        // Employer name.
        jobs->setSearchTerm(QStringLiteral("cafe novak"));
        const QStringList byEmployer = visibleTitles(jobs);
        QVERIFY(byEmployer.size() > 1);
        for (int i = 0; i < jobs->rowCount(); ++i)
            QCOMPARE(jobs->get(i).value(QStringLiteral("employerName")).toString(), QString::fromUtf8("Café Novák"));
        jobs->setSearchTerm(QString());

        ConversationsListModel* convs = app->conversations();
        convs->refresh();
        convs->setSearchTerm(QStringLiteral("letna"));
        QVERIFY(convs->rowCount() > 0);
        convs->setSearchTerm(QStringLiteral("cafe novak"));
        QVERIFY(convs->rowCount() > 0);
        QCOMPARE(convs->get(0).value(QStringLiteral("otherUserName")).toString(), QString::fromUtf8("Café Novák"));
        convs->setSearchTerm(QString());
    }

    // Initials take whole letters: a name starting with an emoji showed half
    // of it ("�") on every avatar.
    void initialsUseWholeLetters()
    {
        QCOMPARE(fmt::initials(QString::fromUtf8("😀 Eva Nováková")), QStringLiteral("EN"));
        QCOMPARE(fmt::initials(QString::fromUtf8("😀 Eva Nováková"), 1), QStringLiteral("E"));
        QCOMPARE(fmt::initials(QString::fromUtf8("žofie čermáková")), QString::fromUtf8("ŽČ"));
        QCOMPARE(fmt::initials(QStringLiteral("Prague Language School")), QStringLiteral("PL"));
        QCOMPARE(fmt::initials(QString::fromUtf8("Eva😀 Nov")), QStringLiteral("EN"));
        // Nothing but symbols: the first whole one.
        QCOMPARE(fmt::initials(QString::fromUtf8("😀😀")), QString::fromUtf8("😀"));
        QCOMPARE(fmt::initials(QString::fromUtf8("👍🏽")), QString::fromUtf8("👍🏽"));
        QCOMPARE(fmt::initials(QStringLiteral("  ")), QStringLiteral("?"));
        // A private name shortened to its first letter keeps it whole.
        QCOMPARE(SafetyService::maskedName(QString::fromUtf8("Eva 😀Nováková")), QString::fromUtf8("Eva 😀."));
        QVERIFY(SafetyService::maskedName(QString::fromUtf8("Eva 😀Nováková")).isValidUtf16());
    }

    // A notification preview cut inside an emoji turned the emoji and the
    // "…" into a different emoji (a bird) once stored.
    void notificationPreviewsCutWholeCharacters()
    {
        const int employer1 = userId("employer1@demo.cz");
        const int worker1 = userId("worker1@demo.cz");
        auto lastBody = [](int user, const QString& kind) {
            QSqlQuery q = Database::prepared(QStringLiteral(
                "SELECT body FROM notifications WHERE user_id=:u AND kind=:k ORDER BY id DESC LIMIT 1"));
            q.bindValue(QStringLiteral(":u"), user);
            q.bindValue(QStringLiteral(":k"), kind);
            return q.exec() && q.next() ? q.value(0).toString() : QString();
        };
        loginAs("worker1");
        const int conv = app->messaging()->openConversation(employer1);
        QVERIFY(conv > 0);
        const QString text = QString(118, QLatin1Char('a')) + QString::fromUtf8("😀 end");
        QVERIFY(app->messaging()->sendMessage(conv, text));
        const QString body = lastBody(employer1, QStringLiteral("message"));
        QVERIFY(body.isValidUtf16());
        QVERIFY(body.size() <= 120);
        QVERIFY(body.endsWith(QChar(0x2026)));
        QVERIFY(body.startsWith(QString(118, QLatin1Char('a'))));
        QVERIFY(!body.contains(QString::fromUtf8("🐦")));
        // A short message is kept as it is.
        QVERIFY(app->messaging()->sendMessage(conv, QString::fromUtf8("Hi 😀")));
        QCOMPARE(lastBody(employer1, QStringLiteral("message")), QString::fromUtf8("Hi 😀"));

        // Comments on a post: the same cut, with the same "…".
        const int post = app->posts()->createPost(QStringLiteral("A post to comment on"));
        QVERIFY(post > 0);
        loginAs("worker2");
        const QString comment = QString(79, QLatin1Char('b')) + QString::fromUtf8("👍 nice");
        QVERIFY(app->posts()->addComment(post, comment) > 0);
        const QString cbody = lastBody(worker1, QStringLiteral("comment"));
        QVERIFY(cbody.isValidUtf16());
        QVERIFY(cbody.endsWith(QChar(0x2026)));
        QVERIFY(cbody.contains(QString(79, QLatin1Char('b'))));
    }

    // Edit profile counted "Maths" and "maths" as two skills and refused 16
    // entries that save as 15. It now counts what will be saved.
    void duplicateSkillsCountOnce()
    {
        loginAs("worker1");
        const QString text = QStringLiteral("maths, english, tutoring, piano, guitar, chess, python, html, css, "
                                            "dogs, cats, gardening, photo, events, coffee, Maths");
        QCOMPARE(app->auth()->distinctSkills(text).size(), 15);
        QCOMPARE(app->auth()->distinctSkills(QStringLiteral(" Maths, maths ,MATHS,, ")),
                 QStringList{ QStringLiteral("Maths") });
        QVERIFY(app->auth()->updateProfile({ { QStringLiteral("skills"), text } }));
        QCOMPARE(app->auth()->profile().value(QStringLiteral("skills")).toString().split(QLatin1Char(',')).size(), 15);
    }

    // Switching account with a conversation open on screen marked it read
    // for the account switched to: its messages and "New message"
    // notifications were read before that person saw them.
    void switchingAccountLeavesTheOpenConversationUnread()
    {
        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        const int conv = app->messaging()->openConversation(worker1, 0);
        QVERIFY(conv > 0);
        app->conversations()->setOpenId(conv);
        QVERIFY(Database::exec(QStringLiteral(
            "INSERT INTO messages(conversation_id, sender_id, body, read, created_at) "
            "VALUES(%1, %2, 'Are you free tomorrow?', 0, %3)").arg(conv).arg(employer1).arg(Database::now()))
                    .lastError().type() == QSqlError::NoError);
        QVERIFY(Database::exec(QStringLiteral(
            "INSERT INTO notifications(user_id, kind, title, body, link_id, read, created_at) "
            "VALUES(%1, 'message', 'New message', 'Are you free tomorrow?', %2, 0, %3)")
                    .arg(worker1).arg(conv).arg(Database::now()))
                    .lastError().type() == QSqlError::NoError);
        auto unreadFromEmployer = [&] {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id=%1 "
                                         "AND sender_id=%2 AND read=0").arg(conv).arg(employer1));
        };
        auto unreadNotifications = [&] {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 "
                                         "AND kind='message' AND link_id=%2 AND read=0").arg(worker1).arg(conv));
        };
        QCOMPARE(unreadFromEmployer(), 1);

        loginAs("worker1");
        QCOMPARE(app->conversations()->openId(), 0);
        QCOMPARE(unreadFromEmployer(), 1);
        QCOMPARE(unreadNotifications(), 1);

        // Someone outside the conversation can't mark it read either.
        loginAs("worker2");
        app->messaging()->markRead(conv);
        QCOMPARE(unreadFromEmployer(), 1);

        loginAs("worker1");
        app->messaging()->markRead(conv);
        QCOMPARE(unreadFromEmployer(), 0);
        QCOMPARE(unreadNotifications(), 0);
    }

    // Raising a job's minimum age left younger applicants waiting, and the
    // employer could still accept them (apply() refuses them).
    void raisingTheAgeLimitClosesYoungerApplications()
    {
        const int worker2 = userId("worker2@demo.cz");
        // Under 18 whatever the year (ages count from the birth year alone).
        QVERIFY(Database::exec(QStringLiteral("UPDATE profiles SET birth_year=%1 WHERE user_id=%2")
                                   .arg(QDate::currentDate().year() - 17).arg(worker2))
                    .lastError().type() == QSqlError::NoError);
        QVERIFY(SafetyService::ageOf(worker2) < 18);
        QVERIFY(SafetyService::ageOf(userId("worker1@demo.cz")) >= 18);
        int jobId = 0;
        const int olderApp = applyToNewJob("Age limit raised later", &jobId);
        QVERIFY(olderApp > 0);
        loginAs("worker2");
        QVERIFY(app->applications()->apply(jobId, "Me too"));
        const int youngerApp = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2")
                                          .arg(jobId).arg(worker2));

        loginAs("employer1");
        QCOMPARE(app->jobs()->editWarnings(jobId, { { "minAge", 18 } }).value("underAge").toInt(), 1);
        QCOMPARE(app->jobs()->editWarnings(jobId, { { "minAge", 15 } }).value("underAge").toInt(), 0);
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(jobId, { { "minAge", 18 } });
        QCOMPARE(failed.count(), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT min_age FROM jobs WHERE id=%1").arg(jobId)), 18);
        QCOMPARE(appStatus(youngerApp), QStringLiteral("rejected"));
        QCOMPARE(appStatus(olderApp), QStringLiteral("pending"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                       "AND body LIKE '%18 or over%'").arg(worker2).arg(jobId)), 1);

        // Accepting someone under the limit is refused, however the row got there.
        QVERIFY(Database::exec(QStringLiteral("UPDATE applications SET status='pending' WHERE id=%1").arg(youngerApp))
                    .lastError().type() == QSqlError::NoError);
        QSignalSpy appFailed(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->acceptApplication(youngerApp);
        QCOMPARE(appFailed.count(), 1);
        QVERIFY(appFailed.first().at(0).toString().contains(QStringLiteral("18")));
        QCOMPARE(appStatus(youngerApp), QStringLiteral("pending"));
        app->applications()->acceptApplication(olderApp);
        QCOMPARE(appStatus(olderApp), QStringLiteral("accepted"));
    }

    // Editing the pay after accepting someone changed what completion
    // recorded, and nobody was told.
    void payCanOnlyRiseOnceSomeoneIsAccepted()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Pay locked after accepting", &jobId);   // 300 Kč/h
        QVERIFY(appId > 0);
        const int worker = app->session()->currentUserId();
        loginAs("employer1");
        // A pending applicant is told about any pay change.
        app->jobs()->updateJob(jobId, { { "payment", 250 } });
        QCOMPARE(scalar(QStringLiteral("SELECT CAST(payment AS INTEGER) FROM jobs WHERE id=%1").arg(jobId)), 250);
        auto payNotes = [&] {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                         "AND title='Pay changed'").arg(worker).arg(jobId));
        };
        QCOMPARE(payNotes(), 1);

        app->applications()->acceptApplication(appId);
        QVERIFY(app->jobs()->editWarnings(jobId, {}).value("payLocked").toBool());
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(jobId, { { "payment", 1 } });
        app->jobs()->updateJob(jobId, { { "paymentType", "fixed" }, { "payment", 250 } });
        QCOMPARE(failed.count(), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT CAST(payment AS INTEGER) FROM jobs WHERE id=%1").arg(jobId)), 250);
        QCOMPARE(scalar(QStringLiteral("SELECT payment_type='hourly' FROM jobs WHERE id=%1").arg(jobId)), 1);
        // Saving the form unchanged, or other fields, still works.
        app->jobs()->updateJob(jobId, { { "payment", 250 }, { "paymentType", "hourly" }, { "title", "Pay locked (edited)" } });
        QCOMPARE(failed.count(), 2);
        QCOMPARE(payNotes(), 1);
        // A raise goes through, and the worker hears about it: the same day,
        // in the day's "Pay changed", which now says the new pay (one a day,
        // as on the server: 20261227000000_safety_highs.sql).
        app->jobs()->updateJob(jobId, { { "payment", 320 } });
        QCOMPARE(failed.count(), 2);
        QCOMPARE(payNotes(), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                       "AND title='Pay changed' AND body LIKE '%320%'").arg(worker).arg(jobId)), 1);
        app->applications()->markInProgress(appId);
        app->jobs()->updateJob(jobId, { { "payment", 2 } });
        QCOMPARE(failed.count(), 3);
        app->applications()->markCompleted(appId, 2);
        QCOMPARE(scalar(QStringLiteral("SELECT CAST(amount AS INTEGER) FROM transactions WHERE application_id=%1")
                            .arg(appId)), 640);
    }

    // Closing a job left its pending applicants waiting with no word.
    void closingAJobTellsPendingApplicants()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Job closed while pending", &jobId);
        QVERIFY(appId > 0);
        const int worker = app->session()->currentUserId();
        loginAs("employer1");
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));
        QCOMPARE(appStatus(appId), QStringLiteral("pending"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                       "AND kind='job_closed'").arg(worker).arg(jobId)), 1);
        // Reopening is quiet.
        QVERIFY(app->jobs()->setJobStatus(jobId, "open"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2")
                            .arg(worker).arg(jobId)), 1);
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));

        // The worker's list says the job is closed.
        loginAs("worker1");
        ApplicationsListModel mine(ApplicationsListModel::Mine, app->session(), app->applications());
        mine.refresh();
        bool found = false;
        for (int i = 0; i < mine.rowCount(); ++i) {
            const QVariantMap row = mine.get(i);
            if (row.value("id").toInt() != appId) continue;
            found = true;
            QCOMPARE(row.value("jobStatus").toString(), QStringLiteral("closed"));
        }
        QVERIFY(found);
    }

    // Declining someone already accepted said "was not accepted".
    void decliningAnAcceptedWorkerSaysThePlaceWasCancelled()
    {
        const int appId = applyToNewJob("Accepted then declined");
        QVERIFY(appId > 0);
        const int worker = app->session()->currentUserId();
        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        app->applications()->rejectApplication(appId);
        QCOMPARE(appStatus(appId), QStringLiteral("rejected"));
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT title, body FROM notifications WHERE user_id=:u ORDER BY id DESC LIMIT 1"));
        q.bindValue(QStringLiteral(":u"), worker);
        QVERIFY(q.exec() && q.next());
        QVERIFY(!q.value(1).toString().contains(QStringLiteral("not accepted")));
        QVERIFY(q.value(1).toString().contains(QStringLiteral("cancelled")));
        QCOMPARE(q.value(0).toString(), QStringLiteral("Place cancelled"));
    }

    // Raising the minimum age above the only accepted worker's age closes
    // their place, yet the same save still refused a pay cut "because you've
    // accepted someone", and the worker was told their application closed.
    void raisingTheAgeOverTheAcceptedWorkerUnlocksThePay()
    {
        const int worker2 = userId("worker2@demo.cz");
        QVERIFY(Database::exec(QStringLiteral("UPDATE profiles SET birth_year=%1 WHERE user_id=%2")
                                   .arg(QDate::currentDate().year() - 17).arg(worker2))
                    .lastError().type() == QSqlError::NoError);
        loginAs("employer1");
        const int jobId = postJob("Young worker accepted, then 18+");   // 300 Kč/h, 15+
        loginAs("worker2");
        QVERIFY(app->applications()->apply(jobId, "Me"));
        const int youngApp = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2")
                                        .arg(jobId).arg(worker2));
        loginAs("employer1");
        app->applications()->acceptApplication(youngApp);
        QCOMPARE(appStatus(youngApp), QStringLiteral("accepted"));

        // Staying 15+, the pay is locked; at 18+ the only accepted worker goes.
        QVERIFY(app->jobs()->editWarnings(jobId, { { "minAge", 15 } }).value("payLocked").toBool());
        const QVariantMap at18 = app->jobs()->editWarnings(jobId, { { "minAge", 18 } });
        QCOMPARE(at18.value("underAge").toInt(), 1);
        QVERIFY(!at18.value("payLocked").toBool());

        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(jobId, { { "minAge", 18 }, { "paymentType", "fixed" }, { "payment", 200 } });
        QCOMPARE(failed.count(), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT payment_type='fixed' AND CAST(payment AS INTEGER)=200 "
                                       "FROM jobs WHERE id=%1").arg(jobId)), 1);
        QCOMPARE(appStatus(youngApp), QStringLiteral("rejected"));

        // They had been told "Accepted": now their place was cancelled, and why.
        QSqlQuery q = Database::prepared(QStringLiteral(
            "SELECT title, body FROM notifications WHERE user_id=:u AND link_id=:j ORDER BY id DESC LIMIT 1"));
        q.bindValue(QStringLiteral(":u"), worker2);
        q.bindValue(QStringLiteral(":j"), jobId);
        QVERIFY(q.exec() && q.next());
        QCOMPARE(q.value(0).toString(), QStringLiteral("Place cancelled"));
        QCOMPARE(q.value(1).toString(),
                 QStringLiteral("\"Young worker accepted, then 18+\" is now only open to people aged 18 or over, "
                                "so your place was cancelled."));
        // Only the closing note: no "Pay changed" for someone who's gone.
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                       "AND title='Pay changed'").arg(worker2).arg(jobId)), 0);

        // An accepted worker old enough to stay still locks the pay.
        const int job2 = postJob("Two accepted, then 18+");
        loginAs("worker2");
        QVERIFY(app->applications()->apply(job2, "Me"));
        loginAs("worker1");
        QVERIFY(app->applications()->apply(job2, "Me too"));
        loginAs("employer1");
        for (const int w : { worker2, userId("worker1@demo.cz") })
            app->applications()->acceptApplication(scalar(QStringLiteral(
                "SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2").arg(job2).arg(w)));
        QVERIFY(app->jobs()->editWarnings(job2, { { "minAge", 18 } }).value("payLocked").toBool());
        app->jobs()->updateJob(job2, { { "minAge", 18 }, { "payment", 200 } });
        QCOMPARE(failed.count(), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT min_age FROM jobs WHERE id=%1").arg(job2)), 15);
    }

    // Deleting a job failed when the worker also had a general conversation
    // with the employer (its job conversation lost its job and collided with
    // the general one).
    void deletingAJobWithASecondConversationWorks()
    {
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        const int jobId = postJob("Job with two conversations");
        loginAs("worker1");
        const int jobConv = app->messaging()->openConversation(employer1, jobId);
        const int generalConv = app->messaging()->openConversation(employer1, 0);
        QVERIFY(jobConv > 0 && generalConv > 0 && jobConv != generalConv);
        QVERIFY(app->messaging()->sendMessage(jobConv, "About the job"));
        QVERIFY(app->messaging()->sendMessage(generalConv, "Hello"));
        loginAs("employer1");
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->deleteJob(jobId);
        QCOMPARE(failed.count(), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(jobId)), 0);
        // As on the server (20261227000000_safety_highs.sql), the job's
        // conversation stays, messages and all, as a chat about a deleted
        // job; the general one is still their general chat.
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1 AND job_id IS NULL "
                                       "AND former_job_id = 'local:%2'").arg(jobConv).arg(jobId)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id=%1").arg(jobConv)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1 AND former_job_id IS NULL")
                            .arg(generalConv)), 1);
        loginAs("worker1");
        QCOMPARE(app->messaging()->openConversation(employer1, 0), generalConv);
        QVERIFY(app->messaging()->sendMessage(jobConv, "Still here"));
        // The list says what it was about.
        ConversationsListModel* convs = app->conversations();
        convs->refresh();
        QCOMPARE(convs->getById(jobConv).value(QStringLiteral("jobTitle")).toString(),
                 QStringLiteral("a job that was deleted"));
        QCOMPARE(convs->getById(generalConv).value(QStringLiteral("jobTitle")).toString(), QString());
    }

    // Deleting a job deleted every conversation about it, with its messages.
    // The server keeps such a chat: as the pair's general chat when they have
    // none, otherwise as a chat about a deleted job (it once deleted that
    // one, and a reported message with it).
    void deletedJobKeepsItsChat()
    {
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        const int job1 = postJob("Job whose chat stays");
        const int job2 = postJob("Second job, same worker");
        loginAs("worker1");
        const int conv1 = app->messaging()->openConversation(employer1, job1);
        const int conv2 = app->messaging()->openConversation(employer1, job2);
        QVERIFY(conv1 > 0 && conv2 > 0 && conv1 != conv2);
        QVERIFY(app->messaging()->sendMessage(conv1, "About the first job"));
        QVERIFY(app->messaging()->sendMessage(conv2, "About the second job"));
        // Make sure worker1 has no general chat with employer1 yet.
        Database::exec(QStringLiteral("DELETE FROM conversations WHERE job_id IS NULL AND "
                                      "((user_a=%1 AND user_b=%2) OR (user_a=%2 AND user_b=%1))")
                           .arg(employer1).arg(app->session()->currentUserId()));
        loginAs("employer1");
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->deleteJob(job1);
        QCOMPARE(failed.count(), 0);
        // No general chat between them: the job's chat stays, as a general one.
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1 AND job_id IS NULL").arg(conv1)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id=%1").arg(conv1)), 1);
        // Now there is one: the second job's chat stays too, about a deleted job.
        app->jobs()->deleteJob(job2);
        QCOMPARE(failed.count(), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(job2)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1 AND job_id IS NULL "
                                       "AND former_job_id IS NOT NULL").arg(conv2)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id=%1").arg(conv2)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1 AND former_job_id IS NULL")
                            .arg(conv1)), 1);
    }

    // The Home payments chart wrote each bar in full ("999 991 000,01 Kč"),
    // far wider than its bar, so neighbouring amounts ran into each other.
    // Bars use a short form that keeps to a few characters.
    void barAmountsUseAShortMoneyFormat()
    {
        const QString nnbsp(QChar(0x202F));
        const struct { double amount; const char* text; } cases[] = {
            { 0, "0 Kč" }, { 850, "850 Kč" }, { 2000, "2#000 Kč" }, { 9999.4, "9#999 Kč" },
            { 12500, "12,5 tis. Kč" }, { 250000, "250 tis. Kč" }, { 99949, "99,9 tis. Kč" }, { 999400, "999 tis. Kč" },
            { 999999, "1 mil. Kč" }, { 1500000, "1,5 mil. Kč" }, { 999991000.01, "1 mld. Kč" },
            { 989000000, "989 mil. Kč" }, { 2400000000.0, "2,4 mld. Kč" },
        };
        for (const auto& c : cases)
            QCOMPARE(fmt::moneyShort(c.amount), QString::fromUtf8(c.text).replace(QLatin1Char('#'), nnbsp).replace(QLatin1Char(' '), nnbsp));
        // Never longer than a dozen or so characters, however large.
        QVERIFY(fmt::moneyShort(999999999999.0).size() <= 14);
    }

    // Online, a worker who messaged about a job without applying stops seeing
    // it on the server once it closes, is hidden after reports or goes above
    // their age. The sync's reconcile then deleted the job here, and the
    // job's chat went with it (the server still has it, and it isn't pulled
    // again). The chat stays, and so does the job, hidden from Find work.
    void reconcilingAwayAMessagedJobKeepsTheChat()
    {
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        const int messaged = postJob("Reconcile messaged job");
        const int untouched = postJob("Reconcile untouched job");
        loginAs("worker1");
        const int conv = app->messaging()->openConversation(employer1, messaged);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, "Is this still on?"));
        QVERIFY(!Database::exec(QStringLiteral("UPDATE jobs SET remote_id = 'test-' || id WHERE id IN (%1, %2)")
                                   .arg(messaged).arg(untouched)).lastError().isValid());
        QVERIFY(visibleTitles(app->allJobs()).contains(QStringLiteral("Reconcile messaged job")));

        SupabaseClient client(QUrl(QStringLiteral("http://127.0.0.1:9")), QStringLiteral("anon"));
        SyncEngine engine(&client);
        engine.setLocalUserId(app->session()->currentUserId());
        QVERIFY(engine.reconcileLocal(QStringLiteral("jobs"), {}));   // the server returns neither job

        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(untouched)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(messaged)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1").arg(conv)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id=%1").arg(conv)), 1);
        // Out of the worker's view on the server, so out of it here too.
        QVERIFY(!visibleTitles(app->allJobs()).contains(QStringLiteral("Reconcile messaged job")));
        QVERIFY(app->jobs()->jobById(messaged).value("unavailable").toBool());
        // A second reconcile changes nothing more.
        QVERIFY(!engine.reconcileLocal(QStringLiteral("jobs"), {}));

        // The employer's own job, which the server still returns, is never
        // hidden by this ...
        loginAs("employer1");
        SyncEngine own(&client);
        own.setLocalUserId(app->session()->currentUserId());
        QVERIFY(!Database::exec(QStringLiteral("UPDATE jobs SET hidden = 0 WHERE id=%1").arg(messaged)).lastError().isValid());
        QVERIFY(!own.reconcileLocal(QStringLiteral("jobs"), { QStringLiteral("test-%1").arg(messaged) }));
        QCOMPARE(scalar(QStringLiteral("SELECT hidden FROM jobs WHERE id=%1").arg(messaged)), 0);
        // ... and once it is gone from the server (deleted on another device),
        // the chat about it doesn't keep it: the job goes, and the chat stays
        // as a chat about a deleted job (the two have a general chat), as on
        // the server (20261227000000_safety_highs.sql).
        QVERIFY(own.reconcileLocal(QStringLiteral("jobs"), {}));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(messaged)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM conversations WHERE id=%1 AND job_id IS NULL "
                                       "AND former_job_id = 'test-%2'").arg(conv).arg(messaged)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM messages WHERE conversation_id=%1").arg(conv)), 1);
    }

    // Someone else's profile synced before the server hid it (someone who may
    // be under 18 and has nothing to do with this account, or has blocked
    // it: 20261228000100_profile_visibility.sql) stayed here in full. The
    // profiles reconcile puts it back to the placeholder, keeping the row;
    // an account signed in on this computer keeps its own.
    void reconcilingProfilesBlanksOnesTheServerNoLongerShows()
    {
        loginAs("worker1");
        const int me = app->session()->currentUserId();
        QVERIFY(!Database::exec(QStringLiteral(
            "INSERT INTO users(email, full_name, password_hash, role, avatar_color, created_at, remote_id) "
            "VALUES('test-kid@users.gigvanta.invalid', 'Ema S.', '!', 'worker', '#4F7CAC', 0, 'test-kid')"))
                     .lastError().isValid());
        const int kid = scalar(QStringLiteral("SELECT id FROM users WHERE remote_id = 'test-kid'"));
        QVERIFY(!Database::exec(QStringLiteral(
            "INSERT OR REPLACE INTO profiles(user_id, bio, location, skills, experience) "
            "VALUES(%1, 'moje skola', 'Brno', 'doucovani', '1 rok')").arg(kid)).lastError().isValid());
        const int other = userId("worker2@demo.cz");   // an account of this computer
        QVERIFY(!Database::exec(QStringLiteral("UPDATE users SET remote_id = 'test-local' WHERE id = %1").arg(other))
                     .lastError().isValid());
        QVERIFY(!Database::exec(QStringLiteral("UPDATE users SET remote_id = 'test-me' WHERE id = %1").arg(me))
                     .lastError().isValid());
        const int localNames = scalar(QStringLiteral(
            "SELECT COUNT(*) FROM users WHERE id IN (%1, %2) AND full_name <> 'Gigvanta user'").arg(me).arg(other));

        SupabaseClient client(QUrl(QStringLiteral("http://127.0.0.1:9")), QStringLiteral("anon"));
        SyncEngine engine(&client);
        engine.setLocalUserId(me);
        // Still shown: nothing changes, and nothing is fetched.
        QVERIFY(!engine.reconcileLocal(QStringLiteral("profiles"), { QStringLiteral("test-kid") }));
        QVERIFY(engine.placeholdersShown({ QStringLiteral("test-kid") }).isEmpty());
        // Gone from the server's answer: the placeholder, the row kept.
        QVERIFY(engine.reconcileLocal(QStringLiteral("profiles"), {}));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM users WHERE id = %1 AND full_name = 'Gigvanta user'")
                            .arg(kid)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM profiles WHERE user_id = %1 AND bio = '' AND location = '' "
                                       "AND skills = '' AND experience = ''").arg(kid)), 1);
        QCOMPARE(scalar(QStringLiteral(
            "SELECT COUNT(*) FROM users WHERE id IN (%1, %2) AND full_name <> 'Gigvanta user'").arg(me).arg(other)),
                 localNames);
        QVERIFY(!engine.reconcileLocal(QStringLiteral("profiles"), {}));
        // Shown again: it is fetched by id.
        QCOMPARE(engine.placeholdersShown({ QStringLiteral("test-kid") }), QStringList{ QStringLiteral("test-kid") });
        QVERIFY(engine.placeholdersShown({}).isEmpty());
    }

    // The text of a message the server refused was kept in memory by
    // "<local user id>:<conversation id>". Local ids repeat in every copy
    // (each online account is user 1 in its own copy, as demo Eva is in
    // the demo data), so another account opening its conversation 1 found
    // the first account's text in its message box, ready to send.
    void refusedMessageTextStaysWithItsAccount()
    {
        loginAs("worker1");
        const int me = app->session()->currentUserId();
        const QString name = app->session()->currentUserName();
        const QString email = app->session()->currentUserEmail();

        // Another account's copy opens, with the same local ids.
        app->messaging()->keepUnsent(1, QStringLiteral("my home address is Vinohradska 12"));
        app->switchDatabase(QStringLiteral("tst-other-account.db"), false);
        app->session()->setCurrentUser(me, name, email, QStringLiteral("worker"));
        QCOMPARE(app->messaging()->takeUnsent(1), QString());

        // Back in the demo copy: signing out forgets it too (a shared computer).
        app->switchDatabase(QString::fromLatin1(Database::kDemoFile), false);
        loginAs("worker1");
        app->messaging()->keepUnsent(1, QStringLiteral("kept until sign-out"));
        QCOMPARE(app->messaging()->takeUnsent(1), QStringLiteral("kept until sign-out"));
        app->messaging()->keepUnsent(1, QStringLiteral("kept until sign-out"));
        loginAs("worker1");   // signs out first
        QCOMPARE(app->messaging()->takeUnsent(1), QString());
    }

    void longJobListsArePagedAndKeptWhenUnchanged()
    {
        // A page builds rows for the first page of a long list only (a card
        // per job froze the window with a few hundred), a new search starts
        // again from one page, and a refresh that changes nothing keeps the
        // rows instead of resetting the list.
        loginAs("worker1");
        auto* jobs = app->allJobs();
        Database::exec(QStringLiteral(
            "WITH RECURSIVE n(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM n WHERE v < 50) "
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, "
            "                 duration, status, created_at) "
            "SELECT %1, 'Paging test job ' || v, 'A job in a long list.', 'Gardening', 'Praha', 'hourly', "
            "       150, 'Two hours', 'open', 1000 + v FROM n").arg(userId(QStringLiteral("employer2@demo.cz"))));
        jobs->setProperty("searchTerm", QStringLiteral("Paging test"));
        QCOMPARE(jobs->rowCount(), 50);   // the model holds every match
        QCOMPARE(jobs->shownLimit(), JobsListModel::kPageSize);

        FirstRowsModel shown;
        shown.setSource(jobs);
        shown.setLimit(jobs->shownLimit());
        QCOMPARE(shown.rowCount(), JobsListModel::kPageSize);
        QCOMPARE(shown.data(shown.index(0), JobsListModel::TitleRole), jobs->get(0).value("title"));

        QSignalSpy inserted(&shown, &QAbstractItemModel::rowsInserted);
        jobs->showMore();
        shown.setLimit(jobs->shownLimit());
        QCOMPARE(shown.rowCount(), 2 * JobsListModel::kPageSize);
        QCOMPARE(inserted.count(), 1);   // added below, the first page kept

        QSignalSpy reset(jobs, &QAbstractItemModel::modelReset);
        jobs->refresh();
        QCOMPARE(reset.count(), 0);
        QCOMPARE(jobs->shownLimit(), 2 * JobsListModel::kPageSize);   // a refresh keeps what's listed

        jobs->setProperty("searchTerm", QStringLiteral("Paging test job 1"));
        QCOMPARE(jobs->shownLimit(), JobsListModel::kPageSize);
        QCOMPARE(reset.count(), 1);

        jobs->setProperty("searchTerm", QString());
        QVERIFY(jobs->countByCategory().value(QStringLiteral("Gardening")).toInt() >= 50);

        // Ages ("5 min ago") are worked out when a row is read. A list whose
        // rows stay the same (Home's Recently published) still tells its
        // views once a minute, and on each refresh, that every age moved on,
        // without building the rows again.
        auto* ages = jobs->findChild<QTimer*>(QStringLiteral("ageTimer"));
        QVERIFY(ages);
        QVERIFY(ages->isActive());
        QVERIFY(ages->interval() <= 60 * 1000);
        QSignalSpy changed(&shown, &QAbstractItemModel::dataChanged);
        const int resets = reset.count();
        jobs->refresh();
        QCOMPARE(reset.count(), resets);
        QVERIFY(!changed.isEmpty());
        QCOMPARE(changed.last().at(2).value<QList<int>>(), QList<int>{ JobsListModel::CreatedAtDisplayRole });
        QCOMPARE(changed.last().at(0).toModelIndex().row(), 0);
        QCOMPARE(changed.last().at(1).toModelIndex().row(), shown.rowCount() - 1);
        changed.clear();
        ages->start(10);   // a minute, sooner
        QTRY_VERIFY(changed.count() >= 1);
        ages->start(60 * 1000);
        QCOMPARE(changed.first().at(2).value<QList<int>>(), QList<int>{ JobsListModel::CreatedAtDisplayRole });
        QCOMPARE(reset.count(), resets);
        Database::exec(QStringLiteral("DELETE FROM jobs WHERE title LIKE 'Paging test job %'"));
        jobs->refresh();
    }

    // Community gives its posts to a FirstRowsModel too, and its model adds
    // and removes posts one by one so an open comment thread survives a new
    // post. Rows added or removed pass through as such; the rows that stay
    // keep their delegates (no reset), and the first `limit` rows always
    // match the source's.
    void firstRowsFollowAddedAndRemovedRows()
    {
        QStringList items;
        for (int i = 0; i < 30; ++i) items << QStringLiteral("row %1").arg(i);
        QStringListModel source(items);
        FirstRowsModel shown;
        shown.setSource(&source);
        shown.setLimit(10);
        QSignalSpy reset(&shown, &QAbstractItemModel::modelReset);
        QSignalSpy inserted(&shown, &QAbstractItemModel::rowsInserted);
        QSignalSpy removed(&shown, &QAbstractItemModel::rowsRemoved);
        auto matches = [&] {
            const int expected = shown.limit() > 0 ? qMin(shown.limit(), source.rowCount()) : source.rowCount();
            if (shown.rowCount() != expected) return false;
            for (int i = 0; i < shown.rowCount(); ++i)
                if (shown.data(shown.index(i), Qt::DisplayRole) != source.data(source.index(i), Qt::DisplayRole))
                    return false;
            return true;
        };

        source.insertRows(0, 1);                       // a new post on top
        source.setData(source.index(0), QStringLiteral("new"));
        QVERIFY(matches());
        QCOMPARE(inserted.count(), 1);
        QCOMPARE(removed.count(), 1);                  // the tenth row moved out of view
        source.removeRows(3, 2);                       // two posts deleted
        QVERIFY(matches());
        QCOMPARE(inserted.count(), 2);                 // rows below moved up into view
        source.insertRows(20, 3);                      // far below: nothing on show changes
        QVERIFY(matches());
        QCOMPARE(inserted.count() + removed.count(), 4);
        source.insertRows(8, 5);                       // partly past the limit
        QVERIFY(matches());
        source.removeRows(0, source.rowCount() - 4);   // fewer than the limit left
        QVERIFY(matches());
        QCOMPARE(shown.rowCount(), 4);
        shown.setLimit(0);                             // every row
        source.insertRows(2, 3);
        QVERIFY(matches());
        QCOMPARE(shown.rowCount(), 7);
        QCOMPARE(reset.count(), 0);
    }

    // Settings and Home called every account that wasn't online "Demo mode"
    // with demo figures, including a real one kept only on this computer
    // (made without a server, as in MicroWork 1.0). Only the seeded demo
    // accounts are the demo.
    void demoAndLocalAccountsAreToldApart()
    {
        loginAs("employer2");
        QVERIFY(app->session()->demoAccount());
        app->auth()->logout();
        QVERIFY(!app->session()->demoAccount());

        QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
        app->auth()->registerUser("Lena Local", "lena.local@test.cz", "correct horse", "worker",
                                  QDate::currentDate().year() - 17);
        QCOMPARE(registered.count(), 1);
        QVERIFY(app->session()->loggedIn());
        QVERIFY(!app->session()->demoAccount());
        app->auth()->logout();

        // The local sign-in leaves the demo accounts to their own buttons.
        QVERIFY(!app->auth()->loginLocalAccount("worker1@demo.cz", "demo1234"));
        QVERIFY(!app->session()->loggedIn());
        QVERIFY(app->auth()->loginLocalAccount("lena.local@test.cz", "correct horse"));
        QVERIFY(!app->session()->demoAccount());
        app->auth()->logout();
        QVERIFY(Session::isDemoEmail(" Employer1@Demo.cz "));
        QVERIFY(!Session::isDemoEmail("someone@demo.cz"));

        // The server lets anyone register worker1@demo.cz. That online
        // account (its own copy, not the demo data) showed "demo figures, no
        // real payments" on Home. Only the demo copy holds the demo accounts.
        app->switchDatabase(QStringLiteral("online-tst-demo-email.db"), false);
        app->session()->setCurrentUser(1, QStringLiteral("Someone"), QStringLiteral("worker1@demo.cz"),
                                       QStringLiteral("worker"));
        QVERIFY(app->session()->loggedIn());
        QVERIFY(!app->session()->demoAccount());
        app->session()->clear();
        app->switchDatabase(QString::fromLatin1(Database::kDemoFile), false);
        loginAs("worker1");
        QVERIFY(app->session()->demoAccount());
        app->auth()->logout();
    }

    // An adult opened a private chat with any 15-year-old and sent contact
    // details. They can start one only when the young person applied to one
    // of their jobs or wrote to them first; chats that exist keep working.
    void adultsStartChatsWithMinorsOnlyForAReason()
    {
        const int year = QDate::currentDate().year();
        const int kid = newAccount("Kája Malá", "kaja@test.cz", "worker", year - 16);   // 15
        QVERIFY(kid > 0);
        const int karel = newAccount("Karel Dospělý", "karel@test.cz", "employer", 0);
        QVERIFY(karel > 0);

        QSignalSpy failed(app->messaging(), &MessagingService::messagingFailed);
        QCOMPARE(app->messaging()->openConversation(kid, 0), 0);
        QCOMPARE(failed.count(), 1);
        QVERIFY(failed.first().at(0).toString().contains("under 18"));
        loginAs("worker1");   // an adult worker: the same
        QCOMPARE(app->messaging()->openConversation(kid, 0), 0);
        loginAs("worker2");   // 16: young people among themselves are free to talk
        QVERIFY(app->messaging()->openConversation(kid, 0) > 0);

        // An application is a reason.
        loginEmail("karel@test.cz");
        const int job = postJob("Leaflets in Vinohrady");
        QVERIFY(job > 0);
        loginEmail("kaja@test.cz");
        QSignalSpy applied(app->applications(), &ApplicationsService::applicationCreated);
        app->applications()->apply(job, "I'd like to help");
        QCOMPARE(applied.count(), 1);
        loginEmail("karel@test.cz");
        const int jobConv = app->messaging()->openConversation(kid, job);
        QVERIFY(jobConv > 0);
        QVERIFY(app->messaging()->sendMessage(jobConv, "Thanks for applying!"));

        // So is writing first.
        const int employer2 = userId("employer2@demo.cz");
        loginEmail("kaja@test.cz");
        const int general = app->messaging()->openConversation(employer2, 0);
        QVERIFY(general > 0);
        QVERIFY(app->messaging()->sendMessage(general, "Hello, is the café job still free?"));
        loginAs("employer2");
        QCOMPARE(app->messaging()->openConversation(kid, 0), general);
        QVERIFY(app->messaging()->sendMessage(general, "Yes, it is."));
        QVERIFY(app->messaging()->openConversation(kid, jobIdByTitle("Dog walking in Letná park")) > 0);
    }

    // Minors got no safety note in chats with adults, and nothing pointed
    // out a phone number, email or link in them.
    void chatsBetweenMinorsAndAdultsCarryASafetyNote()
    {
        const int kid = userId("kaja@test.cz");
        const int karel = userId("karel@test.cz");
        QVERIFY(kid > 0 && karel > 0);
        const int conv = scalar(QStringLiteral("SELECT id FROM conversations WHERE job_id IS NOT NULL AND "
                                               "((user_a=%1 AND user_b=%2) OR (user_a=%2 AND user_b=%1))").arg(kid).arg(karel));
        QVERIFY(conv > 0);
        loginEmail("kaja@test.cz");
        QCOMPARE(app->messaging()->safetyNote(conv), QStringLiteral("youAreMinor"));
        const int peers = scalar(QStringLiteral("SELECT id FROM conversations WHERE (user_a=%1 AND user_b=%2) "
                                                "OR (user_a=%2 AND user_b=%1)").arg(kid).arg(userId("worker2@demo.cz")));
        QVERIFY(peers > 0);
        QCOMPARE(app->messaging()->safetyNote(peers), QString());
        loginEmail("karel@test.cz");
        QCOMPARE(app->messaging()->safetyNote(conv), QStringLiteral("otherIsMinor"));
        loginAs("employer1");   // not theirs
        QCOMPARE(app->messaging()->safetyNote(conv), QString());

        for (const char* yes : { "napis mi na WhatsApp +420 777 123 456", "Call 777123456", "karel@example.com",
                                 "see www.example.cz", "https://scam.example/x", "t.me/karel" })
            QVERIFY2(SafetyService::hasContactDetails(QString::fromUtf8(yes)), yes);
        for (const char* no : { "It pays 150 Kč an hour, 2 h on 12. 12. 2026", "Meet at the café at 10:30",
                                "I'm 15 and live in Praha 10" })
            QVERIFY2(!SafetyService::hasContactDetails(QString::fromUtf8(no)), no);
    }

    // Reports about users and messages did nothing. Three different people
    // reporting an account (or messages it sent) stop it messaging anyone
    // under 18; a reported message is hidden from its reporter at once.
    void reportsAboutAnAccountStopItMessagingMinors()
    {
        const int year = QDate::currentDate().year();
        const int boss = newAccount("Bořek Šéf", "borek@test.cz", "employer", 0);
        QVERIFY(boss > 0);
        const int job = postJob("Flyers at Anděl");
        QList<int> kids, convs;
        for (int i = 0; i < 3; ++i) {
            const QString email = QStringLiteral("kid%1@test.cz").arg(i);
            kids << newAccount(QStringLiteral("Kid Number%1").arg(i), email, "worker", year - 17);
            app->applications()->apply(job, "Me please");
            loginEmail("borek@test.cz");
            convs << app->messaging()->openConversation(kids.last(), job);
            QVERIFY(convs.last() > 0);
            QVERIFY(app->messaging()->sendMessage(convs.last(), "Write me on WhatsApp +420 777 000 111"));
        }
        const int adultConv = app->messaging()->openConversation(userId("worker1@demo.cz"), 0);
        QVERIFY(adultConv > 0);

        // The first message is reported: hidden from its reporter, not from its sender.
        loginEmail("kid0@test.cz");
        const int msg = scalar(QStringLiteral("SELECT id FROM messages WHERE conversation_id=%1").arg(convs[0]));
        MessagesListModel thread(app->session(), app->messaging());
        thread.setConversationId(convs[0]);
        QCOMPARE(thread.get(0).value("reported").toBool(), false);
        QVERIFY(app->safety()->report("message", msg, "Unsafe or unsuitable for young people", ""));
        QCOMPARE(thread.get(0).value("reported").toBool(), true);
        QVERIFY(!thread.get(0).value("body").toString().contains("WhatsApp"));
        loginEmail("kid1@test.cz");
        QVERIFY(app->safety()->report("user", boss, "Unsafe or unsuitable for young people", ""));
        loginEmail("borek@test.cz");
        thread.setConversationId(convs[0]);
        QVERIFY(thread.get(0).value("body").toString().contains("WhatsApp"));
        QVERIFY(app->messaging()->sendMessage(convs[2], "Still there?"));   // two reporters: not yet

        loginEmail("kid2@test.cz");
        QVERIFY(app->safety()->report("user", boss, "Scam, or asks me to pay money", ""));
        loginEmail("borek@test.cz");
        QSignalSpy failed(app->messaging(), &MessagingService::messagingFailed);
        for (int conv : convs) QVERIFY(!app->messaging()->sendMessage(conv, "Hello?"));
        QCOMPARE(failed.count(), 3);
        QVERIFY(failed.first().at(0).toString().contains("reported"));
        QVERIFY(app->messaging()->sendMessage(adultConv, "Adults are fine"));
        // Nor a new chat with someone under 18 who applied.
        const int kid3 = newAccount("Kid Number3", "kid3@test.cz", "worker", year - 17);
        app->applications()->apply(job, "Me too");
        loginEmail("borek@test.cz");
        QCOMPARE(app->messaging()->openConversation(kid3, job), 0);
        // The young people can still write.
        loginEmail("kid1@test.cz");
        QVERIFY(app->messaging()->sendMessage(convs[1], "No thanks."));
    }

    // A limited account that counts as under 18 (its own birth year, which
    // anyone can give at sign-up) kept messaging people under 18: the limit
    // was looked at only for adults. It holds whatever the sender's age, as
    // on the server (20261227000000_safety_highs.sql).
    void aLimitedAccountUnder18CantMessageMinors()
    {
        const int year = QDate::currentDate().year();
        const int kid = newAccount("Ema Mladá", "ema.young@test.cz", "worker", year - 16);
        const int kid2 = newAccount("Olga Mladá", "olga.young@test.cz", "worker", year - 16);
        const int adult = newAccount("Dana Dospělá", "dana.adult@test.cz", "worker", year - 31);
        const int teen = newAccount("Tereza Náctiletá", "teen.sender@test.cz", "worker", year - 17);
        QVERIFY(kid > 0 && kid2 > 0 && adult > 0 && teen > 0);
        QVERIFY(SafetyService::isMinorSender(teen));
        // Young people write to anyone, with no other rule.
        const int conv = app->messaging()->openConversation(kid, 0);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, "Ahoj"));
        QCOMPARE(SafetyService::contactRefusal(teen, kid2, true), QString());

        for (int i = 0; i < 3; ++i) {
            newAccount(QStringLiteral("Hlásící Osoba%1").arg(i), QStringLiteral("teenrep%1@test.cz").arg(i),
                       "worker", year - 30);
            QVERIFY(app->safety()->report("user", teen, "Unsafe or unsuitable for young people", ""));
        }
        QCOMPARE(SafetyService::contactRefusal(teen, kid, false), QStringLiteral("restricted"));
        QCOMPARE(SafetyService::contactRefusal(teen, kid2, true), QStringLiteral("restricted"));
        QCOMPARE(SafetyService::contactRefusal(teen, adult, true), QString());

        loginEmail("teen.sender@test.cz");
        QSignalSpy failed(app->messaging(), &MessagingService::messagingFailed);
        QVERIFY(!app->messaging()->sendMessage(conv, "Ahoj?"));
        QCOMPARE(app->messaging()->openConversation(kid2, 0), 0);
        QCOMPARE(failed.count(), 2);
        QVERIFY(failed.first().at(0).toString().contains("reported"));
        // Adults are fine, and the young people can still write.
        const int adultConv = app->messaging()->openConversation(adult, 0);
        QVERIFY(adultConv > 0);
        QVERIFY(app->messaging()->sendMessage(adultConv, "Ahoj"));
        loginEmail("ema.young@test.cz");
        QVERIFY(app->messaging()->sendMessage(conv, "Ahoj"));
    }

    // Editing a job told every applicant its title (the employer's own text)
    // with each pay change and each close, with no limit: a free channel to
    // people under 18 from an employer limited after reports. Now such an
    // applicant is told without the title, and "Pay changed" and "Job
    // closed" come at most once a day per job (the day's notice is brought up
    // to date), as on the server. (Such an employer can't change the pay of
    // a job someone under 18 applied to at all now: private.jobs_text_lock.)
    void jobNoticesCarryNoTitleFromALimitedEmployerAndComeOnceADay()
    {
        const int year = QDate::currentDate().year();
        const int boss = newAccount("Petr Omezený", "limited.boss@test.cz", "employer", year - 41);
        QVERIFY(boss > 0);
        const int jobId = postJob("Write me on Snapchat petr_77");
        QVERIFY(jobId > 0);
        const int kid = newAccount("Lída Mladá", "lida.young@test.cz", "worker", year - 17);
        app->applications()->apply(jobId, "Me please");
        const int adult = newAccount("Adam Dospělý", "adam.adult@test.cz", "worker", year - 41);
        app->applications()->apply(jobId, "Me too");
        QVERIFY(kid > 0 && adult > 0);
        for (int i = 0; i < 3; ++i) {
            newAccount(QStringLiteral("Hlásící Člověk%1").arg(i), QStringLiteral("bossrep%1@test.cz").arg(i),
                       "worker", year - 30);
            QVERIFY(app->safety()->report("user", boss, "Unsafe or unsuitable for young people", ""));
        }
        loginEmail("limited.boss@test.cz");
        // The pay itself is refused now (a pay of 777123 reads as part of a
        // phone number on the job's page): no "Pay changed" at all.
        QSignalSpy refused(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(jobId, { { "payment", 310 } });
        app->jobs()->updateJob(jobId, { { "payment", 320 } });
        QCOMPARE(refused.count(), 2);
        QCOMPARE(refused.at(0).at(0).toString(), SafetyService::refusalText(QStringLiteral("job_text_locked")));
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));
        QVERIFY(app->jobs()->setJobStatus(jobId, "open"));
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));
        auto count = [&](int user, const char* title, const char* like) {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                         "AND title='%3' AND body LIKE '%4'")
                              .arg(user).arg(jobId).arg(QLatin1String(title), QLatin1String(like)));
        };
        QCOMPARE(count(kid, "Pay changed", "%"), 0);
        QCOMPARE(count(kid, "Job closed", "%"), 1);
        QCOMPARE(count(kid, "Job closed", "A job you applied to is no longer taking applications.%"), 1);
        QCOMPARE(count(kid, "Pay changed", "%Snapchat%") + count(kid, "Job closed", "%Snapchat%"), 0);
        // An adult applicant reads the title, also once a day.
        QCOMPARE(count(adult, "Pay changed", "%"), 0);
        QCOMPARE(count(adult, "Job closed", "%Snapchat%"), 1);
        QCOMPARE(count(adult, "Job closed", "%"), 1);
    }

    // Once the day's "Pay changed" was read, a later change (a cut, say) is
    // a new notice: brought up to date in place, it was never seen.
    void aPayChangeAfterTheDaysNoticeWasReadIsToldAgain()
    {
        const int year = QDate::currentDate().year();
        const int boss = newAccount("Jana Platová", "pay.boss@test.cz", "employer", year - 41);
        const int jobId = postJob("Pay told again");
        const int worker = newAccount("Igor Dospělý", "pay.worker@test.cz", "worker", year - 30);
        app->applications()->apply(jobId, "Me");
        QVERIFY(boss > 0 && jobId > 0 && worker > 0);
        loginEmail("pay.boss@test.cz");
        app->jobs()->updateJob(jobId, { { "payment", 400 } });
        auto pay = [&](const char* like) {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                         "AND title='Pay changed' AND body LIKE '%3'")
                              .arg(worker).arg(jobId).arg(QLatin1String(like)));
        };
        QCOMPARE(pay("%"), 1);
        QSqlQuery read(Database::db());
        QVERIFY(read.exec(QStringLiteral("UPDATE notifications SET read = 1 WHERE user_id=%1").arg(worker)));
        app->jobs()->updateJob(jobId, { { "payment", 90 } });
        QCOMPARE(pay("%"), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                       "AND title='Pay changed' AND read = 0 AND body LIKE '%90%'")
                            .arg(worker).arg(jobId)), 1);
    }

    // An employer limited after reports still reached a young applicant with
    // its own text: the job's title in "Accepted", "Place cancelled" and the
    // other status notices, its name and a comment in a review, comments on
    // the young person's posts, and a new name written into every notice it
    // had sent. None of these get through now, as on the server
    // (20261227000000_safety_highs.sql).
    void aLimitedEmployersOtherTextStaysOutOfAMinorsNotices()
    {
        const int year = QDate::currentDate().year();
        const int boss = newAccount("Karel Omezený", "limited.boss2@test.cz", "employer", year - 41);
        const int jobId = postJob("Write me on WhatsApp 777 123 456");
        const int job2 = postJob("Call me 777 999 888");
        const int kid = newAccount("Nela Mladá", "nela.young@test.cz", "worker", year - 16);
        QVERIFY(boss > 0 && jobId > 0 && job2 > 0 && kid > 0);
        app->applications()->apply(jobId, "Me");
        app->applications()->apply(job2, "Me");
        const int kidPost = app->posts()->createPost("Hledám brigádu na léto");
        QVERIFY(kidPost > 0);
        loginEmail("limited.boss2@test.cz");
        const int conv = app->messaging()->openConversation(kid, jobId);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, "Dobrý den"));
        for (int i = 0; i < 3; ++i) {
            newAccount(QStringLiteral("Hlásící Někdo%1").arg(i), QStringLiteral("boss2rep%1@test.cz").arg(i),
                       "worker", year -30);
            QVERIFY(app->safety()->report("user", boss, "Unsafe or unsuitable for young people", ""));
        }
        QCOMPARE(SafetyService::contactRefusal(boss, kid, false), QStringLiteral("restricted"));

        loginEmail("limited.boss2@test.cz");
        const int appId = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2")
                                     .arg(jobId).arg(kid));
        const int app2 = scalar(QStringLiteral("SELECT id FROM applications WHERE job_id=%1 AND worker_id=%2")
                                    .arg(job2).arg(kid));
        app->applications()->acceptApplication(appId);
        app->applications()->markInProgress(appId);
        app->applications()->markCompleted(appId, 2);
        app->applications()->acceptApplication(app2);
        app->applications()->rejectApplication(app2);
        auto kidNotes = [&](const char* kind, const QString& like) {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND kind='%2' "
                                         "AND (title || ' ' || body) LIKE '%3'")
                              .arg(kid).arg(QLatin1String(kind), like));
        };
        QCOMPARE(kidNotes("application_status", QStringLiteral("%")), 5);
        QCOMPARE(kidNotes("application_status", QStringLiteral("%777%")), 0);
        QCOMPARE(kidNotes("application_status", QStringLiteral("%One of your applications was accepted.")), 2);
        QCOMPARE(kidNotes("application_status",
                          QStringLiteral("%The employer cancelled your place on a job you applied to.")), 1);

        // A review: the stars alone, and the notice names nobody.
        loginEmail("nela.young@test.cz");
        app->applications()->confirmCompleted(appId);
        loginEmail("limited.boss2@test.cz");
        QSignalSpy reviewFailed(app->reviews(), &ReviewsService::reviewFailed);
        app->reviews()->addReview(kid, jobId, 5, "Write me on WhatsApp");
        QCOMPARE(reviewFailed.count(), 1);
        QVERIFY(reviewFailed.first().at(0).toString().contains("without a comment"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE target_id=%1").arg(kid)), 0);
        app->reviews()->addReview(kid, jobId, 4, QString());
        QCOMPARE(reviewFailed.count(), 1);
        QCOMPARE(kidNotes("review", QStringLiteral("New review You received a 4-star review.")), 1);
        QCOMPARE(kidNotes("review", QStringLiteral("%Karel%")), 0);

        // A comment under the young person's post.
        QSignalSpy postFailed(app->posts(), &PostsService::failed);
        QCOMPARE(app->posts()->addComment(kidPost, "WhatsApp 777 123 456"), 0);
        QCOMPARE(postFailed.count(), 1);
        QVERIFY(postFailed.first().at(0).toString().contains("comment on posts"));
        QCOMPARE(kidNotes("comment", QStringLiteral("%")), 0);

        // A new name: refused (it would show in the young person's chats),
        // and the notices already sent keep the old one.
        const int named = kidNotes("message", QStringLiteral("%"));
        QVERIFY(named > 0);
        QSignalSpy profileFailed(app->auth(), &AuthService::profileFailed);
        QVERIFY(!app->auth()->updateProfile({ { "fullName", "WhatsApp 777 123 456" } }));
        QCOMPARE(profileFailed.count(), 1);
        QVERIFY(profileFailed.first().at(0).toString().contains("name can't be changed"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM users WHERE id=%1 AND full_name='Karel Omezený'")
                            .arg(boss)), 1);
        QCOMPARE(kidNotes("message", QStringLiteral("%WhatsApp%")), 0);
        QCOMPARE(kidNotes("message", QStringLiteral("%")), named);
        // The rest of the profile still saves, with the name as it is.
        QVERIFY(app->auth()->updateProfile({ { "bio", "Firma" } }));
    }

    // A pay cut while the day's "Pay changed" is still unread is a new
    // notice at the top: the unread one may have been seen in the list. Up
    // to three a day per job and applicant; past that it is brought up to
    // date in place, as a raise is (server: 20261227000000_safety_highs.sql).
    void aPayCutWhileTheDaysNoticeIsUnreadIsANewNotice()
    {
        const int year = QDate::currentDate().year();
        const int boss = newAccount("Jana Snížená", "cut.boss@test.cz", "employer", year - 41);
        const int jobId = postJob("Pay cut told");   // 300 Kč/h
        const int worker = newAccount("Ivo Dospělý", "cut.worker@test.cz", "worker", year - 30);
        app->applications()->apply(jobId, "Me");
        QVERIFY(boss > 0 && jobId > 0 && worker > 0);
        loginEmail("cut.boss@test.cz");
        auto pay = [&](const char* like) {
            return scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND link_id=%2 "
                                         "AND title='Pay changed' AND read = 0 AND body LIKE '%3'")
                              .arg(worker).arg(jobId).arg(QLatin1String(like)));
        };
        app->jobs()->updateJob(jobId, { { "payment", 350 } });
        QCOMPARE(pay("%"), 1);
        app->jobs()->updateJob(jobId, { { "payment", 200 } });
        QCOMPARE(pay("%"), 2);
        QCOMPARE(pay("%350%"), 1);
        QCOMPARE(pay("%200%"), 1);
        // A raise is brought into the newest one.
        app->jobs()->updateJob(jobId, { { "payment", 360 } });
        QCOMPARE(pay("%"), 2);
        QCOMPARE(pay("%200%"), 0);
        for (int cut : { 199, 198, 197 }) {
            app->jobs()->updateJob(jobId, { { "payment", cut } });
            app->jobs()->updateJob(jobId, { { "payment", 360 } });
        }
        app->jobs()->updateJob(jobId, { { "payment", 150 } });
        QCOMPARE(pay("%"), 3);
        QCOMPARE(pay("%150%"), 1);
    }

    // An employer limited after reports still reached a young applicant
    // through the job's own text and numbers, read live in My applications
    // (a pay of 777123456 shows as "777 123 456 Kč/h"). It can't change the
    // title, description, skills, duration, pay, schedule or other details of
    // a job someone under 18 applied to now, nor lower its minimum age;
    // raising it, closing and deleting still go, and a job with adult
    // applicants only is edited as before (server: private.jobs_text_lock,
    // 20261227000000_safety_highs.sql).
    void aLimitedEmployerCantChangeTheTextOfAJobAMinorAppliedTo()
    {
        const int year = QDate::currentDate().year();
        const int boss = newAccount("Karel Nástěnka", "board.boss@test.cz", "employer", year - 41);
        const int jobId = postJob("Venčení psa na Žižkově");
        const int adultJob = postJob("Stěhování nábytku");
        const int kid = newAccount("Nela Nástěnková", "board.kid@test.cz", "worker", year - 16);
        app->applications()->apply(jobId, "Me");
        const int grown = newAccount("Ivo Nástěnka", "board.adult@test.cz", "worker", year - 30);
        app->applications()->apply(adultJob, "Me");
        QVERIFY(boss > 0 && jobId > 0 && adultJob > 0 && kid > 0 && grown > 0);
        for (int i = 0; i < 3; ++i) {
            newAccount(QStringLiteral("Hlásící Nástěnka%1").arg(i), QStringLiteral("boardrep%1@test.cz").arg(i),
                       "worker", year - 30);
            QVERIFY(app->safety()->report("user", boss, "Unsafe or unsuitable for young people", ""));
        }
        loginEmail("board.boss@test.cz");
        QSignalSpy failed(app->jobs(), &JobsService::jobFailed);
        const QList<QPair<const char*, QString>> texts = {
            { "title", QStringLiteral("Nelo napiš mi na IG") }, { "description", QStringLiteral("WhatsApp 777 123 456") },
            { "skills", QStringLiteral("IG tajny_kamos") }, { "duration", QStringLiteral("napiš 777123456") } };
        for (const auto& t : texts) {
            app->jobs()->updateJob(jobId, { { QString::fromLatin1(t.first), t.second } });
            QCOMPARE(failed.count(), 1);
            QVERIFY(failed.takeFirst().at(0).toString().contains("its text, pay, dates"));
        }
        const QString day = schedule::pragueToday().addDays(9).toString(Qt::ISODate);
        const QList<QVariantMap> numbers = {
            { { "payment", 777123 } }, { { "paymentType", "fixed" } }, { { "location", "Brno" } },
            { { "category", "Programming" } }, { { "experienceLevel", "experienced" } }, { { "remote", true } },
            { { "minAge", 15 } },
            { { "scheduleKind", "once" }, { "startDate", day }, { "startTime", "07:12" }, { "endTime", "13:45" } } };
        Database::exec(QStringLiteral("UPDATE jobs SET min_age = 16 WHERE id = %1").arg(jobId));
        for (const auto& n : numbers) {
            app->jobs()->updateJob(jobId, n);
            QCOMPARE(failed.count(), 1);
            QVERIFY(failed.takeFirst().at(0).toString().contains("its text, pay, dates"));
        }
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1 AND title='Venčení psa na Žižkově' "
                                       "AND description='Test job: Venčení psa na Žižkově' AND skills='testing' "
                                       "AND duration='2 h' AND payment=300 AND payment_type='hourly' "
                                       "AND location='Praha 2' AND category='Tutoring' AND remote=0 AND min_age=16 "
                                       "AND schedule_kind IS NULL").arg(jobId)), 1);
        // The same text and pay again, raising the minimum age, closing, and
        // the adults' job (its pay and schedule too).
        app->jobs()->updateJob(jobId, { { "title", "Venčení psa na Žižkově" }, { "payment", 300 } });
        app->jobs()->updateJob(jobId, { { "minAge", 16 } });
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));
        app->jobs()->updateJob(adultJob, { { "title", "Stěhování skříní" }, { "duration", "4 h" },
                                           { "payment", 777123 }, { "scheduleKind", "once" }, { "startDate", day },
                                           { "startTime", "07:12" }, { "endTime", "13:45" } });
        QCOMPARE(failed.count(), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1 AND status='closed'").arg(jobId)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1 AND title='Stěhování skříní' "
                                       "AND payment=777123 AND start_date='%2'").arg(adultJob).arg(day)), 1);
    }

    // A limited account's shortened name (Private profile on) reaches the
    // notices of the people under 18 it wrote to as well, as on the server
    // (a first version kept the old name there: 20261227000000_safety_highs.sql).
    void aLimitedAccountsPrivateProfileReachesEveryNotice()
    {
        const int year = QDate::currentDate().year();
        const int teen = newAccount("Jana Mládková", "short.teen@test.cz", "worker", year - 16);
        app->safety()->setPrivateProfile(false);
        const int kid = newAccount("Eva Druhá", "short.kid@test.cz", "worker", year - 16);
        QVERIFY(teen > 0 && kid > 0);
        loginEmail("short.teen@test.cz");
        const int conv = app->messaging()->openConversation(kid);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, "Ahoj"));
        for (int i = 0; i < 3; ++i) {
            newAccount(QStringLiteral("Hlásící Krátká%1").arg(i), QStringLiteral("shortrep%1@test.cz").arg(i),
                       "worker", year - 30);
            QVERIFY(app->safety()->report("user", teen, "Unsafe or unsuitable for young people", ""));
        }
        QCOMPARE(SafetyService::contactRefusal(teen, kid, false), QStringLiteral("restricted"));
        loginEmail("short.teen@test.cz");
        app->safety()->setPrivateProfile(true);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND kind='message' "
                                       "AND title='New message from Jana M.'").arg(kid)), 1);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id=%1 AND kind='message' "
                                       "AND title LIKE '%Mládková%'").arg(kid)), 0);
    }

    // A job hidden after reports could still hire a 15-year-old, and its
    // employer could post it again at once.
    void hiddenJobsTakeNoHiresOrReposts()
    {
        const int year = QDate::currentDate().year();
        int jobId = 0;
        const int appId = applyToNewJob("Bar help, pouring beer", &jobId);
        QVERIFY(appId > 0);
        for (int i = 0; i < 3; ++i) {
            newAccount(QStringLiteral("Reporter Person%1").arg(i), QStringLiteral("rep%1@test.cz").arg(i), "worker", year - 30);
            QVERIFY(app->safety()->report("job", jobId, "Unsafe or unsuitable for young people", ""));
        }
        QVERIFY(SafetyService::jobHiddenByReports(jobId));
        QSignalSpy refused(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->apply(jobId, "hi");
        QCOMPARE(refused.count(), 1);
        QVERIFY(refused.first().at(0).toString().contains("hidden after reports"));

        loginAs("employer1");
        app->applications()->acceptApplication(appId);
        QCOMPARE(refused.count(), 2);
        QVERIFY(refused.last().at(0).toString().contains("hidden after reports"));
        QCOMPARE(appStatus(appId), QStringLiteral("pending"));
        app->applications()->rejectApplication(appId);   // declining is fine
        QCOMPARE(appStatus(appId), QStringLiteral("rejected"));

        QSignalSpy jobFailed(app->jobs(), &JobsService::jobFailed);
        QCOMPARE(postJob("BAR help - pouring beer!"), -1);
        QVERIFY(jobFailed.last().at(0).toString().contains("hidden after reports"));
        const int other = postJob("Tutoring maths");
        QVERIFY(other > 0);
        app->jobs()->updateJob(other, { { "title", "Bar help, pouring beer" } });
        QCOMPARE(jobFailed.count(), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1 AND title='Tutoring maths'").arg(other)), 1);
        loginAs("employer2");   // another employer may use the words
        QVERIFY(postJob("Bar help, pouring beer") > 0);
    }

    // Blocking didn't stop hiring across it where an application was still
    // open (an older copy, another device).
    void nobodyIsHiredAcrossABlock()
    {
        int jobId = 0;
        const int appId = applyToNewJob("Moving boxes in Karlín", &jobId);
        QVERIFY(appId > 0);
        QVERIFY(app->safety()->block(userId("employer1@demo.cz")));
        QCOMPARE(appStatus(appId), QStringLiteral("withdrawn"));
        QVERIFY(Database::exec(QStringLiteral("UPDATE applications SET status='pending' WHERE id=%1").arg(appId))
                    .lastError().type() == QSqlError::NoError);
        loginAs("employer1");
        QSignalSpy refused(app->applications(), &ApplicationsService::applicationFailed);
        app->applications()->acceptApplication(appId);
        QCOMPARE(refused.count(), 1);
        QVERIFY(refused.last().at(0).toString().contains("blocked"));
        QCOMPARE(appStatus(appId), QStringLiteral("pending"));
        loginAs("worker1");
        QVERIFY(app->safety()->unblock(userId("employer1@demo.cz")));
    }

    // An employer who gave a birth year under 18 could message any
    // 15-year-old, and the chat had no safety note. Employers count as
    // adults whatever birth year they gave, as on the server.
    void employersCountAsAdultsInChatsWithMinors()
    {
        const int year = QDate::currentDate().year();
        const int kid = userId("kaja@test.cz");
        QVERIFY(kid > 0);
        // Create account no longer takes an employer under 18; such a year
        // can still be in a copy from before (or come from the server).
        const int boss = newAccount("Mladý Šéf", "youngboss@test.cz", "employer", year - 40);
        QVERIFY(boss > 0);
        QSqlQuery young = Database::prepared(QStringLiteral("UPDATE profiles SET birth_year = :y WHERE user_id = :id"));
        young.bindValue(QStringLiteral(":y"), year - 17);
        young.bindValue(QStringLiteral(":id"), boss);
        QVERIFY(young.exec());
        QSignalSpy failed(app->messaging(), &MessagingService::messagingFailed);
        QCOMPARE(app->messaging()->openConversation(kid, 0), 0);
        QVERIFY(!failed.isEmpty() && failed.last().at(0).toString().contains("under 18"));

        loginEmail("kaja@test.cz");
        const int conv = app->messaging()->openConversation(boss, 0);
        QVERIFY(conv > 0);
        QVERIFY(app->messaging()->sendMessage(conv, "Hello, is the job still free?"));
        QCOMPARE(app->messaging()->safetyNote(conv), QStringLiteral("youAreMinor"));
        loginEmail("youngboss@test.cz");
        QCOMPARE(app->messaging()->safetyNote(conv), QStringLiteral("otherIsMinor"));
        QVERIFY(app->messaging()->sendMessage(conv, "Yes."));
    }

    // Online, an operator's correction that makes an account an adult
    // means each young person it chats with must write to it again first
    // (the server's hint minor_reply_needed, which the app explains).
    // Offline the birth year can't be changed after sign-up, so nobody
    // becomes an adult in a chat except by a birthday, which keeps them.
    void aBirthYearCantBeMadeEarlierAfterSignUp()
    {
        const int year = QDate::currentDate().year();
        loginEmail("kaja@test.cz");
        const int kaja = userId("kaja@test.cz");
        const QString born = QStringLiteral("SELECT birth_year FROM profiles WHERE user_id=%1").arg(kaja);
        const int before = scalar(born);
        QVERIFY(before > year - 18);
        QVERIFY(app->auth()->updateProfile({ { "birthYear", year - 31 }, { "bio", "Still me" } }));
        QCOMPARE(scalar(born), before);
        QVERIFY(SafetyService::isMinorSender(kaja));
        QVERIFY2(SafetyService::refusalText(QStringLiteral("minor_reply_needed")).contains("write to you"),
                 qPrintable(SafetyService::refusalText(QStringLiteral("minor_reply_needed"))));
    }

    // Hiring on a job waiting for a moderator's review is refused with hint
    // job_under_review (20261229000500_review_hold_fixes.sql); the app says why.
    void hiringOnAJobUnderReviewHasItsOwnSentence()
    {
        const QString text = SafetyService::refusalText(QStringLiteral("job_under_review"));
        QVERIFY2(text.contains(QStringLiteral("moderator's review")), qPrintable(text));
    }

    // A refused fixed pay names its minimum too (the server's own sentence
    // is shown when it comes with one: SyncEngine).
    void aRefusedFixedPaySaysItHasAMinimum()
    {
        const QString text = SafetyService::refusalText(QStringLiteral("job_pay_unrealistic"));
        QVERIFY2(text.contains(QStringLiteral("a fixed pay at least the minimum wage for all the hours")),
                 qPrintable(text));
    }

    // An employer could rewrite or delete a job hidden after reports and
    // then post the original again. Its text now stays as reported (closing
    // it is fine), and empty text never counts as a repost.
    void aHiddenJobKeepsItsText()
    {
        loginAs("employer1");
        const int jobId = scalar(QStringLiteral("SELECT id FROM jobs WHERE title='Bar help, pouring beer' AND employer_id=%1")
                                     .arg(userId("employer1@demo.cz")));
        QVERIFY(jobId > 0 && SafetyService::jobHiddenByReports(jobId));
        QSignalSpy jobFailed(app->jobs(), &JobsService::jobFailed);
        app->jobs()->updateJob(jobId, { { "title", "Tutoring chemistry" }, { "description", "Chemistry lessons" } });
        QCOMPARE(jobFailed.count(), 1);
        QVERIFY2(jobFailed.last().at(0).toString().contains("can't be edited or deleted"),
                 qPrintable(jobFailed.last().at(0).toString()));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1 AND title='Bar help, pouring beer'").arg(jobId)), 1);
        app->jobs()->deleteJob(jobId);
        QCOMPARE(jobFailed.count(), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE id=%1").arg(jobId)), 1);
        // The same text sent again (as the edit form does) and closing it are fine.
        const QString description = app->jobs()->jobById(jobId).value("description").toString();
        app->jobs()->updateJob(jobId, { { "title", "Bar help, pouring beer" }, { "description", description } });
        QCOMPARE(jobFailed.count(), 2);
        QVERIFY(app->jobs()->setJobStatus(jobId, "closed"));
        QCOMPARE(jobFailed.count(), 2);

        QVERIFY(Database::exec(QStringLiteral("UPDATE jobs SET description='' WHERE id=%1").arg(jobId))
                    .lastError().type() == QSqlError::NoError);
        QVERIFY(!SafetyService::repostsHiddenJob(userId("employer1@demo.cz"), 0, "Something else", ""));
        QVERIFY(SafetyService::repostsHiddenJob(userId("employer1@demo.cz"), 0, "Bar help, pouring beer", ""));
    }

    // Private profile masked other people's notifications by looking for the
    // current full name in their text, so a name corrected after a
    // notification was written stayed in full there. The name in a
    // notification now follows the person it is from.
    void notificationsFollowANewNameAndAPrivateProfile()
    {
        const int employer1 = userId("employer1@demo.cz");
        loginAs("employer1");
        const int jobId = postJob("Renamed applicant job");
        const int postId = app->posts()->createPost("Who can help on Saturday?");
        QVERIFY(jobId > 0 && postId > 0);
        app->auth()->logout();

        QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
        // An adult: under 18 the profile can't be made public again (minor_private).
        app->auth()->registerUser("Petra Mladikova", "petra.rename@test.cz", "correct horse", "worker",
                                  QDate::currentDate().year() - 20);
        QCOMPARE(registered.count(), 1);
        const int petra = app->session()->currentUserId();
        QVERIFY(app->applications()->apply(jobId, "I can help"));
        const int conv = app->messaging()->openConversation(employer1);
        QVERIFY(app->messaging()->sendMessage(conv, "Hello, about the job"));
        QVERIFY(app->posts()->addComment(postId, "Me: on Saturday") > 0);

        auto texts = [&] {
            QStringList out;
            QSqlQuery q = Database::prepared(QStringLiteral(
                "SELECT title || ' | ' || body FROM notifications WHERE user_id = :u AND actor_id = :a ORDER BY id"));
            q.bindValue(QStringLiteral(":u"), employer1);
            q.bindValue(QStringLiteral(":a"), petra);
            if (q.exec()) while (q.next()) out << q.value(0).toString();
            return out;
        };
        QCOMPARE(texts().size(), 3);

        QVERIFY(app->auth()->updateProfile({ { "fullName", "Petra Mladikova-Nova" } }));
        QCOMPARE(texts(), (QStringList{
            "New application | Petra Mladikova-Nova applied to Renamed applicant job",
            "New message from Petra Mladikova-Nova | Hello, about the job",
            "New comment on your post | Petra Mladikova-Nova: Me: on Saturday" }));

        app->safety()->setPrivateProfile(true);
        QCOMPARE(texts(), (QStringList{
            "New application | Petra M. applied to Renamed applicant job",
            "New message from Petra M. | Hello, about the job",
            "New comment on your post | Petra M.: Me: on Saturday" }));
        QCOMPARE(scalar("SELECT COUNT(*) FROM notifications WHERE title || body LIKE '%Mladikova%'"), 0);

        app->safety()->setPrivateProfile(false);
        QCOMPARE(texts().first(), QStringLiteral("New application | Petra Mladikova-Nova applied to Renamed applicant job"));
        app->auth()->logout();
    }

    // Deleting an account (or turning on Private profile) looked for the
    // full name anywhere in every other notification: a short name rewrote
    // unrelated words of everyone's notifications, and another person of
    // the same name, or a job titled with it, lost theirs. Only the name in
    // what the person sent changes now.
    void localDeleteRewritesOnlyThatPersonsNotifications()
    {
        loginAs("employer1");
        const int employer1 = userId("employer1@demo.cz");
        const int jobId = postJob("Help Jan Novak move house");
        app->auth()->logout();

        auto signUp = [&](const QString& name, const QString& email) {
            QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
            app->auth()->registerUser(name, email, "correct horse", "worker", QDate::currentDate().year() - 20);
            if (registered.count() != 1) return 0;
            const int id = app->session()->currentUserId();
            app->applications()->apply(jobId, "I can help");
            app->auth()->logout();
            return id;
        };
        const int shortName = signUp("an", "an.short@test.cz");
        const int jan = signUp("Jan Novak", "jan.one@test.cz");
        const int otherJan = signUp("Jan Novak", "jan.two@test.cz");
        QVERIFY(shortName > 0 && jan > 0 && otherJan > 0);
        loginAs("employer1");
        app->applications()->acceptApplication(
            scalar(QStringLiteral("SELECT id FROM applications WHERE job_id = %1 AND worker_id = %2").arg(jobId).arg(otherJan)));
        app->auth()->logout();

        auto all = [&] {
            QStringList out;
            QSqlQuery q(Database::db());
            q.exec(QStringLiteral("SELECT id || ' ' || title || ' | ' || body FROM notifications ORDER BY id"));
            while (q.next()) out << q.value(0).toString();
            return out;
        };
        const QStringList before = all();
        QVERIFY(before.size() > 5);

        for (const char* email : { "an.short@test.cz", "jan.one@test.cz" }) {
            app->auth()->login(email, "correct horse");
            QVERIFY(app->session()->loggedIn());
            QSignalSpy done(app->account(), &AccountService::done);
            app->account()->deleteAccount("correct horse");
            QCOMPARE(done.count(), 1);
        }

        QStringList changed;
        const QStringList after = all();
        for (const QString& row : after)
            if (!before.contains(row)) changed << row.section(QLatin1Char(' '), 1);
        QCOMPARE(changed, (QStringList{ "New application | Former member applied to Help Jan Novak move house",
                                        "New application | Former member applied to Help Jan Novak move house" }));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id = %1 AND actor_id = %2 "
                                       "AND body = 'Jan Novak applied to Help Jan Novak move house'")
                            .arg(employer1).arg(otherJan)), 1);

        // Now the only applicant, the other Jan Novak isn't taken for the
        // sender of the deleted accounts' notifications.
        app->auth()->login("jan.two@test.cz", "correct horse");
        app->safety()->setPrivateProfile(true);
        app->auth()->logout();
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id = %1 "
                                       "AND body = 'Former member applied to Help Jan Novak move house'").arg(employer1)), 2);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id = %1 "
                                       "AND body = 'Jan N. applied to Help Jan Novak move house'").arg(employer1)), 1);
    }

    // A name with ": " in it was cut at the first one, so Private profile
    // turned "Dr: Who Smith: nice" into "Dr: S.: S.: nice". Notifications
    // written before the sender was recorded (actor_id) are found too.
    void localNotificationNamesAreReplacedWhole()
    {
        loginAs("employer1");
        const int employer1 = userId("employer1@demo.cz");
        const int postId = app->posts()->createPost("Separator post");
        const int jobId = postJob("Separator job");
        app->auth()->logout();

        QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
        app->auth()->registerUser("Dr: Who Smith", "dr.who@test.cz", "correct horse", "worker",
                                  QDate::currentDate().year() - 20);
        QCOMPARE(registered.count(), 1);
        const int who = app->session()->currentUserId();
        QVERIFY(app->posts()->addComment(postId, "nice") > 0);
        QVERIFY(app->applications()->apply(jobId, "I can help"));
        QVERIFY(app->messaging()->sendMessage(app->messaging()->openConversation(employer1), "Hello"));
        // As notifications written by older versions are: no sender.
        QSqlQuery(Database::db()).exec(QStringLiteral("UPDATE notifications SET actor_id = NULL WHERE user_id = %1")
                                           .arg(employer1));

        auto texts = [&] {
            QStringList out;
            QSqlQuery q = Database::prepared(QStringLiteral(
                "SELECT title || ' | ' || body FROM notifications WHERE user_id = :u "
                "AND kind IN ('comment', 'application', 'message') AND link_id IN (:p, :j, :c) ORDER BY id"));
            q.bindValue(QStringLiteral(":u"), employer1);
            q.bindValue(QStringLiteral(":p"), postId);
            q.bindValue(QStringLiteral(":j"), jobId);
            q.bindValue(QStringLiteral(":c"), scalar(QStringLiteral(
                "SELECT id FROM conversations WHERE %1 IN (user_a, user_b) AND %2 IN (user_a, user_b)").arg(who).arg(employer1)));
            if (q.exec()) while (q.next()) out << q.value(0).toString();
            return out;
        };
        const QStringList masked{ "New comment on your post | Dr: S.: nice",
                                  "New application | Dr: S. applied to Separator job",
                                  "New message from Dr: S. | Hello" };
        app->safety()->setPrivateProfile(true);
        QCOMPARE(texts(), masked);
        app->safety()->setPrivateProfile(false);
        QCOMPARE(texts(), (QStringList{ "New comment on your post | Dr: Who Smith: nice",
                                        "New application | Dr: Who Smith applied to Separator job",
                                        "New message from Dr: Who Smith | Hello" }));
        app->safety()->setPrivateProfile(true);
        QCOMPARE(texts(), masked);

        QVERIFY(app->auth()->updateProfile({ { "fullName", "A: D E" } }));
        QCOMPARE(texts(), (QStringList{ "New comment on your post | A: E.: nice",
                                        "New application | A: E. applied to Separator job",
                                        "New message from A: E. | Hello" }));
        app->auth()->logout();
    }

    // An account kept on this computer (made without a server) had no way
    // to change its password or email, to get a copy of its data, or to be
    // deleted. Settings now has all four, done in the local database.
    void localAccountManagesItself()
    {
        loginAs("employer1");
        const int employer1 = userId("employer1@demo.cz");
        const int jobId = postJob("Self-service job");
        const int postId = app->posts()->createPost("Self-service post");
        app->auth()->logout();

        QSignalSpy registered(app->auth(), &AuthService::registerSucceeded);
        app->auth()->registerUser("Lucie Mlada", "lucie.self@test.cz", "correct horse", "worker",
                                  QDate::currentDate().year() - 16);
        QCOMPARE(registered.count(), 1);
        const int me = app->session()->currentUserId();
        QVERIFY(app->applications()->apply(jobId, "I can help"));
        QVERIFY(app->messaging()->sendMessage(app->messaging()->openConversation(employer1), "Hi there"));
        QVERIFY(app->posts()->addComment(postId, "Count me in") > 0);
        QVERIFY(app->posts()->createPost("My own post") > 0);

        AccountService* account = app->account();
        QSignalSpy done(account, &AccountService::done);
        QSignalSpy failed(account, &AccountService::failed);

        // Password: the current one is checked; the new one works afterwards.
        account->changePassword("wrong one", "new password 1");
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.last().at(0).toString(), QStringLiteral("password"));
        account->changePassword("correct horse", "short");
        QCOMPARE(failed.count(), 2);
        account->changePassword("correct horse", "new password 1");
        QCOMPARE(done.count(), 1);
        QCOMPARE(done.last().at(0).toString(), QStringLiteral("password"));

        // Email: needs the password and an address no one else has.
        app->settings()->setProhibitedCategories({ "Tutoring" });
        account->changeEmail("employer1@demo.cz", "new password 1");
        QCOMPARE(failed.count(), 3);
        account->changeEmail("lucie.new@test.cz", "correct horse");
        QCOMPARE(failed.count(), 4);
        account->changeEmail(" Lucie.New@test.cz ", "new password 1");
        QCOMPARE(done.count(), 2);
        QCOMPARE(app->session()->currentUserEmail(), QStringLiteral("lucie.new@test.cz"));
        // What this computer keeps for the account goes with it.
        QCOMPARE(app->settings()->prohibitedCategories(), QStringList{ "Tutoring" });
        app->auth()->logout();
        QSignalSpy bad(app->auth(), &AuthService::loginFailed);
        app->auth()->login("lucie.self@test.cz", "new password 1");
        app->auth()->login("lucie.new@test.cz", "correct horse");
        QCOMPARE(bad.count(), 2);
        app->auth()->login("lucie.new@test.cz", "new password 1");
        QCOMPARE(app->session()->currentUserId(), me);

        // Export: a JSON file with what the account holds, without the password.
        const QString file = QDir(QStandardPaths::writableLocation(QStandardPaths::TempLocation))
                                 .filePath("gigvanta-export-test.json");
        QFile::remove(file);
        account->exportData(QUrl::fromLocalFile(file));
        QCOMPARE(done.count(), 3);
        QCOMPARE(done.last().at(0).toString(), QStringLiteral("export"));
        QFile f(file);
        QVERIFY(f.open(QIODevice::ReadOnly));
        const QJsonObject data = QJsonDocument::fromJson(f.readAll()).object();
        f.close();
        QFile::remove(file);
        QCOMPARE(data.value("account").toObject().value("email").toString(), QStringLiteral("lucie.new@test.cz"));
        QVERIFY(!data.value("account").toObject().contains("password_hash"));
        QCOMPARE(data.value("applications").toArray().size(), 1);
        QCOMPARE(data.value("messages").toArray().first().toObject().value("body").toString(), QStringLiteral("Hi there"));
        QCOMPARE(data.value("posts").toArray().size(), 1);
        QCOMPARE(data.value("post_comments").toArray().size(), 1);
        QVERIFY(!data.value("profile").toObject().value("birth_year").isNull());

        // Delete: the password again; then nothing of her is left, and the
        // employer's notifications no longer name her.
        account->deleteAccount("correct horse");
        QCOMPARE(failed.count(), 5);
        QVERIFY(app->session()->loggedIn());
        account->deleteAccount("new password 1");
        QCOMPARE(done.count(), 4);
        QCOMPARE(done.last().at(0).toString(), QStringLiteral("delete"));
        QVERIFY(!app->session()->loggedIn());
        QVERIFY(!QSettings().contains(QStringLiteral("safety/prohibited/")
                                      + QString::fromLatin1(QByteArray("lucie.new@test.cz").toHex())));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM users WHERE id = %1").arg(me)), 0);
        for (const char* sql : { "SELECT COUNT(*) FROM applications WHERE worker_id = %1",
                                 "SELECT COUNT(*) FROM messages WHERE sender_id = %1",
                                 "SELECT COUNT(*) FROM posts WHERE author_id = %1",
                                 "SELECT COUNT(*) FROM post_comments WHERE author_id = %1",
                                 "SELECT COUNT(*) FROM profiles WHERE user_id = %1" })
            QCOMPARE(scalar(QString::fromLatin1(sql).arg(me)), 0);
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE title || body LIKE '%Lucie%'")), 0);
        QVERIFY(scalar(QStringLiteral("SELECT COUNT(*) FROM notifications WHERE user_id = %1 AND body LIKE 'Former member%'")
                           .arg(employer1)) >= 2);
        app->auth()->login("lucie.new@test.cz", "new password 1");
        QCOMPARE(bad.count(), 3);

        // The demo accounts are sample data: none of this applies to them.
        loginAs("worker1");
        account->changePassword("demo1234", "new password 1");
        account->deleteAccount("demo1234");
        QCOMPARE(failed.count(), 7);
        QVERIFY(app->session()->loggedIn());
        app->auth()->logout();
    }
};

QTEST_GUILESS_MAIN(TestWorkflow)
#include "tst_workflow.moc"
