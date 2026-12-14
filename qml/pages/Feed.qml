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
    // A post to open on ("feed:post:<id>", from a comment notification):
    // scrolled into view with its comments shown.
    property int focusPostId: 0

    // Opened on a post from the keyboard, focus starts on that post (see
    // Main.qml _focusNewPage), not on the post box at the top.
    function keyboardStart() {
        if (root.focusPostId <= 0) return null;
        for (let i = 0; i < posts.count; ++i) {
            const card = posts.itemAt(i);
            if (card && card.postId === root.focusPostId) return card;
        }
        return null;
    }

    // Posts built: one page, and a page more for each "Show more posts". A
    // card for every post froze the window with a few hundred. A post opened
    // from a notification further down gets the list shown down to it.
    readonly property int pageSize: 20
    property int shownLimit: pageSize
    FirstRowsModel { id: shownPosts; source: App.feed; limit: root.shownLimit }
    function showMore() {
        const first = shownPosts.count;
        root.shownLimit += root.pageSize;
        // The card itself can't take Tab focus (no focus ring would show):
        // focus goes to its first control, the author's name.
        if (App.input.keyboard && posts.count > first)
            posts.itemAt(first).focusStart();
    }
    function _showPost(postId) {
        for (let i = shownPosts.count; i < App.feed.count; ++i) {
            if (App.feed.get(i).id === postId) {
                root.shownLimit = (Math.floor(i / root.pageSize) + 1) * root.pageSize;
                return;
            }
        }
    }
    // The post asked for is gone (deleted, hidden after reports, or from
    // someone blocked): the page says so instead of silently opening at the
    // top, as a job that is no longer listed does. Asked of the database, not
    // of the posts loaded: an older post that is still there isn't gone. The
    // count only makes it ask again when the feed changes.
    readonly property bool focusPostMissing: root.focusPostId > 0 && App.feed.count >= 0
                                             && !App.posts.postVisible(root.focusPostId)
    // The feed loads the newest posts; the one asked for is added when it is
    // older than those (and dropped again when Community opens without one;
    // not on leaving, as the next Community page is built before this one
    // goes).
    function _openPost() {
        App.feed.includePostId = root.focusPostId;
        if (root.focusPostId > 0) root._showPost(root.focusPostId);
    }
    Component.onCompleted: root._openPost()
    onFocusPostIdChanged: root._openPost()

    function openProfile(userId) {
        root.navigate(userId === App.session.currentUserId ? "profile" : "user:" + userId);
    }

    // The card being scrolled to. Its thread and the posts above it are still
    // being laid out after the page opens, so the scroll follows their sizes
    // for a moment, or until the person scrolls themselves.
    property Item _focusCard: null

    function _scrollToFocus() {
        const card = root._focusCard;
        if (!card) return;
        const flick = scroll.contentItem;
        const top = card.mapToItem(flick.contentItem, 0, 0).y - Theme.spacingMD;
        flick.contentY = Math.max(0, Math.min(top, flick.contentHeight - flick.height));
    }

    StackView.onActivated: {
        if (root.focusPostId <= 0) return;
        for (let i = 0; i < posts.count; ++i) {
            const card = posts.itemAt(i);
            if (!card || card.postId !== root.focusPostId) continue;
            card.showComments = true;
            root._focusCard = card;
            focusSettled.restart();
            Qt.callLater(root._scrollToFocus);
            break;
        }
    }
    Connections {
        target: root._focusCard
        function onHeightChanged() { root._scrollToFocus() }
        function onYChanged() { root._scrollToFocus() }
    }
    Connections {
        target: scroll.contentItem
        function onContentHeightChanged() { root._scrollToFocus() }
        function onMovementStarted() { root._focusCard = null }
    }
    Timer { id: focusSettled; interval: 1000; onTriggered: root._focusCard = null }

    readonly property int gutter: Theme.gutter(root.width)
    readonly property bool showAside: root.width >= 1100
    readonly property int asideWidth: 280

    ScrollView {
        id: scroll
        objectName: "feedScroll"
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true

        RowLayout {
            x: root.gutter
            width: Math.min(scroll.availableWidth - root.gutter * 2,
                            Theme.textMaxWidth + (root.showAside ? root.asideWidth + Theme.spacing3XL : 0))
            spacing: Theme.spacing3XL

            ColumnLayout {
                Layout.fillWidth: true
                Layout.maximumWidth: Theme.textMaxWidth
                Layout.alignment: Qt.AlignTop
                spacing: 0

                Item { Layout.preferredHeight: Theme.spacingXXL }

                EmptyState {
                    objectName: "postUnavailable"
                    Layout.fillWidth: true
                    Layout.bottomMargin: Theme.spacingLG
                    visible: root.focusPostMissing
                    icon: "ban"
                    title: "This post is no longer available"
                    body: "The person who wrote it may have deleted it, or it has been hidden."
                }

                // Composer: the only box on this page.
                Card {
                    Layout.fillWidth: true
                    padding: Theme.spacingXL

                    ColumnLayout {
                        width: parent.width
                        spacing: Theme.spacingMD

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingMD
                            Avatar {
                                Layout.alignment: Qt.AlignTop
                                Layout.topMargin: 4
                                name: App.session.currentUserName
                                color: App.session.currentUserAvatarColor || Theme.accent
                                size: 32
                            }
                            MwTextArea {
                                id: composer
                                objectName: "postComposer"
                                Layout.fillWidth: true
                                accessibleName: "Write a post"
                                minLines: 3
                                placeholder: App.session.currentUserRole === "employer"
                                             ? "Announce upcoming work, thank your helpers or share news"
                                             : "Say when you're free, ask a question or share a tip"
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.leftMargin: 32 + Theme.spacingMD
                            spacing: Theme.spacingMD
                            Text {
                                textFormat: Text.PlainText
                                readonly property int remaining: 1000 - composer.text.length
                                Layout.fillWidth: true
                                text: remaining >= 0 ? remaining + " characters left" : (-remaining) + " characters too many"
                                color: remaining >= 0 ? Theme.textFaint : Theme.danger
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontXS
                            }
                            PrimaryButton {
                                objectName: "postButton"
                                text: "Post"
                                icon: "arrow-right"
                                enabled: composer.text.trim().length > 0 && composer.text.length <= 1000
                                onClicked: {
                                    if (App.posts.createPost(composer.text) <= 0) return;
                                    // The emptied box turns Post off; from the keyboard,
                                    // focus goes back to the box for the next post (it
                                    // stayed on the disabled button).
                                    const fromKeys = activeFocus;
                                    composer.text = "";
                                    if (fromKeys) composer.area.forceActiveFocus(Qt.TabFocusReason);
                                    toast.show("Posted to Community", "success");
                                }
                            }
                        }
                    }
                }

                // The page's one chevron section marker.
                SectionHeader {
                    Layout.topMargin: Theme.spacing3XL
                    title: "Latest posts"
                    marker: true
                    count: App.feed.count > 0 ? String(App.feed.count) : ""
                }

                Repeater {
                    id: posts
                    model: shownPosts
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
                        onDeleteCommentRequested: function(commentId) {
                            root.pendingCommentId = commentId;
                            deleteCommentDialog.open();
                        }
                        onDeleteRequested: function(postId) {
                            root.pendingDeleteId = postId;
                            deleteDialog.open();
                        }
                    }
                }

                // How many are listed, and one more page of them.
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingXL
                    spacing: Theme.spacingMD
                    visible: shownPosts.count < App.feed.count

                    Text {
                        textFormat: Text.PlainText
                        text: "Showing " + shownPosts.count + " of " + App.feed.count + " posts"
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                    }
                    SecondaryButton {
                        objectName: "showMorePosts"
                        text: "Show more posts"
                        onClicked: root.showMore()
                    }
                }

                EmptyState {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingMD
                    visible: App.feed.count === 0
                    icon: "users"
                    title: "No posts yet"
                    body: "Posts from workers and employers show up here. Write the first one above."
                }

                Item { Layout.preferredHeight: Theme.spacingXXL }
            }

            // House rules, plain text beside the feed on wide windows.
            ColumnLayout {
                visible: root.showAside
                Layout.preferredWidth: root.asideWidth
                Layout.maximumWidth: root.asideWidth
                Layout.alignment: Qt.AlignTop
                Layout.topMargin: Theme.spacingXXL
                spacing: Theme.spacingLG

                SectionHeader {
                    title: "House rules"
                    titleSize: Theme.fontLG + 2
                }

                Repeater {
                    model: [
                        "Everyone signed in to Gigvanta can read what you post here.",
                        "Keep it about work: when you're free, questions, thanks, tips.",
                        "Don't post phone numbers, addresses or payment details. Use Messages for that.",
                        "Use the menu on a post to report it or block its author."
                    ]
                    delegate: RowLayout {
                        required property string modelData
                        required property int index
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD
                        Text {
                            textFormat: Text.PlainText
                            Layout.alignment: Qt.AlignTop
                            Layout.preferredWidth: 22
                            text: "0" + (index + 1)
                            color: Theme.textFaint
                            font.family: Theme.headingFamily
                            font.pixelSize: Theme.fontSM
                            font.weight: Font.Bold
                            lineHeight: Theme.lineHeightBody
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: modelData
                            color: Theme.textMuted
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSM
                            lineHeight: Theme.lineHeightBody
                            wrapMode: Text.Wrap
                        }
                    }
                }
            }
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

        // Where to get help at once: blocking stops the contact, not the danger.
        HelpLine {}
    }

    MwDialog {
        id: deleteDialog
        title: "Delete this post?"
        body: "It will be removed from the community feed."
        confirmText: "Delete"
        danger: true
        onAccepted: App.posts.deletePost(root.pendingDeleteId)
    }

    // A comment is deleted only after this confirmation (like a post).
    property int pendingCommentId: 0
    MwDialog {
        id: deleteCommentDialog
        objectName: "deleteCommentDialog"
        title: "Delete this comment?"
        body: "It will be removed from the post."
        confirmText: "Delete"
        danger: true
        onAccepted: App.posts.deleteComment(root.pendingCommentId)
    }
}
