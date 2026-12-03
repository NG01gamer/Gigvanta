import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Round avatar with initials. Pass the person's stored avatar colour as
// `color`; Theme.accent is only the fallback.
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

    Accessible.role: Accessible.Graphic
    Accessible.name: name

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
            font.family: Theme.fontFamily
            font.pixelSize: root.size <= 24 ? Math.max(9, Math.round(root.size * 0.42))
                          : Math.min(Theme.fontXXL, Math.max(Theme.fontXS, Math.round(root.size * 0.38)))
            font.weight: Font.DemiBold
        }
    }

    Behavior on color {
        ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
    }
}
