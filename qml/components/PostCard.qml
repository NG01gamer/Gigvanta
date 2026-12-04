import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// One community post as a row on the page: author line, body, then like and
// comment counts as icon buttons. A hairline closes the post; no box.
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

    // Body and comments stay at a readable measure however wide the column is.
    readonly property int _measure: Math.min(width, 680)
    readonly property int _indent: 44   // avatar 32 + 12 gap

    implicitHeight: col.implicitHeight + Theme.spacingXL + 1
    implicitWidth: 480

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: Theme.spacingLG
        spacing: Theme.spacingSM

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
                Layout.alignment: Qt.AlignTop
                icon: "ellipsis"
                diameter: 32
                accessibleName: "More actions"
                onClicked: menu.open()

                Popup {
                    id: menu
                    y: parent.height + 4
                    x: parent.width - width
                    padding: Theme.spacingXS
                    background: Rectangle {
                        color: Theme.surface
                        radius: Theme.radiusMD
                        border.color: Theme.border
                        Shadow { radius: Theme.radiusMD }
                    }
                    contentItem: Column {
                        spacing: 0
                        Repeater {
                            model: root.mine
                                ? [{ label: "Delete post", action: "delete", icon: "trash-2" }]
                                : [{ label: "Report post", action: "report", icon: "flag" },
                                   { label: "Block " + root.authorName, action: "block", icon: "ban" }]
                            delegate: Rectangle {
                                required property var modelData
                                width: 220
                                height: 34
                                radius: Theme.radiusSM
                                color: itemArea.containsMouse || itemArea.activeFocus ? Theme.surfaceAlt : "transparent"
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: Theme.spacingMD
                                    spacing: Theme.spacingSM
                                    Icon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        name: modelData.icon
                                        size: 14
                                        color: Theme.danger
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 220 - Theme.spacingMD * 2 - 22
                                        elide: Text.ElideRight
                                        text: modelData.label
                                        color: Theme.danger
                                        font.family: Theme.fontFamily
                                        font.pixelSize: Theme.fontSM
                                    }
                                }
                                LinkArea {
                                    id: itemArea
                                    anchors.fill: parent
                                    focusRadius: Theme.radiusSM
                                    accessibleName: modelData.label
                                    Accessible.role: Accessible.MenuItem
                                    onActivated: {
                                        menu.close();
                                        if (modelData.action === "delete") root.deleteRequested(root.postId);
                                        else if (modelData.action === "report") root.reportRequested("post", root.postId, "this post");
                                        else root.blockRequested(root.authorId, root.authorName);
                                    }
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
                }
            }
        }

        // Like and comment counts
        RowLayout {
            Layout.leftMargin: root._indent - Theme.spacingSM
            spacing: Theme.spacingLG

            Row {
                spacing: 0
                IconButton {
                    icon: "heart"
                    iconFilled: root.likedByMe
                    active: root.likedByMe
                    accessibleName: root.likedByMe ? "Unlike" : "Like"
                    onClicked: App.posts.toggleLike(root.postId)
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.likeCount
                    color: root.likedByMe ? Theme.accentText : Theme.textMuted
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSM
                }
            }

            Row {
                spacing: 0
                IconButton {
                    icon: "message-square"
                    active: root.showComments
                    accessibleName: root.showComments ? "Hide comments" : "Show comments"
                    onClicked: root.showComments = !root.showComments
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.commentCount
                    color: root.showComments ? Theme.accentText : Theme.textMuted
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSM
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

        // Comments load only when opened. Indented under the post, no box.
        Loader {
            Layout.fillWidth: true
            Layout.leftMargin: root._indent
            Layout.maximumWidth: 680
            active: root.showComments
            visible: active
            sourceComponent: ColumnLayout {
                spacing: Theme.spacingMD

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
                                Layout.fillWidth: true
                                text: Labels.withoutDemoPrefix(model.body)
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
                            if (App.posts.addComment(root.postId, text) > 0) text = "";
                        }
                    }
                    PrimaryButton {
                        text: "Reply"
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
