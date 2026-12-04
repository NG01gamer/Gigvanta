import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import QtQuick.Templates as T
import MicroWork

// A modal dialog. It sits on the window's overlay, so the dim covers the
// sidebar and top bar too and nothing behind it can be clicked or reached
// with Tab while it is open (the popup is a tab fence). Escape or a click on
// the dim cancels. Opening it moves keyboard focus to its first control.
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

    onAboutToShow: {
        root.errorText = "";
        root._done = false;
        flick.contentY = 0;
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

    contentItem: Flickable {
        id: flick
        implicitHeight: col.implicitHeight
        contentHeight: col.implicitHeight
        contentWidth: width
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        clip: contentHeight > height

        Accessible.role: Accessible.Dialog
        Accessible.name: root.title

        ScrollBar.vertical: ScrollBar { policy: flick.interactive ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

        ColumnLayout {
            id: col
            width: flick.width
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
                wrapMode: Text.WordWrap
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
                wrapMode: Text.WordWrap
            }

            ColumnLayout {
                id: extra
                Layout.fillWidth: true
                spacing: Theme.spacingMD
                visible: children.length > 0
            }

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                visible: root.errorText.length > 0
                text: root.errorText
                color: Theme.danger
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                wrapMode: Text.WordWrap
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
}
