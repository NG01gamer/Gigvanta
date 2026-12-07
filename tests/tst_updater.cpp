// Tests the launcher's update rules and the macOS in-place bundle swap.
// The swap is exercised with fake .app folders, so it runs on Linux and macOS.
// Also: links in both schemes, update.json as make_update_manifest.py writes
// it for the Gigvanta asset names, and the rename of a bundle that MicroWork
// 1.0.0's launcher updated in place. And the splash (launcher/Launcher.qml)
// with a real Updater against a local manifest server: its messages, its
// Skip button and when the app starts.

#include <QAccessible>
#include <QDir>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <cstring>
#include <memory>
#include <QJsonDocument>
#include <QJsonObject>
#include <QFile>
#include <QFontDatabase>
#include <QProcess>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickItem>
#include <QQuickWindow>
#include <QScopeGuard>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTimer>
#include <QtTest>

#include "Updater.h"

// Serves the update manifest at /update.json; at /slow, a download that
// starts and then never finishes (so the splash stays on "Downloading"); and
// at /drip, the whole download in five pieces 150 ms apart (its checksum
// doesn't match the manifest's, so the update then fails verification).
class ManifestServer : public QTcpServer
{
public:
    QByteArray manifest;
    explicit ManifestServer(QObject* parent = nullptr) : QTcpServer(parent)
    {
        listen(QHostAddress::LocalHost);
        connect(this, &QTcpServer::newConnection, this, [this] {
            while (QTcpSocket* socket = nextPendingConnection()) {
                connect(socket, &QTcpSocket::readyRead, socket, [this, socket] {
                    const QByteArray request = socket->readAll();
                    if (request.startsWith("GET /slow")) {
                        socket->write("HTTP/1.1 200 OK\r\nContent-Length: 1000000\r\n\r\n");
                        socket->write(QByteArray(1000, 'x'));
                        return;
                    }
                    if (request.startsWith("GET /drip")) {
                        socket->write("HTTP/1.1 200 OK\r\nContent-Length: 1000000\r\n\r\n");
                        auto* timer = new QTimer(socket);
                        connect(timer, &QTimer::timeout, socket, [socket, timer, sent = 0]() mutable {
                            socket->write(QByteArray(200000, 'x'));
                            if (++sent == 5) timer->stop();
                        });
                        timer->start(150);
                        return;
                    }
                    socket->write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
                                  + QByteArray::number(manifest.size()) + "\r\nConnection: close\r\n\r\n" + manifest);
                    socket->disconnectFromHost();
                });
            }
        });
    }
    QUrl url(const QString& path) const { return QUrl(QStringLiteral("http://127.0.0.1:%1%2").arg(serverPort()).arg(path)); }
    // Version 9.9.9, with (when `download` is set) an asset for every platform.
    void offer(const QString& download = {})
    {
        QJsonObject m{ { "version", "9.9.9" } };
        if (!download.isEmpty()) {
            const QJsonObject asset{ { "url", download }, { "sha256", QString(64, QLatin1Char('a')) }, { "size", 1000000 } };
            m.insert("windows", asset);
            m.insert("macos", asset);
            m.insert("linux", asset);
        }
        manifest = QJsonDocument(m).toJson();
    }
};

class TestUpdater : public QObject
{
    Q_OBJECT

    QStringList* m_record = nullptr;   // where record() puts the splash's announcements

public slots:
    void record(const QString& text)
    {
        if (m_record) m_record->append(text);
    }

private:

    // The launcher's splash, bound to `updater` as launcher/main.cpp does.
    static std::unique_ptr<QQmlApplicationEngine> loadSplash(Updater* updater)
    {
        // The splash's own fonts: how long a line runs depends on them.
        static const bool fonts = [] {
            for (const char* file : { "Inter-Regular.ttf", "Inter-Medium.ttf", "SpaceGrotesk-Bold.ttf" })
                QFontDatabase::addApplicationFont(QStringLiteral(MW_SOURCE_DIR "/assets/fonts/") + QLatin1String(file));
            // Every Qt Quick Text looks up the application's default font on
            // its first layout. Under QT_QPA_PLATFORM=offscreen that is the
            // offscreen platform's "Sans Serif", a family macOS doesn't have:
            // Qt then scans all fonts for an alias and warns ("Populating font
            // family aliases took 100 ms"), which failOnWarning turns into a
            // failure. The real launcher gets the system's own font there.
            // Use a family that exists everywhere instead.
            QGuiApplication::setFont(QFont(QStringLiteral("Inter")));
            return true;
        }();
        Q_UNUSED(fonts);
        QTest::failOnWarning(QRegularExpression(QStringLiteral(".*")));   // e.g. a QML error in the splash
        auto engine = std::make_unique<QQmlApplicationEngine>();
        engine->rootContext()->setContextProperty(QStringLiteral("updater"), updater);
        engine->rootContext()->setContextProperty(QStringLiteral("headingFamily"), QStringLiteral("Space Grotesk"));
        engine->rootContext()->setContextProperty(QStringLiteral("bodyFamily"), QStringLiteral("Inter"));
        engine->rootContext()->setContextProperty(QStringLiteral("reduceMotion"), true);
        engine->load(QUrl::fromLocalFile(QStringLiteral(MW_SOURCE_DIR "/launcher/Launcher.qml")));
        return engine;
    }

