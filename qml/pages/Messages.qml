import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Messages: an inbox on the page background (hairline rows; the open one
// tinted accentSoft with a short indicator bar) and the open thread: the
// other person in Space Grotesk, bubbles (own accentSoft, theirs surfaceAlt,
// the corner nearest the sender squared off) and a composer on the page
// background under a hairline. Bubbles fade and rise in via Theme tokens.
Item {
    id: root

    signal navigate(string page)

    property int activeConvId: 0
    // Toasts stack above the composer, not on the start of the message box.
    readonly property int toastClearance: composer.visible ? composer.height : 0
    // Derived from the model so the header is right however the page is opened.
    // Looked up by id so the header stays right while a search hides the
    // open conversation from the list.
    readonly property var activeConv: {
        // Tested, not just read: a bare `App.conversations.count;` is compiled away.
        if (activeConvId === 0 || App.conversations.count < 0) return null;
        const c = App.conversations.getById(activeConvId);
        return c.id === activeConvId ? c : null;
    }
    readonly property string activeOtherName: activeConv ? activeConv.otherUserName : ""
    readonly property color activeOtherColor: activeConv && activeConv.otherUserAvatarColor
                                              ? activeConv.otherUserAvatarColor : Theme.accent
    // The other person's badge when they are an employer (read again after
    // a sync, which may bring a new one).
    property int _syncTick: 0
    Connections { target: App; function onDataRefreshed() { root._syncTick++; } }
    readonly property var activeOtherBadge: activeConv && _syncTick >= 0 ? App.profiles.badgeOf(activeConv.otherUserId)
                                                                         : ({})

    // Narrow windows (1024 wide with the sidebar open) get tighter margins
    // so the thread keeps room for its actions.
    readonly property bool _roomy: width >= 1000
    readonly property int _threadMargin: _roomy ? Theme.spacingXXL : Theme.spacingXL
    readonly property bool _compactActions: width < 900

    function reportOther() {
        if (root.activeConv) reportDialog.openFor("user", root.activeConv.otherUserId, root.activeOtherName);
    }

    // A conversation between someone under 18 and an adult: "youAreMinor",
    // "otherIsMinor" or "". It shows a safety note, and phone numbers,
    // emails and links in it are pointed out.
    readonly property string safetyNote: activeConv ? App.messaging.safetyNote(activeConv.id) : ""

    // The conversations model is shared: start each visit unfiltered. The
    // open conversation is listed even before its first message.
    Component.onCompleted: {
        root._rowsConv = messagesModel.conversationId;   // loaded before the Connections below
        App.conversations.searchTerm = "";
        App.conversations.openId = root.activeConvId;
        Qt.callLater(root.focusComposer);
    }
    Component.onDestruction: { App.conversations.searchTerm = ""; App.conversations.openId = 0; }
    onActiveConvIdChanged: {
        Theme.openEntrance();
        App.conversations.openId = root.activeConvId;
        Qt.callLater(root.focusComposer);
    }

    // Opening a conversation (from the inbox, a Message button or a
    // notification) puts the cursor in the message box, so typing goes
    // straight into it instead of nowhere.
    function focusComposer() {
        if (root.activeConvId > 0 && root.activeConv && composer.visible) {
            root.restoreUnsent();
            input.field.forceActiveFocus(Qt.OtherFocusReason);
        }
    }

    // A message the server refused (online, e.g. you were blocked) comes back
    // into the message box, so it can be copied or sent again, unless
    // something new is being typed there.
    function restoreUnsent() {
        if (root.activeConvId <= 0 || input.text.trim().length > 0) return;
        const text = App.messaging.takeUnsent(root.activeConvId);
        if (text.length > 0) { input.text = text; input.field.cursorPosition = text.length; }
    }
    Connections {
        target: App.messaging
        function onUnsentKept(conversationId) { if (conversationId === root.activeConvId) root.restoreUnsent(); }
    }

    // What a screen reader hears for a message: who wrote it, what, and when.
    function spokenMessage(mine, body, when) {
        return (mine ? "You" : root.activeOtherName) + ": " + body + (when ? ", " + when : "");
    }

    // Which messages were on screen before the thread's model last reloaded:
    // a message not among them, in the same conversation, has just come in
    // (or was just sent). Taken before the reload, so it doesn't matter
    // whether the delegates are built before or after the reload is handled.
    // Opening a conversation makes nothing new: every message in it was read
    // out as if it had just arrived, one by one, as the thread was built.
    property int _rowsConv: -1          // the conversation the model's rows are from
    property int _shownConv: -1         // ... and the rows before the reload
    property var _shownIds: ({})
    Connections {
        target: messagesModel
        function onModelAboutToBeReset() {
            const ids = {};
            for (let i = 0; i < messagesModel.count; ++i) ids[messagesModel.get(i).id] = true;
            root._shownIds = ids;
            root._shownConv = root._rowsConv;
        }
        function onModelReset() {
            root._rowsConv = messagesModel.conversationId;
            if (root._rowsConv <= 0 || root._rowsConv !== root._shownConv) return;
            // A message that arrives in the open conversation is read out;
            // your own is announced by Send.
            for (let i = 0; i < messagesModel.count; ++i) {
                const m = messagesModel.get(i);
                if (!m.mine && !root._shownIds[m.id] && typeof toast !== "undefined" && toast !== null)
                    toast.announce(root.spokenMessage(false, m.body, m.createdAtDisplay));
            }
        }
    }
    function isNewMessage(id) {
        return root._shownConv > 0 && root._shownConv === root._rowsConv && !root._shownIds[id];
    }

    function openConversation(id) {
        root.activeConvId = id;          // the thread's model follows activeConvId
        App.messaging.markRead(id);
    }

    function openOtherProfile() {
        if (root.activeConv) root.navigate("user:" + root.activeConv.otherUserId);
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Left pane: the inbox
        Item {
            // 320 as the design doc says; only very narrow pages give some
            // of it up so the thread keeps its actions.
            Layout.preferredWidth: root.width < 720 ? 260 : root.width < 900 ? 288 : 320
            Layout.fillHeight: true

            ColumnLayout {
                anchors.fill: parent
                spacing: 0

                // Pane heading: Space Grotesk, the count after it in faint.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: Theme.spacingXL
                    Layout.rightMargin: Theme.spacingXL
                    Layout.topMargin: Theme.spacingXL
                    spacing: Theme.spacingSM
                    Text {
                        textFormat: Text.PlainText
                        text: "Inbox"
                        color: Theme.text
                        font.family: Theme.headingFamily
                        font.pixelSize: Theme.fontXL
                        font.weight: Font.Bold
                        font.letterSpacing: Theme.tracking(Theme.fontXL)
                        Layout.alignment: Qt.AlignBaseline
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignBaseline
                        visible: App.conversations.count > 0
                        text: App.conversations.count
                        color: Theme.textFaint
                        font.family: Theme.headingFamily
                        font.pixelSize: Theme.fontMD
                        font.weight: Font.Medium
                    }
                }

                SearchField {
                    id: convSearch
                    objectName: "conversationSearch"
                    Layout.fillWidth: true
                    Layout.leftMargin: Theme.spacingXL
                    Layout.rightMargin: Theme.spacingXL
                    Layout.topMargin: Theme.spacingLG
                    Layout.bottomMargin: Theme.spacingLG
                    implicitWidth: 0
                    placeholder: "Search conversations"
                    onTextChanged: App.conversations.searchTerm = text
                }

                Divider { Layout.fillWidth: true }

                Text {
                    id: inboxEmpty
                    objectName: "inboxEmptyText"
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.margins: Theme.spacingXL
                    visible: App.conversations.count === 0
                    // Conversations with people you blocked are hidden, so
                    // after blocking your only contact the inbox is empty
                    // but "No conversations yet" would be untrue.
                    readonly property bool _hiddenByBlock: convSearch.text.trim().length === 0
                                                           && App.safety.blockedUsers.length > 0
                    text: convSearch.text.trim().length > 0
                          ? "No conversations match “" + convSearch.text.trim() + "”."
                          : _hiddenByBlock
                          ? "No conversations to show. Conversations with people you've blocked are hidden until you unblock them."
                          : "No conversations yet. When you message someone about a job, it shows up here."
                    wrapMode: Text.Wrap
                    lineHeight: Theme.lineHeightBody
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSM
                    color: Theme.textMuted
                }
                TextButton {
                    Layout.leftMargin: Theme.spacingXL
                    Layout.topMargin: -Theme.spacingSM
                    visible: App.conversations.count === 0 && inboxEmpty._hiddenByBlock
                    text: "Blocked users in Settings"
                    trailingIcon: "arrow-right"
                    fontSize: Theme.fontSM
                    onClicked: root.navigate("settings:blocked")
                }

                ListView {
                    id: convList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.topMargin: Theme.spacingXS
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: App.conversations
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                    delegate: ListRow {
                        id: convRow
                        objectName: "conversationRow"
                        readonly property bool current: model.id === root.activeConvId
                        readonly property bool unread: model.unreadCount > 0

                        width: ListView.view.width
                        height: implicitHeight
                        clickable: true
                        selected: current
                        // The tint sits inside the pane, rounded, clear of its edges.
                        tintOutset: -Theme.spacingSM
                        showDivider: false
                        topPadding: Theme.spacingLG
                        bottomPadding: Theme.spacingLG
                        leftPadding: Theme.spacingXL
                        rightPadding: Theme.spacingXL
                        rowSpacing: Theme.spacingMD
                        accessibleName: model.otherUserName + (unread ? ", " + model.unreadCount + " unread" : "")
                        // One call into the page: opening and marking read reset
                        // the list, which destroys this row mid-handler.
                        onClicked: root.openConversation(model.id)

                        // Open conversation: a short indicator bar inside the tint.
                        Rectangle {
                            parent: convRow
                            x: Theme.spacingSM + 4
                            anchors.verticalCenter: parent.verticalCenter
                            width: 3
                            height: 22
                            radius: 1.5
                            visible: convRow.current
                            color: Theme.indicator
                        }

                        Avatar {
                            Layout.alignment: Qt.AlignTop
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
                                    color: Theme.text
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    text: model.lastMessageDisplay || ""
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontXS
                                    color: convRow.unread ? Theme.accentText : Theme.textFaint
                                    horizontalAlignment: Text.AlignRight
                                }
                            }

                            // Conversations are per job, so two about different jobs
                            // with the same person are told apart here.
                            Text {
                                textFormat: Text.PlainText
                                visible: text.length > 0
                                text: model.jobTitle ? "About " + model.jobTitle : ""
                                maximumLineCount: 1
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontXS
                                color: Theme.textFaint
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                spacing: Theme.spacingSM

                                Text {
                                    textFormat: Text.PlainText
                                    text: model.lastMessage ? model.lastMessage.replace(/\s+/g, " ") : "No messages yet"
                                    maximumLineCount: 1
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontSM
                                    color: convRow.unread ? Theme.text : Theme.textMuted
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                }
                                // Unread: an indicator dot; the number lives in the sidebar.
                                Rectangle {
                                    visible: convRow.unread
                                    width: 8; height: 8; radius: 4
                                    color: Theme.indicator
                                }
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
                anchors.leftMargin: root._threadMargin
                anchors.rightMargin: root._threadMargin
                anchors.topMargin: Theme.spacing3XL
                visible: root.activeConvId === 0
                title: "No conversation open"
                body: "Pick a conversation from the inbox to read and reply."
                icon: "message-square"
            }

            ColumnLayout {
                anchors.fill: parent
                spacing: 0
                visible: root.activeConvId !== 0

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: root._threadMargin
                    Layout.rightMargin: root._threadMargin - Theme.spacingSM
                    Layout.topMargin: Theme.spacingXL
                    Layout.bottomMargin: Theme.spacingLG
                    spacing: Theme.spacingLG

                    Avatar {
                        name: root.activeOtherName
                        color: root.activeOtherColor
                        size: 44
                        LinkArea {
                            anchors.fill: parent
                            focusRadius: width / 2
                            focusPadding: 0
                            accessibleName: "Profile of " + root.activeOtherName
                            onActivated: root.openOtherProfile()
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
                            font.family: Theme.headingFamily
                            font.pixelSize: Theme.fontXL
                            font.weight: Font.Bold
                            font.letterSpacing: Theme.tracking(Theme.fontXL)
                            font.underline: otherNameArea.containsMouse
                            color: Theme.text
                            // The avatar beside it is the keyboard stop for the same link.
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
                        VerificationBadge {
                            Layout.preferredWidth: Math.min(implicitWidth, parent.width)
                            kind: root.activeOtherBadge.verification || ""
                            companyName: root.activeOtherBadge.companyName || ""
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

                    // Labelled actions when there is room; icons alone on a
                    // narrow thread so the name keeps its width.
                    TextButton {
                        visible: !root._compactActions
                        text: "Report"
                        icon: "flag"
                        muted: true
                        onClicked: root.reportOther()
                    }
                    TextButton {
                        visible: !root._compactActions
                        text: "Block"
                        icon: "ban"
                        danger: true
                        onClicked: blockDialog.open()
                    }
                    IconButton {
                        visible: root._compactActions
                        icon: "flag"
                        diameter: 36
                        accessibleName: "Report " + root.activeOtherName
                        toolTip: accessibleName
                        onClicked: root.reportOther()
                    }
                    IconButton {
                        visible: root._compactActions
                        icon: "ban"
                        diameter: 36
                        glyphColor: Theme.danger
                        accessibleName: "Block " + root.activeOtherName
                        toolTip: accessibleName
                        onClicked: blockDialog.open()
                    }
                }

                Divider { Layout.fillWidth: true }

                // Safety note for chats between someone under 18 and an
                // adult; Report and Block stay one click away above it.
                Rectangle {
                    id: safetyBanner
                    objectName: "chatSafetyNote"
                    visible: root.safetyNote !== ""
                    Layout.fillWidth: true
                    Layout.leftMargin: root._threadMargin
                    Layout.rightMargin: root._threadMargin
                    Layout.topMargin: Theme.spacingMD
                    implicitHeight: safetyText.implicitHeight + Theme.spacingMD * 2
                    radius: Theme.radiusSM
                    color: Theme.surfaceAlt
                    Accessible.role: Accessible.StaticText
                    Accessible.name: safetyText.text

                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: Theme.spacingMD
                        spacing: Theme.spacingMD
                        Icon {
                            Layout.alignment: Qt.AlignTop
                            name: "circle-alert"
                            size: 16
                            color: Theme.warning
                        }
                        Text {
                            id: safetyText
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            Accessible.ignored: true
                            text: root.safetyNote === "youAreMinor"
                                  ? "You're chatting with an adult. Keep it about the job and on Gigvanta: don't share your "
                                    + "address, photos or other apps, never pay anything, meet only in public, and tell a parent "
                                    + "or another adult you trust. If anything feels wrong, use Report or Block above."
                                  : "You're chatting with someone under 18. Keep it about the job and on Gigvanta, and don't ask "
                                    + "for their phone, address, photos or other apps. An account several people report "
                                    + "can't message anyone under 18."
                            wrapMode: Text.Wrap
                            lineHeight: Theme.lineHeightBody
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSM
                            color: Theme.text
                        }
                    }
                }

                ListView {
                    id: msgView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.leftMargin: root._threadMargin
                    Layout.rightMargin: root._threadMargin
                    clip: true
                    spacing: Theme.spacingLG
                    model: messagesModel
                    verticalLayoutDirection: ListView.TopToBottom
                    boundsBehavior: Flickable.StopAtBounds
                    header: Item { width: 1; height: Theme.spacingXL }
                    footer: Item { width: 1; height: Theme.spacingXL }
                    // The thread as a list of messages to screen readers: each
                    // bubble is one item that says who wrote what, and when
                    // (they were missing from the accessibility tree).
                    Accessible.role: Accessible.List
                    Accessible.name: "Conversation with " + root.activeOtherName

                    delegate: Item {
                        id: msgItem
                        objectName: "messageBubble"
                        width: ListView.view.width
                        height: bubble.height + (caution.visible ? caution.implicitHeight + 6 : 0)
                                + stampRow.implicitHeight + 6
                        // Contact details or a link in a message between
                        // someone under 18 and an adult: pointed out under it.
                        readonly property bool contactWarning: !model.mine && !model.reported
                                                               && root.safetyNote !== ""
                                                               && App.safety.hasContactDetails(model.body)
                        Accessible.role: Accessible.ListItem
                        Accessible.name: root.spokenMessage(model.mine, model.body, model.createdAtDisplay)
                                         + (contactWarning ? ". " + caution.text : "")

                        readonly property real maxBubble: Math.min(560, width * 0.72)

                        // Entrance: the thread fades in when the conversation
                        // opens; after that only a message that wasn't shown
                        // before (just sent or synced) fades in. A model
                        // refresh rebuilds the delegates without replay.
                        transform: Translate { id: msgRise }
                        Component.onCompleted: {
                            if (Theme.entering() || root.isNewMessage(model.id)) {
                                opacity = 0;
                                msgRise.y = Theme.motionOffset;
                                msgEnter.start();
                            }
                        }
                        ParallelAnimation {
                            id: msgEnter
                            NumberAnimation { target: msgItem; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                            NumberAnimation { target: msgRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                        }

                        TextMetrics {
                            id: bodyMetrics
                            font: bubbleText.font
                            text: model.body
                        }

                        Rectangle {
                            id: bubble
                            anchors.right: model.mine ? parent.right : undefined
                            anchors.left: model.mine ? undefined : parent.left
                            width: Math.min(Math.ceil(bodyMetrics.advanceWidth) + Theme.spacingLG * 2 + 2,
                                            parent.maxBubble)
                            height: bubbleText.implicitHeight + Theme.spacingMD * 2
                            radius: Theme.radiusMD
                            color: model.mine ? Theme.accentSoft : Theme.surfaceAlt

                            // The corner nearest the sender is squared off (a
                            // per-corner radius needs Qt 6.7, so a small square
                            // covers that corner instead).
                            Rectangle {
                                width: Theme.radiusMD
                                height: Theme.radiusMD
                                anchors.bottom: parent.bottom
                                anchors.right: model.mine ? parent.right : undefined
                                anchors.left: model.mine ? undefined : parent.left
                                radius: Theme.radiusXS
                                color: parent.color
                            }

                            Text {
                                textFormat: Text.PlainText
                                id: bubbleText
                                Accessible.ignored: true   // read as part of the message item
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spacingLG
                                anchors.rightMargin: Theme.spacingLG
                                anchors.topMargin: Theme.spacingMD
                                anchors.bottomMargin: Theme.spacingMD
                                text: model.body
                                wrapMode: Text.Wrap
                                color: Theme.text
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontMD
                            }
                        }

                        Text {
                            id: caution
                            objectName: "contactDetailsWarning"
                            textFormat: Text.PlainText
                            visible: msgItem.contactWarning
                            Accessible.ignored: true   // read as part of the message item
                            anchors.top: bubble.bottom
                            anchors.topMargin: 6
                            anchors.left: parent.left
                            width: parent.maxBubble
                            text: root.safetyNote === "youAreMinor"
                                  ? "This message has contact details or a link. Keep talking here on Gigvanta, and "
                                    + "report it if someone asks you to move to another app or meet alone."
                                  : "This message has contact details or a link. Please keep chats with people under 18 "
                                    + "on Gigvanta."
                            wrapMode: Text.Wrap
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontXS
                            color: Theme.warning
                        }

                        Row {
                            id: stampRow
                            anchors.top: caution.visible ? caution.bottom : bubble.bottom
                            anchors.topMargin: 6
                            anchors.right: model.mine ? parent.right : undefined
                            anchors.left: model.mine ? undefined : parent.left
                            spacing: Theme.spacingMD
                            Text {
                                textFormat: Text.PlainText
                                id: stamp
                                Accessible.ignored: true   // read as part of the message item
                                anchors.verticalCenter: parent.verticalCenter
                                text: model.createdAtDisplay || ""
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontXS
                                color: Theme.textFaint
                            }
                            // Their messages can be reported one by one: the
                            // message is hidden from you at once.
                            TextButton {
                                objectName: "reportMessageButton"
                                visible: !model.mine && !model.reported
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Report"
                                // Named by what it reports: one per message in the thread.
                                accessibleName: "Report message from " + root.activeOtherName + ": "
                                                + (model.body.length > 40 ? model.body.substring(0, 40) + "…" : model.body)
                                                + (model.createdAtDisplay ? ", " + model.createdAtDisplay : "")
                                muted: true
                                fontSize: Theme.fontXS
                                onClicked: reportDialog.openFor("message", model.id, "this message")
                            }
                        }
                    }

                    onCountChanged: positionViewAtEnd()
                }

                // Composer: on the page background, under a hairline.
                Item {
                    id: composer
                    objectName: "composer"
                    Layout.fillWidth: true
                    implicitHeight: composerColumn.implicitHeight + Theme.spacingLG * 2
                    // Contact details or a link in a message between someone
                    // under 18 and an adult: said before it is sent.
                    readonly property bool contactWarning: root.safetyNote !== ""
                                                           && App.safety.hasContactDetails(input.text)

                    Divider {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                    }

                    ColumnLayout {
                        id: composerColumn
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: root._threadMargin
                        anchors.rightMargin: root._threadMargin
                        spacing: Theme.spacingSM

                        Text {
                            objectName: "composerContactWarning"
                            textFormat: Text.PlainText
                            visible: composer.contactWarning
                            Layout.fillWidth: true
                            text: root.safetyNote === "youAreMinor"
                                  ? "Careful: this has a phone number, email or link. Keep chatting on Gigvanta rather than "
                                    + "sharing your contact details with an adult."
                                  : "Careful: this has a phone number, email or link. Please keep chats with people under 18 "
                                    + "on Gigvanta."
                            wrapMode: Text.Wrap
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontXS
                            color: Theme.warning
                            Accessible.role: Accessible.AlertMessage
                            Accessible.name: text
                        }

                        RowLayout {
                            id: composerRow
                            Layout.fillWidth: true
                            spacing: Theme.spacingMD

                            MwTextField {
                                id: input
                                objectName: "composerInput"
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                implicitWidth: 0
                                fill: Theme.surface
                                placeholder: "Write a message"
                                onAccepted: sendBtn._activate()
                                // Same limit as MessagingService::kMaxMessageLength.
                                readonly property int _length: input.text.trim().length
                                errorText: _length > 4000
                                           ? "Messages can be up to 4000 characters (" + (_length - 4000) + " over)." : ""
                            }

                            PrimaryButton {
                                id: sendBtn
                                objectName: "sendButton"
                                Layout.alignment: Qt.AlignTop
                                text: "Send"
                                icon: "arrow-right"
                                enabled: input._length > 0 && input._length <= 4000
                                onClicked: {
                                    if (root.activeConvId === 0) return;
                                    // Keep the text when the message is refused.
                                    if (App.messaging.sendMessage(root.activeConvId, input.text)) {
                                        // Send turns off with the box empty; focus goes
                                        // back to the box for the next message.
                                        const fromKeys = activeFocus;
                                        input.text = "";
                                        if (fromKeys) input.field.forceActiveFocus(Qt.TabFocusReason);
                                        toast.announce("Message sent");
                                    }
                                }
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

        // Where to get help at once: blocking stops the contact, not the danger.
        HelpLine {}
    }
}
