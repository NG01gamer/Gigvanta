import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string text: ""
    property string icon: ""       // name in Icons.qml
    property bool iconFilled: false
    // For one-of-several choices: accent border and soft fill, with a check.
    property bool selected: false
    property bool enabled: true

    signal clicked()

    implicitHeight: 40
    implicitWidth: contentRow.implicitWidth + Theme.spacingLG * 2

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusMD
        border.width: root.selected ? 2 : 1
        border.color: root.selected ? Theme.accent : Theme.border
        color: {
            if (!root.enabled) return "transparent"
            if (root.selected) return Theme.accentSoft
            if (mouseArea.pressed) return Qt.darker(Theme.surfaceAlt, 1.1)
            if (mouseArea.containsMouse) return Theme.surfaceAlt
            return "transparent"
        }
        opacity: root.enabled ? 1.0 : 0.5

        Behavior on color { ColorAnimation { duration: Theme.animFast } }
    }

    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: Theme.spacingSM

        Icon {
            visible: root.icon.length > 0 || root.selected
            name: root.selected ? "check" : root.icon
            filled: root.iconFilled
            color: root.iconFilled ? Theme.warning : Theme.text
            size: 16
        }
        Text {
            textFormat: Text.PlainText
            text: root.text
            color: Theme.text
            font.pixelSize: Theme.fontMD
            font.bold: true
            font.family: Theme.fontFamily
        }
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: {
            if (root.enabled) root.clicked()
        }
    }
}
