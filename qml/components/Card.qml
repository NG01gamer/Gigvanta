import QtQuick
import QtQuick.Controls.Basic
import MicroWork

// A surface for grouping a form, a composer or a dialog body: Theme.surface,
// 1px hairline, 6px radius, 24px padding, no shadow. Not for lists (use
// rows divided by hairlines) and never nested.
Item {
    id: root

    default property alias content: inner.data
    property bool hoverable: false
    property int padding: Theme.spacingXL
    property bool outlined: true
    property color fill: Theme.surface

    // A plain Item has no implicit size, so derive it from the content.
    function _maxChild(prop) {
        let m = 0;
        for (let i = 0; i < inner.children.length; ++i) {
            const c = inner.children[i];
            if (c.visible) m = Math.max(m, c[prop]);
        }
        return m;
    }

    implicitWidth: _maxChild("implicitWidth") + padding * 2
    implicitHeight: _maxChild("implicitHeight") + padding * 2

    readonly property bool hovered: hoverable && hover.hovered

    Rectangle {
        id: bg
        anchors.fill: parent
        color: root.fill
        radius: Theme.radiusMD
        border.width: root.outlined ? 1 : 0
        border.color: root.hovered ? Theme.borderStrong : Theme.border

        Behavior on border.color {
            ColorAnimation { duration: Theme.animFast; easing.type: Easing.OutCubic }
        }
    }

    Item {
        id: inner
        anchors.fill: parent
        anchors.margins: root.padding
    }

    HoverHandler {
        id: hover
        enabled: root.hoverable
    }
}
