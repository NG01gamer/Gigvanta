import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    // Public API
    property string name: ""
    property color color: Theme.accent
    property int size: 36

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size

    function _initials(fullName) {
        if (!fullName) return "?";
        var parts = fullName.trim().split(/\s+/);
        if (parts.length === 0 || parts[0].length === 0) return "?";
        var a = parts[0].charAt(0);
        var b = parts.length > 1 && parts[1].length > 0 ? parts[1].charAt(0) : "";
        return (a + b).toUpperCase();
    }

    Rectangle {
        id: disc
        anchors.fill: parent
        radius: width / 2
        color: root.color
        antialiasing: true

        Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: root._initials(root.name)
            color: "white"
            font.family: Qt.application.font.family
            font.pixelSize: Math.max(Theme.fontXS, Math.round(root.size * 0.42))
            font.bold: true
        }
    }

    Behavior on color {
        ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
    }
}
