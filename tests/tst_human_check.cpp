// HumanCheck: the one-shot local port that receives the bot-check pass from
// the browser. No network beyond this computer, no real browser: the opener
// only records the page it was asked to open.

#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QRegularExpression>
#include <QPointer>
#include <QElapsedTimer>
#include <QSignalSpy>
#include <QTcpServer>
#include <QTcpSocket>
#include <QUrlQuery>
#include <QtTest>
#include <memory>
#include <vector>

#include "online/HumanCheck.h"

using namespace mw;

class TestHumanCheck : public QObject
{
    Q_OBJECT

    QNetworkAccessManager net;

    struct Answer {
        int status = 0;   // 0: no HTTP answer (e.g. connection refused)
        QNetworkReply::NetworkError error = QNetworkReply::NoError;
        QByteArray body;
    };
    // A GET to the receiver, as the browser would send it.
    Answer get(quint16 port, const QString& pathAndQuery)
    {
        QNetworkRequest req(QUrl(QStringLiteral("http://127.0.0.1:%1%2").arg(port).arg(pathAndQuery)));
        req.setTransferTimeout(5000);
        QNetworkReply* reply = net.get(req);
        QSignalSpy done(reply, &QNetworkReply::finished);
        if (!reply->isFinished()) done.wait(6000);
        Answer a;
        a.status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        a.error = reply->error();
        a.body = reply->readAll();
        reply->deleteLater();
        return a;
    }
    // Starts `check` and returns the page URL it asked the browser to open.
    QUrl startAndCapture(HumanCheck& check, const QString& lang = QStringLiteral("en"))
    {
        check.start(QUrl(QStringLiteral("https://example.invalid/site/check.html")), lang);
        return opened;
    }
    QUrl opened;
    int opens = 0;
    HumanCheck::Opener recorder()
    {
        return [this](const QUrl& url) { opened = url; ++opens; return true; };
    }
    static QString state(const QUrl& page) { return QUrlQuery(page).queryItemValue(QStringLiteral("state")); }

    // Sends `request` as it is on a plain connection and returns the status
    // code of the answer (0: none, e.g. the connection was dropped).
    static int rawStatus(quint16 port, const QByteArray& request)
    {
        QTcpSocket socket;
        socket.setProxy(QNetworkProxy::NoProxy);
        socket.connectToHost(QHostAddress::LocalHost, port);
        if (!socket.waitForConnected(3000)) return 0;
        socket.write(request);
        socket.flush();
        QByteArray answer;
        QElapsedTimer t;
        t.start();
        while (!answer.contains("\r\n") && socket.state() == QAbstractSocket::ConnectedState && t.elapsed() < 5000) {
            QTest::qWait(10);   // the receiver runs in this thread
            answer += socket.readAll();
        }
        answer += socket.readAll();
        const QList<QByteArray> line = answer.left(answer.indexOf("\r\n")).split(' ');
        return line.size() >= 2 ? line[1].toInt() : 0;
    }
    static QByteArray getRequest(const QString& target, const QByteArray& host)
    {
        QByteArray r = "GET " + target.toLatin1() + " HTTP/1.1\r\n";
        if (!host.isNull()) r += "Host: " + host + "\r\n";
        return r + "Connection: close\r\n\r\n";
    }

private slots:
    void initTestCase()
    {
        net.setProxy(QNetworkProxy::NoProxy);
    }
    void init()
    {
        opened = QUrl();
        opens = 0;
    }

    void opensThePageWithPortStateAndLanguage()
    {
        HumanCheck check(nullptr, recorder());
        const QUrl page = startAndCapture(check, QStringLiteral("cs"));
        QCOMPARE(opens, 1);
        QVERIFY(check.isActive());
        QCOMPARE(page.host(), QStringLiteral("example.invalid"));
        QCOMPARE(page.path(), QStringLiteral("/site/check.html"));
        const QUrlQuery q(page);
        QCOMPARE(q.queryItemValue(QStringLiteral("port")).toUInt(), uint(check.port()));
        QVERIFY(check.port() > 0);
        QVERIFY(QRegularExpression(QStringLiteral("^[0-9a-f]{64}$")).match(state(page)).hasMatch());
        QCOMPARE(q.queryItemValue(QStringLiteral("lang")), QStringLiteral("cs"));

        // A new check gets a new state.
        HumanCheck other(nullptr, recorder());
        const QUrl page2 = startAndCapture(other);
        QVERIFY(state(page2) != state(page));
        QCOMPARE(QUrlQuery(page2).queryItemValue(QStringLiteral("lang")), QStringLiteral("en"));
        check.cancel();
        other.cancel();
    }

