#include "utils/Formatting.h"

#include <QDateTime>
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

} // namespace mw::fmt
