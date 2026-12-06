import QtQuick
import QtQuick.Layouts
import MicroWork

// Short confirmation messages, stacked at the bottom-left of the content
// area (`leftInset` skips the sidebar, `bottomInset` a control the page keeps
// at the bottom, like the message composer). Dark: a raised surface with a
// hairline; light: an ink panel (Theme.inverseSurface). Every toast leads
// with a small square: lime for information, mint / coral for success /
// danger (all >= 3:1 on either fill). Each toast fades and rises in and
// fades out.
Item {
    id: root
    anchors.fill: parent

    property int leftInset: 0
    property int bottomInset: 0

    function show(message, kind) {
        var k = kind === undefined || kind === null || kind === "" ? "info" : kind;
        while (toasts.count >= 4) {
            toasts.remove(0);
        }
        toasts.append({ "message": String(message), "kind": String(k), "uid": ++root._lastUid });
    }

    // Says `message` to a screen reader without showing anything: for news
    // that is already on screen for everyone else (a message that arrived in
    // the open conversation, your own message sent). A toast says it to both.
    // Several at once (messages that came in with one sync) are said
    // together, once: a screen reader reads the text when it gets to the
    // announcement, after this returns, so each one replacing the last meant
    // only the last was heard, as many times as there were.
    function announce(message) {
        const m = String(message);
        if (m.length === 0) return;
        if (root._pending.length === 0) Qt.callLater(root._sayPending);
        root._pending = root._pending.concat([m]);
    }
    property var _pending: []
    function _sayPending() {
        const text = root._pending.join(". ");
        root._pending = [];
        liveRegion.visible = false;   // shown again, so it is read again
        liveRegion.text = text;
        liveRegion.visible = text.length > 0;
        liveRegionTimer.restart();
    }

    // Drops every toast on screen, e.g. a sign-in error once sign-in worked.
    function clear() {
        toasts.clear();
    }

    ListModel {
        id: toasts
    }

    // Draws nothing; an alert appearing is what a screen reader speaks. It
    // goes away after a while, so screen-reader review doesn't find old news.
    Item {
        id: liveRegion
        objectName: "liveRegion"
        property string text: ""
        visible: false
        width: 1
        height: 1
        Accessible.role: Accessible.AlertMessage
        Accessible.name: text
        Timer { id: liveRegionTimer; interval: 6000; onTriggered: liveRegion.visible = false }
    }
    property int _lastUid: 0

    function _removeUid(uid) {
        for (let i = 0; i < toasts.count; ++i)
            if (toasts.get(i).uid === uid) { toasts.remove(i); return; }
    }

    readonly property color fill: Theme.dark ? Theme.surface : Theme.inverseSurface
    readonly property color ink: Theme.dark ? Theme.text : Theme.inverseText

    // Marker colour per kind. Both fills are dark, so the dark theme's
    // status colours read on either.
    function stripeColor(kind) {
        if (kind === "success") return "#6FD9B4";
        if (kind === "danger") return "#FF8A7A";
        return Theme.accent;
    }

    Column {
        id: stack
        objectName: "toastStack"
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.leftInset + Theme.spacingXL
        anchors.bottomMargin: Theme.spacingXL + root.bottomInset
        Behavior on anchors.bottomMargin { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        spacing: Theme.spacingSM
        width: Math.min(380, root.width - root.leftInset - Theme.spacingXL * 2)

        Repeater {
            model: toasts
            // A toast taken away early (clear(), or a fifth one pushing the
            // oldest out) stops its timer and animations at once: its fade
            // out used to finish on a removed delegate and log "Attempted to
            // evaluate an expression in an invalid context".
            onItemRemoved: function (index, item) { item.retire(); }

            delegate: Rectangle {
                id: toastRow
                width: stack.width
                height: contentRow.implicitHeight + Theme.spacingMD * 2 + 2
                color: root.fill
                radius: Theme.radiusSM
                border.width: Theme.dark ? Theme.hairline : 0
                border.color: Theme.border
                opacity: 0

                property int rowUid: uid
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
                        color: root.ink
                        font.pixelSize: Theme.fontMD
                        font.weight: Font.Medium
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }
                }

                property bool _retired: false
                function retire() { _retired = true; dismissTimer.stop(); enter.stop(); leave.stop(); }
                function dismiss() { if (!_retired) leave.start(); }

                Timer {
                    id: dismissTimer
                    interval: 4000
                    running: true
                    repeat: false
                    onTriggered: toastRow.dismiss()
                }
                SequentialAnimation {
                    id: leave
                    NumberAnimation { target: toastRow; property: "opacity"; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                    ScriptAction {
                        // By id: earlier toasts may have gone meanwhile, so
                        // the row's index then pointed at another toast.
                        script: root._removeUid(toastRow.rowUid)
                    }
                }
            }
        }
    }
}
