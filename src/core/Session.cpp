#include "core/Session.h"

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

} // namespace mw
