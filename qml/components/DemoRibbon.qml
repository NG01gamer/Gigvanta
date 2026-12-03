import QtQuick
import MicroWork

Rectangle {
    id: root
    implicitWidth: label.implicitWidth + Theme.spacingSM * 2
    implicitHeight: label.implicitHeight + Theme.spacingXS * 2
    radius: height / 2
    color: Theme.warning

    Text {
        textFormat: Text.PlainText
        id: label
        anchors.centerIn: parent
        text: "DEMO"
        color: "#0B0F1C"   // dark text on the warning fill in both themes
        font.pixelSize: Theme.fontXS
        font.bold: true
        font.letterSpacing: 1
        font.family: Theme.fontFamily
    }
}
