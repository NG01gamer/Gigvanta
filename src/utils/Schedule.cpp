#include "utils/Schedule.h"

#include <QDateTime>
#include <QRegularExpression>
#include <QSet>
#include <QTimeZone>

#include <algorithm>

namespace mw::schedule {

namespace {

// The summer holidays, as month and day: 1 July to 31 August.
constexpr int kSummerFrom = 7 * 100 + 1;
constexpr int kSummerTo = 8 * 100 + 31;

struct Words
{
    QStringList days, every, months;
    QString everyWeek, from, until, nextDay, flexible;
    bool czech = false;
};

const Words& words(const QString& lang)
{
    static const Words en{
        { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" },
        { "Every Monday", "Every Tuesday", "Every Wednesday", "Every Thursday", "Every Friday", "Every Saturday",
          "Every Sunday" },
        { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" },
        QStringLiteral("Every week"), QStringLiteral("from %1"), QStringLiteral("until %1"),
        QStringLiteral("(next day)"), QStringLiteral("Flexible hours"), false };
    static const Words cs{
        { QStringLiteral("po"), QStringLiteral("út"), QStringLiteral("st"), QStringLiteral("čt"), QStringLiteral("pá"),
          QStringLiteral("so"), QStringLiteral("ne") },
        { QStringLiteral("Každé pondělí"), QStringLiteral("Každé úterý"), QStringLiteral("Každou středu"),
          QStringLiteral("Každý čtvrtek"), QStringLiteral("Každý pátek"), QStringLiteral("Každou sobotu"),
          QStringLiteral("Každou neděli") },
        {},
        QStringLiteral("Každý týden"), QStringLiteral("od %1"), QStringLiteral("do %1"),
        QStringLiteral("(do dalšího dne)"), QStringLiteral("Čas podle dohody"), true };
    return lang == QLatin1String("cs") ? cs : en;
}

QString dateText(const QDate& d, const Words& w)
{
    if (!d.isValid()) return {};
    return w.czech ? QStringLiteral("%1. %2.").arg(d.day()).arg(d.month())
                   : QStringLiteral("%1 %2").arg(d.day()).arg(w.months.at(d.month() - 1));
}

QString rangeText(const QDate& a, const QDate& b, const Words& w)
{
    if (!a.isValid() || !b.isValid()) {
        const QString one = dateText(a, w);
        return one.isEmpty() ? dateText(b, w) : one;
    }
    if (a.year() == b.year() && a.month() == b.month()) {
        return w.czech ? QStringLiteral("%1.–%2. %3.").arg(a.day()).arg(b.day()).arg(a.month())
                       : QStringLiteral("%1–%2 %3").arg(a.day()).arg(b.day()).arg(w.months.at(a.month() - 1));
    }
    return dateText(a, w) + QStringLiteral(" – ") + dateText(b, w);
}

// [1, 2, 3, 5] -> "Mon–Wed, Fri": three or more days in a row read as a range.
QString dayList(const QList<int>& weekdays, const Words& w)
{
    QList<int> d;
    for (int x : weekdays)
        if (x >= 1 && x <= 7 && !d.contains(x)) d << x;
    std::sort(d.begin(), d.end());
    QStringList out;
    for (qsizetype i = 0; i < d.size();) {
        qsizetype j = i;
        while (j + 1 < d.size() && d.at(j + 1) == d.at(j) + 1) ++j;
        if (j - i >= 2) {
            out << w.days.at(d.at(i) - 1) + QStringLiteral("–") + w.days.at(d.at(j) - 1);
        } else {
            for (qsizetype k = i; k <= j; ++k) out << w.days.at(d.at(k) - 1);
        }
        i = j + 1;
    }
    return out.join(QStringLiteral(", "));
}

// 08:00 -> "8:00"
QString clock(const QTime& t)
{
    return QStringLiteral("%1:%2").arg(t.hour()).arg(t.minute(), 2, 10, QLatin1Char('0'));
}

QString timesText(const Schedule& s, const Words& w)
{
    if (!s.hasTimes()) return {};
    const bool overnight = s.endTime <= s.startTime;
    return clock(s.startTime) + QStringLiteral("–") + clock(s.endTime)
           + (overnight ? QLatin1Char(' ') + w.nextDay : QString());
}

QVariant field(const QVariantMap& row, const char* server, const char* app)
{
    const QString a = QString::fromLatin1(server);
    if (row.contains(a)) return row.value(a);
    return row.value(QString::fromLatin1(app));
}

QDate parseDate(const QVariant& v)
{
    static const QRegularExpression re(QStringLiteral("^(\\d{4})-(\\d{2})-(\\d{2})"));
    const QRegularExpressionMatch m = re.match(v.toString());
    if (!m.hasMatch()) return {};
    return QDate(m.captured(1).toInt(), m.captured(2).toInt(), m.captured(3).toInt());
}

QTime parseTime(const QVariant& v)
{
    static const QRegularExpression re(QStringLiteral("^(\\d{1,2}):(\\d{2})"));
    const QRegularExpressionMatch m = re.match(v.toString());
    if (!m.hasMatch()) return {};
    return QTime(m.captured(1).toInt(), m.captured(2).toInt());
}

QList<int> parseWeekdays(const QVariant& v)
{
    QList<int> out;
    QStringList items;
    if (v.typeId() == QMetaType::QVariantList || v.typeId() == QMetaType::QStringList) {
        for (const QVariant& x : v.toList()) items << x.toString();
    } else {
        items = v.toString().split(QLatin1Char(','), Qt::SkipEmptyParts);
    }
    for (const QString& x : std::as_const(items)) {
        bool ok = false;
        const int d = x.trimmed().toInt(&ok);
        if (ok && d >= 1 && d <= 7 && !out.contains(d)) out << d;
    }
    std::sort(out.begin(), out.end());
    return out;
}

int minutes(const QTime& t) { return t.hour() * 60 + t.minute(); }

bool inSummer(const QDate& d)
{
    if (!d.isValid()) return false;
    const int md = d.month() * 100 + d.day();
    return md >= kSummerFrom && md <= kSummerTo;
}

} // namespace

Schedule fromRow(const QVariantMap& row)
{
    Schedule s;
    const QString kind = field(row, "schedule_kind", "scheduleKind").toString();
    if (!kKinds.contains(kind)) return s;
    s.kind = kind;
    s.start = parseDate(field(row, "start_date", "startDate"));
    s.end = parseDate(field(row, "end_date", "endDate"));
    s.weekdays = parseWeekdays(field(row, "weekdays", "weekdays"));
    s.startTime = parseTime(field(row, "start_time", "startTime"));
    s.endTime = parseTime(field(row, "end_time", "endTime"));
    return s;
}

QVariantMap toColumns(const Schedule& s)
{
    // The fields each kind keeps (schedule.js, KEEPS).
    const bool once = s.kind == QLatin1String("once");
    const bool run = s.kind == QLatin1String("dates") || s.kind == QLatin1String("weekly");
    const bool times = (once || run) && s.hasTimes();
    QStringList days;
    for (int d : s.weekdays) days << QString::number(d);
    const auto orNull = [](bool keep, const QString& v) { return keep && !v.isEmpty() ? QVariant(v) : QVariant(); };
    return {
        { "schedule_kind", orNull(kKinds.contains(s.kind), s.kind) },
        { "start_date", orNull((once || run) && s.start.isValid(), s.start.toString(Qt::ISODate)) },
        { "end_date", orNull(run && s.end.isValid(), s.end.toString(Qt::ISODate)) },
        { "weekdays", orNull(run, days.join(QLatin1Char(','))) },
        { "start_time", orNull(times, s.startTime.toString(QStringLiteral("HH:mm:ss"))) },
        { "end_time", orNull(times, s.endTime.toString(QStringLiteral("HH:mm:ss"))) },
    };
}

QString text(const Schedule& s, const QString& lang)
{
    const Words& w = words(lang);
    if (s.kind == QLatin1String("flexible")) return w.flexible;
    QStringList list;
    QString tail;
    if (s.kind == QLatin1String("once")) {
        if (!s.start.isValid()) return {};
        list << w.days.at(s.start.dayOfWeek() - 1) + QLatin1Char(' ') + dateText(s.start, w);
    } else if (s.kind == QLatin1String("dates")) {
        // Without a date there is nothing to say yet: no text, not ", 9:00–13:00".
        if (!s.start.isValid() && !s.end.isValid()) return {};
        list << rangeText(s.start, s.end, w);
        if (!s.weekdays.isEmpty()) list << dayList(s.weekdays, w);
    } else if (s.kind == QLatin1String("weekly")) {
        const QString named = dayList(s.weekdays, w);
        list << (s.weekdays.size() == 1 ? w.every.at(s.weekdays.first() - 1)
                 : !named.isEmpty()     ? w.everyWeek + QStringLiteral(": ") + named
                                        : w.everyWeek);
        if (s.start.isValid() && s.end.isValid()) tail = rangeText(s.start, s.end, w);
        else if (s.start.isValid()) tail = w.from.arg(dateText(s.start, w));
        else if (s.end.isValid()) tail = w.until.arg(dateText(s.end, w));
    } else {
        return {};
    }
    const QString times = timesText(s, w);
    if (!times.isEmpty()) list << times;
    list.removeAll(QString());
    const QString line = list.join(QStringLiteral(", "));
    return tail.isEmpty() ? line : line + QStringLiteral(" · ") + tail;
}

int shiftMinutes(const Schedule& s)
{
    if (!s.hasTimes()) return -1;
    const int a = minutes(s.startTime);
    const int b = minutes(s.endTime);
    return b - a + (b <= a ? 1440 : 0);
}

int weekMinutes(const Schedule& s)
{
    const int shift = shiftMinutes(s);
    if (shift < 0) return -1;
    if (s.kind == QLatin1String("once")) return shift;
    if (s.kind == QLatin1String("weekly")) return int(s.weekdays.size()) * shift;
    if (s.kind == QLatin1String("dates") && s.start.isValid() && s.end.isValid() && s.end >= s.start) {
        const qint64 span = std::min<qint64>(s.start.daysTo(s.end), 30);
        int most = 0;
        for (qint64 i = 0; i <= span; ++i) {
            const QDate from = s.start.addDays(i);
            const qint64 last = std::min<qint64>(6, from.daysTo(s.end));
            int count = 0;
            for (qint64 k = 0; k <= last; ++k)
                if (s.weekdays.isEmpty() || s.weekdays.contains(from.addDays(k).dayOfWeek())) ++count;
            most = std::max(most, count);
        }
        return most * shift;
    }
    return -1;
}

bool youthClash(const Schedule& s, int minAge)
{
    return minAge < 18 && youthHoursExceeded(s);
}

bool youthReviewed(const Schedule& s, int minAge, const QString& details)
{
    const QString d = details.trimmed();
    if (minAge >= 18 || d.isEmpty()) return false;
    if (s.isEmpty() || s.kind == QLatin1String("flexible")) return true;
    return d != text(s, QStringLiteral("en")).trimmed() && d != text(s, QStringLiteral("cs")).trimmed();
}

bool youthHoursExceeded(const Schedule& s)
{
    if (!s.hasTimes()) return false;
    const int a = minutes(s.startTime);
    const int b = minutes(s.endTime);
    return a < 6 * 60 || b > 22 * 60 || b <= a || shiftMinutes(s) > 8 * 60 || weekMinutes(s) > 40 * 60;
}

QList<int> days(const Schedule& s)
{
    if (s.kind == QLatin1String("once")) return s.start.isValid() ? QList<int>{ s.start.dayOfWeek() } : QList<int>();
    if (s.kind == QLatin1String("weekly")) return s.weekdays;
    if (s.kind == QLatin1String("dates")) {
        if (!s.start.isValid() || !s.end.isValid() || s.end < s.start) return {};
        QList<int> run;
        const qint64 n = std::min<qint64>(s.start.daysTo(s.end), 6);
        for (qint64 i = 0; i <= n; ++i) {
            const int d = s.start.addDays(i).dayOfWeek();
            if (!run.contains(d)) run << d;
        }
        std::sort(run.begin(), run.end());
        if (s.weekdays.isEmpty()) return run;
        QList<int> chosen;
        for (int d : run)
            if (s.weekdays.contains(d)) chosen << d;
        return chosen;
    }
    return {};
}

QDate lastDay(const Schedule& s)
{
    if (s.kind == QLatin1String("once")) return s.start;
    if (s.kind == QLatin1String("dates") || s.kind == QLatin1String("weekly")) return s.end;
    return {};
}

bool hasEnded(const Schedule& s, const QDate& today)
{
    const QDate last = lastDay(s);
    return last.isValid() && last < today;
}

bool matchesWhen(const Schedule& s, const QString& when, const QDate& today)
{
    if (!kKinds.contains(s.kind) || hasEnded(s, today)) return false;
    if (when == QLatin1String("weekend")) {
        const QList<int> d = days(s);
        return !d.isEmpty() && std::all_of(d.cbegin(), d.cend(), [](int x) { return x >= 6; });
    }
    if (when == QLatin1String("afterschool")) {
        const QList<int> d = days(s);
        if (!s.hasTimes() || std::none_of(d.cbegin(), d.cend(), [](int x) { return x <= 5; })) return false;
        const int a = minutes(s.startTime);
        const int b = minutes(s.endTime);
        return a >= 14 * 60 && b <= 20 * 60 && b > a;
    }
    if (when == QLatin1String("summer")) {
        if (s.kind == QLatin1String("once")) return inSummer(s.start);
        if (s.kind == QLatin1String("dates") || s.kind == QLatin1String("weekly"))
            return inSummer(s.start) && inSummer(s.end) && s.start.year() == s.end.year();
    }
    return false;
}

QString derivedDurationKind(const Schedule& s, const QString& chosen)
{
    if (s.kind == QLatin1String("once")) {
        const int shift = shiftMinutes(s);
        return shift >= 0 && shift <= 240 ? QStringLiteral("hours") : QStringLiteral("day");
    }
    if (s.kind == QLatin1String("dates")) return QStringLiteral("days");
    if (s.kind == QLatin1String("weekly")) return QStringLiteral("ongoing");
    return chosen;
}

QString durationFor(const QString& current, const Schedule& previous, const Schedule& next, const QString& lang,
                    bool* own)
{
    const QString mine = current.trimmed();
    const bool generated = mine.isEmpty() || mine == text(previous, QStringLiteral("cs")).trimmed()
                           || mine == text(previous, QStringLiteral("en")).trimmed();
    if (own) *own = !generated;
    if (!generated) return current;
    const QString fresh = text(next, lang);
    return fresh.isEmpty() ? current : fresh;
}

QDate pragueToday()
{
    static const QTimeZone prague(QByteArrayLiteral("Europe/Prague"));
    const QDateTime now = QDateTime::currentDateTimeUtc();
    return prague.isValid() ? now.toTimeZone(prague).date() : now.toLocalTime().date();
}

} // namespace mw::schedule
