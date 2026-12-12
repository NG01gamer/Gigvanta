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
    //   blockedByMe, unavailable, verification, companyName }
    //   (verification as badgeOf). "unavailable" is true when either side
    //   blocked the other; then only id, name and blockedByMe are filled in.
    Q_INVOKABLE QVariantMap publicProfile(int userId) const;
    // { verification, companyName }: an employer's badge (fmt::verificationKind;
    // "" for a worker or when not known), for places that show only the
    // badge, such as the chat header.
    Q_INVOKABLE QVariantMap badgeOf(int userId) const;
    // The signed-in employer's own verification request, as the server last
    // said: { known, state, kind, text, verified, actionText }. known is false
    // until the server has answered (a server without verification never
    // does), and then nothing is shown. state: "unverified", "pending",
    // "renamed" (a verified person changed their name and is checked again),
    // "verified", "rejected" or "expired"; text is the status line as the
    // website words it; actionText the website button ("Request on the
    // website" when there is something to ask for, else "Open on the
    // website").
    Q_INVOKABLE QVariantMap ownVerification() const;
    // { needed, under18 } for the signed-in online employer: needed when
    // their year of birth is missing and must be confirmed (once, 18 or
    // over, OnlineService::confirmBirthYear) before the server publishes a
    // job or lets them start a chat with anyone under 18; under18 when the
    // year given says under 18. Both false for anyone else.
    Q_INVOKABLE QVariantMap adultCheck() const;
    // The user's open jobs the viewer is allowed to see (JobsService::jobById maps).
    Q_INVOKABLE QVariantList openJobsBy(int userId) const;

private:
    Session* m_session = nullptr;
};

} // namespace mw
