import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Settings > account: change the password or email, or delete the account.
// openFor("password" | "email" | "delete"). Each asks for the password; a
// refusal (wrong password, email taken, offline) stays open with what was
// typed and says why. What worked is shown as a toast by the page.
MwDialog {
    id: dialog
    objectName: "accountDialog"

    property string mode: "password"
    readonly property bool online: App.online.active
    // Waiting for the answer to this dialog's request.
    property bool _waiting: false

    signal succeeded(string message)

    // What deleting the account removes and what is kept, for an account
    // online or on this computer only. Only employers send ID documents.
    function deleteText(onlineAccount, role) {
        if (!onlineAccount)
            return "Your profile, jobs, applications, messages, reviews and posts are deleted from this computer. "
                   + "This can't be undone. Download your data first if you want a copy.";
        return "Your profile, jobs, applications, messages, reviews, posts and everything else in your account are "
               + "deleted from Gigvanta's server straight away, and from this computer. This can't be undone. "
               + "Download your data first if you want a copy. People you were in touch with see \"Former member\" "
               + "instead of your name. Reports you made or that were made about you, anything reported (also "
               + "what others wrote in your chats and under your posts), and an adult's chats with under-18s are "
               + "kept without your name for up to a year, longer only while a report about them is open, so "
               + "Gigvanta's moderators can keep people safe. Only they can read them. "
               + (role === "employer" ? "ID documents you sent for verification are deleted within two days. " : "")
               + "Gigvanta also keeps a one-way fingerprint of your email, and moderators' decisions stay in "
               + "their log.";
    }

    function openFor(what) {
        // A bot check still waiting for another request ends here: the
        // button would stay off for it with no way to cancel it.
        App.online.cancelHumanCheck();
        mode = what;
        currentField.text = "";
        newField.text = "";
        repeatField.text = "";
        emailField.text = "";
        confirmField.text = "";
        _waiting = false;
        open();
    }

    title: mode === "password" ? "Change password"
         : mode === "email" ? "Change email"
         : "Delete your account?"
    body: mode === "password"
          ? (online ? "Other computers signed in to your account will have to sign in again with the new password."
                    : "This account is kept on this computer, so the new password works here.")
          : mode === "email"
          ? (online ? "You sign in with your email. Gigvanta may send a link to the new address to confirm it first."
                    : "You sign in with your email. This account is kept on this computer only.")
          : deleteText(online, App.session.currentUserRole)
    confirmText: _waiting ? "Please wait…"
               : mode === "password" ? "Change password"
               : mode === "email" ? "Change email"
               : "Delete account"
    danger: mode === "delete"
    closeOnAccept: false
    confirmEnabled: !_waiting && !App.online.humanCheckPending && (mode === "password"
                    ? currentField.text.length > 0 && newField.text.length >= 8 && repeatField.text === newField.text
                    : mode === "email"
                    ? emailField.text.indexOf("@") > 0 && currentField.text.length > 0
                    : currentField.text.length > 0 && confirmField.text.trim().toUpperCase() === "DELETE")

    // Closed (Cancel, Escape) while the bot check waits: the check ends with
    // it, or it went on waiting unseen and could still change the password
    // or email later. On aboutToHide, before `opened` turns false.
    onAboutToHide: {
        if (_waiting && App.online.humanCheckPending) {
            App.online.cancelHumanCheck();
            _waiting = false;
        }
    }

    onAccepted: {
        errorText = "";
        _waiting = true;
        if (mode === "password") App.account.changePassword(currentField.text, newField.text);
        else if (mode === "email") App.account.changeEmail(emailField.text, currentField.text);
        else App.account.deleteAccount(currentField.text);
    }

    Connections {
        target: App.account
        function onDone(action, message) {
            if (!dialog._waiting || action !== dialog.mode) return;
            dialog._waiting = false;
            // A deleted account signs out; the window says so (Main.qml).
            if (dialog.mode !== "delete") dialog.succeeded(message);
            dialog.finish();
        }
        function onFailed(action, reason) {
            if (!dialog._waiting || action !== dialog.mode) return;
            dialog._waiting = false;
            dialog.errorText = reason;
        }
    }

    HumanCheckNotice {
        objectName: "accountHumanCheck"
        waiting: dialog._waiting
    }
    MwTextField {
        id: emailField
        objectName: "accountNewEmail"
        visible: dialog.mode === "email"
        Layout.fillWidth: true
        labelText: "New email"
        placeholder: "email@example.com"
        hint: ""
    }
    MwTextField {
        id: currentField
        objectName: "accountCurrentPassword"
        Layout.fillWidth: true
        labelText: dialog.mode === "password" ? "Current password" : "Your password"
        password: true
    }
    MwTextField {
        id: newField
        objectName: "accountNewPassword"
        visible: dialog.mode === "password"
        Layout.fillWidth: true
        labelText: "New password"
        placeholder: "At least 8 characters"
        password: true
    }
    MwTextField {
        id: repeatField
        objectName: "accountRepeatPassword"
        visible: dialog.mode === "password"
        Layout.fillWidth: true
        labelText: "New password again"
        password: true
        errorText: text.length > 0 && newField.text.length > 0 && text !== newField.text
                   ? "The two new passwords aren't the same." : ""
    }
    TextButton {
        objectName: "accountPrivacyLink"
        readonly property string page: App.online.websitePage("privacy")
        visible: dialog.mode === "delete" && dialog.online && page.length > 0
        text: "How Gigvanta handles your data"
        link: true
        onClicked: Qt.openUrlExternally(page)
    }
    MwTextField {
        id: confirmField
        objectName: "accountDeleteConfirm"
        visible: dialog.mode === "delete"
        Layout.fillWidth: true
        labelText: "Type DELETE to confirm"
        hint: ""
    }
}
