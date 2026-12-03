import QtQuick
import QtQuick.Controls.Basic
import MicroWork

Switch {
    id: control

    spacing: Theme.spacingSM
    hoverEnabled: true

    indicator: Rectangle {
        implicitWidth: 40
        implicitHeight: 22
        x: control.text ? control.width - width - control.rightPadding : control.leftPadding
        y: control.topPadding + (control.availableHeight - height) / 2
        radius: height / 2
        color: control.checked ? Theme.accent : Theme.surfaceAlt
        border.width: 1
        border.color: control.checked ? Theme.accent : (control.hovered ? Theme.textMuted : Theme.border)
        opacity: control.enabled ? 1 : 0.5

        Behavior on color { ColorAnimation { duration: Theme.animFast } }

        Rectangle {
            width: 16
            height: 16
            radius: 8
            y: 3
            x: control.checked ? parent.width - width - 3 : 3
            color: control.checked ? "white" : Theme.textMuted
            Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Easing.OutCubic } }
        }
    }

    contentItem: Text {
        textFormat: Text.PlainText
        text: control.text
        font.pixelSize: Theme.fontMD
        color: Theme.text
        verticalAlignment: Text.AlignVCenter
        rightPadding: control.indicator.width + control.spacing
        elide: Text.ElideRight
    }
}
