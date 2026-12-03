import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight + Theme.spacingXL * 2
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: col
            x: Theme.spacingXL
            y: Theme.spacingXL
            width: flick.width - Theme.spacingXL * 2
            spacing: Theme.spacingLG

            // Page heading

            // ----- ACCOUNT -----
            Card {
                Layout.fillWidth: true
                visible: App.online.available

                // Re-evaluates the "Synced 2 min ago" text once a minute.
                property int tick: 0
                Timer { interval: 30000; running: App.online.active; repeat: true; onTriggered: parent.tick++ }

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: App.online.active ? "Online account" : "Demo mode"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        text: {
                            parent.parent.tick;
                            return App.online.active
                                ? "Signed in as " + App.online.email + ". " + App.online.status
                                : "You're using sample data that stays on this computer. Sign out and create an account to see real jobs and people.";
                        }
                    }
                    RowLayout {
                        spacing: Theme.spacingSM
                        PrimaryButton {
                            visible: App.online.active
                            text: App.online.syncing ? "Syncing…" : "Sync now"
                            enabled: !App.online.syncing
                            onClicked: App.online.syncNow()
                        }
                        SecondaryButton {
                            text: App.online.active ? "Sign out" : "Sign out of demo"
                            onClicked: App.auth.logout()
                        }
                    }
                }
            }

            // ----- APPEARANCE -----
            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Appearance"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                        font.family: Qt.application.font.family
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                textFormat: Text.PlainText
                                text: "Dark mode"
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Qt.application.font.family
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: "Switch between the midnight-navy and bright palettes."
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                font.family: Qt.application.font.family
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                            }
                        }

                        ThemeSwitch {
                            accessibleName: "Toggle dark mode"
                        }
                    }
                }
            }

            // ----- SAFETY -----
            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Safety"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                        font.family: Qt.application.font.family
                    }

                    // Private profile
                    RowLayout {
                        visible: App.session.currentUserRole === "worker"
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            Text {
                                textFormat: Text.PlainText
                                text: "Private profile"
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Qt.application.font.family
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: "Employers see only your first name and initial, for example Eva N."
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                font.family: Qt.application.font.family
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                            }
                        }

                        MwSwitch {
                            id: privateSwitch
                            checked: App.safety.privateProfile
                            onToggled: App.safety.privateProfile = checked
                        }
                    }

                    Divider { Layout.fillWidth: true; visible: App.session.currentUserRole === "worker" }

                    // Minimum age
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            Text {
                                textFormat: Text.PlainText
                                text: "Minimum age to join as a worker"
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Qt.application.font.family
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: "New worker accounts younger than this can't be created. Workers only see jobs they are old enough for."
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                font.family: Qt.application.font.family
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                            }
                        }

                        MwTextField {
                            id: ageField
                            Layout.preferredWidth: 100
                            text: App.settings.minAgeAllowed + ""
                            validator: IntValidator { bottom: 13; top: 21 }

                            onEditingFinished: {
                                var n = parseInt(text, 10);
                                if (!isNaN(n) && n >= 13 && n <= 21) {
                                    App.settings.minAgeAllowed = n;
                                } else {
                                    text = App.settings.minAgeAllowed + "";
                                }
                            }
                        }
                    }

                    Divider { Layout.fillWidth: true }

                    // Prohibited categories
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM

                        Text {
                            textFormat: Text.PlainText
                            text: "Hidden categories"
                            color: Theme.text
                            font.pixelSize: Theme.fontMD
                            font.family: Qt.application.font.family
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: "Jobs in the selected categories won't appear in Find work or your recommendations."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontXS
                            font.family: Qt.application.font.family
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.spacingSM

                            Repeater {
                                model: App.categories
                                delegate: Rectangle {
                                    id: chip
                                    property bool selected: {
                                        var list = App.settings.prohibitedCategories;
                                        return list.indexOf(model.name) !== -1;
                                    }

                                    implicitWidth: label.implicitWidth + Theme.spacingMD * 2
                                    implicitHeight: label.implicitHeight + Theme.spacingSM * 2
                                    radius: Theme.radiusSM
                                    color: chip.selected
                                        ? Theme.danger
                                        : (hover.hovered ? Qt.darker(Theme.surfaceAlt, 1.1) : Theme.surfaceAlt)
                                    border.width: 1
                                    border.color: chip.selected ? Theme.danger : Theme.border

                                    Behavior on color {
                                        ColorAnimation { duration: Theme.animFast; easing.type: Easing.OutCubic }
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        id: label
                                        anchors.centerIn: parent
                                        text: (model.icon ? model.icon + "  " : "") + model.name
                                        color: chip.selected ? "white" : Theme.textMuted
                                        font.pixelSize: Theme.fontXS
                                        font.family: Qt.application.font.family
                                    }

                                    HoverHandler { id: hover }

                                    TapHandler {
                                        onTapped: {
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
                }
            }

            // ----- BLOCKED USERS -----
            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Blocked users"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: blockedRepeater.count === 0
                              ? "You haven't blocked anyone. You can block someone from a job page or a conversation."
                              : "Blocked users can't message you, and their jobs are hidden from you."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontXS
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        id: blockedRepeater
                        model: App.safety.blockedUsers
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: Theme.spacingMD
                            Avatar { name: modelData.name; size: 32 }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: modelData.name
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                elide: Text.ElideRight
                            }
                            SecondaryButton {
                                text: "Unblock"
                                onClicked: App.safety.unblock(modelData.id)
                            }
                        }
                    }
                }
            }

            // ----- DATA -----
            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Data"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                        font.family: Qt.application.font.family
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: App.session.currentUserRole === "worker"
                              ? "Put the theme, minimum age, hidden categories and private profile back to how they started. You stay signed in."
                              : "Put the theme, minimum age and hidden categories back to how they started. You stay signed in."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Qt.application.font.family
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM

                        SecondaryButton {
                            text: "Reset preferences"
                            onClicked: resetDialog.open()
                        }

                        Item { Layout.fillWidth: true }
                    }
                }
            }

            // ----- ABOUT -----
            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingXS

                    Text {
                        textFormat: Text.PlainText
                        text: "About"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                        font.family: Qt.application.font.family
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: "MicroWork " + Qt.application.version + " — all jobs and earnings shown are demonstration data."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontXS
                        font.family: Qt.application.font.family
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                }
            }
        }
    }

    MwDialog {
        id: resetDialog
        objectName: "resetPreferencesDialog"
        title: "Reset preferences?"
        body: (App.session.currentUserRole === "worker"
               ? "The app goes back to the dark theme and the default minimum age, all categories show again and your profile is no longer private."
               : "The app goes back to the dark theme and the default minimum age, and all categories show again.")
              + " Your account, jobs and messages stay as they are, and you stay signed in."
        confirmText: "Reset"
        cancelText: "Cancel"
        onAccepted: {
            App.settings.resetToDefaults();
            toast.show("Preferences reset", "success");
        }
    }
}
