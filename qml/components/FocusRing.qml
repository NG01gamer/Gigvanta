import QtQuick
import MicroWork

// 2px accent outline drawn 2px outside `target` while it has keyboard focus.
Rectangle {
    id: ring
    property Item target: parent
    property bool show: target ? target.activeFocus : false

    anchors.fill: target
    anchors.margins: -(Theme.focusRing * 2)
    radius: 0
    color: "transparent"
    border.width: Theme.focusRing
    border.color: Theme.accent
    visible: show
    z: 10
}
