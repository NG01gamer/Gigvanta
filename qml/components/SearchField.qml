import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string text: ""
    property string placeholder: "Search opportunities…"
    // A screen reader's name for the field (the placeholder without its "…").
    property string accessibleName: placeholder.replace(/…$/, "")
    // Nothing after the name: the placeholder already is the name.
    readonly property string accessibleDescription: ""

    signal submitted(string term)

    implicitHeight: Theme.controlHeight
    implicitWidth: 320

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        color: field.activeFocus ? Theme.background : bgHover.hovered ? Theme.surfaceAlt : Theme.hover
        border.width: field.activeFocus ? Theme.focusRing : 1
        border.color: field.activeFocus ? Theme.focus : Theme.border

        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        HoverHandler { id: bgHover; cursorShape: Qt.IBeamCursor }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.spacingMD
            anchors.rightMargin: Theme.spacingSM
            spacing: Theme.spacingSM

            Icon {
                name: "search"
                color: field.activeFocus ? Theme.text : Theme.textFaint
                size: 16
            }

            TextField {
                id: field
                Layout.fillWidth: true
                Layout.fillHeight: true
                placeholderText: root.placeholder
                Accessible.name: root.accessibleName
                Accessible.searchEdit: true
                AccessibleDescription { target: field; text: root.accessibleDescription }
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
                toolTip: accessibleName
                onClicked: {
                    field.text = ""
                    field.forceActiveFocus()
                }
            }
        }
    }
}
