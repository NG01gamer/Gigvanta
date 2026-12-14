import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Notification centre: every notification for the signed-in user, newest
// first. Opening one marks it read and goes to what it is about.
Item {
    id: root
    objectName: "notificationsPage"

    signal navigate(string page)

    readonly property int unread: App.notifications ? App.notifications.unreadCount : 0

    function _conversationExists(id) {
        return App.conversations.getById(id).id === id;
    }

    // Where a notification leads, or "" when it has nowhere to go.
    function targetFor(kind, linkId, title) {
        switch (kind) {
        case "application":
        case "application_status":
        case "application_withdrawn":
        case "new_application":
        case "job":
        case "job_closed":
        case "job_hidden":
        // Someone working on the employer's job no longer meets its age
        // rules: the job, from where its applicants and Confirm completion
        // are a click away.
        case "job_age_rules":
            return linkId > 0 ? "jobDetail:" + linkId : "";
        case "review":
            // A review is always about the person notified; their received
            // reviews are listed on their own profile (the job page only
            // shows the employer's reputation).
            return "profile";
        case "job_removed":
            return "applications";
        case "message":
            return linkId > 0 && _conversationExists(linkId) ? "messages:" + linkId : "messages";
        case "post":
        case "comment":
            // The post it is about, with its comments open.
            return linkId > 0 ? "feed:post:" + linkId : "feed";
        case "welcome":
            return "find";
        case "verification":
            // A moderator's decision on the employer's own request, or a
            // request that expired: their status is in Settings.
            return "settings:verification";
        case "listing_review":
            // A moderator's decision on the employer's own first listing
            // (20261229000100_listing_review.sql): the job, in its own page.
            return linkId > 0 ? "jobDetail:" + linkId : "myJobs";
        case "profile_private":
            // A year of birth made the profile private: the switch is in Settings.
            return "settings";
        case "moderation":
            // A Gigvanta moderator acted on the person's own job, post or
            // comment (the server's 20261222000000_admins.sql). An edited
            // job opens; a removed comment opens Community on its post while
            // that is still there, a removed post Community; a removed job
            // is gone.
            if (/job edited/i.test(title || ""))
                return linkId > 0 ? "jobDetail:" + linkId : "";
            if (/(post|comment) removed/i.test(title || ""))
                return linkId > 0 && App.posts.postVisible(linkId) ? "feed:post:" + linkId : "feed";
            return "";
        default:
            return "";
        }
    }

    function open(id, kind, linkId, title) {
        const target = targetFor(kind, linkId, title);
        App.notificationsModel.markRead(id);
        if (target !== "") root.navigate(target);
    }

    // A status change that went against the worker (declined, a place
    // cancelled, an application closed, age rules no longer met) doesn't
    // get the acceptance's check.
    function iconFor(kind, title) {
        switch (kind) {
        case "application":
        case "new_application": return "file-text";
        case "application_status":
            return /age rules/i.test(title || "") ? "circle-alert"
                 : /reject|cancel|closed|not accepted/i.test(title || "") ? "x" : "circle-check";
        case "job_closed": return "briefcase";
        case "application_withdrawn":
        case "job_removed": return "x";
        case "job": return "briefcase";
        case "review": return "star";
        case "message": return "message-circle";
        case "post": return "users";
        case "comment": return "message-square";
        case "welcome": return "house";
        // Moderation: a job hidden after reports, an account's messaging
        // limited, a moderator's edit or removal, a report reviewed.
        case "job_hidden":
        case "job_age_rules":
        case "account_restricted":
        case "moderation": return "circle-alert";
        case "report_reviewed": return "flag";
        case "profile_private": return "user";
        case "listing_review":
            return /not approved/i.test(title || "") ? "x" : "circle-check";
        // A reply from Gigvanta support (20261229000200_support.sql): the
        // reply is the notice's text; the whole thread is on the website.
        case "support": return "message-circle";
        case "verification":
            return /not approved/i.test(title || "") ? "x"
                 : /expired/i.test(title || "") ? "clock" : "circle-check";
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

        // Intro: the unread figure as a statement, and the bulk action.
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXXL
            Layout.bottomMargin: Theme.spacingXL
            spacing: Theme.spacingMD
            visible: App.notificationsModel.count > 0

            Text {
                textFormat: Text.PlainText
                Layout.alignment: Qt.AlignBaseline
                text: root.unread === 0 ? "All caught up." : root.unread + " unread"
                color: Theme.text
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontXXL
                font.weight: Font.Bold
                font.letterSpacing: Theme.tracking(Theme.fontXXL)
                Accessible.role: Accessible.Heading
                Accessible.name: text
            }
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignBaseline
                text: root.unread === 0
                      ? App.notificationsModel.count + (App.notificationsModel.count === 1 ? " notification" : " notifications")
                      : "of " + App.notificationsModel.count
                color: Theme.textFaint
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontLG
                font.weight: Font.Medium
                elide: Text.ElideRight
            }

            TextButton {
                Layout.alignment: Qt.AlignVCenter
                visible: root.unread > 0
                text: "Mark all read"
                icon: "check"
                onClicked: App.notificationsModel.markAllRead()
            }
        }

        Divider { Layout.fillWidth: true; visible: list.visible }

        ListView {
            id: list
            objectName: "notificationsList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            // A row's focus ring sits 4px outside it, which the clip cut off
            // (no sides, and no top on the first row). The list reaches that
            // far past the column on each side and above, and its margins
            // keep the rows where they were, so the ring has room.
            readonly property int ringRoom: Theme.focusRing * 2
            Layout.leftMargin: -ringRoom
            Layout.rightMargin: -ringRoom
            Layout.topMargin: -ringRoom
            leftMargin: ringRoom
            rightMargin: ringRoom
            topMargin: ringRoom
            bottomMargin: ringRoom
            visible: count > 0
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: App.notificationsModel
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: ListRow {
                id: row
                objectName: "notificationRow"
                readonly property int notificationId: model.id
                readonly property string kind: model.kind
                readonly property string title: model.title
                readonly property string body: model.body
                readonly property int linkId: model.linkId
                readonly property bool read: model.read
                readonly property string createdAtDisplay: model.createdAtDisplay

                readonly property bool linked: root.targetFor(kind, linkId, title) !== ""

                width: ListView.view.width - ListView.view.ringRoom * 2
                height: implicitHeight
                clickable: true
                tintOutset: 0
                // The forward chevron slides in on hover where the row leads
                // somewhere; the padding stays so times line up.
                showChevron: row.linked
                topPadding: Theme.spacingXL - 4
                bottomPadding: Theme.spacingXL - 4
                leftPadding: Theme.spacingXL
                rightPadding: Theme.spacingXL + Theme.spacingSM
                rowSpacing: Theme.spacingLG
                // The title alone repeats ("New message from Eva"); the
                // preview and time tell the rows apart.
                accessibleName: (row.read ? "" : "Unread: ") + row.title
                                + (row.body ? ": " + row.body : "") + (row.createdAtDisplay ? ", " + row.createdAtDisplay : "")
                onClicked: root.open(row.notificationId, row.kind, row.linkId, row.title)

                // Unread: an indicator dot in the left margin.
                Rectangle {
                    parent: row
                    visible: !row.read
                    x: Theme.spacingSM - 1
                    y: row.topPadding + 18 - 3
                    width: 6; height: 6; radius: 3
                    color: Theme.indicator
                }

                // Kind icon in a small square: outlined when read, a soft
                // accent tint while unread.
                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    radius: Theme.radiusSM
                    color: row.read ? "transparent" : Theme.accentSoft
                    border.width: row.read ? 1 : 0
                    border.color: Theme.border
                    Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                    Icon {
                        anchors.centerIn: parent
                        name: root.iconFor(row.kind, row.title)
                        size: 16
                        color: row.read ? Theme.textFaint : Theme.accentText
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 4

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: row.title
                        color: Theme.text
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontLG
                        font.weight: row.read ? Font.Medium : Font.DemiBold
                        font.letterSpacing: Theme.tracking(Theme.fontLG)
                        elide: Text.ElideRight
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: row.body
                        color: Theme.textMuted
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontMD
                        lineHeight: Theme.lineHeightBody
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                        elide: Text.ElideRight
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 3
                    text: row.createdAtDisplay
                    color: row.read ? Theme.textFaint : Theme.accentText
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontXS
                    font.weight: Font.Medium
                    horizontalAlignment: Text.AlignRight
                }
            }
        }

        EmptyState {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXXL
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
