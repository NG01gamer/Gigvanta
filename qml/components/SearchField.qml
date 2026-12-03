import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string text: ""
    property string placeholder: "Search opportunities…"

    signal submitted(string term)

    implicitHeight: 40
    implicitWidth: 320

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusMD
        color: Theme.surface
        border.width: 1
        border.color: field.activeFocus ? Theme.accent : Theme.border

        Behavior on border.color { ColorAnimation { duration: Theme.animFast } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.spacingMD
            anchors.rightMargin: Theme.spacingSM
            spacing: Theme.spacingSM

            Text {
                textFormat: Text.PlainText
                text: "⌕"
                color: Theme.textMuted
                font.pixelSize: Theme.fontLG
                font.family: Qt.application.font.family
                Layout.preferredWidth: 20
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
                font.family: Qt.application.font.family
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
                glyph: "✕"
                diameter: 28
                glyphColor: Theme.textMuted
                onClicked: {
                    field.text = ""
                    field.forceActiveFocus()
                }
            }
        }
    }
}
