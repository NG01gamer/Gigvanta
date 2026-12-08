import QtQuick
import QtQuick.Layouts
import MicroWork

// Status label: a 6px dot in `color` followed by `text` in Theme.text
// (fontXS, weight 500). The word carries the meaning, the dot the colour.
//
// kind: "status"  (default) dot + label
//       "counter" Theme.counterFill pill (lime on dark, ink on light) with
//                 the number in Theme.counterText, for unread counts
//                 (set `text` to the number)
//       "plain"   muted text only, no dot (e.g. "Draft")
Item {
    id: root

    property string text: ""
    property color color: Theme.textMuted       // dot colour
    property string kind: "status"
    // Label colour. Kept from the old pill API; defaults to Theme.text.
    property color textColor: kind === "counter" ? Theme.counterText
                            : kind === "plain" ? Theme.textMuted : Theme.text

    // Kept for callers that used the old WCAG helper.
    function _channel(v) { return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }
    function _luminance(c) {
        return 0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);
    }

    readonly property bool _counter: kind === "counter"
    // Not dot.visible: that is false while the badge is hidden, and the
    // size must not change with it (a hidden badge can measure the text).
    readonly property bool _dot: kind === "status"
    // Given less width than it asks for, a long label is cut short with "…"
    // (truncated is then true).
    property bool elide: false
    readonly property bool truncated: label.truncated
    // Or, given less width than it asks for, a long label wraps onto more
    // lines (the dot stays by the first).
    property bool wrap: false
    readonly property real _lineHeight: label.lineCount > 0 ? label.implicitHeight / label.lineCount
                                                            : label.implicitHeight
    readonly property real _wrapTop: Math.max(0, (18 - _lineHeight) / 2)

    implicitWidth: _counter ? Math.max(18, label.implicitWidth + 10)
                            : (_dot ? dot.width + Theme.spacingSM - 2 : 0) + label.implicitWidth
    implicitHeight: _counter ? 18 : wrap ? Math.max(18, _wrapTop + label.implicitHeight)
                                         : Math.max(18, label.implicitHeight)

    Accessible.role: Accessible.StaticText
    Accessible.name: text

    Rectangle {
        anchors.fill: parent
        visible: root._counter
        radius: height / 2
        color: Theme.counterFill
    }

    Rectangle {
        id: dot
        visible: root._dot
        width: 6
        height: 6
        radius: 3
        anchors.verticalCenter: root.wrap ? undefined : parent.verticalCenter
        y: root._wrapTop + (root._lineHeight - height) / 2
        color: root.color
    }

    Text {
        id: label
        textFormat: Text.PlainText
        anchors.verticalCenter: root.wrap ? undefined : parent.verticalCenter
        y: root._wrapTop
        x: root._counter ? (parent.width - width) / 2 : root._dot ? dot.width + Theme.spacingSM - 2 : 0
        width: root.elide || root.wrap ? Math.max(0, root.width - x) : implicitWidth
        elide: root.elide && !root.wrap ? Text.ElideRight : Text.ElideNone
        wrapMode: root.wrap ? Text.Wrap : Text.NoWrap
        text: root.text
        color: root.textColor
        font.pixelSize: Theme.fontXS
        font.weight: root._counter ? Font.Bold : Font.Medium
        font.family: Theme.fontFamily
    }
}
