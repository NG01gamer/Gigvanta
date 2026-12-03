import QtQuick
import QtQuick.Controls.Basic
import MicroWork

Item {
    id: root

    property string glyph: ""      // text fallback when there is no icon
    property string icon: ""       // name in Icons.qml
    property bool iconFilled: false
    property bool raised: false    // filled circle with a border even at rest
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
            return root.raised ? Theme.surface : "transparent"
        }
        border.width: root.raised ? 1 : 0
        border.color: Theme.border
        opacity: root.enabled ? 1.0 : 0.5

        Behavior on color { ColorAnimation { duration: Theme.animFast } }
    }

    Icon {
        anchors.centerIn: parent
        name: root.icon
        color: root.glyphColor
        filled: root.iconFilled
        size: Math.round(root.diameter * 0.5)
    }

    Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        visible: root.icon.length === 0
        text: root.glyph
        color: root.glyphColor
        font.pixelSize: Math.round(root.diameter * 0.5)
        font.family: Theme.fontFamily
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