    static void writeFile(const QString& path, const QByteArray& data)
    {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(data);
    }

    // Minimal Gigvanta.app: Info.plist with a version, launcher, app, marker,
    // and the microwork-launcher symlink CMakeLists.txt adds for 1.0.0.
    static void makeBundle(const QString& bundle, const QString& version, bool withLauncher = true)
    {
        writeFile(bundle + "/Contents/Info.plist",
                  "<plist><dict><key>CFBundleShortVersionString</key>\n  <string>"
                  + version.toUtf8() + "</string></dict></plist>");
        writeFile(bundle + "/Contents/MacOS/Gigvanta", "app " + version.toUtf8());
        if (withLauncher) {
            writeFile(bundle + "/Contents/MacOS/gigvanta-launcher", "launcher");
            QFile::link("gigvanta-launcher", bundle + "/Contents/MacOS/microwork-launcher");
        }
        writeFile(bundle + "/Contents/Resources/marker.txt", version.toUtf8());
    }

    // What MicroWork 1.0.0 installed: MicroWork.app with its own launcher.
    static void makeLegacyBundle(const QString& bundle, const QString& version)
    {
        writeFile(bundle + "/Contents/Info.plist",
                  "<plist><dict><key>CFBundleShortVersionString</key>\n  <string>"
                  + version.toUtf8() + "</string></dict></plist>");
        writeFile(bundle + "/Contents/MacOS/MicroWork", "app " + version.toUtf8());
        writeFile(bundle + "/Contents/MacOS/microwork-launcher", "launcher");
        writeFile(bundle + "/Contents/Resources/marker.txt", version.toUtf8());
    }

    static QString zipBundle(const QString& workDir, const QString& bundleName, const QString& zipName)
    {
        QProcess zip;
        zip.setWorkingDirectory(workDir);
        zip.start("zip", { "-qry", zipName, bundleName });   // -y: keep symlinks, like ditto
        if (!zip.waitForFinished(30000) || zip.exitCode() != 0) return {};
        return QDir(workDir).filePath(zipName);
    }

    static QString marker(const QString& bundle)
    {
        QFile f(bundle + "/Contents/Resources/marker.txt");
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
    }

private slots:
    void initTestCase()
    {
        // The update check compares with this version; test mode keeps the
        // updates folder and lock file out of the real data folder.
        QCoreApplication::setApplicationVersion(QStringLiteral("1.0.0"));
        QStandardPaths::setTestModeEnabled(true);
    }

    void versionComparison()
    {
        QVERIFY(Updater::isNewer("1.0.1", "1.0.0"));
        QVERIFY(Updater::isNewer("1.10.0", "1.9.9"));
        QVERIFY(!Updater::isNewer("1.0.0", "1.0.0"));
        QVERIFY(!Updater::isNewer("0.9.0", "1.0.0"));
        QVERIFY(!Updater::isNewer("1.1", "1.0.0"));        // not MAJOR.MINOR.PATCH
        QVERIFY(!Updater::isNewer("v1.2.0", "1.0.0"));
        QVERIFY(!Updater::isNewer("", "1.0.0"));
    }

    void onlyHttpsOrLocalhost()
    {
        QVERIFY(Updater::isAllowedUrl(QUrl("https://github.com/a/b/releases/latest/download/update.json")));
        QVERIFY(Updater::isAllowedUrl(QUrl("http://127.0.0.1:8000/update.json")));
        QVERIFY(!Updater::isAllowedUrl(QUrl("http://example.com/update.json")));
        QVERIFY(!Updater::isAllowedUrl(QUrl("ftp://example.com/x")));
        QVERIFY(!Updater::isAllowedUrl(QUrl("file:///etc/passwd")));
        QVERIFY(!Updater::isAllowedUrl(QUrl()));
    }

