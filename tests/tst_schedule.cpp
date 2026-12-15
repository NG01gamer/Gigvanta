// When the work is, as the website has it: the schedule text in both
// languages (website/js/core/scheduleText.js) and Find work's When filters
// (website/js/core/schedule.js), against the cases the website and the
// server share (supabase/tests/fixtures/job_filter_cases.json).

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTimeZone>
#include <QtTest>

#include "utils/Schedule.h"

using namespace mw;

namespace {

schedule::Schedule row(const QVariantMap& r) { return schedule::fromRow(r); }

QVariantList days(std::initializer_list<int> d)
{
    QVariantList out;
    for (int x : d) out << x;
    return out;
}

} // namespace

class TestSchedule : public QObject
{
    Q_OBJECT

private slots:
    void textMatchesTheWebsite()
    {
        const QVariantMap once{ { "schedule_kind", "once" }, { "start_date", "2026-12-12" },
                                { "start_time", "18:00:00" }, { "end_time", "22:00:00" } };
        QCOMPARE(schedule::text(row(once), "en"), QStringLiteral("Sat 12 Dec, 18:00–22:00"));
        QCOMPARE(schedule::text(row(once), "cs"), QStringLiteral("so 12. 12., 18:00–22:00"));
        const QVariantMap run{ { "schedule_kind", "dates" }, { "start_date", "2027-07-01" }, { "end_date", "2027-07-05" },
                               { "weekdays", days({ 1, 2, 3, 4, 5 }) }, { "start_time", "08:00" }, { "end_time", "14:00" } };
        QCOMPARE(schedule::text(row(run), "en"), QStringLiteral("1–5 Jul, Mon–Fri, 8:00–14:00"));
        QCOMPARE(schedule::text(row(run), "cs"), QStringLiteral("1.–5. 7., po–pá, 8:00–14:00"));
        const QVariantMap sat{ { "schedule_kind", "weekly" }, { "weekdays", days({ 6 }) }, { "start_date", "2027-01-09" },
                               { "start_time", "09:00" }, { "end_time", "13:00" } };
        QCOMPARE(schedule::text(row(sat), "en"), QStringLiteral("Every Saturday, 9:00–13:00 · from 9 Jan"));
        QCOMPARE(schedule::text(row(sat), "cs"), QStringLiteral("Každou sobotu, 9:00–13:00 · od 9. 1."));
        QCOMPARE(schedule::text(row({ { "schedule_kind", "flexible" } }), "en"), QStringLiteral("Flexible hours"));
        QCOMPARE(schedule::text(row({ { "schedule_kind", "flexible" } }), "cs"), QStringLiteral("Čas podle dohody"));
        QVariantMap late = once;
        late.insert("start_time", "20:00");
        late.insert("end_time", "02:00");
        QCOMPARE(schedule::text(row(late), "en"), QStringLiteral("Sat 12 Dec, 20:00–2:00 (next day)"));
        QCOMPARE(schedule::text(row(late), "cs"), QStringLiteral("so 12. 12., 20:00–2:00 (do dalšího dne)"));

        const QVariantMap span{ { "schedule_kind", "dates" }, { "start_date", "2026-12-28" }, { "end_date", "2027-01-03" } };
        QCOMPARE(schedule::text(row(span), "en"), QStringLiteral("28 Dec – 3 Jan"));
        QCOMPARE(schedule::text(row(span), "cs"), QStringLiteral("28. 12. – 3. 1."));
        const QVariantMap mwf{ { "schedule_kind", "weekly" }, { "weekdays", days({ 1, 3, 5 }) } };
        QCOMPARE(schedule::text(row(mwf), "en"), QStringLiteral("Every week: Mon, Wed, Fri"));
        QCOMPARE(schedule::text(row(mwf), "cs"), QStringLiteral("Každý týden: po, st, pá"));
        QCOMPARE(schedule::text(row({ { "schedule_kind", "weekly" }, { "weekdays", days({ 1, 2, 3, 4, 5 }) } }), "cs"),
                 QStringLiteral("Každý týden: po–pá"));
        QCOMPARE(schedule::text(row({ { "schedule_kind", "weekly" }, { "weekdays", "1,2,3,5,6" } }), "en"),
                 QStringLiteral("Every week: Mon–Wed, Fri, Sat"));
        QVariantMap until{ { "schedule_kind", "weekly" }, { "weekdays", days({ 6 }) }, { "end_date", "2027-06-30" } };
        QCOMPARE(schedule::text(row(until), "en"), QStringLiteral("Every Saturday · until 30 Jun"));
        QCOMPARE(schedule::text(row(until), "cs"), QStringLiteral("Každou sobotu · do 30. 6."));
        until.insert("start_date", "2027-01-09");
        QCOMPARE(schedule::text(row(until), "en"), QStringLiteral("Every Saturday · 9 Jan – 30 Jun"));
        QCOMPARE(schedule::text(row(until), "cs"), QStringLiteral("Každou sobotu · 9. 1. – 30. 6."));
        const QStringList cs{ "Každé pondělí", "Každé úterý", "Každou středu", "Každý čtvrtek", "Každý pátek",
                              "Každou sobotu", "Každou neděli" };
        const QStringList en{ "Every Monday", "Every Tuesday", "Every Wednesday", "Every Thursday", "Every Friday",
                              "Every Saturday", "Every Sunday" };
        for (int d = 1; d <= 7; ++d) {
            const QVariantMap one{ { "schedule_kind", "weekly" }, { "weekdays", days({ d }) } };
            QCOMPARE(schedule::text(row(one), "cs"), cs.at(d - 1));
            QCOMPARE(schedule::text(row(one), "en"), en.at(d - 1));
        }
        QCOMPARE(schedule::text(row({ { "schedule_kind", "once" }, { "start_date", "2027-03-01" },
                                      { "start_time", "08:00" }, { "end_time", "08:15" } }), "en"),
                 QStringLiteral("Mon 1 Mar, 8:00–8:15"));
        QCOMPARE(schedule::text(row({ { "schedule_kind", "weekly" }, { "weekdays", QVariant() } }), "en"),
                 QStringLiteral("Every week"));
        for (const char* lang : { "en", "cs" }) {
            QVariantMap noDates{ { "schedule_kind", "dates" }, { "start_time", "09:00" }, { "end_time", "13:00" } };
            QCOMPARE(schedule::text(row(noDates), lang), QString());
            noDates.insert("weekdays", days({ 6 }));
            QCOMPARE(schedule::text(row(noDates), lang), QString());
            QCOMPARE(schedule::text(row({ { "schedule_kind", "dates" }, { "start_date", "x" }, { "end_date", "" } }), lang),
                     QString());
        }
        QCOMPARE(schedule::text(row({ { "schedule_kind", "dates" }, { "start_date", "2027-07-01" }, { "weekdays", days({ 6 }) },
                                      { "start_time", "09:00" }, { "end_time", "13:00" } }), "en"),
                 QStringLiteral("1 Jul, Sat, 9:00–13:00"));
        QCOMPARE(schedule::text(row({ { "schedule_kind", "dates" }, { "end_date", "2027-07-05" } }), "cs"),
                 QStringLiteral("5. 7."));
        // The app's own keys read the same.
        QCOMPARE(schedule::text(row({ { "scheduleKind", "weekly" }, { "weekdays", "6" }, { "startTime", "09:00" },
                                      { "endTime", "13:00" } })),
                 QStringLiteral("Every Saturday, 9:00–13:00"));
    }

