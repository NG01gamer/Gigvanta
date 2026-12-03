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

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingXL
        spacing: Theme.spacingLG

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD
            visible: App.notificationsModel.count > 0

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: root.unread === 0
                      ? "You're all caught up."
                      : root.unread + (root.unread === 1 ? " unread notification" : " unread notifications")
                color: Theme.textMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSM
                elide: Text.ElideRight
            }

            SecondaryButton {
                visible: root.unread > 0
                text: "Mark all as read"
                onClicked: App.notificationsModel.markAllRead()
            }
        }

        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: count > 0
            clip: true
            spacing: Theme.spacingSM
            boundsBehavior: Flickable.StopAtBounds
            model: App.notificationsModel
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: Rectangle {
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
                radius: Theme.radiusLG
                color: rowHover.hovered ? Theme.surfaceAlt : Theme.surface
                border.width: 1
                border.color: row.read ? Theme.border
                                       : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)

                Behavior on color { ColorAnimation { duration: Theme.animFast } }

                RowLayout {
                    id: content
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Theme.spacingLG
                    anchors.rightMargin: Theme.spacingLG
                    spacing: Theme.spacingMD

                    // Unread dot; keeps its space when read so rows line up.
                    Item {
                        Layout.preferredWidth: 10
                        Layout.preferredHeight: 10
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 5
                        Rectangle {
                            anchors.fill: parent
                            radius: 5
                            color: Theme.accent
                            visible: !row.read
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingMD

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
                                text: row.createdAtDisplay
                                color: Theme.textMuted
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontXS
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: text.length > 0
                            text: row.body
                            color: Theme.textMuted
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSM
                            wrapMode: Text.Wrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        visible: row.linked
                        text: "›"
                        color: Theme.textMuted
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontXL
                    }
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
            Layout.fillHeight: true
            visible: App.notificationsModel.count === 0
            iconText: "◎"
            title: "No notifications yet"
            body: "When someone applies, replies or reviews your work, you'll see it here."
        }
    }
}
