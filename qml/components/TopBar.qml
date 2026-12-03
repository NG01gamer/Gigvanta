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

    implicitHeight: 60
    height: 60
    color: Theme.surface

    // Bottom 1px border
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Theme.border
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.spacingXL
        anchors.rightMargin: Theme.spacingXL
        spacing: Theme.spacingLG

        Text {
            textFormat: Text.PlainText
            text: root.pageTitle
            color: Theme.text
            font.family: Qt.application.font.family
            font.pixelSize: Theme.fontXL
            font.bold: true
            elide: Text.ElideRight
            Layout.fillWidth: false
        }

        Item { Layout.fillWidth: true }

        // Search field
        Rectangle {
            id: searchBox
            Layout.preferredWidth: 320
            Layout.preferredHeight: 38
            radius: Theme.radiusMD
            color: Theme.surfaceAlt
            border.width: 1
            border.color: searchInput.activeFocus ? Theme.accent : Theme.border

            Behavior on border.color { ColorAnimation { duration: 150 } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingMD
                anchors.rightMargin: Theme.spacingMD
                spacing: Theme.spacingSM

                Text {
                    textFormat: Text.PlainText
                    text: "⌕"
                    color: Theme.textMuted
                    font.family: Qt.application.font.family
                    font.pixelSize: Theme.fontLG
                }

                TextField {
                    id: searchInput
                    Layout.fillWidth: true
                    placeholderText: "Search jobs…"
                    color: Theme.text
                    placeholderTextColor: Theme.textMuted
                    font.family: Qt.application.font.family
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
            Layout.preferredWidth: 38
            Layout.preferredHeight: 38
            radius: 19
            color: bellHover.hovered ? Theme.surfaceAlt : "transparent"

            Behavior on color { ColorAnimation { duration: 150 } }

            Text {
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: "◎"
                color: Theme.text
                font.family: Qt.application.font.family
                font.pixelSize: Theme.fontLG
            }

            // Badge
            Rectangle {
                visible: root.unreadNotifications > 0
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 2
                anchors.rightMargin: 2
                width: Math.max(16, badgeLabel.implicitWidth + 8)
                height: 16
                radius: 8
                color: Theme.danger
                border.width: 2
                border.color: Theme.surface

                Text {
                    textFormat: Text.PlainText
                    id: badgeLabel
                    anchors.centerIn: parent
                    text: root.unreadNotifications > 9 ? "9+" : root.unreadNotifications
                    color: "white"
                    font.family: Qt.application.font.family
                    font.pixelSize: Theme.fontXS
                    font.bold: true
                }
            }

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
            Layout.preferredWidth: 40
            Layout.preferredHeight: 40

            Avatar {
                id: avatarCtl
                anchors.centerIn: parent
                size: 36
                name: (App && App.session) ? App.session.currentUserName : ""
                color: Theme.accent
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
                        font.family: Qt.application.font.family
                        font.pixelSize: Theme.fontSM
                        font.bold: true
                        elide: Text.ElideRight
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingSM
                        Layout.bottomMargin: Theme.spacingXS
                        text: (App && App.session) ? App.session.currentUserEmail : ""
                        color: Theme.textMuted
                        font.family: Qt.application.font.family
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
                            font.family: Qt.application.font.family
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
                            font.family: Qt.application.font.family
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
                                font.family: Qt.application.font.family
                                font.pixelSize: Theme.fontMD
                                Layout.fillWidth: true
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: demoHeader.expanded ? "▾" : "▸"
                                color: Theme.textMuted
                                font.family: Qt.application.font.family
                                font.pixelSize: Theme.fontSM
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
                                    font.family: Qt.application.font.family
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
                            text: "Logout"
                            color: Theme.danger
                            font.family: Qt.application.font.family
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
