// End-to-end tests of the service layer against a fresh, isolated database:
// migrations, demo seeding, registration and login, the full job workflow,
// and the safety rules (age limits, blocking, reporting, hidden categories,
// private profiles).

#include <QDate>
#include <QDir>
#include <QSignalSpy>
#include <QSqlQuery>
#include <QStandardPaths>
#include <QtTest>

#include "core/AppContext.h"
#include "db/Database.h"
#include "db/Migrations.h"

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

    // Employer posts a job and returns its id.
    int postJob(const QString& title, int minAge = 15, const QString& category = QStringLiteral("Tutoring"))
    {
        return app->jobs()->createJob({
            { "title", title }, { "description", "Test job" }, { "category", category },
            { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 300 },
            { "duration", "2 h" }, { "remote", false }, { "skills", "testing" }, { "minAge", minAge } });
    }

private slots:
    void initTestCase()
    {
        QCoreApplication::setOrganizationName(QStringLiteral("MicroWorkTest"));
        QCoreApplication::setApplicationName(QStringLiteral("MicroWorkTest"));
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
        app->applications()->markCompleted(appId);
        QSqlQuery st = Database::prepared(QStringLiteral("SELECT status FROM applications WHERE id=:id"));
        st.bindValue(QStringLiteral(":id"), appId);
        QVERIFY(st.exec() && st.next());
        QCOMPARE(st.value(0).toString(), QStringLiteral("completed"));
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM transactions WHERE application_id=%1").arg(appId)), 1);

        const int worker1 = userId("worker1@demo.cz");
        const int employer1 = userId("employer1@demo.cz");
        app->reviews()->addReview(worker1, jobId, 5, "Excellent");
        loginAs("worker1");
        app->reviews()->addReview(employer1, jobId, 4, "Clear instructions");
        QCOMPARE(scalar(QStringLiteral("SELECT COUNT(*) FROM reviews WHERE job_id=%1").arg(jobId)), 2);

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
};

QTEST_GUILESS_MAIN(TestWorkflow)
#include "tst_workflow.moc"
