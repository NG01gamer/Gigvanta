#include <QGuiApplication>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QDir>
#include <QStandardPaths>
#include <QLockFile>
#include <QLoggingCategory>
#include <QTimer>
#include <QFont>
#include <QFontDatabase>

#include <atomic>
#include <cstdio>
#include <memory>
#include <functional>
#include <vector>

#include "controllers/LinkController.h"
#include "core/AppContext.h"
#include "database/Database.h"
#include "utils/LocalOnlyNetwork.h"

namespace {

std::atomic<int> g_smokeWarnings{0};

void smokeMessageHandler(QtMsgType type, const QMessageLogContext&, const QString& msg)
{
    if (msg.contains(QLatin1String("XDG_RUNTIME_DIR"))) return;
    if (type == QtWarningMsg || type == QtCriticalMsg || type == QtFatalMsg) {
        ++g_smokeWarnings;
        fprintf(stderr, "SMOKE WARNING: %s\n", qPrintable(msg));
    }
}

// Signs in as each role and visits every page, then exits with 0 only if no
// Qt/QML warning was raised. Used by CI against the deployed build.
void runSmokeTest(QObject* root)
{
    qInstallMessageHandler(smokeMessageHandler);
    auto* auth = mw::AppContext::instance()->auth();

    const QStringList workerPages = { "home", "find", "jobDetail:1", "applications",
                                      "saved", "messages:1", "profile", "settings",
                                      "feed", "user:3", "user:1", "notifications" };
    const QStringList employerPages = { "home", "post", "myJobs", "editJob:1", "profile", "messages", "find", "feed",
                                        "user:1", "notifications" };

    auto steps = std::make_shared<std::vector<std::function<void()>>>();
    steps->push_back([auth] { auth->loginAsDemo(QStringLiteral("worker1")); });
    for (const QString& page : workerPages)
        steps->push_back([root, page] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, page)); });
    steps->push_back([auth] { auth->logout(); });
    steps->push_back([auth] { auth->loginAsDemo(QStringLiteral("employer1")); });
    for (const QString& page : employerPages)
        steps->push_back([root, page] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, page)); });
    steps->push_back([] {
        const int n = g_smokeWarnings.load();
        fprintf(stderr, "SMOKE TEST %s (%d warning(s))\n", n == 0 ? "PASSED" : "FAILED", n);
        QCoreApplication::exit(n == 0 ? 0 : 3);
    });

    auto index = std::make_shared<std::size_t>(0);
    auto* timer = new QTimer(root);
    timer->setInterval(400);
    QObject::connect(timer, &QTimer::timeout, root, [steps, index, timer] {
        if (*index >= steps->size()) { timer->stop(); return; }
        (*steps)[(*index)++]();
    });
    timer->start();
}

// Instrument Sans for text and Bricolage Grotesque for headings, the same
// open-licence fonts as the website (assets/fonts, OFL). Theme.qml reads them.
// One static file per weight: Qt before 6.7 can't pick a weight off a variable
// font's axis, so 500 and 600 would otherwise draw as Regular
// (assets/fonts/make_static.py cuts these files).
void loadBundledFonts(QGuiApplication& app)
{
    const QStringList files = {
        QStringLiteral(":/fonts/InstrumentSans-Regular.ttf"),
        QStringLiteral(":/fonts/InstrumentSans-Medium.ttf"),
        QStringLiteral(":/fonts/InstrumentSans-SemiBold.ttf"),
        QStringLiteral(":/fonts/InstrumentSans-Bold.ttf"),
        QStringLiteral(":/fonts/BricolageGrotesque-SemiBold.ttf"),
        QStringLiteral(":/fonts/BricolageGrotesque-Bold.ttf"),
        QStringLiteral(":/fonts/BricolageGrotesque-ExtraBold.ttf"),
    };
    for (const QString& file : files)
        if (QFontDatabase::addApplicationFont(file) < 0)
            qWarning("MicroWork: can't load font %s", qUtf8Printable(file));
    if (QFontDatabase::hasFamily(QStringLiteral("Instrument Sans"))) {
        QFont font = app.font();
        font.setFamily(QStringLiteral("Instrument Sans"));
        app.setFont(font);
    }
}

} // namespace

