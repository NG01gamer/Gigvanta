import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Left-aligned empty message: a 24px icon in Theme.textFaint, a title, one
// line of muted copy and an optional action. Not boxed, not centred.
// actionStyle: "secondary" (default), "primary" or "text".
Item {
    id: root

    property string title: ""
    property string body: ""
    property string icon: ""       // name in Icons.qml
    property string actionText: ""
    property string actionStyle: "secondary"
    signal actionClicked()

    implicitWidth: 320
    implicitHeight: col.implicitHeight + Theme.spacingXL * 2

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(root.width, 520)
        spacing: Theme.spacingSM

        Icon {
            visible: root.icon.length > 0
            name: root.icon
            color: Theme.textFaint
            size: 24
            Layout.bottomMargin: Theme.spacingXS
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            visible: root.title.length > 0
            text: root.title
            color: Theme.text
            font.pixelSize: Theme.fontLG
            font.weight: Font.DemiBold
            font.letterSpacing: Theme.tracking(Theme.fontLG)
            font.family: Theme.fontFamily
            wrapMode: Text.WordWrap
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            visible: root.body.length > 0
            text: root.body
            color: Theme.textMuted
            font.pixelSize: Theme.fontMD
            font.family: Theme.fontFamily
            lineHeight: Theme.lineHeightBody
            wrapMode: Text.WordWrap
        }

        Loader {
            Layout.topMargin: Theme.spacingSM
            active: root.actionText.length > 0
            visible: active
            sourceComponent: root.actionStyle === "primary" ? primaryAction
                           : root.actionStyle === "text" ? textAction : secondaryAction
        }
    }

    Component {
        id: secondaryAction
        SecondaryButton { text: root.actionText; onClicked: root.actionClicked() }
    }
    Component {
        id: primaryAction
        PrimaryButton { text: root.actionText; onClicked: root.actionClicked() }
    }
    Component {
        id: textAction
        TextButton { text: root.actionText; trailingIcon: "arrow-right"; onClicked: root.actionClicked() }
    }
}
