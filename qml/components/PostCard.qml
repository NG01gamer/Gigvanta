import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// One community post. Bind the role values from FeedListModel.
Card {
    id: root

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

    property bool showComments: false

    implicitHeight: col.implicitHeight + Theme.spacingLG * 2

    ColumnLayout {
        id: col
        width: parent.width
        spacing: Theme.spacingMD

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingSM

            Item {
                implicitWidth: authorRow.implicitWidth
                implicitHeight: authorRow.implicitHeight
                Row {
                    id: authorRow
                    spacing: Theme.spacingSM
                    Avatar { name: root.authorName; color: root.authorColor || Theme.accent; size: 36 }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        Text {
                            textFormat: Text.PlainText
                            text: root.authorName
                            color: Theme.text
                            font.pixelSize: Theme.fontMD
                            font.bold: true
                            font.underline: authorArea.containsMouse
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: (root.authorRole === "employer" ? "Employer" : "Worker") + " · " + root.createdAtDisplay
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontXS
                        }
                    }
                }
                MouseArea {
                    id: authorArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.authorClicked(root.authorId)
                }
            }
            Item { Layout.fillWidth: true }
            IconButton {
                icon: "ellipsis"
                diameter: 32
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
                    }
                    contentItem: Column {
                        spacing: 2
                        Repeater {
                            model: root.mine
                                ? [{ label: "Delete post", action: "delete" }]
                                : [{ label: "Report post", action: "report" },
                                   { label: "Block " + root.authorName, action: "block" }]
                            delegate: Rectangle {
                                required property var modelData
                                width: 200
                                height: 34
                                radius: Theme.radiusSM
                                color: itemArea.containsMouse ? Theme.surfaceAlt : "transparent"
                                Text {
                                    textFormat: Text.PlainText
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: Theme.spacingMD
                                    text: modelData.label
                                    color: modelData.action === "report" || modelData.action === "delete"
                                           ? Theme.danger : Theme.text
                                    font.pixelSize: Theme.fontSM
                                }
                                MouseArea {
                                    id: itemArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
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

        Text {
            Layout.fillWidth: true
            text: root.body
            color: Theme.text
            font.pixelSize: Theme.fontMD
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            lineHeight: 1.15
        }

        RowLayout {
            spacing: Theme.spacingSM
            SecondaryButton {
                text: (root.likedByMe ? "♥ " : "♡ ") + root.likeCount
                onClicked: App.posts.toggleLike(root.postId)
            }
            SecondaryButton {
                text: "💬 " + root.commentCount + (root.showComments ? " · Hide" : "")
                onClicked: root.showComments = !root.showComments
            }
        }

        // Comments load only when opened.
        Loader {
            Layout.fillWidth: true
            active: root.showComments
            visible: active
            sourceComponent: ColumnLayout {
                spacing: Theme.spacingSM

                CommentsListModel { id: comments; postId: root.postId }

                Divider { Layout.fillWidth: true }

                Repeater {
                    model: comments
                    delegate: RowLayout {
                        required property var model
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM

                        Avatar { name: model.authorName; color: model.authorColor || Theme.accent; size: 28; Layout.alignment: Qt.AlignTop }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            Text {
                                textFormat: Text.PlainText
                                text: model.authorName + "  ·  " + model.createdAtDisplay
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.authorClicked(model.authorId)
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: model.body
                                color: Theme.text
                                font.pixelSize: Theme.fontSM
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.alignment: Qt.AlignTop
                            text: model.mine ? "Delete" : "Report"
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontXS
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: model.mine ? App.posts.deleteComment(model.id)
                                                : root.reportRequested("comment", model.id, "this comment")
                            }
                        }
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    visible: comments.count === 0
                    text: "No comments yet. Start the conversation."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingSM
                    MwTextField {
                        id: commentInput
                        Layout.fillWidth: true
                        placeholder: "Write a comment…"
                        onAccepted: sendComment()
                        function sendComment() {
                            if (App.posts.addComment(root.postId, text) > 0) text = "";
                        }
                    }
                    PrimaryButton {
                        text: "Reply"
                        enabled: commentInput.text.trim().length > 0
                        onClicked: commentInput.sendComment()
                    }
                }
            }
        }
    }
}
