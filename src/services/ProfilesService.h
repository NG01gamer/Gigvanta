#pragma once

#include <QObject>
#include <QVariantList>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Read-only views of other people's profiles.
class ProfilesService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.profiles.")

public:
    explicit ProfilesService(Session* session, QObject* parent = nullptr);

    // { id, name, role, avatarColor, bio, skills, location, memberSince,
    //   rating, reviewCount, openJobs, completedJobs, postCount, isMe,
    //   blockedByMe, unavailable }. "unavailable" is true when either side
    //   blocked the other; then only id, name and blockedByMe are filled in.
    Q_INVOKABLE QVariantMap publicProfile(int userId) const;
    // The user's open jobs the viewer is allowed to see (JobsService::jobById maps).
    Q_INVOKABLE QVariantList openJobsBy(int userId) const;

private:
    Session* m_session = nullptr;
};

} // namespace mw
