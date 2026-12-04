import QtQuick
import QtQuick.Controls.Basic
import MicroWork

// Light / dark segmented control: two segments (sun, moon) in a hairline
// pill; the current theme's segment is filled surfaceAlt with a Theme.text
// icon, the other is muted.
Item {
    id: root

    // Public API
    property string accessibleName: "Toggle dark mode"
    signal toggled()

    readonly property bool dark: App && App.settings ? App.settings.dark : Theme.dark

    implicitWidth: 60
    implicitHeight: 30
    width: 60
    height: 30

    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: accessibleName
    Accessible.checked: dark
    Keys.onReturnPressed: _set(!dark)
    Keys.onSpacePressed: _set(!dark)

    function _set(d) {
        if (d === root.dark) return;
        if (App && App.settings) {
            App.settings.dark = d;
        } else {
            Theme.dark = d;
        }
        root.toggled();
    }

    FocusRing { target: root; targetRadius: root.height / 2 }

    Rectangle {
        id: track
        anchors.fill: parent
        radius: height / 2
        color: "transparent"
        border.width: 1
        border.color: Theme.border
    }

    Row {
        anchors.fill: parent
        anchors.margins: 2

        Repeater {
            model: [ { icon: "sun", dark: false }, { icon: "moon", dark: true } ]
            delegate: Rectangle {
                required property var modelData
                readonly property bool current: modelData.dark === root.dark
                width: (root.width - 4) / 2
                height: root.height - 4
                radius: height / 2
                color: current ? Theme.surfaceAlt : (segHover.hovered ? Theme.hover : "transparent")
                Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                Icon {
                    anchors.centerIn: parent
                    name: modelData.icon
                    size: 14
                    color: parent.current ? Theme.text : Theme.textMuted
                }
                HoverHandler { id: segHover; cursorShape: Qt.PointingHandCursor }
                MwToolTip {
                    visible: segHover.hovered
                    delay: 600
                    text: modelData.dark ? "Dark theme" : "Light theme"
                }
                TapHandler { onTapped: root._set(modelData.dark) }
            }
        }
    }
}
