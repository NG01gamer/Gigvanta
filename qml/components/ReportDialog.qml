import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Report a job, user, message, post, comment or review. Call openFor("job", id, "this job").
MwDialog {
    id: dialog
    objectName: "reportDialog"

    property string targetKind: "job"
    property int targetId: 0
    property string subject: "this job"
    property int reasonIndex: -1
    // Something already reported can't be reported again: say so up front
    // instead of letting them fill in the form and refusing it on Send.
    property bool alreadyReported: false
    property bool _waiting: false
    readonly property int maxDetails: 1000

    readonly property var reasons: [
        "Scam, or asks me to pay money",
        "Unsafe or unsuitable for young people",
        "Inappropriate or offensive",
        "Pay or details are misleading",
        "Something else"
    ]

    function openFor(kind, id, what) {
        targetKind = kind;
        targetId = id;
        subject = what;
        reasonIndex = -1;
        details.text = "";
        alreadyReported = App.safety.hasReported(kind, id);
        open();
    }

    title: alreadyReported ? "You've already reported " + subject : "Report " + subject
    // Exactly what a report does (SafetyService, and online the server's
    // 20261211000000_youth_safety.sql). Offline (the demo) there are no
    // moderators: reports only act on this computer.
    readonly property bool _online: App.online.active
    readonly property string _effect: {
        switch (targetKind) {
        case "job":
            return "When three different people report a job, it is hidden from job search at once (its employer "
                   + "and the people who already applied still see it). It takes no new applications or hires, and "
                   + "its employer can't edit or delete it"
                   + (_online ? " until a Gigvanta moderator has reviewed it." : ".")
                   + " Work already agreed can still be finished.";
        case "post":
        case "comment":
            return "When three different people report it, it is hidden from everyone but its author"
                   + (_online ? " until a Gigvanta moderator has reviewed it." : ".");
        case "review":
            return "When three different people report a review, it is hidden from everyone but whoever wrote it"
                   + (_online ? " until a Gigvanta moderator has reviewed it." : ".");
        case "message":
            return "The message is hidden from you straight away. When three different people report someone or their "
                   + "messages, that account can't message anyone under 18"
                   + (_online ? " until a Gigvanta moderator has reviewed the reports." : ".");
        default:
            return "When three different people report someone or their messages, that account can't message "
                   + "anyone under 18" + (_online ? " until a Gigvanta moderator has reviewed the reports." : ".")
                   + " To stop them contacting you now, block them.";
        }
    }
    body: alreadyReported
          ? "Thanks, your report is stored with your account. Each person can report something once."
          : (_online ? "Your report goes to Gigvanta's moderators. " : "Your report is saved on this computer. ") + _effect
    confirmText: alreadyReported ? "OK" : "Send report"
    cancelText: alreadyReported ? "" : "Cancel"
    danger: !alreadyReported
    confirmEnabled: alreadyReported || (reasonIndex >= 0 && details.text.trim().length <= maxDetails)
    // A refused report keeps the dialog open with what they wrote.
    closeOnAccept: false

    onAccepted: {
        if (alreadyReported) { finish(); return; }
        _waiting = true;
        errorText = "";
        if (App.safety.report(targetKind, targetId, reasons[reasonIndex], details.text)) finish();
        _waiting = false;
    }

    Connections {
        target: App.safety
        function onFailed(reason) { if (dialog._waiting) dialog.errorText = reason; }
    }

    ButtonGroup { id: reasonGroup }

    Repeater {
        model: dialog.alreadyReported ? [] : dialog.reasons
        delegate: RadioButton {
            id: option
            required property string modelData
            required property int index
            Layout.fillWidth: true
            ButtonGroup.group: reasonGroup
            checked: dialog.reasonIndex === index
            onClicked: dialog.reasonIndex = index
            text: modelData
            leftPadding: Theme.spacingMD
            rightPadding: Theme.spacingMD
            topPadding: 9
            bottomPadding: 9
            hoverEnabled: true
            // The chosen reason is tinted accentSoft, like a selected row.
            background: Rectangle {
                radius: Theme.radiusSM
                color: option.checked ? Theme.accentSoft : option.hovered ? Theme.hover : "transparent"
                Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            }

            indicator: Rectangle {
                x: option.leftPadding
                y: (option.height - height) / 2
                width: 18; height: 18; radius: 9
                color: "transparent"
                border.width: option.checked ? 2 : 1
                border.color: option.checked ? Theme.indicator : Theme.borderStrong
                Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                Rectangle {
                    anchors.centerIn: parent
                    width: 8; height: 8; radius: 4
                    color: Theme.indicator
                    scale: option.checked ? 1 : 0
                    Behavior on scale { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                }
            }
            FocusRing { target: option; show: option.visualFocus; targetRadius: Theme.radiusSM }
            contentItem: Text {
                textFormat: Text.PlainText
                leftPadding: option.indicator.width + Theme.spacingMD
                text: option.text
                color: Theme.text
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontMD
                font.weight: option.checked ? Font.Medium : Font.Normal
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.Wrap
            }
        }
    }

    MwTextArea {
        id: details
        visible: !dialog.alreadyReported
        Layout.fillWidth: true
        labelText: "Details (optional)"
        placeholder: "What happened?"
        errorText: text.trim().length > dialog.maxDetails
                   ? "Keep the details to " + dialog.maxDetails + " characters or fewer (" + text.trim().length + " now)."
                   : ""
    }

    // Where to get help at once: moderators read reports, they can't send help.
    // Also when it was reported already: someone back because it goes on needs the numbers most.
    HelpLine {}
}
