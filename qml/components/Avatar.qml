import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Round avatar with initials. Pass the person's stored avatar colour as
// `color`; Theme.accent is only the fallback. The disc shows a softened
// version of it (same hue, saturation capped, fixed lightness) so the stored
// colours, which predate the brand, sit quietly next to ink and lime; the
// initials then come out ink (>= 9:1 on every softened tone).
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

    // Small discs (24px and under) carry one initial so it can stay at fontXS.
    readonly property bool _compact: size <= 24

    function _initials(fullName) {
        if (!fullName) return "?";
        var parts = fullName.trim().split(/\s+/);
        if (parts.length === 0 || parts[0].length === 0) return "?";
        var a = parts[0].charAt(0);
        var b = parts.length > 1 && parts[1].length > 0 ? parts[1].charAt(0) : "";
        return (root._compact ? a : a + b).toUpperCase();
    }

    // WCAG relative luminance and contrast, to pick the initials colour that
    // reads best on the stored disc colour (amber and green discs need dark).
    function _channel(c) { return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); }
    function _luminance(c) { return 0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b); }
    readonly property color _darkInk: "#111310"
    readonly property color _disc: root.color.hslHue < 0
        ? Qt.hsla(0, 0, 0.74, 1)
        : Qt.hsla(root.color.hslHue, Math.min(root.color.hslSaturation, 0.62), 0.74, 1)
    readonly property color _ink: {
        const bg = _luminance(root._disc);
        const onWhite = 1.05 / (bg + 0.05);
        const onDark = (bg + 0.05) / (_luminance(_darkInk) + 0.05);
        return onWhite >= onDark ? "#FFFFFF" : _darkInk;
    }

    Rectangle {
        id: disc
        anchors.fill: parent
        radius: width / 2
        color: root._disc
        antialiasing: true

        Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: root._initials(root.name)
            color: root._ink
            font.family: Theme.headingFamily
            font.pixelSize: root._compact ? Theme.fontXS
                          : Math.min(Theme.fontXXL, Math.max(Theme.fontXS, Math.round(root.size * 0.38)))
            font.weight: Font.DemiBold
        }
    }

    Behavior on color {
        ColorAnimation { duration: Theme.animMedium; easing.type: Theme.easing }
    }
}
