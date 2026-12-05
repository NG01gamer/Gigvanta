// Online accounts end to end, against a running Supabase stack:
//   supabase/dev/stack.sh up && eval "$(supabase/dev/stack.sh env)"
//   MW_SUPABASE_URL=$SUPABASE_URL MW_SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY ./tst_online
// Two accounts take turns on this "device", each with its own local copy,
// exactly as two people on two computers would. Skipped without a server.

#include <QDate>
#include <QDir>
#include <QSignalSpy>
#include <QSqlQuery>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QtTest>

#include "core/AppContext.h"
#include "models/ReviewsListModel.h"
#include "database/Database.h"

using namespace mw;

// A TCP relay to the real server that can be switched off and on, to play a
// network that goes away and comes back.
class Relay : public QTcpServer
{
public:
    QUrl target;
    QList<QTcpSocket*> sockets;
    void stop()
    {
        close();
        for (QTcpSocket* s : std::as_const(sockets)) s->abort();
        qDeleteAll(sockets);
        sockets.clear();
    }

protected:
    void incomingConnection(qintptr fd) override
    {
        auto* in = new QTcpSocket;
        auto* out = new QTcpSocket;
        in->setSocketDescriptor(fd);
        out->connectToHost(target.host(), target.port());
        sockets << in << out;
        connect(in, &QTcpSocket::readyRead, out, [in, out] { out->write(in->readAll()); });
        connect(out, &QTcpSocket::readyRead, in, [in, out] { in->write(out->readAll()); });
        connect(in, &QTcpSocket::disconnected, out, &QTcpSocket::disconnectFromHost);
        connect(out, &QTcpSocket::disconnected, in, &QTcpSocket::disconnectFromHost);
    }
};

class TestOnline : public QObject
{
    Q_OBJECT

    AppContext* app = nullptr;
    QString employerEmail, workerEmail;
    const QString password = "correct horse battery";
    QString jobTitle, adultJobTitle, runTag;

    bool waitUntil(const std::function<bool()>& cond, int ms = 20000)
    {
        QElapsedTimer t;
        t.start();
        while (!cond() && t.elapsed() < ms) QTest::qWait(50);
        return cond();
    }
    bool waitForAccount() { return waitUntil([this] { return !app->online()->working() && app->session()->loggedIn(); }); }
    bool sync()
    {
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

private slots:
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
        app->online()->createAccount("Online Café", employerEmail, password, "employer", 0);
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
    }

    void employerAcceptsAndMessages()
    {
        signIn(employerEmail);
        app->receivedApps()->refresh();
        QCOMPARE(app->receivedApps()->rowCount(), 1);
        const QVariantMap application = app->receivedApps()->get(0);
        QCOMPARE(application.value("workerName").toString(), QStringLiteral("Ema Testová"));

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
        // Employer starts and confirms the job (twice: a double click), then
        // reviews the worker; the worker reviews the employer. The server
        // accepts all of it, and records a single transaction.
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
        QVERIFY(app->reviews()->canReview(workerId, jobId));
        app->reviews()->addReview(workerId, jobId, 5, "Reliable and friendly");
        QVERIFY(!app->reviews()->canReview(workerId, jobId));
        QSignalSpy rejected(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected.count(), 0);

        signIn(workerEmail);
        QVERIFY(sync());
        app->myApplications()->refresh();
        QCOMPARE(app->myApplications()->get(0).value("status").toString(), QStringLiteral("completed"));
        const int localJob = app->myApplications()->get(0).value("jobId").toInt();
        QSqlQuery e("SELECT employer_id FROM jobs WHERE id = " + QString::number(localJob), Database::db());
        QVERIFY(e.next());
        const int employerId = e.value(0).toInt();
        ReviewsListModel mine;
        mine.setTargetUserId(app->session()->currentUserId());
        mine.refresh();
        QCOMPARE(mine.rowCount(), 1);
        QCOMPARE(mine.get(0).value("comment").toString(), QStringLiteral("Reliable and friendly"));
        QVERIFY(app->reviews()->canReview(employerId, localJob));
        app->reviews()->addReview(employerId, localJob, 4, "Clear instructions");
        QVERIFY(!app->reviews()->canReview(employerId, localJob));
        QSignalSpy rejected2(app->online()->engine(), &SyncEngine::rejected);
        QVERIFY(sync());
        QCOMPARE(rejected2.count(), 0);
        QSqlQuery r("SELECT remote_id FROM reviews WHERE reviewer_id = "
                    + QString::number(app->session()->currentUserId()), Database::db());
        QVERIFY(r.next() && !r.value(0).toString().isEmpty());
        QSqlQuery t("SELECT COUNT(*) FROM transactions", Database::db());
        QVERIFY(t.next());
        QCOMPARE(t.value(0).toInt(), 1);
    }

    void blockingIsEnforcedByTheServer()
    {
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
            QVERIFY(n.value("body").toString().startsWith("Comment Writer: Count me in"));
            QCOMPARE(n.value("linkId").toInt(), own);
        }
        QCOMPARE(comments, 1);
    }

    // Deleting a job used to happen on the employer's device only: the job
    // stayed open on the server and came back with the next sync.
    void deletedJobIsDeletedOnTheServer()
    {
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

    // Started while the server was unreachable, the app opened the cached copy
    // but never resumed the session: it stayed "Offline" and changes made
    // meanwhile were only pushed after a restart.
    void startedOfflineResyncsWhenTheNetworkIsBack()
    {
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
        QVERIFY(waitUntil([&] { return !first->working() && first->active(); }));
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
};

QTEST_MAIN(TestOnline)
#include "tst_online.moc"