int main(int argc, char* argv[])
{
    QGuiApplication::setOrganizationName(QStringLiteral("MicroWork"));
    QGuiApplication::setOrganizationDomain(QStringLiteral("microwork.cz"));
    QGuiApplication::setApplicationName(QStringLiteral("MicroWork"));
    QGuiApplication::setApplicationDisplayName(QStringLiteral("MicroWork"));
    QGuiApplication::setApplicationVersion(QStringLiteral(MW_VERSION_STRING));

    QGuiApplication app(argc, argv);
    app.setWindowIcon(QIcon(QStringLiteral(":/icons/microwork.png")));

    // Basic Style; the QML theme overrides nearly everything via Theme singleton.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    const bool smokeTest = app.arguments().contains(QStringLiteral("--smoke-test"));
    if (smokeTest) {
        // Isolated, always-fresh data dir: never touches the user's real
        // database and exercises first-run migration + seeding every time.
        QStandardPaths::setTestModeEnabled(true);
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)).removeRecursively();
    }

    // Make sure the per-user data directory exists; Database uses it.
    const QString dataDir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    QDir().mkpath(dataDir);

    // Held while running so the launcher won't try to install an update over
    // files that are in use. Several windows may run; only the first holds it.
    QLockFile runningLock(QDir(dataDir).filePath(QStringLiteral("microwork.lock")));
    runningLock.setStaleLockTime(0);
    runningLock.tryLock(0);

    // A microwork:// link opened while MicroWork already runs goes to that window.
    mw::LinkController links(dataDir);
    if (links.handOff(smokeTest ? QStringList() : app.arguments()))
        return 0;   // the open window shows it

    loadBundledFonts(app);

    // Open database and run migrations BEFORE constructing services. Services
    // read from it eagerly for initial model population.
    if (!mw::Database::instance().open()) {
        qCritical("MicroWork: failed to open local database");
        return 1;
    }

    QQmlApplicationEngine engine;
    mw::installLocalOnlyNetwork(engine);   // other people's text can never make us contact a server
    engine.addImportPath(QStringLiteral("qrc:/qt/qml"));   // Qt 6.5+ module layout
    engine.addImportPath(QStringLiteral("qrc:/"));         // Qt 6.4 module layout

    // QML_SINGLETON types register themselves via qt_add_qml_module. On Qt 6.5+
    // we can use loadFromModule which doesn't care about the internal resource
    // path; on 6.4 we fall back to the module-specific URL.
    // Applied before load so Main.qml picks it up on startup.
    const QByteArray theme = qgetenv("MW_THEME");
    if (!theme.isEmpty())
        mw::AppContext::instance()->settings()->setDark(theme != "light");

#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    engine.loadFromModule(QStringLiteral("MicroWork"), QStringLiteral("Main"));
#else
    // Qt 6.4 lays the module out under qrc:/MicroWork/, Qt 6.5+ under qrc:/qt/qml/MicroWork/.
    const QStringList candidates = {
        QStringLiteral("qrc:/qt/qml/MicroWork/qml/Main.qml"),
        QStringLiteral("qrc:/MicroWork/qml/Main.qml"),
    };
    for (const QString& candidate : candidates) {
        engine.load(QUrl(candidate));
        if (!engine.rootObjects().isEmpty()) break;
    }
#endif

    if (engine.rootObjects().isEmpty()) {
        qCritical("MicroWork: no root QML object loaded");
        return 2;
    }

    if (smokeTest) {
        runSmokeTest(engine.rootObjects().constFirst());
        return app.exec();
    }

    // Reopen the last online account (works offline from its local copy) and
    // handle a microwork://job/<id> or microwork://profile/<id> link, which the
    // launcher passes on when the app is opened from a shared link.
    auto* online = mw::AppContext::instance()->online();
    if (qEnvironmentVariableIsSet("MW_ONLINE_EMAIL"))   // developer hook, like MW_AUTOLOGIN
        online->signIn(qEnvironmentVariable("MW_ONLINE_EMAIL"), qEnvironmentVariable("MW_ONLINE_PASSWORD"));
    else
        online->resumeOnStartup();
    links.listen(engine, online);

    // Developer hooks for scripted screenshots / demos:
    //   MW_THEME=light|dark  MW_AUTOLOGIN=worker1|employer1|...  MW_START_PAGE=find|jobDetail:3|...
    const QByteArray autoLogin = qgetenv("MW_AUTOLOGIN");
    if (!autoLogin.isEmpty()) {
        auto* auth = mw::AppContext::instance()->auth();
        QObject::connect(auth, &mw::AuthService::loginFailed, &app, [](const QString& reason) {
            qWarning("MicroWork: auto-login failed: %s", qUtf8Printable(reason));
        });
        auth->loginAsDemo(QString::fromUtf8(autoLogin));
    }
    const QByteArray startPage = qgetenv("MW_START_PAGE");
    if (!startPage.isEmpty()) {
        QObject* root = engine.rootObjects().constFirst();
        QTimer::singleShot(qEnvironmentVariableIntValue("MW_START_DELAY_MS") + 250, root, [root, startPage] {
            QMetaObject::invokeMethod(root, "navigate",
                                      Q_ARG(QVariant, QString::fromUtf8(startPage)));
        });
    }
    //   MW_OPEN_DIALOG=<objectName>: opens that dialog on the start page.
    const QByteArray openDialog = qgetenv("MW_OPEN_DIALOG");
    if (!openDialog.isEmpty()) {
        QObject* root = engine.rootObjects().constFirst();
        QTimer::singleShot(900, root, [root, openDialog] {
            if (QObject* d = root->findChild<QObject*>(QString::fromUtf8(openDialog)))
                QMetaObject::invokeMethod(d, "open");
            else
                qWarning("MW_OPEN_DIALOG: no object named %s", openDialog.constData());
        });
    }

    return app.exec();
}
