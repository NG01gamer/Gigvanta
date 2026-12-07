import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Shown while Gigvanta waits for Cloudflare's bot check, which the person
// passes in their web browser (a sign-in, sign-up, password check or reset
// the server takes only with it). Cancel stops waiting; the form then says
// the check was cancelled.
Rectangle {
    id: root
    objectName: "humanCheckNotice"

    // Whether the request waiting for the check is this form's (a dialog
    // over the form shows its own notice).
    property bool waiting: true

    visible: App.online.humanCheckPending && waiting
    Layout.fillWidth: true
    implicitHeight: row.implicitHeight + Theme.spacingMD * 2
    radius: Theme.radiusSM
    color: Theme.accentSoft
    border.width: 1
    border.color: Theme.border

    // Where the keyboard goes when the check ends while it is on Cancel
    // (the form's button, usually); when that can't take it, the next
    // control that can.
    property Item returnFocus: null

    // Read out as it appears, and the keyboard lands on Cancel (the form's
    // button can't be used meanwhile). When it goes, focus must not stay on
    // the hidden Cancel: a screen reader was left on nothing, and Space
    // pressed a button no one could see. It moves a moment later, once the
    // form's button is on again.
    onVisibleChanged: {
        if (visible) cancelButton.forceActiveFocus(Qt.OtherFocusReason);
        else if (cancelButton.activeFocus) Qt.callLater(root._giveBackFocus);
    }

    function _usable(item) {
        return item && item.visible && item.enabled && item.activeFocusOnTab;
    }
    function _giveBackFocus() {
        if (root.visible || !cancelButton.activeFocus) return;
        let next = root.returnFocus;
        if (!_usable(next)) {
            next = cancelButton.nextItemInFocusChain(true);
            for (let i = 0; i < 50 && next && next !== cancelButton && !_usable(next); ++i)
                next = next.nextItemInFocusChain(true);
        }
        if (_usable(next)) next.forceActiveFocus(Qt.TabFocusReason);
    }

    RowLayout {
        id: row
        anchors.fill: parent
        anchors.margins: Theme.spacingMD
        spacing: Theme.spacingMD

        Text {
            textFormat: Text.PlainText
            objectName: "humanCheckText"
            Layout.fillWidth: true
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
            text: "Finish the check in your browser, then come back."
            color: Theme.text
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
        }

        SecondaryButton {
            id: cancelButton
            objectName: "humanCheckCancel"
            compact: true
            text: "Cancel"
            accessibleName: "Cancel the bot check"
            onClicked: App.online.cancelHumanCheck()
        }
    }
}
