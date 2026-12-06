import QtQuick
import QtQuick.Layouts
import MicroWork

// Section heading (Space Grotesk Bold, fontXL, tight) with a 1px hairline
// under it, and an optional TextButton action at the right (e.g. "See all",
// with a trailing arrow that nudges on hover). `marker: true` puts the
// small lime double chevron before the title (use for at most one section
// per page). Content goes 12px below; sections are 40-56px apart.
ColumnLayout {
    id: root

    property string title: ""
    property string count: ""          // optional figure after the title, muted
    property string actionText: ""
    property string actionIcon: ""
    property int titleSize: Theme.fontXL
    property bool marker: false
    signal actionClicked()

    spacing: Theme.spacingMD
    Layout.fillWidth: true

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacingSM

        Logo {
            visible: root.marker
            tile: false
            size: Math.round(root.titleSize * 0.7)
            Layout.preferredWidth: size
            Layout.preferredHeight: size
            Layout.rightMargin: 2
            Layout.alignment: Qt.AlignVCenter
        }
        Text {
            textFormat: Text.PlainText
            text: root.title
            color: Theme.text
            font.family: Theme.headingFamily
            font.pixelSize: root.titleSize
            font.weight: Font.Bold
            font.letterSpacing: Theme.tracking(root.titleSize)
            Layout.alignment: Qt.AlignBaseline
            elide: Text.ElideRight
            Layout.fillWidth: root.count.length === 0
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }
        Text {
            textFormat: Text.PlainText
            visible: root.count.length > 0
            text: root.count
            color: Theme.textFaint
            font.family: Theme.headingFamily
            font.pixelSize: Theme.fontMD
            Layout.alignment: Qt.AlignBaseline
            Layout.fillWidth: true
        }
        TextButton {
            visible: root.actionText.length > 0
            text: root.actionText
            link: true
            icon: root.actionIcon
            trailingIcon: root.actionIcon.length === 0 ? "arrow-right" : ""
            onClicked: root.actionClicked()
        }
    }

    Divider { Layout.fillWidth: true }
}
