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

    // Each check returns the field's error ("" when fine). A shown error is
    // re-checked as the field is edited, so it goes away once it's fixed.
    function nameError() {
        return nameInput.text.trim().length < 2 ? "Enter your full name" : "";
    }
    function emailError() {
        return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(emailInput.text.trim()) ? "" : "Enter a valid email address";
    }
    function passwordError() {
        return passwordInput.text.length < 8 ? "Use at least 8 characters" : "";
    }
    function birthError() {
        if (root.role !== "worker") return "";
        var year = parseInt(birthInput.text, 10);
        if (isNaN(year) || year < root.thisYear - 100 || year > root.thisYear)
            return "Enter the year you were born, e.g. 2008";
        if (root.thisYear - year - 1 < root.minAge)
            return "You need to be at least " + root.minAge + " to join as a worker";
        return "";
    }

    function validate() {
        formError.text = "";
        nameInput.errorText = nameError();
        emailInput.errorText = emailError();
        passwordInput.errorText = passwordError();
        birthInput.errorText = birthError();
        return nameInput.errorText === "" && emailInput.errorText === ""
            && passwordInput.errorText === "" && birthInput.errorText === "";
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

    Rectangle { anchors.fill: parent; color: Theme.background }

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
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        RowLayout {
            id: layout
            width: Math.min(960, flick.width - Theme.spacing3XL * 2)
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacing4XL

            // ----- Left: wordmark and what happens next -----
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
                    Layout.topMargin: Theme.spacingXXL
                    text: root.role === "worker"
                          ? "Find small jobs in Prague, apply and message the people who post them."
                          : "Post a small job in Prague and message the people who apply."
                    color: Theme.text
                    font.pixelSize: Theme.fontXL
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.WordWrap
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingXL
                    text: "MicroWork doesn't handle payments or check employers. You agree on pay directly with each other."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.WordWrap
                }
            }

            // ----- Right: the form -----
            Card {
                id: card
                Layout.preferredWidth: 400
                Layout.maximumWidth: 400
                Layout.alignment: Qt.AlignTop

                ColumnLayout {
                    width: parent.width
                    spacing: Theme.spacingLG

                    Text {
                        textFormat: Text.PlainText
                        text: "Create your account"
                        color: Theme.text
                        font.pixelSize: Theme.fontXL
                        font.family: Theme.headingFamily
                        font.weight: Font.DemiBold
                        font.letterSpacing: Theme.tracking(Theme.fontXL)
                        Accessible.role: Accessible.Heading
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingXS
                        Text {
                            textFormat: Text.PlainText
                            text: "I want to"
                            color: Theme.text
                            font.pixelSize: Theme.fontSM
                            font.weight: Font.Medium
                            font.family: Theme.fontFamily
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingSM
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
                        onTextChanged: if (errorText.length > 0) errorText = root.nameError()
                        onAccepted: root.submit()
                        Layout.fillWidth: true
                        labelText: root.role === "worker" ? "Full name" : "Name or organisation"
                        placeholder: root.role === "worker" ? "Eva Nováková" : "Café Letná"
                    }

                    MwTextField {
                        id: emailInput
                        onTextChanged: if (errorText.length > 0) errorText = root.emailError()
                        onAccepted: root.submit()
                        Layout.fillWidth: true
                        labelText: "Email"
                        placeholder: "email@example.com"
                    }

                    MwTextField {
                        id: passwordInput
                        onTextChanged: if (errorText.length > 0) errorText = root.passwordError()
                        onAccepted: root.submit()
                        Layout.fillWidth: true
                        labelText: "Password"
                        placeholder: "At least 8 characters"
                        password: true
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: root.role === "worker"
                        spacing: Theme.spacingXS
                        MwTextField {
                            id: birthInput
                            onTextChanged: if (errorText.length > 0) errorText = root.birthError()
                            onAccepted: root.submit()
                            Layout.fillWidth: true
                            labelText: "Year of birth"
                            placeholder: String(root.thisYear - 18)
                            validator: IntValidator { bottom: 1900; top: root.thisYear }
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: "Workers must be at least " + root.minAge + ". We count your age as of 1 January and show only jobs you're allowed to do."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontXS
                            font.family: Theme.fontFamily
                            wrapMode: Text.WordWrap
                        }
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

                    // Online profiles are public by default; say so before the account exists.
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        visible: App.online.available
                        text: root.role === "worker"
                              ? "Your account is stored online. Your name, profile, reviews and posts are public on the web, also to people who aren't signed in. To show only your first name and initial and stay off the website, turn on Private profile in Settings."
                              : "Your account is stored online. Your name, profile, open jobs, reviews and posts are public on the web, also to people who aren't signed in."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontXS
                        font.family: Theme.fontFamily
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
                        spacing: Theme.spacingXS
                        Text {
                            textFormat: Text.PlainText
                            text: "Already have an account?"
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                        }
                        TextButton {
                            text: "Sign in"
                            fontSize: Theme.fontSM
                            onClicked: root.gotoLogin()
                        }
                    }
                }
            }
        }
    }
}
