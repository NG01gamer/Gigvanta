import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Flat navigation column: no filled highlight. The current item gets
// Theme.accentText text and icon plus a 2px accent bar at the left edge.
Rectangle {
    id: root

    // Public API
    property string currentPage: "home"
    property int notificationCount: 0
    property int unreadMessageCount: 0
    property bool collapsed: false

    signal navigate(string page)

    width: collapsed ? 64 : 232
    color: Theme.surface

    Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

    // Right hairline
    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: Theme.border
    }

    readonly property var items: [
        { key: "home",         label: "Home",            icon: "house" },
        { key: "find",         label: "Find work",       icon: "search" },
        { key: "feed",         label: "Community",       icon: "users" },
        { key: "post",         label: "Post a job",      icon: "square-pen" },
        { key: "myJobs",       label: "My jobs",         icon: "briefcase" },
        { key: "applications", label: "My applications", icon: "file-text" },
        { key: "saved",        label: "Saved jobs",      icon: "star" },
        { key: "messages",     label: "Messages",        icon: "message-square" },
        { key: "profile",      label: "Profile",         icon: "user" },
        { key: "settings",     label: "Settings",        icon: "settings" }
    ]

    function _hidden(key) {
        if (!App || !App.session) return false;
        var role = App.session.currentUserRole;
        if (key === "post" && role === "worker") return true;
        if (key === "applications" && role === "employer") return true;
        if (key === "saved" && role === "employer") return true;
        if (key === "myJobs" && role !== "employer") return true;
        return false;
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.rightMargin: 1
        spacing: 0

        // Logo header (same height as the TopBar so the hairlines line up)
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 56
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 18
                anchors.rightMargin: Theme.spacingLG
                spacing: Theme.spacingMD

                Logo {
                    size: 28
                    Layout.preferredWidth: 28
                    Layout.preferredHeight: 28
                }
                Text {
                    textFormat: Text.PlainText
                    text: "MicroWork"
                    color: Theme.text
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontLG + 2
                    font.weight: Font.Bold
                    font.letterSpacing: -0.3
                    opacity: root.collapsed ? 0 : 1
                    Behavior on opacity { NumberAnimation { duration: 180 } }
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
            }
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: Theme.border
            }
        }

        // Nav items
        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingLG
            spacing: 0

            Repeater {
                model: root.items

                delegate: Item {
                    id: row
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? 40 : 0

                    visible: !root._hidden(modelData.key)

                    readonly property bool active: root.currentPage === modelData.key
                    readonly property bool isMessages: modelData.key === "messages"
                    readonly property int badgeValue: isMessages ? root.unreadMessageCount : 0

                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: modelData.label
                    Accessible.checked: active
                    Keys.onReturnPressed: root.navigate(modelData.key)
                    Keys.onSpacePressed: root.navigate(modelData.key)

                    Rectangle {
                        anchors.fill: parent
                        color: hover.hovered && !row.active ? Theme.surfaceAlt : "transparent"
                        border.width: row.activeFocus ? Theme.focusRing : 0
                        border.color: Theme.accent
                    }

                    // Current-page bar at the left edge
                    Rectangle {
                        width: 2
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        color: Theme.accent
                        visible: row.active
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 24
                        anchors.rightMargin: Theme.spacingLG
                        spacing: Theme.spacingMD

                        Icon {
                            name: row.modelData.icon
                            color: row.active ? Theme.accentText : Theme.textMuted
                            size: 16
                            Layout.preferredWidth: 16
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: row.modelData.label
                            color: row.active ? Theme.accentText : Theme.text
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontMD
                            font.weight: row.active ? Font.DemiBold : Font.Normal
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            opacity: root.collapsed ? 0 : 1
                            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        }

                        // Unread counter for messages
                        Badge {
                            visible: row.badgeValue > 0 && !root.collapsed
                            kind: "counter"
                            text: row.badgeValue > 9 ? "9+" : String(row.badgeValue)
                        }
                    }

                    // Collapsed-mode unread dot (top-right of the icon)
                    Rectangle {
                        visible: row.badgeValue > 0 && root.collapsed
                        width: 8
                        height: 8
                        radius: 4
                        color: Theme.dangerFill
                        x: 24 + 16 - 3
                        y: 10
                    }

                    HoverHandler {
                        id: hover
                        cursorShape: Qt.PointingHandCursor
                    }

                    TapHandler {
                        onTapped: root.navigate(row.modelData.key)
                    }
                }
            }
        }

        Item { Layout.fillHeight: true }

        // Collapse toggle at the bottom-left
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 52

            IconButton {
                anchors.left: parent.left
                anchors.leftMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                icon: root.collapsed ? "chevron-right" : "chevron-left"
                accessibleName: root.collapsed ? "Expand sidebar" : "Collapse sidebar"
                onClicked: root.collapsed = !root.collapsed
            }
        }
    }
}
