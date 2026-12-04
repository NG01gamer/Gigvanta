import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Small metadata word. Plain muted text by default; `outlined` draws a 1px
// hairline pill (skills on JobDetail). `interactive` tags
// are outlined and clickable; `selected` gives an indicator border, the
// accentSoft fill and accentText.
Item {
    id: root

    property string text: ""
    property bool interactive: false
    property bool selected: false
    property bool outlined: interactive || selected
    signal clicked()

    // Longer text is cut short with "…" (the full text is the tooltip).
    property real maximumTextWidth: 240

    readonly property bool _box: outlined || selected
    implicitWidth: Math.min(label.implicitWidth, maximumTextWidth) + (_box ? 24 : 0)
    implicitHeight: label.implicitHeight + (_box ? 10 : 0)

    activeFocusOnTab: interactive
    Accessible.role: interactive ? Accessible.CheckBox : Accessible.StaticText
    Accessible.name: text
    Accessible.checked: selected
    Keys.onSpacePressed: if (interactive) clicked()
    Keys.onReturnPressed: if (interactive) clicked()

    FocusRing { target: root; show: root.interactive && root.activeFocus; targetRadius: root.height / 2 }

    Rectangle {
        anchors.fill: parent
        visible: root._box
        radius: height / 2
        color: root.selected ? Theme.accentSoft : hover.hovered && root.interactive ? Theme.hover : "transparent"
        border.width: 1
        border.color: root.selected ? Theme.indicator
                    : hover.hovered && root.interactive ? Theme.text
                    : root.interactive ? Theme.borderStrong : Qt.rgba(Theme.borderStrong.r, Theme.borderStrong.g, Theme.borderStrong.b, 0.6)
        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }

    Text {
        id: label
        textFormat: Text.PlainText
        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.maximumTextWidth)
        elide: Text.ElideRight
        text: root.text
        color: root.selected ? Theme.accentText : (root._box ? Theme.text : Theme.textMuted)
        font.weight: root.selected ? Font.Medium : Font.Normal
        font.pixelSize: Theme.fontSM
        font.family: Theme.fontFamily
    }

    MwToolTip {
        visible: label.truncated && tipHover.hovered
        text: root.text
        delay: 500
    }
    HoverHandler { id: tipHover }

    HoverHandler {
        id: hover
        enabled: root.interactive
        cursorShape: root.interactive ? Qt.PointingHandCursor : Qt.ArrowCursor
    }

    TapHandler {
        enabled: root.interactive
        onTapped: root.clicked()
    }
}
