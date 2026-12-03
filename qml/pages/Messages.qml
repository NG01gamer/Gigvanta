import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Messages: a conversation list on the page background (rows divided by
// hairlines, the open one marked by a 2px accent bar) and the open thread.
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
    readonly property color activeOtherColor: activeConv && activeConv.otherUserAvatarColor
                                              ? activeConv.otherUserAvatarColor : Theme.accent

    // The conversations model is shared: start each visit unfiltered.
    Component.onCompleted: App.conversations.searchTerm = ""
    Component.onDestruction: App.conversations.searchTerm = ""

    function openOtherProfile() {
        if (root.activeConv) root.navigate("user:" + root.activeConv.otherUserId);
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Left pane: conversations list
        Item {
            // Narrower at small window sizes so the thread keeps its actions.
            Layout.preferredWidth: root.width < 900 ? 260 : 320
            Layout.fillHeight: true

            ColumnLayout {
                anchors.fill: parent
                spacing: 0

                SearchField {
                    id: convSearch
                    objectName: "conversationSearch"
                    Layout.fillWidth: true
                    Layout.margins: Theme.spacingLG
                    Layout.bottomMargin: Theme.spacingMD
                    implicitWidth: 0
                    placeholder: "Search conversations"
                    onTextChanged: App.conversations.searchTerm = text
                }

                Divider { Layout.fillWidth: true }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.margins: Theme.spacingLG
                    visible: App.conversations.count === 0
                    text: convSearch.text.trim().length > 0
                          ? "No conversations match “" + convSearch.text.trim() + "”."
                          : "No conversations yet. When you message someone about a job, it shows up here."
                    wrapMode: Text.Wrap
                    lineHeight: Theme.lineHeightBody
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSM
                    color: Theme.textMuted
                }

                ListView {
                    id: convList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: App.conversations
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                    delegate: Item {
                        id: convRow
                        readonly property bool current: model.id === root.activeConvId
                        readonly property bool unread: model.unreadCount > 0

                        width: ListView.view.width
                        height: 68

                        Accessible.role: Accessible.Button
                        Accessible.name: model.otherUserName + (unread ? ", " + model.unreadCount + " unread" : "")

                        Rectangle {
                            anchors.fill: parent
                            color: convRow.current || convHover.hovered ? Theme.surfaceAlt : "transparent"
                        }
                        // Current conversation: 2px accent bar at the left edge.
                        Rectangle {
                            visible: convRow.current
                            width: 2
                            height: parent.height
                            color: Theme.accent
                        }

                        HoverHandler { id: convHover; cursorShape: Qt.PointingHandCursor }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingLG
                            anchors.rightMargin: Theme.spacingLG
                            spacing: Theme.spacingMD

                            Avatar {
                                name: model.otherUserName
                                color: model.otherUserAvatarColor || Theme.accent
                                size: 36
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                spacing: 2

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingSM

                                    Text {
                                        textFormat: Text.PlainText
                                        text: model.otherUserName
                                        font.family: Theme.fontFamily
                                        font.pixelSize: Theme.fontMD
                                        font.weight: convRow.unread ? Font.Bold : Font.DemiBold
                                        color: convRow.current ? Theme.accentText : Theme.text
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: model.lastMessageDisplay || ""
                                        font.family: Theme.fontFamily
                                        font.pixelSize: Theme.fontXS
                                        color: Theme.textFaint
                                        horizontalAlignment: Text.AlignRight
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingSM

                                    Text {
                                        textFormat: Text.PlainText
                                        text: (model.lastMessage || "").replace(/\s+/g, " ")
                                        maximumLineCount: 1
                                        font.family: Theme.fontFamily
                                        font.pixelSize: Theme.fontSM
                                        color: convRow.unread ? Theme.text : Theme.textMuted
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                    }
                                    // Unread: a plain dot; the number lives in the sidebar.
                                    Rectangle {
                                        visible: convRow.unread
                                        width: 8; height: 8; radius: 4
                                        color: Theme.dangerFill
                                    }
                                }
                            }
                        }

                        Divider {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                        }

                        TapHandler {
                            onTapped: {
                                root.activeConvId = model.id
                                App.messaging.markRead(model.id)
                                messagesModel.conversationId = model.id
                            }
                        }
                    }
                }
            }

            // Right hairline between list and thread.
            Divider {
                vertical: true
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 1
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
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: Theme.spacingXXL
                anchors.rightMargin: Theme.spacingXXL
                anchors.topMargin: Theme.spacingXL
                visible: root.activeConvId === 0
                title: "No conversation open"
                body: "Pick a conversation from the list to read and reply."
                icon: "message-square"
            }

            ColumnLayout {
                anchors.fill: parent
                spacing: 0
                visible: root.activeConvId !== 0

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: Theme.spacingXL
                    Layout.rightMargin: Theme.spacingXL
                    Layout.topMargin: Theme.spacingMD
                    Layout.bottomMargin: Theme.spacingMD
                    spacing: Theme.spacingMD

                    Avatar {
                        name: root.activeOtherName
                        color: root.activeOtherColor
                        size: 36
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.openOtherProfile()
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        spacing: 0
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            elide: Text.ElideRight
                            text: root.activeOtherName
                            font.family: Theme.headingFamily
                            font.pixelSize: Theme.fontXL
                            font.weight: Font.DemiBold
                            font.letterSpacing: Theme.tracking(Theme.fontXL)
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
                                onClicked: root.openOtherProfile()
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            visible: aboutText.text.length > 0
                            spacing: Theme.spacingSM
                            Text {
                                id: aboutText
                                textFormat: Text.PlainText
                                text: root.activeConv && root.activeConv.jobTitle ? "About " + root.activeConv.jobTitle : ""
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                Layout.maximumWidth: Math.ceil(implicitWidth) + 4
                                elide: Text.ElideRight
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSM
                                color: Theme.textMuted
                            }
                            DemoRibbon { visible: !!(root.activeConv && root.activeConv.jobIsDemo) }
                            Item { Layout.fillWidth: true }
                        }
                    }

                    TextButton {
                        text: "Report"
                        icon: "flag"
                        danger: true
                        onClicked: reportDialog.openFor("user", root.activeConv.otherUserId, root.activeOtherName)
                    }
                    TextButton {
                        text: "Block"
                        icon: "ban"
                        danger: true
                        onClicked: blockDialog.open()
                    }
                }

                Divider { Layout.fillWidth: true }

                ListView {
                    id: msgView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.leftMargin: Theme.spacingXL
                    Layout.rightMargin: Theme.spacingXL
                    clip: true
                    spacing: Theme.spacingMD
                    model: messagesModel
                    verticalLayoutDirection: ListView.TopToBottom
                    boundsBehavior: Flickable.StopAtBounds
                    header: Item { width: 1; height: Theme.spacingLG }
                    footer: Item { width: 1; height: Theme.spacingLG }

                    delegate: Item {
                        width: ListView.view.width
                        height: bubble.height + stamp.implicitHeight + 4

                        readonly property real maxBubble: Math.min(560, width * 0.72)

                        TextMetrics {
                            id: bodyMetrics
                            font: bubbleText.font
                            text: model.body
                        }

                        Rectangle {
                            id: bubble
                            anchors.right: model.mine ? parent.right : undefined
                            anchors.left: model.mine ? undefined : parent.left
                            width: Math.min(Math.ceil(bodyMetrics.advanceWidth) + Theme.spacingMD * 2 + 2,
                                            parent.maxBubble)
                            height: bubbleText.implicitHeight + Theme.spacingSM * 2 + 2
                            radius: Theme.radiusMD
                            color: model.mine ? Theme.accentSoft : Theme.surfaceAlt

                            Text {
                                textFormat: Text.PlainText
                                id: bubbleText
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spacingMD
                                anchors.rightMargin: Theme.spacingMD
                                anchors.topMargin: Theme.spacingSM + 1
                                anchors.bottomMargin: Theme.spacingSM + 1
                                text: model.body
                                wrapMode: Text.Wrap
                                color: Theme.text
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontMD
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            id: stamp
                            anchors.top: bubble.bottom
                            anchors.topMargin: 4
                            anchors.right: model.mine ? parent.right : undefined
                            anchors.left: model.mine ? undefined : parent.left
                            text: model.createdAtDisplay || ""
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontXS
                            color: Theme.textFaint
                        }
                    }

                    onCountChanged: positionViewAtEnd()
                }

                // Composer: the one surface on this page.
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: composerRow.implicitHeight + Theme.spacingMD * 2
                    color: Theme.surface

                    Divider {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                    }

                    RowLayout {
                        id: composerRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Theme.spacingXL
                        anchors.rightMargin: Theme.spacingXL
                        spacing: Theme.spacingSM

                        MwTextField {
                            id: input
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            implicitWidth: 0
                            fill: Theme.background
                            placeholder: "Write a message"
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
