// Gigvanta launcher: the program the Start-menu and desktop shortcuts open.
// It checks for a newer release, installs it if there is one, then starts
// gigvanta. Options: --no-update, --just-updated, --manifest <url>, --dry-run.
// gigvanta:// links (from the website's "Open in Gigvanta") are passed on to
// the app, and so are microwork:// links shared before the rename; Windows
// gives them as arguments (--open-link "<link>"), macOS as open-URL events. A launch for a link ignores every option: whatever opened
// the link controls that command line.
#include <QCommandLineParser>
#include <QDir>
#include <QFileOpenEvent>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QScreen>
#include <QSettings>
#include <QTimer>
#include <QWindow>

#include "Updater.h"
#include "core/AppLinks.h"

int main(int argc, char* argv[])
{
    // Same names as the app: they pick the data folder (updates, lock file).
    QGuiApplication::setOrganizationName(QStringLiteral("Gigvanta"));
    QGuiApplication::setOrganizationDomain(QStringLiteral("gigvanta.eu"));
    QGuiApplication::setApplicationName(QStringLiteral("Gigvanta"));
    QGuiApplication::setApplicationVersion(QStringLiteral(MW_VERSION_STRING));

    // Opened for a link: keep only the link. Qt doesn't even see the other
    // arguments, since some of its own options (-platformpluginpath and the
    // like) would load code.
    QStringList rawArgs;
    for (int i = 1; i < argc; ++i) rawArgs << QString::fromLocal8Bit(argv[i]);
    QString link;
    const bool linkLaunch = Updater::parseLinkLaunch(rawArgs, &link);
    int appArgc = linkLaunch ? 1 : argc;
    QGuiApplication app(appArgc, argv);
    app.setWindowIcon(QIcon(QStringLiteral(":/icons/gigvanta.png")));

    QCommandLineParser cli;
    cli.addHelpOption();
    cli.addVersionOption();
    QCommandLineOption noUpdate(QStringLiteral("no-update"), QStringLiteral("Start Gigvanta without checking for updates."));
    QCommandLineOption justUpdated(QStringLiteral("just-updated"), QStringLiteral("Used by the installer after an update."));
    QCommandLineOption manifest(QStringLiteral("manifest"), QStringLiteral("Update manifest URL."), QStringLiteral("url"));
    QCommandLineOption dryRun(QStringLiteral("dry-run"), QStringLiteral("Check and download, but don't install or start anything."));
    cli.addOptions({ noUpdate, justUpdated, manifest, dryRun });
    cli.addPositionalArgument(QStringLiteral("link"), QStringLiteral("A gigvanta:// link to open."), QStringLiteral("[link]"));

    Updater::Options options;
    options.manifestUrl = QUrl(QStringLiteral(MW_UPDATE_URL));
    if (linkLaunch) {
        // Opened from a link: get the person to it quickly; updates wait for the next normal start.
        options.checkForUpdates = false;
        if (link.isEmpty()) qWarning("Launcher: ignoring a link that isn't a Gigvanta job or profile");
        else options.links << link;
    } else {
        cli.process(app);
        if (cli.isSet(manifest)) options.manifestUrl = QUrl(cli.value(manifest));
        options.checkForUpdates = !cli.isSet(noUpdate) && !cli.isSet(justUpdated);
        options.dryRun = cli.isSet(dryRun);
        for (const QString& arg : cli.positionalArguments())
            if (Updater::isLink(arg)) options.links << arg;
    }

#if defined(Q_OS_MACOS)
    // Updated from MicroWork 1.0.0: that launcher put this version where
    // MicroWork.app was. Take the new name, and if Gigvanta.app was also
    // copied in beside MicroWork.app, keep only the newer copy, before
    // anything else looks at the bundle's path.
    {
        const QString bundle = Updater::bundlePath(QCoreApplication::applicationDirPath());
        const QString adopted = bundle.isEmpty() ? bundle : Updater::adoptBundleName(bundle);
        if (adopted != bundle) Updater::setAppDir(QDir(adopted).filePath(QStringLiteral("Contents/MacOS")));
    }
#endif

    Updater updater(options);

    struct LinkEvents : QObject {
        Updater* updater;
        explicit LinkEvents(Updater* u) : updater(u) {}
        bool eventFilter(QObject* o, QEvent* e) override {
            if (e->type() == QEvent::FileOpen) {
                const QUrl url = static_cast<QFileOpenEvent*>(e)->url();
                if (mw::links::isAppScheme(url.scheme())) {
                    updater->addLink(url.toString());
                    return true;
                }
            }
            return QObject::eventFilter(o, e);
        }
    } linkEvents(&updater);
    app.installEventFilter(&linkEvents);
    QObject::connect(&updater, &Updater::finished, &app, [&](int code) {
        if (options.dryRun)
            fprintf(stderr, "LAUNCHER: %s | %s | links=%s\n", qPrintable(updater.status()), qPrintable(updater.detail()),
                    qPrintable(updater.links().join(QLatin1Char(','))));
        QCoreApplication::exit(code);
    });

    // Bundled OFL fonts for the splash; the system font stands in if they fail.
    for (const QString& file : {QStringLiteral(":/fonts/SpaceGrotesk-Bold.ttf"),
                                QStringLiteral(":/fonts/Inter-Regular.ttf"),
                                QStringLiteral(":/fonts/Inter-Medium.ttf")})
        QFontDatabase::addApplicationFont(file);
    const QString bodyFamily = QFontDatabase::hasFamily(QStringLiteral("Inter"))
        ? QStringLiteral("Inter") : app.font().family();
    const QString headingFamily = QFontDatabase::hasFamily(QStringLiteral("Space Grotesk"))
        ? QStringLiteral("Space Grotesk") : bodyFamily;
    // The app's "Reduce motion" switch (same settings store: org/app Gigvanta).
    const bool reduceMotion = QSettings().value(QStringLiteral("ui/reduceMotion"), false).toBool();

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty(QStringLiteral("updater"), &updater);
    engine.rootContext()->setContextProperty(QStringLiteral("headingFamily"), headingFamily);
    engine.rootContext()->setContextProperty(QStringLiteral("bodyFamily"), bodyFamily);
    engine.rootContext()->setContextProperty(QStringLiteral("reduceMotion"), reduceMotion);
    engine.load(QUrl(QStringLiteral("qrc:/launcher/Launcher.qml")));
    // Without the splash (e.g. a graphics problem) carry on headless: the
    // shortcut must still start Gigvanta.
    if (engine.rootObjects().isEmpty())
        qWarning("Launcher: splash screen failed to load; continuing without it");
    else if (auto* window = qobject_cast<QWindow*>(engine.rootObjects().constFirst())) {
        if (QScreen* screen = QGuiApplication::primaryScreen()) {
            const QRect area = screen->availableGeometry();
            window->setPosition(area.center() - QPoint(window->width() / 2, window->height() / 2));
        }
        // Take the keyboard, so Escape and the Skip button work without a click.
        window->requestActivate();
    }

    // Start once the event loop runs: on macOS the link that opened us arrives
    // as an event just after launch and must be seen before deciding anything.
#if defined(Q_OS_MACOS)
    QTimer::singleShot(150, &updater, &Updater::start);
#else
    QTimer::singleShot(0, &updater, &Updater::start);
#endif
    return app.exec();
}
