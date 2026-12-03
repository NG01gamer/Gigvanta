import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string text: ""

    implicitWidth: Math.max(busy.implicitWidth, label.implicitWidth) + Theme.spacingLG * 2
    implicitHeight: busy.implicitHeight + (label.visible ? label.implicitHeight + Theme.spacingSM : 0) + Theme.spacingLG * 2

    ColumnLayout {
        anchors.centerIn: parent
        spacing: Theme.spacingSM

        BusyIndicator {
            id: busy
            Layout.alignment: Qt.AlignHCenter
            running: root.visible
        }

        Text {
            textFormat: Text.PlainText
            id: label
            Layout.alignment: Qt.AlignHCenter
            visible: root.text.length > 0
            text: root.text
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
            horizontalAlignment: Text.AlignHCenter
        }
    }
}