    // Every generated text fits in "Schedule details" (100 characters).
    void everyTextFitsTheDetailsField()
    {
        for (int set = 1; set < 128; ++set) {
            QVariantList weekdays;
            for (int d = 1; d <= 7; ++d)
                if (set & (1 << (d - 1))) weekdays << d;
            for (const char* kind : { "weekly", "dates" }) {
                const QVariantMap job{ { "schedule_kind", kind }, { "weekdays", weekdays }, { "start_date", "2026-12-28" },
                                       { "end_date", "2027-01-03" }, { "start_time", "20:00" }, { "end_time", "02:00" } };
                for (const char* lang : { "cs", "en" }) {
                    const QString t = schedule::text(row(job), lang);
                    QVERIFY2(!t.isEmpty() && t.size() <= 100, qPrintable(t));
                }
            }
        }
    }

    void whenFiltersGiveTheFixtureAnswers()
    {
        QFile file(QStringLiteral(MW_SOURCE_DIR "/supabase/tests/fixtures/job_filter_cases.json"));
        QVERIFY2(file.open(QIODevice::ReadOnly), qPrintable(file.fileName()));
        const QJsonArray cases = QJsonDocument::fromJson(file.readAll()).array();
        static const QStringList known{ "weekend", "afterschool", "summer" };
        int checked = 0;
        for (const QJsonValue& v : cases) {
            const QJsonObject c = v.toObject();
            const QJsonObject filters = c.value("filters").toObject();
            if (filters.keys() != QStringList{ "when" }) continue;
            const QDate today = QDate::fromString(c.value("today").toString(), Qt::ISODate);
            QVERIFY(today.isValid());
            const schedule::Schedule s = schedule::fromRow(c.value("job").toObject().toVariantMap());
            bool match = !schedule::hasEnded(s, today);
            for (const QString& w : filters.value("when").toString().split(QLatin1Char(',')))
                if (known.contains(w)) match = match && schedule::matchesWhen(s, w, today);
            QVERIFY2(match == c.value("match").toBool(), qPrintable(c.value("name").toString()));
            ++checked;
        }
        QVERIFY2(checked >= 15, qPrintable(QString::number(checked)));
    }

