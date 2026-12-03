import QtQuick
import MicroWork

// The DEMO stamp on seeded listings: letterspaced caps in Theme.demo with a
// 1px outline of the same colour, no fill, 2px radius, 18px tall.
Rectangle {
    id: root
    property string accessibleName: "Demo listing"
    implicitWidth: label.implicitWidth + 10
    implicitHeight: 18
    radius: Theme.radiusXS
    color: "transparent"
    border.width: 1
    border.color: Theme.demo

    Accessible.role: Accessible.StaticText
    Accessible.name: root.accessibleName

    Text {
        textFormat: Text.PlainText
        id: label
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: 0.6   // trailing letter spacing
        text: "DEMO"
        color: Theme.demo
        font.pixelSize: Theme.fontXS
        font.weight: Font.DemiBold
        font.letterSpacing: 1.2
        font.family: Theme.fontFamily
    }
}
