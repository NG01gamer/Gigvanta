#include "services/SeedData.h"

#include "database/Database.h"
#include "utils/PasswordHasher.h"

#include <QDateTime>
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVector>
#include <QtGlobal>

namespace mw::SeedData {

namespace {

struct JobSeed {
    int         employerIndex;    // 0 => employer1, 1 => employer2
    const char* title;
    const char* description;      // will be prefixed with "(Demo) "
    const char* category;
    const char* location;         // "Praha 1" .. "Praha 10"
    const char* paymentType;      // "hourly" | "fixed"
    double      payment;
    const char* duration;
    bool        remote;
    const char* skills;           // comma-separated
};

// 30 jobs across Prague districts, 11 categories, mix hourly/fixed and
// remote/in-person. Descriptions are plain text; the "(Demo) " ribbon prefix
// is applied uniformly at insert time.
constexpr JobSeed kJobs[] = {
    { 0, "Mathematics tutoring for high-schoolers",
         "One-on-one algebra and calculus sessions for secondary-school students preparing for maturita exams.",
         "Tutoring", "Praha 1", "hourly", 350.0, "2 h / session", false, "mathematics,calculus,maturita" },

    { 1, "Dog walking in Letná park",
         "Looking for a reliable person to walk our golden retriever three afternoons per week.",
         "Pet sitting", "Praha 7", "hourly", 200.0, "1 h / walk", false, "dogs,outdoor,reliable" },

    { 0, "Website development for small school",
         "Static marketing site for our new language-school branch — 5 pages, responsive, CMS-free.",
         "Programming", "Praha 2", "fixed", 3500.0, "~2 weeks", true, "html,css,javascript" },

    { 1, "Event assistant for weekend tasting",
         "Help set up tables, pour welcome drinks and tidy up at our Saturday coffee tasting.",
         "Event assistance", "Praha 3", "hourly", 250.0, "6 h shift", false, "hospitality,friendly" },

    { 0, "English tutoring — B2 conversation",
         "Weekly conversation lessons for an intermediate adult learner; native or C2 preferred.",
         "Tutoring", "Praha 4", "hourly", 400.0, "1 h / week", false, "english,b2,conversation" },

    { 1, "Graphic design for seasonal menu",
         "Design a one-page winter menu insert matching our existing café brand.",
         "Graphic design", "Praha 5", "fixed", 1500.0, "3 days", true, "figma,illustrator,print" },

    { 0, "Spanish tutoring for beginners",
         "Group of two colleagues wanting to learn Spanish from scratch; evenings in the city centre.",
         "Tutoring", "Praha 1", "hourly", 380.0, "1.5 h / week", false, "spanish,a1,friendly" },

    { 0, "Python tutoring — data-analysis basics",
         "Help a university student get comfortable with pandas and matplotlib ahead of their thesis.",
         "Tutoring", "Praha 6", "hourly", 450.0, "2 h / week", true, "python,pandas,matplotlib" },

    { 1, "Logo design for new café corner",
         "We are opening a take-away counter and need a simple, warm, hand-drawn style logo.",
         "Graphic design", "Praha 5", "fixed", 2000.0, "1 week", true, "logo,branding,hand-drawn" },

    { 1, "Birthday party photography",
         "Two-hour reportage photos at a child's 10th birthday; delivery as a lightly edited gallery.",
         "Photography", "Praha 8", "fixed", 1800.0, "2 h on-site", false, "photography,events,lightroom" },

    { 1, "Garden cleanup before winter",
         "Rake leaves, trim shrubs and clear the back garden of our café courtyard.",
         "Gardening", "Praha 9", "hourly", 300.0, "4 h", false, "gardening,outdoor,tools-provided" },

    { 0, "Social-media post series — launch week",
         "Five Instagram posts and five stories around our spring course launch. Copy + simple graphics.",
         "Social media management", "Praha 2", "fixed", 2500.0, "1 week", true, "instagram,copywriting,canva" },

    { 1, "Café barista — weekend shifts",
         "Serve coffee, take orders and keep the counter tidy on Saturday and Sunday mornings.",
         "Retail assistance", "Praha 5", "hourly", 180.0, "2 × 6 h", false, "coffee,service,friendly" },

    { 0, "Dog walking — weekday evenings",
         "Our office puppy needs a half-hour walk every weekday around 18:00.",
         "Pet sitting", "Praha 1", "hourly", 200.0, "0.5 h / day", false, "dogs,evenings,reliable" },

    { 1, "Cat sitting over long weekend",
         "Two cats, two visits per day for feeding and playtime while we are away.",
         "Pet sitting", "Praha 10", "hourly", 150.0, "4 days", false, "cats,quiet,trustworthy" },

    { 1, "Moving help — small 2-room flat",
         "Carry boxes and a sofa down three floors and reload a van. Two strong helpers wanted.",
         "Household assistance", "Praha 8", "hourly", 250.0, "4 h", false, "lifting,punctual" },

    { 0, "Flyer handout at university campus",
         "Distribute A5 flyers announcing our free trial lessons to passing students.",
         "Social media management", "Praha 6", "hourly", 220.0, "3 h", false, "outgoing,students" },

    { 1, "Retail restock — shop assistant",
         "Restock shelves and label winter stock in our boutique on Wenceslas Square.",
         "Retail assistance", "Praha 1", "hourly", 200.0, "5 h", false, "retail,organised" },

    { 1, "Event greeter at corporate reception",
         "Welcome guests, check them against a list and point them to the cloakroom.",
         "Event assistance", "Praha 4", "hourly", 280.0, "4 h evening", false, "english,friendly,smart-casual" },

    { 1, "Household cleaning — occasional",
         "Clean our two-bedroom flat every other Saturday — 3 hours, products provided.",
         "Household assistance", "Praha 7", "hourly", 260.0, "3 h / visit", false, "cleaning,reliable" },

    { 0, "Czech tutoring for foreigners",
         "Help a French expat family build everyday Czech; A2 target by spring.",
         "Tutoring", "Praha 3", "hourly", 420.0, "1 h × 2 / week", false, "czech,a1,a2,patient" },

    { 0, "Chess tutoring for a curious 12-year-old",
         "Structured chess lessons; our daughter plays at ~1400 and wants to climb.",
         "Tutoring", "Praha 2", "hourly", 350.0, "1 h / week", false, "chess,fide,coaching" },

    { 0, "Music tutoring — classical piano",
         "Weekly piano lesson for an adult returning after many years; conservatory-trained preferred.",
         "Tutoring", "Praha 1", "hourly", 500.0, "1 h / week", false, "piano,classical,conservatory" },

    { 0, "Guitar tutoring — acoustic beginners",
         "First guitar lessons for a 14-year-old; focus on chords and simple songs.",
         "Tutoring", "Praha 10", "hourly", 500.0, "1 h / week", false, "guitar,acoustic,beginner" },

    { 1, "WordPress website for pastry course",
         "Build a 6-page WordPress site for our new pastry workshops; theme we already own.",
         "Programming", "Praha 5", "fixed", 4500.0, "2 weeks", true, "wordpress,elementor,seo" },

    { 1, "iOS prototype — café loyalty app",
         "SwiftUI prototype of a simple stamp-card app; no backend needed, mock data fine.",
         "Programming", "Praha 2", "fixed", 6000.0, "~3 weeks", true, "swift,swiftui,prototype" },

    { 1, "Food-delivery driver — Saturday",
         "Deliver lunch boxes around Prague 6 on your bike; thermal bag provided.",
         "Freelancing", "Praha 6", "hourly", 220.0, "5 h shift", false, "bike,maps,delivery" },

    { 1, "Dog-sitting over the weekend",
         "Keep our small dog at your place from Friday evening to Sunday evening.",
         "Pet sitting", "Praha 9", "fixed", 1200.0, "weekend", false, "dogs,home-stay,non-smoker" },

    { 0, "Instagram manager — language-school account",
         "Plan and publish 3 posts a week, reply to DMs and keep the content calendar healthy.",
         "Social media management", "Praha 3", "fixed", 3500.0, "monthly retainer", true, "instagram,planning,copywriting" },

    { 1, "Christmas-market helper",
         "Serve mulled wine and pastries at our stall during Advent weekends on Old Town Square.",
         "Event assistance", "Praha 1", "hourly", 260.0, "6 h shift", false, "hospitality,outdoor,christmas" },
};

// Spec filter fields for kJobs, index by index.
constexpr const char* kDurationKinds[] = {
    "hours", "hours", "days", "hours", "ongoing", "days", "ongoing", "ongoing", "days", "hours",
    "hours", "days", "days", "ongoing", "days", "hours", "hours", "hours", "hours", "ongoing",
    "ongoing", "ongoing", "ongoing", "ongoing", "days", "days", "day", "days", "ongoing", "hours",
};
constexpr const char* kExperienceLevels[] = {
    "some", "none", "experienced", "none", "experienced", "some", "some", "some", "some", "some",
    "none", "some", "none", "none", "none", "none", "none", "none", "none", "none",
    "some", "some", "experienced", "some", "some", "experienced", "none", "none", "some", "none",
};
static_assert(sizeof(kDurationKinds) / sizeof(kDurationKinds[0]) == sizeof(kJobs) / sizeof(kJobs[0]));
static_assert(sizeof(kExperienceLevels) / sizeof(kExperienceLevels[0]) == sizeof(kJobs) / sizeof(kJobs[0]));

// Convenience: run a prepared statement, log on failure. Returns the lastInsertId
// (or 0 if the statement had no insert / failed).
qint64 runInsert(QSqlQuery& q, const char* what)
{
    if (!q.exec()) {
        qWarning("SeedData: %s failed: %s", what,
                 qPrintable(q.lastError().text()));
        return 0;
    }
    const QVariant id = q.lastInsertId();
    return id.isValid() ? id.toLongLong() : 0;
}

} // namespace

QList<DemoJobFields> demoJobFields()
{
    QList<DemoJobFields> out;
    for (int i = 0; i < int(sizeof(kJobs) / sizeof(kJobs[0])); ++i) {
        out.append({ QString::fromUtf8(kJobs[i].title), QString::fromLatin1(kDurationKinds[i]),
                     QString::fromLatin1(kExperienceLevels[i]) });
    }
    return out;
}

void populateIfEmpty(AuthService* /*auth*/)
{
    QSqlDatabase conn = Database::db();
    if (!conn.isOpen()) {
        qWarning("SeedData: database is not open; skipping.");
        return;
    }

    // Bail quickly if there is already something in `users`.
    {
        QSqlQuery count = Database::prepared(QStringLiteral("SELECT COUNT(*) FROM users"));
        if (!count.exec() || !count.next()) {
            qWarning("SeedData: could not read users count: %s",
                     qPrintable(count.lastError().text()));
            return;
        }
        if (count.value(0).toInt() > 0) {
            return;
        }
    }

    if (!conn.transaction()) {
        qWarning("SeedData: could not begin transaction: %s",
                 qPrintable(conn.lastError().text()));
        return;
    }

    const qint64 now = Database::now();
    // Every seeded time is set back from now so the story reads in order:
    // accounts exist weeks before anything they did, jobs are posted before
    // anyone applies, a job is completed before it is reviewed. (Everything
    // used to be "now"-ish: "Member since" this month next to posts from two
    // days ago, an application older than its job, a review older than the
    // application it was for.)
    constexpr qint64 kHour = 3600;
    constexpr qint64 kDay = 24 * kHour;

    // --------------------------------------------------------------- users --
    auto insertUser = [&](const QString& email, const QString& fullName,
                          const QString& role, const QString& avatarColor) -> qint64 {
        // Employers joined first, then the students who work for them.
        const qint64 createdAt = now - (role == QLatin1String("employer") ? 60 : 30) * kDay;
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO users (email, full_name, password_hash, role, avatar_color, created_at) "
            "VALUES (:email, :fullName, :hash, :role, :color, :createdAt)"));
        q.bindValue(QStringLiteral(":email"), email);
        q.bindValue(QStringLiteral(":fullName"), fullName);
        // Hash per user so every account gets its own random salt.
        q.bindValue(QStringLiteral(":hash"), PasswordHasher::hash(QStringLiteral("demo1234")));
        q.bindValue(QStringLiteral(":role"), role);
        q.bindValue(QStringLiteral(":color"), avatarColor);
        q.bindValue(QStringLiteral(":createdAt"), createdAt);
        return runInsert(q, "users insert");
    };

    const qint64 worker1Id   = insertUser(QStringLiteral("worker1@demo.cz"),
                                          QString::fromUtf8("Eva Novák"),
                                          QStringLiteral("worker"),
                                          QStringLiteral("#7A8B2E"));
    const qint64 worker2Id   = insertUser(QStringLiteral("worker2@demo.cz"),
                                          QString::fromUtf8("Jakub Horák"),
                                          QStringLiteral("worker"),
                                          QStringLiteral("#6E8C78"));
    const qint64 employer1Id = insertUser(QStringLiteral("employer1@demo.cz"),
                                          QStringLiteral("Prague Language School"),
                                          QStringLiteral("employer"),
                                          QStringLiteral("#B8862E"));
    const qint64 employer2Id = insertUser(QStringLiteral("employer2@demo.cz"),
                                          QString::fromUtf8("Café Novák"),
                                          QStringLiteral("employer"),
                                          QStringLiteral("#B06F4F"));

    if (!worker1Id || !worker2Id || !employer1Id || !employer2Id) {
        conn.rollback();
        qWarning("SeedData: failed to create demo users; rolled back.");
        return;
    }

    // ------------------------------------------------------------ profiles --
    auto insertProfile = [&](qint64 userId, const QString& bio,
                             const QString& skills, const QString& phone,
                             int birthYear) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO profiles (user_id, bio, location, skills, birth_year, phone) "
            "VALUES (:uid, :bio, :loc, :skills, :year, :phone)"));
        q.bindValue(QStringLiteral(":uid"), userId);
        q.bindValue(QStringLiteral(":bio"), bio);
        q.bindValue(QStringLiteral(":loc"), QStringLiteral("Prague"));
        q.bindValue(QStringLiteral(":skills"), skills);
        q.bindValue(QStringLiteral(":year"), birthYear);
        q.bindValue(QStringLiteral(":phone"), phone);
        if (!q.exec()) {
            qWarning("SeedData: profile insert failed: %s",
                     qPrintable(q.lastError().text()));
        }
    };

    insertProfile(worker1Id,
                  QStringLiteral("Maths & English tutor, dog lover, available evenings and weekends."),
                  QStringLiteral("mathematics,english,tutoring,dog-walking"),
                  QStringLiteral("+420 777 111 222"), 2007);
    insertProfile(worker2Id,
                  QStringLiteral("Gymnázium student who codes. Can help with Python, websites and event setup."),
                  QStringLiteral("python,html,css,events,delivery"),
                  QStringLiteral("+420 777 333 444"), 2009);
    insertProfile(employer1Id,
                  QStringLiteral("Independent language school in the centre of Prague — we hire tutors and content helpers for short gigs."),
                  QStringLiteral("languages,education,marketing"),
                  QStringLiteral("+420 221 000 100"), 1988);
    insertProfile(employer2Id,
                  QStringLiteral("Neighbourhood café in Smichov. We post short shifts, errands and creative gigs around the shop."),
                  QStringLiteral("hospitality,events,photography"),
                  QStringLiteral("+420 221 000 200"), 1985);

    // ---------------------------------------------------------------- jobs --
    // Newest first, six hours apart; the newest went up a few hours ago, so
    // there is time for the application and messages about it.
    auto jobCreatedAt = [&](int i) { return now - 4 * kHour - qint64(i) * 6 * kHour; };

    // Employer-set minimum ages: alcohol and late-evening work is 18+,
    // heavier physical or customer-facing shifts 16+, everything else 15+.
    auto minAgeFor = [](const char* title) {
        const QString t = QString::fromUtf8(title).toLower();
        if (t.contains(QLatin1String("tasting")) || t.contains(QLatin1String("christmas"))
            || t.contains(QLatin1String("corporate reception")))
            return 18;
        if (t.contains(QLatin1String("barista")) || t.contains(QLatin1String("moving")))
            return 16;
        return 15;
    };
    QVector<qint64> jobIds;
    jobIds.reserve(int(sizeof(kJobs) / sizeof(kJobs[0])));

    for (int i = 0; i < int(sizeof(kJobs) / sizeof(kJobs[0])); ++i) {
        const JobSeed& j = kJobs[i];
        const qint64 employerId = (j.employerIndex == 0) ? employer1Id : employer2Id;
        const qint64 createdAt  = jobCreatedAt(i);

        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO jobs (employer_id, title, description, category, location, "
            "                  payment_type, payment, duration, remote, skills, status, min_age, "
            "                  duration_kind, experience_level, created_at) "
            "VALUES (:emp, :title, :desc, :cat, :loc, :ptype, :pay, :dur, :remote, :skills, 'open', :minAge, "
            "        :durKind, :exp, :createdAt)"));
        q.bindValue(QStringLiteral(":emp"),       employerId);
        q.bindValue(QStringLiteral(":title"),     QString::fromUtf8(j.title));
        q.bindValue(QStringLiteral(":desc"),
                    QStringLiteral("(Demo) ") + QString::fromUtf8(j.description));
        q.bindValue(QStringLiteral(":cat"),       QString::fromUtf8(j.category));
        q.bindValue(QStringLiteral(":loc"),       QString::fromUtf8(j.location));
        q.bindValue(QStringLiteral(":ptype"),     QString::fromUtf8(j.paymentType));
        q.bindValue(QStringLiteral(":pay"),       j.payment);
        q.bindValue(QStringLiteral(":dur"),       QString::fromUtf8(j.duration));
        q.bindValue(QStringLiteral(":remote"),    j.remote ? 1 : 0);
        q.bindValue(QStringLiteral(":skills"),    QString::fromUtf8(j.skills));
        q.bindValue(QStringLiteral(":minAge"),    minAgeFor(j.title));
        q.bindValue(QStringLiteral(":durKind"),   QString::fromLatin1(kDurationKinds[i]));
        q.bindValue(QStringLiteral(":exp"),       QString::fromLatin1(kExperienceLevels[i]));
        q.bindValue(QStringLiteral(":createdAt"), createdAt);
        const qint64 id = runInsert(q, "jobs insert");
        if (!id) {
            conn.rollback();
            qWarning("SeedData: aborted during jobs seeding; rolled back.");
            return;
        }
        jobIds.push_back(id);
    }

    // -------------------------------------------------------- applications --
    struct AppSeed {
        qint64      workerId;
        int         jobIndex;   // index into kJobs / jobIds
        const char* status;
        const char* cover;
        double      hours;      // hours worked on a completed hourly job
        int         appliedMinsAgo;  // after the job went up (jobCreatedAt)
        int         updatedMinsAgo;  // accepted / completed; = applied if pending
    };
    // The times line up with the messages and notifications below: Eva
    // applied for the maths tutoring before the school wrote to her and was
    // accepted an hour ago; completed jobs were finished a few hours ago,
    // before their reviews. Their earnings are dated then too, so Home's
    // "earned this month" shows them except in the first hours of a month.
    const AppSeed apps[] = {
        { worker1Id, 0,  "accepted",
          "I have been tutoring maturita students for two years and would love to help.",
          0, 210, 60 },
        { worker1Id, 4,  "pending",
          "C1 English speaker, happy to meet for a trial lesson this week.",
          0, 30, 30 },
        { worker1Id, 13, "completed",
          "I live nearby and can be reliably at 18:00 every weekday.",
          10, 80 * 60, 7 * 60 },
        { worker1Id, 22, "in_progress",
          "Conservatory piano graduate — would be a pleasure to help.",
          0, 130 * 60, 100 * 60 },
        { worker2Id, 2,  "accepted",
          "I build small marketing sites regularly, can share a portfolio.",
          0, 15 * 60, 120 },
        { worker2Id, 7,  "pending",
          "I used pandas and matplotlib for my bachelor thesis last year.",
          0, 40 * 60, 40 * 60 },
        { worker2Id, 15, "completed",
          "Strong and punctual, done several moves for friends.",
          4, 90 * 60, 8 * 60 },
        { worker2Id, 26, "pending",
          "Have a bike and know Prague 6 very well.",
          0, 150 * 60, 150 * 60 },
    };

    for (const AppSeed& a : apps) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO applications (job_id, worker_id, cover_message, status, hours, created_at, updated_at) "
            "VALUES (:job, :worker, :cover, :status, :hours, :createdAt, :updatedAt)"));
        q.bindValue(QStringLiteral(":job"),       jobIds.at(a.jobIndex));
        q.bindValue(QStringLiteral(":worker"),    a.workerId);
        q.bindValue(QStringLiteral(":cover"),     QString::fromUtf8(a.cover));
        q.bindValue(QStringLiteral(":status"),    QString::fromUtf8(a.status));
        const bool paidByHour = a.hours > 0 && qstrcmp(kJobs[a.jobIndex].paymentType, "hourly") == 0;
        q.bindValue(QStringLiteral(":hours"),     paidByHour ? QVariant(a.hours) : QVariant());
        q.bindValue(QStringLiteral(":createdAt"), now - qint64(a.appliedMinsAgo) * 60);
        q.bindValue(QStringLiteral(":updatedAt"), now - qint64(a.updatedMinsAgo) * 60);
        if (!q.exec()) {
            qWarning("SeedData: application insert failed: %s",
                     qPrintable(q.lastError().text()));
            conn.rollback();
            return;
        }
        // Completed demo jobs come with their (demo) earnings.
        if (qstrcmp(a.status, "completed") == 0) {
            QSqlQuery tx = Database::prepared(QStringLiteral(
                "INSERT INTO transactions (application_id, amount, completed_at) "
                "VALUES (:app, :amount, :at)"));
            tx.bindValue(QStringLiteral(":app"),    q.lastInsertId());
            // An hourly job is paid for the hours worked (as the app records it).
            tx.bindValue(QStringLiteral(":amount"), kJobs[a.jobIndex].payment * (paidByHour ? a.hours : 1.0));
            tx.bindValue(QStringLiteral(":at"),     now - qint64(a.updatedMinsAgo) * 60);
            runInsert(tx, "transactions insert");
        }
    }

    // -------------------------------------------------------- conversations --
    auto insertConversation = [&](qint64 userA, qint64 userB, qint64 jobId,
                                  qint64 lastAt) -> qint64 {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO conversations (user_a, user_b, job_id, last_message_at) "
            "VALUES (:ua, :ub, :job, :lastAt)"));
        q.bindValue(QStringLiteral(":ua"),     userA);
        q.bindValue(QStringLiteral(":ub"),     userB);
        q.bindValue(QStringLiteral(":job"),    jobId > 0 ? QVariant(jobId) : QVariant());
        q.bindValue(QStringLiteral(":lastAt"), lastAt);
        return runInsert(q, "conversations insert");
    };

    auto insertMessage = [&](qint64 conversationId, qint64 senderId,
                             const QString& body, qint64 createdAt, bool read) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO messages (conversation_id, sender_id, body, read, created_at) "
            "VALUES (:conv, :sender, :body, :read, :createdAt)"));
        q.bindValue(QStringLiteral(":conv"),      conversationId);
        q.bindValue(QStringLiteral(":sender"),    senderId);
        q.bindValue(QStringLiteral(":body"),      body);
        q.bindValue(QStringLiteral(":read"),      read ? 1 : 0);
        q.bindValue(QStringLiteral(":createdAt"), createdAt);
        if (!q.exec()) {
            qWarning("SeedData: message insert failed: %s",
                     qPrintable(q.lastError().text()));
        }
    };

    // worker1 <-> employer1 (around the maths tutoring job, kJobs[0]).
    {
        const qint64 base = now - 2 * 3600;
        const qint64 convId = insertConversation(worker1Id, employer1Id, jobIds.at(0), base + 4 * 60);
        if (convId > 0) {
            insertMessage(convId, employer1Id,
                          QStringLiteral("Hi Eva! Thanks for applying — are you free Thursday at 17:00?"),
                          base, true);
            insertMessage(convId, worker1Id,
                          QStringLiteral("Hi! Thursday 17:00 works perfectly. Where should we meet?"),
                          base + 60, true);
            insertMessage(convId, employer1Id,
                          QStringLiteral("Our Vinohrady branch, Francouzská 22. See you then!"),
                          base + 2 * 60, true);
            insertMessage(convId, worker1Id,
                          QStringLiteral("Great, see you Thursday!"),
                          base + 4 * 60, true);
        }
    }

    // worker1 <-> employer2 (around Café Novák's dog walking job, kJobs[1]).
    // Its id is what employer2's "New message" notification opens.
    qint64 dogWalkConversationId = 0;
    qint64 dogWalkLastFromEvaAt = 0;   // when Café Novák's "New message" arrived
    {
        const qint64 base = now - 90 * 60;
        const qint64 convId = insertConversation(worker1Id, employer2Id, jobIds.at(1), base + 6 * 60);
        dogWalkConversationId = convId;
        if (convId > 0) {
            insertMessage(convId, worker1Id,
                          QStringLiteral("Hello! I saw your dog-walking post and would love to help."),
                          base, true);
            insertMessage(convId, employer2Id,
                          QStringLiteral("Wonderful — do you have time on Monday, Wednesday and Friday afternoons?"),
                          base + 2 * 60, true);
            insertMessage(convId, worker1Id,
                          QStringLiteral("Yes, 16:00 on those days would be ideal for me."),
                          base + 4 * 60, true);
            dogWalkLastFromEvaAt = base + 4 * 60;
            insertMessage(convId, employer2Id,
                          QStringLiteral("Perfect, let's meet at the Letná park entrance on Monday."),
                          base + 6 * 60, false);
        }
    }

    // ------------------------------------------------------------- reviews --
    struct ReviewSeed {
        qint64      jobIndex;
        qint64      reviewerId;
        qint64      targetId;
        int         rating;
        const char* comment;
    };
    const ReviewSeed reviews[] = {
        // Only for completed jobs, as the app allows (the maths tutoring,
        // kJobs[0], is still under way).
        { 13, worker1Id,   employer1Id, 5,
          "Clear instructions and a very friendly puppy. A pleasure to walk her." },
        { 13, employer1Id, worker1Id, 5,
          "Always on time and the puppy adores Eva." },
        { 15, employer2Id, worker2Id, 4,
          "Strong, fast and careful with the furniture. Would hire again." },
    };

    for (const ReviewSeed& r : reviews) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO reviews (job_id, reviewer_id, target_id, rating, comment, created_at) "
            "VALUES (:job, :rev, :target, :rating, :comment, :createdAt)"));
        q.bindValue(QStringLiteral(":job"),       jobIds.at(int(r.jobIndex)));
        q.bindValue(QStringLiteral(":rev"),       r.reviewerId);
        q.bindValue(QStringLiteral(":target"),    r.targetId);
        q.bindValue(QStringLiteral(":rating"),    r.rating);
        q.bindValue(QStringLiteral(":comment"),   QStringLiteral("(Demo) ") + QString::fromUtf8(r.comment));
        // Both completed jobs were finished before this (7 and 8 h ago).
        q.bindValue(QStringLiteral(":createdAt"), now - 6 * kHour);
        if (!q.exec()) {
            qWarning("SeedData: review insert failed: %s",
                     qPrintable(q.lastError().text()));
        }
    }

    // ------------------------------------------------------- notifications --
    struct NotifSeed {
        qint64      userId;
        const char* kind;
        const char* title;
        const char* body;
        qint64      linkJobIndex;  // -1 for none; ignored for "message"
        bool        read;
        qint64      offsetSecs;    // ignored for "message": sent with the message
        qint64      actorId = 0;   // who it is from, for "new_application"
    };
    const NotifSeed notifs[] = {
        { worker1Id, "welcome",
          "Your demo account is set up",
          "Eva's profile, applications, messages and saved jobs are sample data that stays on this computer.",
          -1, false, 300 },
        { worker1Id, "application_status",
          "Application accepted",
          "Prague Language School accepted your application for the maths tutoring.",
          0, true, 3600 },
        { worker2Id, "application_status",
          "Application accepted",
          "Prague Language School accepted your application for the school website.",
          2, true, 7200 },
        { employer1Id, "new_application",
          "New application",
          "Eva Novák applied to your English tutoring — B2 conversation post.",
          4, true, 1800, worker1Id },
        // Read: Café Novák has read Eva's message and replied to it, so
        // the bell agrees with Messages (nothing unread there).
        { employer2Id, "message",
          "New message",
          "Eva Novák sent you a message about dog walking.",
          1, true, 0 },
    };

    for (const NotifSeed& n : notifs) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO notifications (user_id, kind, title, body, link_id, actor_id, read, created_at) "
            "VALUES (:uid, :kind, :title, :body, :linkId, :actorId, :read, :createdAt)"));
        q.bindValue(QStringLiteral(":uid"),       n.userId);
        q.bindValue(QStringLiteral(":kind"),      QString::fromUtf8(n.kind));
        q.bindValue(QStringLiteral(":title"),     QString::fromUtf8(n.title));
        q.bindValue(QStringLiteral(":body"),      QString::fromUtf8(n.body));
        // "message" notifications open a conversation, the others a job.
        qint64 linkId = n.linkJobIndex >= 0 ? jobIds.at(int(n.linkJobIndex)) : 0;
        if (qstrcmp(n.kind, "message") == 0) linkId = dogWalkConversationId > 0 ? dogWalkConversationId : 0;
        q.bindValue(QStringLiteral(":linkId"),    linkId);
        q.bindValue(QStringLiteral(":actorId"),   n.actorId > 0 ? QVariant(n.actorId) : QVariant());
        q.bindValue(QStringLiteral(":read"),      n.read ? 1 : 0);
        // A "New message" notice comes with Eva's last message, before
        // Café Novák replied to it.
        const qint64 createdAt = qstrcmp(n.kind, "message") == 0 && dogWalkLastFromEvaAt > 0
                                     ? dogWalkLastFromEvaAt : now - n.offsetSecs;
        q.bindValue(QStringLiteral(":createdAt"), createdAt);
        if (!q.exec()) {
            qWarning("SeedData: notification insert failed: %s",
                     qPrintable(q.lastError().text()));
        }
    }

    // ---------------------------------------------------------- saved jobs --
    // Give worker1 two saved jobs so the SavedJobs page has content on first run.
    {
        // Saved an hour after the job went up.
        auto insertSaved = [&](qint64 userId, int jobIndex) {
            const qint64 jobId = jobIds.at(jobIndex);
            const qint64 savedAt = jobCreatedAt(jobIndex) + kHour;
            QSqlQuery q = Database::prepared(QStringLiteral(
                "INSERT INTO saved_jobs (user_id, job_id, saved_at) "
                "VALUES (:uid, :jid, :savedAt)"));
            q.bindValue(QStringLiteral(":uid"),     userId);
            q.bindValue(QStringLiteral(":jid"),     jobId);
            q.bindValue(QStringLiteral(":savedAt"), savedAt);
            if (!q.exec()) {
                qWarning("SeedData: saved_jobs insert failed: %s",
                         qPrintable(q.lastError().text()));
            }
        };
        insertSaved(worker1Id, 2);
        insertSaved(worker1Id, 9);
    }

    // --------------------------------------------------------- community --
    // A few demo posts so the Community page has something to show.
    struct PostSeed { qint64 author; const char* body; int hoursAgo; };
    const PostSeed posts[] = {
        { employer2Id, "(Demo) We're opening a second café in Karlín next month and will need weekend help. "
                       "If you liked working with us, keep an eye on Find Work!", 3 },
        { worker1Id,   "(Demo) Just finished my third maths tutoring session for maturita prep. "
                       "Tip for new tutors: ask for last year's exam papers, they make planning so much easier.", 7 },
        { employer1Id, "(Demo) Thank you to everyone who applied for our conversation-tutor role. "
                       "We read every message and will reply by Friday.", 20 },
        { worker2Id,   "(Demo) Anyone know a good place in Prague to practise for a barista job? "
                       "I've got my first café shift on Saturday.", 30 },
        // One of her evening dog walks (kJobs[13]), finished 7 h ago.
        { worker1Id,   "(Demo) Walked a very happy puppy after school today. "
                       "Best job I've had this month.", 52 },
    };
    QVector<qint64> postIds;
    for (const PostSeed& p : posts) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO posts(author_id, body, created_at) VALUES(:a, :b, :t)"));
        q.bindValue(QStringLiteral(":a"), p.author);
        q.bindValue(QStringLiteral(":b"), QString::fromUtf8(p.body));
        q.bindValue(QStringLiteral(":t"), now - qint64(p.hoursAgo) * 3600);
        postIds.push_back(runInsert(q, "posts insert"));
    }
    auto like = [&](int post, qint64 user) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO post_likes(post_id, user_id, created_at) VALUES(:p, :u, :t)"));
        q.bindValue(QStringLiteral(":p"), postIds.at(post));
        q.bindValue(QStringLiteral(":u"), user);
        q.bindValue(QStringLiteral(":t"), now);
        q.exec();
    };
    auto comment = [&](int post, qint64 user, const char* body, int hoursAgo) {
        QSqlQuery q = Database::prepared(QStringLiteral(
            "INSERT INTO post_comments(post_id, author_id, body, created_at) VALUES(:p, :u, :b, :t)"));
        q.bindValue(QStringLiteral(":p"), postIds.at(post));
        q.bindValue(QStringLiteral(":u"), user);
        q.bindValue(QStringLiteral(":b"), QString::fromUtf8(body));
        q.bindValue(QStringLiteral(":t"), now - qint64(hoursAgo) * 3600);
        q.exec();
    };
    like(0, worker1Id); like(0, worker2Id); like(1, employer1Id); like(1, worker2Id);
    like(3, employer2Id); like(4, employer2Id); like(4, worker2Id);
    comment(0, worker2Id, "(Demo) Count me in for weekends!", 2);
    comment(3, employer2Id, "(Demo) Come by our café on Friday afternoon and we'll show you the machine.", 26);
    comment(3, worker1Id, "(Demo) Good luck! Remember to tamp evenly :)", 25);

    if (!conn.commit()) {
        qWarning("SeedData: commit failed: %s",
                 qPrintable(conn.lastError().text()));
        conn.rollback();
        return;
    }
}

} // namespace mw::SeedData
