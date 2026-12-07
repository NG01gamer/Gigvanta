#pragma once

#include <QByteArray>
#include <QList>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QTimer>
#include <QUrl>
#include <functional>

class QTcpServer;
class QTcpSocket;

namespace mw {

// Cloudflare's bot check (Turnstile), passed in the system browser.
//
// When the server asks for the check, start() opens the website's check
// page (checkPage) in the browser with ?port=<p>&state=<s>&lang=<l>. Once
// the person passes it there, the page sends the browser to
// http://127.0.0.1:<p>/turnstile?state=<s>&token=<pass>, which this object
// receives (a one-shot local port, as RFC 8252 does for sign-in).
//
// It listens on 127.0.0.1 only, on a port the system picks, and takes
// exactly one request with the right state (64 random hex characters, new
// for every start); any other request is answered 400 or 404 and changes
// nothing. Only a request whose Host is this port's own (127.0.0.1:<p>)
// and whose path is exactly /turnstile counts, and at most 16 connections
// are kept open at once. It stops listening after that request, on
// cancel(), after the timeout (5 minutes), or when the browser can't be
// opened.
//
// Every start() ends in exactly one tokenReceived(token) or failed(reason),
// reason being "browser" (the browser couldn't be opened), "cancelled",
// "timeout" or "listen" (no local port could be opened).
class HumanCheck : public QObject
{
    Q_OBJECT
public:
    // Opens a URL in the browser; false when it couldn't.
    using Opener = std::function<bool(const QUrl&)>;
    // Without an opener, QDesktopServices::openUrl.
    explicit HumanCheck(QObject* parent = nullptr, Opener opener = {});
    ~HumanCheck() override;

    // lang: "cs" or "en" (anything else is "en"), for the page and the reply.
    void start(const QUrl& checkPage, const QString& lang);
    void cancel();
    void setTimeoutMs(int ms);

    bool isActive() const;
    quint16 port() const;

signals:
    void tokenReceived(const QString& token);
    void failed(const QString& reason);

private:
    void onConnection();
    void handle(QTcpSocket* socket);
    void reply(QTcpSocket* socket, int status, const QByteArray& reason, const QByteArray& html);
    // Stops listening and drops every connection but `keep`.
    void stop(QTcpSocket* keep = nullptr);
    void finish(const QString& reason);

    Opener m_opener;
    QTcpServer* m_server = nullptr;
    QList<QPointer<QTcpSocket>> m_open;   // oldest first
    QTimer m_timeout;
    QByteArray m_state;
    QString m_lang;
    QByteArray m_successPage;
};

} // namespace mw
