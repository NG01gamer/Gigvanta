import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root

    // Public API
    property string pageTitle: ""
    property int unreadNotifications: 0

    signal searchSubmitted(string term)
    signal logout()
    signal openNotifications()
    signal navigate(string page)

    // One item in the account menu: hover tint, keyboard focus with the
    // ring, Return / Enter / Space to activate.
    component MenuRow: Rectangle {
        id: menuRow
        property string text: ""
        property color textColor: Theme.text
        property int fontSize: Theme.fontMD
        property int rowHeight: 32
        property string trailingIcon: ""
        signal activated()

        Layout.fillWidth: true
        Layout.preferredHeight: rowHeight
        radius: Theme.radiusSM
        color: menuRowHover.containsMouse || activeFocus ? Theme.hover : "transparent"
        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }

        activeFocusOnTab: true
        Accessible.role: Accessible.MenuItem
        Accessible.name: text
        Accessible.onPressAction: menuRow.activated()
        Keys.onReturnPressed: menuRow.activated()
        Keys.onEnterPressed: menuRow.activated()
        Keys.onSpacePressed: menuRow.activated()
        Keys.onDownPressed: _step(true)
        Keys.onUpPressed: _step(false)

        // Up / Down go round within the menu, as in a post's menu: past
        // either end they went on into the page behind, which closed the
        // menu and left focus on some unrelated control. (Tab still leaves.)
        function _step(forward) {
            let menuItems = menuRow.parent;
            while (menuItems && menuItems.objectName !== "accountMenuItems") menuItems = menuItems.parent;
            const inside = function (item) {
                for (let p = item; p; p = p.parent) if (p === menuItems) return true;
                return false;
            };
            let next = menuRow.nextItemInFocusChain(forward);
            if (menuItems && (!next || !inside(next))) {
                next = menuRow;
                for (let i = 0; i < 100; ++i) {
                    const before = next.nextItemInFocusChain(!forward);
                    if (!before || before === menuRow || !inside(before)) break;
                    next = before;
                }
            }
            if (next) next.forceActiveFocus();
        }

        FocusRing { target: menuRow; targetRadius: Theme.radiusSM }

        // Wide enough for its label, so the menu can size itself to fit.
        implicitWidth: rowLabel.implicitWidth + Theme.spacingSM * 2
                       + (trailingIcon.length > 0 ? 16 + Theme.spacingSM : 0)

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.spacingSM
            anchors.rightMargin: Theme.spacingSM
            Text {
                id: rowLabel
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: menuRow.text
                color: menuRow.textColor
                font.family: Theme.fontFamily
                font.pixelSize: menuRow.fontSize
                elide: Text.ElideRight
            }
            Icon {
                visible: menuRow.trailingIcon.length > 0
                name: menuRow.trailingIcon
                color: Theme.textMuted
                size: 16
            }
        }
        // A MouseArea, not a TapHandler: on Qt 6.4 a tap that no item inside a
        // popup accepts also reaches the TapHandlers under it, so choosing a
        // row opened the job card beneath the menu (or rebuilt it mid-tap and
        // logged "QObject::disconnect: Unexpected nullptr parameter").
        MouseArea {
            id: menuRowHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: menuRow.activated()
        }
    }

    implicitHeight: 64
    height: 64
    color: Theme.background

    // Bottom hairline
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Theme.border
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.gutter(root.width)
        anchors.rightMargin: Theme.gutter(root.width)
        spacing: Theme.spacingMD

        Text {
            textFormat: Text.PlainText
            text: root.pageTitle
            color: Theme.text
            font.family: Theme.headingFamily
            font.pixelSize: Theme.fontXL
            font.weight: Font.Bold
            font.letterSpacing: Theme.tracking(Theme.fontXL)
            elide: Text.ElideRight
            Layout.fillWidth: false
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Item { Layout.fillWidth: true }

        // Search field
        Rectangle {
            id: searchBox
            Layout.preferredWidth: root.width < 1100 ? 240 : 320
            Layout.preferredHeight: Theme.controlHeight
            radius: Theme.radiusSM
            color: searchInput.activeFocus ? Theme.background : searchHover.hovered ? Theme.surfaceAlt : Theme.hover
            border.width: searchInput.activeFocus ? Theme.focusRing : 1
            border.color: searchInput.activeFocus ? Theme.focus : Theme.border

            Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            HoverHandler { id: searchHover; cursorShape: Qt.IBeamCursor }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingMD
                anchors.rightMargin: Theme.spacingMD
                spacing: Theme.spacingSM

                Icon {
                    name: "search"
                    color: searchInput.activeFocus ? Theme.text : Theme.textFaint
                    size: 16
                }

                TextField {
                    id: searchInput
                    Layout.fillWidth: true
                    placeholderText: "Search jobs…"
                    Accessible.name: "Search jobs"
                    Accessible.searchEdit: true
                    // Not the placeholder again after the name.
                    property string accessibleDescription: ""
                    AccessibleDescription { target: searchInput; text: "" }
                    color: Theme.text
                    placeholderTextColor: Theme.textFaint
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontMD
                    selectByMouse: true
                    background: Item {}
                    onAccepted: {
                        root.searchSubmitted(text);
                        text = "";
                        focus = false;
                    }
                }
            }
        }

        // Notifications bell
        IconButton {
            id: bell
            objectName: "notificationsBell"
            icon: "bell"
            accessibleName: root.unreadNotifications > 0
                            ? "Notifications, " + root.unreadNotifications + " unread" : "Notifications"
            badgeCount: root.unreadNotifications
            badgeRingColor: Theme.background
            toolTip: "Notifications"
            onClicked: root.openNotifications()
        }

        // Theme switch
        ThemeSwitch {}

        // Avatar + dropdown
        Item {
            id: avatarButton
            objectName: "avatarButton"
            Layout.preferredWidth: 32
            Layout.preferredHeight: 32
            activeFocusOnTab: true
            Accessible.role: Accessible.ButtonMenu
            Accessible.name: "Account menu"
            Accessible.onPressAction: keyToggle()
            Keys.onReturnPressed: keyToggle()
            Keys.onEnterPressed: keyToggle()
            Keys.onSpacePressed: keyToggle()
            Keys.onDownPressed: if (!menuPopup.opened) keyToggle()

            property bool _viaKeyboard: false
            // Signed out with the menu open: it goes with the rest.
            onVisibleChanged: if (!visible) menuPopup.close()
            function toggleMenu() { menuPopup.opened ? menuPopup.close() : menuPopup.open() }
            function keyToggle() { _viaKeyboard = true; toggleMenu() }

            FocusRing { target: avatarButton; targetRadius: avatarButton.width / 2 }

            Avatar {
                id: avatarCtl
                anchors.centerIn: parent
                size: 32
                name: (App && App.session) ? App.session.currentUserName : ""
                color: (App && App.session && App.session.currentUserAvatarColor) || Theme.accent
            }

            HoverHandler {
                id: avatarHover
                cursorShape: Qt.PointingHandCursor
            }
            TapHandler {
                onTapped: { avatarButton._viaKeyboard = false; avatarButton.toggleMenu(); }
            }

            Popup {
                id: menuPopup
                objectName: "accountMenu"
                x: parent.width - width
                y: parent.height + 8
                // As wide as its longest row (a demo account's name and role
                // used to be cut off), within reason. The demo accounts count
                // while folded away too, so opening them doesn't widen the
                // menu and shift every row sideways.
                width: Math.min(360, Math.max(260, contentItem.implicitWidth, _demoRowsWidth) + leftPadding + rightPadding)
                readonly property real _demoRowsWidth: {
                    let w = 0;
                    for (const a of demoRepeater.model)
                        w = Math.max(w, demoMetrics.advanceWidth(a.name + " (" + a.role + ")"));
                    // Row: indent, side padding, the check of the current one.
                    return Math.ceil(w) + Theme.spacingMD + Theme.spacingSM * 2 + 16 + Theme.spacingSM;
                }
                FontMetrics { id: demoMetrics; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSM }
                padding: Theme.spacingSM
                modal: false
                focus: true
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                enter: Transition {
                    NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                    NumberAnimation { property: "y"; from: avatarButton.height + 8 - Theme.motionOffset / 2; to: avatarButton.height + 8
                                      duration: Theme.animMedium; easing.type: Theme.easing }
                }
                exit: Transition {
                    NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                }
                // Opened from the keyboard: land on the first item (Tab and
                // the arrow keys move on). Closed from the keyboard (Escape,
                // or an item chosen with it), focus comes back to the avatar,
                // however the menu was opened: after a click and Escape it
                // used to drop to nowhere, and the next Tab started over at
                // the sidebar. A click elsewhere leaves focus where it went.
                // Always opens with "Switch demo account" collapsed: left
                // expanded from last time, every item below it sat lower
                // than before and a click aimed at an account hit Sign out.
                onAboutToShow: { demoHeader.expanded = false; _focusLeft = false; }
                onOpened: if (avatarButton._viaKeyboard) profileItem.forceActiveFocus()
                // Tab past the last item (or a click that moves focus) takes
                // focus out of the menu, and the menu closes with it: it
                // used to stay open over every page after, and Escape no
                // longer reached it. Focus stays where it went. Looked at
                // once the focus change is over: closing (Escape) takes focus
                // away too, while the menu still counts as open.
                property bool _focusLeft: false
                onActiveFocusChanged: if (!activeFocus) Qt.callLater(menuPopup._closeIfFocusLeft)
                function _closeIfFocusLeft() {
                    if (opened && !activeFocus) { _focusLeft = true; close(); }
                }
                onClosed: {
                    avatarButton._viaKeyboard = false;
                    if (App.input.keyboard && !_focusLeft && avatarButton.visible) avatarButton.forceActiveFocus();
                }

                // Heard as the account menu opening (it was an unnamed dialog).
                // A Popup takes no Accessible properties; its item does.
                Component.onCompleted: {
                    contentItem.parent.Accessible.role = Accessible.PopupMenu;
                    contentItem.parent.Accessible.name = "Account menu";
                }

                background: Rectangle {
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.border
                    radius: Theme.radiusMD
                    // Menus cast the only shadows, with dialogs and toasts.
                    Shadow { radius: Theme.radiusMD }
                }

                contentItem: ColumnLayout {
                    objectName: "accountMenuItems"
                    spacing: 2

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingSM
                        Layout.topMargin: Theme.spacingXS
                        text: (App && App.session) ? App.session.currentUserName : ""
                        color: Theme.text
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSM
                        font.weight: Font.DemiBold
                        // A long name (up to 80 characters) wraps instead of being cut off.
                        wrapMode: Text.Wrap
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingSM
                        Layout.bottomMargin: Theme.spacingXS
                        text: (App && App.session) ? App.session.currentUserEmail : ""
                        color: Theme.textMuted
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontXS
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.border
                    }

                    // Profile
                    MenuRow {
                        id: profileItem
                        text: "Profile"
                        textColor: Theme.text
                        onActivated: { menuPopup.close(); root.navigate("profile"); }
                    }

                    // Settings
                    MenuRow {
                        id: settingsItem
                        text: "Settings"
                        textColor: Theme.text
                        onActivated: { menuPopup.close(); root.navigate("settings"); }
                    }

                    // Switch demo account expander
                    MenuRow {
                        id: demoHeader
                        objectName: "switchDemoHeader"
                        property bool expanded: false
                        text: "Switch demo account"
                        trailingIcon: expanded ? "chevron-down" : "chevron-right"
                        onActivated: expanded = !expanded
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spacingMD
                        visible: demoHeader.expanded
                        spacing: 0

                        Repeater {
                            id: demoRepeater
                            // Current names (a demo user may have renamed themselves);
                            // re-read when the signed-in name changes.
                            model: App.session.currentUserName !== undefined ? App.auth.demoAccounts() : []

                            delegate: MenuRow {
                                required property var modelData
                                // The account you're signed in as, checked.
                                readonly property bool current: App.session.currentUserEmail === modelData.email
                                objectName: "demoAccountRow"
                                rowHeight: 28
                                text: modelData.name + " (" + modelData.role + ")"
                                textColor: current ? Theme.accentText : Theme.textMuted
                                trailingIcon: current ? "check" : ""
                                fontSize: Theme.fontSM
                                Accessible.checkable: true
                                Accessible.checked: current
                                onActivated: {
                                    menuPopup.close();
                                    if (!current && App && App.auth) App.auth.loginAsDemo(modelData.key);
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Theme.border
                    }

                    // Sign out (the app's word everywhere, as in "Sign in")
                    MenuRow {
                        id: logoutItem
                        objectName: "signOutMenuItem"
                        text: "Sign out"
                        textColor: Theme.danger
                        onActivated: { menuPopup.close(); root.logout(); }
                    }
                }
            }
        }
    }
}
