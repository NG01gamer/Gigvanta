import QtQuick
import QtQuick.Controls.Basic
import MicroWork

Item {
    id: root

    // Public API
    property string accessibleName: "Toggle dark mode"
    signal toggled()

    readonly property bool dark: App && App.settings ? App.settings.dark : Theme.dark

    implicitWidth: 48
    implicitHeight: 26
    width: 48
    height: 26

    Rectangle {
        id: track
        anchors.fill: parent
        radius: 13
        color: root.dark ? Theme.surfaceAlt : Theme.accentSoft
        border.width: 1
        border.color: Theme.border

        Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutCubic } }
    }

    // Sun on the left, moon on the right — muted when the knob is not over them
    Text {
        textFormat: Text.PlainText
        anchors.verticalCenter: parent.verticalCenter
        x: 6
        text: "☀"
        font.family: Qt.application.font.family
        font.pixelSize: Theme.fontSM
        color: root.dark ? Theme.textMuted : Theme.accent
        Behavior on color { ColorAnimation { duration: 150 } }
    }
    Text {
        textFormat: Text.PlainText
        anchors.verticalCenter: parent.verticalCenter
        x: parent.width - width - 6
        text: "☾"
        font.family: Qt.application.font.family
        font.pixelSize: Theme.fontSM
        color: root.dark ? Theme.accent : Theme.textMuted
        Behavior on color { ColorAnimation { duration: 150 } }
    }

    Rectangle {
        id: knob
        width: 22
        height: 22
        radius: 11
        y: 2
        x: root.dark ? 24 : 2
        color: Theme.surface
        border.width: 1
        border.color: Theme.border
        antialiasing: true

        Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: root.dark ? "☾" : "☀"
            font.family: Qt.application.font.family
            font.pixelSize: Theme.fontSM
            color: Theme.text
        }

        Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        Behavior on color { ColorAnimation { duration: 150 } }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            if (App && App.settings) {
                App.settings.dark = !App.settings.dark;
            } else {
                Theme.dark = !Theme.dark;
            }
            root.toggled();
        }
    }
}
