import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Navigation column on the page background with a hairline at the right.
// The Gigvanta lockup at the top; each item an inset rounded row. The
// current item gets the accentSoft fill, Theme.text label in weight 600 and
// an accentText icon; hover is a faint tint.
Rectangle {
    id: root

    // Public API
    property string currentPage: "home"
    property int notificationCount: 0
    property int unreadMessageCount: 0
    property bool collapsed: false

    signal navigate(string page)

    width: collapsed ? 72 : 240
    color: Theme.background

    Behavior on width { NumberAnimation { duration: Theme.animSlow; easing.type: Theme.easingInOut } }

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

    readonly property int _inset: 12          // row inset from the column edges
    readonly property int _iconX: 26          // icon x inside the column (lines up with the mark)

    ColumnLayout {
        anchors.fill: parent
        anchors.rightMargin: 1
        spacing: 0

        // Lockup (same height as the TopBar so the hairlines line up)
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 64
            clip: true
            Wordmark {
                x: root._iconX - 2
                anchors.verticalCenter: parent.verticalCenter
                size: 20
                markSize: 22
                wordOpacity: root.collapsed ? 0 : 1
                Behavior on wordOpacity { NumberAnimation { duration: Theme.animMedium; easing.type: Theme.easing } }
            }
        }

        // Nav items
        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingLG
            spacing: 2

            Repeater {
                model: root.items

                delegate: Item {
                    id: row
                    required property var modelData
                    required property int index
                    objectName: "sidebarRow_" + modelData.key
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? 40 : 0

                    visible: !root._hidden(modelData.key)

                    // Edit job belongs to My jobs, where it is opened from.
                    readonly property bool active: (root.currentPage === "editJob" ? "myJobs" : root.currentPage)
                                                   === modelData.key
                    readonly property bool isMessages: modelData.key === "messages"
                    readonly property int badgeValue: isMessages ? root.unreadMessageCount : 0

                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    // Say the unread count too (the badge and tooltip show it),
                    // and which row is the current page.
                    Accessible.name: badgeValue > 0 ? modelData.label + ", " + badgeValue + " unread"
                                                    : modelData.label
                    Accessible.checkable: true
                    Accessible.checked: active
                    Keys.onReturnPressed: root.navigate(modelData.key)
                    Keys.onSpacePressed: root.navigate(modelData.key)

                    Rectangle {
                        id: pill
                        anchors.fill: parent
                        anchors.leftMargin: root._inset
                        anchors.rightMargin: root._inset
                        radius: Theme.radiusSM
                        color: row.active ? Theme.accentSoft
                             : hover.hovered ? Theme.hover : "transparent"
                        // Keyboard focus only (see FocusRing): a row that kept
                        // focus mustn't stay ringed while the mouse moves on.
                        border.width: row.activeFocus && App.input.keyboard ? Theme.focusRing : 0
                        border.color: Theme.focus
                        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: root._iconX
                        anchors.rightMargin: root._inset + Theme.spacingMD
                        spacing: Theme.spacingMD

                        Icon {
                            name: row.modelData.icon
                            color: row.active ? Theme.accentText : hover.hovered ? Theme.text : Theme.textMuted
                            size: 18
                            Layout.preferredWidth: 18
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: row.modelData.label
                            color: row.active || hover.hovered ? Theme.text : Theme.textMuted
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontMD
                            font.weight: row.active ? Font.DemiBold : Font.Medium
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            opacity: root.collapsed ? 0 : 1
                            Behavior on opacity { NumberAnimation { duration: Theme.animMedium; easing.type: Theme.easing } }
                            Behavior on color { ColorAnimation { duration: Theme.animFast } }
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
                        color: Theme.counterFill
                        border.width: 2
                        border.color: Theme.background
                        x: root._iconX + 18 - 4
                        y: 8
                    }

                    HoverHandler {
                        id: hover
                        cursorShape: Qt.PointingHandCursor
                    }

                    // Collapsed, the rows are icons only: name them on hover
                    // or keyboard focus, beside the pill.
                    MwToolTip {
                        objectName: "sidebarTip_" + row.modelData.key
                        visible: root.collapsed && (hover.hovered || (row.activeFocus && App.input.keyboard))
                        delay: 400
                        text: row.modelData.label + (row.badgeValue > 0 ? " (" + row.badgeValue + " unread)" : "")
                        x: row.width - root._inset + Theme.spacingSM
                        y: Math.round((row.height - height) / 2)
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
            Layout.preferredHeight: 60

            IconButton {
                objectName: "sidebarCollapseButton"
                x: root._iconX - 7
                anchors.verticalCenter: parent.verticalCenter
                icon: root.collapsed ? "chevron-right" : "chevron-left"
                accessibleName: root.collapsed ? "Expand sidebar" : "Collapse sidebar"
                toolTip: accessibleName
                toolTipItem.x: width + Theme.spacingSM
                toolTipItem.y: Math.round((height - toolTipItem.height) / 2)
                onClicked: root.collapsed = !root.collapsed
            }
        }
    }
}
