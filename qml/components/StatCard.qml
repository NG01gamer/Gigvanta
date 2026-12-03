import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Card {
    id: root

    property string title: ""
    property string value: ""
    property string sub: ""
    property string trend: "neutral" // "up" | "down" | "neutral"

    implicitWidth: 180
    implicitHeight: col.implicitHeight + Theme.spacingLG * 2

    ColumnLayout {
        id: col
        anchors.fill: parent
        spacing: Theme.spacingSM

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.title.toUpperCase()
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
            font.letterSpacing: 1
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.value
            color: Theme.text
            font.pixelSize: Theme.fontXXL
            font.bold: true
            font.family: Qt.application.font.family
            elide: Text.ElideRight
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.sub
            visible: root.sub.length > 0
            font.pixelSize: Theme.fontXS
            font.family: Qt.application.font.family
            color: root.trend === "up" ? Theme.success
                 : root.trend === "down" ? Theme.danger
                 : Theme.textMuted
            elide: Text.ElideRight
        }
    }
}
