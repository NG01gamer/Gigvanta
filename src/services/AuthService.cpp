#include "services/AuthService.h"

#include "core/AppContext.h"
#include "core/Session.h"
#include "core/Settings.h"
#include "database/Database.h"
#include "services/NotificationsService.h"
#include "services/SafetyService.h"
#include "utils/Formatting.h"
#include "utils/PasswordHasher.h"

#include <QDateTime>
#include <QRegularExpression>
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>
#include <QVariant>
#include <QtGlobal>

namespace mw {

namespace {
bool isPlausibleEmail(const QString& email)
{
    const int at = email.indexOf(QLatin1Char('@'));
    return at > 0 && at < email.size() - 1;
}

bool isAllowedRole(const QString& role)
{
    return role == QLatin1String("worker") || role == QLatin1String("employer");
}
} // namespace

AuthService::AuthService(Session* session, QObject* parent)
    : QObject(parent)
    , m_session(session)
{
}

void AuthService::registerUser(const QString& fullName, const QString& email,
                               const QString& password, const QString& role,
                               int birthYear)
{
    const QString trimmedName  = fullName.trimmed();
    const QString trimmedEmail = email.trimmed().toLower();

    if (trimmedName.size() < 2) {
        emit registerFailed(QStringLiteral("Please enter your full name."));
        return;
    }
    if (trimmedName.size() > 80) {
        emit registerFailed(QStringLiteral("Your name should be at most 80 characters."));
        return;
    }
    if (!isPlausibleEmail(trimmedEmail)) {
        emit registerFailed(QStringLiteral("Please enter a valid email address."));
        return;
    }
    if (password.size() < 8) {
        emit registerFailed(QStringLiteral("Password must be at least 8 characters."));
        return;
    }
    if (!isAllowedRole(role)) {
        emit registerFailed(QStringLiteral("Please choose a role."));
        return;
    }
    const int thisYear = SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());   // as the server counts
    if (role == QLatin1String("worker")) {
        if (birthYear < thisYear - 100 || birthYear > thisYear) {
            emit registerFailed(QStringLiteral("Please enter your year of birth."));
            return;
        }
        const int minAge = AppContext::instance()->settings()->minAgeAllowed();
        if (thisYear - birthYear - 1 < minAge) {   // year only: assume the birthday hasn't passed
            emit registerFailed(QStringLiteral("You need to be at least %1 to join Gigvanta as a worker.").arg(minAge));
            return;
        }
    } else if (birthYear != 0 && (birthYear < thisYear - 100 || birthYear > thisYear)) {
        birthYear = 0;
    } else if (birthYear != 0 && thisYear - birthYear - 1 < 18) {
        // Employers are 18 or over (Czech law); Create account asks for the year.
        emit registerFailed(QStringLiteral("Employers on Gigvanta must be 18 or over."));
        return;
    }

    QSqlDatabase db = Database::db();

    // Uniqueness check.
    {
        QSqlQuery q(db);
        q.prepare(QStringLiteral("SELECT id FROM users WHERE email = ? LIMIT 1"));
        q.bindValue(0, trimmedEmail);
        if (!q.exec()) {
            qWarning("AuthService: email lookup failed: %s",
                     qUtf8Printable(q.lastError().text()));
            emit registerFailed(QStringLiteral("Could not reach the local database."));
            return;
        }
        if (q.next()) {
            emit registerFailed(QStringLiteral("An account with that email already exists."));
            return;
        }
    }

    const QString pwHash      = PasswordHasher::hash(password);
    const QString avatarColor = fmt::stableColor(trimmedName);
    const qint64  now         = QDateTime::currentSecsSinceEpoch();

    const bool inTx = db.transaction();

    QSqlQuery insUser(db);
    insUser.prepare(QStringLiteral(
        "INSERT INTO users(email, full_name, password_hash, role, avatar_color, created_at) "
        "VALUES(?, ?, ?, ?, ?, ?)"));
    insUser.bindValue(0, trimmedEmail);
    insUser.bindValue(1, trimmedName);
    insUser.bindValue(2, pwHash);
    insUser.bindValue(3, role);
    insUser.bindValue(4, avatarColor);
    insUser.bindValue(5, now);

