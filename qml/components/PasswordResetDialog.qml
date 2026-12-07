import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Sign in > "Forgot your password?": first the email, to which Gigvanta
// sends a code; then the code and a new password, which signs in.
// openWith(email) starts with the email from the Sign in form.
MwDialog {
    id: dialog
    objectName: "passwordResetDialog"

    // "email": asking for the address; "code": the code and new password.
    property string step: "email"
    property string sentTo: ""
    property bool _waiting: false

    function openWith(email) {
        // A sign-in's bot check still waiting ends here: "Send code" would
        // stay off for it with no way to cancel it.
        App.online.cancelHumanCheck();
        step = "email";
        sentTo = "";
        emailField.text = email || "";
        codeField.text = "";
        newField.text = "";
        repeatField.text = "";
        _waiting = false;
        open();
    }

    title: step === "email" ? "Reset your password" : "Choose a new password"
    body: step === "email"
          ? "Enter the email you signed up with. We'll email you a code to choose a new password."
          : sentTo
    confirmText: _waiting ? "Please wait…" : step === "email" ? "Send code" : "Set password and sign in"
    closeOnAccept: false
    confirmEnabled: !_waiting && !App.online.humanCheckPending && (step === "email"
                                  ? emailField.text.indexOf("@") > 0
                                  : codeField.text.trim().length > 0 && newField.text.length >= 8
                                    && repeatField.text === newField.text)

    // Closed (Cancel, Escape) while the bot check waits: the check ends with
    // it, or it went on waiting unseen and could still go through later. On
    // aboutToHide, before `opened` turns false: Sign in behind must not show
    // the check as its own, even for a moment.
    onAboutToHide: {
        if (_waiting && App.online.humanCheckPending) {
            App.online.cancelHumanCheck();
            _waiting = false;
        }
    }

    onAccepted: {
        errorText = "";
        _waiting = true;
        if (step === "email") App.account.sendPasswordReset(emailField.text);
        else App.account.resetPassword(emailField.text, codeField.text, newField.text);
    }

    Connections {
        target: App.account
        function onDone(action, message) {
            if (!dialog._waiting) return;
            if (action === "resetSent") {
                dialog._waiting = false;
                dialog.sentTo = message + " Enter the code from it and your new password.";
                dialog.step = "code";
                codeField.field.forceActiveFocus(Qt.TabFocusReason);
            } else if (action === "reset") {
                dialog._waiting = false;
                dialog.finish();
            }
        }
        function onFailed(action, reason) {
            if (!dialog._waiting || (action !== "resetSent" && action !== "reset")) return;
            dialog._waiting = false;
            dialog.errorText = reason;
        }
    }

    HumanCheckNotice {
        objectName: "resetHumanCheck"
        waiting: dialog._waiting
    }
    MwTextField {
        id: emailField
        objectName: "resetEmail"
        visible: dialog.step === "email"
        Layout.fillWidth: true
        labelText: "Email"
        placeholder: "email@example.com"
        hint: ""
    }
    MwTextField {
        id: codeField
        objectName: "resetCode"
        visible: dialog.step === "code"
        Layout.fillWidth: true
        labelText: "Code from the email"
        hint: ""
    }
    MwTextField {
        id: newField
        objectName: "resetNewPassword"
        visible: dialog.step === "code"
        Layout.fillWidth: true
        labelText: "New password"
        placeholder: "At least 8 characters"
        password: true
    }
    MwTextField {
        id: repeatField
        objectName: "resetRepeatPassword"
        visible: dialog.step === "code"
        Layout.fillWidth: true
        labelText: "New password again"
        password: true
        errorText: text.length > 0 && newField.text.length > 0 && text !== newField.text
                   ? "The two passwords aren't the same." : ""
    }
    TextButton {
        objectName: "resetSendAgain"
        visible: dialog.step === "code"
        text: "Didn't get it? Send a new code"
        link: true
        fontSize: Theme.fontSM
        onClicked: {
            dialog.errorText = "";
            dialog._waiting = true;
            App.account.sendPasswordReset(emailField.text);
        }
    }
}
