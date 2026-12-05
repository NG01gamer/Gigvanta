#include "Updater.h"

#include "core/AppLinks.h"

#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcess>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QScopeGuard>
#include <QStandardPaths>
#include <QTimer>
#include <QVersionNumber>

#include <algorithm>

namespace {

constexpr int kManifestTimeoutMs = 6000;
constexpr int kDownloadStallTimeoutMs = 30000;
constexpr int kExtractTimeoutMs = 120000;
constexpr qint64 kMaxDownloadBytes = 500ll * 1024 * 1024;
// How long a message (an update is out, or one failed) shows on the splash
// before the app starts and its window covers it.
constexpr int kMessageMs = 4000;

QString g_appDir;   // see Updater::setAppDir

} // namespace

QString Updater::platformKey()
{
#if defined(Q_OS_WIN)
    return QStringLiteral("windows");
#elif defined(Q_OS_MACOS)
    return QStringLiteral("macos");
#else
    return QStringLiteral("linux");
#endif
}

Updater::Updater(Options options, QObject* parent)
    : QObject(parent)
    , m_options(std::move(options))
    , m_net(new QNetworkAccessManager(this))
{
    m_net->setRedirectPolicy(QNetworkRequest::NoLessSafeRedirectPolicy);
    m_startTimer.setSingleShot(true);
    m_startTimer.setInterval(kMessageMs);
    connect(&m_startTimer, &QTimer::timeout, this, &Updater::startApp);
}

QString Updater::currentVersion() const
{
    return QCoreApplication::applicationVersion();
}

// ---- Helpers ----------------------------------------------------------------

bool Updater::isNewer(const QString& remote, const QString& local)
{
    static const QRegularExpression semver(QStringLiteral("^\\d+\\.\\d+\\.\\d+$"));
    if (!semver.match(remote).hasMatch() || !semver.match(local).hasMatch()) return false;
    return QVersionNumber::fromString(remote) > QVersionNumber::fromString(local);
}

bool Updater::isAllowedUrl(const QUrl& url)
{
    if (!url.isValid()) return false;
    if (url.scheme() == QLatin1String("https")) return true;
    // Plain HTTP only for local testing.
    return url.scheme() == QLatin1String("http")
        && (url.host() == QLatin1String("localhost") || url.host() == QLatin1String("127.0.0.1"));
}

Updater::ManifestAsset Updater::parseManifest(const QByteArray& json, const QString& platform,
                                              bool fallbackToWindows)
{
    ManifestAsset out;
    const QJsonObject manifest = QJsonDocument::fromJson(json).object();
    out.version = manifest.value(QStringLiteral("version")).toString();
    out.page = QUrl(manifest.value(QStringLiteral("page")).toString());

    QJsonObject asset = manifest.value(platform).toObject();
    if (asset.isEmpty() && fallbackToWindows) asset = manifest.value(QStringLiteral("windows")).toObject();
    out.url = QUrl(asset.value(QStringLiteral("url")).toString());
    out.sha256 = asset.value(QStringLiteral("sha256")).toString().toLower();
    out.size = asset.value(QStringLiteral("size")).toVariant().toLongLong();
    static const QRegularExpression hex64(QStringLiteral("^[0-9a-f]{64}$"));
    out.ok = isAllowedUrl(out.url) && hex64.match(out.sha256).hasMatch() && out.size > 0
             && out.size <= kMaxDownloadBytes;
    return out;
}

bool Updater::isLink(const QString& text)
{
    return mw::links::isValid(text);
}

bool Updater::parseLinkLaunch(const QStringList& args, QString* link)
{
    const QString openLink = QStringLiteral("--open-link");
    const bool forLink = std::any_of(args.cbegin(), args.cend(), [&](const QString& a) {
        return a == openLink || mw::links::startsWithAppScheme(a);
    });
    if (!forLink) return false;
    QStringList rest;
    for (const QString& a : args)
        if (a != openLink && a != QLatin1String("--")) rest << a;
    if (link) *link = (rest.size() == 1 && isLink(rest.first())) ? rest.first() : QString();
    return true;
}

QString Updater::appDir()
{
    return g_appDir.isEmpty() ? QCoreApplication::applicationDirPath() : g_appDir;
}

void Updater::setAppDir(const QString& dir)
{
    g_appDir = dir;
}

