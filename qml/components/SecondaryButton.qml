import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Outlined button: 1px Theme.borderStrong, no fill; on hover the outline
// turns Theme.text and a faint tint comes in. `selected` marks one of
// several choices (indicator outline, accentSoft fill, accentText label,
// check icon).
Item {
    id: root

    property string text: ""
    property string icon: ""       // name in Icons.qml
    property bool iconFilled: false
    property bool selected: false
    property bool compact: false
    // What a screen reader calls it; name the target where the label repeats.
    property string accessibleName: text

    signal clicked()

    implicitHeight: compact ? Theme.controlHeightCompact : Theme.controlHeight
    implicitWidth: contentRow.implicitWidth + (compact ? Theme.spacingLG : Theme.spacingXL) * 2

    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: accessibleName
    Accessible.onPressAction: _activate()
    Accessible.checked: selected
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root.enabled) root.clicked() }

    FocusRing { target: root; targetRadius: Theme.radiusSM }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        border.width: 1
        border.color: root.selected ? Theme.indicator
                    : root.enabled && mouseArea.containsMouse ? Theme.text : Theme.borderStrong
        color: {
            if (root.selected) return Theme.accentSoft
            if (!root.enabled) return "transparent"
            if (mouseArea.pressed) return Theme.pressed
            if (mouseArea.containsMouse) return Theme.hover
            return "transparent"
        }
        opacity: root.enabled ? 1.0 : 0.4

        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }

    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: Theme.spacingSM
        opacity: root.enabled ? 1.0 : 0.5

        Icon {
            visible: root.icon.length > 0 || root.selected
            name: root.selected ? "check" : root.icon
            filled: root.iconFilled && !root.selected
            color: root.selected || root.iconFilled ? Theme.accentText : Theme.text
            size: 16
        }
        Text {
            textFormat: Text.PlainText
            text: root.text
            color: root.selected ? Theme.accentText : Theme.text
            font.pixelSize: root.compact ? Theme.fontSM : Theme.fontMD
            font.weight: Font.DemiBold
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
}
