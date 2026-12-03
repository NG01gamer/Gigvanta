// Other people's text must never make the app contact a server: a message or
// job description like  <img src="http://tracker/p.png">  would otherwise be
// fetched as soon as it is shown, revealing the reader's IP address.
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickItem>
#include <QTcpServer>
#include <QtTest>

#include "utils/LocalOnlyNetwork.h"

class TestLocalNetwork : public QObject
{
    Q_OBJECT

    // Shows `qml` (with PORT replaced by a listening local port) and reports
    // whether anything connected to that port.
    static bool fetched(QQmlEngine& engine, QByteArray qml)
    {
        QTcpServer tracker;
        if (!tracker.listen(QHostAddress::LocalHost)) qFatal("no free port");
        QQmlComponent component(&engine);
        component.setData(qml.replace("PORT", QByteArray::number(tracker.serverPort())), QUrl());
        std::unique_ptr<QObject> item(component.create());
        if (!item) qFatal("%s", qPrintable(component.errorString()));
        return tracker.waitForNewConnection(1500);
    }

private slots:
    void remoteImagesInTextAreNeverFetched()
    {
        QQmlEngine engine;
        mw::installLocalOnlyNetwork(engine);
        // Default AutoText: Qt renders the <img> as rich text and loads it.
        QVERIFY(!fetched(engine, "import QtQuick\n"
                                 "Text { text: '<img src=\"http://127.0.0.1:PORT/p.png?who=reader\">hello' }\n"));
    }

    void remoteImagesAreBlockedEverywhereInQml()
    {
        QQmlEngine engine;
        mw::installLocalOnlyNetwork(engine);
        QVERIFY(!fetched(engine, "import QtQuick\nImage { source: 'http://127.0.0.1:PORT/p.png' }\n"));
    }

    void localResourcesStillLoad()
    {
        QQmlEngine engine;
        mw::installLocalOnlyNetwork(engine);
        QQmlComponent component(&engine);
        component.setData("import QtQuick\nImage { source: 'data:image/svg+xml;utf8,<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\"/>' }", QUrl());
        std::unique_ptr<QObject> image(component.create());
        QVERIFY2(image, qPrintable(component.errorString()));
    }
};

QTEST_MAIN(TestLocalNetwork)
#include "tst_local_network.moc"
