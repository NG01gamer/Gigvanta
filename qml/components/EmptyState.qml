import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string title: ""
    property string body: ""
    property string iconText: "◌"
    property string actionText: ""
    signal actionClicked()

    implicitWidth: 320
    implicitHeight: col.implicitHeight + Theme.spacingXL * 2

    ColumnLayout {
        id: col
        anchors.centerIn: parent
        width: Math.min(root.width - Theme.spacingXL * 2, 420)
        spacing: Theme.spacingMD

        Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignHCenter
            text: root.iconText
            color: Theme.textMuted
            font.pixelSize: Theme.fontHero
            font.family: Qt.application.font.family
            horizontalAlignment: Text.AlignHCenter
        }

        Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignHCenter
            Layout.fillWidth: true
            visible: root.title.length > 0
            text: root.title
            color: Theme.text
            font.pixelSize: Theme.fontLG
            font.bold: true
            font.family: Qt.application.font.family
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
        }

        Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignHCenter
            Layout.fillWidth: true
            visible: root.body.length > 0
            text: root.body
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
        }

        Button {
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: Theme.spacingSM
            visible: root.actionText.length > 0
            text: root.actionText
            padding: Theme.spacingSM
            leftPadding: Theme.spacingLG
            rightPadding: Theme.spacingLG

            contentItem: Text {
                textFormat: Text.PlainText
                text: parent.text
                color: "white"
                font.pixelSize: Theme.fontMD
                font.bold: true
                font.family: Qt.application.font.family
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }

            background: Rectangle {
                radius: Theme.radiusMD
                color: parent.down ? Qt.darker(Theme.accent, 1.15)
                                   : (parent.hovered ? Qt.darker(Theme.accent, 1.05) : Theme.accent)

                Behavior on color {
                    ColorAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                }
            }

            onClicked: root.actionClicked()
        }
    }
}
