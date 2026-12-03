import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Outlined button: 1px Theme.borderStrong, no fill. `selected` marks one of
// several choices (accent border, accentText label, check icon).
Item {
    id: root

    property string text: ""
    property string icon: ""       // name in Icons.qml
    property bool iconFilled: false
    property bool selected: false
    property bool enabled: true
    property bool compact: false

    signal clicked()

    implicitHeight: compact ? Theme.controlHeightCompact : Theme.controlHeight
    implicitWidth: contentRow.implicitWidth + (compact ? Theme.spacingMD : Theme.spacingLG) * 2

    activeFocusOnTab: enabled
    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.checked: selected
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root.enabled) root.clicked() }

    FocusRing { target: root; radius: Theme.radiusSM }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        border.width: 1
        border.color: root.selected ? Theme.accent : Theme.borderStrong
        color: {
            if (!root.enabled) return "transparent"
            if (mouseArea.pressed) return Theme.surfaceAlt
            if (mouseArea.containsMouse) return Theme.surfaceAlt
            return "transparent"
        }
        opacity: root.enabled ? 1.0 : 0.4

        Behavior on color { ColorAnimation { duration: Theme.animFast } }
    }

    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: Theme.spacingSM
        opacity: root.enabled ? 1.0 : 0.5

        Icon {
            visible: root.icon.length > 0 || root.selected
            name: root.selected ? "check" : root.icon
            filled: root.iconFilled && !root.selected
            color: root.selected || root.iconFilled ? Theme.accentText : Theme.text
            size: 16
        }
        Text {
            textFormat: Text.PlainText
            text: root.text
            color: root.selected ? Theme.accentText : Theme.text
            font.pixelSize: Theme.fontMD
            font.weight: Font.Medium
            font.family: Theme.fontFamily
        }
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root._activate()
    }
}
