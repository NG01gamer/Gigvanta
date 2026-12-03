// Tests the launcher's update rules and the macOS in-place bundle swap.
// The swap is exercised with fake .app folders, so it runs on Linux and macOS.

#include <QDir>
#include <QFile>
#include <QProcess>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtTest>

#include "Updater.h"

class TestUpdater : public QObject
{
    Q_OBJECT

    static void writeFile(const QString& path, const QByteArray& data)
    {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(data);
    }

    // Minimal MicroWork.app: Info.plist with a version, launcher, app, marker.
    static void makeBundle(const QString& bundle, const QString& version, bool withLauncher = true)
    {
        writeFile(bundle + "/Contents/Info.plist",
                  "<plist><dict><key>CFBundleShortVersionString</key>\n  <string>"
                  + version.toUtf8() + "</string></dict></plist>");
        writeFile(bundle + "/Contents/MacOS/MicroWork", "app " + version.toUtf8());
        if (withLauncher) writeFile(bundle + "/Contents/MacOS/microwork-launcher", "launcher");
        writeFile(bundle + "/Contents/Resources/marker.txt", version.toUtf8());
    }

    static QString zipBundle(const QString& workDir, const QString& bundleName, const QString& zipName)
    {
        QProcess zip;
        zip.setWorkingDirectory(workDir);
        zip.start("zip", { "-qr", zipName, bundleName });
        if (!zip.waitForFinished(30000) || zip.exitCode() != 0) return {};
        return QDir(workDir).filePath(zipName);
    }

    static QString marker(const QString& bundle)
    {
        QFile f(bundle + "/Contents/Resources/marker.txt");
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
    }

private slots:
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

    void detectsBundles()
    {
        QCOMPARE(Updater::bundlePath("/Applications/MicroWork.app/Contents/MacOS"),
                 QStringLiteral("/Applications/MicroWork.app"));
        QVERIFY(Updater::bundlePath("/usr/local/bin").isEmpty());
        QVERIFY(Updater::bundlePath("/Applications/MicroWork/Contents/MacOS").isEmpty());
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
        const QString installed = apps + "/MicroWork.app";
        makeBundle(installed, "1.0.0");

        const QString build = tmp.filePath("build");
        makeBundle(build + "/MicroWork.app", zipVersion, withLauncher);
        QString zip = zipBundle(build, "MicroWork.app", "update.zip");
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
                 QStringList{ "MicroWork.app" });
    }
};

QTEST_GUILESS_MAIN(TestUpdater)
#include "tst_updater.moc"
