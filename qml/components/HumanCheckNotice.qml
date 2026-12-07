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

    // Read out as it appears, and the keyboard lands on Cancel (the form's
    // button can't be used meanwhile).
    onVisibleChanged: if (visible) cancelButton.forceActiveFocus(Qt.OtherFocusReason)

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
