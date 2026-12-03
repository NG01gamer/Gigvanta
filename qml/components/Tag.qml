import QtQuick
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root

    property string text: ""
    property bool interactive: false
    property bool selected: false
    signal clicked()

    implicitWidth: row.implicitWidth + Theme.spacingSM * 2
    implicitHeight: row.implicitHeight + Theme.spacingXS * 2
    radius: Theme.radiusSM
    color: selected ? Theme.accentSoft
         : hover.hovered && interactive ? Qt.darker(Theme.surfaceAlt, 1.1) : Theme.surfaceAlt
    border.width: selected ? 1 : 0
    border.color: Theme.accent

    Behavior on color {
        ColorAnimation { duration: Theme.animFast; easing.type: Easing.OutCubic }
    }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            text: root.text
            color: root.selected ? Theme.accent : Theme.textMuted
            font.bold: root.selected
            font.pixelSize: Theme.fontXS
            font.family: Qt.application.font.family
            verticalAlignment: Text.AlignVCenter
        }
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
