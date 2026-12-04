import QtQuick
import MicroWork

// 2px focus outline with a 2px gap, so its outer edge sits 4px
// (Theme.focusRing * 2) outside `target`, shown while the target has keyboard
// focus: lime on dark, olive on light (Theme.focus). Set `targetRadius` to
// the target's own corner radius (height / 2 for a pill or a circle); the
// ring adds its offset so its corners stay concentric with the target's.
Rectangle {
    id: ring
    property Item target: parent
    property bool show: target ? target.activeFocus : false
    property real targetRadius: 0
    readonly property int offset: Theme.focusRing * 2

    anchors.fill: target
    anchors.margins: -offset
    radius: targetRadius + offset
    color: "transparent"
    border.width: Theme.focusRing
    border.color: Theme.focus
    visible: opacity > 0
    opacity: show ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    z: 10
}
