import QtQuick
import MicroWork

// An employer's verification badge, worded as on the website: "Verified
// company · <name>", "Verified person", or "Not verified yet" with its
// one-line reason. kind is what the models give (fmt::verificationKind):
// "company", "person", "none" (the server says not verified) or "" (not
// known: a server without verification, demo data), which shows nothing.
//
// explain: "text" puts the reason under the badge (job page, profile);
// "tooltip" shows it on hover (cards, chat header). Either way a screen
// reader hears the badge and the reason together, and the badge adds no Tab
// stop: on a card, the employer link names it too.
Item {
    id: root
    objectName: "verificationBadge"

    property string kind: ""
    property string companyName: ""
    property string explain: "tooltip"

    readonly property bool verified: kind === "company" || kind === "person"
    readonly property bool known: verified || kind === "none"
    readonly property string _company: companyName ? companyName.trim() : ""
    readonly property string text: kind === "company" ? (_company.length > 0 ? "Verified company · " + _company
                                                                            : "Verified company")
                                 : kind === "person" ? "Verified person"
                                 : kind === "none" ? "Not verified yet" : ""
    readonly property string explanation: kind === "none" ? "Gigvanta hasn't checked who this employer is yet." : ""
    // The badge and its reason, as one sentence for screen readers.
    readonly property string spokenText: explanation.length > 0 ? text + ". " + explanation : text

    visible: known
    implicitWidth: known ? Math.max(badge.implicitWidth, reason.visible ? Math.min(reason.implicitWidth, 420) : 0) : 0
    implicitHeight: known ? column.implicitHeight : 0

    Accessible.role: Accessible.StaticText
    Accessible.name: spokenText

    Column {
        id: column
        width: root.width
        spacing: 2

        Badge {
            id: badge
            objectName: "verificationBadgeLabel"
            width: Math.min(implicitWidth, root.width)
            elide: true
            text: root.text
            color: root.verified ? Theme.success : Theme.textFaint
            Accessible.ignored: true
        }
        Text {
            id: reason
            objectName: "verificationBadgeReason"
            textFormat: Text.PlainText
            visible: root.explain === "text" && root.explanation.length > 0
            width: root.width
            text: root.explanation
            color: Theme.textMuted
            font.pixelSize: Theme.fontXS
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
            Accessible.ignored: true
        }
    }

    HoverHandler { id: hover }
    MwToolTip {
        visible: hover.hovered && (badge.truncated || (root.explain === "tooltip" && root.explanation.length > 0))
        text: root.spokenText
        delay: 500
    }
}
