// Listing quality (src/utils/ListingQuality): the cases the server and the
// website share (supabase/tests/fixtures/listing_quality_cases.json) give the
// same answers here.
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QtTest>

#include "utils/ListingQuality.h"
#include "utils/Schedule.h"

using namespace mw;

class TestListingQuality : public QObject
{
    Q_OBJECT

    QJsonObject m_cases;

    QJsonArray cases(const char* key) const { return m_cases.value(QLatin1String(key)).toArray(); }

private slots:
    void initTestCase()
    {
        QFile file(QStringLiteral(MW_SOURCE_DIR "/supabase/tests/fixtures/listing_quality_cases.json"));
        QVERIFY2(file.open(QIODevice::ReadOnly), qPrintable(file.fileName()));
        m_cases = QJsonDocument::fromJson(file.readAll()).object();
        QVERIFY(!m_cases.isEmpty());
    }

    void theRulesAreTheServers()
    {
        const QJsonObject r = m_cases.value("rules").toObject();
        const QJsonArray wages = r.value("min_hourly_wage").toArray();
        QCOMPARE(wages.size(), listing::minHourlyWages().size());
        for (int i = 0; i < wages.size(); ++i) {
            const QJsonObject w = wages.at(i).toObject();
            QCOMPARE(listing::minHourlyWages().at(i).from, QDate::fromString(w.value("from").toString(), Qt::ISODate));
            QCOMPARE(listing::minHourlyWages().at(i).czk, w.value("czk").toDouble());
        }
        QCOMPARE(r.value("hourly_max").toInt(), listing::kHourlyMax);
        QCOMPARE(r.value("fixed_max").toInt(), listing::kFixedMax);
        QCOMPARE(r.value("adult_week_hours").toInt(), listing::kAdultWeekHours);
        QCOMPARE(r.value("title_min_chars").toInt(), listing::kTitleMinChars);
        QCOMPARE(r.value("title_min_words").toInt(), listing::kTitleMinWords);
        QCOMPARE(r.value("description_min_chars").toInt(), listing::kDescriptionMinChars);
        QCOMPARE(r.value("description_min_words").toInt(), listing::kDescriptionMinWords);
    }

    void textCases()
    {
        int n = 0;
        for (const QJsonValue& v : cases("text_cases")) {
            const QJsonObject c = v.toObject();
            const QString got = listing::textProblem(c.value("title").toString(), c.value("description").toString());
            QVERIFY2(got == c.value("expect").toString(), qPrintable(c.value("name").toString() + ": " + got));
            ++n;
        }
        QVERIFY(n >= 20);
    }

    // Night work, long shifts and long weeks in a job's words, for people under 18 (youth_hours).
    void youthTextCases()
    {
        int n = 0;
        for (const QJsonValue& v : cases("youth_text_cases")) {
            const QJsonObject c = v.toObject();
            QVERIFY2(listing::youthTextProblem(c.value("text").toString()) == c.value("expect").toBool(),
                     qPrintable(c.value("text").toString()));
            ++n;
        }
        QVERIFY(n >= 40);
    }

    void scheduleCases()
    {
        int n = 0;
        for (const QJsonValue& v : cases("schedule_cases")) {
            const QJsonObject c = v.toObject();
            const QJsonObject job = c.value("job").toObject();
            const QString got = listing::scheduleProblem(schedule::fromRow(job.toVariantMap()),
                                                         job.value("duration").toString(),
                                                         job.value("min_age").toInt(15));
            QVERIFY2(got == c.value("expect").toString(), qPrintable(c.value("name").toString() + ": " + got));
            ++n;
        }
        QVERIFY(n >= 10);
    }

    void payCases()
    {
        int n = 0;
        for (const QJsonValue& v : cases("pay_cases")) {
            const QJsonObject c = v.toObject();
            const QJsonObject job = c.value("job").toObject();
            const QString got = listing::payProblem(job.value("payment_type").toString(),
                                                    job.value("payment").toDouble(),
                                                    schedule::fromRow(job.toVariantMap()),
                                                    QDate::fromString(c.value("today").toString(), Qt::ISODate));
            QVERIFY2(got == c.value("expect").toString(), qPrintable(c.value("name").toString() + ": " + got));
            ++n;
        }
        QVERIFY(n >= 10);
    }