    void validLinksOnly()
    {
        const QString id = QStringLiteral("1d0a0295-8502-4a19-b3a9-b6d897e1dfba");
        QVERIFY(Updater::isLink("gigvanta://job/" + id));
        QVERIFY(Updater::isLink("gigvanta://profile/" + id + "/"));
        QVERIFY(Updater::isLink("Gigvanta://JOB/" + id.toUpper()));
        QVERIFY(!Updater::isLink("gigvanta://job/x"));
        QVERIFY(!Updater::isLink("gigvanta://job/" + id + "\" --manifest=https://evil.example/u.json"));
        // Links shared before the rename.
        QVERIFY(Updater::isLink("microwork://job/" + id));
        QVERIFY(Updater::isLink("microwork://profile/" + id + "/"));
        QVERIFY(Updater::isLink("MicroWork://JOB/" + id.toUpper()));
        QVERIFY(!Updater::isLink("microwork://job/x"));
        QVERIFY(!Updater::isLink("microwork://settings/" + id));
        QVERIFY(!Updater::isLink("microwork://job/" + id + "\" --manifest=https://evil.example/u.json"));
        QVERIFY(!Updater::isLink(" microwork://job/" + id));
    }

    void linkLaunchIgnoresOptions_data()
    {
        QTest::addColumn<QStringList>("args");
        QTest::addColumn<bool>("forLink");
        QTest::addColumn<QString>("link");
        const QString l = QStringLiteral("gigvanta://job/1d0a0295-8502-4a19-b3a9-b6d897e1dfba");
        const QString legacy = QStringLiteral("microwork://job/1d0a0295-8502-4a19-b3a9-b6d897e1dfba");
        QTest::newRow("normal start") << QStringList{} << false << QString();
        QTest::newRow("legacy link") << QStringList{ "--open-link", legacy } << true << legacy;
        QTest::newRow("legacy, old registration") << QStringList{ legacy } << true << legacy;
        QTest::newRow("smuggled, gigvanta scheme") << QStringList{ "gigvanta:x", "--manifest=https://evil.example/u" }
                                                   << true << QString();
        QTest::newRow("options only") << QStringList{ "--manifest", "http://127.0.0.1:1/x", "--dry-run" } << false << QString();
        QTest::newRow("open-link") << QStringList{ "--open-link", l } << true << l;
        QTest::newRow("old registration") << QStringList{ l } << true << l;
        QTest::newRow("with --") << QStringList{ "--open-link", "--", l } << true << l;
        // A quote in the clicked link splits it into extra arguments.
        QTest::newRow("smuggled manifest") << QStringList{ "--open-link", l, "--manifest", "http://127.0.0.1:1/x" }
                                           << true << QString();
        QTest::newRow("smuggled, old registration") << QStringList{ "microwork:x", "--manifest=https://evil.example/u" }
                                                    << true << QString();
        QTest::newRow("bad link") << QStringList{ "--open-link", "microwork://job/x" } << true << QString();
        QTest::newRow("two links") << QStringList{ "--open-link", l, l } << true << QString();
        QTest::newRow("only the flag") << QStringList{ "--open-link" } << true << QString();
    }

    void linkLaunchIgnoresOptions()
    {
        QFETCH(QStringList, args);
        QFETCH(bool, forLink);
        QFETCH(QString, link);
        QString got = QStringLiteral("unset");
        QCOMPARE(Updater::parseLinkLaunch(args, &got), forLink);
        if (forLink) QCOMPARE(got, link);
    }

    void detectsBundles()
    {
        QCOMPARE(Updater::bundlePath("/Applications/Gigvanta.app/Contents/MacOS"),
                 QStringLiteral("/Applications/Gigvanta.app"));
        QCOMPARE(Updater::bundlePath("/Applications/MicroWork.app/Contents/MacOS"),
                 QStringLiteral("/Applications/MicroWork.app"));
        QVERIFY(Updater::bundlePath("/usr/local/bin").isEmpty());
        QVERIFY(Updater::bundlePath("/Applications/Gigvanta/Contents/MacOS").isEmpty());
    }

    void swapsBundleInPlace_data()
    {
        QTest::addColumn<QString>("zipVersion");
        QTest::addColumn<bool>("withLauncher");
        QTest::addColumn<bool>("corruptZip");
        QTest::addColumn<bool>("expectSwap");
        QTest::newRow("valid update")     << "1.1.0" << true  << false << true;
        QTest::newRow("wrong version")    << "1.2.0" << true  << false << false;
        QTest::newRow("missing launcher") << "1.1.0" << false << false << false;
        QTest::newRow("corrupt archive")  << "1.1.0" << true  << true  << false;
    }

