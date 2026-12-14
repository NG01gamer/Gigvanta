#pragma once

#include <QDateTime>
#include <QJsonDocument>
#include <QObject>
#include <QUrl>
#include <QUrlQuery>
#include <functional>

class QNetworkAccessManager;
class QNetworkReply;

namespace mw {

// Minimal Supabase client: GoTrue auth (/auth/v1) and PostgREST (/rest/v1).
// Keeps the signed-in user's tokens and refreshes them before they expire.
class SupabaseClient : public QObject
{
    Q_OBJECT
public:
    struct Reply {
        int status = 0;             // HTTP status, 0 = network error
        QJsonDocument json;
        QByteArray body;            // as received (a bare JSON value isn't a QJsonDocument)
        QString error;              // readable message when !ok()
        QDateTime date;             // the server's clock when it answered (Date header), if sent
        bool ok() const { return status >= 200 && status < 300; }
    };
    using Callback = std::function<void(const Reply&)>;
    using Headers = QList<QPair<QByteArray, QByteArray>>;

    SupabaseClient(QUrl baseUrl, QString anonKey, QObject* parent = nullptr);

    bool configured() const { return m_base.isValid() && !m_anonKey.isEmpty(); }
    QUrl baseUrl() const { return m_base; }
    bool signedIn() const { return !m_refreshToken.isEmpty(); }
    QString userId() const { return m_userId; }
    QString email() const { return m_email; }
    QString refreshToken() const { return m_refreshToken; }

    // signUp, signIn, signInAgain and recover take the pass of Cloudflare's
    // bot check (Turnstile) when the server asks for one (needsHumanCheck);
    // without a token they're sent as before.
    //
    // metadata goes to raw_user_meta_data (full_name, role, birth_year).
    void signUp(const QString& email, const QString& password, const QVariantMap& metadata, Callback done,
                const QString& captchaToken = {});
    void signIn(const QString& email, const QString& password, Callback done, const QString& captchaToken = {});
    // Restores a session from a stored refresh token.
    void resume(const QString& refreshToken, Callback done);
    // Ends this computer's session only (other devices stay signed in) and
    // drops every call still on its way: their callbacks never run, so a
    // late reply can't reach whatever account or copy is open next.
    void signOut();

    // Signs the signed-in person in again with `password` (so the server
    // checks it), and carries on in that new session, ending the one it
    // replaces. The server lets only a recent sign-in change the password
    // (secure password change), so this goes right before updateUser.
    // done(reply): ok() when the password is right.
    void signInAgain(const QString& password, Callback done, const QString& captchaToken = {});
    // PUT /auth/v1/user for the signed-in person, e.g. {"password": ...} or
    // {"email": ...}. The reply is the user; their email is kept as the
    // server now has it (a changed email may wait for confirmation, in
    // the user's "new_email").
    void updateUser(const QJsonObject& changes, Callback done);
    // Sends a password-reset email with a code (POST /auth/v1/recover).
    void recover(const QString& email, Callback done, const QString& captchaToken = {});
    // Signs in with the code from that email (POST /auth/v1/verify).
    void verifyRecovery(const QString& email, const QString& code, Callback done);

    // PostgREST call, e.g. request("GET", "jobs", "select=id&status=eq.open", {}, {}, cb).
    // `query` must already be percent-encoded (use enc() for values: PostgREST
    // filters contain characters such as '+' that must not reach it raw).
    // `body` may be an object or an array; `prefer` sets the Prefer header,
    // `headers` any others.
    void request(const QByteArray& method, const QString& table, const QString& query,
                 const QJsonDocument& body, const QString& prefer, Callback done, const Headers& headers = {});
    static QString enc(const QString& value);
    // A PostgREST call as nobody (the anon key), signed in or not, e.g.
    // POST rpc/suspension_contact on the sign-in page.
    void publicRequest(const QByteArray& method, const QString& path, const QJsonDocument& body, Callback done);

    // The server wants the bot check passed first (GoTrue's
    // error_code "captcha_failed", its "captcha protection: ..." message, or the
    // 500 "captcha verification process failed" it gives when no token came).
    static bool needsHumanCheck(const Reply& reply);

signals:
    // Tokens changed (sign-in, refresh) or were cleared (sign-out, revoked).
    void sessionChanged();

private:
    void authCall(const QString& path, const QJsonObject& body, Callback done);
    void storeSession(const QJsonObject& session);
    void endSession(const QString& accessToken);
    void withFreshToken(std::function<void(bool)> then);
    void send(const QByteArray& method, const QUrl& url, const QJsonDocument& body,
              const QString& prefer, bool authed, Callback done, const Headers& headers = {});
    static Reply parse(QNetworkReply* reply);

    QNetworkAccessManager* m_net = nullptr;
    QUrl m_base;
    QString m_anonKey;
    QString m_accessToken;
    QString m_refreshToken;
    QString m_userId;
    QString m_email;
    qint64 m_expiresAt = 0;   // seconds since epoch
    bool m_refreshing = false;
    // Bumped by signOut(); replies to calls made before it are dropped.
    quint64 m_generation = 0;
    QList<std::function<void(bool)>> m_waitingForRefresh;
};

} // namespace mw
