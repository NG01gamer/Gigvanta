import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Someone else's public profile: about, open jobs, reviews and posts.
Item {
    id: root

    property int userId: 0
    property var profile: ({})
    property var jobs: []
    property int tab: 0   // 0 about, 1 jobs, 2 reviews, 3 posts

    signal navigate(string page)
    signal back()

    function reload() {
        profile = App.profiles.publicProfile(userId);
        jobs = profile.role === "employer" ? App.profiles.openJobsBy(userId) : [];
    }
    onUserIdChanged: reload()
    Component.onCompleted: reload()

    Connections { target: App.safety;  function onChanged() { root.reload(); } }
    Connections { target: App.reviews; function onChanged() { root.reload(); } }
    Connections { target: App.saved;   function onChanged() { root.reload(); } }

    readonly property bool unavailable: !!profile.unavailable
    readonly property int _completed: profile.completedJobs || 0
    readonly property string completedText: _completed + (_completed === 1 ? " completed job" : " completed jobs")
    readonly property var tabs: profile.role === "employer"
        ? [{ key: 0, label: "About" }, { key: 1, label: "Open jobs (" + (profile.openJobs || 0) + ")" },
           { key: 2, label: "Reviews (" + (profile.reviewCount || 0) + ")" }, { key: 3, label: "Posts (" + (profile.postCount || 0) + ")" }]
        : [{ key: 0, label: "About" }, { key: 2, label: "Reviews (" + (profile.reviewCount || 0) + ")" },
           { key: 3, label: "Posts (" + (profile.postCount || 0) + ")" }]

    ScrollView {
        id: scroll
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true

        ColumnLayout {
            width: scroll.availableWidth - Theme.spacingXL * 2
            x: Theme.spacingXL
            spacing: Theme.spacingLG

            Item { Layout.preferredHeight: Theme.spacingSM }

            SecondaryButton { text: "Back"; icon: "arrow-left"; onClicked: root.back() }

            EmptyState {
                Layout.fillWidth: true
                Layout.preferredHeight: 280
                visible: root.unavailable || !root.profile.id
                icon: "ban"
                title: root.profile.id ? "This profile isn't available" : "Profile not found"
                body: root.profile.blockedByMe ? "You've blocked " + root.profile.name + "."
                                               : "You can't view this person's profile."
                actionText: root.profile.blockedByMe ? "Unblock" : ""
                onActionClicked: App.safety.unblock(root.userId)
            }

            // Header
            Card {
                Layout.fillWidth: true
                visible: !root.unavailable && !!root.profile.id

                RowLayout {
                    width: parent.width
                    spacing: Theme.spacingLG

                    Avatar { name: root.profile.name || ""; color: root.profile.avatarColor || Theme.accent; size: 72 }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingXS
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: root.profile.name || ""
                            color: Theme.text
                            font.pixelSize: Theme.fontXXL
                            font.family: Theme.headingFamily
                            font.bold: true
                            elide: Text.ElideRight
                        }
                        RowLayout {
                            spacing: Theme.spacingSM
                            Badge {
                                text: root.profile.role === "employer" ? "Employer" : "Worker"
                                color: root.profile.role === "employer" ? Theme.warning : Theme.accent
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: "Member since " + (root.profile.memberSince || "")
                                      + (root.profile.location ? " · " + root.profile.location : "")
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                            }
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: root.profile.reviewCount > 0
                                  ? "★ " + Number(root.profile.rating).toFixed(1) + "  ·  " + root.profile.reviewCount
                                    + (root.profile.reviewCount === 1 ? " review" : " reviews")
                                    + "  ·  " + root.completedText
                                  : "No reviews yet  ·  " + root.completedText
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                        }
                    }

                    ColumnLayout {
                        Layout.alignment: Qt.AlignTop
                        spacing: Theme.spacingSM
                        PrimaryButton {
                            Layout.fillWidth: true
                            text: "Message"
                            icon: "message-square"
                            onClicked: {
                                const cid = App.messaging.openConversation(root.userId, 0);
                                if (cid > 0) root.navigate("messages:" + cid);
                            }
                        }
                        SecondaryButton {
                            Layout.fillWidth: true
                            readonly property string link: { root.profile; App.online.syncing; return App.online.shareLink("user", root.userId); }
                            visible: link.length > 0
                            text: "Copy profile link"
                            icon: "link"
                            onClicked: if (App.online.copyShareLink("user", root.userId)) toast.show("Link copied.", "success")
                        }
                        RowLayout {
                            spacing: Theme.spacingSM
                            SecondaryButton { text: "Report"; icon: "flag"; onClicked: reportDialog.openFor("user", root.userId, root.profile.name) }
                            SecondaryButton { text: "Block"; onClicked: blockDialog.open() }
                        }
                    }
                }
            }

            // Tabs
            Row {
                visible: !root.unavailable && !!root.profile.id
                spacing: Theme.spacingSM
                Repeater {
                    model: root.tabs
                    delegate: Tag {
                        required property var modelData
                        text: modelData.label
                        interactive: true
                        selected: root.tab === modelData.key
                        onClicked: root.tab = modelData.key
                    }
                }
            }

            // About
            Card {
                Layout.fillWidth: true
                visible: !root.unavailable && !!root.profile.id && root.tab === 0
                ColumnLayout {
                    width: parent.width
                    spacing: Theme.spacingMD
                    Text { textFormat: Text.PlainText; text: "About"; color: Theme.text; font.pixelSize: Theme.fontLG; font.bold: true }
                    Text {
                        Layout.fillWidth: true
                        text: root.profile.bio || "No bio yet."
                        font.italic: !root.profile.bio
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontMD
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }
                    Text { textFormat: Text.PlainText; text: "Skills"; color: Theme.text; font.pixelSize: Theme.fontMD; font.bold: true; visible: !!root.profile.skills }
                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM
                        Repeater {
                            model: root.profile.skills ? String(root.profile.skills).split(",") : []
                            delegate: Tag { required property var modelData; text: String(modelData).trim() }
                        }
                    }
                    Text { textFormat: Text.PlainText; text: "Experience"; color: Theme.text; font.pixelSize: Theme.fontMD; font.bold: true; visible: !!root.profile.experience }
                    Text {
                        Layout.fillWidth: true
                        visible: !!root.profile.experience
                        text: root.profile.experience || ""
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontMD
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }
                }
            }

            // Open jobs (employers)
            Repeater {
                model: root.tab === 1 && !root.unavailable ? root.jobs : []
                delegate: JobCard {
                    required property var modelData
                    Layout.fillWidth: true
                    jobData: modelData
                    onClicked: root.navigate("jobDetail:" + modelData.id)
                    onSaveToggled: App.saved.toggle(modelData.id)
                    onApplyRequested: root.navigate("jobDetail:" + modelData.id)
                }
            }
            EmptyState {
                Layout.fillWidth: true
                Layout.preferredHeight: 200
                visible: root.tab === 1 && !root.unavailable && root.jobs.length === 0
                title: "No open jobs right now"
                body: "Follow along in Community to hear about new work."
            }

            // Reviews
            Card {
                Layout.fillWidth: true
                visible: !root.unavailable && root.tab === 2
                ColumnLayout {
                    width: parent.width
                    spacing: Theme.spacingMD
                    ReviewsListModel { id: reviews; targetUserId: root.userId }
                    Repeater {
                        model: reviews
                        delegate: ColumnLayout {
                            required property var model
                            Layout.fillWidth: true
                            spacing: 2
                            Text {
                                textFormat: Text.PlainText
                                text: "★".repeat(model.rating) + "☆".repeat(5 - model.rating) + "   " + model.reviewerName
                                      + " · " + model.createdAtDisplay
                                color: Theme.text
                                font.pixelSize: Theme.fontSM
                            }
                            Text {
                                Layout.fillWidth: true
                                text: model.comment
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                            }
                        }
                    }
                    Text { textFormat: Text.PlainText; visible: reviews.count === 0; text: "No reviews yet."; color: Theme.textMuted; font.pixelSize: Theme.fontSM }
                }
            }

            // Posts
            FeedListModel { id: theirPosts; authorFilter: root.tab === 3 ? root.userId : -1 }
            Repeater {
                model: root.tab === 3 && !root.unavailable ? theirPosts : null
                delegate: PostCard {
                    required property var model
                    Layout.fillWidth: true
                    postId: model.id
                    authorId: model.authorId
                    authorName: model.authorName
                    authorRole: model.authorRole
                    authorColor: model.authorColor
                    body: model.body
                    createdAtDisplay: model.createdAtDisplay
                    likeCount: model.likeCount
                    likedByMe: model.likedByMe
                    commentCount: model.commentCount
                    mine: model.mine
                    onReportRequested: function(kind, targetId, label) { reportDialog.openFor(kind, targetId, label) }
                    onBlockRequested: blockDialog.open()
                }
            }
            EmptyState {
                Layout.fillWidth: true
                Layout.preferredHeight: 200
                visible: root.tab === 3 && !root.unavailable && theirPosts.count === 0
                title: "No posts yet"
                body: (root.profile.name || "They") + " hasn't posted in Community."
            }

            Item { Layout.preferredHeight: Theme.spacingXL }
        }
    }

    ReportDialog { id: reportDialog }

    MwDialog {
        id: blockDialog
        title: "Block " + (root.profile.name || "") + "?"
        body: "You won't see their posts, jobs or messages, and they can't message you. You can unblock them in Settings."
        confirmText: "Block"
        danger: true
        onAccepted: App.safety.block(root.userId)
    }
}
