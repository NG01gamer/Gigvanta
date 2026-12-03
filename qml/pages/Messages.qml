import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    property int activeConvId: 0
    // Derived from the model so the header is right however the page is opened.
    // Looked up by id so the header stays right while a search hides the
    // open conversation from the list.
    readonly property var activeConv: {
        App.conversations.count;
        if (activeConvId === 0) return null;
        const c = App.conversations.getById(activeConvId);
        return c.id === activeConvId ? c : null;
    }
    readonly property string activeOtherName: activeConv ? activeConv.otherUserName : ""

    // The conversations model is shared: start each visit unfiltered.
    Component.onCompleted: App.conversations.searchTerm = ""
    Component.onDestruction: App.conversations.searchTerm = ""

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Left pane: conversations list
        Rectangle {
            // Narrower at small window sizes so the chat pane keeps its buttons.
            Layout.preferredWidth: root.width < 900 ? 260 : 320
            Layout.fillHeight: true
            color: Theme.surface
            border.color: Theme.border
            border.width: 1

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: Theme.spacingLG
                spacing: Theme.spacingMD

                SearchField {
                    id: convSearch
                    objectName: "conversationSearch"
                    Layout.fillWidth: true
                    implicitWidth: 0
                    placeholder: "Search conversations"
                    onTextChanged: App.conversations.searchTerm = text
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    visible: App.conversations.count === 0
                    text: convSearch.text.trim().length > 0
                          ? "No conversations match \u201C" + convSearch.text.trim() + "\u201D."
                          : "No conversations yet. When you message someone about a job, it shows up here."
                    wrapMode: Text.Wrap
                    font.pixelSize: Theme.fontSM
                    color: Theme.textMuted
                }

                ListView {
                    id: convList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: Theme.spacingXS
                    model: App.conversations

                    delegate: Rectangle {
                        width: ListView.view.width
                        height: 64
                        color: (model.id === root.activeConvId) ? Theme.accentSoft : "transparent"
                        radius: Theme.radiusMD

                        HoverHandler { id: convHover }

                        Rectangle {
                            anchors.fill: parent
                            color: convHover.hovered && model.id !== root.activeConvId ? Theme.surfaceAlt : "transparent"
                            radius: Theme.radiusMD
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: Theme.spacingSM
                            spacing: Theme.spacingMD

                            Avatar {
                                name: model.otherUserName
                                size: 40
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2

                                Text {
                                    textFormat: Text.PlainText
                                    text: model.otherUserName
                                    font.pixelSize: Theme.fontMD
                                    font.bold: true
                                    color: Theme.text
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    text: (model.lastMessage || "").replace(/\s+/g, " ")
                                    maximumLineCount: 1
                                    font.pixelSize: Theme.fontSM
                                    color: Theme.textMuted
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                            }

                            ColumnLayout {
                                spacing: 2
                                Layout.alignment: Qt.AlignRight

                                Badge {
                                    visible: model.unreadCount > 0
                                    text: model.unreadCount > 9 ? "9+" : String(model.unreadCount)
                                    color: Theme.danger
                                    Layout.alignment: Qt.AlignRight
                                }

                                Item { Layout.fillHeight: true }

                                Text {
                                    textFormat: Text.PlainText
                                    text: model.lastMessageDisplay || ""
                                    font.pixelSize: Theme.fontXS
                                    color: Theme.textMuted
                                    Layout.alignment: Qt.AlignRight
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                root.activeConvId = model.id
                                App.messaging.markRead(model.id)
                                messagesModel.conversationId = model.id
                            }
                        }
                    }
                }
            }
        }

        // Right pane: messages for active conversation
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            MessagesListModel {
                id: messagesModel
                conversationId: root.activeConvId
            }

            EmptyState {
                anchors.fill: parent
                visible: root.activeConvId === 0
                title: "Select a conversation"
                body: "Pick a conversation from the list to see messages."
                icon: "message-square"
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: Theme.spacingLG
                spacing: Theme.spacingMD
                visible: root.activeConvId !== 0

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingMD

                    Avatar {
                        name: root.activeOtherName
                        size: 40
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (root.activeConv) root.navigate("user:" + root.activeConv.otherUserId)
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        spacing: 2
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            elide: Text.ElideRight
                            text: root.activeOtherName
                            font.pixelSize: Theme.fontLG
                            font.bold: true
                            font.underline: otherNameArea.containsMouse
                            color: Theme.text
                            MouseArea {
                                id: otherNameArea
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: Math.min(parent.implicitWidth, parent.width)
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.activeConv) root.navigate("user:" + root.activeConv.otherUserId)
                            }
                        }
                        Text {
                            textFormat: Text.PlainText
                            visible: text.length > 0
                            text: root.activeConv && root.activeConv.jobTitle ? "Re: " + root.activeConv.jobTitle : ""
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            elide: Text.ElideRight
                            font.pixelSize: Theme.fontSM
                            color: Theme.textMuted
                        }
                    }

                    SecondaryButton {
                        text: "Report"
                        icon: "flag"
                        onClicked: reportDialog.openFor("user", root.activeConv.otherUserId, root.activeOtherName)
                    }
                    SecondaryButton {
                        text: "Block"
                        onClicked: blockDialog.open()
                    }
                }

                Divider { Layout.fillWidth: true }

                ListView {
                    id: msgView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: Theme.spacingSM
                    model: messagesModel
                    verticalLayoutDirection: ListView.TopToBottom

                    delegate: Item {
                        width: ListView.view.width
                        height: bubble.height + stamp.implicitHeight + Theme.spacingSM * 2

                        TextMetrics {
                            id: bodyMetrics
                            font: bubbleText.font
                            text: model.body
                        }

                        Rectangle {
                            id: bubble
                            y: Theme.spacingXS
                            anchors.right: model.mine ? parent.right : undefined
                            anchors.left: model.mine ? undefined : parent.left
                            width: Math.min(Math.ceil(bodyMetrics.advanceWidth) + Theme.spacingMD * 2 + 2,
                                            parent.width * 0.7)
                            height: bubbleText.implicitHeight + Theme.spacingMD * 2
                            radius: Theme.radiusLG
                            color: model.mine ? Theme.accent : Theme.surfaceAlt

                            Text {
                                textFormat: Text.PlainText
                                id: bubbleText
                                anchors.fill: parent
                                anchors.margins: Theme.spacingMD
                                text: model.body
                                wrapMode: Text.Wrap
                                color: model.mine ? "white" : Theme.text
                                font.pixelSize: Theme.fontMD
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            id: stamp
                            anchors.top: bubble.bottom
                            anchors.topMargin: 2
                            anchors.right: model.mine ? parent.right : undefined
                            anchors.left: model.mine ? undefined : parent.left
                            text: model.createdAtDisplay || ""
                            font.pixelSize: Theme.fontXS
                            color: Theme.textMuted
                        }
                    }

                    onCountChanged: positionViewAtEnd()
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingSM

                    MwTextField {
                        id: input
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        implicitWidth: 0
                        placeholder: "Type a message..."
                        onAccepted: sendBtn.clicked()
                    }

                    PrimaryButton {
                        id: sendBtn
                        text: "Send"
                        enabled: input.text.length > 0
                        onClicked: {
                            if (input.text.length === 0 || root.activeConvId === 0) return;
                            App.messaging.sendMessage(root.activeConvId, input.text)
                            input.text = ""
                        }
                    }
                }
            }
        }
    }

    ReportDialog { id: reportDialog }

    MwDialog {
        id: blockDialog
        title: "Block " + root.activeOtherName + "?"
        body: "Neither of you will be able to send messages, and their jobs will be hidden from you. You can unblock them in Settings."
        confirmText: "Block"
        danger: true
        onAccepted: {
            if (root.activeConv && App.safety.block(root.activeConv.otherUserId))
                root.activeConvId = 0
        }
    }
}
