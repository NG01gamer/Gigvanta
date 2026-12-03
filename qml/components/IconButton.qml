import QtQuick
import QtQuick.Controls.Basic
import MicroWork

Item {
    id: root

    property string glyph: ""
    property int diameter: 36
    property int badgeCount: 0
    property bool enabled: true
    property color glyphColor: Theme.text

    signal clicked()

    implicitWidth: diameter
    implicitHeight: diameter

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: width / 2
        color: {
            if (!root.enabled) return "transparent"
            if (mouseArea.pressed) return Theme.accentSoft
            if (mouseArea.containsMouse) return Theme.surfaceAlt
            return "transparent"
        }
        opacity: root.enabled ? 1.0 : 0.5

        Behavior on color { ColorAnimation { duration: Theme.animFast } }
    }

    Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: root.glyph
        color: root.glyphColor
        font.pixelSize: Math.round(root.diameter * 0.5)
        font.family: Qt.application.font.family
    }

    // Badge
    Rectangle {
        visible: root.badgeCount > 0
        width: badgeText.implicitWidth + Theme.spacingSM
        height: Math.max(16, badgeText.implicitHeight + 2)
        radius: height / 2
        color: Theme.danger
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: -Theme.spacingXS
        anchors.topMargin: -Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            id: badgeText
            anchors.centerIn: parent
            text: root.badgeCount > 9 ? "9+" : String(root.badgeCount)
            color: "white"
            font.pixelSize: Theme.fontXS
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