QString Updater::appExecutable()
{
    const QDir dir(appDir());
#if defined(Q_OS_WIN)
    return dir.filePath(QStringLiteral("gigvanta.exe"));
#else
    // Inside Gigvanta.app the app binary is Contents/MacOS/Gigvanta, beside
    // this launcher (the bundle's CFBundleExecutable). Elsewhere it's "gigvanta".
    if (!bundlePath(dir.absolutePath()).isEmpty())
        return dir.filePath(QStringLiteral("Gigvanta"));
    return dir.filePath(QStringLiteral("gigvanta"));
#endif
}

namespace {
bool defaultTrash(const QString& path) { return QFile::moveToTrash(path); }
Updater::TrashFunction g_trash = &defaultTrash;

// A folder that is one of our app bundles (MicroWork 1.0 or Gigvanta),
// not something else that happens to carry the name.
bool isOurBundle(const QString& bundle)
{
    const QDir dir(bundle);
    return dir.exists(QStringLiteral("Contents/Info.plist"))
        && (dir.exists(QStringLiteral("Contents/MacOS/Gigvanta"))
            || dir.exists(QStringLiteral("Contents/MacOS/MicroWork")));
}
} // namespace

void Updater::setTrashFunction(TrashFunction fn)
{
    g_trash = fn ? fn : &defaultTrash;
}

QString Updater::adoptBundleName(const QString& bundle)
{
    const QFileInfo info(bundle);
    const bool runningLegacy = info.fileName().compare(QLatin1String("MicroWork.app"), Qt::CaseInsensitive) == 0;
    const bool runningCurrent = info.fileName().compare(QLatin1String("Gigvanta.app"), Qt::CaseInsensitive) == 0;
    if ((!runningLegacy && !runningCurrent) || !info.isDir()) return bundle;
    if (!QFileInfo(info.absolutePath()).isWritable()) return bundle;

    const QDir folder(info.absolutePath());
    const QString current = folder.filePath(QStringLiteral("Gigvanta.app"));
    const QString other = folder.filePath(runningLegacy ? QStringLiteral("Gigvanta.app")
                                                        : QStringLiteral("MicroWork.app"));
    const QString self = info.absoluteFilePath();

    if (QFileInfo(other).isDir()) {
        // Two copies side by side: keep the newer one (Gigvanta.app on a tie).
        if (!isOurBundle(other)) return bundle;
        const QString mine = bundleVersion(self);
        const QString theirs = bundleVersion(other);
        if (mine.isEmpty() || theirs.isEmpty()) return bundle;
        const QString& legacyVersion = runningLegacy ? mine : theirs;
        const QString& currentVersion = runningLegacy ? theirs : mine;
        const bool keepLegacy = isNewer(legacyVersion, currentVersion);
        if (runningCurrent) {
            // A newer MicroWork.app settles things itself when it next starts.
            if (keepLegacy) return bundle;
            g_trash(other);
            return bundle;
        }
        if (!keepLegacy) {
            // We are the older (or same) copy: retire and hand over.
            return g_trash(self) ? current : bundle;
        }
        if (!g_trash(other)) return bundle;
    }

    if (runningCurrent) return bundle;
    // Gigvanta now lives in MicroWork.app: take the new name.
    if (!QDir().rename(self, current)) return bundle;
    return current;
}

QString Updater::bundlePath(const QString& executableDir)
{
    // Pure path logic: <something>.app/Contents/MacOS
    const QString dir = QDir::cleanPath(QDir::fromNativeSeparators(executableDir));
    const QString tail = QStringLiteral("/Contents/MacOS");
    if (!dir.endsWith(tail)) return {};
    const QString bundle = dir.left(dir.size() - tail.size());
    return bundle.endsWith(QLatin1String(".app")) ? bundle : QString();
}

QString Updater::bundleVersion(const QString& bundle)
{
    QFile plist(QDir(bundle).filePath(QStringLiteral("Contents/Info.plist")));
    if (!plist.open(QIODevice::ReadOnly)) return {};
    static const QRegularExpression rx(
        QStringLiteral("<key>CFBundleShortVersionString</key>\\s*<string>([^<]+)</string>"));
    const auto m = rx.match(QString::fromUtf8(plist.read(256 * 1024)));
    return m.hasMatch() ? m.captured(1).trimmed() : QString();
}

