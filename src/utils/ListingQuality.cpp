#include "utils/ListingQuality.h"

#include <QHash>
#include <QSet>
#include <QtMath>

#include <cmath>

namespace mw::listing {

const QList<Wage>& minHourlyWages()
{
    static const QList<Wage> wages{
        { QDate(2026, 1, 1), 134.40 },
        { QDate(2027, 1, 1), 148.30 },
    };
    return wages;
}

QString fold(const QString& text)
{
    // As private.fold: NFKD, lower case, U+0300..U+036F taken out.
    const QString lower = text.normalized(QString::NormalizationForm_KD).toLower();
    QString out;
    out.reserve(lower.size());
    for (const QChar c : lower)
        if (c.unicode() < 0x0300 || c.unicode() > 0x036F) out.append(c);
    return out;
}

namespace {

// Unicode's Default_Ignorable code points, the Hangul fillers and the blank
// Braille pattern, as the server's private.listing_visible
// (20261229000500_review_hold_fixes.sql).
bool invisible(char32_t c)
{
    return c == 0x00AD || c == 0x034F || c == 0x061C || c == 0x115F || c == 0x1160 || c == 0x17B4 || c == 0x17B5
        || (c >= 0x180B && c <= 0x180F) || (c >= 0x200B && c <= 0x200F) || (c >= 0x202A && c <= 0x202E)
        || (c >= 0x2060 && c <= 0x206F) || c == 0x2800 || c == 0x3164 || (c >= 0xFE00 && c <= 0xFE0F)
        || c == 0xFEFF || c == 0xFFA0 || (c >= 0xFFF0 && c <= 0xFFF8) || (c >= 0x1BCA0 && c <= 0x1BCA3)
        || (c >= 0x1D173 && c <= 0x1D17A) || (c >= 0xE0000 && c <= 0xE0FFF);
}

QString visible(const QString& text)
{
    QList<char32_t> out;
    for (const char32_t c : text.toUcs4())
        if (!invisible(c)) out.append(c);
    return QString::fromUcs4(out.constData(), out.size());
}

bool isTokenChar(char32_t c)
{
    return (c >= U'0' && c <= U'9') || QChar::isLetter(c);
}

bool hasLetter(const QString& token)
{
    for (const char32_t c : token.toUcs4())
        if (QChar::isLetter(c)) return true;
    return false;
}

} // namespace

QStringList tokens(const QString& text)
{
    QStringList out;
    QList<char32_t> current;
    const auto flush = [&] {
        if (!current.isEmpty()) out.append(QString::fromUcs4(current.constData(), current.size()));
        current.clear();
    };
    // Invisible characters are left out before and after folding.
    for (const char32_t c : fold(visible(text)).toUcs4()) {
        if (invisible(c)) continue;
        if (isTokenChar(c)) current.append(c);
        else flush();
    }
    flush();
    return out;
}

QStringList words(const QString& text)
{
    QStringList out;
    for (const QString& t : tokens(text))
        if (hasLetter(t)) out.append(t);
    return out;
}

namespace {

int letterCount(const QString& token)
{
    int n = 0;
    for (const char32_t c : token.toUcs4())
        if (QChar::isLetter(c)) ++n;
    return n;
}

} // namespace

QStringList countedWords(const QString& text)
{
    QStringList out;
    for (const QString& w : words(text))
        if (letterCount(w) >= 2) out.append(w);
    return out;
}

int chars(const QString& text)
{
    int n = 0;
    bool space = false;
    for (const char32_t c : text.toUcs4()) {
        if (invisible(c)) continue;
        if (QChar::isSpace(c)) {
            space = n > 0;
            continue;
        }
        n += space ? 2 : 1;
        space = false;
    }
    return n;
}

int textChars(const QString& text)
{
    // As private.listing_text_chars: NFC, letters and digits, runs of white
    // space as one space, none around.
    int n = 0;
    bool space = false;
    for (const char32_t c : visible(text).normalized(QString::NormalizationForm_C).toUcs4()) {
        if (QChar::isSpace(c)) {
            space = n > 0;
            continue;
        }
        if (!QChar::isLetterOrNumber(c)) continue;
        n += space ? 2 : 1;
        space = false;
    }
    return n;
}

QString titleProblem(const QString& title)
{
    if (chars(title) < kTitleMinChars || countedWords(title).size() < kTitleMinWords)
        return QStringLiteral("job_title_short");
    return {};
}

QString descriptionProblem(const QString& title, const QString& description)
{
    const QStringList titleTokens = tokens(title);
    const QStringList all = tokens(description);
    QStringList list;
    for (const QString& t : all)
        if (hasLetter(t)) list.append(t);
    qsizetype counted = 0;
    for (const QString& t : list)
        if (letterCount(t) >= 2) ++counted;
    if (textChars(description) < kDescriptionMinChars || counted < kDescriptionMinWords)
        return QStringLiteral("job_description_short");
    const QString repetitive = QStringLiteral("job_description_repetitive");
    const qsizetype distinct = QSet<QString>(list.cbegin(), list.cend()).size();
    if (distinct < 10 || distinct * 4 < list.size()) return repetitive;

    // One letter or digit for more than 30 % of them.
    const auto joined = all.join(QString()).toUcs4();
    QHash<uint, int> counts;
    int most = 0;
    for (const auto c : joined) most = qMax(most, ++counts[uint(c)]);
    if (qint64(most) * 10 > qint64(joined.size()) * 3) return repetitive;
    // A letter six times in a row.
    const auto folded = fold(description).toUcs4();
    int run = 0;
    for (qsizetype i = 0; i < folded.size(); ++i) {
        run = (i > 0 && folded[i] == folded[i - 1]) ? run + 1 : 1;
        if (run >= 6 && QChar::isLetter(folded[i])) return repetitive;
    }
    // The title over again: with each time it appears taken out, fewer than 12 words are left.
    int left = 0;
    for (qsizetype i = 0; i < all.size();) {
        bool match = !titleTokens.isEmpty() && i + titleTokens.size() <= all.size();
        for (qsizetype k = 0; match && k < titleTokens.size(); ++k) match = all[i + k] == titleTokens[k];
        if (match) {
            i += titleTokens.size();
        } else {
            if (hasLetter(all[i])) ++left;
            ++i;
        }
    }
    return left < 12 ? repetitive : QString();
}

QString textProblem(const QString& title, const QString& description)
{
    const QString t = titleProblem(title);
    return t.isEmpty() ? descriptionProblem(title, description) : t;
}

QString scheduleProblem(const schedule::Schedule& s, const QString& details, int minAge)
{
    const QString incomplete = QStringLiteral("job_schedule_incomplete");
    if (s.kind.isEmpty()) return incomplete;
    if (s.kind == QLatin1String("flexible")) return chars(details) == 0 ? incomplete : QString();
    if (!s.hasTimes() || (s.kind != QLatin1String("weekly") && !s.start.isValid())
        || (s.kind == QLatin1String("dates") && !s.end.isValid())
        || (s.kind == QLatin1String("weekly") && s.weekdays.isEmpty()))
        return incomplete;
    if (minAge >= 18 && schedule::weekMinutes(s) > kAdultWeekHours * 60)
        return QStringLiteral("job_schedule_unrealistic");
    return {};
}

QDate noEnd()
{
    return QDate(9999, 12, 31);
}

QDate wageDay(const schedule::Schedule& s, const QDate& today)
{
    if (s.kind == QLatin1String("flexible") || (s.kind == QLatin1String("weekly") && !s.end.isValid()))
        return noEnd();
    QDate last;
    if (s.kind == QLatin1String("once")) last = s.start;
    else if (s.kind == QLatin1String("dates") || s.kind == QLatin1String("weekly")) last = s.end;
    return last.isValid() && last > today ? last : today;
}

int runDays(const schedule::Schedule& s)
{
    if (!s.start.isValid() || !s.end.isValid() || s.end < s.start) return 1;
    const qint64 span = qMin<qint64>(s.start.daysTo(s.end), 365);
    int n = 0;
    for (qint64 i = 0; i <= span; ++i)
        if (s.weekdays.isEmpty() || s.weekdays.contains(s.start.addDays(i).dayOfWeek())) ++n;
    return qMax(1, n);
}

int fixedMinimum(const schedule::Schedule& s, const QDate& today)
{
    if (s.kind != QLatin1String("once") && s.kind != QLatin1String("dates") && s.kind != QLatin1String("weekly"))
        return 0;
    int minutes = schedule::shiftMinutes(s);
    if (s.kind == QLatin1String("dates") && minutes > 0) minutes *= runDays(s);
    const Wage w = minWageOn(wageDay(s, today));
    if (minutes <= 0 || !w.from.isValid()) return 0;
    const qint64 cents = qRound64(w.czk * 100);
    return int((cents * minutes + 5999) / 6000);
}

Wage minWageOn(const QDate& day)
{
    Wage found;
    for (const Wage& w : minHourlyWages())
        if (w.from <= day) found = w;
    return found;
}

Wage nextWageAfter(const QDate& day)
{
    for (const Wage& w : minHourlyWages())
        if (w.from > day) return w;
    return {};
}

QString payProblem(const QString& paymentType, double payment, const schedule::Schedule& s, const QDate& today,
                   QString* reason, Wage* wage)
{
    QString why;
    if (paymentType == QLatin1String("hourly")) {
        const Wage w = minWageOn(wageDay(s, today));
        if (wage) *wage = w;
        if (w.from.isValid() && payment < w.czk) why = QStringLiteral("min");
        else if (payment > kHourlyMax) why = QStringLiteral("hourlyMax");
    } else if (payment > kFixedMax) {
        why = QStringLiteral("fixedMax");
    } else {
        const int least = fixedMinimum(s, today);
        if (least > 0 && payment < least) {
            why = s.kind == QLatin1String("dates") && runDays(s) > 1 ? QStringLiteral("fixedMinRun")
                                                                     : QStringLiteral("fixedMin");
            if (wage) *wage = minWageOn(wageDay(s, today));
        }
    }
    if (reason) *reason = why;
    return why.isEmpty() ? QString() : QStringLiteral("job_pay_unrealistic");
}

} // namespace mw::listing
