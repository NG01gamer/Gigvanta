import QtQuick
import MicroWork

// Soft drop shadow for dialogs, menus and toasts (the only things that cast
// one): a few stacked translucent rounded rects, offset 2px down. Place it
// as a sibling *before* the surface, or as a child with z: -1, and set
// `radius` to the surface radius.
Item {
    id: root
    property real radius: Theme.radiusMD
    property int spread: 8
    property color color: Theme.shadow

    anchors.fill: parent
    z: -1

    Repeater {
        model: 4
        Rectangle {
            required property int index
            readonly property real grow: root.spread * (index + 1) / 4
            x: -grow
            y: -grow + 2
            width: root.width + grow * 2
            height: root.height + grow * 2
            radius: root.radius + grow
            color: Qt.rgba(root.color.r, root.color.g, root.color.b, root.color.a / 2.2)
            opacity: 1 - index / 4
        }
    }
}