    // Hours a job open to under-18s can't have (the server's youth_hours,
    // the website's youthClash): before 06:00 or after 22:00, over 8 hours
    // a day or over 40 hours in any week.
    void youthClashFollowsTheServer_data()
    {
        QTest::addColumn<QVariantMap>("job");
        QTest::addColumn<int>("minAge");
        QTest::addColumn<bool>("clash");
        const QVariantMap once{ { "schedule_kind", "once" }, { "start_date", "2027-03-10" } };
        auto with = [](QVariantMap m, const char* from, const char* to) {
            m.insert("start_time", from);
            m.insert("end_time", to);
            return m;
        };
        QTest::newRow("evening past 22:00") << with(once, "18:00", "23:00") << 15 << true;
        QTest::newRow("day shift") << with(once, "06:00", "14:00") << 15 << false;
        QTest::newRow("before 06:00") << with(once, "05:30", "10:00") << 16 << true;
        QTest::newRow("ends at 22:00") << with(once, "14:00", "22:00") << 15 << false;
        QTest::newRow("over 8 hours") << with(once, "08:00", "16:30") << 15 << true;
        QTest::newRow("18 or over") << with(once, "18:00", "23:00") << 18 << false;
        QTest::newRow("overnight")
            << with({ { "schedule_kind", "weekly" }, { "weekdays", days({ 6 }) } }, "21:00", "01:00") << 16 << true;
        QTest::newRow("40 hours a week")
            << with({ { "schedule_kind", "weekly" }, { "weekdays", days({ 1, 2, 3, 4, 5 }) } }, "08:00", "16:00") << 15
            << false;
        QTest::newRow("48 hours a week")
            << with({ { "schedule_kind", "weekly" }, { "weekdays", days({ 1, 2, 3, 4, 5, 6 }) } }, "08:00", "16:00")
            << 15 << true;
        const QVariantMap run{ { "schedule_kind", "dates" }, { "start_date", "2027-07-05" }, { "end_date", "2027-07-11" } };
        QTest::newRow("a run, every day") << with(run, "08:00", "14:00") << 15 << true;
        QVariantMap weekdaysOnly = run;
        weekdaysOnly.insert("weekdays", days({ 1, 2, 3, 4, 5 }));
        QTest::newRow("a run, weekdays only") << with(weekdaysOnly, "08:00", "14:00") << 15 << false;
        QTest::newRow("no times") << once << 15 << false;
        QTest::newRow("flexible") << QVariantMap{ { "schedule_kind", "flexible" } } << 15 << false;
    }
    void youthClashFollowsTheServer()
    {
        QFETCH(QVariantMap, job);
        QFETCH(int, minAge);
        QFETCH(bool, clash);
        QCOMPARE(schedule::youthClash(schedule::fromRow(job), minAge), clash);
    }

