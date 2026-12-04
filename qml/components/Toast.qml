import QtQuick
import QtQuick.Layouts
import MicroWork

// Short confirmation messages, stacked at the bottom-left of the content
// area (`leftInset` skips the sidebar). Inverted colours: Theme.text fill
// with Theme.background text; success and danger toasts get a 6px dot.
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

    // Dot colour per kind, picked to read on the inverted (Theme.text) fill.
    function stripeColor(kind) {
        if (kind === "success") return Theme.dark ? "#1B7446" : "#3FC97F";
        if (kind === "danger") return Theme.dangerFill;
        return "transparent";
    }

    Column {
        id: stack
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.leftInset + Theme.spacingXL
        anchors.bottomMargin: Theme.spacingXL
        spacing: Theme.spacingSM
        width: Math.min(360, root.width - root.leftInset - Theme.spacingXL * 2)

        Repeater {
            model: toasts

            delegate: Rectangle {
                id: toastRow
                width: stack.width
                height: contentRow.implicitHeight + Theme.spacingMD * 2
                color: Theme.text
                radius: Theme.radiusMD
                opacity: 0
                y: 0

                property int rowIndex: index
                property string rowKind: kind
                property string rowMessage: message

                Accessible.role: Accessible.AlertMessage
                Accessible.name: rowMessage

                Component.onCompleted: opacity = 1

                Behavior on opacity {
                    NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                }

                Shadow { radius: Theme.radiusMD }

                RowLayout {
                    id: contentRow
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spacingLG
                    anchors.rightMargin: Theme.spacingLG
                    anchors.topMargin: Theme.spacingMD
                    anchors.bottomMargin: Theme.spacingMD
                    spacing: Theme.spacingSM

                    Rectangle {
                        visible: toastRow.rowKind === "success" || toastRow.rowKind === "danger"
                        width: 6
                        height: 6
                        radius: 3
                        color: root.stripeColor(toastRow.rowKind)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: toastRow.rowMessage
                        color: Theme.background
                        font.pixelSize: Theme.fontMD
                        font.family: Theme.fontFamily
                        wrapMode: Text.WordWrap
                    }
                }

                Timer {
                    interval: 4000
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
