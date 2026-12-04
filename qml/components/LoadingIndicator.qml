import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Small busy spinner (Spinner, Theme.indicator) with an optional muted
// caption beside it.
Item {
    id: root

    property string text: ""

    implicitWidth: row.implicitWidth + Theme.spacingLG * 2
    implicitHeight: row.implicitHeight + Theme.spacingLG * 2

    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: Theme.spacingSM

        Spinner {
            id: busy
            running: root.visible
            size: 20
        }

        Text {
            textFormat: Text.PlainText
            id: label
            visible: root.text.length > 0
            text: root.text
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
        }
    }
}
