import QtQuick
import QtQuick.Controls.Basic
import MicroWork

// On/off switch: 32x18 round track (off Theme.borderStrong, on Theme.accent)
// with a white knob; the label sits to the left.
Switch {
    id: control

    spacing: Theme.spacingMD
    hoverEnabled: true

    indicator: Rectangle {
        implicitWidth: 32
        implicitHeight: 18
        x: control.text ? control.width - width - control.rightPadding : control.leftPadding
        y: control.topPadding + (control.availableHeight - height) / 2
        radius: height / 2
        color: control.checked ? (control.hovered ? Theme.accentHover : Theme.accent) : Theme.borderStrong
        opacity: control.enabled ? 1 : 0.4

        Behavior on color { ColorAnimation { duration: Theme.animFast } }

        Rectangle {
            width: 14
            height: 14
            radius: 7
            y: 2
            x: control.checked ? parent.width - width - 2 : 2
            color: "white"
            Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Easing.OutCubic } }
        }

        Rectangle {
            visible: control.visualFocus
            anchors.fill: parent
            anchors.margins: -(Theme.focusRing * 2)
            radius: height / 2
            color: "transparent"
            border.width: Theme.focusRing
            border.color: Theme.accent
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
