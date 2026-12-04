// App links after the rename: gigvanta:// is the scheme, and microwork://
// links shared with MicroWork 1.0.0 keep opening everywhere the app reads a
// link (shared rules, the one-window hand-off, OnlineService::openLink).

#include <QDir>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QtTest>

#include "controllers/LinkController.h"
#include "core/AppContext.h"
#include "core/AppLinks.h"
#include "database/Database.h"
#include "online/OnlineService.h"

using namespace mw;

namespace {
const QString kId = QStringLiteral("1d0a0295-8502-4a19-b3a9-b6d897e1dfba");
}

class TestLinks : public QObject
{
    Q_OBJECT

    // The reason OnlineService gives for a link it can't parse.
    QString rejectionFor(const QString& link)
    {
        QSignalSpy rejected(AppContext::instance()->online(), &OnlineService::rejected);
        AppContext::instance()->online()->openLink(link);
        return rejected.isEmpty() ? QString() : rejected.first().first().toString();
    }

private slots:
    void initTestCase()
    {
        QCoreApplication::setOrganizationName(QStringLiteral("GigvantaTest"));
        QCoreApplication::setApplicationName(QStringLiteral("GigvantaLinksTest"));
        QStandardPaths::setTestModeEnabled(true);
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)).removeRecursively();
        QVERIFY(Database::instance().open());
        QVERIFY(AppContext::instance()->online());
    }

    void bothSchemesAreAppLinks_data()
    {
        QTest::addColumn<QString>("link");
        QTest::addColumn<bool>("valid");
        QTest::addColumn<QString>("normalized");
        const QString job = QStringLiteral("gigvanta://job/") + kId;
        QTest::newRow("gigvanta job") << job << true << job;
        QTest::newRow("gigvanta profile, slash") << "gigvanta://profile/" + kId + "/" << true << "gigvanta://profile/" + kId;
        QTest::newRow("legacy job") << "microwork://job/" + kId << true << job;
        QTest::newRow("legacy, upper case") << "MicroWork://JOB/" + kId.toUpper() << true << job;
        QTest::newRow("gigvanta, upper case") << "GIGVANTA://job/" + kId << true << job;
        QTest::newRow("other kind") << "gigvanta://settings/" + kId << false << QString();
        QTest::newRow("short id") << QStringLiteral("gigvanta://job/1234") << false << QString();
        QTest::newRow("other scheme") << "https://job/" + kId << false << QString();
        QTest::newRow("look-alike scheme") << "gigvantax://job/" + kId << false << QString();
        QTest::newRow("trailing junk") << "microwork://job/" + kId + "?x=1" << false << QString();
        QTest::newRow("leading space") << " gigvanta://job/" + kId << false << QString();
    }

    void bothSchemesAreAppLinks()
    {
        QFETCH(QString, link);
        QFETCH(bool, valid);
        QFETCH(QString, normalized);
        QCOMPARE(links::isValid(link), valid);
        QCOMPARE(links::normalized(link), normalized);
    }

    void schemes()
    {
        QVERIFY(links::isAppScheme(u"gigvanta"));
        QVERIFY(links::isAppScheme(u"MICROWORK"));
        QVERIFY(!links::isAppScheme(u"https"));
        QVERIFY(!links::isAppScheme(u"gigvanta2"));
        QVERIFY(links::startsWithAppScheme(QStringLiteral("gigvanta:anything")));
        QVERIFY(links::startsWithAppScheme(QStringLiteral("MicroWork:x")));
        QVERIFY(!links::startsWithAppScheme(QStringLiteral("--open-link")));
    }

    void handOffKeepsLegacyLinks()
    {
        const QStringList args = { "gigvanta", "gigvanta://job/" + kId, "--flag", "microwork://profile/" + kId,
                                   "https://example.com" };
        QCOMPARE(LinkController::linkArguments(args),
                 (QStringList{ "gigvanta://job/" + kId, "microwork://profile/" + kId }));
        // The single-window server is Gigvanta's own (MicroWork used another name).
        QVERIFY(LinkController::serverName(QStringLiteral("/data")).startsWith(QStringLiteral("Gigvanta-")));
    }

    void onlineServiceAcceptsBothSchemes()
    {
        const QString invalid = rejectionFor(QStringLiteral("gigvanta://job/nope"));
        QCOMPARE(invalid, QStringLiteral("That link isn't valid."));
        // A valid link gets past parsing: whatever happens next (no server
        // configured, or not signed in), it isn't called invalid.
        for (const QString& link : { "gigvanta://job/" + kId, "microwork://job/" + kId, "MICROWORK://profile/" + kId }) {
            const QString reason = rejectionFor(link);
            QVERIFY2(reason != invalid, qPrintable(link));
        }
        QCOMPARE(rejectionFor(QStringLiteral("microwork://settings/") + kId), invalid);
    }
};

QTEST_MAIN(TestLinks)
#include "tst_links.moc"