    if (!insUser.exec()) {
        qWarning("AuthService: user insert failed: %s",
                 qUtf8Printable(insUser.lastError().text()));
        if (inTx) db.rollback();
        emit registerFailed(QStringLiteral("Could not create the account."));
        return;
    }

    const int newId = insUser.lastInsertId().toInt();

    QSqlQuery insProfile(db);
    insProfile.prepare(QStringLiteral(
        "INSERT INTO profiles(user_id, bio, location, phone, skills, birth_year) "
        "VALUES(?, '', 'Prague', '', '', ?)"));
    insProfile.bindValue(0, newId);
    insProfile.bindValue(1, birthYear > 0 ? QVariant(birthYear) : QVariant());

    if (!insProfile.exec()) {
        qWarning("AuthService: profile insert failed: %s",
                 qUtf8Printable(insProfile.lastError().text()));
        if (inTx) db.rollback();
        emit registerFailed(QStringLiteral("Could not create the account profile."));
        return;
    }

    if (inTx && !db.commit()) {
        qWarning("AuthService: commit failed: %s",
                 qUtf8Printable(db.lastError().text()));
        db.rollback();
        emit registerFailed(QStringLiteral("Could not save the account."));
        return;
    }

    if (m_session)
        m_session->setCurrentUser(newId, trimmedName, trimmedEmail, role);

    emit registerSucceeded(newId);
}

bool AuthService::checkPassword(const QString& email, const QString& password, int* id, QString* fullName,
                                QString* role) const
{
    QSqlQuery q(Database::db());
    q.prepare(QStringLiteral(
        "SELECT id, full_name, password_hash, role FROM users WHERE email = ? LIMIT 1"));
    q.bindValue(0, email);
    if (!q.exec()) {
        qWarning("AuthService: login query failed: %s",
                 qUtf8Printable(q.lastError().text()));
        return false;
    }
    if (!q.next() || !PasswordHasher::verify(password, q.value(2).toString())) return false;
    *id = q.value(0).toInt();
    *fullName = q.value(1).toString();
    *role = q.value(3).toString();
    return true;
}

void AuthService::login(const QString& email, const QString& password)
{
    const QString trimmedEmail = email.trimmed().toLower();
    int id = 0;
    QString fullName, role;
    if (!isPlausibleEmail(trimmedEmail) || password.isEmpty()
        || !checkPassword(trimmedEmail, password, &id, &fullName, &role)) {
        emit loginFailed(QStringLiteral("Invalid email or password"));
        return;
    }

    if (m_session)
        m_session->setCurrentUser(id, fullName, trimmedEmail, role);
    emit loginSucceeded(id);
}

bool AuthService::loginLocalAccount(const QString& email, const QString& password)
{
    const QString trimmedEmail = email.trimmed().toLower();
    if (!isPlausibleEmail(trimmedEmail) || password.isEmpty()) return false;
    // The demo accounts are opened with loginAsDemo, from their own buttons.
    if (Session::isDemoEmail(trimmedEmail)) return false;
    // Such accounts live in the offline database, never in an online copy.
    if (Database::instance().fileName() != QLatin1String(Database::kDemoFile))
        AppContext::instance()->online()->leaveOnlineMode();
    int id = 0;
    QString fullName, role;
    if (!checkPassword(trimmedEmail, password, &id, &fullName, &role)) return false;
    if (m_session)
        m_session->setCurrentUser(id, fullName, trimmedEmail, role);
    emit loginSucceeded(id);
    return true;
}

void AuthService::logout()
{
    // Online accounts sign out of the server too (and return to demo data).
    OnlineService* online = AppContext::instance()->online();
    if (online && online->active())
        online->signOut();
    else if (m_session)
        m_session->clear();
    emit loggedOut();
}

void AuthService::loginAsDemo(const QString& demoKey)
{
    // Demo accounts live in the offline database, never in an online copy.
    AppContext::instance()->online()->leaveOnlineMode();
    QString email;
    if (demoKey == QLatin1String("worker1"))        email = QStringLiteral("worker1@demo.cz");
    else if (demoKey == QLatin1String("worker2"))   email = QStringLiteral("worker2@demo.cz");
    else if (demoKey == QLatin1String("employer1")) email = QStringLiteral("employer1@demo.cz");
    else if (demoKey == QLatin1String("employer2")) email = QStringLiteral("employer2@demo.cz");
    else {
        emit loginFailed(QStringLiteral("Unknown demo account"));
        return;
    }
    login(email, QStringLiteral("demo1234"));
}

