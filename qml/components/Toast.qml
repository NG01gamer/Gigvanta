import QtQuick
import QtQuick.Layouts
import MicroWork

// Short confirmation messages, stacked at the bottom-left of the content
// area (`leftInset` skips the sidebar). Inverted colours (Theme.inverseSurface
// with Theme.inverseText); success and danger toasts lead with a small
// square in a status colour that reads on the inverted fill. Each toast
// fades and rises in and fades out.
Item {
    id: root
    anchors.fill: parent

    property int leftInset: 0

    function show(message, kind) {
        var k = kind === undefined || kind === null || kind === "" ? "info" : kind;
        while (toasts.count >= 4) {
            toasts.remove(0);
        }
        toasts.append({ "message": String(message), "kind": String(k) });
    }

    // Drops every toast on screen, e.g. a sign-in error once sign-in worked.
    function clear() {
        toasts.clear();
    }

    ListModel {
        id: toasts
    }

    // Marker colour per kind, picked to read on the inverted fill (so the
    // other theme's status colours).
    function stripeColor(kind) {
        if (kind === "success") return Theme.dark ? "#187552" : "#6FD9B4";
        if (kind === "danger") return Theme.dark ? "#C2362B" : "#FF8A7A";
        return "transparent";
    }

    Column {
        id: stack
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.leftInset + Theme.spacingXL
        anchors.bottomMargin: Theme.spacingXL
        spacing: Theme.spacingSM
        width: Math.min(380, root.width - root.leftInset - Theme.spacingXL * 2)

        Repeater {
            model: toasts

            delegate: Rectangle {
                id: toastRow
                width: stack.width
                height: contentRow.implicitHeight + Theme.spacingMD * 2 + 2
                color: Theme.inverseSurface
                radius: Theme.radiusSM
                opacity: 0

                property int rowIndex: index
                property string rowKind: kind
                property string rowMessage: message

                Accessible.role: Accessible.AlertMessage
                Accessible.name: rowMessage

                transform: Translate { id: rise; y: Theme.motionOffset }
                Component.onCompleted: enter.start()
                ParallelAnimation {
                    id: enter
                    NumberAnimation { target: toastRow; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                    NumberAnimation { target: rise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                }

                Shadow { radius: Theme.radiusSM }

                RowLayout {
                    id: contentRow
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spacingLG
                    anchors.rightMargin: Theme.spacingLG
                    anchors.topMargin: Theme.spacingMD
                    anchors.bottomMargin: Theme.spacingMD
                    spacing: Theme.spacingMD

                    Rectangle {
                        visible: toastRow.rowKind === "success" || toastRow.rowKind === "danger"
                        width: 8
                        height: 8
                        radius: 2
                        color: root.stripeColor(toastRow.rowKind)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: toastRow.rowMessage
                        color: Theme.inverseText
                        font.pixelSize: Theme.fontMD
                        font.weight: Font.Medium
                        font.family: Theme.fontFamily
                        wrapMode: Text.WordWrap
                    }
                }

                Timer {
                    interval: 4000
                    running: true
                    repeat: false
                    onTriggered: leave.start()
                }
                SequentialAnimation {
                    id: leave
                    NumberAnimation { target: toastRow; property: "opacity"; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                    ScriptAction {
                        script: {
                            if (toastRow.rowIndex < toasts.count) {
                                toasts.remove(toastRow.rowIndex);
                            }
                        }
                    }
                }
            }
        }
    }
}
