#include "online/SupabaseClient.h"

#include <QDateTime>
#include <QJsonArray>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>

namespace mw {

namespace {
constexpr int kTimeoutMs = 20000;
constexpr qint64 kRefreshMarginSecs = 60;

// GoTrue reads the bot-check pass from gotrue_meta_security.captcha_token.
QJsonObject withCaptcha(QJsonObject body, const QString& captchaToken)
{
    if (!captchaToken.isEmpty())
        body.insert(QStringLiteral("gotrue_meta_security"), QJsonObject{ { "captcha_token", captchaToken } });
    return body;
}
}

SupabaseClient::SupabaseClient(QUrl baseUrl, QString anonKey, QObject* parent)
    : QObject(parent)
    , m_net(new QNetworkAccessManager(this))
    , m_base(std::move(baseUrl))
    , m_anonKey(std::move(anonKey))
{
}

SupabaseClient::Reply SupabaseClient::parse(QNetworkReply* reply)
{
    Reply r;
    r.status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const QByteArray data = reply->readAll();
    r.body = data;
    r.json = QJsonDocument::fromJson(data);
    // RFC 1123, e.g. "Sat, 05 Dec 2026 18:26:54 GMT"; a gateway may add a
    // second one after a comma, so only the first is read.
    const QByteArray date = reply->rawHeader("Date").left(29);
    if (date.endsWith(" GMT"))
        r.date = QDateTime::fromString(QString::fromLatin1(date.chopped(4) + " +0000"), Qt::RFC2822Date);
    if (r.ok()) return r;

    // A refused new chat is answered without an error body, so that the
    // server keeps counting it: the reason comes in a header instead, and is
    // read like an error's hint.
    const QByteArray refusal = reply->rawHeader("X-Gigvanta-Refusal");
    if (!refusal.isEmpty() && !r.json.isObject())
        r.json = QJsonDocument(QJsonObject{ { "hint", QString::fromLatin1(refusal) },
                                            { "message", QStringLiteral("refused: %1").arg(QString::fromLatin1(refusal)) } });

    // GoTrue: {msg | error_description | message}; PostgREST: {message, details, hint}.
    const QJsonObject o = r.json.object();
    for (const char* key : { "msg", "error_description", "message", "error" }) {
        const QString v = o.value(QLatin1String(key)).toString();
        if (!v.isEmpty()) { r.error = v; break; }
    }
    if (r.error.isEmpty())
        r.error = r.status == 0 ? reply->errorString() : QStringLiteral("HTTP %1").arg(r.status);
    return r;
}

void SupabaseClient::send(const QByteArray& method, const QUrl& url, const QJsonDocument& body,
                          const QString& prefer, bool authed, Callback done, const Headers& headers)
{
    QNetworkRequest req(url);
    req.setTransferTimeout(kTimeoutMs);
    req.setRawHeader("apikey", m_anonKey.toUtf8());
    req.setRawHeader("Authorization",
                     "Bearer " + (authed && !m_accessToken.isEmpty() ? m_accessToken : m_anonKey).toUtf8());
    req.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    if (!prefer.isEmpty()) req.setRawHeader("Prefer", prefer.toUtf8());
    for (const auto& [name, value] : headers) req.setRawHeader(name, value);

    const QByteArray payload = body.isNull() ? QByteArray() : body.toJson(QJsonDocument::Compact);
    QNetworkReply* reply = m_net->sendCustomRequest(req, method, payload);
    connect(reply, &QNetworkReply::finished, this, [reply, done] {
        reply->deleteLater();
        done(parse(reply));
    });
}

void SupabaseClient::storeSession(const QJsonObject& s)
{
    m_accessToken = s.value(QStringLiteral("access_token")).toString();
    m_refreshToken = s.value(QStringLiteral("refresh_token")).toString();
    m_expiresAt = QDateTime::currentSecsSinceEpoch() + s.value(QStringLiteral("expires_in")).toInt(3600);
    const QJsonObject user = s.value(QStringLiteral("user")).toObject();
    m_userId = user.value(QStringLiteral("id")).toString();
    m_email = user.value(QStringLiteral("email")).toString();
    emit sessionChanged();
}

void SupabaseClient::authCall(const QString& path, const QJsonObject& body, Callback done)
{
    QUrl url = m_base;
    url.setPath(m_base.path() + QStringLiteral("/auth/v1/") + path.section(QLatin1Char('?'), 0, 0));
    if (path.contains(QLatin1Char('?'))) url.setQuery(path.section(QLatin1Char('?'), 1));
    send("POST", url, QJsonDocument(body), {}, false, [this, done, gen = m_generation](const Reply& r) {
        if (gen != m_generation) return;   // signed out (or the sign-in was cancelled) meanwhile
        if (r.ok() && r.json.object().contains(QStringLiteral("access_token")))
            storeSession(r.json.object());
        done(r);
    });
}

void SupabaseClient::signUp(const QString& email, const QString& password, const QVariantMap& metadata,
                            Callback done, const QString& captchaToken)
{
    authCall(QStringLiteral("signup"),
             withCaptcha({ { "email", email.trimmed() }, { "password", password },
                           { "data", QJsonObject::fromVariantMap(metadata) } }, captchaToken),
             std::move(done));
}

void SupabaseClient::signIn(const QString& email, const QString& password, Callback done,
                            const QString& captchaToken)
{
    authCall(QStringLiteral("token?grant_type=password"),
             withCaptcha({ { "email", email.trimmed() }, { "password", password } }, captchaToken), std::move(done));
}

void SupabaseClient::resume(const QString& refreshToken, Callback done)
{
    authCall(QStringLiteral("token?grant_type=refresh_token"),
             { { "refresh_token", refreshToken } }, std::move(done));
}

void SupabaseClient::signOut()
{
    ++m_generation;
    m_refreshing = false;
    m_waitingForRefresh.clear();
    if (!m_accessToken.isEmpty()) {
        // scope=local: without it the server ends every session of the
        // person, signing them out on their other computers too.
        QUrl url = m_base;
        url.setPath(m_base.path() + QStringLiteral("/auth/v1/logout"));
        url.setQuery(QStringLiteral("scope=local"));
        send("POST", url, {}, {}, true, [](const Reply&) {});
    }
    m_accessToken.clear();
    m_refreshToken.clear();
    m_userId.clear();
    m_email.clear();
    m_expiresAt = 0;
    emit sessionChanged();
}

void SupabaseClient::signInAgain(const QString& password, Callback done, const QString& captchaToken)
{
    // After any refresh still on its way, so that it can't bring back the
    // session this one replaces.
    withFreshToken([=, this, gen = m_generation](bool ok) {
        if (gen != m_generation) return;
        if (!ok) {
            Reply r;
            r.error = tr("You're signed out. Sign in again first.");
            done(r);
            return;
        }
        QUrl url = m_base;
        url.setPath(m_base.path() + QStringLiteral("/auth/v1/token"));
        url.setQuery(QStringLiteral("grant_type=password"));
        send("POST", url, QJsonDocument(withCaptcha({ { "email", m_email }, { "password", password } }, captchaToken)),
             {}, false,
             [this, done, gen](const Reply& r) {
                 if (gen != m_generation) return;
                 if (r.ok() && r.json.object().contains(QStringLiteral("access_token"))) {
                     const QString previous = m_accessToken;
                     storeSession(r.json.object());
                     endSession(previous);
                 }
                 done(r);
             });
    });
}

void SupabaseClient::endSession(const QString& accessToken)
{
    if (accessToken.isEmpty()) return;
    // scope=local: that session only, not the person's other computers.
    QUrl url = m_base;
    url.setPath(m_base.path() + QStringLiteral("/auth/v1/logout"));
    url.setQuery(QStringLiteral("scope=local"));
    QNetworkRequest req(url);
    req.setTransferTimeout(kTimeoutMs);
    req.setRawHeader("apikey", m_anonKey.toUtf8());
    req.setRawHeader("Authorization", "Bearer " + accessToken.toUtf8());
    req.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    QNetworkReply* reply = m_net->post(req, QByteArray());
    connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
}

void SupabaseClient::updateUser(const QJsonObject& changes, Callback done)
{
    withFreshToken([=, this, gen = m_generation](bool ok) {
        if (gen != m_generation) return;
        if (!ok) {
            Reply r;
            r.error = tr("You're signed out. Sign in again first.");
            done(r);
            return;
        }
        QUrl url = m_base;
        url.setPath(m_base.path() + QStringLiteral("/auth/v1/user"));
        send("PUT", url, QJsonDocument(changes), {}, true, [this, gen, done](const Reply& r) {
            if (gen != m_generation) return;
            const QString email = r.json.object().value(QStringLiteral("email")).toString();
            if (r.ok() && !email.isEmpty() && email != m_email) {
                m_email = email;
                emit sessionChanged();
            }
            done(r);
        });
    });
}

void SupabaseClient::recover(const QString& email, Callback done, const QString& captchaToken)
{
    authCall(QStringLiteral("recover"), withCaptcha({ { "email", email.trimmed() } }, captchaToken), std::move(done));
}

void SupabaseClient::verifyRecovery(const QString& email, const QString& code, Callback done)
{
    authCall(QStringLiteral("verify"),
             { { "type", "recovery" }, { "email", email.trimmed() }, { "token", code.trimmed() } },
             std::move(done));
}

void SupabaseClient::withFreshToken(std::function<void(bool)> then)
{
    if (m_refreshToken.isEmpty()) { then(false); return; }
    if (QDateTime::currentSecsSinceEpoch() < m_expiresAt - kRefreshMarginSecs) { then(true); return; }

    m_waitingForRefresh.append(std::move(then));
    if (m_refreshing) return;
    m_refreshing = true;
    resume(m_refreshToken, [this](const Reply& r) {
        m_refreshing = false;
        if (!r.ok() && r.status >= 400 && r.status < 500) {
            // Refresh token revoked or expired: the person must sign in again.
            signOut();
        }
        const auto waiting = std::exchange(m_waitingForRefresh, {});
        for (const auto& cb : waiting) cb(r.ok());
    });
}

bool SupabaseClient::needsHumanCheck(const Reply& reply)
{
    const QJsonObject o = reply.json.object();
    // GoTrue answers a call that carries no token at all with this 500 (checked
    // against v2.164 with the check on); a token Cloudflare refuses gets 400
    // captcha_failed.
    if (reply.status == 500)
        return o.value(QStringLiteral("msg")).toString() == QLatin1String("captcha verification process failed");
    if (reply.status != 400 && reply.status != 401 && reply.status != 403) return false;
    if (o.value(QStringLiteral("error_code")).toString() == QLatin1String("captcha_failed")) return true;
    return reply.error.startsWith(QLatin1String("captcha protection"), Qt::CaseInsensitive);
}

QString SupabaseClient::enc(const QString& value)
{
    return QString::fromLatin1(QUrl::toPercentEncoding(value));
}

void SupabaseClient::publicRequest(const QByteArray& method, const QString& path, const QJsonDocument& body,
                                   Callback done)
{
    QUrl url = m_base;
    url.setPath(m_base.path() + QStringLiteral("/rest/v1/") + path);
    send(method, url, body, {}, false, std::move(done));
}

void SupabaseClient::request(const QByteArray& method, const QString& table, const QString& query,
                             const QJsonDocument& body, const QString& prefer, Callback done,
                             const Headers& headers)
{
    withFreshToken([=, this, gen = m_generation](bool ok) {
        if (gen != m_generation) return;   // signed out meanwhile
        if (!ok) {
            Reply r;
            r.error = tr("You're signed out. Sign in again to sync.");
            done(r);
            return;
        }
        QUrl url = m_base;
        url.setPath(m_base.path() + QStringLiteral("/rest/v1/") + table);
        url.setQuery(query, QUrl::StrictMode);
        send(method, url, body, prefer, true, [this, gen, done](const Reply& r) {
            if (gen == m_generation) done(r);
        }, headers);
    });
}

} // namespace mw