QVariantList AuthService::demoAccounts() const
{
    struct Demo { const char* key; const char* email; const char* name; const char* role; };
    static const Demo demos[] = {
        { "worker1",   "worker1@demo.cz",   "Eva Novák",              "worker" },
        { "worker2",   "worker2@demo.cz",   "Jakub Horák",            "worker" },
        { "employer1", "employer1@demo.cz", "Prague Language School", "employer" },
        { "employer2", "employer2@demo.cz", "Café Novák",             "employer" },
    };
    // Demo accounts live in the offline database; while an online account's
    // copy is open their seeded names stand in.
    const bool offline = Database::instance().fileName() == QLatin1String(Database::kDemoFile);
    QVariantList out;
    for (const Demo& d : demos) {
        QString name = QString::fromUtf8(d.name);
        if (offline) {
            QSqlQuery q = Database::prepared(QStringLiteral("SELECT full_name FROM users WHERE email = :e"));
            q.bindValue(QStringLiteral(":e"), QString::fromLatin1(d.email));
            if (q.exec() && q.next() && !q.value(0).toString().trimmed().isEmpty()) name = q.value(0).toString();
        }
        out.append(QVariantMap{ { QStringLiteral("key"), QString::fromLatin1(d.key) },
                                { QStringLiteral("email"), QString::fromLatin1(d.email) },
                                { QStringLiteral("name"), name },
                                { QStringLiteral("role"), QString::fromLatin1(d.role) } });
    }
    return out;
}

QVariantMap AuthService::profile() const
{
    QVariantMap out;
    if (!m_session || !m_session->loggedIn()) return out;
    QSqlQuery q = Database::prepared(QStringLiteral(
        "SELECT u.full_name, u.email, u.role, u.created_at, "
        "       COALESCE(p.bio, ''), COALESCE(p.skills, ''), COALESCE(p.location, ''), "
        "       COALESCE(p.phone, ''), COALESCE(p.birth_year, 0), COALESCE(p.experience, '') "
        "FROM users u LEFT JOIN profiles p ON p.user_id = u.id WHERE u.id = :id"));
    q.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    if (!q.exec() || !q.next()) {
        qWarning("AuthService::profile: %s", qUtf8Printable(q.lastError().text()));
        return out;
    }
    out.insert(QStringLiteral("fullName"),    q.value(0).toString());
    out.insert(QStringLiteral("email"),       q.value(1).toString());
    out.insert(QStringLiteral("role"),        q.value(2).toString());
    out.insert(QStringLiteral("memberSince"), QDateTime::fromSecsSinceEpoch(q.value(3).toLongLong())
                                                  .toString(QStringLiteral("MMMM yyyy")));
    out.insert(QStringLiteral("bio"),         q.value(4).toString());
    out.insert(QStringLiteral("skills"),      q.value(5).toString());
    out.insert(QStringLiteral("location"),    q.value(6).toString());
    out.insert(QStringLiteral("phone"),       q.value(7).toString());
    out.insert(QStringLiteral("birthYear"),   q.value(8).toInt());
    out.insert(QStringLiteral("experience"),  q.value(9).toString());
    return out;
}

QStringList AuthService::distinctSkills(const QString& text) const
{
    QStringList out;
    for (const QString& s : text.split(QLatin1Char(','), Qt::SkipEmptyParts)) {
        const QString t = s.trimmed();
        if (!t.isEmpty() && !out.contains(t, Qt::CaseInsensitive)) out << t;
    }
    return out;
}

