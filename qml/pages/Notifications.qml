import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Notification centre: every notification for the signed-in user, newest
// first. Opening one marks it read and goes to what it is about.
Item {
    id: root

    signal navigate(string page)

    readonly property int unread: App.notifications ? App.notifications.unreadCount : 0

    function _conversationExists(id) {
        for (let i = 0; i < App.conversations.count; ++i) {
            if (App.conversations.get(i).id === id) return true;
        }
        return false;
    }

    // Where a notification leads, or "" when it has nowhere to go.
    function targetFor(kind, linkId) {
        switch (kind) {
        case "application":
        case "application_status":
        case "application_withdrawn":
        case "new_application":
        case "job":
        case "review":
            return linkId > 0 ? "jobDetail:" + linkId : "";
        case "message":
            return linkId > 0 && _conversationExists(linkId) ? "messages:" + linkId : "messages";
        case "post":
        case "comment":
            return "feed";
        case "welcome":
            return "find";
        default:
            return "";
        }
    }

    function open(id, kind, linkId) {
        const target = targetFor(kind, linkId);
        App.notificationsModel.markRead(id);
        if (target !== "") root.navigate(target);
    }

    function iconFor(kind) {
        switch (kind) {
        case "application":
        case "new_application": return "file-text";
        case "application_status": return "circle-check";
        case "application_withdrawn": return "x";
        case "job": return "briefcase";
        case "review": return "star";
        case "message": return "message-circle";
        case "post": return "users";
        case "comment": return "message-square";
        case "welcome": return "house";
        default: return "bell";
        }
    }

    ColumnLayout {
        id: page
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        x: Theme.gutter(root.width)
        width: Math.min(root.width - Theme.gutter(root.width) * 2, 880)
        spacing: 0

        // Intro line: unread count and the bulk action.
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXL
            Layout.bottomMargin: Theme.spacingSM
            Layout.minimumHeight: Theme.controlHeightCompact
            spacing: Theme.spacingMD
            visible: App.notificationsModel.count > 0

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: root.unread === 0
                      ? "Nothing unread."
                      : root.unread + " unread of " + App.notificationsModel.count
                color: Theme.textMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontMD
                elide: Text.ElideRight
            }

            TextButton {
                visible: root.unread > 0
                text: "Mark all read"
                icon: "check"
                onClicked: App.notificationsModel.markAllRead()
            }
        }

        Divider { Layout.fillWidth: true; visible: list.visible }

        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: count > 0
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: App.notificationsModel
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: Item {
                id: row
                readonly property int notificationId: model.id
                readonly property string kind: model.kind
                readonly property string title: model.title
                readonly property string body: model.body
                readonly property int linkId: model.linkId
                readonly property bool read: model.read
                readonly property string createdAtDisplay: model.createdAtDisplay

                readonly property bool linked: root.targetFor(kind, linkId) !== ""

                width: ListView.view.width
                implicitHeight: content.implicitHeight + Theme.spacingLG * 2
                height: implicitHeight

                Accessible.role: Accessible.Button
                Accessible.name: (row.read ? "" : "Unread: ") + row.title

                Rectangle {
                    anchors.fill: parent
                    color: rowHover.hovered ? Theme.surfaceAlt : "transparent"
                }

                // Unread: 6px accent dot in the left margin.
                Rectangle {
                    visible: !row.read
                    x: Theme.spacingSM
                    y: Theme.spacingLG + 7
                    width: 6; height: 6; radius: 3
                    color: Theme.accent
                }

                RowLayout {
                    id: content
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.topMargin: Theme.spacingLG
                    anchors.leftMargin: Theme.spacingXL
                    anchors.rightMargin: Theme.spacingSM
                    spacing: Theme.spacingMD

                    Icon {
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 2
                        name: root.iconFor(row.kind)
                        size: 16
                        color: row.read ? Theme.textFaint : Theme.textMuted
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        spacing: 2

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: row.title
                            color: Theme.text
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontMD
                            font.bold: !row.read
                            elide: Text.ElideRight
                        }

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: text.length > 0
                            text: row.body
                            color: Theme.textMuted
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSM
                            lineHeight: Theme.lineHeightBody
                            wrapMode: Text.Wrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 1
                        text: row.createdAtDisplay
                        color: Theme.textFaint
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontXS
                        horizontalAlignment: Text.AlignRight
                    }

                    // Keeps its space when there is nowhere to go so times line up.
                    Item {
                        Layout.alignment: Qt.AlignTop
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 18
                        Icon {
                            anchors.centerIn: parent
                            visible: row.linked
                            name: "chevron-right"
                            size: 16
                            color: Theme.textFaint
                        }
                    }
                }

                Divider {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                }

                HoverHandler {
                    id: rowHover
                    cursorShape: (row.linked || !row.read) ? Qt.PointingHandCursor : Qt.ArrowCursor
                }
                TapHandler { onTapped: root.open(row.notificationId, row.kind, row.linkId) }
            }
        }

        EmptyState {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXL
            visible: App.notificationsModel.count === 0
            icon: "bell"
            title: "No notifications yet"
            body: "When someone applies, replies or reviews your work, it shows up here."
        }

        Item {
            Layout.fillHeight: true
            visible: App.notificationsModel.count === 0
        }
    }
}
