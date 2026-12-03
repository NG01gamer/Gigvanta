import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string text: ""
    property string placeholder: "Search opportunities…"

    signal submitted(string term)

    implicitHeight: Theme.controlHeight
    implicitWidth: 320

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        color: Theme.surfaceAlt
        border.width: field.activeFocus ? Theme.focusRing : 0
        border.color: Theme.accent

        Behavior on border.color { ColorAnimation { duration: Theme.animFast } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.spacingMD
            anchors.rightMargin: Theme.spacingSM
            spacing: Theme.spacingSM

            Icon {
                name: "search"
                color: Theme.textFaint
                size: 16
            }

            TextField {
                id: field
                Layout.fillWidth: true
                Layout.fillHeight: true
                placeholderText: root.placeholder
                placeholderTextColor: Theme.textFaint
                color: Theme.text
                font.pixelSize: Theme.fontMD
                font.family: Theme.fontFamily
                selectByMouse: true
                verticalAlignment: TextInput.AlignVCenter
                background: Item {}
                text: root.text
                onTextChanged: {
                    root.text = text
                }
                Keys.onReturnPressed: root.submitted(text)
                Keys.onEnterPressed: root.submitted(text)
            }

            IconButton {
                visible: field.text.length > 0
                icon: "x"
                diameter: 28
                accessibleName: "Clear search"
                onClicked: {
                    field.text = ""
                    field.forceActiveFocus()
                }
            }
        }
    }
}