bool AuthService::updateProfile(const QVariantMap& fields)
{
    if (!m_session || !m_session->loggedIn()) {
        emit profileFailed(QStringLiteral("Sign in to edit your profile."));
        return false;
    }
    const QVariantMap current = profile();
    auto pick = [&](const char* key) {
        const QString k = QString::fromLatin1(key);
        return (fields.contains(k) ? fields.value(k) : current.value(k)).toString().trimmed();
    };
    const QString fullName = pick("fullName");
    const QString bio      = pick("bio");
    const QString location = pick("location");
    const QString phone    = pick("phone");
    const QString experience = pick("experience");
    const QStringList skillList = distinctSkills(pick("skills"));

    if (fullName.size() < 2 || fullName.size() > 80) {
        emit profileFailed(QStringLiteral("Your name should be between 2 and 80 characters."));
        return false;
    }
    if (bio.size() > kMaxBioLength) {
        emit profileFailed(QStringLiteral("Keep your bio under %1 characters.").arg(kMaxBioLength));
        return false;
    }
    if (experience.size() > kMaxExperienceLength) {
        emit profileFailed(QStringLiteral("Keep your experience under %1 characters.").arg(kMaxExperienceLength));
        return false;
    }
    if (skillList.size() > 15) {
        emit profileFailed(QStringLiteral("List at most 15 skills."));
        return false;
    }
    for (const QString& skill : std::as_const(skillList)) {
        if (skill.size() > kMaxSkillLength) {
            emit profileFailed(QStringLiteral("Keep each skill to %1 characters or fewer.").arg(kMaxSkillLength));
            return false;
        }
    }
    if (location.size() > kMaxLocationLength) {
        emit profileFailed(QStringLiteral("Keep your location to %1 characters or fewer.").arg(kMaxLocationLength));
        return false;
    }
    static const QRegularExpression phoneRx(QStringLiteral("^[+0-9 ()-]{0,20}$"));
    if (!phoneRx.match(phone).hasMatch()) {
        emit profileFailed(QStringLiteral("Phone numbers can contain only digits, spaces, +, - and brackets."));
        return false;
    }

    // A limited account's name is shown live in the chats of people under 18
    // it wrote to: it can't change it until the limit is lifted (server:
    // private.private_details_name_lock, 20261227000000_safety_highs.sql).
    if (fullName != current.value(QStringLiteral("fullName")).toString().trimmed()
        && SafetyService::accountReporters(m_session->currentUserId()) >= SafetyService::kRestrictReports) {
        emit profileFailed(SafetyService::refusalText(QStringLiteral("name_locked")));
        return false;
    }
    const QString oldShownName = SafetyService::displayNameFor(m_session->currentUserId());
    QSqlDatabase db = Database::db();
    db.transaction();
    QSqlQuery u = Database::prepared(QStringLiteral("UPDATE users SET full_name=:n WHERE id=:id"));
    u.bindValue(QStringLiteral(":n"), fullName);
    u.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    // INSERT OR IGNORE covers accounts created before a profile row existed.
    QSqlQuery ensure = Database::prepared(QStringLiteral(
        "INSERT OR IGNORE INTO profiles(user_id) VALUES(:id)"));
    ensure.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    QSqlQuery p = Database::prepared(QStringLiteral(
        "UPDATE profiles SET bio=:bio, skills=:skills, location=:loc, phone=:phone, experience=:exp "
        "WHERE user_id=:id"));
    p.bindValue(QStringLiteral(":bio"), bio);
    p.bindValue(QStringLiteral(":skills"), skillList.join(QLatin1Char(',')));
    p.bindValue(QStringLiteral(":loc"), location);
    p.bindValue(QStringLiteral(":phone"), phone);
    p.bindValue(QStringLiteral(":exp"), experience);
    p.bindValue(QStringLiteral(":id"), m_session->currentUserId());
    if (!u.exec() || !ensure.exec() || !p.exec() || !db.commit()) {
        db.rollback();
        qWarning("AuthService::updateProfile failed: %s / %s",
                 qUtf8Printable(u.lastError().text()), qUtf8Printable(p.lastError().text()));
        emit profileFailed(QStringLiteral("Couldn't save your profile. Please try again."));
        return false;
    }
    if (fullName != m_session->currentUserName()) {
        m_session->setCurrentUser(m_session->currentUserId(), fullName,
                                  m_session->currentUserEmail(), m_session->currentUserRole());
        // What others were told about this person names them as they are now.
        if (auto* notif = AppContext::instance()->notifications())
            notif->renameActor(m_session->currentUserId(), oldShownName,
                               SafetyService::displayNameFor(m_session->currentUserId()));
    }
    emit profileUpdated();
    return true;
}

} // namespace mw
