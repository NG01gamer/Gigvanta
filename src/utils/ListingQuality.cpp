#include "utils/ListingQuality.h"

#include <QHash>
#include <QRegularExpression>
#include <QSet>
#include <QtMath>

#include <algorithm>
#include <cmath>
#include <functional>
#include <QStringList>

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

namespace {

const QString kYUnit = QStringLiteral("(?:h|hod|hodin|hodina|hodiny|hodinu|hour|hours|hr|hrs)");
const QString kYNum = QStringLiteral("([0-9]{1,3})(?:[.,]([0-9]{1,2}))?");
const QString kYWeek = QStringLiteral("(?:tydne|tydenne|tyden|tydnu|week|weekly|mesicne|mesic|month|monthly)");
const QString kYDay = QStringLiteral("(?:denne|daily|days?|nonstop|v\\s+kuse|in\\s+a\\s+row|straight"
                                     "|/\\s*(?:den|day|smen\\p{L}*|shift\\p{L}*)"
                                     "|(?:za|na|per|a|each|every|kazdy|kazdou)\\s+(?:den|day|smen\\p{L}*|shift)"
                                     "|smen\\p{L}*|shift\\p{L}*"
                                     "|bez\\s+prestavky|without\\s+(?:a\\s+)?break)");
// A part of the day after a whole hour ("11 večer", "6 ráno").
const QString kYPart = QStringLiteral("(?:vecer|odpoledne|rano|dopoledne)");
// What a span of whole numbers counts when it isn't hours ("2-3 lidi", "22-25 Kč", "1-2x").
const QString kYCount = QString::fromUtf8("^(?:let|roku?|years?|yrs|kc|czk|eur|korun\\p{L}*|tisic\\p{L}*|%|€|\\$|,-"
                                          "|min\\p{L}*|lid\\p{L}*|osob\\p{L}*|people|persons?|det\\p{L}*|kids?"
                                          "|children|kus\\p{L}*|ks|pcs|dn\\p{L}*|den|days?|tyd\\p{L}*|weeks?"
                                          "|mesic\\p{L}*|months?|km|kg|g|l|m|cm|mm|x|krat|times|stup\\p{L}*"
                                          "|trid\\p{L}*|rocnik\\p{L}*|bod\\p{L}*)$");
// The server's \m and \M (the start and the end of a word), and "no letter next".
const QString kWStart = QStringLiteral("(?<![\\p{L}\\p{N}_])");
const QString kWEnd = QStringLiteral("(?![\\p{L}\\p{N}_])");
const QString kNoLetter = QStringLiteral("(?!\\p{L})");
// Dashes as the server reads them (-, en dash, em dash).
const QString kDash = QString::fromUtf8("[-–—]");

QRegularExpression yre(const QString& pattern)
{
    return QRegularExpression(pattern, QRegularExpression::UseUnicodePropertiesOption);
}

double ynum(const QString& a, const QString& b)
{
    return (a + QLatin1Char('.') + (b.isEmpty() ? QStringLiteral("0") : b)).toDouble();
}

bool pmPart(const QString& w)
{
    return w == QLatin1String("vecer") || w == QLatin1String("odpoledne");
}

bool fromWord(const QString& w)
{
    return w == QLatin1String("od") || w == QLatin1String("from") || w == QLatin1String("v") || w == QLatin1String("at");
}

// A full stop that ends a sentence, not a date ("do 23. 12.", "od 4. ledna").
const QString kYStop = QStringLiteral("\\.(?!\\s*[0-9])(?!\\s*(?:ledn|unor|brezn|dubn|kvetn|cerv|srpn|zari|rijn|listop|prosin))");

// Numbers in words, nula to dvacet čtyři in their case forms ("od čtyř ráno", "dvanáctihodinové").
QString numbersAsDigits(QString t)
{
    static const char* const kWords[][2] = {
        {"dvacet\\s+jedna|jednadvacet", "21"}, {"dvacet\\s+dva|dvaadvacet", "22"},
        {"dvacet\\s+tri|triadvacet", "23"}, {"dvacet\\s+ctyri|ctyriadvacet", "24"},
        {"nula|nuly|nule", "0"}, {"jedna|jeden|jedno|jedne|jednu|jednoho|jednom", "1"}, {"dva|dve|dvou|dvema", "2"},
        {"tri|trech|trem|tremi", "3"}, {"ctyri|ctyr|ctyrech|ctyrem|ctyrmi", "4"}, {"pet|peti", "5"},
        {"sest|sesti", "6"}, {"sedm|sedmi", "7"}, {"osm|osmi", "8"}, {"devet|deviti", "9"}, {"deset|deseti", "10"},
        {"jedenact|jedenacti", "11"}, {"dvanact|dvanacti", "12"}, {"trinact|trinacti", "13"},
        {"ctrnact|ctrnacti", "14"}, {"patnact|patnacti", "15"}, {"sestnact|sestnacti", "16"},
        {"sedmnact|sedmnacti", "17"}, {"osmnact|osmnacti", "18"}, {"devatenact|devatenacti", "19"},
        {"dvacet|dvaceti", "20"},
    };
    for (const auto& w : kWords)
        t.replace(yre(kWStart + QStringLiteral("(?:") + QLatin1String(w[0]) + QStringLiteral(")(?=hodin|krat|[^\\p{L}]|$)")),
                  QLatin1String(w[1]));
    return t;
}

// English numbers in words: tens and units ("forty-five"), then one to twenty-four and the tens; "ten"
// only before hours, a time or a span (it is also a Czech word: "ten den").
QString englishNumbersAsDigits(QString t)
{
    static const QHash<QString, int> kTens = {{QStringLiteral("twenty"), 20}, {QStringLiteral("thirty"), 30},
                                              {QStringLiteral("forty"), 40},  {QStringLiteral("fifty"), 50},
                                              {QStringLiteral("sixty"), 60},  {QStringLiteral("seventy"), 70},
                                              {QStringLiteral("eighty"), 80}};
    static const QHash<QString, int> kUnits = {{QStringLiteral("one"), 1},   {QStringLiteral("two"), 2},
                                               {QStringLiteral("three"), 3}, {QStringLiteral("four"), 4},
                                               {QStringLiteral("five"), 5},  {QStringLiteral("six"), 6},
                                               {QStringLiteral("seven"), 7}, {QStringLiteral("eight"), 8},
                                               {QStringLiteral("nine"), 9}};
    static const QHash<QString, int> kTeens = {{QStringLiteral("eleven"), 11},   {QStringLiteral("twelve"), 12},
                                               {QStringLiteral("thirteen"), 13}, {QStringLiteral("fourteen"), 14},
                                               {QStringLiteral("fifteen"), 15},  {QStringLiteral("sixteen"), 16},
                                               {QStringLiteral("seventeen"), 17}, {QStringLiteral("eighteen"), 18},
                                               {QStringLiteral("nineteen"), 19}};
    const auto replaceAll = [&t](const QRegularExpression& re, const std::function<QString(const QRegularExpressionMatch&)>& f) {
        QString out;
        qsizetype last = 0;
        auto it = re.globalMatch(t);
        while (it.hasNext()) {
            const auto m = it.next();
            out += t.mid(last, m.capturedStart() - last) + f(m);
            last = m.capturedEnd();
        }
        t = out + t.mid(last);
    };
    const QString tens = QStringList(kTens.keys()).join(QLatin1Char('|'));
    const QString units = QStringList(kUnits.keys()).join(QLatin1Char('|'));
    const QString teens = QStringList(kTeens.keys()).join(QLatin1Char('|'));
    replaceAll(yre(kWStart + QStringLiteral("(") + tens + QString::fromUtf8(")[-–—\\s]+(") + units + QStringLiteral(")") + kNoLetter),
               [&](const QRegularExpressionMatch& m) { return QString::number(kTens[m.captured(1)] + kUnits[m.captured(2)]); });
    replaceAll(yre(kWStart + QStringLiteral("(") + units + QStringLiteral("|") + teens + QStringLiteral("|") + tens
                   + QStringLiteral(")") + kNoLetter),
               [&](const QRegularExpressionMatch& m) {
                   const QString w = m.captured(1);
                   return QString::number(kUnits.value(w, kTeens.value(w, kTens.value(w))));
               });
    t.replace(yre(kWStart + QString::fromUtf8("ten(?=[-–—\\s]*(?:hours?") + kWEnd + QStringLiteral("|hrs?") + kWEnd
                  + QStringLiteral("|h") + kWEnd + QStringLiteral("|[ap]\\.?m") + kWEnd + QStringLiteral("|o.?clock|to") + kWEnd
                  + QString::fromUtf8("|until|till|[-–—]|[0-9]))")),
              QStringLiteral("10"));
    return t;
}

bool weekStart(const QString& w)
{
    static const QRegularExpression re(QStringLiteral("^(?:tyd|week|mesic|month|uvaz)"));
    return re.match(w).hasMatch();
}

// A weekday's number, Monday 1 to Sunday 7, from its folded Czech or English name ("po", "pondeli", "sun").
int weekdayNumber(const QString& w)
{
    static const QHash<QString, int> kDays = {
        {QStringLiteral("po"), 1}, {QStringLiteral("mo"), 1}, {QStringLiteral("ut"), 2}, {QStringLiteral("tu"), 2},
        {QStringLiteral("st"), 3}, {QStringLiteral("we"), 3}, {QStringLiteral("ct"), 4}, {QStringLiteral("th"), 4},
        {QStringLiteral("pa"), 5}, {QStringLiteral("fr"), 5}, {QStringLiteral("so"), 6}, {QStringLiteral("sa"), 6},
        {QStringLiteral("ne"), 7}, {QStringLiteral("su"), 7}};
    return kDays.value(w.left(2));
}

bool untilWord(const QString& w)
{
    return w == QLatin1String("do") || w == QLatin1String("az") || w == QLatin1String("until") || w == QLatin1String("till");
}

} // namespace

