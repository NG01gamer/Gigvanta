import QtQuick
import QtQuick.Layouts
import MicroWork

Item {
    id: root
    anchors.fill: parent

    function show(message, kind) {
        var k = kind === undefined || kind === null || kind === "" ? "info" : kind;
        while (toasts.count >= 4) {
            toasts.remove(0);
        }
        toasts.append({ "message": String(message), "kind": String(k) });
    }

    ListModel {
        id: toasts
    }

    function stripeColor(kind) {
        if (kind === "success") return Theme.success;
        if (kind === "danger") return Theme.danger;
        return Theme.accent;
    }

    Column {
        id: stack
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Theme.spacingLG
        spacing: Theme.spacingSM
        width: 320

        Repeater {
            model: toasts

            delegate: Rectangle {
                id: toastRow
                width: stack.width
                height: contentRow.implicitHeight + Theme.spacingMD * 2
                color: Theme.surface
                radius: Theme.radiusMD
                border.width: 1
                border.color: Theme.border
                opacity: 0
                x: 40

                property int rowIndex: index
                property string rowKind: kind
                property string rowMessage: message

                Component.onCompleted: {
                    opacity = 1;
                    x = 0;
                }

                Behavior on opacity {
                    NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                }
                Behavior on x {
                    NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                }

                Rectangle {
                    id: stripe
                    width: 4
                    height: parent.height
                    anchors.left: parent.left
                    anchors.top: parent.top
                    radius: Theme.radiusMD
                    color: root.stripeColor(toastRow.rowKind)
                }

                RowLayout {
                    id: contentRow
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spacingMD + stripe.width
                    anchors.rightMargin: Theme.spacingMD
                    anchors.topMargin: Theme.spacingMD
                    anchors.bottomMargin: Theme.spacingMD
                    spacing: Theme.spacingSM

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: toastRow.rowMessage
                        color: Theme.text
                        font.pixelSize: Theme.fontSM
                        font.family: Qt.application.font.family
                        wrapMode: Text.WordWrap
                    }
                }

                Timer {
                    interval: 3000
                    running: true
                    repeat: false
                    onTriggered: {
                        if (toastRow.rowIndex < toasts.count) {
                            toasts.remove(toastRow.rowIndex);
                        }
                    }
                }
            }
        }
    }
}