    void acceptsOneRequestWithTheRightState()
    {
        HumanCheck check(nullptr, recorder());
        QSignalSpy token(&check, &HumanCheck::tokenReceived);
        QSignalSpy failed(&check, &HumanCheck::failed);
        const QUrl page = startAndCapture(check);
        const quint16 port = check.port();
        const QString path = QStringLiteral("/turnstile?state=%1&token=abc").arg(state(page));

        const Answer a = get(port, path);
        QCOMPARE(a.status, 200);
        QVERIFY(a.body.contains("Gigvanta"));
        QCOMPARE(token.count(), 1);
        QCOMPARE(token.first().at(0).toString(), QStringLiteral("abc"));
        QVERIFY(!check.isActive());

        // The port is closed: the same request again gets nowhere.
        const Answer again = get(port, path);
        QCOMPARE(again.status, 0);
        QVERIFY(again.error != QNetworkReply::NoError);
        QTest::qWait(50);
        QCOMPARE(token.count(), 1);
        QCOMPARE(failed.count(), 0);
    }

    // OnlineService lets go of the check (deleteLater) as soon as the token
    // is in; the browser must still get its page, not an empty answer.
    void theBrowserGetsItsPageAfterTheCheckIsGone()
    {
        auto* check = new HumanCheck(nullptr, recorder());
        connect(check, &HumanCheck::tokenReceived, check, &QObject::deleteLater);
        QPointer<HumanCheck> alive(check);
        const QUrl page = startAndCapture(*check);
        const Answer a = get(check->port(), QStringLiteral("/turnstile?state=%1&token=abc").arg(state(page)));
        QCOMPARE(a.status, 200);
        QVERIFY(a.body.contains("Gigvanta"));
        QTRY_VERIFY(alive.isNull());
    }

    void refusesAWrongOrMissingState()
    {
        HumanCheck check(nullptr, recorder());
        QSignalSpy token(&check, &HumanCheck::tokenReceived);
        QSignalSpy failed(&check, &HumanCheck::failed);
        const QUrl page = startAndCapture(check);
        const quint16 port = check.port();
        const QString s = state(page);

        QCOMPARE(get(port, QStringLiteral("/turnstile?state=bad&token=evil")).status, 400);
        QCOMPARE(get(port, QStringLiteral("/turnstile?token=evil")).status, 400);
        // One character off, same length.
        QString close = s;
        close[0] = close[0] == QLatin1Char('a') ? QLatin1Char('b') : QLatin1Char('a');
        QCOMPARE(get(port, QStringLiteral("/turnstile?state=%1&token=evil").arg(close)).status, 400);
        // The right state but no token.
        QCOMPARE(get(port, QStringLiteral("/turnstile?state=%1").arg(s)).status, 400);
        // Anything but GET /turnstile.
        QCOMPARE(get(port, QStringLiteral("/other?state=%1&token=evil").arg(s)).status, 404);
        QCOMPARE(token.count(), 0);
        QCOMPARE(failed.count(), 0);
        QVERIFY(check.isActive());

        // The real callback still works, once.
        QCOMPARE(get(port, QStringLiteral("/turnstile?state=%1&token=good").arg(s)).status, 200);
        QCOMPARE(token.count(), 1);
        QCOMPARE(token.first().at(0).toString(), QStringLiteral("good"));
        QCOMPARE(failed.count(), 0);
    }

    // A page on another site that has its name point at 127.0.0.1 (DNS
    // rebinding) sends its own host name: only this port's own is taken.
    void refusesAnotherHost()
    {
        HumanCheck check(nullptr, recorder());
        QSignalSpy token(&check, &HumanCheck::tokenReceived);
        const QUrl page = startAndCapture(check);
        const quint16 port = check.port();
        const QString target = QStringLiteral("/turnstile?state=%1&token=evil").arg(state(page));
        const QByteArray own = "127.0.0.1:" + QByteArray::number(port);

        QCOMPARE(rawStatus(port, getRequest(target, "evil.example:" + QByteArray::number(port))), 400);
        QCOMPARE(rawStatus(port, getRequest(target, "localhost:" + QByteArray::number(port))), 400);
        QCOMPARE(rawStatus(port, getRequest(target, "127.0.0.1")), 400);
        QCOMPARE(rawStatus(port, getRequest(target, QByteArray())), 400);   // no Host at all
        // Two Host lines, the second one the right one.
        QCOMPARE(rawStatus(port, "GET " + target.toLatin1() + " HTTP/1.1\r\nHost: evil.example\r\nHost: "
                                     + own + "\r\n\r\n"), 400);
        QCOMPARE(token.count(), 0);
        QVERIFY(check.isActive());

        QCOMPARE(rawStatus(port, getRequest(QStringLiteral("/turnstile?state=%1&token=good").arg(state(page)),
                                            "127.0.0.1:" + QByteArray::number(port))), 200);
        QCOMPARE(token.count(), 1);
        QCOMPARE(token.first().at(0).toString(), QStringLiteral("good"));
    }

    // The path is compared as sent, not after decoding.
    void refusesAnEncodedPath()
    {
        HumanCheck check(nullptr, recorder());
        QSignalSpy token(&check, &HumanCheck::tokenReceived);
        const QUrl page = startAndCapture(check);
        const quint16 port = check.port();
        const QByteArray host = "127.0.0.1:" + QByteArray::number(port);
        for (const char* path : { "/%74urnstile", "/turnstile/", "//turnstile", "/turnstile%3F", "/./turnstile" })
            QCOMPARE(rawStatus(port, getRequest(QStringLiteral("%1?state=%2&token=x").arg(QLatin1String(path), state(page)),
                                                host)), 404);
        QCOMPARE(token.count(), 0);
        QCOMPARE(rawStatus(port, getRequest(QStringLiteral("/turnstile?state=%1&token=x").arg(state(page)), host)), 200);
        QCOMPARE(token.count(), 1);
    }

