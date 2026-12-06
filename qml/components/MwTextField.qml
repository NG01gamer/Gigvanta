import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    // Public API
    property alias text: field.text
    property string placeholder: ""
    property string labelText: ""
    property string errorText: ""
    property bool password: false
    property string iconText: ""   // text glyph before the input (legacy)
    property string icon: ""       // Lucide icon before the input (preferred)
    property color fill: Theme.background
    property alias readOnly: field.readOnly
    property alias field: field
    property alias validator: field.validator
    // What a screen reader calls the field: its visible label, else (a
    // field with no label, like the message box) its placeholder.
    property string accessibleName: labelText.length > 0 ? labelText : placeholder
    // Read after the name: the error while there is one, else a hint (by
    // default the placeholder, when the label already names the field).
    property string hint: labelText.length > 0 ? placeholder : ""
    // What a screen reader reads after the name. Qt gives a password field
    // no accessible name at all (so its text can't leak), so there the label
    // leads the description instead.
    readonly property string accessibleDescription: (password ? accessibleName + ". " : "")
                                                    + (errorText.length > 0 ? errorText : hint)

    signal editingFinished()
    signal accepted()

    implicitHeight: col.implicitHeight
    implicitWidth: 240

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
            implicitHeight: Theme.controlHeight
            radius: Theme.radiusSM
            color: root.fill
            border.width: field.activeFocus ? Theme.focusRing : 1
            border.color: {
                if (root.errorText.length > 0) return Theme.danger
                if (field.activeFocus) return Theme.focus
                if (fieldHover.hovered) return Theme.text
                return Theme.borderStrong
            }

            Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            HoverHandler { id: fieldHover; cursorShape: Qt.IBeamCursor }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingMD
                anchors.rightMargin: Theme.spacingMD
                spacing: Theme.spacingSM

                Icon {
                    visible: root.icon.length > 0
                    name: root.icon
                    color: field.activeFocus ? Theme.text : Theme.textFaint
                    size: 16
                }

                Text {
                    textFormat: Text.PlainText
                    visible: root.iconText.length > 0 && root.icon.length === 0
                    text: root.iconText
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                    Layout.preferredWidth: 18
                    horizontalAlignment: Text.AlignHCenter
                }

                TextField {
                    id: field
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    placeholderText: root.placeholder
                    Accessible.name: root.accessibleName
                    AccessibleDescription { target: field; text: root.accessibleDescription }
                    placeholderTextColor: Theme.textFaint
                    color: Theme.text
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                    echoMode: root.password ? TextInput.Password : TextInput.Normal
                    selectByMouse: true
                    selectionColor: Theme.accent
                    selectedTextColor: Theme.textOnAccent
                    verticalAlignment: TextInput.AlignVCenter
                    // The row's margin is the inset; no extra Basic-style
                    // padding, so text lines up with MwComboBox values.
                    leftPadding: 0
                    rightPadding: 0
                    background: Item {}
                    onEditingFinished: root.editingFinished()
                    onAccepted: root.accepted()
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
