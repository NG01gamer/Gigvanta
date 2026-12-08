import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Sign-in, split in two on the page background. Left: the lockup with the
// slogan, one large statement of what Gigvanta is, a short line under it and
// the demo-data note at the foot, with the mark drawn large and faint behind.
// Right: the form on a Card, then the demo accounts as hairline rows. Both
// halves rise into place once (Theme motion tokens, so Reduce motion stops it).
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

    // Named as the accounts are now (a demo user may have renamed themselves).
    readonly property var demoAccounts: App.auth.demoAccounts()

    // Wide window: the display size; the 1024 minimum gets the hero size.
    readonly property bool roomy: width >= 1280
    readonly property int gutter: Theme.gutter(width)
    // Short window (the 700 px minimum): tighter padding so the form fits.
    readonly property bool compact: height < 820
    // The form starts below the theme switch (24 + 30 px) and centres when
    // there's room.
    readonly property int formTop: Theme.spacing3XL + Theme.spacingSM
    readonly property int statementSize: root.roomy ? Theme.fontDisplay : Theme.fontHero

    // The first field still to fill in: the password when the email is
    // filled in already (the last one used).
    function focusStart() {
        (emailInput.text.indexOf("@") >= 0 ? passwordInput : emailInput).field.forceActiveFocus(Qt.OtherFocusReason);
    }

    function isValid() {
        return emailInput.text.indexOf("@") >= 0 && passwordInput.text.length >= 4 && !App.online.working;
    }

    function submit() {
        if (!isValid()) {
            // Return in a field with something missing used to do nothing at
            // all; say what is missing (read out as it appears).
            if (App.online.working) return;
            if (emailInput.text.indexOf("@") < 0) {
                root.showError("Enter the email address you signed up with.");
                emailInput.field.forceActiveFocus(Qt.TabFocusReason);
            } else {
                root.showError("Enter your password. It has at least 4 characters.");
                passwordInput.field.forceActiveFocus(Qt.TabFocusReason);
            }
            return;
        }
        formError.text = "";
        App.settings.lastEmail = emailInput.text;
        if (root.online) App.online.signIn(emailInput.text, passwordInput.text);
        else App.auth.login(emailInput.text, passwordInput.text);
    }

    // Shown under the fields and read out by a screen reader, also when the
    // same message comes again.
    function showError(message) {
        formError.text = "";
        formError.text = message;
    }

    Connections {
        target: App.auth
        function onLoginSucceeded(userId) {
            App.settings.lastEmail = emailInput.text;
        }
    }
    Connections {
        target: App.online
        function onSignInFailed(reason) { root.showError(reason); }
    }

    // Fades and rises its item into place once, `step` beats after the page
    // opens. Every number comes from Theme, so Reduce motion makes it instant.
    component Reveal: Item {
        id: reveal
        property int step: 0
        default property alias content: holder.data
        implicitWidth: holder.childrenRect.width
        implicitHeight: holder.childrenRect.height
        opacity: 0
        Item {
            id: holder
            anchors.fill: parent
            transform: Translate { id: lift; y: Theme.motionOffset * 2 }
        }
        SequentialAnimation {
            running: true
            PauseAnimation { duration: reveal.step * Theme.animFast / 2 }
            ParallelAnimation {
                NumberAnimation { target: reveal; property: "opacity"; to: 1; duration: Theme.animSlow; easing.type: Theme.easing }
                NumberAnimation { target: lift; property: "y"; to: 0; duration: Theme.animSlow; easing.type: Theme.easing }
            }
        }
    }

    Rectangle { anchors.fill: parent; color: Theme.background }

    // ===== Left: the brand half =====
    Item {
        id: brand
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Math.round(parent.width * 0.5)
        clip: true

        // The mark, large and faint, leaning out of the lower right corner.
        Logo {
            tile: false
            size: Math.round(Math.min(brand.width, brand.height) * 0.95)
            color: Theme.dark ? Theme.surface : Theme.border
            opacity: Theme.dark ? 0.55 : 0.8
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: -Math.round(size * 0.22)
            anchors.bottomMargin: -Math.round(size * 0.18)
            Accessible.ignored: true
        }

        Reveal {
            step: 0
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.margins: root.gutter
            anchors.topMargin: Theme.spacingXXL
            Wordmark { size: 28; showSlogan: true }
        }

        Reveal {
            step: 1
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: root.gutter
            anchors.rightMargin: root.gutter
            anchors.bottomMargin: Theme.spacingXXL
            height: statement.implicitHeight

            ColumnLayout {
                id: statement
                width: Math.min(parent.width, 560)
                spacing: 0

                // Section marker: a short lime bar and a quiet caps label.
                RowLayout {
                    spacing: Theme.spacingMD
                    Rectangle {
                        Layout.preferredWidth: 20
                        Layout.preferredHeight: 2
                        Layout.alignment: Qt.AlignVCenter
                        color: Theme.indicator
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: "Czechia · short-term work"
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.headingFamily
                        font.weight: Font.Medium
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingXL
                    text: "Small jobs that\nlead somewhere."
                    color: Theme.text
                    font.pixelSize: root.statementSize
                    font.family: Theme.headingFamily
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(root.statementSize)
                    // Space Grotesk carries tall built-in leading: set the line
                    // pitch outright so the statement sits tight.
                    lineHeightMode: Text.FixedHeight
                    lineHeight: Math.round(root.statementSize * 1.06)
                    wrapMode: Text.Wrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.maximumWidth: 440
                    Layout.topMargin: Theme.spacingXL
                    text: "Tutoring, dog walking, help at events. Paid work for students and young people, posted by people nearby."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontLG
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.Wrap
                }

                Divider {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 440
                    Layout.topMargin: Theme.spacingXXL
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 440
                    Layout.topMargin: Theme.spacingLG
                    spacing: Theme.spacingMD
                    DemoRibbon {
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 1
                        accessibleName: "Demo data"
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.online ? "Demo accounts use sample data that stays on this computer."
                                          : "All jobs, reviews and earnings shown are demonstration data. No real payments."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        lineHeight: Theme.lineHeightBody
                        wrapMode: Text.Wrap
                    }
                }
            }
        }
    }

    // Hairline between the halves.
    Rectangle {
        x: brand.width
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Theme.hairline
        color: Theme.border
    }

    // ===== Right: the form =====
    Flickable {
        id: flick
        objectName: "loginFlick"
        anchors.left: brand.right
        anchors.leftMargin: Theme.hairline
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        contentWidth: width
        contentHeight: Math.max(height, formReveal.y + formReveal.height + Theme.spacingXL)
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        // Shown whenever the form runs past the window, so a cut-off form
        // reads as scrollable.
        ScrollBar.vertical: ScrollBar {
            policy: flick.contentHeight > flick.height ? ScrollBar.AlwaysOn : ScrollBar.AsNeeded
        }

        Reveal {
            id: formReveal
            step: 2
            width: formColumn.width
            height: formColumn.implicitHeight
            anchors.horizontalCenter: parent.horizontalCenter
            y: Math.max(root.formTop, Math.round((flick.height - height) / 2))

            ColumnLayout {
                id: formColumn
                width: Math.min(400, flick.width - root.gutter * 2)
                spacing: root.compact ? Theme.spacingLG + Theme.spacingXS : Theme.spacingXXL

                Card {
                    id: card
                    objectName: "loginCard"
                    Layout.fillWidth: true
                    padding: root.compact ? 28 : Theme.spacingXXL - 8

                    ColumnLayout {
                        id: col
                        width: parent.width
                        spacing: Theme.spacingLG

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.bottomMargin: root.compact ? 0 : Theme.spacingSM
                            spacing: Theme.spacingSM
                            Text {
                                textFormat: Text.PlainText
                                text: "Sign in"
                                color: Theme.text
                                font.pixelSize: Theme.fontXXL
                                font.family: Theme.headingFamily
                                font.weight: Font.Bold
                                font.letterSpacing: Theme.tracking(Theme.fontXXL)
                                Accessible.role: Accessible.Heading
                                Accessible.name: text
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: root.online ? "Use your Gigvanta account to see jobs and people near you."
                                                  : "Use the email and password you registered with."
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontMD
                                font.family: Theme.fontFamily
                                lineHeight: Theme.lineHeightBody
                                wrapMode: Text.Wrap
                            }
                        }

                        MwTextField {
                            id: emailInput
                            objectName: "loginEmail"
                            Layout.fillWidth: true
                            labelText: "Email"
                            placeholder: "email@example.com"
                            hint: ""   // an example address, not one to read out as typed
                            // The email is often filled in already (the last
                            // one used), so Return here signs in too, or moves
                            // on to an empty password. With no email it says
                            // so and stays here: it used to move on silently,
                            // and Return there came back, round and round.
                            onAccepted: {
                                if (emailInput.text.indexOf("@") >= 0 && passwordInput.text.length === 0)
                                    passwordInput.field.forceActiveFocus(Qt.TabFocusReason);
                                else
                                    root.submit();   // signs in, or says what is missing
                            }
                        }

                        MwTextField {
                            id: passwordInput
                            objectName: "loginPassword"
                            Layout.fillWidth: true
                            labelText: "Password"
                            placeholder: "Your password"
                            password: true
                            onAccepted: root.submit()
                        }

                        // Online accounts only: a code by email, then a new
                        // password. (An account kept on this computer has no
                        // email to send it to.)
                        TextButton {
                            objectName: "forgotPasswordLink"
                            visible: root.online
                            text: "Forgot your password?"
                            link: true
                            fontSize: Theme.fontSM
                            onClicked: resetDialog.openWith(emailInput.text.trim())
                        }

                        Text {
                            textFormat: Text.PlainText
                            id: formError
                            objectName: "loginError"
                            Layout.fillWidth: true
                            Accessible.role: Accessible.AlertMessage
                            Accessible.name: text
                            visible: text.length > 0
                            color: Theme.danger
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }

                        HumanCheckNotice {
                            objectName: "loginHumanCheck"
                            waiting: !resetDialog.opened
                            returnFocus: signInButton
                        }

                        PrimaryButton {
                            id: signInButton
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingXS
                            objectName: "signInButton"
                            text: App.online.working ? "Signing in…" : "Sign in"
                            icon: "arrow-right"
                            loading: App.online.working
                            // Busy, not greyed out, while signing in: a disabled
                            // button loses keyboard focus, and a screen reader
                            // was left on nothing until the answer came.
                            // Off while the bot check waits in the browser:
                            // its Cancel is the way out then.
                            enabled: (root.isValid() || App.online.working) && !App.online.humanCheckPending
                            onClicked: root.submit()
                        }

                        RowLayout {
                            // Room for the link's focus ring.
                            spacing: Theme.spacingMD
                            Text {
                                textFormat: Text.PlainText
                                text: "No account yet?"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            TextButton {
                                id: registerLink
                                objectName: "createAccountLink"
                                text: "Create one"
                                link: true
                                fontSize: Theme.fontSM
                                onClicked: root.gotoRegister()
                            }
                        }
                    }
                }

                // Demo accounts: hairline rows, a chevron slides in on hover.
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.bottomMargin: Theme.spacingSM
                        spacing: Theme.spacingSM
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: root.online ? "Or explore offline with a demo account" : "Try a demo account"
                            color: Theme.text
                            font.pixelSize: Theme.fontMD
                            font.weight: Font.DemiBold
                            font.family: Theme.fontFamily
                            elide: Text.ElideRight
                        }
                        DemoRibbon { accessibleName: "Demo accounts" }
                    }
                    Divider { Layout.fillWidth: true }

                    Repeater {
                        model: root.demoAccounts
                        delegate: ListRow {
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            clickable: true
                            showChevron: true
                            topPadding: root.compact ? 9 : Theme.spacingMD
                            bottomPadding: root.compact ? 9 : Theme.spacingMD
                            rightPadding: Theme.spacingXL
                            accessibleName: "Sign in as " + modelData.name + ", demo " + modelData.role
                            onClicked: App.auth.loginAsDemo(modelData.key)

                            Text {
                                // A renamed demo account can have a long name:
                                // it elides instead of widening the column.
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: modelData.name
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.weight: Font.Medium
                                font.family: Theme.fontFamily
                                elide: Text.ElideRight
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: modelData.role === "employer" ? "Employer" : "Worker"
                                color: Theme.textFaint
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                        }
                    }
                }
            }
        }

        // Theme switch in the corner, so the choice can be made before
        // signing in. It scrolls with the form: pinned over it, it sat on
        // the card's corner once a short window scrolled the form up.
        ThemeSwitch {
            objectName: "loginThemeSwitch"
            x: flick.width - width - Theme.spacingXL
            y: Theme.spacingXL
        }
    }

    PasswordResetDialog { id: resetDialog }
}
