import QtQuick
import QtQuick.Controls.Basic
import MicroWork

// On/off switch: 36x20 round track; off is Theme.borderStrong with a
// background-coloured knob, on is lime with an ink knob. The label sits to
// the left.
Switch {
    id: control

    spacing: Theme.spacingMD
    // Named by its label: Qt only names a switch from its text while
    // accessibility is on, so one turned on later (a screen reader started
    // after the page opened) heard an unnamed switch.
    Accessible.name: text
    hoverEnabled: true

    indicator: Rectangle {
        implicitWidth: 36
        implicitHeight: 20
        x: control.text ? control.width - width - control.rightPadding : control.leftPadding
        y: control.topPadding + (control.availableHeight - height) / 2
        radius: height / 2
        color: control.checked ? (control.hovered ? Theme.accentHover : Theme.accent)
                               : (control.hovered ? Theme.textMuted : Theme.borderStrong)
        border.width: control.checked ? 1 : 0
        border.color: Theme.accentBorder
        opacity: control.enabled ? 1 : 0.4

        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }

        Rectangle {
            width: 14
            height: 14
            radius: 7
            y: 3
            x: control.checked ? parent.width - width - 3 : 3
            color: control.checked ? Theme.textOnAccent : Theme.background
            Behavior on x { NumberAnimation { duration: Theme.animMedium; easing.type: Theme.easingInOut } }
            Behavior on color { ColorAnimation { duration: Theme.animFast } }
        }

        Rectangle {
            visible: control.visualFocus
            anchors.fill: parent
            anchors.margins: -(Theme.focusRing * 2)
            radius: height / 2
            color: "transparent"
            border.width: Theme.focusRing
            border.color: Theme.focus
        }
    }

    contentItem: Text {
        textFormat: Text.PlainText
        text: control.text
        font.pixelSize: Theme.fontMD
        font.family: Theme.fontFamily
        color: Theme.text
        verticalAlignment: Text.AlignVCenter
        rightPadding: control.indicator.width + control.spacing
        elide: Text.ElideRight
    }
}
