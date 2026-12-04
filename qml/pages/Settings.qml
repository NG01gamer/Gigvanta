import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Settings as a left-aligned column of sections (heading + hairline). Each
// setting is a row: label and help text on the left, its control on the
// right, with a hairline under it.
Item {
    id: root

    signal navigate(string page)

    readonly property bool isWorker: App.session.currentUserRole === "worker"
    readonly property int gutter: Theme.gutter(width)
    readonly property int hiddenCount: App.settings.prohibitedCategories.length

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
                wrapMode: Text.WordWrap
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
                wrapMode: Text.WordWrap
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

    component Paragraph: Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        color: Theme.textMuted
        font.pixelSize: Theme.fontMD
        font.family: Theme.fontFamily
        lineHeight: Theme.lineHeightBody
        wrapMode: Text.WordWrap
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight + Theme.spacingXXL + Theme.spacing3XL
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        ColumnLayout {
            id: col
            x: root.gutter
            y: Theme.spacingXXL
            width: Math.min(Theme.textMaxWidth, flick.width - root.gutter * 2)
            spacing: 0

            // ----- ACCOUNT -----
            // A Column, not a ColumnLayout: the page is first laid out at a
            // narrow transient width, where the status line wraps to three
            // lines. When this section was a nested layout, the Paragraph
            // kept that three-line height after the outer layout widened it
            // (its implicitHeight change arrived while the layouts were
            // rearranging and was dropped), so the buttons overlapped
            // "Appearance" until the status text next changed. A Column
            // follows the Paragraph's own height.
            Column {
                id: accountSection
                Layout.fillWidth: true
                Layout.bottomMargin: Theme.spacing3XL
                visible: App.online.available
                spacing: 0

                // Re-evaluates the "Synced 2 min ago" text once a minute.
                property int tick: 0
                Timer { interval: 30000; running: App.online.active; repeat: true; onTriggered: accountSection.tick++ }

                SectionHeader { width: parent.width; title: App.online.active ? "Online account" : "Demo mode" }
                Item { width: 1; height: Theme.spacingMD }
                Paragraph {
                    width: parent.width
                    text: {
                        accountSection.tick;
                        return App.online.active
                            ? "Signed in as " + App.online.email + ". " + App.online.status
                            : "You're using sample data that stays on this computer. Sign out and create an account to see real jobs and people.";
                    }
                }
                Item { width: 1; height: Theme.spacingLG }
                RowLayout {
                    spacing: Theme.spacingMD
                    PrimaryButton {
                        visible: App.online.active
                        text: App.online.syncing ? "Syncing…" : "Sync now"
                        enabled: !App.online.syncing
                        onClicked: App.online.syncNow()
                    }
                    SecondaryButton {
                        text: App.online.active ? "Sign out" : "Sign out of demo"
                        icon: "log-out"
                        onClicked: App.auth.logout()
                    }
                }
            }

            // ----- APPEARANCE -----
            SectionHeader { title: "Appearance" }
            SettingRow {
                label: "Theme"
                help: "Dark or light. The switch in the top bar changes the same setting."
                divider: false
                ThemeSwitch { accessibleName: "Toggle dark mode" }
            }

            // ----- SAFETY -----
            SectionHeader { Layout.topMargin: Theme.spacing3XL - Theme.spacingLG; title: "Safety" }
            SettingRow {
                visible: root.isWorker
                label: "Private profile"
                help: App.online.active
                      ? "Off: anyone on the web can see your full name, profile, reviews and posts. On: everyone sees only your first name and initial, for example Eva N., and you're left off the MicroWork website."
                      : "Other people see only your first name and initial, for example Eva N."
                MwSwitch {
                    id: privateSwitch
                    // Flush with the right edge like the other controls.
                    leftPadding: 0
                    rightPadding: 0
                    Accessible.name: "Private profile"
                    checked: App.safety.privateProfile
                    onToggled: App.safety.privateProfile = checked
                }
            }
            SettingRow {
                label: "Minimum age to join as a worker"
                help: "New worker accounts younger than this can't be created. Workers only see jobs they are old enough for. Between 15 (the youngest age any job is open to) and 21."
                MwTextField {
                    id: ageField
                    width: 88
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

            // Hidden categories: a wrapping set of outlined toggles. A worker's
            // own choice, kept with their account (employers see every job).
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
                    wrapMode: Text.WordWrap
                }
                Flow {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingMD
                    Layout.bottomMargin: Theme.spacingLG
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

            // ----- BLOCKED USERS -----
            SectionHeader {
                Layout.topMargin: Theme.spacingXXL
                title: "Blocked users"
                count: blockedRepeater.count > 0 ? String(blockedRepeater.count) : ""
            }
            Paragraph {
                Layout.topMargin: Theme.spacingMD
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
                            text: "Unblock"
                            onClicked: App.safety.unblock(modelData.id)
                        }
                    }
                    Divider { Layout.fillWidth: true }
                }
            }

            // ----- DATA -----
            SectionHeader { Layout.topMargin: Theme.spacing3XL; title: "Data" }
            SettingRow {
                label: "Reset preferences"
                help: root.isWorker
                      ? "Put the theme, minimum age, hidden categories and private profile back to how they started. You stay signed in."
                      : "Put the theme, minimum age and hidden categories back to how they started. You stay signed in."
                divider: false
                SecondaryButton {
                    text: "Reset"
                    onClicked: resetDialog.open()
                }
            }

            // ----- ABOUT -----
            SectionHeader { Layout.topMargin: Theme.spacing3XL - Theme.spacingLG; title: "About" }
            Paragraph {
                Layout.topMargin: Theme.spacingMD
                text: "MicroWork " + Qt.application.version + ". All jobs, reviews and earnings in the demo are sample data. MicroWork doesn't handle payments."
            }
        }
    }

    MwDialog {
        id: resetDialog
        objectName: "resetPreferencesDialog"
        title: "Reset preferences?"
        body: (root.isWorker
               ? "The app goes back to the dark theme and the default minimum age, the categories you hid show again and your profile is no longer private."
               : "The app goes back to the dark theme and the default minimum age.")
              + " Your account, jobs and messages stay as they are, and you stay signed in."
        confirmText: "Reset"
        cancelText: "Cancel"
        onAccepted: {
            App.resetPreferences();
            toast.show("Preferences reset", "success");
        }
    }
}
