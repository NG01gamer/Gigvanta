import QtQuick
import QtQuick.Controls.Basic as T
import MicroWork

// Themed tooltip: the stock Basic ToolTip takes the system's light palette,
// which pops a grey box into the dark default theme. This one is an inverse
// chip (Theme.inverseSurface, Theme.inverseText), radiusSM, fontXS Inter,
// and fades with Theme.animFast. Use it as a child of the item it explains:
//   MwToolTip { visible: hover.hovered; delay: 600; text: "Notifications" }
T.ToolTip {
    id: tip

    padding: 0
    leftPadding: Theme.spacingSM + 2
    rightPadding: Theme.spacingSM + 2
    topPadding: 6
    bottomPadding: 6
    margins: Theme.spacingSM
    // Below the item by default (the bell sits at the top of the window).
    y: parent ? parent.height + Theme.spacingXS : 0
    x: parent ? Math.round((parent.width - width) / 2) : 0

    contentItem: Text {
        textFormat: Text.PlainText
        text: tip.text
        color: Theme.inverseText
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontXS
        font.weight: Font.Medium
        wrapMode: Text.Wrap
    }
    background: Rectangle {
        color: Theme.inverseSurface
        radius: Theme.radiusSM
    }
    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animFast; easing.type: Theme.easing }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
    }
}
