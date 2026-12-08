#include "utils/Formatting.h"

#include <cmath>
#include <QDateTime>
#include <QTimeZone>
#include <QLocale>
#include <QCryptographicHash>
#include <QTextBoundaryFinder>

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

int wholeNumber(const QString& typed, const QLocale& locale, bool* ok)
{
    bool good = false;
    const int n = locale.toInt(typed, &good);
    if (ok) *ok = good;
    return good ? n : 0;
}

QString payment(const QString& type, double amount)
{
    return money(amount, type == QStringLiteral("hourly") ? QStringLiteral("/h") : QString());
}

namespace {

// zone null: the computer's local time.
QString relativeTimeIn(qint64 unixSecs, qint64 nowSecs, const QTimeZone* zone)
{
    const qint64 delta = nowSecs - unixSecs;
    if (delta < 60)             return QStringLiteral("just now");
    if (delta < 3600)           return QStringLiteral("%1 min ago").arg(delta / 60);
    // Older than a day: by the calendar. Counting 24-48 h as "yesterday"
    // called Friday's notification "yesterday" on Sunday morning.
    auto dateOf = [zone](qint64 secs) {
        return zone ? QDateTime::fromSecsSinceEpoch(secs, *zone).date()
                    : QDateTime::fromSecsSinceEpoch(secs).toLocalTime().date();
    };
    const qint64 days = dateOf(unixSecs).daysTo(dateOf(nowSecs));
    // Under a day, or still today on a 25-hour day (the clocks going back).
    if (delta < 24 * 3600 || days <= 0) return QStringLiteral("%1 h ago").arg(delta / 3600);
    if (days == 1)              return QStringLiteral("yesterday");
    if (days < 14)              return QStringLiteral("%1 d ago").arg(days);
    return absoluteTime(unixSecs);
}

} // namespace

QString relativeTime(qint64 unixSecs)
{
    return relativeTimeIn(unixSecs, QDateTime::currentSecsSinceEpoch(), nullptr);
}

QString relativeTime(qint64 unixSecs, qint64 nowSecs, const QTimeZone& zone)
{
    return relativeTimeIn(unixSecs, nowSecs, &zone);
}

QString absoluteTime(qint64 unixSecs)
{
    const auto dt = QDateTime::fromSecsSinceEpoch(unixSecs).toLocalTime();
    return dt.toString(QStringLiteral("d MMM yyyy, HH:mm"));
}

QString firstCharacter(const QString& text)
{
    if (text.isEmpty()) return QString();
    QTextBoundaryFinder finder(QTextBoundaryFinder::Grapheme, text);
    const qsizetype end = finder.toNextBoundary();
    return end > 0 ? text.left(end) : text;
}

QString initials(const QString& fullName, int max)
{
    const QString trimmed = fullName.simplified();
    if (trimmed.isEmpty()) return QStringLiteral("?");
    QString out;
    int count = 0;
    for (const QString& word : trimmed.split(QLatin1Char(' '), Qt::SkipEmptyParts)) {
        if (count >= max) break;
        // The first letter or digit in the word, as a whole code point
        // (QChar::isLetterOrNumber on a lone surrogate would say no).
        for (qsizetype i = 0; i < word.size();) {
            const char32_t cp = word.at(i).isHighSurrogate() && i + 1 < word.size()
                                    ? QChar::surrogateToUcs4(word.at(i), word.at(i + 1))
                                    : char32_t(word.at(i).unicode());
            const qsizetype len = QChar::requiresSurrogates(cp) ? 2 : 1;
            if (QChar::isLetterOrNumber(cp)) {
                out += QString::fromUcs4(&cp, 1).toUpper();
                ++count;
                break;
            }
            i += len;
        }
    }
    return out.isEmpty() ? firstCharacter(trimmed) : out;
}

QString elide(const QString& text, int maxLength)
{
    if (text.size() <= maxLength) return text;
    // Room for the "…"; then back off to the last whole character.
    const qsizetype limit = qMax(0, maxLength - 1);
    QTextBoundaryFinder finder(QTextBoundaryFinder::Grapheme, text);
    finder.setPosition(limit);
    qsizetype cut = limit;
    if (!finder.isAtBoundary()) {
        cut = finder.toPreviousBoundary();
        if (cut < 0) cut = 0;
    }
    return text.left(cut) + QChar(0x2026);
}

QString foldForSearch(const QString& text)
{
    // Decompose ("á" → "a" + combining acute), drop the combining marks, then
    // fold case.
    const QString decomposed = text.normalized(QString::NormalizationForm_KD);
    QString out;
    out.reserve(decomposed.size());
    for (qsizetype i = 0; i < decomposed.size(); ++i) {
        const QChar c = decomposed.at(i);
        if (c.category() == QChar::Mark_NonSpacing) continue;
        out.append(c);
    }
    return out.toCaseFolded();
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

QString verificationKind(const QVariant& stored)
{
    if (!stored.isValid() || stored.isNull()) return {};
    const QString v = stored.toString();
    if (v == QLatin1String("company") || v == QLatin1String("person")) return v;
    return QStringLiteral("none");
}

} // namespace mw::fmt
