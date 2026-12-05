#pragma once

#include <QCryptographicHash>
#include <QFile>
#include <QObject>
#include <QStringList>
#include <QPointer>
#include <QTimer>
#include <QUrl>

class QNetworkAccessManager;
class QNetworkReply;

// Checks the update manifest, downloads and verifies a newer version, installs
// it, or starts the installed app. Any failure falls back to starting the app:
// an update problem must never stop someone from using Gigvanta.
//
// How an update is installed:
//   Windows  run the downloaded NSIS installer silently (it reopens the launcher)
//   macOS    unzip the new Gigvanta.app next to the current one and swap them
//   other    open the download page
//
// The manifest format (update.json) is the one MicroWork 1.0.0 reads, so
// that launcher updates to Gigvanta too; see README "Upgrading from MicroWork".
class Updater : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString status READ status NOTIFY changed)
    Q_PROPERTY(QString detail READ detail NOTIFY changed)
    Q_PROPERTY(double progress READ progress NOTIFY changed)   // 0..1, or -1 when indeterminate
    Q_PROPERTY(bool canSkip READ canSkip NOTIFY changed)
    // A message is showing and the app starts when it times out (openNow() starts it sooner).
    Q_PROPERTY(bool startPending READ startPending NOTIFY changed)
    Q_PROPERTY(QString currentVersion READ currentVersion CONSTANT)

public:
    struct Options {
        QUrl manifestUrl;
        bool checkForUpdates = true;
        bool dryRun = false;      // stop after a verified download (tests)
        QStringList links;        // gigvanta:// (or legacy microwork://) links for the app
    };

    explicit Updater(Options options, QObject* parent = nullptr);

    // A gigvanta:// link that arrived as an event (macOS). Before start() it
    // just joins the others; during an update check or download it cancels the
    // update and opens the app; once the app is running it is sent there.
    void addLink(const QString& link);
    QStringList links() const { return m_options.links; }

    QString status() const { return m_status; }
    QString detail() const { return m_detail; }
    double progress() const { return m_progress; }
    bool canSkip() const { return m_canSkip; }
    bool startPending() const { return m_startTimer.isActive(); }
    QString currentVersion() const;

    Q_INVOKABLE void start();
    Q_INVOKABLE void skip();
    // The person is done with the splash (closed it, pressed Escape, or
    // dismissed the message): open the app now. While checking or
    // downloading this is skip(); during a message it starts the app
    // without waiting. Closing the splash must never leave them with nothing.
    Q_INVOKABLE void openNow();

    // Helpers, public for tests ----------------------------------------------
    static bool isNewer(const QString& remote, const QString& local);
    static bool isAllowedUrl(const QUrl& url);
    // What update.json offers this platform. ok is false when anything is
    // missing or unsafe (not https, no 64-hex sha256, size 0 or over 500 MB).
    struct ManifestAsset {
        QString version;   // MAJOR.MINOR.PATCH as written; may be invalid
        QUrl url;
        QString sha256;    // lower case
        qint64 size = 0;
        QUrl page;         // download page for installs the launcher can't update
        bool ok = false;
    };
    static ManifestAsset parseManifest(const QByteArray& json, const QString& platform,
                                       bool fallbackToWindows = false);
    static QString platformKey();   // "windows", "macos" or "linux"

    // gigvanta://job/<uuid> or gigvanta://profile/<uuid>, nothing else (also
    // with microwork://, the scheme of links shared before the rename).
    static bool isLink(const QString& text);
    // True when the command line (without the program name) is a launch for a
    // link: some argument is --open-link or starts with "gigvanta:" or
    // "microwork:". Such a
    // command line can come from anywhere (a web page, a document), so none of
    // its options count: *link gets the one valid link when that is the only
    // other argument, otherwise it is left empty.
    static bool parseLinkLaunch(const QStringList& args, QString* link);
    // The app the launcher starts: gigvanta.exe / Gigvanta (in the bundle) / gigvanta.
    static QString appExecutable();
    // Folder of the launcher (and the app). Normally the executable's folder;
    // changed after adoptBundleName() moved the bundle under us.
    static QString appDir();
    static void setAppDir(const QString& dir);
    // Path of the enclosing .app when running inside a macOS bundle, else empty.
    static QString bundlePath(const QString& executableDir);
    // Version recorded in a bundle's Contents/Info.plist (CFBundleShortVersionString).
    static QString bundleVersion(const QString& bundle);
    // Leaves one Gigvanta bundle in the running bundle's folder.
    // - A MicroWork 1.0.0 launcher installs this version over its own bundle,
    //   so the new app first runs as …/MicroWork.app: it is renamed to
    //   Gigvanta.app when that name is free.
    // - When both MicroWork.app and Gigvanta.app are there (e.g. Gigvanta.app
    //   was dragged in from the disk image beside MicroWork.app), the older of
    //   the two goes to the Trash (on a tie, MicroWork.app) and the survivor
    //   is called Gigvanta.app. Bundles hold no user data.
    // Nothing happens when the folder isn't writable, a version can't be read,
    // the other folder isn't an app bundle, or moving to the Trash fails.
    // Returns the bundle the launcher should use afterwards (unchanged when
    // nothing was done).
    static QString adoptBundleName(const QString& bundle);
    // How adoptBundleName() moves a bundle to the Trash (QFile::moveToTrash);
    // tests replace it. Pass nullptr to restore the default.
    using TrashFunction = bool (*)(const QString& path);
    static void setTrashFunction(TrashFunction fn);
    // Replaces `bundle` with the .app inside `zipPath`, after checking that it
    // carries `expectedVersion`. Works in a staging folder beside the bundle and
    // restores the original if any step fails.
    static bool swapBundle(const QString& zipPath, const QString& bundle,
                           const QString& expectedVersion, QString* error);

signals:
    void changed();
    void finished(int exitCode);

private:
    enum class Install { WindowsInstaller, MacBundle, OpenPage };
    Install installKind() const;

    void setState(const QString& status, const QString& detail, double progress, bool canSkip);
    void onManifest(QNetworkReply* reply);
    void download(const QUrl& url, const QString& sha256, qint64 size, const QString& version);
    void onDownloadFinished();
    void install();
    // Starts the app; with a reason, shows it for a few seconds first.
    void launchApp(const QString& reason = {});
    void startApp();
    bool appIsRunning() const;
    static QString updatesDir();
    static QString legacyUpdatesDir();

    Options m_options;
    QNetworkAccessManager* m_net = nullptr;
    QPointer<QNetworkReply> m_download;
    QTimer m_startTimer;   // starts the app once a message has been shown
    QFile m_file;
    QCryptographicHash m_hash{QCryptographicHash::Sha256};
    QString m_expectedSha;
    qint64 m_expectedSize = -1;
    QString m_newVersion;
    QString m_status;
    QString m_detail;
    double m_progress = -1;
    bool m_canSkip = false;
    bool m_started = false;
    bool m_done = false;
    bool m_skipped = false;
    bool m_launched = false;   // the app was started (not a dry run)
};