    // A job held for a moderator whoever posts it (the server's private.listing_youth_free_text,
    // the website's youthReviewed): under 18, schedule details in the employer's own words.
    void youthReviewedFollowsTheServer()
    {
        const QVariantMap weekly{ { "schedule_kind", "weekly" }, { "weekdays", "2,4" }, { "start_time", "16:00" },
                                  { "end_time", "20:00" } };
        const schedule::Schedule w = schedule::fromRow(weekly);
        const schedule::Schedule flex = schedule::fromRow({ { "schedule_kind", "flexible" } });
        QVERIFY(schedule::youthReviewed(flex, 15, QStringLiteral("Sobota dopoledne, asi 3 hodiny")));
        QVERIFY(schedule::youthReviewed(schedule::Schedule{}, 16, QStringLiteral("2 h")));
        QVERIFY(!schedule::youthReviewed(flex, 18, QStringLiteral("Kdykoli")));
        QVERIFY(!schedule::youthReviewed(w, 15, schedule::text(w, QStringLiteral("cs"))));
        QVERIFY(!schedule::youthReviewed(w, 15, QStringLiteral(" ") + schedule::text(w, QStringLiteral("en"))));
        QVERIFY(!schedule::youthReviewed(w, 15, QString()));
        QVERIFY(schedule::youthReviewed(w, 15, QStringLiteral("Út a čt odpoledne, občas déle")));
    }

    void nullRowIsNoSchedule()
    {
        const QVariantMap nulls{ { "schedule_kind", QVariant() }, { "start_date", QVariant() }, { "end_date", QVariant() },
                                 { "weekdays", QVariant() }, { "start_time", QVariant() }, { "end_time", QVariant() } };
        const schedule::Schedule s = schedule::fromRow(nulls);
        QVERIFY(s.isEmpty());
        QCOMPARE(s.kind, QString());
        QCOMPARE(schedule::text(s), QString());
        QCOMPARE(schedule::text(s, "cs"), QString());
        QVERIFY(!schedule::hasEnded(s, QDate(2030, 1, 1)));
        for (const char* w : { "weekend", "afterschool", "summer" })
            QVERIFY(!schedule::matchesWhen(s, w, QDate(2027, 6, 1)));
        for (const QVariant& v : schedule::toColumns(s)) QVERIFY(v.isNull());
        QVERIFY(schedule::fromRow({ { "schedule_kind", "monthly" } }).isEmpty());
    }

    // The columns as they are stored and sent: what the kind doesn't use is null.
    void columnsKeepWhatTheKindUses()
    {
        const QVariantMap all{ { "schedule_kind", "once" }, { "start_date", "2027-03-01" }, { "end_date", "2027-03-05" },
                               { "weekdays", days({ 1, 2 }) }, { "start_time", "8:00" }, { "end_time", "12:30" } };
        const QVariantMap once = schedule::toColumns(schedule::fromRow(all));
        QCOMPARE(once.value("schedule_kind").toString(), QStringLiteral("once"));
        QCOMPARE(once.value("start_date").toString(), QStringLiteral("2027-03-01"));
        QVERIFY(once.value("end_date").isNull() && once.value("weekdays").isNull());
        QCOMPARE(once.value("start_time").toString(), QStringLiteral("08:00:00"));
        QCOMPARE(once.value("end_time").toString(), QStringLiteral("12:30:00"));
        QVariantMap weekly = all;
        weekly.insert("schedule_kind", "weekly");
        weekly.insert("weekdays", days({ 5, 1, 5 }));
        const QVariantMap w = schedule::toColumns(schedule::fromRow(weekly));
        QCOMPARE(w.value("weekdays").toString(), QStringLiteral("1,5"));
        QCOMPARE(w.value("end_date").toString(), QStringLiteral("2027-03-05"));
        QVariantMap flexible = all;
        flexible.insert("schedule_kind", "flexible");
        const QVariantMap f = schedule::toColumns(schedule::fromRow(flexible));
        QCOMPARE(f.value("schedule_kind").toString(), QStringLiteral("flexible"));
        for (const char* k : { "start_date", "end_date", "weekdays", "start_time", "end_time" })
            QVERIFY2(f.value(k).isNull(), k);
    }

