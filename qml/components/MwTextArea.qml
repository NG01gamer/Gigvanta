import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property alias text: area.text
    property string placeholder: ""
    property string labelText: ""
    property string errorText: ""
    property int minLines: 4
    property int maxLines: 10
    property alias area: area
    property color fill: Theme.background
    // What a screen reader calls the field: its visible label, else (a
    // field with no label, like the message box) its placeholder.
    property string accessibleName: labelText.length > 0 ? labelText : placeholder
    // Read after the name: the error while there is one, else a hint (by
    // default the placeholder, when the label already names the field).
    property string hint: labelText.length > 0 ? placeholder : ""
    // What a screen reader reads after the name.
    readonly property string accessibleDescription: errorText.length > 0 ? errorText : hint

    signal editingFinished()

    function _moveFocus(forward) {
        const next = area.nextItemInFocusChain(forward);
        if (next && next !== area) next.forceActiveFocus(forward ? Qt.TabFocusReason : Qt.BacktabFocusReason);
    }

    implicitHeight: col.implicitHeight
    implicitWidth: 320

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            visible: root.labelText.length > 0
            text: root.labelText
            color: Theme.text
            font.pixelSize: Theme.fontSM
            font.weight: Font.Medium
            font.family: Theme.fontFamily
            Layout.fillWidth: true
            Layout.bottomMargin: 2
        }

        Rectangle {
            id: fieldBg
            Layout.fillWidth: true
            radius: Theme.radiusSM
            color: root.fill
            border.width: area.activeFocus ? Theme.focusRing : 1
            border.color: {
                if (root.errorText.length > 0) return Theme.danger
                if (area.activeFocus) return Theme.focus
                if (fieldHover.hovered) return Theme.text
                return Theme.borderStrong
            }

            Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            HoverHandler { id: fieldHover; cursorShape: Qt.IBeamCursor }

            // Height clamps between minLines and maxLines
            property real lineHeight: area.font.pixelSize * 1.4
            implicitHeight: Math.min(
                Math.max(area.contentHeight, lineHeight * root.minLines),
                lineHeight * root.maxLines
            ) + Theme.spacingMD * 2

            ScrollView {
                id: scroll
                anchors.fill: parent
                anchors.margins: Theme.spacingSM
                clip: true

                TextArea {
                    id: area
                    placeholderText: root.placeholder
                    Accessible.name: root.accessibleName
                    AccessibleDescription { target: area; text: root.accessibleDescription }
                    placeholderTextColor: Theme.textFaint
                    color: Theme.text
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                    selectByMouse: true
                    wrapMode: TextEdit.Wrap
                    selectionColor: Theme.accent
                    selectedTextColor: Theme.textOnAccent
                    // With the ScrollView margin, text starts spacingMD in,
                    // like MwTextField and MwComboBox. The scroll bar is drawn
                    // over the text's right edge, so it keeps its own room
                    // there (long lines ran flush against it). Always, not
                    // only once the text scrolls: that would rewrap the text
                    // as the bar appears, which changes whether it scrolls.
                    leftPadding: Theme.spacingMD - Theme.spacingSM
                    rightPadding: Theme.spacingMD - Theme.spacingSM + scroll.ScrollBar.vertical.width
                    background: Item {}
                    onEditingFinished: root.editingFinished()
                    // Tab moves on to the next control, as in every other
                    // field, instead of typing a tab character (which would
                    // trap keyboard users in the box and end up in the text).
                    Keys.onTabPressed: function(event) { root._moveFocus(true); event.accepted = true; }
                    Keys.onBacktabPressed: function(event) { root._moveFocus(false); event.accepted = true; }
                }
            }
        }

        Text {
            textFormat: Text.PlainText
            visible: root.errorText.length > 0
            text: root.errorText
            color: Theme.danger
            font.pixelSize: Theme.fontXS
            font.family: Theme.fontFamily
            Layout.fillWidth: true
            wrapMode: Text.Wrap
        }
    }
}
