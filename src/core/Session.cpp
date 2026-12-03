#include "core/Session.h"

#include "database/Database.h"

#include <QSqlQuery>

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

QString Session::currentUserAvatarColor() const
{
    if (m_id <= 0) return QString();
    QSqlQuery q = Database::prepared(QStringLiteral("SELECT avatar_color FROM users WHERE id = :id"));
    q.bindValue(QStringLiteral(":id"), m_id);
    return q.exec() && q.next() ? q.value(0).toString() : QString();
}

} // namespace mw
