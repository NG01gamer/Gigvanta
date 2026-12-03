import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Community: short posts from workers and employers.
Item {
    id: root

    signal navigate(string page)

    property int pendingBlockId: 0
    property string pendingBlockName: ""
    property int pendingDeleteId: 0

    function openProfile(userId) {
        root.navigate(userId === App.session.currentUserId ? "profile" : "user:" + userId);
    }

    ScrollView {
        id: scroll
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true

        ColumnLayout {
            width: Math.min(scroll.availableWidth - Theme.spacingXL * 2, 760)
            x: (scroll.availableWidth - width) / 2
            spacing: Theme.spacingLG

            Item { Layout.preferredHeight: Theme.spacingSM }

            // Composer
            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    width: parent.width
                    spacing: Theme.spacingMD

                    RowLayout {
                        spacing: Theme.spacingMD
                        Avatar { name: App.session.currentUserName; color: App.session.currentUserAvatarColor || Theme.accent; size: 36 }
                        Text {
                            textFormat: Text.PlainText
                            text: "Share with the MicroWork community"
                            color: Theme.text
                            font.pixelSize: Theme.fontLG
                            font.bold: true
                        }
                    }
                    MwTextArea {
                        id: composer
                        Layout.fillWidth: true
                        placeholder: App.session.currentUserRole === "employer"
                                     ? "Announce upcoming work, thank your helpers or share news…"
                                     : "Say you're available, ask a question or share a tip…"
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            textFormat: Text.PlainText
                            readonly property int remaining: 1000 - composer.text.length
                            text: remaining >= 0 ? remaining + " characters left" : (-remaining) + " characters too many"
                            color: remaining >= 0 ? Theme.textMuted : Theme.danger
                            font.pixelSize: Theme.fontXS
                        }
                        Item { Layout.fillWidth: true }
                        PrimaryButton {
                            text: "Post"
                            enabled: composer.text.trim().length > 0 && composer.text.length <= 1000
                            onClicked: if (App.posts.createPost(composer.text) > 0) composer.text = ""
                        }
                    }
                }
            }

            Repeater {
                model: App.feed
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

                    onAuthorClicked: function(userId) { root.openProfile(userId) }
                    onReportRequested: function(kind, targetId, label) { reportDialog.openFor(kind, targetId, label) }
                    onBlockRequested: function(userId, name) {
                        root.pendingBlockId = userId;
                        root.pendingBlockName = name;
                        blockDialog.open();
                    }
                    onDeleteRequested: function(postId) {
                        root.pendingDeleteId = postId;
                        deleteDialog.open();
                    }
                }
            }

            EmptyState {
                Layout.fillWidth: true
                Layout.preferredHeight: 260
                visible: App.feed.count === 0
                icon: "users"
                title: "No posts yet"
                body: "Be the first to say hello to the community."
            }

            Item { Layout.preferredHeight: Theme.spacingXL }
        }
    }

    ReportDialog { id: reportDialog }

    MwDialog {
        id: blockDialog
        title: "Block " + root.pendingBlockName + "?"
        body: "You won't see their posts, jobs or messages, and they can't message you. You can unblock them in Settings."
        confirmText: "Block"
        danger: true
        onAccepted: App.safety.block(root.pendingBlockId)
    }

    MwDialog {
        id: deleteDialog
        title: "Delete this post?"
        body: "It will be removed from the community feed."
        confirmText: "Delete"
        danger: true
        onAccepted: App.posts.deletePost(root.pendingDeleteId)
    }
}
