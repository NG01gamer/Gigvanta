import QtQuick
import QtQuick.Controls.Basic
import MicroWork

Item {
    id: root

    default property alias content: inner.data
    property bool hoverable: false
    property int padding: Theme.spacingLG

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

    transform: Translate {
        y: root.hovered ? -2 : 0
        Behavior on y { NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic } }
    }

    Rectangle {
        id: bg
        anchors.fill: parent
        color: Theme.surface
        radius: Theme.radiusLG
        border.width: 1
        border.color: root.hovered
                      ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)
                      : Theme.border

        Behavior on border.color {
            ColorAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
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
