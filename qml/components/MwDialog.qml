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
        width: 420
        implicitHeight: col.implicitHeight + Theme.spacingXL * 2
        height: implicitHeight
        anchors.centerIn: parent
        color: Theme.surface
        radius: Theme.radiusLG
        border.width: 1
        border.color: Theme.border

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
                font.pixelSize: Theme.fontLG
                font.bold: true
                font.family: Qt.application.font.family
                wrapMode: Text.WordWrap
            }

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                visible: root.body.length > 0
                text: root.body
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Qt.application.font.family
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
                Layout.topMargin: Theme.spacingSM
                spacing: Theme.spacingSM

                Item { Layout.fillWidth: true }

                Button {
                    id: cancelBtn
                    text: root.cancelText
                    padding: Theme.spacingSM
                    leftPadding: Theme.spacingLG
                    rightPadding: Theme.spacingLG

                    contentItem: Text {
                        textFormat: Text.PlainText
                        text: cancelBtn.text
                        color: Theme.text
                        font.pixelSize: Theme.fontMD
                        font.family: Qt.application.font.family
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                    }

                    background: Rectangle {
                        radius: Theme.radiusMD
                        color: cancelBtn.hovered ? Theme.surfaceAlt : "transparent"
                        border.width: 1
                        border.color: Theme.border
                        Behavior on color {
                            ColorAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                        }
                    }

                    onClicked: {
                        root.rejected();
                        root.close();
                    }
                }

                Button {
                    id: confirmBtn
                    text: root.confirmText
                    padding: Theme.spacingSM
                    leftPadding: Theme.spacingLG
                    rightPadding: Theme.spacingLG

                    property color baseColor: root.danger ? Theme.danger : Theme.accent
                    enabled: root.confirmEnabled
                    opacity: enabled ? 1 : 0.5

                    contentItem: Text {
                        textFormat: Text.PlainText
                        text: confirmBtn.text
                        color: "white"
                        font.pixelSize: Theme.fontMD
                        font.bold: true
                        font.family: Qt.application.font.family
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                    }

                    background: Rectangle {
                        radius: Theme.radiusMD
                        color: confirmBtn.down ? Qt.darker(confirmBtn.baseColor, 1.15)
                                               : (confirmBtn.hovered ? Qt.darker(confirmBtn.baseColor, 1.05)
                                                                     : confirmBtn.baseColor)
                        Behavior on color {
                            ColorAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                        }
                    }

                    onClicked: {
                        root.accepted();
                        root.close();
                    }
                }
            }
        }
    }
}
