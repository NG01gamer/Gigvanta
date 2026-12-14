#include "services/MessagingService.h"

#include "core/AppContext.h"
#include "utils/Formatting.h"
#include "core/Session.h"
#include "database/Database.h"
#include "services/SafetyService.h"
#include "services/NotificationsService.h"

#include <QSqlError>
#include <QSqlQuery>
#include <QVariant>
#include <QtGlobal>

namespace mw {

MessagingService::MessagingService(Session* session, QObject* parent)
    : QObject(parent), m_session(session)
{
}

int MessagingService::openConversation(int otherUserId, int jobId)
{
    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) {
        emit messagingFailed(QStringLiteral("Not logged in."));
        return 0;
    }
    if (otherUserId <= 0 || otherUserId == me) {
        emit messagingFailed(QStringLiteral("Invalid conversation partner."));
        return 0;
    }
    if (SafetyService::blockedEitherWay(me, otherUserId)) {
        emit messagingFailed(QStringLiteral("You can't message this user."));
        return 0;
    }

    // Canonicalise the pair so (a,b) and (b,a) collapse to one row.
    const int ua = qMin(me, otherUserId);
    const int ub = qMax(me, otherUserId);
    const int jid = jobId > 0 ? jobId : 0;

    // Look for an existing conversation with the same canonical pair and job.
    {
        auto q = Database::prepared(QStringLiteral(
            "SELECT id FROM conversations "
            "WHERE user_a = :ua AND user_b = :ub "
            "  AND COALESCE(job_id, 0) = :jid AND former_job_id IS NULL "
            "LIMIT 1"));
        q.bindValue(QStringLiteral(":ua"),  ua);
        q.bindValue(QStringLiteral(":ub"),  ub);
        q.bindValue(QStringLiteral(":jid"), jid);
        if (!q.exec()) {
            qWarning("MessagingService::openConversation: lookup failed: %s",
                     qUtf8Printable(q.lastError().text()));
            emit messagingFailed(q.lastError().text());
            return 0;
        }
        if (q.next()) {
            return q.value(0).toInt();
        }
    }

    // None found. Starting one with someone under 18 is up to the safety
    // rules (online, the server applies them too: private.contact_refusal).
    const QString refusal = SafetyService::contactRefusal(me, otherUserId, true);
    if (!refusal.isEmpty()) {
        emit messagingFailed(SafetyService::refusalText(refusal));
        return 0;
    }

    // Insert a fresh one.
    auto ins = Database::prepared(QStringLiteral(
        "INSERT INTO conversations (user_a, user_b, job_id, last_message_at) "
        "VALUES (:ua, :ub, :job, :now)"));
    ins.bindValue(QStringLiteral(":ua"),  ua);
    ins.bindValue(QStringLiteral(":ub"),  ub);
    if (jid > 0) {
        ins.bindValue(QStringLiteral(":job"), jid);
    } else {
        ins.bindValue(QStringLiteral(":job"), QVariant(QMetaType(QMetaType::Int)));
    }
    ins.bindValue(QStringLiteral(":now"), static_cast<qlonglong>(Database::now()));
    if (!ins.exec()) {
        qWarning("MessagingService::openConversation: insert failed: %s",
                 qUtf8Printable(ins.lastError().text()));
        emit messagingFailed(ins.lastError().text());
        return 0;
    }

    const int newId = ins.lastInsertId().toInt();
    emit messagesChanged();
    return newId;
}

