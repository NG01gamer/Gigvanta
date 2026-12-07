#include "online/HumanCheck.h"

#include <QDesktopServices>
#include <QRandomGenerator>
#include <QTcpServer>
#include <QTcpSocket>
#include <QUrlQuery>

namespace mw {

namespace {

constexpr int kDefaultTimeoutMs = 5 * 60 * 1000;
// A request line and headers longer than this aren't the check page's.
constexpr qsizetype kMaxRequestBytes = 16 * 1024;
// A connection that hasn't sent its request by then is dropped.
constexpr int kRequestTimeoutMs = 10000;
// Connections kept open at once; beyond that the oldest is dropped, so idle
// connections from another program can't use up the app's file handles
// (the browser sends its request as soon as it connects).
constexpr qsizetype kMaxOpenConnections = 16;

bool sameSecret(const QByteArray& a, const QByteArray& b)
{
    if (a.size() != b.size() || a.isEmpty()) return false;
    unsigned char diff = 0;
    for (qsizetype i = 0; i < a.size(); ++i) diff |= static_cast<unsigned char>(a[i] ^ b[i]);
    return diff == 0;
}

QByteArray page(const QString& lang, const QString& title, const QString& textEn, const QString& textCs)
{
    QString body = QStringLiteral("<p>%1</p>").arg(textEn);
    if (lang == QLatin1String("cs")) body = QStringLiteral("<p lang=\"cs\">%1</p>").arg(textCs) + body;
    return QStringLiteral(
               "<!doctype html><html lang=\"%1\"><head><meta charset=\"utf-8\">"
               "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
               "<title>%2</title><style>body{font-family:system-ui,sans-serif;max-width:32rem;"
               "margin:4rem auto;padding:0 1rem;line-height:1.5;color:#1d1d1f;background:#fff}"
               "@media (prefers-color-scheme:dark){body{color:#f2f2f2;background:#161616}}</style>"
               "</head><body><h1>Gigvanta</h1>%3</body></html>")
        .arg(lang, title, body)
        .toUtf8();
}

} // namespace

HumanCheck::HumanCheck(QObject* parent, Opener opener)
    : QObject(parent)
    , m_opener(opener ? std::move(opener) : Opener([](const QUrl& url) { return QDesktopServices::openUrl(url); }))
{
    m_timeout.setSingleShot(true);
    m_timeout.setInterval(kDefaultTimeoutMs);
    connect(&m_timeout, &QTimer::timeout, this, [this] { finish(QStringLiteral("timeout")); });
}

HumanCheck::~HumanCheck()
{
    stop();
}

bool HumanCheck::isActive() const { return m_server && m_server->isListening(); }
quint16 HumanCheck::port() const { return m_server ? m_server->serverPort() : 0; }

void HumanCheck::setTimeoutMs(int ms)
{
    m_timeout.setInterval(ms);
    if (m_timeout.isActive()) m_timeout.start();
}

void HumanCheck::start(const QUrl& checkPage, const QString& lang)
{
    if (isActive()) finish(QStringLiteral("cancelled"));   // the one before ends first

    m_lang = lang == QLatin1String("cs") ? QStringLiteral("cs") : QStringLiteral("en");
    m_successPage = page(m_lang, QStringLiteral("Gigvanta"),
                         QStringLiteral("You can close this tab and go back to Gigvanta."),
                         QStringLiteral("Tuto kartu můžete zavřít a vrátit se do Gigvanty."));
    QByteArray random(32, Qt::Uninitialized);
    QRandomGenerator::system()->generate(reinterpret_cast<quint32*>(random.data()),
                                         reinterpret_cast<quint32*>(random.data() + random.size()));
    m_state = random.toHex();

    m_server = new QTcpServer(this);
    connect(m_server, &QTcpServer::newConnection, this, &HumanCheck::onConnection);
    if (!m_server->listen(QHostAddress::LocalHost, 0)) {
        finish(QStringLiteral("listen"));
        return;
    }

    QUrl url = checkPage;
    QUrlQuery query(url);
    query.addQueryItem(QStringLiteral("port"), QString::number(m_server->serverPort()));
    query.addQueryItem(QStringLiteral("state"), QString::fromLatin1(m_state));
    query.addQueryItem(QStringLiteral("lang"), m_lang);
    url.setQuery(query);

    m_timeout.start();
    if (!m_opener(url)) finish(QStringLiteral("browser"));
}

void HumanCheck::cancel()
{
    if (isActive()) finish(QStringLiteral("cancelled"));
}

void HumanCheck::finish(const QString& reason)
{
    stop();
    emit failed(reason);
}

void HumanCheck::stop(QTcpSocket* keep)
{
    m_timeout.stop();
    m_state.clear();
    m_open.clear();
    if (!m_server) return;
    m_server->close();
    for (QTcpSocket* s : m_server->findChildren<QTcpSocket*>()) {
        if (s == keep) continue;
        s->disconnect(this);
        s->abort();
        s->deleteLater();
    }
    if (keep) {
        // Outlives the server and this check (which its owner may delete as
        // soon as the token is in) until its reply is out: it deletes itself
        // when the browser has disconnected, or at its request timeout.
        keep->disconnect(this);
        keep->setParent(nullptr);
    }
    m_server->deleteLater();
    m_server = nullptr;
}

void HumanCheck::onConnection()
{
    while (m_server && m_server->hasPendingConnections()) {
        QTcpSocket* socket = m_server->nextPendingConnection();   // a child of the server
        m_open.removeAll(nullptr);
        while (m_open.size() >= kMaxOpenConnections) {
            QTcpSocket* oldest = m_open.takeFirst();
            oldest->disconnect(this);
            oldest->abort();
            oldest->deleteLater();
        }
        m_open.append(socket);
        connect(socket, &QTcpSocket::readyRead, this, [this, socket] { handle(socket); });
        connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
        QTimer::singleShot(kRequestTimeoutMs, socket, [socket] { socket->abort(); socket->deleteLater(); });
    }
}

void HumanCheck::handle(QTcpSocket* socket)
{
    if (socket->property("answered").toBool()) { socket->readAll(); return; }
    const QByteArray buffered = socket->peek(kMaxRequestBytes + 1);
    const qsizetype end = buffered.indexOf("\r\n\r\n");
    if (end < 0) {
        if (buffered.size() > kMaxRequestBytes)
            reply(socket, 400, "Bad Request", QByteArray());
        return;   // wait for the rest
    }
    const QByteArray head = socket->read(end + 4);
    const QList<QByteArray> requestLine = head.left(head.indexOf("\r\n")).split(' ');
    if (requestLine.size() != 3 || !requestLine[2].startsWith("HTTP/1.")) {
        reply(socket, 400, "Bad Request", QByteArray());
        return;
    }
    if (requestLine[0] != "GET") {
        reply(socket, 405, "Method Not Allowed", QByteArray());
        return;
    }
    // Only this port's own name: a page on another site whose name was made
    // to point at 127.0.0.1 (DNS rebinding) sends that name instead.
    QList<QByteArray> hosts;
    const QList<QByteArray> lines = head.left(end).split('\n');
    for (qsizetype i = 1; i < lines.size(); ++i) {
        const QByteArray line = lines[i].trimmed();
        const qsizetype colon = line.indexOf(':');
        if (colon > 0 && line.left(colon).trimmed().toLower() == "host") hosts << line.mid(colon + 1).trimmed();
    }
    if (hosts.size() != 1 || hosts[0] != "127.0.0.1:" + QByteArray::number(m_server->serverPort())) {
        reply(socket, 400, "Bad Request", QByteArray());
        return;
    }
    // The path as sent (no decoding: /%74urnstile isn't it).
    const QByteArray rawTarget = requestLine[1];
    const qsizetype question = rawTarget.indexOf('?');
    const QByteArray rawPath = question < 0 ? rawTarget : rawTarget.left(question);
    const QUrl target(QString::fromLatin1(rawTarget), QUrl::StrictMode);
    if (rawPath != "/turnstile" || !target.isValid() || !target.host().isEmpty() || target.hasFragment()) {
        reply(socket, 404, "Not Found", QByteArray());
        return;
    }
    const QUrlQuery query(target);
    const QByteArray state = query.queryItemValue(QStringLiteral("state"), QUrl::FullyDecoded).toLatin1();
    const QString token = query.queryItemValue(QStringLiteral("token"), QUrl::FullyDecoded);
    if (!sameSecret(state, m_state) || token.isEmpty()) {
        reply(socket, 400, "Bad Request",
              page(m_lang, QStringLiteral("Gigvanta"),
                   QStringLiteral("This link isn't the one Gigvanta is waiting for."),
                   QStringLiteral("Na tento odkaz Gigvanta nečeká.")));
        return;
    }
    reply(socket, 200, "OK", m_successPage);
    stop(socket);
    emit tokenReceived(token);
}

void HumanCheck::reply(QTcpSocket* socket, int status, const QByteArray& reason, const QByteArray& html)
{
    socket->setProperty("answered", true);
    QByteArray out = "HTTP/1.1 " + QByteArray::number(status) + ' ' + reason + "\r\n";
    out += "Content-Type: text/html; charset=utf-8\r\n";
    out += "Content-Length: " + QByteArray::number(html.size()) + "\r\n";
    out += "Cache-Control: no-store\r\n";
    out += "Referrer-Policy: no-referrer\r\n";
    out += "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\n";
    out += "Connection: close\r\n\r\n";
    out += html;
    socket->write(out);
    socket->disconnectFromHost();
}

} // namespace mw
