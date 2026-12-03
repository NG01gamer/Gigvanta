import QtQuick
import QtQuick.Layouts
import MicroWork

// Small metadata word. Plain muted text by default; `outlined` draws a 1px
// hairline box with a 2px radius (skills on JobDetail). `interactive` tags
// are outlined and clickable; `selected` gives an accent border and
// accentText.
Item {
    id: root

    property string text: ""
    property bool interactive: false
    property bool selected: false
    property bool outlined: interactive || selected
    signal clicked()

    readonly property bool _box: outlined || selected
    implicitWidth: label.implicitWidth + (_box ? 12 : 0)
    implicitHeight: label.implicitHeight + (_box ? 4 : 0)

    activeFocusOnTab: interactive
    Accessible.role: interactive ? Accessible.CheckBox : Accessible.StaticText
    Accessible.name: text
    Accessible.checked: selected
    Keys.onSpacePressed: if (interactive) clicked()
    Keys.onReturnPressed: if (interactive) clicked()

    FocusRing { target: root; show: root.interactive && root.activeFocus }

    Rectangle {
        anchors.fill: parent
        visible: root._box
        radius: Theme.radiusXS
        color: hover.hovered && root.interactive ? Theme.surfaceAlt : "transparent"
        border.width: 1
        border.color: root.selected ? Theme.accent : (root.interactive ? Theme.borderStrong : Theme.border)
    }

    Text {
        id: label
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: root.text
        color: root.selected ? Theme.accentText : (root._box ? Theme.text : Theme.textMuted)
        font.weight: root.selected ? Font.Medium : Font.Normal
        font.pixelSize: Theme.fontSM
        font.family: Theme.fontFamily
    }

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
