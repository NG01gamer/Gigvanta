import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root
    anchors.fill: parent

    // Public API
    property alias emailField: emailInput
    property alias passwordField: passwordInput
    signal gotoRegister()

    // With a server configured, the form signs in to an online account and the
    // demo buttons explore offline demo data; without one it's all local.
    readonly property bool online: App.online.available

    function isValid() {
        return emailInput.text.indexOf("@") >= 0 && passwordInput.text.length >= 4 && !App.online.working;
    }

    function submit() {
        if (!isValid()) return;
        formError.text = "";
        App.settings.lastEmail = emailInput.text;
        if (root.online) App.online.signIn(emailInput.text, passwordInput.text);
        else App.auth.login(emailInput.text, passwordInput.text);
    }

    Connections {
        target: App.auth
        function onLoginSucceeded(userId) {
            App.settings.lastEmail = emailInput.text;
        }
    }
    Connections {
        target: App.online
        function onSignInFailed(reason) { formError.text = reason; }
    }

    Card {
        id: card
        width: 480
        anchors.centerIn: parent

        ColumnLayout {
            id: col
            width: parent.width
            spacing: Theme.spacingLG

            // Logo
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.spacingMD

                Logo {
                    size: 44
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                }
                Text {
                    textFormat: Text.PlainText
                    text: "MicroWork"
                    color: Theme.text
                    font.pixelSize: Theme.fontXXL
                    font.family: Theme.headingFamily
                    font.bold: true
                }
            }

            Text {
                textFormat: Text.PlainText
                Layout.alignment: Qt.AlignHCenter
                text: root.online ? "Sign in to see jobs and people near you" : "Welcome back"
                color: Theme.textMuted
                font.pixelSize: Theme.fontMD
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
                placeholder: "Your password"
                password: true
                onAccepted: root.submit()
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
                text: App.online.working ? "Signing in…" : "Sign in"
                loading: App.online.working
                enabled: root.isValid()
                onClicked: root.submit()
            }

            Text {
                textFormat: Text.PlainText
                Layout.alignment: Qt.AlignHCenter
                text: root.online ? "Or explore with demo data (offline)" : "Try a demo account"
                color: Theme.textMuted
                font.pixelSize: Theme.fontXS
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.spacingSM

                SecondaryButton {
                    text: "Worker 1"
                    onClicked: App.auth.loginAsDemo("worker1")
                }
                SecondaryButton {
                    text: "Worker 2"
                    onClicked: App.auth.loginAsDemo("worker2")
                }
                SecondaryButton {
                    text: "Employer 1"
                    onClicked: App.auth.loginAsDemo("employer1")
                }
                SecondaryButton {
                    text: "Employer 2"
                    onClicked: App.auth.loginAsDemo("employer2")
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.spacingXS

                Text {
                    textFormat: Text.PlainText
                    text: "Don't have an account?"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                }
                Text {
                    textFormat: Text.PlainText
                    id: registerLink
                    text: "Register"
                    color: Theme.accent
                    font.pixelSize: Theme.fontSM
                    font.bold: true
                    TapHandler {
                        onTapped: root.gotoRegister()
                    }
                    HoverHandler {
                        cursorShape: Qt.PointingHandCursor
                    }
                }
            }

            Text {
                textFormat: Text.PlainText
                Layout.alignment: Qt.AlignHCenter
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: root.online ? "Demo accounts use sample data that stays on this computer."
                                  : "All jobs, reviews and earnings shown are demonstration data."
                color: Theme.textMuted
                font.pixelSize: Theme.fontXS
            }
        }
    }
}
