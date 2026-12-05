#include "utils/Formatting.h"

#include <cmath>
#include <QDateTime>
#include <QLocale>
#include <QCryptographicHash>

namespace mw::fmt {

QString money(double amountCzk, const QString& suffix)
{
    // Czech-style thousands separator (narrow no-break space).
    QLocale cs(QLocale::Czech);
    const QString num = cs.toString(amountCzk, 'f', amountCzk - static_cast<long long>(amountCzk) == 0 ? 0 : 2);
    // Normalise whatever locale produced — always use NARROW NO-BREAK SPACE U+202F.
    QString normalised;
    normalised.reserve(num.size());
    for (QChar c : num) {
        if (c == QChar(0x00A0) || c == QChar(0x2009) || c == ' ') {
            normalised.append(QChar(0x202F));
        } else {
            normalised.append(c);
        }
    }
    return normalised + QStringLiteral(" Kč") + suffix;
}

QString moneyShort(double amountCzk)
{
    const double a = std::round(amountCzk);
    if (a < 10000) return money(a);
    struct Unit { double size; const char* name; };
    static const Unit units[] = { { 1e3, "tis." }, { 1e6, "mil." }, { 1e9, "mld." } };
    int u = 0;
    while (u + 1 < 3 && a >= units[u + 1].size) ++u;
    // One decimal below 100 of a unit, none above; rounding up to 1000 of a
    // unit moves on to the next one (999 999 is "1 mil.", not "1000 tis.").
    auto rounded = [a](const Unit& unit) {
        const double scaled = a / unit.size;
        return scaled < 100 ? std::round(scaled * 10) / 10 : std::round(scaled);
    };
    double v = rounded(units[u]);
    if (v >= 1000 && u + 1 < 3) { ++u; v = rounded(units[u]); }
    const QString num = QLocale(QLocale::Czech).toString(v, 'f', v == std::floor(v) ? 0 : 1);
    // Kept on one line with the same narrow no-break space as money().
    const QChar gap(0x202F);
    return num + gap + QLatin1String(units[u].name) + gap + QStringLiteral("Kč");
}

QString payment(const QString& type, double amount)
{
    return money(amount, type == QStringLiteral("hourly") ? QStringLiteral("/h") : QString());
}

QString relativeTime(qint64 unixSecs)
{
    const auto now = QDateTime::currentSecsSinceEpoch();
    const qint64 delta = now - unixSecs;
    if (delta < 60)             return QStringLiteral("just now");
    if (delta < 3600)           return QStringLiteral("%1 min ago").arg(delta / 60);
    if (delta < 24 * 3600)      return QStringLiteral("%1 h ago").arg(delta / 3600);
    if (delta < 2 * 24 * 3600)  return QStringLiteral("yesterday");
    if (delta < 14 * 24 * 3600) return QStringLiteral("%1 d ago").arg(delta / (24 * 3600));
    return absoluteTime(unixSecs);
}

QString absoluteTime(qint64 unixSecs)
{
    const auto dt = QDateTime::fromSecsSinceEpoch(unixSecs).toLocalTime();
    return dt.toString(QStringLiteral("d MMM yyyy, HH:mm"));
}

QString initials(const QString& fullName)
{
    const QString trimmed = fullName.trimmed();
    if (trimmed.isEmpty()) return QStringLiteral("?");
    const auto parts = QStringView(trimmed).split(QChar(' '), Qt::SkipEmptyParts);
    QString out;
    for (const auto& p : parts) {
        if (p.isEmpty()) continue;
        out.append(p.at(0).toUpper());
        if (out.size() == 2) break;
    }
    if (out.isEmpty()) out = trimmed.left(1).toUpper();
    return out;
}

const QStringList& avatarPalette()
{
    // Olive, moss, sage, teal stone, slate, sand, ochre, clay, umber. Avatar.qml
    // softens them further (lower saturation, fixed lightness) for the disc.
    static const QStringList palette = {
        QStringLiteral("#7A8B2E"), QStringLiteral("#5B7A3C"), QStringLiteral("#6E8C78"),
        QStringLiteral("#4F7F7A"), QStringLiteral("#5F7480"), QStringLiteral("#B0925A"),
        QStringLiteral("#B8862E"), QStringLiteral("#B06F4F"), QStringLiteral("#8A6A55")
    };
    return palette;
}

QString defaultAvatarColor()
{
    return avatarPalette().first();
}

QString stableColor(const QString& seed)
{
    const QStringList& palette = avatarPalette();
    const QByteArray h = QCryptographicHash::hash(seed.toUtf8(), QCryptographicHash::Md5);
    const quint8 idx = static_cast<quint8>(h.at(0)) % palette.size();
    return palette.at(idx);
}

} // namespace mw::fmt
