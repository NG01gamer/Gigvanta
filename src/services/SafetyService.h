#pragma once

#include <QDateTime>
#include <QObject>
#include <QString>
#include <QVariantList>
#include <QSqlQuery>
#include <QtQml/qqmlregistration.h>

namespace mw {

class Session;

// Blocking, reporting, private profiles and the visibility rules that keep
// unsuitable jobs away from young workers. Other services call the static
// helpers so every code path applies the same rules.
class SafetyService : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("Owned by AppContext; reach it via App.safety.")

    Q_PROPERTY(bool privateProfile READ privateProfile WRITE setPrivateProfile NOTIFY changed)
    Q_PROPERTY(QVariantList blockedUsers READ blockedUsers NOTIFY changed)

public:
    // A job, post or comment reported by this many different people is
    // hidden from everyone but its author (online, until a moderator has
    // reviewed it).
    static constexpr int kAutoHideReports = 3;
    // An account reported (itself or messages it sent) by this many
    // different people can't message anyone under 18 (online, until a
    // moderator lifts it): private.contact_refusal on the server.
    static constexpr int kRestrictReports = 3;

    explicit SafetyService(Session* session, QObject* parent = nullptr);

    Q_INVOKABLE bool block(int userId);
    Q_INVOKABLE bool unblock(int userId);
    Q_INVOKABLE bool isBlocked(int userId) const;

    // targetKind: "job", "user", "message", "post" or "comment".
    Q_INVOKABLE bool report(const QString& targetKind, int targetId,
                            const QString& reason, const QString& details);
    Q_INVOKABLE bool hasReported(const QString& targetKind, int targetId) const;
    // A report's optional details; longer ones are refused, not cut short.
    static constexpr int kMaxReportDetails = 1000;

    bool privateProfile() const;
    void setPrivateProfile(bool on);

    // [{ id, name, avatarColor }] of the users the current user has blocked.
    QVariantList blockedUsers() const;

    // Shared rules -----------------------------------------------------------
    static bool blockedEitherWay(int a, int b);
    // The year age rules count in: Prague's calendar year at `at`, as the
    // server counts it (private.prague_year), so the app never allows what
    // the server refuses around New Year.
    static int yearInPrague(const QDateTime& at);
    // yearInPrague() now, for QML (Create account's year of birth).
    Q_INVOKABLE int currentYear() const;
    // The signed-in person is under 18 by their year of birth (Settings
    // says signed-out visitors never see their profile).
    Q_INVOKABLE bool meUnder18() const;
    // Settings' text under "Private profile": for an online account, what a
    // public profile shows, what a private one shows, and that signed-out
    // visitors never see anyone under 18 whatever the switch says (said once
    // more to someone under 18); for an account kept on this computer, only
    // what other people here see.
    Q_INVOKABLE QString privateProfileHelp(bool online) const;
    // Lowest possible age from profiles.birth_year (year only), or -1 when unknown.
    static int ageOf(int userId);
    // Highest job min_age this user may see/apply to: their age for workers
    // with a known birth year, otherwise no limit.
    static int maxJobAgeFor(int userId, const QString& role);
    // Under 18 by the birth year this copy knows (others' birth years are
    // known offline only; online the server decides).
    static bool isMinor(int userId);
    // Under 18 when writing to someone under 18: a worker under 18.
    // Employers count as adults here, whatever birth year they gave (as the
    // server's private.is_minor_sender).
    static bool isMinorSender(int userId);
    // Why `sender` may not write to `other`, as the server's
    // private.contact_refusal decides it: "minor_contact" (an adult starting
    // a conversation with someone under 18 who neither applied to one of
    // their jobs nor wrote to them first), "restricted" (an account limited
    // after reports writing to someone under 18, whatever its own age: a
    // young sender who isn't limited may write to anyone), or empty.
    static QString contactRefusal(int sender, int other, bool newConversation);
    // Different people who reported this account or a message it sent.
    static int accountReporters(int userId);
    // Hidden after reports: this copy's own report count, or the server's flag.
    static bool jobHiddenByReports(int jobId);
    // True when this employer has another job (not `exceptJobId`) hidden
    // after reports with the same title or description, letters and digits
    // compared case-insensitively: the server refuses such a repost too
    // (private.jobs_repost_guard).
    static bool repostsHiddenJob(int employerId, int exceptJobId, const QString& title, const QString& description);
    // What to tell someone a safety rule stopped, by the server's hint
    // (minor_contact, minor_reply_needed, restricted, rate_limit, contact_rate_limit, job_hidden,
    // repost, blocked); empty for any other hint.
    static QString refusalText(const QString& hint);
    // A phone number, an email address or a link in a message: the app warns
    // about these in conversations between an adult and someone under 18.
    Q_INVOKABLE static bool hasContactDetails(const QString& text);
    // SQL fragment ("AND …") that hides jobs the viewer mustn't see: from a
    // blocked employer, reported by the viewer, auto-hidden after
    // kAutoHideReports reports, above the viewer's age, or in a category the
    // viewer hid in Settings. Expects the jobs
    // table aliased as j; bind with bindJobVisibility().
    static QString jobVisibilityClause();
    // True when the signed-in user hid this category in Settings.
    static bool categoryProhibited(const QString& category);
    static void bindJobVisibility(QSqlQuery& q, int viewerId, const QString& viewerRole);
    // Same idea for user content (posts, comments): hides deleted items, items
    // by users blocked either way, items the viewer reported, and items
    // reported by kAutoHideReports people. `kind` is "post" or "comment";
    // `alias` is the table alias. Bind :me and :hideAt (bindJobVisibility
    // binds both, plus an unused :maxAge is harmless only if present, so use
    // bindContentVisibility()).
    static QString contentVisibilityClause(const QString& alias, const QString& kind);
    // SQL expression: the average rating of `target` (an SQL expression for
    // the user id) over the reviews the viewer is shown, i.e. leaving out
    // reviewers blocked either way and reviews not shown (reviewShownClause),
    // as the reviews list and the profile do. 0 when there are none. Bind :me.
    static QString visibleRatingExpr(const QString& target);
    // " AND ..." for the reviews (table alias `alias`) shown to anyone: not
    // hidden after reports, not removed by a moderator, and (offline) not
    // reported here by kAutoHideReports people. Needs no binding.
    static QString reviewShownClause(const QString& alias);
    static void bindContentVisibility(QSqlQuery& q, int viewerId);
    // "Eva Novák" -> "Eva N."
    static QString maskedName(const QString& fullName);
    // The name other people see for userId: masked when their profile is
    // private. Use it for every text stored for someone else (notifications).
    static QString displayNameFor(int userId);

signals:
    void changed();
    void blocked(int userId);
    void reported(QString targetKind, int targetId);
    void failed(QString reason);

private:
    static QString prohibitedCategoriesKey();
    int me() const;
    Session* m_session = nullptr;
};

} // namespace mw