    // "Schedule details" and the duration kind follow the website's rules.
    void detailsAndDurationKindFollowTheWebsite()
    {
        const schedule::Schedule sat = row({ { "schedule_kind", "weekly" }, { "weekdays", days({ 6 }) } });
        const schedule::Schedule sun = row({ { "schedule_kind", "weekly" }, { "weekdays", days({ 7 }) } });
        bool own = true;
        QCOMPARE(schedule::durationFor("", {}, sat, "cs", &own), QStringLiteral("Každou sobotu"));
        QVERIFY(!own);
        QCOMPARE(schedule::durationFor("Every Saturday", sat, sun, "cs", &own), QStringLiteral("Každou neděli"));
        QVERIFY(!own);
        QCOMPARE(schedule::durationFor("Každou sobotu ", sat, sun, "en", &own), QStringLiteral("Every Sunday"));
        QVERIFY(!own);
        QCOMPARE(schedule::durationFor("Po domluvě", sat, sun, "cs", &own), QStringLiteral("Po domluvě"));
        QVERIFY(own);
        QCOMPARE(schedule::durationFor("Sobota ráno", {}, sun, "cs", &own), QStringLiteral("Sobota ráno"));
        QVERIFY(own);

        const QVariantMap once{ { "schedule_kind", "once" }, { "start_date", "2026-12-12" },
                                { "start_time", "18:00:00" }, { "end_time", "22:00:00" } };
        QCOMPARE(schedule::derivedDurationKind(row(once), "ongoing"), QStringLiteral("hours"));
        QVariantMap longer = once;
        longer.insert("end_time", "22:01");
        QCOMPARE(schedule::derivedDurationKind(row(longer), "hours"), QStringLiteral("day"));
        QCOMPARE(schedule::derivedDurationKind(row({ { "schedule_kind", "once" }, { "start_date", "2026-12-12" } }), "hours"),
                 QStringLiteral("day"));
        QCOMPARE(schedule::derivedDurationKind(row({ { "schedule_kind", "dates" } }), "hours"), QStringLiteral("days"));
        QCOMPARE(schedule::derivedDurationKind(row({ { "schedule_kind", "weekly" } }), "hours"), QStringLiteral("ongoing"));
        QCOMPARE(schedule::derivedDurationKind(row({ { "schedule_kind", "flexible" } }), "days"), QStringLiteral("days"));
        QCOMPARE(schedule::derivedDurationKind(row({}), "days"), QStringLiteral("days"));
    }

    // Prague's today, wherever this computer is: the same as the date in
    // Prague, which is never more than a day from UTC's.
    void pragueTodayIsPraguesDate()
    {
        const QDate today = schedule::pragueToday();
        const QDate utc = QDateTime::currentDateTimeUtc().date();
        QVERIFY(qAbs(today.daysTo(utc)) <= 1);
        const QTimeZone prague(QByteArrayLiteral("Europe/Prague"));
        if (prague.isValid())
            QCOMPARE(today, QDateTime::currentDateTimeUtc().toTimeZone(prague).date());
    }
};

QTEST_GUILESS_MAIN(TestSchedule)
#include "tst_schedule.moc"