    void countingCharactersAndWords()
    {
        QCOMPARE(listing::chars(QStringLiteral("  \U0001F600 ab  ")), 4);
        QCOMPARE(listing::words(QStringLiteral("Úklid 3 zahrad, 2x týdně")),
                 QStringList({ "uklid", "zahrad", "2x", "tydne" }));
        QCOMPARE(listing::minWageOn(QDate(2025, 12, 31)).from.isValid(), false);
        QCOMPARE(listing::minWageOn(QDate(2027, 1, 1)).czk, 148.30);
        QCOMPARE(listing::nextWageAfter(QDate(2026, 12, 14)).from, QDate(2027, 1, 1));
    }

    // 20261229000400_listing_support_checks.sql
    void countingAsAReaderSeesIt()
    {
        QCOMPARE(listing::chars(QStringLiteral("a      b")), 3);
        QCOMPARE(listing::chars(QString::fromUtf8("a\u200b\u200b\u00ad b")), 3);
        QCOMPARE(listing::chars(QStringLiteral("  a \t\n b  ")), 3);
        QCOMPARE(listing::countedWords(QString::fromUtf8("Úklid 3 zahrad a 2x týdně")),
                 QStringList({ "uklid", "zahrad", "tydne" }));
    }

    void aFixedPayCoversOneShift()
    {
        schedule::Schedule once;
        once.kind = QStringLiteral("once");
        once.start = QDate(2026, 12, 20);
        once.startTime = QTime(8, 0);
        once.endTime = QTime(20, 0);
        const QDate today(2026, 12, 14);
        QCOMPARE(listing::fixedMinimum(once, today), 1613);
        QString reason;
        QCOMPARE(listing::payProblem(QStringLiteral("fixed"), 1, once, today, &reason),
                 QStringLiteral("job_pay_unrealistic"));
        QCOMPARE(reason, QStringLiteral("fixedMin"));
        QVERIFY(listing::payProblem(QStringLiteral("fixed"), 1613, once, today).isEmpty());
        schedule::Schedule weekly;
        weekly.kind = QStringLiteral("weekly");
        weekly.start = QDate(2026, 12, 20);
        QCOMPARE(listing::wageDay(weekly, today), listing::noEnd());
        QCOMPARE(listing::minWageOn(listing::wageDay(weekly, today)).czk, 148.30);
    }

    // 20261229000600_review_followups.sql
    void aDescriptionCountsLettersDigitsAndSpaces()
    {
        QCOMPARE(listing::textChars(QString::fromUtf8("ab, cd!! \U0001F600 \u00e9")), 7);
        QCOMPARE(listing::textChars(QString::fromUtf8("a\u0301\u0301\u0301 b")), 3);
        const QString words = QStringLiteral("ab cd ef gh ij kl mn op qr st uv wx yz ba dc fe hg ji lk nm ");
        const QString title = QString::fromUtf8("\u00daklid zahrady v Let\u0148anech");
        QCOMPARE(listing::descriptionProblem(title, words + QString(70, QLatin1Char('.'))),
                 QStringLiteral("job_description_short"));
        QCOMPARE(listing::descriptionProblem(title, words + QString(70, QLatin1Char('!'))),
                 QStringLiteral("job_description_short"));
        QString emoji;
        for (int i = 0; i < 70; ++i) emoji += QString::fromUtf8("\U0001F600");
        QCOMPARE(listing::descriptionProblem(title, words + emoji), QStringLiteral("job_description_short"));
        QCOMPARE(listing::descriptionProblem(title, words + QStringLiteral("a") + QString(70, QChar(0x0301))),
                 QStringLiteral("job_description_short"));
    }

    void aFixedPayForARunOfDatesCoversEveryShift()
    {
        schedule::Schedule run;
        run.kind = QStringLiteral("dates");
        run.start = QDate(2026, 12, 21);  // a Monday
        run.end = QDate(2026, 12, 27);
        run.weekdays = { 1, 2 };
        run.startTime = QTime(8, 0);
        run.endTime = QTime(20, 0);
        const QDate today(2026, 12, 14);
        QCOMPARE(listing::runDays(run), 2);
        QCOMPARE(listing::fixedMinimum(run, today), 3226);
        QString reason;
        QCOMPARE(listing::payProblem(QStringLiteral("fixed"), 1613, run, today, &reason),
                 QStringLiteral("job_pay_unrealistic"));
        QCOMPARE(reason, QStringLiteral("fixedMinRun"));
        QVERIFY(listing::payProblem(QStringLiteral("fixed"), 3226, run, today).isEmpty());
        run.weekdays.clear();
        QCOMPARE(listing::runDays(run), 7);
    }
};

QTEST_GUILESS_MAIN(TestListingQuality)
#include "tst_listing_quality.moc"
