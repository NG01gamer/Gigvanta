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
    property string iconText: ""
    property alias readOnly: field.readOnly
    property alias field: field
    property alias validator: field.validator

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
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            Layout.fillWidth: true
        }

        Rectangle {
            id: fieldBg
            Layout.fillWidth: true
            implicitHeight: 40
            radius: Theme.radiusMD
            color: Theme.surface
            border.width: 1
            border.color: {
                if (root.errorText.length > 0) return Theme.danger
                if (field.activeFocus) return Theme.accent
                return Theme.border
            }

            Behavior on border.color { ColorAnimation { duration: Theme.animFast } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingMD
                anchors.rightMargin: Theme.spacingMD
                spacing: Theme.spacingSM

                Text {
                    textFormat: Text.PlainText
                    visible: root.iconText.length > 0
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
                    placeholderTextColor: Theme.textMuted
                    color: Theme.text
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                    echoMode: root.password ? TextInput.Password : TextInput.Normal
                    selectByMouse: true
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
            wrapMode: Text.WordWrap
        }
    }
}
