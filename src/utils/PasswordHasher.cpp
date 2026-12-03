#include "utils/PasswordHasher.h"

#include <QByteArray>
#include <QCryptographicHash>
#include <QPasswordDigestor>
#include <QRandomGenerator>
#include <QStringList>

namespace mw {

namespace {
constexpr int kIterations = 100000;
constexpr int kSaltBytes  = 16;
constexpr int kHashBytes  = 32;
constexpr const char* kAlgo = "pbkdf2";
constexpr const char* kDigest = "sha256";

// Constant-time byte compare on two QByteArrays. If the lengths differ the
// result is false, but the loop still runs over the longer length so the time
// taken only leaks that mismatch (acceptable; the hash length is fixed).
bool constantTimeEquals(const QByteArray& a, const QByteArray& b)
{
    const int lenA = a.size();
    const int lenB = b.size();
    const int len  = qMax(lenA, lenB);
    unsigned int accum = static_cast<unsigned int>(lenA ^ lenB);
    for (int i = 0; i < len; ++i) {
        const unsigned char ca = (i < lenA) ? static_cast<unsigned char>(a[i]) : 0;
        const unsigned char cb = (i < lenB) ? static_cast<unsigned char>(b[i]) : 0;
        accum |= static_cast<unsigned int>(ca ^ cb);
    }
    return accum == 0;
}
} // namespace

QString PasswordHasher::hash(const QString& password)
{
    QByteArray salt;
    salt.resize(kSaltBytes);
    QRandomGenerator::system()->generate(
        reinterpret_cast<quint32*>(salt.data()),
        reinterpret_cast<quint32*>(salt.data() + salt.size()));

    const QByteArray pw = password.toUtf8();
    const QByteArray derived = QPasswordDigestor::deriveKeyPbkdf2(
        QCryptographicHash::Sha256, pw, salt, kIterations, kHashBytes);

    const QByteArray saltB64 = salt.toBase64(QByteArray::OmitTrailingEquals);
    const QByteArray hashB64 = derived.toBase64(QByteArray::OmitTrailingEquals);

    return QString::fromLatin1("%1$%2$%3$%4$%5")
        .arg(QLatin1String(kAlgo),
             QLatin1String(kDigest),
             QString::number(kIterations),
             QString::fromLatin1(saltB64),
             QString::fromLatin1(hashB64));
}

bool PasswordHasher::verify(const QString& password, const QString& stored)
{
    if (!isValid(stored))
        return false;

    const QStringList parts = stored.split(QLatin1Char('$'));
    // parts: [algo, digest, iterations, saltB64, hashB64]
    bool okIters = false;
    const int iters = parts.at(2).toInt(&okIters);
    if (!okIters || iters <= 0)
        return false;

    const QByteArray salt   = QByteArray::fromBase64(parts.at(3).toLatin1());
    const QByteArray stored_hash = QByteArray::fromBase64(parts.at(4).toLatin1());
    if (salt.isEmpty() || stored_hash.isEmpty())
        return false;

    const QByteArray pw = password.toUtf8();
    const QByteArray derived = QPasswordDigestor::deriveKeyPbkdf2(
        QCryptographicHash::Sha256, pw, salt, iters, stored_hash.size());

    return constantTimeEquals(derived, stored_hash);
}

bool PasswordHasher::isValid(const QString& stored)
{
    const QStringList parts = stored.split(QLatin1Char('$'));
    if (parts.size() != 5)
        return false;
    if (parts.at(0) != QLatin1String(kAlgo))
        return false;
    if (parts.at(1) != QLatin1String(kDigest))
        return false;
    bool okIters = false;
    const int iters = parts.at(2).toInt(&okIters);
    if (!okIters || iters <= 0)
        return false;
    const QByteArray salt = QByteArray::fromBase64(parts.at(3).toLatin1());
    const QByteArray hash = QByteArray::fromBase64(parts.at(4).toLatin1());
    if (salt.size() < 8)
        return false;
    if (hash.size() < 16)
        return false;
    return true;
}

} // namespace mw
