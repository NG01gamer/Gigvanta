import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// One community post as a row on the page: author line, body, then like and
// comment counts as icon buttons (figures in Space Grotesk). A hairline
// closes the post; no box. Posts fade and rise in, the comment thread fades
// in under a thin rule; all timings are Theme motion tokens.
// Bind the role values from FeedListModel.
Item {
    id: root
    objectName: "postCard"

    property int postId: 0
    property int authorId: 0
    property string authorName: ""
    property string authorRole: ""
    property string authorColor: ""
    property string body: ""
    property string createdAtDisplay: ""
    property int likeCount: 0
    property bool likedByMe: false
    property int commentCount: 0
    property bool mine: false

    signal authorClicked(int userId)
    signal reportRequested(string kind, int targetId, string label)
    signal blockRequested(int userId, string name)
    signal deleteRequested(int postId)
    // Your own comment's Delete; the page asks for confirmation first.
    signal deleteCommentRequested(int commentId)

    property bool showComments: false

    // Keyboard focus to the post's first Tab stop (the author's name), as
    // when Tab reaches the post.
    function focusStart() { authorArea.forceActiveFocus(Qt.TabFocusReason); }

    // Which post a control repeated on every post is for: "your post" or
    // "Café Novák's post", and how it starts ("We're opening a second…").
    readonly property string _postLabel: {
        const text = Labels.withoutDemoPrefix(root.body).replace(/\s+/g, " ").trim();
        const cut = text.length > 40 ? text.slice(0, 40).replace(/\s+\S*$/, "") + "…" : text;
        return (root.mine ? "your post" : root.authorName + "'s post") + (cut ? " “" + cut + "”" : "");
    }

    // Body and comments stay at a readable measure however wide the column is.
    readonly property int _measure: Math.min(width, 680)
    readonly property int _indent: 44   // avatar 32 + 12 gap

    implicitHeight: col.implicitHeight + Theme.spacingXL + Theme.spacingLG + 1
    implicitWidth: 480

    // Entrance: fade and rise, only while the page has just opened
    // (Theme.entering()); cards rebuilt by a feed refresh simply appear.
    transform: Translate { id: rise }
    Component.onCompleted: if (Theme.entering()) { opacity = 0; rise.y = Theme.motionOffset; enter.start(); }
    ParallelAnimation {
        id: enter
        NumberAnimation { target: root; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
        NumberAnimation { target: rise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
    }

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: Theme.spacingXL
        spacing: Theme.spacingMD

        // Author line
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD

            Avatar {
                name: root.authorName
                color: root.authorColor || Theme.accent
                size: 32
                // Mouse only: the name beside it is the keyboard stop.
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.authorClicked(root.authorId)
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 0

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.maximumWidth: implicitWidth
                    text: root.authorName
                    color: Theme.text
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontMD
                    font.weight: Font.DemiBold
                    font.underline: authorArea.containsMouse
                    elide: Text.ElideRight
                    LinkArea {
                        id: authorArea
                        anchors.fill: parent
                        accessibleName: "Profile of " + root.authorName
                        onActivated: root.authorClicked(root.authorId)
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingSM
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.maximumWidth: Math.ceil(implicitWidth)
                        text: (root.authorRole === "employer" ? "Employer" : "Worker") + " · " + root.createdAtDisplay
                        color: Theme.textFaint
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontXS
                        elide: Text.ElideRight
                    }
                    DemoRibbon {
                        visible: Labels.isDemoText(root.body)
                        accessibleName: "Demo post"
                    }
                    Item { Layout.fillWidth: true }
                }
            }

            IconButton {
                id: moreButton
                objectName: "postMoreButton"
                Layout.alignment: Qt.AlignTop
                icon: "ellipsis"
                diameter: 32
                // Every post has one: the name says whose post it is for.
                accessibleName: "More actions for " + root._postLabel
                toolTip: "More actions"
                Accessible.role: Accessible.ButtonMenu
                // Return / Space reach onClicked with the button focused; a
                // mouse click never focuses it.
                property bool _viaKeyboard: false
                Keys.onDownPressed: if (!menu.opened) _activate()
                onClicked: {
                    if (menu.opened) { menu.close(); return; }
                    _viaKeyboard = activeFocus && App.input.keyboard;
                    menu.open();
                }

                Popup {
                    id: menu
                    objectName: "postMenu"
                    y: parent.height + 4
                    x: parent.width - width
                    padding: Theme.spacingXS
                    // Keyboard use as in the account menu: opened from the
                    // keyboard it lands on the first item, Up / Down / Tab
                    // move between the items, Escape closes it and puts focus
                    // back on the button. It also closes when focus leaves it,
                    // so it can't stay open while Tab goes on down the page.
                    focus: true
                    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                    // An item was chosen: focus is already back on the button
                    // (or on the dialog the item opened).
                    property bool _chosen: false
                    // Focus went to another control: leave it there.
                    property bool _focusLeft: false
                    onAboutToShow: {
                        _chosen = false; _focusLeft = false;
                        // Heard as a menu for this post opening, as the
                        // account menu is (it was an unnamed dialog). A
                        // Popup takes no Accessible properties; its item does.
                        contentItem.parent.Accessible.role = Accessible.PopupMenu;
                        contentItem.parent.Accessible.name = moreButton.accessibleName;
                    }
                    onOpened: if (moreButton._viaKeyboard) focusItem(0)
                    onClosed: {
                        moreButton._viaKeyboard = false;
                        if (!_chosen && !_focusLeft && App.input.keyboard) moreButton.forceActiveFocus();
                    }
                    // Looked at once the focus change is over: closing
                    // (Escape) takes focus away too, while still open.
                    onActiveFocusChanged: if (!activeFocus) Qt.callLater(menu._closeIfFocusLeft)
                    function _closeIfFocusLeft() {
                        if (opened && !activeFocus && !_chosen) { _focusLeft = true; close(); }
                    }

                    function focusItem(i) {
                        const n = menuItems.count;
                        if (n > 0) menuItems.itemAt(((i % n) + n) % n).focusArea();
                    }
                    // Chosen: focus back on the button first, so a dialog the
                    // item opens returns it there when it closes.
                    function choose(action) {
                        _chosen = true;
                        if (App.input.keyboard) moreButton.forceActiveFocus();
                        close();
                        if (action === "delete") root.deleteRequested(root.postId);
                        else if (action === "report") root.reportRequested("post", root.postId, "this post");
                        else root.blockRequested(root.authorId, root.authorName);
                    }
                    enter: Transition {
                        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                    }
                    exit: Transition {
                        NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                    }
                    background: Rectangle {
                        color: Theme.surface
                        radius: Theme.radiusMD
                        border.color: Theme.border
                        Shadow { radius: Theme.radiusMD }
                    }
                    contentItem: Column {
                        spacing: 0
                        Repeater {
                            id: menuItems
                            model: root.mine
                                ? [{ label: "Delete post", action: "delete", icon: "trash-2" }]
                                : [{ label: "Report post", action: "report", icon: "flag" },
                                   { label: "Block " + root.authorName, action: "block", icon: "ban" }]
                            delegate: Rectangle {
                                id: menuItem
                                required property var modelData
                                required property int index
                                function focusArea() { itemArea.forceActiveFocus(Qt.TabFocusReason) }
                                // Reporting is neutral; deleting and blocking are destructive.
                                readonly property color _ink: modelData.action === "report" ? Theme.text : Theme.danger
                                width: 220
                                height: 36
                                radius: Theme.radiusSM
                                color: itemArea.containsMouse || itemArea.activeFocus ? Theme.hover : "transparent"
                                Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: Theme.spacingMD
                                    spacing: Theme.spacingSM
                                    Icon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        name: modelData.icon
                                        size: 14
                                        color: menuItem._ink
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 220 - Theme.spacingMD * 2 - 22
                                        elide: Text.ElideRight
                                        text: modelData.label
                                        color: menuItem._ink
                                        font.family: Theme.fontFamily
                                        font.pixelSize: Theme.fontSM
                                    }
                                }
                                LinkArea {
                                    id: itemArea
                                    objectName: "postMenuItem"
                                    anchors.fill: parent
                                    focusRadius: Theme.radiusSM
                                    focusPadding: 0
                                    accessibleName: modelData.label
                                    Accessible.role: Accessible.MenuItem
                                    Keys.onDownPressed: menu.focusItem(menuItem.index + 1)
                                    Keys.onUpPressed: menu.focusItem(menuItem.index - 1)
                                    Keys.onTabPressed: menu.focusItem(menuItem.index + 1)
                                    Keys.onBacktabPressed: menu.focusItem(menuItem.index - 1)
                                    onActivated: menu.choose(modelData.action)
                                }
                            }
                        }
                    }
                }
            }
        }

        // One Text per paragraph, so each takes its own direction: in a single
        // Text the first strong character set it for the whole post, and a
        // post starting in Hebrew or Arabic laid its later English lines out
        // right to left (reordered) too.
        Column {
            objectName: "postBody"
            Layout.preferredWidth: Math.min(root.width - root._indent, 680)
            Layout.leftMargin: root._indent
            // The post's text, read as one paragraph (it was missing from
            // the accessibility tree, so a screen reader skipped every post).
            Accessible.role: Accessible.Paragraph
            Accessible.name: root.authorName + ": " + Labels.withoutDemoPrefix(root.body)
            Repeater {
                model: Labels.withoutDemoPrefix(root.body).split("\n")
                delegate: Text {
                    required property string modelData
                    width: parent ? parent.width : 0
                    text: modelData.length > 0 ? modelData : " "
                    color: Theme.text
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontMD
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    lineHeight: Theme.lineHeightBody
                    Accessible.ignored: true   // read with the whole post
                }
            }
        }

        // Like and comment counts
        RowLayout {
            Layout.leftMargin: root._indent - Theme.spacingSM
            spacing: Theme.spacingLG

            Row {
                // Clear of the button's focus ring, which sits 4px outside it.
                spacing: Theme.spacingSM
                IconButton {
                    icon: "heart"
                    iconFilled: root.likedByMe
                    active: root.likedByMe
                    toolTip: root.likedByMe ? "Unlike" : "Like"
                    accessibleName: toolTip + " " + root._postLabel + ", "
                                    + (root.likeCount === 1 ? "1 like" : root.likeCount + " likes")
                    onClicked: App.posts.toggleLike(root.postId)
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.likeCount
                    color: root.likedByMe ? Theme.accentText : Theme.textMuted
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontSM
                    font.weight: Font.Medium
                    Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                }
            }

            Row {
                // Clear of the button's focus ring, which sits 4px outside it.
                spacing: Theme.spacingSM
                IconButton {
                    icon: "message-square"
                    active: root.showComments
                    toolTip: root.showComments ? "Hide comments" : "Show comments"
                    accessibleName: toolTip + " on " + root._postLabel + ", "
                                    + (root.commentCount === 1 ? "1 comment" : root.commentCount + " comments")
                    onClicked: root.showComments = !root.showComments
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.commentCount
                    color: root.showComments ? Theme.accentText : Theme.textMuted
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontSM
                    font.weight: Font.Medium
                    Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                }
            }

            TextButton {
                visible: root.showComments
                text: "Hide comments"
                muted: true
                fontSize: Theme.fontSM
                onClicked: root.showComments = false
            }
        }

        // Comments load only when opened. Indented under the post, no box:
        // a thin rule at the left joins the thread to the post.
        Loader {
            id: commentsLoader
            Layout.fillWidth: true
            Layout.leftMargin: root._indent
            Layout.maximumWidth: 680
            Layout.topMargin: Theme.spacingXS
            active: root.showComments
            visible: active
            opacity: 0
            onLoaded: { opacity = 0; commentsIn.start(); }
            NumberAnimation {
                id: commentsIn
                target: commentsLoader; property: "opacity"; to: 1
                duration: Theme.animMedium; easing.type: Theme.easing
            }
            Rectangle {
                x: -root._indent + 15   // under the author's avatar
                width: 2
                height: commentsLoader.height
                radius: 1
                color: Theme.border
            }
            sourceComponent: ColumnLayout {
                spacing: Theme.spacingLG

                CommentsListModel { id: comments; postId: root.postId }

                Repeater {
                    model: comments
                    delegate: RowLayout {
                        required property var model
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM

                        Avatar {
                            name: model.authorName
                            color: model.authorColor || Theme.accent
                            size: 24
                            Layout.alignment: Qt.AlignTop
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            spacing: 2
                            Row {
                                spacing: Theme.spacingSM
                                Text {
                                    id: commentAuthor
                                    textFormat: Text.PlainText
                                    text: model.authorName
                                    color: Theme.text
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontSM
                                    font.weight: Font.DemiBold
                                    font.underline: commentAuthorArea.containsMouse
                                    LinkArea {
                                        id: commentAuthorArea
                                        anchors.fill: parent
                                        accessibleName: "Profile of " + model.authorName
                                        onActivated: root.authorClicked(model.authorId)
                                    }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    text: model.createdAtDisplay
                                    color: Theme.textFaint
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontXS
                                    anchors.baseline: commentAuthor.baseline
                                }
                                DemoRibbon {
                                    anchors.verticalCenter: commentAuthor.verticalCenter
                                    visible: Labels.isDemoText(model.body)
                                    accessibleName: "Demo comment"
                                }
                            }
                            Text {
                                objectName: "commentBody"
                                Layout.fillWidth: true
                                text: Labels.withoutDemoPrefix(model.body)
                                Accessible.role: Accessible.Paragraph
                                Accessible.name: model.authorName + ": " + text
                                color: Theme.text
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSM
                                lineHeight: Theme.lineHeightBody
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }
                        }
                        TextButton {
                            Layout.alignment: Qt.AlignTop
                            text: model.mine ? "Delete" : "Report"
                            accessibleName: model.mine ? "Delete your comment" : "Report comment by " + model.authorName
                            muted: !model.mine
                            danger: model.mine
                            fontSize: Theme.fontXS
                            implicitHeight: 20
                            onClicked: model.mine ? root.deleteCommentRequested(model.id)
                                                  : root.reportRequested("comment", model.id, "this comment")
                        }
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    visible: comments.count === 0
                    text: "No comments yet."
                    color: Theme.textMuted
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSM
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingSM
                    MwTextField {
                        id: commentInput
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        implicitWidth: 0
                        fill: Theme.surface
                        placeholder: "Write a comment"
                        onAccepted: sendComment()
                        function sendComment() {
                            if (App.posts.addComment(root.postId, text) <= 0) return;
                            // Reply turns off with the box empty: from the
                            // keyboard, focus comes back to the box.
                            const fromReply = replyButton.activeFocus;
                            text = "";
                            if (fromReply) field.forceActiveFocus(Qt.TabFocusReason);
                            if (typeof toast !== "undefined" && toast !== null) toast.show("Comment added", "success");
                        }
                    }
                    PrimaryButton {
                        id: replyButton
                        text: "Reply"
                        accessibleName: "Reply to " + root._postLabel
                        compact: true
                        enabled: commentInput.text.trim().length > 0
                        onClicked: commentInput.sendComment()
                    }
                }
            }
        }
    }

    Divider {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
    }
}
