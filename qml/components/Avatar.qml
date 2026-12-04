import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Round avatar with initials. Pass the person's stored avatar colour as
// `color`; the olive default is only the fallback. New avatars get colours
// from the Gigvanta palette (fmt::avatarPalette: muted earth and olive). Older
// databases and the server hold colours from before the brand (violet, blue,
// pink...); those are mapped onto the brand palette here, so no disc ever
// shows the old MicroWork hues. The disc is then softened (saturation capped,
// fixed lightness) so it sits quietly next to ink and lime, and the initials
// come out ink (>= 9:1 on every softened tone).
Item {
    id: root

    // Public API
    property string name: ""
    property color color: "#7A8B2E"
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

    // Pre-brand colours (the MicroWork 1.0 palette and the server default)
    // and the Gigvanta tone each one becomes. Keys are lower case #rrggbb.
    readonly property var _legacy: ({
        "#7955f5": "#7A8B2E", "#4f7cf5": "#5F7480", "#2fbf71": "#6E8C78",
        "#f5a623": "#B8862E", "#e5484d": "#B06F4F", "#b967ff": "#8A6A55",
        "#20b4e8": "#4F7F7A", "#e17aa0": "#B0925A", "#58c7a3": "#5B7A3C",
        "#4f7cac": "#5F7480"
    })
    // The brand range runs from clay (15 deg) to slate (205 deg). Any other
    // hue (red, pink, violet, blue) is folded into that range, keeping order.
    function _brandHue(h) {
        const deg = h * 360;
        if (deg >= 15 && deg <= 205) return h;
        const off = ((deg - 205) + 360) % 360;          // 0..170 outside the range
        return (15 + off / 170 * 190) / 360;
    }
    readonly property color _brand: {
        const key = ("" + root.color).toLowerCase();
        return _legacy[key] !== undefined ? _legacy[key] : root.color;
    }
    readonly property color _disc: root._brand.hslHue < 0
        ? Qt.hsla(0, 0, 0.74, 1)
        : Qt.hsla(_brandHue(root._brand.hslHue), Math.min(root._brand.hslSaturation, 0.42), 0.72, 1)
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
