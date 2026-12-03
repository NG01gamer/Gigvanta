#include "LocalOnlyNetwork.h"

#include <QNetworkAccessManager>
#include <QNetworkRequest>
#include <QQmlEngine>
#include <QQmlNetworkAccessManagerFactory>

namespace mw {

namespace {

// Everything the QML front end legitimately loads ships with the app.
bool isLocal(const QUrl& url)
{
    const QString scheme = url.scheme().toLower();
    return scheme == QLatin1String("qrc") || scheme == QLatin1String("file")
        || scheme == QLatin1String("data") || scheme.isEmpty();
}

class LocalOnlyAccessManager : public QNetworkAccessManager
{
public:
    using QNetworkAccessManager::QNetworkAccessManager;

protected:
    QNetworkReply* createRequest(Operation op, const QNetworkRequest& request, QIODevice* data) override
    {
        if (isLocal(request.url()))
            return QNetworkAccessManager::createRequest(op, request, data);
        // An unsupported scheme fails at once, without touching the network.
        QNetworkRequest refused(request);
        refused.setUrl(QUrl(QStringLiteral("blocked:")));
        return QNetworkAccessManager::createRequest(op, refused, nullptr);
    }
};

class LocalOnlyFactory : public QQmlNetworkAccessManagerFactory
{
public:
    QNetworkAccessManager* create(QObject* parent) override
    {
        return new LocalOnlyAccessManager(parent);   // the engine deletes its replies
    }
};

} // namespace

void installLocalOnlyNetwork(QQmlEngine& engine)
{
    // The engine takes no ownership; one factory per engine, kept alive with it.
    auto* factory = new LocalOnlyFactory;
    engine.setNetworkAccessManagerFactory(factory);
    QObject::connect(&engine, &QObject::destroyed, [factory] { delete factory; });
}

} // namespace mw
