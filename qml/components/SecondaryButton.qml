import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string text: ""
    property string iconText: ""
    property bool enabled: true

    signal clicked()

    implicitHeight: 40
    implicitWidth: contentRow.implicitWidth + Theme.spacingLG * 2

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusMD
        border.width: 1
        border.color: Theme.border
        color: {
            if (!root.enabled) return "transparent"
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

        Text {
            textFormat: Text.PlainText
            visible: root.iconText.length > 0
            text: root.iconText
            color: Theme.text
            font.pixelSize: Theme.fontMD
            font.family: Qt.application.font.family
            Layout.preferredWidth: 20
            horizontalAlignment: Text.AlignHCenter
        }
        Text {
            textFormat: Text.PlainText
            text: root.text
            color: Theme.text
            font.pixelSize: Theme.fontMD
            font.bold: true
            font.family: Qt.application.font.family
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