    // Idle connections from another program can't use up the app's file
    // handles: only a few are kept open, and the real callback still gets in.
    void keepsOnlyAFewConnectionsOpen()
    {
        HumanCheck check(nullptr, recorder());
        QSignalSpy token(&check, &HumanCheck::tokenReceived);
        const QUrl page = startAndCapture(check);
        const quint16 port = check.port();
        auto* server = check.findChild<QTcpServer*>();
        QVERIFY(server);

        std::vector<std::unique_ptr<QTcpSocket>> idle;
        for (int i = 0; i < 60; ++i) {
            auto s = std::make_unique<QTcpSocket>();
            s->setProxy(QNetworkProxy::NoProxy);
            s->connectToHost(QHostAddress::LocalHost, port);
            idle.push_back(std::move(s));
            QTest::qWait(5);
        }
        QTest::qWait(300);
        QVERIFY2(server->findChildren<QTcpSocket*>().size() <= 16,
                 qPrintable(QString::number(server->findChildren<QTcpSocket*>().size())));

        const Answer a = get(port, QStringLiteral("/turnstile?state=%1&token=good").arg(state(page)));
        QCOMPARE(a.status, 200);
        QCOMPARE(token.count(), 1);
    }

    void listensOnLoopbackOnly()
    {
        HumanCheck check(nullptr, recorder());
        startAndCapture(check);
        auto* server = check.findChild<QTcpServer*>();
        QVERIFY(server);
        QVERIFY(server->isListening());
        QCOMPARE(server->serverAddress(), QHostAddress(QHostAddress::LocalHost));
        check.cancel();
    }

    void cancelAndTimeoutEndIt()
    {
        {
            HumanCheck check(nullptr, recorder());
            QSignalSpy failed(&check, &HumanCheck::failed);
            QSignalSpy token(&check, &HumanCheck::tokenReceived);
            const QUrl page = startAndCapture(check);
            const quint16 port = check.port();
            check.cancel();
            QCOMPARE(failed.count(), 1);
            QCOMPARE(failed.first().at(0).toString(), QStringLiteral("cancelled"));
            QVERIFY(!check.isActive());
            QCOMPARE(get(port, QStringLiteral("/turnstile?state=%1&token=late").arg(state(page))).status, 0);
            check.cancel();   // nothing left to cancel: no second signal
            QCOMPARE(failed.count(), 1);
            QCOMPARE(token.count(), 0);
        }
        {
            HumanCheck check(nullptr, recorder());
            QSignalSpy failed(&check, &HumanCheck::failed);
            check.setTimeoutMs(50);
            const QUrl page = startAndCapture(check);
            const quint16 port = check.port();
            QVERIFY(failed.wait(2000));
            QCOMPARE(failed.count(), 1);
            QCOMPARE(failed.first().at(0).toString(), QStringLiteral("timeout"));
            QVERIFY(!check.isActive());
            QCOMPARE(get(port, QStringLiteral("/turnstile?state=%1&token=late").arg(state(page))).status, 0);
            QCOMPARE(failed.count(), 1);
        }
    }

    void aBrowserThatWontOpenFailsAtOnce()
    {
        quint16 port = 0;
        HumanCheck check(nullptr, [&](const QUrl& url) {
            port = QUrlQuery(url).queryItemValue(QStringLiteral("port")).toUShort();
            return false;
        });
        QSignalSpy failed(&check, &HumanCheck::failed);
        QSignalSpy token(&check, &HumanCheck::tokenReceived);
        check.start(QUrl(QStringLiteral("https://example.invalid/check.html")), QStringLiteral("en"));
        QCOMPARE(failed.count(), 1);
        QCOMPARE(failed.first().at(0).toString(), QStringLiteral("browser"));
        QVERIFY(!check.isActive());
        QVERIFY(port > 0);
        QCOMPARE(get(port, QStringLiteral("/turnstile?state=x&token=y")).status, 0);
        QCOMPARE(token.count(), 0);
    }

    void czechReplyWhenAskedInCzech()
    {
        HumanCheck check(nullptr, recorder());
        const QUrl page = startAndCapture(check, QStringLiteral("cs"));
        const Answer a = get(check.port(), QStringLiteral("/turnstile?state=%1&token=t").arg(state(page)));
        QCOMPARE(a.status, 200);
        QVERIFY(QString::fromUtf8(a.body).contains(QStringLiteral("Tuto kartu můžete zavřít a vrátit se do Gigvanty.")));
        QVERIFY(QString::fromUtf8(a.body).contains(QStringLiteral("You can close this tab and go back to Gigvanta.")));
    }
};

QTEST_GUILESS_MAIN(TestHumanCheck)
#include "tst_human_check.moc"
