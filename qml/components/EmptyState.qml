import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Left-aligned empty message: a 20px icon in a 44px outlined square, a
// title in the heading face, one line of muted copy and an optional action.
// Not boxed, not centred; fades and rises in.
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

    opacity: 0
    transform: Translate { id: rise; y: Theme.motionOffset }
    Component.onCompleted: enter.start()
    ParallelAnimation {
        id: enter
        NumberAnimation { target: root; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
        NumberAnimation { target: rise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
    }

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(root.width, 520)
        spacing: Theme.spacingSM

        Rectangle {
            visible: root.icon.length > 0
            Layout.preferredWidth: 44
            Layout.preferredHeight: 44
            Layout.bottomMargin: Theme.spacingSM
            radius: Theme.radiusSM
            color: "transparent"
            border.width: 1
            border.color: Theme.border
            Icon {
                anchors.centerIn: parent
                name: root.icon
                color: Theme.textMuted
                size: 20
            }
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            visible: root.title.length > 0
            text: root.title
            color: Theme.text
            font.pixelSize: Theme.fontLG + 2
            font.weight: Font.Bold
            font.letterSpacing: Theme.tracking(Theme.fontLG + 2)
            font.family: Theme.headingFamily
            wrapMode: Text.Wrap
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
            wrapMode: Text.Wrap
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
        TextButton { text: root.actionText; link: true; trailingIcon: "arrow-right"; onClicked: root.actionClicked() }
    }
}
