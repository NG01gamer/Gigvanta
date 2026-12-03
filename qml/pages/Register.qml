import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root
    anchors.fill: parent

    property string role: "worker"
    signal gotoLogin()

    readonly property int thisYear: new Date().getFullYear()
    readonly property int minAge: App.settings.minAgeAllowed

    function validate() {
        var ok = true;
        formError.text = "";
        if (nameInput.text.trim().length < 2) {
            nameInput.errorText = "Enter your full name";
            ok = false;
        } else {
            nameInput.errorText = "";
        }
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(emailInput.text.trim())) {
            emailInput.errorText = "Enter a valid email address";
            ok = false;
        } else {
            emailInput.errorText = "";
        }
        if (passwordInput.text.length < 8) {
            passwordInput.errorText = "Use at least 8 characters";
            ok = false;
        } else {
            passwordInput.errorText = "";
        }
        if (root.role === "worker") {
            var year = parseInt(birthInput.text, 10);
            if (isNaN(year) || year < root.thisYear - 100 || year > root.thisYear) {
                birthInput.errorText = "Enter the year you were born, e.g. 2008";
                ok = false;
            } else if (root.thisYear - year - 1 < root.minAge) {
                birthInput.errorText = "You need to be at least " + root.minAge + " to join as a worker";
                ok = false;
            } else {
                birthInput.errorText = "";
            }
        }
        return ok;
    }

    function submit() {
        if (!validate()) return;
        var year = root.role === "worker" ? parseInt(birthInput.text, 10) : 0;
        formError.text = "";
        if (App.online.available)
            App.online.createAccount(nameInput.text, emailInput.text, passwordInput.text, root.role, year);
        else
            App.auth.registerUser(nameInput.text, emailInput.text, passwordInput.text, root.role, year);
    }

    Connections {
        target: App.auth
        function onRegisterFailed(reason) { formError.text = reason; }
    }
    Connections {
        target: App.online
        function onAccountCreationFailed(reason) { formError.text = reason; }
        function onConfirmEmail(email) {
            formError.color = Theme.success;
            formError.text = "Almost done: open the link we sent to " + email + ", then sign in.";
        }
    }

    Card {
        id: card
        width: 480
        anchors.centerIn: parent

        ColumnLayout {
            width: parent.width
            spacing: Theme.spacingLG

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.spacingMD
                Logo { size: 36; Layout.preferredWidth: 36; Layout.preferredHeight: 36 }
                Text {
                    textFormat: Text.PlainText
                    text: "Create your account"
                    color: Theme.text
                    font.pixelSize: Theme.fontXL
                    font.family: Theme.headingFamily
                    font.bold: true
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingSM
                Text {
                    textFormat: Text.PlainText
                    text: "I want to"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingMD
                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1   // equal halves whatever the labels
                        text: "Find work"
                        selected: root.role === "worker"
                        onClicked: root.role = "worker"
                    }
                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        text: "Hire people"
                        selected: root.role === "employer"
                        onClicked: root.role = "employer"
                    }
                }
            }

            MwTextField {
                id: nameInput
                Layout.fillWidth: true
                labelText: root.role === "worker" ? "Full name" : "Name or organisation"
                placeholder: root.role === "worker" ? "Eva Nováková" : "Café Letná"
            }

            MwTextField {
                id: emailInput
                Layout.fillWidth: true
                labelText: "Email"
                placeholder: "email@example.com"
            }

            MwTextField {
                id: passwordInput
                Layout.fillWidth: true
                labelText: "Password"
                placeholder: "At least 8 characters"
                password: true
            }

            MwTextField {
                id: birthInput
                Layout.fillWidth: true
                visible: root.role === "worker"
                labelText: "Year of birth"
                placeholder: String(root.thisYear - 18)
                validator: IntValidator { bottom: 1900; top: root.thisYear }
            }

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                visible: root.role === "worker"
                text: "Workers must be at least " + root.minAge + ". We count your age as of 1 January and show only jobs you're allowed to do."
                color: Theme.textMuted
                font.pixelSize: Theme.fontXS
                wrapMode: Text.WordWrap
            }

            Text {
                textFormat: Text.PlainText
                id: formError
                Layout.fillWidth: true
                visible: text.length > 0
                color: Theme.danger
                font.pixelSize: Theme.fontSM
                wrapMode: Text.WordWrap
            }

            PrimaryButton {
                Layout.fillWidth: true
                text: App.online.working ? "Creating your account…" : "Create account"
                loading: App.online.working
                enabled: !App.online.working
                onClicked: root.submit()
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.spacingXS

                Text {
                    textFormat: Text.PlainText
                    text: "Already have an account?"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                }
                Text {
                    textFormat: Text.PlainText
                    text: "Sign in"
                    color: Theme.accent
                    font.pixelSize: Theme.fontSM
                    font.bold: true
                    TapHandler { onTapped: root.gotoLogin() }
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                }
            }
        }
    }
}
