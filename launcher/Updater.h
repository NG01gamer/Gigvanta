#pragma once

#include <QCryptographicHash>
#include <QFile>
#include <QObject>
#include <QStringList>
#include <QPointer>
#include <QUrl>

class QNetworkAccessManager;
class QNetworkReply;

// Checks the update manifest, downloads and verifies a newer version, installs
// it, or starts the installed app. Any failure falls back to starting the app:
// an update problem must never stop someone from using MicroWork.
//
// How an update is installed:
//   Windows  run the downloaded NSIS installer silently (it reopens the launcher)
//   macOS    unzip the new MicroWork.app next to the current one and swap them
//   other    open the download page
class Updater : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString status READ status NOTIFY changed)
    Q_PROPERTY(QString detail READ detail NOTIFY changed)
    Q_PROPERTY(double progress READ progress NOTIFY changed)   // 0..1, or -1 when indeterminate
    Q_PROPERTY(bool canSkip READ canSkip NOTIFY changed)
    Q_PROPERTY(QString currentVersion READ currentVersion CONSTANT)

public:
    struct Options {
        QUrl manifestUrl;
        bool checkForUpdates = true;
        bool dryRun = false;      // stop after a verified download (tests)
        QStringList links;        // microwork:// links to hand to the app
    };

    explicit Updater(Options options, QObject* parent = nullptr);

    // A microwork:// link that arrived as an event (macOS). Before start() it
    // just joins the others; during an update check or download it cancels the
    // update and opens the app; once the app is running it is sent there.
    void addLink(const QString& link);
    QStringList links() const { return m_options.links; }

    QString status() const { return m_status; }
    QString detail() const { return m_detail; }
    double progress() const { return m_progress; }
    bool canSkip() const { return m_canSkip; }
    QString currentVersion() const;

    Q_INVOKABLE void start();
    Q_INVOKABLE void skip();

    // Helpers, public for tests ----------------------------------------------
    static bool isNewer(const QString& remote, const QString& local);
    static bool isAllowedUrl(const QUrl& url);
    // microwork://job/<uuid> or microwork://profile/<uuid>, nothing else.
    static bool isLink(const QString& text);
    // True when the command line (without the program name) is a launch for a
    // link: some argument is --open-link or starts with "microwork:". Such a
    // command line can come from anywhere (a web page, a document), so none of
    // its options count: *link gets the one valid link when that is the only
    // other argument, otherwise it is left empty.
    static bool parseLinkLaunch(const QStringList& args, QString* link);
    // The app the launcher starts: microwork.exe / MicroWork (in the bundle) / microwork.
    static QString appExecutable();
    // Path of the enclosing .app when running inside a macOS bundle, else empty.
    static QString bundlePath(const QString& executableDir);
    // Version recorded in a bundle's Contents/Info.plist (CFBundleShortVersionString).
    static QString bundleVersion(const QString& bundle);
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
    void launchApp(const QString& reason = {});
    bool appIsRunning() const;
    static QString updatesDir();

    Options m_options;
    QNetworkAccessManager* m_net = nullptr;
    QPointer<QNetworkReply> m_download;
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