bool Updater::swapBundle(const QString& zipPath, const QString& bundle,
                         const QString& expectedVersion, QString* error)
{
    auto fail = [error](const QString& why) { if (error) *error = why; return false; };

    const QFileInfo bundleInfo(bundle);
    const QDir parent = bundleInfo.dir();
    if (!bundleInfo.isDir() || !QFileInfo(parent.absolutePath()).isWritable())
        return fail(QStringLiteral("no write access to %1").arg(parent.absolutePath()));

    // Stage beside the bundle so the final moves are renames on one volume.
    const QString stageName = QStringLiteral(".Gigvanta-update-%1")
                                  .arg(QRandomGenerator::system()->generate(), 8, 16, QLatin1Char('0'));
    const QString stage = parent.filePath(stageName);
    if (!QDir().mkpath(stage)) return fail(QStringLiteral("cannot create %1").arg(stage));
    auto cleanup = qScopeGuard([stage] { QDir(stage).removeRecursively(); });

    // ditto keeps macOS metadata (symlinks inside frameworks, permissions,
    // extended attributes); unzip is the fallback where ditto doesn't exist.
    QProcess unpack;
    const QString ditto = QStandardPaths::findExecutable(QStringLiteral("ditto"));
    if (!ditto.isEmpty())
        unpack.start(ditto, { QStringLiteral("-x"), QStringLiteral("-k"), zipPath, stage });
    else
        unpack.start(QStringLiteral("unzip"), { QStringLiteral("-q"), zipPath, QStringLiteral("-d"), stage });
    if (!unpack.waitForFinished(kExtractTimeoutMs) || unpack.exitStatus() != QProcess::NormalExit
        || unpack.exitCode() != 0)
        return fail(QStringLiteral("could not unpack the update"));

    const QStringList apps = QDir(stage).entryList({ QStringLiteral("*.app") }, QDir::Dirs | QDir::NoDotAndDotDot);
    if (apps.size() != 1) return fail(QStringLiteral("the update doesn't contain exactly one app"));
    const QString fresh = QDir(stage).filePath(apps.first());
    if (bundleVersion(fresh) != expectedVersion)
        return fail(QStringLiteral("the update's version (%1) isn't %2").arg(bundleVersion(fresh), expectedVersion));
    if (!QFileInfo::exists(QDir(fresh).filePath(QStringLiteral("Contents/MacOS/gigvanta-launcher"))))
        return fail(QStringLiteral("the update is missing its launcher"));

    const QString previous = QDir(stage).filePath(QStringLiteral("previous.app"));
    if (!QDir().rename(bundle, previous)) return fail(QStringLiteral("cannot move the current app aside"));
    if (!QDir().rename(fresh, bundle)) {
        QDir().rename(previous, bundle);   // put the original back
        return fail(QStringLiteral("cannot move the new app into place"));
    }
    return true;   // cleanup removes the stage, including the previous version
}

QString Updater::updatesDir()
{
    // Private per-user folder rather than the shared temp directory.
    return QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
        .filePath(QStringLiteral("updates"));
}

QString Updater::legacyUpdatesDir()
{
    // MicroWork 1.0.0 downloaded the update to Gigvanta into its own data
    // folder (…/MicroWork/MicroWork/updates). QStandardPaths builds the path
    // from the application's names, so ask it with MicroWork's for a moment.
    const QString org = QCoreApplication::organizationName();
    const QString app = QCoreApplication::applicationName();
    QCoreApplication::setOrganizationName(QStringLiteral("MicroWork"));
    QCoreApplication::setApplicationName(QStringLiteral("MicroWork"));
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    QCoreApplication::setOrganizationName(org);
    QCoreApplication::setApplicationName(app);
    return dir.isEmpty() ? QString() : QDir(dir).filePath(QStringLiteral("updates"));
}

Updater::Install Updater::installKind() const
{
#if defined(Q_OS_WIN)
    // The installer writes uninstall.exe next to the launcher. Without it this
    // is the portable ZIP: running Setup.exe would install a second copy in
    // %LOCALAPPDATA% and leave this folder old, so point to the download page.
    const QDir here(appDir());
    if (!QFileInfo::exists(here.filePath(QStringLiteral("uninstall.exe")))) return Install::OpenPage;
    return Install::WindowsInstaller;
#else
    if (!bundlePath(appDir()).isEmpty()) return Install::MacBundle;
    return Install::OpenPage;
#endif
}

void Updater::setState(const QString& status, const QString& detail, double progress, bool canSkip)
{
    m_status = status;
    m_detail = detail;
    m_progress = progress;
    m_canSkip = canSkip;
    emit changed();
}

bool Updater::appIsRunning() const
{
    // gigvanta holds this lock while it runs; files in use can't be replaced.
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    QLockFile lock(QDir(dir).filePath(QStringLiteral("gigvanta.lock")));
    if (!lock.tryLock(0)) return lock.error() == QLockFile::LockFailedError;
    lock.unlock();
    return false;
}

// ---- Flow -------------------------------------------------------------------

