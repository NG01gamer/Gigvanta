import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    // Public API
    property string text: ""
    property string iconText: ""
    property bool loading: false
    property bool enabled: true

    signal clicked()

    implicitHeight: 40
    implicitWidth: contentRow.implicitWidth + Theme.spacingLG * 2

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusMD
        color: {
            if (!root.enabled || root.loading) return Theme.accent
            if (mouseArea.pressed) return Qt.darker(Theme.accentHover, 1.1)
            if (mouseArea.containsMouse) return Theme.accentHover
            return Theme.accent
        }
        opacity: (root.enabled && !root.loading) ? 1.0 : 0.5

        Behavior on color { ColorAnimation { duration: Theme.animFast } }
        Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
    }

    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: Theme.spacingSM
        visible: !root.loading

        Text {
            textFormat: Text.PlainText
            visible: root.iconText.length > 0
            text: root.iconText
            color: "white"
            font.pixelSize: Theme.fontMD
            font.family: Qt.application.font.family
            Layout.preferredWidth: 20
            horizontalAlignment: Text.AlignHCenter
        }
        Text {
            textFormat: Text.PlainText
            id: label
            text: root.text
            color: "white"
            font.pixelSize: Theme.fontMD
            font.bold: true
            font.family: Qt.application.font.family
        }
    }

    BusyIndicator {
        anchors.centerIn: parent
        visible: root.loading
        running: root.loading
        implicitWidth: 24
        implicitHeight: 24
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: {
            if (root.enabled && !root.loading) root.clicked()
        }
    }
}
