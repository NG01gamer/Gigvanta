import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root

    // Public API
    property string pageTitle: ""
    property int unreadNotifications: 0

    signal searchSubmitted(string term)
    signal logout()
    signal openNotifications()
    signal navigate(string page)

    implicitHeight: 56
    height: 56
    color: Theme.background

    // Bottom hairline
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Theme.border
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.gutter(root.width)
        anchors.rightMargin: Theme.gutter(root.width)
        spacing: Theme.spacingMD

        Text {
            textFormat: Text.PlainText
            text: root.pageTitle
            color: Theme.text
            font.family: Theme.headingFamily
            font.pixelSize: Theme.fontXL
            font.weight: Font.DemiBold
            font.letterSpacing: Theme.tracking(Theme.fontXL)
            elide: Text.ElideRight
            Layout.fillWidth: false
            Accessible.role: Accessible.Heading
        }

        Item { Layout.fillWidth: true }

        // Search field
        Rectangle {
            id: searchBox
            Layout.preferredWidth: root.width < 1100 ? 240 : 320
            Layout.preferredHeight: Theme.controlHeight
            radius: Theme.radiusSM
            color: Theme.surfaceAlt
            border.width: searchInput.activeFocus ? Theme.focusRing : 0
            border.color: Theme.accent

            Behavior on border.color { ColorAnimation { duration: 150 } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingMD
                anchors.rightMargin: Theme.spacingMD
                spacing: Theme.spacingSM

                Icon {
                    name: "search"
                    color: Theme.textFaint
                    size: 16
                }

                TextField {
                    id: searchInput
                    Layout.fillWidth: true
                    placeholderText: "Search jobs…"
                    color: Theme.text
                    placeholderTextColor: Theme.textFaint
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontMD
                    selectByMouse: true
                    background: Item {}
                    onAccepted: {
                        root.searchSubmitted(text);
                        text = "";
                        focus = false;
                    }
                }
            }
        }

        // Notifications bell (IconButton-like)
        Rectangle {
            id: bell
            Layout.preferredWidth: 32
            Layout.preferredHeight: 32
            radius: Theme.radiusSM
            color: bellHover.hovered ? Theme.surfaceAlt : "transparent"

            Behavior on color { ColorAnimation { duration: 150 } }

            Icon {
                anchors.centerIn: parent
                name: "bell"
                color: Theme.textMuted
                size: 16
            }

            // Badge
            Rectangle {
                visible: root.unreadNotifications > 0
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: -4
                anchors.rightMargin: -4
                width: Math.max(16, badgeLabel.implicitWidth + 8)
                height: 16
                radius: 8
                color: Theme.dangerFill
                border.width: 2
                border.color: Theme.background

                Text {
                    textFormat: Text.PlainText
                    id: badgeLabel
                    anchors.centerIn: parent
                    text: root.unreadNotifications > 9 ? "9+" : root.unreadNotifications
                    color: "white"
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontXS - 1
                    font.weight: Font.DemiBold
                }
            }

            Accessible.role: Accessible.Button
            Accessible.name: "Notifications"
            HoverHandler { id: bellHover; cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: root.openNotifications() }
            ToolTip.visible: bellHover.hovered
            ToolTip.delay: 600
            ToolTip.text: "Notifications"
        }

        // Theme switch
        ThemeSwitch {}

        // Avatar + dropdown
        Item {
            Layout.preferredWidth: 32
            Layout.preferredHeight: 32
            Accessible.role: Accessible.Button
            Accessible.name: "Account menu"

            Avatar {
                id: avatarCtl
                anchors.centerIn: parent
                size: 32
                name: (App && App.session) ? App.session.currentUserName : ""
                color: (App && App.session && App.session.currentUserAvatarColor) || Theme.accent
            }

            HoverHandler {
                id: avatarHover
                cursorShape: Qt.PointingHandCursor
            }
            TapHandler {
                onTapped: menuPopup.opened ? menuPopup.close() : menuPopup.open()
            }

            Popup {
                id: menuPopup
                x: parent.width - width
                y: parent.height + 6
                width: 240
                padding: Theme.spacingXS
                modal: false
                focus: true
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent

                background: Rectangle {
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.border
                    radius: Theme.radiusMD
                    // Menus cast the only shadows, with dialogs and toasts.
                    Shadow { radius: Theme.radiusMD }
                }

                contentItem: ColumnLayout {
                    spacing: 2

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingSM
                        Layout.topMargin: Theme.spacingXS
                        text: (App && App.session) ? App.session.currentUserName : ""
                        color: Theme.text
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSM
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingSM
                        Layout.bottomMargin: Theme.spacingXS
                        text: (App && App.session) ? App.session.currentUserEmail : ""
                        color: Theme.textMuted
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontXS
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.border
                    }

                    // Profile
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 32
                        radius: Theme.radiusSM
                        color: profileHover.hovered ? Theme.surfaceAlt : "transparent"
                        Behavior on color { ColorAnimation { duration: 150 } }
                        Text {
                            textFormat: Text.PlainText
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingSM
                            text: "Profile"
                            color: Theme.text
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontMD
                        }
                        HoverHandler { id: profileHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: { menuPopup.close(); root.navigate("profile"); } }
                    }

                    // Settings
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 32
                        radius: Theme.radiusSM
                        color: settingsHover.hovered ? Theme.surfaceAlt : "transparent"
                        Behavior on color { ColorAnimation { duration: 150 } }
                        Text {
                            textFormat: Text.PlainText
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingSM
                            text: "Settings"
                            color: Theme.text
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontMD
                        }
                        HoverHandler { id: settingsHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: { menuPopup.close(); root.navigate("settings"); } }
                    }

                    // Switch demo account expander
                    Rectangle {
                        id: demoHeader
                        Layout.fillWidth: true
                        Layout.preferredHeight: 32
                        radius: Theme.radiusSM
                        property bool expanded: false
                        color: demoHover.hovered ? Theme.surfaceAlt : "transparent"
                        Behavior on color { ColorAnimation { duration: 150 } }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingSM
                            anchors.rightMargin: Theme.spacingSM
                            Text {
                                textFormat: Text.PlainText
                                text: "Switch demo account"
                                color: Theme.text
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontMD
                                Layout.fillWidth: true
                            }
                            Icon {
                                name: demoHeader.expanded ? "chevron-down" : "chevron-right"
                                color: Theme.textMuted
                                size: 16
                            }
                        }
                        HoverHandler { id: demoHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: demoHeader.expanded = !demoHeader.expanded }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingMD
                        visible: demoHeader.expanded
                        spacing: 0

                        Repeater {
                            model: [
                                { key: "worker1",   label: "Eva Novak (worker)" },
                                { key: "worker2",   label: "Jakub Horak (worker)" },
                                { key: "employer1", label: "Prague Language School (employer)" },
                                { key: "employer2", label: "Café Novák (employer)" }
                            ]

                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 28
                                radius: Theme.radiusSM
                                color: demoRowHover.hovered ? Theme.surfaceAlt : "transparent"
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Text {
                                    textFormat: Text.PlainText
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.left: parent.left
                                    anchors.leftMargin: Theme.spacingSM
                                    text: modelData.label
                                    color: Theme.textMuted
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontSM
                                }
                                HoverHandler { id: demoRowHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler {
                                    onTapped: {
                                        menuPopup.close();
                                        if (App && App.auth) App.auth.loginAsDemo(modelData.key);
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.border
                    }

                    // Logout
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 32
                        radius: Theme.radiusSM
                        color: logoutHover.hovered ? Theme.surfaceAlt : "transparent"
                        Behavior on color { ColorAnimation { duration: 150 } }
                        Text {
                            textFormat: Text.PlainText
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingSM
                            text: "Log out"
                            color: Theme.danger
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontMD
                        }
                        HoverHandler { id: logoutHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: { menuPopup.close(); root.logout(); } }
                    }
                }
            }
        }
    }
}