void Updater::addLink(const QString& link)
{
    if (!isLink(link) || m_options.links.contains(link)) return;
    m_options.links << link;
    if (!m_started) return;   // start() sees it: links skip the update check
    if (m_launched) {
        // The app is already open (or starting): a second start hands the
        // link to the running window and quits.
        QProcess::startDetached(appExecutable(), { link });
        return;
    }
    // Checking or downloading: get the person to the link; the update waits
    // for the next normal start. (Once installing, the link goes along.)
    skip();
}

void Updater::start()
{
    if (m_started) return;
    m_started = true;
    // Leftovers from an earlier update (the installer can't delete itself),
    // including the installer MicroWork 1.0.0 downloaded to update to Gigvanta.
    QDir(updatesDir()).removeRecursively();
    if (const QString legacy = legacyUpdatesDir(); !legacy.isEmpty() && legacy != updatesDir())
        QDir(legacy).removeRecursively();

    // Opened from a link: get the person to it quickly; updates wait for the next normal start.
    if (!m_options.checkForUpdates || !m_options.links.isEmpty() || !isAllowedUrl(m_options.manifestUrl) || appIsRunning()) {
        launchApp();
        return;
    }
    setState(tr("Checking for updates…"), {}, -1, false);

    QNetworkRequest req(m_options.manifestUrl);
    req.setTransferTimeout(kManifestTimeoutMs);
    req.setHeader(QNetworkRequest::UserAgentHeader,
                  QStringLiteral("Gigvanta-Launcher/%1").arg(currentVersion()));
    req.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
    QNetworkReply* reply = m_net->get(req);
    connect(reply, &QNetworkReply::finished, this, [this, reply] { onManifest(reply); });
}

void Updater::onManifest(QNetworkReply* reply)
{
    reply->deleteLater();
    if (m_done || m_skipped) return;   // a link arrived meanwhile and the app is already starting
    if (reply->error() != QNetworkReply::NoError) {
        qInfo("Launcher: update check skipped (%s)", qUtf8Printable(reply->errorString()));
        launchApp();
        return;
    }
    // Dry runs exercise download + verification on any OS, using whichever
    // asset the manifest has for this platform (falling back to Windows).
    const ManifestAsset asset = parseManifest(reply->read(64 * 1024), platformKey(), m_options.dryRun);
    const QString version = asset.version;
    if (!isNewer(version, currentVersion())) {
        launchApp();
        return;
    }
    const bool assetOk = asset.ok;

    Install kind = installKind();
    if (kind == Install::MacBundle) {
        const QString bundle = bundlePath(appDir());
        // Running from a read-only place (the disk image, a protected folder,
        // or macOS's translocated copy): we can't replace it ourselves.
        if (!QFileInfo(QFileInfo(bundle).absolutePath()).isWritable()) kind = Install::OpenPage;
    }

    if (assetOk && (kind != Install::OpenPage || m_options.dryRun)) {
        download(asset.url, asset.sha256, asset.size, version);
        return;
    }
    if (!assetOk && kind != Install::OpenPage) qWarning("Launcher: ignoring malformed update manifest");

    if (!m_options.dryRun && isAllowedUrl(asset.page)) QDesktopServices::openUrl(asset.page);
    launchApp(tr("Version %1 is available. Download it from the Gigvanta website.").arg(version));
}

void Updater::download(const QUrl& url, const QString& sha256, qint64 size, const QString& version)
{
    m_expectedSha = sha256;
    m_expectedSize = size;
    m_newVersion = version;
    m_hash.reset();

    const QString suffix = url.fileName().section(QLatin1Char('.'), -1);
    QDir().mkpath(updatesDir());
    m_file.setFileName(QDir(updatesDir()).filePath(
        QStringLiteral("Gigvanta-%1.%2").arg(version, suffix.isEmpty() ? QStringLiteral("bin") : suffix)));
    if (!m_file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        qWarning("Launcher: cannot write %s", qUtf8Printable(m_file.fileName()));
        launchApp();
        return;
    }

    setState(tr("Downloading Gigvanta %1").arg(version), {}, 0, true);
    QNetworkRequest req(url);
    req.setTransferTimeout(kDownloadStallTimeoutMs);
    m_download = m_net->get(req);
    connect(m_download, &QNetworkReply::readyRead, this, [this] {
        const QByteArray chunk = m_download->readAll();
        m_hash.addData(chunk);
        m_file.write(chunk);
        if (m_file.size() > m_expectedSize) m_download->abort();
    });
    connect(m_download, &QNetworkReply::downloadProgress, this, [this](qint64 got, qint64) {
        const double total = double(m_expectedSize);
        setState(m_status, tr("%1 of %2 MB").arg(got / 1048576.0, 0, 'f', 1).arg(total / 1048576.0, 0, 'f', 1),
                 qBound(0.0, got / total, 1.0), true);
    });
    connect(m_download, &QNetworkReply::finished, this, &Updater::onDownloadFinished);
}

