#pragma once

#include <QString>
#include <QtGlobal>

namespace mw {

// Plain data record for a user row. Services expose users to QML via
// QVariantMap / list models, so this struct does not need Q_GADGET.
struct User
{
    int     id          = 0;
    QString email;
    QString fullName;
    QString role;         // "worker" | "employer"
    QString avatarColor;  // "#RRGGBB"
    qint64  createdAt    = 0;
};

} // namespace mw
