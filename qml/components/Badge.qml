import QtQuick
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root

    property string text: ""
    // White or near-black, whichever reads better on the fill (WCAG contrast).
    property color textColor: _readableOn(color)

    function _channel(v) { return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }
    function _luminance(c) {
        return 0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);
    }
    function _readableOn(fill) {
        const l = _luminance(fill);
        const dark = Qt.color("#0B0F1C");
        const onWhite = 1.05 / (l + 0.05);
        const onDark = (l + 0.05) / (_luminance(dark) + 0.05);
        return onWhite >= onDark ? "white" : dark;
    }

    implicitWidth: row.implicitWidth + Theme.spacingSM * 2
    implicitHeight: row.implicitHeight + Theme.spacingXS * 2
    radius: height / 2
    color: Theme.accent

    Behavior on color {
        ColorAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
    }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            text: root.text
            color: root.textColor
            font.pixelSize: Theme.fontXS
            font.bold: true
            font.family: Theme.fontFamily
            verticalAlignment: Text.AlignVCenter
        }
    }
}
