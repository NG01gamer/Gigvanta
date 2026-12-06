import QtQuick
import QtQuick.Controls.Basic
import MicroWork

// Square icon-only button: 32x32 (`diameter` sets the size), radiusSM, no
// border, a faint tint on hover (the icon brightens to Theme.text), 16px
// icon in textMuted. `active` (saved, liked) tints the icon
// Theme.accentText. `raised` adds a 1px outline. The counter uses
// Theme.counterFill / counterText.
Item {
    id: root

    property string glyph: ""      // text fallback when there is no icon
    property string icon: ""       // name in Icons.qml
    property bool iconFilled: false
    property bool active: false
    property bool raised: false
    property int diameter: 32
    property int iconSize: Math.max(14, Math.round(diameter / 2))
    property int badgeCount: 0
    // Colour of a 2px ring round the counter, to cut it out of what's behind.
    property color badgeRingColor: "transparent"
    property color glyphColor: active ? Theme.accentText
                             : mouseArea.containsMouse && enabled ? Theme.text : Theme.textMuted
    property string accessibleName: ""
    // Shown on hover or keyboard focus after a moment, for a button with no
    // label of its own.
    property string toolTip: ""
    property alias toolTipItem: tip

    signal clicked()

    implicitWidth: diameter
    implicitHeight: diameter

    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: accessibleName.length > 0 ? accessibleName : icon
    Accessible.onPressAction: _activate()
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root.enabled) root.clicked() }

    FocusRing { target: root; targetRadius: Theme.radiusSM }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        color: {
            if (!root.enabled) return "transparent"
            if (mouseArea.pressed) return Theme.pressed
            if (mouseArea.containsMouse) return Theme.hover
            return "transparent"
        }
        border.width: root.raised ? 1 : 0
        border.color: Theme.border
        opacity: root.enabled ? 1.0 : 0.4

        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }

    Icon {
        anchors.centerIn: parent
        name: root.icon
        color: root.glyphColor
        filled: root.iconFilled
        size: root.iconSize
        opacity: root.enabled ? 1.0 : 0.4
    }

    Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        visible: root.icon.length === 0
        text: root.glyph
        color: root.glyphColor
        font.pixelSize: root.iconSize
        font.family: Theme.fontFamily
    }

    // Unread counter
    Rectangle {
        visible: root.badgeCount > 0
        width: Math.max(16, badgeText.implicitWidth + 8)
        height: 16
        radius: height / 2
        color: Theme.counterFill
        border.width: root.badgeRingColor.a > 0 ? 2 : 0
        border.color: root.badgeRingColor
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: -Theme.spacingXS
        anchors.topMargin: -Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            id: badgeText
            anchors.centerIn: parent
            text: root.badgeCount > 9 ? "9+" : String(root.badgeCount)
            color: Theme.counterText
            font.pixelSize: Theme.fontXS - 1
            font.weight: Font.Bold
            font.family: Theme.fontFamily
        }
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root._activate()
    }

    MwToolTip {
        id: tip
        visible: root.toolTip.length > 0
                 && (mouseArea.containsMouse || (root.activeFocus && App.input.keyboard))
        delay: 600
        text: root.toolTip
    }
}