bool youthTextProblem(const QString& text)
{
    // Numbers in words are read as digits.
    QString t = numbersAsDigits(englishNumbersAsDigits(fold(visible(text))));
    // Ages ("15-18 let") are no hours.
    t.replace(yre(QStringLiteral("[0-9]{1,2}\\s*") + kDash + QStringLiteral("\\s*[0-9]{1,2}\\s*(?:let|roku|rok|years?|yrs)")
                  + kNoLetter), QStringLiteral(" "));
    // The night, named.
    if (yre(kWStart + QStringLiteral("(noc\\p{L}*|night\\p{L}*|overnight|midnight|nonstop|non-stop)") + kWEnd).match(t).hasMatch()
        || t.contains(QLatin1String("pulnoc")) || yre(QStringLiteral("24\\s*/\\s*7")).match(t).hasMatch()
        || yre(kWStart + QStringLiteral("(?:do|until|till)\\s+(?:the\\s+)?(?:rana|rano|morning)") + kWEnd).match(t).hasMatch())
        return true;
    // The longest day or shift named (for the week below); -1 while none is.
    double daily = -1;
    // Shift patterns that mean the night or shifts of 12 hours.
    if (yre(kWStart + QStringLiteral("nepretrzit\\p{L}*\\s+provoz")).match(t).hasMatch()
        || yre(kWStart + QString::fromUtf8("(?:trismenn|3[-–—\\s]*smenn)")).match(t).hasMatch()
        || yre(kWStart + QStringLiteral("dvanactk")).match(t).hasMatch()
        || yre(kWStart + QStringLiteral("kratk\\p{L}*\\s+a\\s+dlouh\\p{L}*\\s+tyd")).match(t).hasMatch()
        || yre(kWStart + QStringLiteral("[0-9]{1,2}") + kDash + QStringLiteral("?hodinovk")).match(t).hasMatch()
        || yre(kWStart + QString::fromUtf8("3[-–—\\s]*shift")).match(t).hasMatch()
        || yre(kWStart + QStringLiteral("continuous\\s+(?:operation|production|shifts?)") + kWEnd).match(t).hasMatch())
        return true;
    // A shift's length glued to its unit ("12hodinové směny"), over 8; not a week ("40hodinový pracovní týden").
    auto it = yre(QStringLiteral("(?:^|[^0-9.,:\\p{L}])([0-9]{1,3})\\s*") + kDash
                  + QStringLiteral("?\\s*hodinov\\p{L}*(?:\\s+(\\p{L}+))?(?:\\s+(\\p{L}+))?")).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        if (!weekStart(m.captured(2)) && !weekStart(m.captured(3))) {
            if (m.captured(1).toInt() > 8) return true;
            daily = std::max(daily, double(m.captured(1).toInt()));
        }
    }
    // "po 12 hodinách": shifts of so many hours.
    it = yre(kWStart + QStringLiteral("po\\s+([0-9]{1,2})\\s*(?:hodinach|hodinkach)") + kWEnd).globalMatch(t);
    while (it.hasNext()) {
        const int n = it.next().captured(1).toInt();
        if (n > 8) return true;
        daily = std::max(daily, double(n));
    }
    // A whole hour in the morning ("4 ráno", "do 2 ráno"): the night before 6, or until 6.
    it = yre(QStringLiteral("(?:^|[^0-9:.,\\p{L}])(?:(od|do|az|v|ve|from|until|till|at)\\s+)?"
                            "([0-9]{1,2})\\s*(?:h|hod|hodin|hodiny)?\\.?\\s+(?:rano|rana)") + kWEnd).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        const int a = m.captured(2).toInt();
        if (a < 6 || (a == 6 && untilWord(m.captured(1)))) return true;
    }
    // A bare start "od 4" in a morning shift ("ranní směna od 4"): the night.
    if (yre(kWStart + QStringLiteral("(?:rann\\p{L}*|rano|rana|morning|early)") + kWEnd).match(t).hasMatch()) {
        it = yre(kWStart + QStringLiteral("(?:od|from)\\s+([0-9]{1,2})(?=\\s*(?:$|[,;)!?]|") + kYStop
                 + QStringLiteral("))")).globalMatch(t);
        while (it.hasNext())
            if (it.next().captured(1).toInt() < 6) return true;
    }
    // A bare late hour: "do 23" (until after 22), "ve 22", "zavírání ve 23" (from 22 on); not when a word
    // other than "večer" follows ("ve 23 obcích", "do 24 hodin").
    it = yre(kWStart + QStringLiteral("(do|until|till|ve|v|at|zavirani|zavreni|zaviracka|closing)"
                                      "\\s+(?:(?:ve?|at)\\s+)?([0-9]{1,2})(?![0-9])(?![:.,][0-9])(?=\\s*(?:$|[,;)!?/]|vecer")
             + kWEnd + QStringLiteral("|") + kYStop + QStringLiteral("))")).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        const int a = m.captured(2).toInt();
        const bool until = m.captured(1) == QLatin1String("do") || m.captured(1) == QLatin1String("until")
                           || m.captured(1) == QLatin1String("till");
        if (a <= 24 && ((until && a >= 23) || (!until && a >= 22))) return true;
    }
    // Hours a day or a shift, over 8: the unit then the day or shift, the day or shift first, N x M.
    it = yre(QStringLiteral("(?:^|[^0-9.,:\\p{L}])") + kYNum + QStringLiteral("\\s*") + kDash + QStringLiteral("?\\s*") + kYUnit
             + QStringLiteral("\\.?\\s*") + kYDay + kNoLetter).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        if (ynum(m.captured(1), m.captured(2)) > 8) return true;
        daily = std::max(daily, ynum(m.captured(1), m.captured(2)));
    }
    it = yre(kWStart + QStringLiteral("(?:denne|daily|smen\\p{L}*|shift\\p{L}*|kazdy\\s+den|every\\s+day|per\\s+day|a\\s+day"
                                      "|work|works|working)[\\s:,=\\-]*(?:(?:po|of|max|asi|az|cca|up\\s+to|are|is|last|lasting"
                                      "|about|around)\\.?\\s+){0,3}")
             + kYNum + QStringLiteral("\\s*") + kYUnit + kNoLetter
             + QStringLiteral("(?!\\.?\\s*(?:(?:za|na|a|per|each|every|in\\s+a|/)\\s*)?") + kYWeek + QStringLiteral(")"))
             .globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        if (ynum(m.captured(1), m.captured(2)) > 8) return true;
        daily = std::max(daily, ynum(m.captured(1), m.captured(2)));
    }
    double total = 0;
    it = yre(QString::fromUtf8("(?:^|[^0-9.,\\p{L}])([0-9]{1,2})\\s*[x×*]\\s*") + kYNum + QStringLiteral("\\s*") + kYUnit
             + kNoLetter).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        const double each = ynum(m.captured(2), m.captured(3));
        if (each > 8) return true;
        total += (m.captured(1).toInt() - 1) * each;
    }
    // "od 22 h", "do 23 h": a clock time, the night, not hours of work.
    const QRegularExpression clockH = yre(kWStart + QStringLiteral("(od|from|do|until|till|to|v|at)\\s+([0-9]{1,2})\\s*(?:h|hod)\\.?")
                                          + kNoLetter + QStringLiteral("(?!\\s*") + kYWeek + QStringLiteral(")"));
    it = clockH.globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        const int a = m.captured(2).toInt();
        const bool from = fromWord(m.captured(1));
        if (a <= 24 && ((from && (a >= 22 || a < 5)) || (!from && (a >= 23 || a == 0)))) return true;
    }
    // A start said as "ve 23 hodin", "v 5 h", "začátek ve 23": the night at 22 or later or before 6
    // ("večer", "odpoledne": 12 hours later). After "v", "ve" or "at" only with hours or a part of the day.
    it = yre(kWStart + QStringLiteral("(ve|v|at|zacatek(?:\\s+ve?)?|nastup(?:\\s+ve?)?"
                                      "|starts?(?:\\s+at)?|starting(?:\\s+at)?)\\s+([0-9]{1,2})\\s*(h|hod|hodin|hodiny|hodinu)?\\.?\\s*(")
             + kYPart + QStringLiteral(")?(?![\\p{L}0-9:.,])")).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        int a = m.captured(2).toInt();
        const QString w = m.captured(1);
        if (a <= 24 && (m.capturedStart(3) >= 0 || m.capturedStart(4) >= 0
                        || (w != QLatin1String("v") && w != QLatin1String("ve") && w != QLatin1String("at")))) {
            if (pmPart(m.captured(4)) && a < 12) a += 12;
            if (a >= 22 || a < 6) return true;
        }
    }
    QString sum = t;
    sum.replace(clockH, QStringLiteral(" "));
    sum.replace(yre(kWStart + QStringLiteral("(?:v|ve|at|zacatek|nastup)\\s+[0-9]{1,2}\\s*(?:hodin|hodiny|hodinu)") + kNoLetter
                    + QStringLiteral("(?!\\s*") + kYWeek + QStringLiteral(")")), QStringLiteral(" "));
    it = yre(QStringLiteral("(?:^|[^0-9.,:\\p{L}])") + kYNum + QStringLiteral("\\s*") + kYUnit + kNoLetter).globalMatch(sum);
    while (it.hasNext()) {
        const auto m = it.next();
        total += ynum(m.captured(1), m.captured(2));
    }
    if (total > 40) return true;
    // A day's length times the days in a week, over 40 ("každý den 8 hodin", "6x týdně 8 hodin"). The days:
    // "6 dní v týdnu", "6x týdně", "6 days a week"; a span of weekdays ("po-so", "pondělí až neděle", "Mon-Sun");
    // else every day ("každý den", "i o víkendech", "denně" not next to hours); else 5.
    int days = -1;
    it = yre(kWStart + QStringLiteral("([0-9]{1,2})\\s*") + kDash + QString::fromUtf8("?\\s*(?:x|×|krat|dn\\p{L}*|den|days?|times)\\.?"
                                      "\\s*(?:(?:v|ve|za|na|a|per|each|in\\s+a|/)\\s*)?(?:tydnu|tydne|tydenne|tyden|week|weekly)")
             + kWEnd).globalMatch(t);
    while (it.hasNext()) days = std::max(days, it.next().captured(1).toInt());
    const QString weekday = QStringLiteral("(pondeli|po|utery|ut|streda|st|ctvrtek|ct|patek|pa|sobota|so|nedele|ne|monday|mon"
                                           "|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat"
                                           "|sunday|sun)");
    it = yre(kWStart + weekday + QStringLiteral("\\.?(?:\\s*") + kDash
             + QStringLiteral("\\s*|\\s+(?:az|do|to|through|thru|until|till)\\s+)") + weekday + kWEnd).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        days = std::max(days, ((weekdayNumber(m.captured(2)) - weekdayNumber(m.captured(1)) + 7) % 7) + 1);
    }
    if (days < 0) {
        // "8 hodin denně" is a day's length, not every day.
        QString seven = t;
        seven.replace(yre(kYNum + QStringLiteral("\\s*") + kDash + QStringLiteral("?\\s*") + kYUnit
                          + QStringLiteral("\\.?\\s*(?:denne|daily)")), QStringLiteral(" "));
        seven.replace(yre(kWStart + QStringLiteral("(?:denne|daily)[\\s:,=\\-]*(?:(?:po|max|asi|az|cca|up\\s+to|about|around)"
                                                   "\\.?\\s+){0,3}[0-9]")), QStringLiteral(" "));
        if (yre(kWStart + QStringLiteral("(?:kazdy\\s+den|kazdodenne|every\\s+(?:single\\s+)?day|denne|daily"
                                         "|cely\\s+tyden|(?:the\\s+)?whole\\s+week|all\\s+week"
                                         "|i\\s+o\\s+vikend\\p{L}*|vcetne\\s+vikend\\p{L}*|including\\s+(?:the\\s+)?weekends?"
                                         "|weekends?\\s+included|(?:and|plus)\\s+(?:the\\s+)?weekends?)") + kWEnd)
                .match(seven).hasMatch())
            days = 7;
    }
    // No hours with a day or a shift but the days named ("pondělí až neděle 7 hodin"): the longest amount up to
    // 12 hours that isn't a week's or a total ("celkem 20 h").
    if (daily < 0 && days >= 0) {
        QString rest = sum;
        rest.replace(yre(kWStart + QStringLiteral("(?:celkem|dohromady|souhrnne|total|altogether|overall|in\\s+all)"
                                                  "[\\s:,=\\-]*(?:(?:asi|cca|max|about|around|up\\s+to)\\.?\\s+){0,2}"
                                                  "[0-9]{1,3}(?:[.,][0-9]{1,2})?")), QStringLiteral(" "));
        it = yre(QStringLiteral("(?:^|[^0-9.,:\\p{L}])") + kYNum + QStringLiteral("\\s*") + kYUnit + kNoLetter
                 + QStringLiteral("(?!\\.?\\s*(?:(?:za|na|a|per|each|every|in\\s+a|/)\\s*)?") + kYWeek + QStringLiteral(")"))
                 .globalMatch(rest);
        while (it.hasNext()) {
            const auto m = it.next();
            const double n = ynum(m.captured(1), m.captured(2));
            if (n <= 12) daily = std::max(daily, n);
        }
    }
    if (daily >= 0 && daily * (days >= 0 ? days : 5) > 40) return true;
    // Clock times with a colon or a dot; not an amount ("2.50 h", "5.50 Kč") nor a date ("23.12.").
    QString clk = t;
    clk.replace(yre(QStringLiteral("[0-9]+[.,][0-9]+\\s*(?:") + kYUnit + kNoLetter
                    + QString::fromUtf8("|kc|czk|eur|€|\\$|,-)")), QStringLiteral(" "));
    clk.replace(yre(QStringLiteral("(^|[^0-9])[0-9]{1,2}\\.(?:0?[1-9]|1[0-2])\\.")), QStringLiteral("\\1 "));
    it = yre(QStringLiteral("(?:^|[^0-9.,\\p{L}])([0-9]{1,2})[:.]([0-5][0-9])(?![0-9])")).globalMatch(clk);
    while (it.hasNext()) {
        const auto m = it.next();
        const int a = m.captured(1).toInt() * 60 + m.captured(2).toInt();
        if (m.captured(1).toInt() <= 24 && (a < 360 || a > 1320)) return true;
    }
    it = yre(kWStart + QStringLiteral("(od|from|v|at|do|until|till|to)\\s+([0-9]{1,2})[:.]([0-5][0-9])(?![0-9])")).globalMatch(clk);
    while (it.hasNext()) {
        const auto m = it.next();
        const int a = m.captured(2).toInt() * 60 + m.captured(3).toInt();
        const bool from = fromWord(m.captured(1));
        if (m.captured(2).toInt() <= 24 && ((from && (a >= 1320 || a < 360)) || (!from && (a > 1320 || a <= 360))))
            return true;
    }
    // Spans of clock times, one at least with minutes: the night, or over 8 hours.
    it = yre(QStringLiteral("(?:^|[^0-9:.,\\p{L}])([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(?:h|hod)?\\.?\\s*(?:") + kDash
             + QStringLiteral("|do|to|until|till|az)\\s*([0-9]{1,2})(?:[:.]([0-5][0-9]))?(?![0-9])")).globalMatch(clk);
    while (it.hasNext()) {
        const auto m = it.next();
        if ((m.capturedStart(2) >= 0 || m.capturedStart(4) >= 0) && m.captured(1).toInt() <= 24 && m.captured(3).toInt() <= 24) {
            const int a = m.captured(1).toInt() * 60 + m.captured(2).toInt();
            const int b = m.captured(3).toInt() * 60 + m.captured(4).toInt();
            if (a >= 1320 || a < 360 || b > 1320 || b <= a || b - a > 480) return true;
        }
    }
    // Spans of am/pm times, one side at least with am or pm ("8am-8pm", "9-5pm", "10am-2"): over 8 hours,
    // ending after 22:00, starting before 06:00 or wrapping past midnight.
    it = yre(QStringLiteral("(?:^|[^0-9\\p{L}])([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(?:(a|p)\\.?m\\.?)?\\s*(?:") + kDash
             + QStringLiteral("|") + kWStart + QStringLiteral("(?:to|until|till)") + kWEnd
             + QStringLiteral(")\\s*([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(?:(a|p)\\.?m\\.?)?(?![\\p{L}0-9])")).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        const QString s1 = m.capturedStart(3) >= 0 ? m.captured(3) : m.captured(6);
        const QString s2 = m.capturedStart(6) >= 0 ? m.captured(6) : m.captured(3);
        const int h1 = m.captured(1).toInt();
        const int h2 = m.captured(4).toInt();
        if (s1.isEmpty() || h1 < 1 || h1 > 12 || h2 < 1 || h2 > 12) continue;
        int a = ((h1 % 12) + (s1 == QLatin1String("p") ? 12 : 0)) * 60 + m.captured(2).toInt();
        int b = ((h2 % 12) + (s2 == QLatin1String("p") ? 12 : 0)) * 60 + m.captured(5).toInt();
        // "9-5pm" is 9am to 5pm; "10am-2" is 10am to 2pm.
        if (m.capturedStart(3) < 0 && a > b && a >= 720)
            a -= 720;
        else if (m.capturedStart(6) < 0 && b <= a && b < 720)
            b += 720;
        if (a < 360 || a >= 1320 || b > 1320 || b <= a || b - a > 480) return true;
    }
    // 10pm or later, before 6am.
    it = yre(QStringLiteral("(?:^|[^0-9\\p{L}])([0-9]{1,2})(?:[:.]([0-5][0-9]))?\\s*(a|p)\\.?m\\.?(?!\\p{L})")).globalMatch(t);
    while (it.hasNext()) {
        const auto m = it.next();
        const int h = m.captured(1).toInt();
        if (h >= 1 && h <= 12) {
            const int a = ((h % 12) + (m.captured(3) == QLatin1String("p") ? 12 : 0)) * 60 + m.captured(2).toInt();
            if (a < 360 || a >= 1320) return true;
        }
    }
    // Spans of whole hours ("22-06", "8-20", "od 22 do 6", "22 až 6", "od 11 večer do 6 ráno"); not hours
    // a week ("15-20 hodin týdně") nor a count ("2-3 lidi", "22-25 Kč", "1-2x").
    clk = t;
    clk.replace(yre(QStringLiteral("[0-9]{1,2}\\s*") + kDash + QStringLiteral("\\s*[0-9]{1,3}\\s*") + kYUnit
                    + QStringLiteral("\\.?\\s*(?:za\\s+|/\\s*|a\\s+|per\\s+)?") + kYWeek), QStringLiteral(" "));
    const QString tail = QStringLiteral("((?:\\s*(?:h|hod|hodin|hodiny)\\.?)?(?:\\s+") + kYPart + QStringLiteral(")?)");
    clk.replace(yre(kWStart + QStringLiteral("(?:od|from)\\s+([0-9]{1,2})") + tail
                    + QStringLiteral("\\s+(?:do|to|until|till)\\s+(?=[0-9])")), QStringLiteral(" \\1\\2 - "));
    clk.replace(yre(QStringLiteral("(^|[^0-9:.,\\p{L}])([0-9]{1,2})") + tail + QStringLiteral("\\s+(?:az|to)\\s+(?=[0-9])")),
                QStringLiteral("\\1\\2\\3 - "));
    const QRegularExpression countWord = yre(kYCount);
    const QRegularExpression unitWord = yre(QStringLiteral("^") + kYUnit + QStringLiteral("$"));
    const QRegularExpression partWord = yre(QStringLiteral("^") + kYPart + QStringLiteral("$"));
    it = yre(QStringLiteral("(?:^|[^0-9:.,\\p{L}])([0-9]{1,2})\\s*(?:(?:h|hod|hodin|hodiny)\\.?)?\\s*(") + kYPart
             + QStringLiteral(")?\\s*") + kDash
             + QString::fromUtf8("\\s*([0-9]{1,2})(?![0-9:]|\\.[0-9])\\s*(\\p{L}+|%|€|\\$|,-)?(?:\\s+(\\p{L}+))?")).globalMatch(clk);
    while (it.hasNext()) {
        const auto m = it.next();
        int a = m.captured(1).toInt();
        int b = m.captured(3).toInt();
        const QString w = m.captured(4);
        if (a > 24 || b > 24 || (!w.isEmpty() && countWord.match(w).hasMatch())) continue;
        const bool unit = !w.isEmpty() && unitWord.match(w).hasMatch();
        if (pmPart(m.captured(2)) && a < 12) a += 12;
        if ((pmPart(w) || (unit && pmPart(m.captured(5)))) && b < 12) {
            b += 12;
            if (a < 12 && a + 12 < b) a += 12;
        }
        if (b < a && a < 12) b += 12;
        if (a >= 22 || b > 22 || b < a || b - a > 8) return true;
        if (a < 6 && b > a && !unit && (b >= 6 || w.isEmpty() || partWord.match(w).hasMatch())) return true;
    }
    return false;
}


} // namespace mw::listing
