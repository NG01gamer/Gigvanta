import QtQuick
import MicroWork

// The DEMO stamp on seeded listings: letterspaced caps in Theme.demo on a
// faint wash of the same colour, with a 1px outline, 3px radius, 18px tall.
Rectangle {
    id: root
    property string accessibleName: "Demo listing"
    implicitWidth: label.implicitWidth + 12
    implicitHeight: 18
    radius: Theme.radiusXS
    color: Qt.rgba(Theme.demo.r, Theme.demo.g, Theme.demo.b, Theme.dark ? 0.12 : 0.08)
    border.width: 1
    border.color: Theme.demo

    Accessible.role: Accessible.StaticText
    Accessible.name: root.accessibleName

    Text {
        textFormat: Text.PlainText
        id: label
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: Theme.trackingCaps / 2   // trailing letter spacing
        text: "DEMO"
        color: Theme.demo
        font.pixelSize: Theme.fontXS - 1
        font.weight: Font.Bold
        font.letterSpacing: Theme.trackingCaps
        font.family: Theme.headingFamily
    }
}
