#include "core/Session.h"

#include "database/Database.h"

#include <QSqlQuery>
#include <QStringList>

namespace mw {

Session::Session(QObject* parent)
    : QObject(parent)
{
}

void Session::setCurrentUser(int id, const QString& name, const QString& email, const QString& role)
{
    m_id    = id;
    m_name  = name;
    m_email = email;
    m_role  = role;
    emit changed();
}

void Session::clear()
{
    m_id = 0;
    m_name.clear();
    m_email.clear();
    m_role.clear();
    emit changed();
}

bool Session::demoAccount() const
{
    return loggedIn() && isDemoEmail(m_email)
           && Database::instance().fileName() == QLatin1String(Database::kDemoFile);
}

QString Session::currentUserAvatarColor() const
{
    if (m_id <= 0) return QString();
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT avatar_color FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), m_id);
    return q.exec() && q.next() ? q.value(0).toString() : QString();
}

bool Session::isDemoEmail(const QString& email)
{
    static const QStringList demos = {
        QStringLiteral("worker1@demo.cz"), QStringLiteral("worker2@demo.cz"),
        QStringLiteral("employer1@demo.cz"), QStringLiteral("employer2@demo.cz"),
    };
    return demos.contains(email.trimmed().toLower());
}

} // namespace mw