bool MessagingService::sendMessage(int conversationId, const QString& body)
{
    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) {
        emit messagingFailed(QStringLiteral("Not logged in."));
        return false;
    }
    if (conversationId <= 0) {
        emit messagingFailed(QStringLiteral("Invalid conversation."));
        return false;
    }
    const QString trimmed = body.trimmed();
    if (trimmed.isEmpty()) {
        emit messagingFailed(QStringLiteral("Write a message first."));
        return false;
    }
    if (trimmed.size() > kMaxMessageLength) {
        emit messagingFailed(QStringLiteral("Messages can be up to %1 characters. Try splitting it into two.")
                                 .arg(kMaxMessageLength));
        return false;
    }

    // Verify the sender is actually part of this conversation and find the
    // other participant for the notification push.
    int otherUserId = 0;
    {
        auto q = Database::prepared(QStringLiteral(
            "SELECT user_a, user_b FROM conversations WHERE id = :id"));
        q.bindValue(QStringLiteral(":id"), conversationId);
        if (!q.exec() || !q.next()) {
            qWarning("MessagingService::sendMessage: conversation not found: %s",
                     qUtf8Printable(q.lastError().text()));
            emit messagingFailed(QStringLiteral("Conversation not found."));
            return false;
        }
        const int ua = q.value(0).toInt();
        const int ub = q.value(1).toInt();
        if (ua != me && ub != me) {
            emit messagingFailed(QStringLiteral("Not a participant in this conversation."));
            return false;
        }
        otherUserId = (ua == me) ? ub : ua;
    }
    if (SafetyService::blockedEitherWay(me, otherUserId)) {
        emit messagingFailed(QStringLiteral("You can't message this user."));
        return false;
    }
    const QString refusal = SafetyService::contactRefusal(me, otherUserId, false);
    if (!refusal.isEmpty()) {
        emit messagingFailed(SafetyService::refusalText(refusal));
        return false;
    }

    const qint64 now = Database::now();

    auto ins = Database::prepared(QStringLiteral(
        "INSERT INTO messages (conversation_id, sender_id, body, read, created_at) "
        "VALUES (:conv, :me, :body, 0, :now)"));
    ins.bindValue(QStringLiteral(":conv"), conversationId);
    ins.bindValue(QStringLiteral(":me"),   me);
    ins.bindValue(QStringLiteral(":body"), trimmed);
    ins.bindValue(QStringLiteral(":now"),  static_cast<qlonglong>(now));
    if (!ins.exec()) {
        qWarning("MessagingService::sendMessage: insert failed: %s",
                 qUtf8Printable(ins.lastError().text()));
        emit messagingFailed(ins.lastError().text());
        return false;
    }

    auto upd = Database::prepared(QStringLiteral(
        "UPDATE conversations SET last_message_at = :now WHERE id = :id"));
    upd.bindValue(QStringLiteral(":now"), static_cast<qlonglong>(now));
    upd.bindValue(QStringLiteral(":id"),  conversationId);
    if (!upd.exec()) {
        qWarning("MessagingService::sendMessage: bump failed: %s",
                 qUtf8Printable(upd.lastError().text()));
    }

    // Notify the other participant.
    if (auto* ctx = AppContext::instance()) {
        if (auto* notif = ctx->notifications()) {
            // Cut between whole characters: half an emoji next to the "…"
            // was stored as a different emoji.
            constexpr int kMaxPreview = 120;
            const QString preview = fmt::elide(trimmed, kMaxPreview);
            const QString myName = SafetyService::displayNameFor(me);
            notif->push(otherUserId,
                        QStringLiteral("message"),
                        QStringLiteral("New message from ") + myName,
                        preview,
                        conversationId, me);
        }
    }

    emit messageSent(conversationId);
    emit messagesChanged();
    emit unreadCountChanged();
    return true;
}

