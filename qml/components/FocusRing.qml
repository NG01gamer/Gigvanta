import QtQuick
import MicroWork

// 2px focus outline drawn 2px outside `target` while it has keyboard focus:
// lime on dark, olive on light (Theme.focus). Set `radius` to the target's
// radius plus 2 so the ring follows its corners.
Rectangle {
    id: ring
    property Item target: parent
    property bool show: target ? target.activeFocus : false

    anchors.fill: target
    anchors.margins: -(Theme.focusRing * 2)
    radius: 0
    color: "transparent"
    border.width: Theme.focusRing
    border.color: Theme.focus
    visible: opacity > 0
    opacity: show ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    z: 10
}