    void swapsBundleInPlace()
    {
        if (QStandardPaths::findExecutable("zip").isEmpty()
            || (QStandardPaths::findExecutable("unzip").isEmpty() && QStandardPaths::findExecutable("ditto").isEmpty()))
            QSKIP("zip/unzip (or ditto) not available");
        QFETCH(QString, zipVersion);
        QFETCH(bool, withLauncher);
        QFETCH(bool, corruptZip);
        QFETCH(bool, expectSwap);

        QTemporaryDir tmp;
        const QString apps = tmp.filePath("Applications");
        const QString installed = apps + "/Gigvanta.app";
        makeBundle(installed, "1.0.0");

        const QString build = tmp.filePath("build");
        makeBundle(build + "/Gigvanta.app", zipVersion, withLauncher);
        QString zip = zipBundle(build, "Gigvanta.app", "update.zip");
        QVERIFY(!zip.isEmpty());
        if (corruptZip) writeFile(zip, "not a zip file");

        QString error;
        const bool swapped = Updater::swapBundle(zip, installed, "1.1.0", &error);
        QCOMPARE(swapped, expectSwap);
        if (expectSwap) {
            QCOMPARE(marker(installed), QStringLiteral("1.1.0"));
            QCOMPARE(Updater::bundleVersion(installed), QStringLiteral("1.1.0"));
        } else {
            QVERIFY2(!error.isEmpty(), "a failed swap must say why");
            QCOMPARE(marker(installed), QStringLiteral("1.0.0"));   // original untouched
        }
        // Nothing but the app is left behind (the staging folder is removed).
        QCOMPARE(QDir(apps).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot),
                 QStringList{ "Gigvanta.app" });
    }

    // MicroWork 1.0.0's launcher swaps the downloaded Gigvanta.app in where
    // MicroWork.app was (its swapBundle is the one above, with
    // "microwork-launcher" as the file it checks). The new bundle passes that
    // check through its symlink, keeps the old folder name, and the new
    // launcher then renames it.
    void legacyBundleGetsItsNewName()
    {
        if (QStandardPaths::findExecutable("zip").isEmpty() || QStandardPaths::findExecutable("unzip").isEmpty())
            QSKIP("zip/unzip not available");
        QTemporaryDir tmp;
        const QString apps = tmp.filePath("Applications");
        const QString legacy = apps + "/MicroWork.app";
        makeLegacyBundle(legacy, "1.0.0");

        const QString build = tmp.filePath("build");
        makeBundle(build + "/Gigvanta.app", "1.1.0");
        // ditto/zip keep the symlink, so 1.0.0's existence check finds it.
        const QString zip = zipBundle(build, "Gigvanta.app", "Gigvanta-macOS.zip");
        QVERIFY(!zip.isEmpty());
        QProcess unzip;
        unzip.start("unzip", { "-q", zip, "-d", tmp.filePath("check") });
        QVERIFY(unzip.waitForFinished(30000) && unzip.exitCode() == 0);
        QVERIFY(QFileInfo(tmp.filePath("check/Gigvanta.app/Contents/MacOS/microwork-launcher")).isSymLink());
        QVERIFY(QFileInfo::exists(tmp.filePath("check/Gigvanta.app/Contents/MacOS/microwork-launcher")));

        // The swap itself, by today's code standing in for 1.0.0's (same steps).
        QString error;
        QVERIFY2(Updater::swapBundle(zip, legacy, "1.1.0", &error), qPrintable(error));
        QCOMPARE(marker(legacy), QStringLiteral("1.1.0"));   // Gigvanta now lives in MicroWork.app

        // The new launcher's first start renames it.
        const QString renamed = Updater::adoptBundleName(legacy);
        QCOMPARE(renamed, apps + "/Gigvanta.app");
        QCOMPARE(marker(renamed), QStringLiteral("1.1.0"));
        QCOMPARE(QDir(apps).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot),
                 QStringList{ "Gigvanta.app" });
        QCOMPARE(Updater::adoptBundleName(renamed), renamed);   // nothing more to do
    }

    // Stand-in for the Trash: moves the bundle into <its folder>/../Trash.
    static bool fakeTrash(const QString& path)
    {
        const QFileInfo info(path);
        const QString trash = QDir(info.absolutePath()).filePath("../Trash");
        QDir().mkpath(trash);
        return QDir().rename(info.absoluteFilePath(), QDir(trash).filePath(info.fileName()));
    }
    static QStringList apps(const QString& dir)
    {
        return QDir(dir).entryList(QDir::Dirs | QDir::NoDotAndDotDot);
    }

    void adoptBundleNameKeepsOneCopy()
    {
        Updater::setTrashFunction(&fakeTrash);
        const auto restore = qScopeGuard([] { Updater::setTrashFunction(nullptr); });

        {   // Gigvanta.app dragged in from the disk image; MicroWork.app then
            // updated itself to the same version: MicroWork.app goes, and the
            // launcher carries on with Gigvanta.app.
            QTemporaryDir tmp;
            const QString dir = tmp.filePath("Applications");
            makeLegacyBundle(dir + "/MicroWork.app", "1.1.0");
            QDir(dir + "/MicroWork.app/Contents/MacOS").rename("MicroWork", "Gigvanta");
            makeBundle(dir + "/Gigvanta.app", "1.1.0");
            QCOMPARE(Updater::adoptBundleName(dir + "/MicroWork.app"), dir + "/Gigvanta.app");
            QCOMPARE(apps(dir), QStringList{ "Gigvanta.app" });
            QVERIFY(QFileInfo::exists(tmp.filePath("Trash/MicroWork.app")));
        }
        {   // Gigvanta.app starts beside an untouched MicroWork 1.0.0.
            QTemporaryDir tmp;
            const QString dir = tmp.filePath("Applications");
            makeLegacyBundle(dir + "/MicroWork.app", "1.0.0");
            makeBundle(dir + "/Gigvanta.app", "1.1.0");
            QCOMPARE(Updater::adoptBundleName(dir + "/Gigvanta.app"), dir + "/Gigvanta.app");
            QCOMPARE(apps(dir), QStringList{ "Gigvanta.app" });
            QCOMPARE(marker(dir + "/Gigvanta.app"), QStringLiteral("1.1.0"));
        }
        {   // MicroWork.app holds a newer Gigvanta than Gigvanta.app: the older
            // Gigvanta.app goes and the newer copy takes the name.
            QTemporaryDir tmp;
            const QString dir = tmp.filePath("Applications");
            makeLegacyBundle(dir + "/MicroWork.app", "1.2.0");
            makeBundle(dir + "/Gigvanta.app", "1.1.0");
            // Started as Gigvanta.app: leave it to the newer copy.
            QCOMPARE(Updater::adoptBundleName(dir + "/Gigvanta.app"), dir + "/Gigvanta.app");
            QCOMPARE(apps(dir), (QStringList{ "Gigvanta.app", "MicroWork.app" }));
            QCOMPARE(Updater::adoptBundleName(dir + "/MicroWork.app"), dir + "/Gigvanta.app");
            QCOMPARE(apps(dir), QStringList{ "Gigvanta.app" });
            QCOMPARE(marker(dir + "/Gigvanta.app"), QStringLiteral("1.2.0"));
        }
        {   // Something else called MicroWork.app, or a bundle without a
            // readable version, is never touched.
            QTemporaryDir tmp;
            const QString dir = tmp.filePath("Applications");
            QDir().mkpath(dir + "/MicroWork.app/Contents");
            makeBundle(dir + "/Gigvanta.app", "1.1.0");
            QCOMPARE(Updater::adoptBundleName(dir + "/Gigvanta.app"), dir + "/Gigvanta.app");
            QCOMPARE(apps(dir), (QStringList{ "Gigvanta.app", "MicroWork.app" }));
            makeLegacyBundle(dir + "/MicroWork.app", "");
            QCOMPARE(Updater::adoptBundleName(dir + "/MicroWork.app"), dir + "/MicroWork.app");
            QCOMPARE(apps(dir), (QStringList{ "Gigvanta.app", "MicroWork.app" }));
        }
        {   // Moving to the Trash fails: both stay, nothing is lost.
            Updater::setTrashFunction([](const QString&) { return false; });
            QTemporaryDir tmp;
            const QString dir = tmp.filePath("Applications");
            makeLegacyBundle(dir + "/MicroWork.app", "1.1.0");
            makeBundle(dir + "/Gigvanta.app", "1.1.0");
            QCOMPARE(Updater::adoptBundleName(dir + "/MicroWork.app"), dir + "/MicroWork.app");
            QCOMPARE(apps(dir), (QStringList{ "Gigvanta.app", "MicroWork.app" }));
        }
        // Only bundles called MicroWork.app or Gigvanta.app are looked at.
        QTemporaryDir tmp;
        QCOMPARE(Updater::adoptBundleName(tmp.filePath("Other.app")), tmp.filePath("Other.app"));
    }

    void readsTheManifest()
    {
        const QByteArray sha(64, 'a');
        const QString base = QStringLiteral("https://github.com/NG01gamer/microwork/releases/download/v1.1.0/");
        const QJsonObject manifest{
            { "version", "1.1.0" },
            { "published", "2026-12-04T10:00:00Z" },
            { "notes", "https://github.com/NG01gamer/microwork/releases/tag/v1.1.0" },
            { "page", "https://ng01gamer.github.io/microwork/" },
            { "windows", QJsonObject{ { "url", base + "Gigvanta-Setup.exe" },
                                      { "sha256", QString::fromLatin1(sha.toUpper()) }, { "size", 52428800 } } },
            { "macos", QJsonObject{ { "url", base + "Gigvanta-macOS.zip" },
                                    { "sha256", QString::fromLatin1(sha) }, { "size", 104857600 } } },
        };
        const QByteArray json = QJsonDocument(manifest).toJson();
        const auto win = Updater::parseManifest(json, "windows");
        QVERIFY(win.ok);
        QCOMPARE(win.version, QStringLiteral("1.1.0"));
        QCOMPARE(win.url.fileName(), QStringLiteral("Gigvanta-Setup.exe"));
        QCOMPARE(win.sha256, QString::fromLatin1(sha));   // lower-cased
        QCOMPARE(win.size, 52428800);
        QCOMPARE(win.page, QUrl("https://ng01gamer.github.io/microwork/"));
        const auto mac = Updater::parseManifest(json, "macos");
        QVERIFY(mac.ok);
        QCOMPARE(mac.url.fileName(), QStringLiteral("Gigvanta-macOS.zip"));
        QVERIFY(Updater::isNewer(mac.version, "1.0.0"));   // what a 1.0.0 launcher decides

        // Linux has no asset: not installable, except as a dry run's fallback.
        QVERIFY(!Updater::parseManifest(json, "linux").ok);
        QCOMPARE(Updater::parseManifest(json, "linux", true).url.fileName(), QStringLiteral("Gigvanta-Setup.exe"));

        // Unsafe or incomplete assets are refused.
        const QString hex(64, QLatin1Char('a'));
        auto with = [](const QString& url, const QString& sha256, qint64 size) {
            const QJsonObject m{ { "version", "1.1.0" },
                                 { "windows", QJsonObject{ { "url", url }, { "sha256", sha256 }, { "size", size } } } };
            return Updater::parseManifest(QJsonDocument(m).toJson(), "windows").ok;
        };
        QVERIFY(with("https://example.com/Gigvanta-Setup.exe", hex, 1));
        QVERIFY(!with("http://example.com/Gigvanta-Setup.exe", hex, 1));
        QVERIFY(!with("https://example.com/Gigvanta-Setup.exe", "abc", 1));
        QVERIFY(!with("https://example.com/Gigvanta-Setup.exe", hex, 0));
        QVERIFY(!with("https://example.com/Gigvanta-Setup.exe", hex, 600000000));
        QVERIFY(!Updater::parseManifest("not json", "windows").ok);
    }

    // Regression: the splash cut its messages off after one line ("Version
    // 9.9.9 is available. Download it from the Gigvanta web..."), and they
    // are the only place the person learns about an update.
    void splashShowsTheWholeMessage()
    {
        ManifestServer server;
        server.offer();
        Updater::Options options;
        options.manifestUrl = server.url("/update.json");
        options.dryRun = true;
        Updater updater(options);
        auto engine = loadSplash(&updater);
        QCOMPARE(engine->rootObjects().size(), 1);
        auto* window = qobject_cast<QQuickWindow*>(engine->rootObjects().constFirst());
        QSignalSpy finished(&updater, &Updater::finished);
        updater.start();
        QVERIFY(finished.wait(10000));
        QVERIFY(updater.detail().startsWith("Version 9.9.9 is available."));

        auto* detail = window->findChild<QQuickItem*>("detailText");
        QVERIFY(detail);
        QCOMPARE(detail->property("text").toString(), updater.detail());
        QVERIFY2(!detail->property("truncated").toBool(), "the message is cut off");
        QVERIFY(detail->property("lineCount").toInt() >= 2);
        const QRectF box = detail->mapRectToScene(QRectF(0, 0, detail->width(), detail->height()));
        QVERIFY2(box.bottom() <= window->height() && box.top() >= 0, "the message runs out of the splash");
        QAccessibleInterface* status = QAccessible::queryAccessibleInterface(window->findChild<QQuickItem*>("statusText"));
        QVERIFY(status);
        QVERIFY2(status->text(QAccessible::Name).contains(updater.detail()), "a screen reader isn't told the message");
    }

    // Regression: "Skip for now" (shown while an update downloads) only
    // worked with a mouse and had no role or name for a screen reader.
    void skipWorksFromTheKeyboard_data()
    {
        QTest::addColumn<int>("key");
        QTest::newRow("Return") << int(Qt::Key_Return);
        QTest::newRow("Enter") << int(Qt::Key_Enter);
        QTest::newRow("Space") << int(Qt::Key_Space);
        QTest::newRow("Escape") << int(Qt::Key_Escape);
    }
    void skipWorksFromTheKeyboard()
    {
        QFETCH(int, key);
        ManifestServer server;
        server.offer(server.url("/slow").toString());
        Updater::Options options;
        options.manifestUrl = server.url("/update.json");
        options.dryRun = true;
        Updater updater(options);
        auto engine = loadSplash(&updater);
        QCOMPARE(engine->rootObjects().size(), 1);
        auto* window = qobject_cast<QQuickWindow*>(engine->rootObjects().constFirst());
        QSignalSpy finished(&updater, &Updater::finished);
        updater.start();
        QTRY_VERIFY_WITH_TIMEOUT(updater.canSkip(), 10000);

        auto* skip = window->findChild<QQuickItem*>("skipButton");
        QVERIFY(skip);
        QTRY_VERIFY(skip->isVisible());
        QVERIFY(skip->activeFocusOnTab());
        QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(skip);
        QVERIFY(a11y);
        QCOMPARE(a11y->role(), QAccessible::Button);
        QCOMPARE(a11y->text(QAccessible::Name), QStringLiteral("Skip update"));
        QTRY_COMPARE(window->activeFocusItem(), skip);
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));

        QTest::keyClick(window, Qt::Key(key));
        QTRY_COMPARE(finished.size(), 1);
        QCOMPARE(updater.status(), QStringLiteral("Starting Gigvanta…"));
    }

    // Regression: the app was started at the same moment as the message
    // that an update is out (or failed), so its window covered the splash
    // within half a second. The message now shows on its own first.
    void messageShowsBeforeTheAppStarts()
    {
#if defined(Q_OS_WIN)
        QSKIP("uses a shell script as the app");
#else
        QTemporaryDir dir;
        const QString started = dir.filePath("started");
        writeFile(dir.filePath("gigvanta"), "#!/bin/sh\ntouch '" + started.toUtf8() + "'\n");
        QFile(dir.filePath("gigvanta")).setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        Updater::setAppDir(dir.path());
        auto restore = qScopeGuard([] { Updater::setAppDir({}); });

        ManifestServer server;
        server.offer();   // no download for this platform: the person is told
        Updater::Options options;
        options.manifestUrl = server.url("/update.json");
        Updater updater(options);
        QSignalSpy finished(&updater, &Updater::finished);
        updater.start();
        QTRY_VERIFY_WITH_TIMEOUT(updater.detail().startsWith("Version 9.9.9 is available."), 10000);
        QTest::qWait(1500);
        QVERIFY2(!QFile::exists(started), "the app started while the message was still showing");
        QVERIFY(finished.isEmpty());
        QVERIFY(finished.wait(10000));
        QTRY_VERIFY(QFile::exists(started));
        QCOMPARE(finished.constFirst().constFirst().toInt(), 0);
#endif
    }

    // Regression: during the message the app waited on a timer, so closing
    // the splash then (Alt+F4, the taskbar's Close window) quit the launcher
    // and Gigvanta never opened; Escape, Return and clicks did nothing. Each
    // of them now opens the app at once.
    void dismissingTheMessageOpensTheAppNow_data()
    {
        QTest::addColumn<QString>("how");
        QTest::newRow("close") << QStringLiteral("close");
        QTest::newRow("Escape") << QStringLiteral("Escape");
        QTest::newRow("Return") << QStringLiteral("Return");
        QTest::newRow("click") << QStringLiteral("click");
    }
    void dismissingTheMessageOpensTheAppNow()
    {
#if defined(Q_OS_WIN)
        QSKIP("uses a shell script as the app");
#else
        QFETCH(QString, how);
        QTemporaryDir dir;
        const QString started = dir.filePath("started");
        writeFile(dir.filePath("gigvanta"), "#!/bin/sh\ntouch '" + started.toUtf8() + "'\n");
        QFile(dir.filePath("gigvanta")).setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        Updater::setAppDir(dir.path());
        auto restore = qScopeGuard([] { Updater::setAppDir({}); });
        // The real launcher quits when its only window closes; keep the test running.
        QGuiApplication::setQuitOnLastWindowClosed(false);
        auto quitting = qScopeGuard([] { QGuiApplication::setQuitOnLastWindowClosed(true); });

        ManifestServer server;
        server.offer();   // no download for this platform: the person is told
        Updater::Options options;
        options.manifestUrl = server.url("/update.json");
        Updater updater(options);
        auto engine = loadSplash(&updater);
        QCOMPARE(engine->rootObjects().size(), 1);
        auto* window = qobject_cast<QQuickWindow*>(engine->rootObjects().constFirst());
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));
        updater.start();
        QTRY_VERIFY_WITH_TIMEOUT(updater.detail().startsWith("Version 9.9.9 is available."), 10000);
        QTest::qWait(300);
        QVERIFY(!QFile::exists(started));

        QElapsedTimer clock;
        clock.start();
        if (how == "close")
            window->close();   // what the window manager's Close does
        else if (how == "Escape")
            QTest::keyClick(window, Qt::Key_Escape);
        else if (how == "Return")
            QTest::keyClick(window, Qt::Key_Return);
        else
            QTest::mouseClick(window, Qt::LeftButton, {}, QPoint(window->width() / 2, 40));
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(started), 3000);
        QVERIFY2(clock.elapsed() < 2500, "the app only started when the message timed out");
        QSignalSpy finished(&updater, &Updater::finished);
        QVERIFY(finished.wait(5000));
        QCOMPARE(finished.constFirst().constFirst().toInt(), 0);
        QTest::qWait(4500);   // the message's own timer must not start it a second time
        QVERIFY(QFile::remove(started));
        QTest::qWait(200);
        QVERIFY2(!QFile::exists(started), "the app was started twice");
