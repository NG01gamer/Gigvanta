import QtQuick
import QtQuick.Layouts
import MicroWork

// Section heading (Bricolage Grotesque, fontXL) with a 1px hairline under
// it, and an optional TextButton action at the right (e.g. "See all").
// Content goes 12px below; sections are 32-48px apart.
ColumnLayout {
    id: root

    property string title: ""
    property string count: ""          // optional figure after the title, muted
    property string actionText: ""
    property string actionIcon: ""
    property int titleSize: Theme.fontXL
    signal actionClicked()

    spacing: Theme.spacingSM
    Layout.fillWidth: true

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacingSM

        Text {
            textFormat: Text.PlainText
            text: root.title
            color: Theme.text
            font.family: Theme.headingFamily
            font.pixelSize: root.titleSize
            font.weight: Font.DemiBold
            font.letterSpacing: Theme.tracking(root.titleSize)
            Layout.alignment: Qt.AlignBaseline
            elide: Text.ElideRight
            Layout.fillWidth: root.count.length === 0
            Accessible.role: Accessible.Heading
        }
        Text {
            textFormat: Text.PlainText
            visible: root.count.length > 0
            text: root.count
            color: Theme.textFaint
            font.family: Theme.fontFamily
            font.pixelSize: Theme.fontMD
            Layout.alignment: Qt.AlignBaseline
            Layout.fillWidth: true
        }
        TextButton {
            visible: root.actionText.length > 0
            text: root.actionText
            icon: root.actionIcon
            onClicked: root.actionClicked()
        }
    }

    Divider { Layout.fillWidth: true }
}
