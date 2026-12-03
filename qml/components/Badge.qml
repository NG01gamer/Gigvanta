import QtQuick
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root

    property string text: ""
    property color textColor: "white"

    implicitWidth: row.implicitWidth + Theme.spacingSM * 2
    implicitHeight: row.implicitHeight + Theme.spacingXS * 2
    radius: height / 2
    color: Theme.accent

    Behavior on color {
        ColorAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
    }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            text: root.text
            color: root.textColor
            font.pixelSize: Theme.fontXS
            font.bold: true
            font.family: Qt.application.font.family
            verticalAlignment: Text.AlignVCenter
        }
    }
}
