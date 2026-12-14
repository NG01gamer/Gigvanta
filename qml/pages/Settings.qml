import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Settings as sections divided by hairlines. On a wide window each section's
// heading and a one-line summary sit in a narrow left column with the
// settings beside them; narrower, the heading goes above. Each setting is a
// row: label and help text on the left, its control on the right, with a
// hairline under it. About closes the page with the full Gigvanta lockup.
Item {
    id: root

    signal navigate(string page)
    // A section to scroll to when the page opens ("blocked"), so a link
    // from elsewhere lands on what it names.
    property string focusSection: ""

    readonly property bool isWorker: App.session.currentUserRole === "worker"
    // Counts data refreshes: a text that depends on the account's age follows a sync.
    property int _refreshTick: 0
    Connections { target: App; function onDataRefreshed() { root._refreshTick++; } }
    readonly property int gutter: Theme.gutter(width)
    readonly property int hiddenCount: App.settings.prohibitedCategories.length
    // Heading column beside the settings when there's room for both.
    readonly property bool split: col.width >= 880
    readonly property int headWidth: 232

    // One setting: label + help on the left, the control (children) right.
    component SettingRow: Item {
        id: settingRow
        property string label: ""
        property string help: ""
        property bool divider: true
        default property alias control: slot.data

        Layout.fillWidth: true
        implicitHeight: Math.max(textCol.implicitHeight, slot.height) + Theme.spacingLG * 2 + (divider ? 1 : 0)

        ColumnLayout {
            id: textCol
            anchors.left: parent.left
            anchors.right: slot.left
            anchors.rightMargin: Theme.spacingXL
            anchors.top: parent.top
            anchors.topMargin: Theme.spacingLG
            spacing: 2
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: settingRow.label
                color: Theme.text
                font.pixelSize: Theme.fontMD
                font.weight: Font.Medium
                font.family: Theme.fontFamily
                wrapMode: Text.Wrap
            }
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                visible: text.length > 0
                text: settingRow.help
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                lineHeight: Theme.lineHeightBody
                wrapMode: Text.Wrap
            }
        }
        Item {
            id: slot
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: Theme.spacingLG
            width: childrenRect.width
            height: childrenRect.height
        }
        Divider {
            visible: settingRow.divider
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
        }
    }

    // One section: a hairline (except on the first), then the heading (with
    // an optional count and summary) and the settings (children). Placed by
    // hand rather than in nested layouts, so wrapped help text never leaves
    // a stale height behind when the window is resized.
    component Section: Item {
        id: sec
        property string title: ""
        property string count: ""
        property string summary: ""
        property bool first: false
        default property alias content: body.data

        readonly property int _top: first ? 0 : Theme.spacingXXL + 1

        width: parent ? parent.width : 0
        implicitHeight: _top + (root.split ? Math.max(head.implicitHeight, body.implicitHeight)
                                           : head.implicitHeight + Theme.spacingSM + body.implicitHeight)

        Divider {
            visible: !sec.first
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
        }
        Column {
            id: head
            y: sec._top
            width: root.split ? root.headWidth : sec.width
            // Beside the rows, level with the first row's label.
            topPadding: root.split ? Theme.spacingMD : 0
            spacing: Theme.spacingSM
            Row {
                spacing: Theme.spacingSM
                Text {
                    id: headTitle
                    textFormat: Text.PlainText
                    text: sec.title
                    color: Theme.text
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontXL
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(Theme.fontXL)
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.baseline: headTitle.baseline
                    visible: sec.count.length > 0
                    text: sec.count
                    color: Theme.textFaint
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontMD
                }
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width
                visible: sec.summary.length > 0
                text: sec.summary
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                lineHeight: 1.35
                wrapMode: Text.Wrap
            }
        }
        ColumnLayout {
            id: body
            x: root.split ? root.headWidth + Theme.spacing3XL : 0
            y: sec._top + (root.split ? 0 : head.implicitHeight + Theme.spacingSM)
            width: sec.width - x
            spacing: 0
        }
    }

    component Paragraph: Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        color: Theme.textMuted
        font.pixelSize: Theme.fontMD
        font.family: Theme.fontFamily
        lineHeight: Theme.lineHeightBody
        wrapMode: Text.Wrap
    }

    StackView.onActivated: {
        verificationSection.reload();
        const target = root.focusSection === "blocked" ? blockedSection
                     : root.focusSection === "verification" && verificationSection.visible ? verificationSection
                     : null;
        if (target)
            flick.contentY = Math.max(0, Math.min(col.y + target.y - Theme.spacingMD,
                                                  flick.contentHeight - flick.height));
    }

    Flickable {
        id: flick
        objectName: "settingsFlick"
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight + Theme.spacingXXL + Theme.spacing3XL
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
            id: col
            x: root.gutter
            y: Theme.spacingXXL
            width: Math.min(960, flick.width - root.gutter * 2)
            spacing: Theme.spacingXL

            // An online employer who must confirm being 18 or over first.
            AdultConfirm {
                objectName: "settingsAdultConfirm"
                width: parent.width
            }

            // ----- ACCOUNT -----
            Section {
                id: accountSection
                first: true
                // Accounts kept on this computer manage themselves here also
                // in a copy of Gigvanta without a server.
                visible: App.online.available || kind === "local"
                objectName: "accountSection"
                // Online, a demo account (sample data), or an account kept
                // only on this computer (made without a server, as in
                // MicroWork 1.0), which is real and not a demo.
                readonly property string kind: App.online.active ? "online"
                                               : App.session.demoAccount ? "demo" : "local"
                title: kind === "online" ? "Online account" : kind === "demo" ? "Demo mode" : "Local account"
                summary: kind === "online" ? "Your Gigvanta account on this computer."
                       : kind === "demo" ? "Sample data, on this computer only."
                       : "Kept only on this computer."

                // Re-evaluates the "Synced 2 min ago" text once a minute.
                property int tick: 0
                Timer { interval: 30000; running: App.online.active; repeat: true; onTriggered: accountSection.tick++ }

                // A Column, not a ColumnLayout: the page is first laid out at
                // a narrow transient width, where the status line wraps to
                // three lines. In a nested layout the Paragraph kept that
                // three-line height after the layout widened it, so the
                // buttons overlapped the next section until the status text
                // next changed. A Column follows the Paragraph's own height.
                Column {
                    Layout.fillWidth: true
                    topPadding: root.split ? Theme.spacingMD : 0
                    spacing: 0
                    Paragraph {
                        width: parent.width
                        text: {
                            accountSection.tick;
                            if (accountSection.kind === "online")
                                return "Signed in as " + App.online.email + ". " + App.online.status;
                            if (accountSection.kind === "local")
                                return "Signed in as " + App.session.currentUserEmail + ". This account was made without "
                                       + "an online account, so its jobs, messages and profile stay on "
                                       + "this computer and no one else sees them."
                                       + (App.online.available ? " To meet real people, sign out and create an online account." : "");
                            return "You're using sample data that stays on this computer. Sign out and create an account to see real jobs and people.";
                        }
                    }
                    Item { width: 1; height: Theme.spacingLG }
                    RowLayout {
                        spacing: Theme.spacingMD
                        PrimaryButton {
                            visible: App.online.active
                            text: App.online.syncing ? "Syncing…" : "Sync now"
                            // Busy, not disabled, so it keeps keyboard focus.
                            loading: App.online.syncing
                            onClicked: App.online.syncNow()
                        }
                        SecondaryButton {
                            objectName: "accountSignOut"
                            text: accountSection.kind === "demo" ? "Sign out of demo" : "Sign out"
                            icon: "log-out"
                            onClicked: root.navigate("signOut")
                        }
                    }
                    Item { width: 1; height: Theme.spacingSM; visible: accountSection.kind !== "demo" }
                }

                // The account's own settings. Not for the demo accounts,
                // which are sample data.
                SettingRow {
                    visible: accountSection.kind !== "demo"
                    label: "Password"
                    help: "Change the password you sign in with."
                    SecondaryButton {
                        objectName: "changePasswordButton"
                        text: "Change password"
                        onClicked: accountDialog.openFor("password")
                    }
                }
                SettingRow {
                    visible: accountSection.kind !== "demo"
                    label: "Email"
                    help: "You sign in with " + (accountSection.kind === "online" ? App.online.email
                                                                              : App.session.currentUserEmail) + "."
                    SecondaryButton {
                        objectName: "changeEmailButton"
                        text: "Change email"
                        onClicked: accountDialog.openFor("email")
                    }
                }
                SettingRow {
                    visible: accountSection.kind !== "demo"
                    label: "Download my data"
                    help: "A file with your account, profile, jobs, applications, messages, reviews, posts and "
                          + (accountSection.kind === "online" ? "notifications, and your verification if you asked "
                                                                + "for one" : "notifications")
                          + " (JSON), saved in your Downloads folder."
                    SecondaryButton {
                        objectName: "downloadDataButton"
                        text: App.account.busy && root.exporting ? "Preparing…" : "Download"
                        icon: "file-text"
                        onClicked: {
                            if (App.account.busy) return;
                            root.exporting = true;
                            App.account.exportData(App.account.suggestedExportFile());
                        }
                    }
                }
                SettingRow {
                    id: privacyRow
                    readonly property string page: App.online.websitePage("privacy")
                    visible: accountSection.kind === "online" && page.length > 0
                    label: "Privacy"
                    help: "What Gigvanta keeps and who can see it. Reports, and what is kept for them, are read only "
                          + "by Gigvanta's moderators. ID documents sent for verification are deleted as soon as a "
                          + "moderator decides, or within 30 days."
                    SecondaryButton {
                        objectName: "privacyButton"
                        text: "Read on the website"
                        icon: "link"
                        onClicked: Qt.openUrlExternally(privacyRow.page)
                    }
                }
                SettingRow {
                    id: supportRow
                    objectName: "supportRow"
                    readonly property string page: App.online.websitePage("support")
                    visible: page.length > 0
                    label: "Help and support"
                    help: "Questions about your account, your data, safety or employer verification. Your message "
                          + "goes privately to Gigvanta's team, never to a public page."
                    SecondaryButton {
                        objectName: "supportButton"
                        text: "Write to support"
                        icon: "link"
                        onClicked: Qt.openUrlExternally(supportRow.page)
                    }
                }
                SettingRow {
                    id: emailsRow
                    objectName: "emailsRow"
                    readonly property string page: App.online.websitePage("settings/emails")
                    function shownFor(kind, address) { return kind === "online" && address.length > 0; }
                    visible: shownFor(accountSection.kind, page)
                    label: "Emails"
                    help: "Gigvanta can email you about applications, messages and your account."
                    SecondaryButton {
                        objectName: "emailsButton"
                        text: "Choose emails on gigvanta.eu"
                        icon: "link"
                        onClicked: Qt.openUrlExternally(emailsRow.page)
                    }
                }
                SettingRow {
                    visible: accountSection.kind !== "demo"
                    label: "Delete account"
                    help: accountSection.kind === "online"
                          ? "Deletes your account and everything in it from Gigvanta, for good."
                          : "Deletes this account and everything in it from this computer, for good."
                    divider: false
                    SecondaryButton {
                        objectName: "deleteAccountButton"
                        text: "Delete account"
                        icon: "trash-2"
                        onClicked: accountDialog.openFor("delete")
                    }
                }
            }

            // ----- VERIFICATION (employers) -----
            // The employer's own request, as the server last said. Shown
            // once the server has answered (a server without verification
            // never does); the request itself is made on the website.
            Section {
                id: verificationSection
                objectName: "verificationSection"
                property var status: ({ known: false })
                function reload() { status = App.profiles.ownVerification(); }
                Component.onCompleted: reload()
                Connections { target: App; function onDataRefreshed() { verificationSection.reload(); } }
                readonly property string page: App.online.websitePage("verification")

                visible: App.session.currentUserRole === "employer" && status.known === true
                first: !accountSection.visible
                title: "Verification"
                summary: "A badge on your jobs and profile."

                Column {
                    Layout.fillWidth: true
                    topPadding: root.split ? Theme.spacingMD : 0
                    spacing: Theme.spacingMD
                    Paragraph {
                        width: parent.width
                        text: "Verified employers get a badge on their jobs and profile. You ask for it on Gigvanta's "
                              + "website: a company gives its IČO, a private person sends a photo of their ID and a "
                              + "selfie. Only Gigvanta's moderators can open these photos, each opening is recorded, "
                              + "and they are deleted as soon as a moderator decides, or within 30 days."
                    }
                    // Wrapped, as a company's name can be 200 characters.
                    Text {
                        objectName: "verificationStatus"
                        textFormat: Text.PlainText
                        width: parent.width
                        text: verificationSection.status.text || ""
                        color: verificationSection.status.verified === true ? Theme.success : Theme.text
                        font.pixelSize: Theme.fontMD
                        font.weight: Font.Medium
                        font.family: Theme.fontFamily
                        lineHeight: Theme.lineHeightBody
                        wrapMode: Text.Wrap
                    }
                    SecondaryButton {
                        objectName: "verificationWebsiteButton"
                        visible: verificationSection.page.length > 0
                        text: verificationSection.status.actionText || ""
                        icon: "link"
                        onClicked: Qt.openUrlExternally(verificationSection.page)
                    }
                    Item { width: 1; height: Theme.spacingSM }
                }
            }

            // ----- APPEARANCE -----
            Section {
                first: !accountSection.visible && !verificationSection.visible
                title: "Appearance"
                summary: "How Gigvanta looks and moves on this computer."
                SettingRow {
                    label: "Theme"
                    help: "Dark or light. The switch in the top bar changes the same setting."
                    ThemeSwitch { accessibleName: "Toggle dark mode" }
                }
                SettingRow {
                    label: "Reduce motion"
                    help: "Pages, lists and dialogs appear without fading or sliding, and loading spinners stand still."
                    divider: false
                    MwSwitch {
                        id: motionSwitch
                        objectName: "reduceMotionSwitch"
                        // Flush with the right edge like the other controls.
                        leftPadding: 0
                        spacing: 0   // no gap after the track (there is no label)
                        rightPadding: 0
                        Accessible.name: "Reduce motion"
                        checked: Theme.reduceMotion
                        // Main.qml keeps the saved setting in step.
                        onToggled: Theme.reduceMotion = checked
                    }
                }
            }

            // ----- SAFETY -----
            Section {
                title: "Safety"
                summary: root.isWorker ? "What others see of you, and which jobs you see."
                                       : "Who can join as a worker on this computer."
                SettingRow {
                    visible: root.isWorker
                    objectName: "privateProfileRow"
                    label: "Private profile"
                    // What a public profile shows, and that signed-out visitors
                    // never see anyone under 18 (the server's rule, whatever
                    // the switch says). Under 18 the profile is always private:
                    // the switch stays on and can't be changed, and the help says why.
                    help: root._refreshTick >= 0 ? App.safety.privateProfileHelp(App.online.active) : ""
                    MwSwitch {
                        id: privateSwitch
                        readonly property bool lockedOn: root._refreshTick >= 0 && App.safety.meUnder18()
                        leftPadding: 0
                        spacing: 0   // no gap after the track (there is no label)
                        rightPadding: 0
                        Accessible.name: "Private profile"
                        enabled: !lockedOn
                        checked: lockedOn || App.safety.privateProfile
                        onToggled: App.safety.privateProfile = checked
                    }
                }
                SettingRow {
                    label: "Minimum age to join as a worker"
                    help: "New worker accounts younger than this can't be created. Workers only see jobs they are old enough for. Between 15 (the youngest age any job is open to) and 21."
                    divider: root.isWorker
                    MwTextField {
                        id: ageField
                        width: 88
                        accessibleName: "Minimum age to join as a worker"
                        fill: Theme.surface
                        text: App.settings.minAgeAllowed + ""
                        validator: IntValidator { bottom: 15; top: 21 }

                        function commit() {
                            var n = parseInt(text, 10);
                            if (!isNaN(n) && n >= 15 && n <= 21) {
                                App.settings.minAgeAllowed = n;
                            } else {
                                text = App.settings.minAgeAllowed + "";
                            }
                        }
                        onEditingFinished: commit()
                        // The validator holds back editingFinished for a value it
                        // can't accept yet ("2"), so leaving the field must also
                        // put the saved value back rather than keep showing "2".
                        Connections {
                            target: ageField.field
                            function onActiveFocusChanged() { if (!ageField.field.activeFocus) ageField.commit(); }
                        }
                    }
                }

                // Hidden categories: a wrapping set of outlined toggles. A
                // worker's own choice, kept with their account (employers see
                // every job).
                ColumnLayout {
                    visible: root.isWorker
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingLG
                    spacing: 2
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: "Hidden categories"
                            color: Theme.text
                            font.pixelSize: Theme.fontMD
                            font.weight: Font.Medium
                            font.family: Theme.fontFamily
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: root.hiddenCount === 0 ? "None hidden" : root.hiddenCount + " hidden"
                            color: root.hiddenCount === 0 ? Theme.textFaint : Theme.accentText
                            font.pixelSize: Theme.fontSM
                            font.weight: root.hiddenCount === 0 ? Font.Normal : Font.DemiBold
                            font.family: Theme.fontFamily
                        }
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: "You won't see or be able to apply to jobs in the categories you select, including ones you saved."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        lineHeight: Theme.lineHeightBody
                        wrapMode: Text.Wrap
                    }
                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingMD
                        spacing: Theme.spacingSM

                        Repeater {
                            model: App.categories
                            delegate: Tag {
                                required property var model
                                text: model.name
                                interactive: true
                                selected: App.settings.prohibitedCategories.indexOf(model.name) !== -1
                                Accessible.name: "Hide " + model.name
                                onClicked: {
                                    var list = App.settings.prohibitedCategories.slice();
                                    var i = list.indexOf(model.name);
                                    if (i === -1) list.push(model.name); else list.splice(i, 1);
                                    App.settings.prohibitedCategories = list;
                                }
                            }
                        }
                    }
                }
            }

            // ----- BLOCKED USERS -----
            Section {
                id: blockedSection
                objectName: "blockedSection"
                title: "Blocked users"
                count: blockedRepeater.count > 0 ? String(blockedRepeater.count) : ""
                summary: "People you've chosen not to hear from."
                Paragraph {
                    Layout.topMargin: root.split ? Theme.spacingMD : 0
                    Layout.bottomMargin: blockedRepeater.count > 0 ? Theme.spacingSM : 0
                    text: blockedRepeater.count === 0
                          ? "You haven't blocked anyone. You can block someone from a job page, a profile or a conversation."
                          : "Blocked users can't message you, and their jobs are hidden from you."
                }
                Repeater {
                    id: blockedRepeater
                    model: App.safety.blockedUsers
                    delegate: ColumnLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: 0
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingMD
                            Layout.bottomMargin: Theme.spacingMD
                            spacing: Theme.spacingMD
                            Avatar {
                                name: modelData.name
                                color: modelData.avatarColor || Theme.accent
                                size: 32
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: modelData.name
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Theme.fontFamily
                                elide: Text.ElideRight
                            }
                            TextButton {
                                objectName: "unblockButton"
                                text: "Unblock"
                                accessibleName: "Unblock " + modelData.name
                                onClicked: {
                                    // The row goes away with the block; say it worked.
                                    const name = modelData.name;
                                    const shown = typeof toast !== "undefined" ? toast : null;
                                    if (App.safety.unblock(modelData.id) && shown)
                                        shown.show("Unblocked " + name + ". You'll see their jobs and messages again.", "success");
                                }
                            }
                        }
                        Divider { Layout.fillWidth: true }
                    }
                }
            }

            // ----- DATA -----
            Section {
                title: "Data"
                summary: "Preferences kept on this computer."
                SettingRow {
                    label: "Reset preferences"
                    help: root.isWorker
                          ? "Put the theme, motion, minimum age, hidden categories and private profile back to how they started. You stay signed in."
                          : "Put the theme, motion and minimum age back to how they started. You stay signed in."
                    divider: false
                    SecondaryButton {
                        text: "Reset"
                        onClicked: resetDialog.open()
                    }
                }
            }

            // ----- ABOUT -----
            // The one place inside the app with the full lockup: mark,
            // wordmark and slogan, then the version and what the app is.
            Section {
                title: "About"
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: root.split ? Theme.spacingMD : Theme.spacingSM
                    spacing: 0
                    Wordmark {
                        objectName: "aboutWordmark"
                        size: 28
                        showSlogan: true
                    }
                    Text {
                        objectName: "aboutVersion"
                        textFormat: Text.PlainText
                        Layout.topMargin: Theme.spacingXL
                        text: "Version " + Qt.application.version
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.weight: Font.Medium
                        font.family: Theme.headingFamily
                    }
                    Paragraph {
                        Layout.topMargin: Theme.spacingSM
                        Layout.maximumWidth: 560
                        text: "Short-term work for young people, from a first small job to the next one. All jobs, reviews and earnings in the demo are sample data. Gigvanta doesn't handle payments."
                    }
                    TextButton {
                        Layout.topMargin: Theme.spacingMD
                        readonly property string page: App.online.websitePage("")
                        visible: page.length > 0
                        text: "Visit the website"
                        link: true
                        onClicked: Qt.openUrlExternally(page)
                    }
                    TextButton {
                        objectName: "aboutSupportLink"
                        readonly property string page: App.online.websitePage("support")
                        visible: page.length > 0
                        text: "Help and support"
                        link: true
                        onClicked: Qt.openUrlExternally(page)
                    }
                }
            }
        }
    }

    // Download my data: saving is quick for a local account; online it waits
    // for the server. Says where the file is, with a way to open the folder.
    property bool exporting: false
    property url exportedFolder: ""
    Connections {
        target: App.account
        function onDone(action, message) {
            if (action !== "export") return;
            root.exporting = false;
            const file = String(App.account.suggestedExportFile());
            exportDoneDialog.body = message + " Keep it somewhere safe: it has your personal details in it.";
            root.exportedFolder = file.substring(0, file.lastIndexOf("/"));
            exportDoneDialog.open();
        }
        function onFailed(action, reason) {
            if (action !== "export") return;
            root.exporting = false;
            toast.show(reason, "danger");
        }
    }
    MwDialog {
        id: exportDoneDialog
        objectName: "exportDoneDialog"
        title: "Your data is downloaded"
        confirmText: "Show in folder"
        cancelText: "Close"
        onAccepted: Qt.openUrlExternally(root.exportedFolder)
    }

    AccountDialog {
        id: accountDialog
        onSucceeded: function(message) { toast.show(message, "success"); }
    }

    MwDialog {
        id: resetDialog
        objectName: "resetPreferencesDialog"
        title: "Reset preferences?"
        body: (root.isWorker
               ? "The app goes back to the dark theme with motion on and the default minimum age, the categories you hid show again and your profile is no longer private."
               : "The app goes back to the dark theme with motion on and the default minimum age.")
              + " Your account, jobs and messages stay as they are, and you stay signed in."
        confirmText: "Reset"
        cancelText: "Cancel"
        onAccepted: {
            App.resetPreferences();
            toast.show("Preferences reset", "success");
        }
    }
}
