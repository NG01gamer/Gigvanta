import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Sign-in: on the page background, a left column with the wordmark and one
// plain sentence about MicroWork, the 400px form surface on the right, and
// the demo accounts as a short list of text links under the form.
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

    readonly property var demoAccounts: [
        { key: "worker1",   name: "Eva Novák",              role: "worker" },
        { key: "worker2",   name: "Jakub Horák",            role: "worker" },
        { key: "employer1", name: "Prague Language School", role: "employer" },
        { key: "employer2", name: "Café Novák",             role: "employer" }
    ]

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

    Rectangle { anchors.fill: parent; color: Theme.background }

    // Theme switch in the corner, so the choice can be made before signing in.
    ThemeSwitch {
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: Theme.spacingXL
        z: 1
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: Math.max(height, layout.implicitHeight + Theme.spacing3XL * 2)
        boundsBehavior: Flickable.StopAtBounds
        clip: true

        RowLayout {
            id: layout
            width: Math.min(960, flick.width - Theme.spacing3XL * 2)
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacing4XL

            // ----- Left: wordmark and one sentence -----
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                Layout.topMargin: Theme.spacingXL
                spacing: 0

                RowLayout {
                    spacing: Theme.spacingMD
                    Logo { size: 36; Layout.preferredWidth: 36; Layout.preferredHeight: 36 }
                    Text {
                        textFormat: Text.PlainText
                        text: "MicroWork"
                        color: Theme.text
                        font.pixelSize: Theme.fontXL
                        font.family: Theme.headingFamily
                        font.weight: Font.Bold
                        font.letterSpacing: Theme.tracking(Theme.fontXL)
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing3XL
                    text: "Small jobs in Prague for students and young people."
                    color: Theme.text
                    font.pixelSize: Theme.fontHero
                    font.family: Theme.headingFamily
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(Theme.fontHero)
                    lineHeight: 1.0
                    wrapMode: Text.WordWrap
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingLG
                    text: "Tutoring, dog walking, help at events: find work near you, or post a job and message the people who apply."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontLG
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.WordWrap
                }

                Rectangle {
                    Layout.topMargin: Theme.spacingXXL
                    Layout.preferredWidth: 48
                    Layout.preferredHeight: 2
                    color: Theme.accent
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingLG
                    text: root.online ? "Demo accounts use sample data that stays on this computer."
                                      : "All jobs, reviews and earnings shown are demonstration data. No real payments."
                    color: Theme.textFaint
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                    wrapMode: Text.WordWrap
                }
            }

            // ----- Right: form + demo accounts -----
            ColumnLayout {
                Layout.preferredWidth: 400
                Layout.maximumWidth: 400
                Layout.alignment: Qt.AlignTop
                spacing: Theme.spacingXL

                Card {
                    id: card
                    Layout.fillWidth: true

                    ColumnLayout {
                        id: col
                        width: parent.width
                        spacing: Theme.spacingLG

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingXS
                            Text {
                                textFormat: Text.PlainText
                                text: "Sign in"
                                color: Theme.text
                                font.pixelSize: Theme.fontXL
                                font.family: Theme.headingFamily
                                font.weight: Font.DemiBold
                                font.letterSpacing: Theme.tracking(Theme.fontXL)
                                Accessible.role: Accessible.Heading
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: root.online ? "Use your MicroWork account to see jobs and people near you."
                                                  : "Use the email and password you registered with."
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                                wrapMode: Text.WordWrap
                            }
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
                            font.family: Theme.fontFamily
                            wrapMode: Text.WordWrap
                        }

                        PrimaryButton {
                            Layout.fillWidth: true
                            text: App.online.working ? "Signing in…" : "Sign in"
                            loading: App.online.working
                            enabled: root.isValid()
                            onClicked: root.submit()
                        }

                        RowLayout {
                            spacing: Theme.spacingXS
                            Text {
                                textFormat: Text.PlainText
                                text: "No account yet?"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            TextButton {
                                id: registerLink
                                text: "Create one"
                                fontSize: Theme.fontSM
                                onClicked: root.gotoRegister()
                            }
                        }
                    }
                }

                // Demo accounts
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.online ? "Or explore offline with a demo account" : "Try a demo account"
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.weight: Font.DemiBold
                        font.family: Theme.fontFamily
                    }
                    Divider { Layout.fillWidth: true; Layout.topMargin: Theme.spacingSM }

                    Repeater {
                        model: root.demoAccounts
                        delegate: ColumnLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 0
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                Layout.bottomMargin: 2
                                spacing: Theme.spacingSM
                                TextButton {
                                    text: modelData.name
                                    fontSize: Theme.fontSM
                                    onClicked: App.auth.loginAsDemo(modelData.key)
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    textFormat: Text.PlainText
                                    text: modelData.role
                                    color: Theme.textFaint
                                    font.pixelSize: Theme.fontSM
                                    font.family: Theme.fontFamily
                                }
                            }
                            Divider { Layout.fillWidth: true }
                        }
                    }
                }
            }
        }
    }
}
