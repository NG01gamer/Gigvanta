import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Solid accent button for the one main action in a view. `destructive`
// swaps the fill for Theme.dangerFill; `compact` makes it 32px tall.
Item {
    id: root

    // Public API
    property string text: ""
    property string icon: ""       // name in Icons.qml
    property bool loading: false
    property bool enabled: true
    property bool compact: false
    property bool destructive: false

    signal clicked()

    readonly property color _fill: destructive ? Theme.dangerFill : Theme.accent
    readonly property color _fillHover: destructive ? Qt.darker(Theme.dangerFill, 1.12) : Theme.accentHover

    implicitHeight: compact ? Theme.controlHeightCompact : Theme.controlHeight
    implicitWidth: contentRow.implicitWidth + (compact ? Theme.spacingMD : Theme.spacingLG) * 2

    activeFocusOnTab: enabled
    Accessible.role: Accessible.Button
    Accessible.name: text
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root.enabled && !root.loading) root.clicked() }

    FocusRing { target: root; radius: Theme.radiusSM }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        color: {
            if (!root.enabled || root.loading) return root._fill
            if (mouseArea.pressed) return Qt.darker(root._fillHover, 1.08)
            if (mouseArea.containsMouse) return root._fillHover
            return root._fill
        }
        opacity: !root.enabled ? 0.4 : root.loading ? 0.7 : 1.0

        Behavior on color { ColorAnimation { duration: Theme.animFast } }
        Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
    }

    // While loading the label stays (callers set a "Signing in…" text) and
    // a small spinner takes the icon's place.
    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: Theme.spacingSM

        BusyIndicator {
            visible: root.loading
            running: root.loading
            implicitWidth: 16
            implicitHeight: 16
            padding: 0
            palette.dark: Theme.textOnAccent
        }
        Icon {
            visible: root.icon.length > 0 && !root.loading
            name: root.icon
            color: Theme.textOnAccent
            size: 16
        }
        Text {
            textFormat: Text.PlainText
            id: label
            text: root.text
            color: Theme.textOnAccent
            font.pixelSize: Theme.fontMD
            font.weight: Font.Medium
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
