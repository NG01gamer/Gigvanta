import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Create an account, in the same split as sign-in. Left: the lockup with the
// slogan and one statement that follows the chosen role, the payments note at
// the foot, the mark large and faint behind. Right: the form on a Card,
// scrolling on its own when the window is short. Both halves rise in once.
Item {
    id: root
    anchors.fill: parent

    property string role: "worker"
    // The year's rule follows the role: a shown error is checked again.
    onRoleChanged: if (birthInput.errorText.length > 0) birthInput.errorText = birthError()
    signal gotoLogin()

    // Prague's year, as the server counts ages (not this computer's).
    readonly property int thisYear: App.safety.currentYear()
    readonly property int minAge: App.settings.minAgeAllowed

    readonly property bool roomy: width >= 1280
    readonly property int gutter: Theme.gutter(width)
    // Short window (the 700 px minimum): tighter padding so the form fits.
    readonly property bool compact: height < 820
    // The form starts below the theme switch (24 + 30 px) and centres when
    // there's room.
    readonly property int formTop: Theme.spacing3XL + Theme.spacingSM
    readonly property int statementSize: root.roomy ? Theme.fontHero : Theme.fontXXL + 4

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
    // Workers and employers both give it; employers must be 18 or over
    // (Czech law; the server refuses an employer's sign-up otherwise).
    function birthError() {
        var year = parseInt(birthInput.text, 10);
        if (isNaN(year) || year < root.thisYear - 100 || year > root.thisYear)
            return "Enter the year you were born, e.g. " + (root.role === "worker" ? "2008" : "1990");
        if (root.role === "worker" && root.thisYear - year - 1 < root.minAge)
            return "You need to be at least " + root.minAge + " to join as a worker";
        if (root.role === "employer" && root.thisYear - year - 1 < 18)
            return "Employers on Gigvanta must be 18 or over";
        return "";
    }

    function focusStart() { nameInput.field.forceActiveFocus(Qt.OtherFocusReason); }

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
        if (!validate()) {
            // Focus goes to the first field with an error (as on Post a
            // job), not left on the button below them all.
            const fields = [nameInput, emailInput, passwordInput, birthInput];
            for (let i = 0; i < fields.length; ++i) {
                if (fields[i].errorText !== "") {
                    // Read out with the field; said on its own when focus
                    // is in that field already and so doesn't move.
                    if (fields[i].field.activeFocus && typeof toast !== "undefined" && toast !== null)
                        toast.announce(fields[i].errorText);
                    fields[i].field.forceActiveFocus(Qt.TabFocusReason);
                    break;
                }
            }
            return;
        }
        var year = parseInt(birthInput.text, 10);
        formError.text = "";
        if (App.online.available) {
            root._signingUp = true;
            App.online.createAccount(nameInput.text, emailInput.text, passwordInput.text, root.role, year);
        } else
            App.auth.registerUser(nameInput.text, emailInput.text, passwordInput.text, root.role, year);
    }

    Connections {
        target: App.auth
        function onRegisterFailed(reason) { formError.text = ""; formError.text = reason; }
    }
    // Sent from this form and not answered yet.
    property bool _signingUp: false
    Connections {
        target: App.online
        function onChanged() { if (!App.online.working) root._signingUp = false; }
        function onAccountCreationFailed(reason) { root._signingUp = false; formError.text = ""; formError.text = reason; }
        function onConfirmEmail(email) {
            formError.color = Theme.success;
            formError.text = "Almost done: open the link we sent to " + email + ", then sign in.";
        }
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
                        text: root.role === "worker" ? "Join as a worker" : "Join as an employer"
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
                    text: root.role === "worker"
                          ? "Find small jobs in Prague and across Czechia, apply and message the people who post them."
                          : "Post a small job in Prague, elsewhere in Czechia or online, and message the people who apply."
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

                Divider {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 440
                    Layout.topMargin: Theme.spacingXXL
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.maximumWidth: 440
                    Layout.topMargin: Theme.spacingLG
                    text: "Gigvanta doesn't handle payments or check employers. You agree on pay directly with each other."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.Wrap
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
        objectName: "registerFlick"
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
            width: card.width
            height: card.implicitHeight
            anchors.horizontalCenter: parent.horizontalCenter
            y: Math.max(root.formTop, Math.round((flick.height - height) / 2))

            Card {
                id: card
                objectName: "registerCard"
                width: Math.min(400, flick.width - root.gutter * 2)
                height: implicitHeight
                padding: root.compact ? 28 : Theme.spacingXXL - 8

                ColumnLayout {
                    width: parent.width
                    spacing: Theme.spacingLG

                    Text {
                        textFormat: Text.PlainText
                        text: "Create your account"
                        color: Theme.text
                        font.pixelSize: Theme.fontXXL
                        font.family: Theme.headingFamily
                        font.weight: Font.Bold
                        font.letterSpacing: Theme.tracking(Theme.fontXXL)
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingSM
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
                                objectName: "registerRoleWorker"
                                text: "Find work"
                                selected: root.role === "worker"
                                onClicked: root.role = "worker"
                            }
                            SecondaryButton {
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                objectName: "registerRoleEmployer"
                                text: "Hire people"
                                selected: root.role === "employer"
                                onClicked: root.role = "employer"
                            }
                        }
                    }

                    MwTextField {
                        id: nameInput
                        objectName: "registerName"
                        onTextChanged: if (errorText.length > 0) errorText = root.nameError()
                        onAccepted: root.submit()
                        Layout.fillWidth: true
                        labelText: root.role === "worker" ? "Full name" : "Name or organisation"
                        placeholder: root.role === "worker" ? "Eva Nováková" : "Café Letná"
                        hint: ""   // an example name, not a hint worth reading out
                    }

                    MwTextField {
                        id: emailInput
                        objectName: "registerEmail"
                        onTextChanged: if (errorText.length > 0) errorText = root.emailError()
                        onAccepted: root.submit()
                        Layout.fillWidth: true
                        labelText: "Email"
                        placeholder: "email@example.com"
                        hint: ""   // an example address, not one to read out as typed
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
                        spacing: Theme.spacingXS
                        MwTextField {
                            id: birthInput
                            onTextChanged: if (errorText.length > 0) errorText = root.birthError()
                            onAccepted: root.submit()
                            Layout.fillWidth: true
                            objectName: "registerBirth"
                            labelText: "Year of birth"
                            // An example the chosen role may enter: 17 for a
                            // worker, 30 for an employer (18 or over).
                            readonly property int exampleYear: root.thisYear - (root.role === "worker" ? 18 : 30)
                            placeholder: String(exampleYear)
                            // A bare year would sound like a value already typed in.
                            hint: "Four digits, for example " + exampleYear
                            // Digits only: an IntValidator also took digit groups
                            // ("2,008" in English), which parseInt read as 2.
                            validator: RegularExpressionValidator { regularExpression: /[0-9]{0,4}/ }
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            objectName: "registerBirthNote"
                            text: root.role === "worker"
                                  ? "Workers must be at least " + root.minAge + ". We count your age as of 1 January and show only jobs you're allowed to do."
                                  : "Employers must be 18 or over (Czech law). We count your age as of 1 January. Nobody else sees your year of birth."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontXS
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        id: formError
                        Layout.fillWidth: true
                        // Read out as it appears (cleared first, so a repeat is read too).
                        Accessible.role: Accessible.AlertMessage
                        Accessible.name: text
                        visible: text.length > 0
                        color: Theme.danger
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    // Online profiles are public by default; say so before the account exists.
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        visible: App.online.available
                        objectName: "registerPublicNote"
                        text: root.role === "worker"
                              ? "Your account is stored online. From 18, your name, profile, reviews and posts are public on the web, also to people who aren't signed in; to show only your first name and initial and stay off the website, turn on Private profile in Settings. Under 18, your profile starts private, and people who aren't signed in never see it."
                              : "Your account is stored online. Your name, profile, open jobs, reviews and posts are public on the web, also to people who aren't signed in."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontXS
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    HumanCheckNotice {
                        objectName: "registerHumanCheck"
                        // Only for this form's own sign-up (a sign-in's check
                        // is Sign in's).
                        waiting: root._signingUp
                        returnFocus: registerSubmit
                    }

                    PrimaryButton {
                        id: registerSubmit
                        objectName: "registerSubmit"
                        Layout.fillWidth: true
                        // Off while this sign-up's bot check waits in the browser.
                        enabled: !(root._signingUp && App.online.humanCheckPending)
                        Layout.topMargin: Theme.spacingXS
                        text: App.online.working ? "Creating your account…" : "Create account"
                        icon: "arrow-right"
                        // Busy (it ignores presses), not disabled: a disabled
                        // button loses keyboard focus while the request runs.
                        loading: App.online.working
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
                            objectName: "signInLink"
                            text: "Sign in"
                            link: true
                            fontSize: Theme.fontSM
                            onClicked: root.gotoLogin()
                        }
                    }
                }
            }
        }

        // Scrolls with the form, as on Sign in: pinned over it, it sat on
        // the card's corner once a short window scrolled the form up.
        ThemeSwitch {
            objectName: "registerThemeSwitch"
            x: flick.width - width - Theme.spacingXL
            y: Theme.spacingXL
        }
    }
}
