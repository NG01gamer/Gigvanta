import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import QtQuick.Templates as T
import MicroWork

// A modal dialog. It sits on the window's overlay, so the dim covers the
// sidebar and top bar too and nothing behind it can be clicked or reached
// with Tab while it is open (the popup is a tab fence). Escape cancels.
// Opening it moves keyboard focus to its first control; closing it gives
// focus back to the control that opened it. Return or Enter in a one-line
// field presses the confirm button (a multi-line field keeps its newline).
// When the content is taller than the window it scrolls, with a visible
// scroll bar, and the buttons stay pinned at the bottom.
//
// Extra content (form fields etc.) declared inside MwDialog { ... } is placed
// in the card between the body text and the buttons.
//
// By default Save/OK closes the dialog. A form whose save can be refused
// sets `closeOnAccept: false`, then calls finish() once the save worked, or
// sets `errorText` and stays open so nothing typed is lost.
Popup {
    id: root

    property string title: ""
    property string body: ""
    property string confirmText: "OK"
    property string cancelText: "Cancel"
    property bool danger: false
    property bool confirmEnabled: true
    property bool closeOnAccept: true
    // Shown in red above the buttons; cleared whenever the dialog opens.
    property string errorText: ""
    default property alias content: extra.data

    signal accepted()
    signal rejected()

    // Close after a successful save (see closeOnAccept).
    function finish() {
        root._done = true;
        root.close();
    }

    property bool _done: false
    // The control that had focus, or was clicked, when the dialog opened.
    property Item _returnFocus: null

    parent: T.Overlay.overlay
    modal: true
    focus: true
    // Only Escape or the buttons close a dialog: a stray click outside must not
    // throw away what was typed.
    closePolicy: Popup.CloseOnEscape
    padding: 28

    readonly property real _maxHeight: parent ? parent.height - Theme.spacingXL * 2 : 600
    width: Math.min(460, (parent ? parent.width : 480) - Theme.spacingXL * 2)
    height: Math.min(implicitHeight, _maxHeight)
    x: parent ? Math.round((parent.width - width) / 2) : 0
    y: parent ? Math.round((parent.height - height) / 2) : 0

    T.Overlay.modal: Rectangle { color: Theme.overlay }
    dim: true

    // Fades in while the card settles from 98% scale.
    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animSlow; easing.type: Theme.easing }
        NumberAnimation { property: "scale"; from: 0.98; to: 1; duration: Theme.animSlow; easing.type: Theme.easing }
    }
    // While it fades out the dialog still holds the input, so the second
    // click of a double-click on Save can't land on the page behind it.
    exit: Transition {
        NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
    }

    // The popup's own item is what a screen reader hears open: it had no
    // name. A Popup takes no Accessible properties of its own, so they are
    // set on that item (the content's parent). The body says what confirming
    // does; read with the title on opening. The frame inside carries none of
    // them: as a second dialog it had the title and body read twice.
    Component.onCompleted: {
        const popupItem = contentItem.parent;
        if (popupItem) {
            popupItem.Accessible.role = Accessible.Dialog;
            popupItem.Accessible.name = Qt.binding(function() { return root.title; });
            popupItem.Accessible.description = Qt.binding(function() { return root.body; });
        }
    }

    onAboutToShow: {
        root.errorText = "";
        root._done = false;
        flick.contentY = 0;
        root._returnFocus = root._opener();
    }
    onOpened: {
        // Keyboard focus goes to the first control in the dialog.
        const first = col.nextItemInFocusChain(true);
        if (first && root._contains(first)) first.forceActiveFocus(Qt.TabFocusReason);
        else col.forceActiveFocus();
    }
    onClosed: {
        if (!root._done) root.rejected();
        root._done = false;
        // Back to the control that opened the dialog, so Space or Return
        // opens it again and Tab carries on from there (focus used to drop
        // to nowhere and the next Tab started over at the sidebar).
        // If the dialog disabled it (Apply turns into a disabled "Already
        // applied"), on to the next control instead: focus used to stay on
        // the disabled button and the next Tab jumped to the sidebar.
        let back = root._returnFocus;
        root._returnFocus = null;
        if (back && back.visible && !back.enabled) back = back.nextItemInFocusChain(true);
        if (back && back.visible && back.enabled && !root.visible) back.forceActiveFocus(Qt.OtherFocusReason);
    }

    // Opened from the keyboard, the control with focus opened it; opened by a
    // click, it is the focusable control under the last mouse press.
    function _opener() {
        const win = root.parent ? root.parent.Window.window : null;
        if (!win) return null;
        if (!App.input.keyboard) {
            // The last focusable item under the press in paint order, so the
            // one on top. Every visible item is looked at, as a parent need
            // not contain its children (a Flickable's content, for one).
            const pos = App.input.lastPressPosition;
            let found = null;
            const visit = function(item) {
                if (!item.visible || item === root.parent) return;   // not the overlay
                if (item.activeFocusOnTab && item.enabled) {
                    const p = item.mapFromItem(null, pos.x, pos.y);
                    if (p.x >= 0 && p.y >= 0 && p.x < item.width && p.y < item.height) found = item;
                }
                const kids = item.children;
                for (let i = 0; i < kids.length; ++i) visit(kids[i]);
            };
            visit(win.contentItem);
            if (found) return found;
        }
        return win.activeFocusItem;
    }

    // Return / Enter that no field used (a one-line field passes it on).
    function _submitFromKeyboard() {
        if (confirmBtn.enabled) confirmBtn.clicked();
    }

    function _contains(item) {
        for (let p = item; p; p = p.parent)
            if (p === root.contentItem) return true;
        return false;
    }

    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusMD
        border.width: 1
        border.color: Theme.dark ? Qt.lighter(Theme.surface, 1.25) : Theme.border
        Shadow { radius: Theme.radiusMD; spread: 12 }
    }

    contentItem: ColumnLayout {
        id: frame
        spacing: 0

        Keys.onReturnPressed: root._submitFromKeyboard()
        Keys.onEnterPressed: root._submitFromKeyboard()

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            // Reaches into the card's padding: on the left so focus rings
            // aren't clipped while it scrolls, on the right for the scroll bar.
            Layout.leftMargin: -Theme.spacingSM
            Layout.rightMargin: -Theme.spacingMD
            Layout.preferredHeight: col.implicitHeight
            implicitHeight: col.implicitHeight
            contentHeight: col.implicitHeight
            contentWidth: width
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height + 0.5
            clip: interactive

            // Always drawn while there is more to scroll, so it is clear
            // there is more below (the AsNeeded bar only showed mid-scroll).
            ScrollBar.vertical: ScrollBar { policy: flick.interactive ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff }

            ColumnLayout {
                id: col
                x: Theme.spacingSM
                width: flick.width - Theme.spacingSM - Theme.spacingMD
                spacing: Theme.spacingMD

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    visible: root.title.length > 0
                    text: root.title
                    color: Theme.text
                    font.pixelSize: Theme.fontXL
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(Theme.fontXL)
                    font.family: Theme.headingFamily
                    wrapMode: Text.Wrap
                }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    visible: root.body.length > 0
                    text: root.body
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.Wrap
                }

                ColumnLayout {
                    id: extra
                    Layout.fillWidth: true
                    spacing: Theme.spacingMD
                    visible: children.length > 0
                }
            }
        }

        // Separates the pinned buttons from content that scrolls under them.
        Divider {
            visible: flick.interactive
            Layout.topMargin: Theme.spacingSM
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingMD
            visible: root.errorText.length > 0
            text: root.errorText
            color: Theme.danger
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingLG
            spacing: Theme.spacingLG

            Item { Layout.fillWidth: true }

            TextButton {
                id: cancelBtn
                visible: root.cancelText.length > 0
                text: root.cancelText
                muted: true
                onClicked: root.close()
            }

            PrimaryButton {
                id: confirmBtn
                objectName: "dialogConfirmButton"
                text: root.confirmText
                destructive: root.danger
                enabled: root.confirmEnabled && root.opened
                onClicked: {
                    root.accepted();
                    if (root.closeOnAccept && root.visible) root.finish();
                }
            }
        }
    }
}
