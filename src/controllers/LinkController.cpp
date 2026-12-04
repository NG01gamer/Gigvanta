#include "controllers/LinkController.h"

#include "core/AppLinks.h"
#include "online/OnlineService.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QFileOpenEvent>
#include <QLocalServer>
#include <QLocalSocket>
#include <QQmlApplicationEngine>
#include <QUrl>
#include <QWindow>

#include <utility>

namespace mw {

namespace {
// gigvanta:// or (shared before the rename) microwork://. OnlineService::openLink
// checks the rest and explains a bad link.
bool isLink(const QString& text)
{
    return text.startsWith(links::kScheme + QStringLiteral("://"), Qt::CaseInsensitive)
        || text.startsWith(links::kLegacyScheme + QStringLiteral("://"), Qt::CaseInsensitive);
}
} // namespace

LinkController::LinkController(const QString& dataDir, QObject* parent)
    : QObject(parent)
    , m_serverName(serverName(dataDir))
{
}

LinkController::~LinkController()
{
    if (QCoreApplication::instance()) QCoreApplication::instance()->removeEventFilter(this);
}

QString LinkController::serverName(const QString& dataDir)
{
    return QStringLiteral("Gigvanta-") + QString::fromLatin1(
        QCryptographicHash::hash(dataDir.toUtf8(), QCryptographicHash::Sha256).toHex().left(16));
}

QStringList LinkController::linkArguments(const QStringList& args)
{
    QStringList links;
    for (const QString& arg : args)
        if (isLink(arg)) links << arg;
    return links;
}

bool LinkController::handOff(const QStringList& args)
{
    m_pendingLinks = linkArguments(args);
    if (!m_pendingLinks.isEmpty()) {
        QLocalSocket socket;
        socket.connectToServer(m_serverName);
        if (socket.waitForConnected(500)) {
            socket.write(m_pendingLinks.join(QLatin1Char('\n')).toUtf8() + '\n');
            if (socket.waitForBytesWritten(1000)) return true;   // the open window shows it
        }
    }
    // Links that arrive as macOS events before the window exists are kept too.
    if (QCoreApplication::instance()) QCoreApplication::instance()->installEventFilter(this);
    return false;
}

void LinkController::bringToFront(QQmlApplicationEngine& engine)
{
    if (engine.rootObjects().isEmpty()) return;
    if (auto* w = qobject_cast<QWindow*>(engine.rootObjects().constFirst())) {
        if (w->windowStates() & Qt::WindowMinimized) w->setWindowStates(w->windowStates() & ~Qt::WindowMinimized);
        w->show();
        w->raise();
        w->requestActivate();
    }
}

void LinkController::receive(const QString& link)
{
    if (!m_online) { m_pendingLinks << link; return; }
    m_online->openLink(link);
}

bool LinkController::eventFilter(QObject* watched, QEvent* event)
{
    if (event->type() == QEvent::FileOpen) {
        const QUrl url = static_cast<QFileOpenEvent*>(event)->url();
        if (links::isAppScheme(url.scheme())) {
            receive(url.toString());
            if (m_engine) bringToFront(*m_engine);
            return true;
        }
    }
    return QObject::eventFilter(watched, event);
}

void LinkController::listen(QQmlApplicationEngine& engine, OnlineService* online)
{
    m_engine = &engine;
    m_online = online;
    const QStringList pending = std::exchange(m_pendingLinks, {});
    for (const QString& link : pending) m_online->openLink(link);

    m_server = new QLocalServer(this);
    m_server->setSocketOptions(QLocalServer::UserAccessOption);
    // Another Gigvanta window may already receive links: leave its name
    // alone (listening anyway would take it over). Only a name nobody
    // answers on is a leftover from a crash and safe to replace.
    QLocalSocket probe;
    probe.connectToServer(m_serverName);
    if (probe.waitForConnected(300)) {
        probe.disconnectFromServer();
    } else {
        QLocalServer::removeServer(m_serverName);
        if (!m_server->listen(m_serverName))
            qWarning("Gigvanta: can't receive links (%s)", qUtf8Printable(m_server->errorString()));
    }
    connect(m_server, &QLocalServer::newConnection, this, [this] {
        while (QLocalSocket* socket = m_server->nextPendingConnection()) {
            connect(socket, &QLocalSocket::disconnected, socket, &QObject::deleteLater);
            connect(socket, &QLocalSocket::readyRead, socket, [this, socket] {
                while (socket->canReadLine()) {
                    const QString line = QString::fromUtf8(socket->readLine()).trimmed();
                    if (isLink(line)) m_online->openLink(line);
                }
                bringToFront(*m_engine);
            });
        }
    });
}

} // namespace mw