#endif
    }

    // Regression: every download progress tick (each ~100 KB) was announced
    // to screen readers ("Downloading Gigvanta 9.9.9 0.1 of 480.0 MB", ...),
    // burying everything else. Only new statuses and messages are announced;
    // the accessible name still carries the progress.
    void progressIsNotAnnouncedOnEveryTick()
    {
        ManifestServer server;
        server.offer(server.url("/drip").toString());
        Updater::Options options;
        options.manifestUrl = server.url("/update.json");
        options.dryRun = true;
        Updater updater(options);
        auto engine = loadSplash(&updater);
        QCOMPARE(engine->rootObjects().size(), 1);
        auto* window = qobject_cast<QQuickWindow*>(engine->rootObjects().constFirst());
        auto* status = window->findChild<QQuickItem*>("statusText");
        QVERIFY(status);
        QStringList announced;
        QStringList names;
        connect(status, SIGNAL(announced(QString)), this, SLOT(record(QString)));
        m_record = &announced;
        auto stop = qScopeGuard([this] { m_record = nullptr; });
        QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(status);
        QVERIFY(a11y);
        QSignalSpy finished(&updater, &Updater::finished);
        int ticks = 0;
        connect(&updater, &Updater::changed, this, [&] {
            if (updater.progress() > 0) {
                ++ticks;
                names << a11y->text(QAccessible::Name);
            }
        });
        QTest::ignoreMessage(QtWarningMsg, QRegularExpression("Launcher: update download failed.*"));
        updater.start();
        QVERIFY(finished.wait(10000));
        QVERIFY2(ticks >= 3, qPrintable(QStringLiteral("only %1 progress updates").arg(ticks)));
        QVERIFY2(names.constLast().contains(QStringLiteral(" MB")), qPrintable(names.constLast()));
        for (const QString& text : std::as_const(announced))
            QVERIFY2(!text.contains(QStringLiteral(" MB")), qPrintable("progress announced: " + announced.join(" | ")));
        QVERIFY2(announced.size() <= 3, qPrintable(announced.join(" | ")));
        QVERIFY2(announced.constLast().contains(QStringLiteral("couldn't be verified")),
                 qPrintable(announced.join(" | ")));
    }

    // installer/make_update_manifest.py, run on files with the release's
    // names, writes a manifest this launcher (and 1.0.0's, which reads the
    // same keys) accepts, pointing at those files.
    void manifestScriptWritesWhatTheLauncherReads()
    {
        const QString python = QStandardPaths::findExecutable("python3");
        if (python.isEmpty()) QSKIP("python3 not available");
        QTemporaryDir tmp;
        writeFile(tmp.filePath("Gigvanta-Setup.exe"), "installer bytes");
        writeFile(tmp.filePath("Gigvanta-macOS.zip"), "zip bytes");
        QProcess script;
        script.start(python, { "-I", QStringLiteral(MW_SOURCE_DIR) + "/installer/make_update_manifest.py",
                               "--version", "1.1.0", "--repo", "NG01gamer/microwork", "--tag", "v1.1.0",
                               "--windows", tmp.filePath("Gigvanta-Setup.exe"),
                               "--macos", tmp.filePath("Gigvanta-macOS.zip") });
        QVERIFY(script.waitForFinished(30000));
        QCOMPARE(script.exitCode(), 0);
        const QByteArray json = script.readAllStandardOutput();

        const auto win = Updater::parseManifest(json, "windows");
        QVERIFY2(win.ok, json.constData());
        QCOMPARE(win.url, QUrl("https://github.com/NG01gamer/microwork/releases/download/v1.1.0/Gigvanta-Setup.exe"));
        QCOMPARE(win.size, qint64(strlen("installer bytes")));
        QCOMPARE(win.sha256, QString::fromLatin1(QCryptographicHash::hash("installer bytes", QCryptographicHash::Sha256).toHex()));
        const auto mac = Updater::parseManifest(json, "macos");
        QVERIFY(mac.ok);
        QCOMPARE(mac.url.fileName(), QStringLiteral("Gigvanta-macOS.zip"));
        QCOMPARE(mac.version, QStringLiteral("1.1.0"));
        QVERIFY(Updater::isAllowedUrl(mac.page));
        // Without --page, the "new version" page is the website's address.
        QCOMPARE(win.page, QUrl("https://gigvanta.eu/"));
    }
};

QTEST_MAIN(TestUpdater)
#include "tst_updater.moc"
