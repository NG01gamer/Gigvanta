import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root
    anchors.fill: parent
    color: Theme.overlay
    visible: false
    opacity: 0
    z: 1000

    property string title: ""
    property string body: ""
    property string confirmText: "OK"
    property string cancelText: "Cancel"
    property bool danger: false
    // Extra content (form fields etc.) declared inside MwDialog { ... } is
    // placed in the card between the body text and the buttons.
    default property alias content: extra.data
    property bool confirmEnabled: true

    signal accepted()
    signal rejected()

    function open() {
        visible = true;
        opacity = 1;
    }

    function close() {
        opacity = 0;
        visible = false;
    }

    Behavior on opacity {
        NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: {
            root.rejected();
            root.close();
        }
    }

    Keys.onEscapePressed: {
        root.rejected();
        root.close();
    }

    focus: visible

    Rectangle {
        id: card
        width: Math.min(440, root.width - Theme.spacingXL * 2)
        implicitHeight: col.implicitHeight + Theme.spacingXL * 2
        height: implicitHeight
        anchors.centerIn: parent
        color: Theme.surface
        radius: Theme.radiusMD
        border.width: 1
        border.color: Theme.border

        Accessible.role: Accessible.Dialog
        Accessible.name: root.title

        Shadow { radius: Theme.radiusMD; spread: 12 }

        MouseArea {
            anchors.fill: parent
            onClicked: {}
        }

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingXL
            spacing: Theme.spacingMD

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                visible: root.title.length > 0
                text: root.title
                color: Theme.text
                font.pixelSize: Theme.fontXL
                font.weight: Font.DemiBold
                font.letterSpacing: Theme.tracking(Theme.fontXL)
                font.family: Theme.headingFamily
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

            ColumnLayout {
                id: extra
                Layout.fillWidth: true
                spacing: Theme.spacingMD
                visible: children.length > 0
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingMD
                spacing: Theme.spacingLG

                Item { Layout.fillWidth: true }

                TextButton {
                    id: cancelBtn
                    visible: root.cancelText.length > 0
                    text: root.cancelText
                    muted: true
                    onClicked: {
                        root.rejected();
                        root.close();
                    }
                }

                PrimaryButton {
                    id: confirmBtn
                    text: root.confirmText
                    destructive: root.danger
                    enabled: root.confirmEnabled
                    onClicked: {
                        root.accepted();
                        root.close();
                    }
                }
            }
        }
    }
}