void Updater::onDownloadFinished()
{
    QNetworkReply* reply = m_download;
    reply->deleteLater();
    if (m_skipped) return;
    const QByteArray rest = reply->readAll();
    m_hash.addData(rest);
    m_file.write(rest);
    m_file.close();

    const bool ok = reply->error() == QNetworkReply::NoError
                    && m_file.size() == m_expectedSize
                    && QString::fromLatin1(m_hash.result().toHex()) == m_expectedSha;
    if (!ok) {
        qWarning("Launcher: update download failed or did not match its checksum (%s)",
                 qUtf8Printable(reply->errorString()));
        m_file.remove();
        launchApp(tr("The update couldn't be verified. Opening your current version."));
        return;
    }
    if (m_options.dryRun) {
        setState(tr("Update verified"), m_file.fileName(), 1, false);
        m_done = true;
        emit finished(0);
        return;
    }
    install();
}

void Updater::install()
{
    setState(tr("Installing Gigvanta %1…").arg(m_newVersion), {}, -1, false);

    if (installKind() == Install::WindowsInstaller) {
        // /S: silent. /UPDATE: the installer waits for us to exit, installs, and
        // reopens the launcher (also if it fails, so the app always comes back).
        if (!QProcess::startDetached(m_file.fileName(), { QStringLiteral("/S"), QStringLiteral("/UPDATE") })) {
            launchApp(tr("The update couldn't be installed. Opening your current version."));
            return;
        }
        m_done = true;
        QTimer::singleShot(300, this, [this] { emit finished(0); });
        return;
    }

    // macOS: swap the bundle in place, then start the new copy.
    const QString bundle = bundlePath(appDir());
    QString error;
    const bool swapped = swapBundle(m_file.fileName(), bundle, m_newVersion, &error);
    m_file.remove();
    if (!swapped) {
        qWarning("Launcher: update not installed: %s", qUtf8Printable(error));
        launchApp(tr("The update couldn't be installed. Opening your current version."));
        return;
    }
    const QString open = QStandardPaths::findExecutable(QStringLiteral("open"));
    const bool started = open.isEmpty()
        ? QProcess::startDetached(QDir(bundle).filePath(QStringLiteral("Contents/MacOS/gigvanta-launcher")),
                                  QStringList{ QStringLiteral("--just-updated") } + m_options.links)
        : QProcess::startDetached(open, QStringList{ QStringLiteral("-n"), bundle, QStringLiteral("--args"),
                                                     QStringLiteral("--just-updated") } + m_options.links);
    m_done = true;
    if (!started) {
        m_done = false;
        launchApp();   // the new binary is in place; this starts it directly
        return;
    }
    QTimer::singleShot(300, this, [this] { emit finished(0); });
}

void Updater::skip()
{
    if (m_done || m_skipped) return;
    m_skipped = true;
    if (m_download) m_download->abort();
    m_file.close();
    m_file.remove();
    launchApp();
}

void Updater::openNow()
{
    if (m_startTimer.isActive()) {
        m_startTimer.stop();
        startApp();
        return;
    }
    skip();   // does nothing once the app is starting, installing or done
}

void Updater::launchApp(const QString& reason)
{
    if (m_done) return;
    m_done = true;
    setState(tr("Starting Gigvanta…"), reason, -1, false);
    if (m_options.dryRun) {
        QTimer::singleShot(0, this, [this] { emit finished(0); });
        return;
    }
    if (reason.isEmpty()) {
        startApp();
        return;
    }
    // This message is the only place the person hears that an update is out
    // or failed: show it on its own first, as the app's window would cover
    // the splash at once. Links that arrive meanwhile go along.
    m_startTimer.start();
    emit changed();   // startPending
}

void Updater::startApp()
{
    emit changed();   // startPending is over
    if (!QProcess::startDetached(appExecutable(), m_options.links)) {
        setState(tr("Gigvanta couldn't be started"),
                 tr("Reinstall Gigvanta from the download page."), -1, false);
        QTimer::singleShot(6000, this, [this] { emit finished(1); });
        return;
    }
    m_launched = true;
    QTimer::singleShot(400, this, [this] { emit finished(0); });
}
