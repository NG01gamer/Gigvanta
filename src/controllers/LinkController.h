#pragma once

#include <QObject>
#include <QStringList>

class QLocalServer;
class QQmlApplicationEngine;

namespace mw {

class OnlineService;

// gigvanta:// links (and microwork:// ones shared before the rename).
// A link clicked while Gigvanta is already open goes to that window instead
// of opening a second one: the new process hands it over and quits. macOS
// delivers links (and "open" requests) as events rather than arguments, so
// this object also filters QFileOpenEvent on the application.
class LinkController : public QObject
{
public:
    // dataDir picks the per-user server name, so test-mode and real data
    // directories never talk to each other.
    explicit LinkController(const QString& dataDir, QObject* parent = nullptr);
    ~LinkController() override;

    // Keeps the app links found in args. Returns true when another
    // Gigvanta window took them: the caller should then exit.
    // Also starts collecting links that arrive as events before listen().
    bool handOff(const QStringList& args);

    // Opens the links collected so far, then sends every later link (event
    // or another process) to online->openLink() and raises the window.
    void listen(QQmlApplicationEngine& engine, OnlineService* online);

    static QString serverName(const QString& dataDir);
    static QStringList linkArguments(const QStringList& args);
    static void bringToFront(QQmlApplicationEngine& engine);

protected:
    bool eventFilter(QObject* watched, QEvent* event) override;

private:
    void receive(const QString& link);

    QString m_serverName;
    QStringList m_pendingLinks;            // until listen()
    QQmlApplicationEngine* m_engine = nullptr;
    OnlineService* m_online = nullptr;
    QLocalServer* m_server = nullptr;
};

} // namespace mw
