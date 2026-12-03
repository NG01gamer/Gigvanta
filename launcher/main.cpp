// MicroWork launcher: the program the Start-menu and desktop shortcuts open.
// It checks for a newer release, installs it if there is one, then starts
// microwork. Options: --no-update, --just-updated, --manifest <url>, --dry-run.
// microwork:// links (from the website's "Open in MicroWork") are passed on to
// the app; Windows gives them as arguments, macOS as open-URL events.
#include <QCommandLineParser>
#include <QFileOpenEvent>
#include <QGuiApplication>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QScreen>
#include <QWindow>

#include "Updater.h"

int main(int argc, char* argv[])
{
    QGuiApplication::setOrganizationName(QStringLiteral("MicroWork"));
    QGuiApplication::setApplicationName(QStringLiteral("MicroWork"));
    QGuiApplication::setApplicationVersion(QStringLiteral(MW_VERSION_STRING));
    QGuiApplication app(argc, argv);
    app.setWindowIcon(QIcon(QStringLiteral(":/icons/microwork.png")));

    QCommandLineParser cli;
    cli.addHelpOption();
    cli.addVersionOption();
    QCommandLineOption noUpdate(QStringLiteral("no-update"), QStringLiteral("Start MicroWork without checking for updates."));
    QCommandLineOption justUpdated(QStringLiteral("just-updated"), QStringLiteral("Used by the installer after an update."));
    QCommandLineOption manifest(QStringLiteral("manifest"), QStringLiteral("Update manifest URL."), QStringLiteral("url"));
    QCommandLineOption dryRun(QStringLiteral("dry-run"), QStringLiteral("Check and download, but don't install or start anything."));
    cli.addOptions({ noUpdate, justUpdated, manifest, dryRun });
    cli.addPositionalArgument(QStringLiteral("link"), QStringLiteral("A microwork:// link to open."), QStringLiteral("[link]"));
    cli.process(app);

    Updater::Options options;
    options.manifestUrl = QUrl(cli.isSet(manifest) ? cli.value(manifest) : QStringLiteral(MW_UPDATE_URL));
    options.checkForUpdates = !cli.isSet(noUpdate) && !cli.isSet(justUpdated);
    options.dryRun = cli.isSet(dryRun);
    for (const QString& arg : cli.positionalArguments())
        if (arg.startsWith(QLatin1String("microwork://"), Qt::CaseInsensitive)) options.links << arg;
    // Opened from a link: get the person to the job quickly; updates wait for the next normal start.
    if (!options.links.isEmpty()) options.checkForUpdates = false;

    Updater updater(options);

    struct LinkEvents : QObject {
        Updater* updater;
        explicit LinkEvents(Updater* u) : updater(u) {}
        bool eventFilter(QObject* o, QEvent* e) override {
            if (e->type() == QEvent::FileOpen) {
                const QUrl url = static_cast<QFileOpenEvent*>(e)->url();
                if (url.scheme().compare(QLatin1String("microwork"), Qt::CaseInsensitive) == 0) {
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

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty(QStringLiteral("updater"), &updater);
    engine.load(QUrl(QStringLiteral("qrc:/launcher/Launcher.qml")));
    // Without the splash (e.g. a graphics problem) carry on headless: the
    // shortcut must still start MicroWork.
    if (engine.rootObjects().isEmpty())
        qWarning("Launcher: splash screen failed to load; continuing without it");
    else if (auto* window = qobject_cast<QWindow*>(engine.rootObjects().constFirst())) {
        if (QScreen* screen = QGuiApplication::primaryScreen()) {
            const QRect area = screen->availableGeometry();
            window->setPosition(area.center() - QPoint(window->width() / 2, window->height() / 2));
        }
    }

    updater.start();
    return app.exec();
}