void MessagingService::markRead(int conversationId)
{
    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0 || conversationId <= 0) return;

    // Only a participant reads a conversation: "sender_id <> me" alone let
    // anyone else mark both sides' messages read.
    auto member = Database::prepared(QStringLiteral(
        "SELECT 1 FROM conversations WHERE id = :conv AND (user_a = :me OR user_b = :me)"));
    member.bindValue(QStringLiteral(":conv"), conversationId);
    member.bindValue(QStringLiteral(":me"),   me);
    if (!member.exec() || !member.next()) return;

    auto q = Database::prepared(QStringLiteral(
        "UPDATE messages SET read = 1 "
        "WHERE conversation_id = :conv "
        "  AND sender_id <> :me "
        "  AND read = 0"));
    q.bindValue(QStringLiteral(":conv"), conversationId);
    q.bindValue(QStringLiteral(":me"),   me);
    if (!q.exec()) {
        qWarning("MessagingService::markRead: update failed: %s",
                 qUtf8Printable(q.lastError().text()));
        return;
    }

    if (q.numRowsAffected() > 0) {
        emit messagesChanged();
        emit unreadCountChanged();
    }

    // Its "New message" notifications too: the bell kept counting a message
    // already read here (on opening it, or as it arrived while it was open).
    // After the count above, which SQLite keeps per connection.
    if (auto* ctx = AppContext::instance()) {
        if (auto* notif = ctx->notifications()) notif->markConversationRead(conversationId);
    }
}

QString MessagingService::safetyNote(int conversationId) const
{
    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0 || conversationId <= 0) return {};
    auto q = Database::prepared(QStringLiteral(
        "SELECT c.user_a, c.user_b, c.minor_adult, "
        "       (SELECT u.remote_id IS NOT NULL FROM users u "
        "         WHERE u.id = CASE WHEN c.user_a = :me THEN c.user_b ELSE c.user_a END) "
        "FROM conversations c WHERE c.id = :id AND (c.user_a = :me OR c.user_b = :me)"));
    q.bindValue(QStringLiteral(":id"), conversationId);
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec() || !q.next()) return {};
    const int other = q.value(0).toInt() == me ? q.value(1).toInt() : q.value(0).toInt();
    const bool meMinor = SafetyService::isMinor(me);
    // Online the other person's age isn't known here: the server's flag
    // says one of the two is under 18 and the other counts as an adult.
    if (q.value(3).toInt() != 0) {
        if (q.value(2).toInt() == 0) return {};
        return meMinor ? QStringLiteral("youAreMinor") : QStringLiteral("otherIsMinor");
    }
    // Offline both are known (no birth year: an adult; an employer counts
    // as an adult towards someone under 18, as on the server).
    if (meMinor && !SafetyService::isMinorSender(other)) return QStringLiteral("youAreMinor");
    if (SafetyService::isMinor(other) && !SafetyService::isMinorSender(me)) return QStringLiteral("otherIsMinor");
    return {};
}

QString MessagingService::unsentKey(int conversationId) const
{
    return QStringLiteral("%1:%2:%3")
        .arg(Database::instance().fileName())
        .arg(m_session ? m_session->currentUserId() : 0)
        .arg(conversationId);
}

void MessagingService::keepUnsent(int conversationId, const QString& body)
{
    if (conversationId <= 0 || body.trimmed().isEmpty()) return;
    QString& kept = m_unsent[unsentKey(conversationId)];
    kept = kept.isEmpty() ? body : kept + QLatin1Char('\n') + body;
    emit unsentKept(conversationId);
}

QString MessagingService::takeUnsent(int conversationId)
{
    return m_unsent.take(unsentKey(conversationId));
}

int MessagingService::unreadCount() const
{
    const int me = m_session ? m_session->currentUserId() : 0;
    if (me <= 0) return 0;

    auto q = Database::prepared(QStringLiteral(
        "SELECT COUNT(*) "
        "FROM messages m "
        "JOIN conversations c ON c.id = m.conversation_id "
        "WHERE m.read = 0 "
        "  AND m.sender_id <> :me "
        "  AND (c.user_a = :me OR c.user_b = :me) "
        "  AND NOT EXISTS (SELECT 1 FROM blocked_users b "
        "                  WHERE (b.blocker_id = :me AND b.blocked_id = m.sender_id) "
        "                     OR (b.blocker_id = m.sender_id AND b.blocked_id = :me))"));
    q.bindValue(QStringLiteral(":me"), me);
    if (!q.exec() || !q.next()) {
        qWarning("MessagingService::unreadCount: query failed: %s",
                 qUtf8Printable(q.lastError().text()));
        return 0;
    }
    return q.value(0).toInt();
}

} // namespace mw
