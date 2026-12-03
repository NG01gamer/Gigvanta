import QtQuick
import QtQuick.Controls.Basic
import MicroWork

// Light / dark segmented control: two 28x26 segments (sun, moon) in a 4px
// radius outline; the current theme's segment is filled surfaceAlt with an
// accentText icon.
Item {
    id: root

    // Public API
    property string accessibleName: "Toggle dark mode"
    signal toggled()

    readonly property bool dark: App && App.settings ? App.settings.dark : Theme.dark

    implicitWidth: 56
    implicitHeight: 28
    width: 56
    height: 28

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

    FocusRing { target: root; radius: Theme.radiusSM }

    Rectangle {
        id: track
        anchors.fill: parent
        radius: Theme.radiusSM
        color: "transparent"
        border.width: 1
        border.color: Theme.border
    }

    Row {
        anchors.fill: parent
        anchors.margins: 1

        Repeater {
            model: [ { icon: "sun", dark: false }, { icon: "moon", dark: true } ]
            delegate: Rectangle {
                required property var modelData
                readonly property bool current: modelData.dark === root.dark
                width: (root.width - 2) / 2
                height: root.height - 2
                radius: Theme.radiusSM - 1
                color: current ? Theme.surfaceAlt : (segHover.hovered ? Theme.surfaceAlt : "transparent")
                Icon {
                    anchors.centerIn: parent
                    name: modelData.icon
                    size: 14
                    color: parent.current ? Theme.accentText : Theme.textMuted
                }
                HoverHandler { id: segHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root._set(modelData.dark) }
            }
        }
    }
}
