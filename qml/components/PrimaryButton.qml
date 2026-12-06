import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Solid lime button with ink text for the one main action in a view.
// `destructive` swaps the fill for Theme.dangerFill (white text);
// `compact` makes it 32px tall. On hover the fill brightens and a trailing
// arrow icon (when `icon` is "arrow-right") nudges forward. Disabled, it
// turns a quiet surfaceAlt with faint text rather than a dimmed lime.
Item {
    id: root

    // Public API
    property string text: ""
    property string icon: ""       // name in Icons.qml
    property bool loading: false
    property bool compact: false
    property bool destructive: false
    // What a screen reader calls it; name the target where the label repeats.
    property string accessibleName: text

    signal clicked()

    readonly property color _fill: destructive ? Theme.dangerFill : Theme.accent
    readonly property color _fillHover: destructive ? Qt.lighter(Theme.dangerFill, 1.1) : Theme.accentHover
    readonly property color _fillPressed: destructive ? Qt.darker(Theme.dangerFill, 1.1) : Theme.accentPressed
    readonly property color _ink: !enabled ? Theme.textFaint : destructive ? Theme.textOnDanger : Theme.textOnAccent
    readonly property bool _live: root.enabled && !root.loading

    implicitHeight: compact ? Theme.controlHeightCompact : Theme.controlHeight
    implicitWidth: Math.max(contentRow.implicitWidth + (compact ? Theme.spacingLG : Theme.spacingXL) * 2,
                            compact ? 64 : 88)

    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: accessibleName
    Accessible.onPressAction: _activate()
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root._live) root.clicked() }

    FocusRing { target: root; targetRadius: Theme.radiusSM }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.radiusSM
        color: {
            if (!root.enabled) return Theme.surfaceAlt
            if (!root._live) return root._fill
            if (mouseArea.pressed) return root._fillPressed
            if (mouseArea.containsMouse) return root._fillHover
            return root._fill
        }
        opacity: root.loading ? 0.85 : 1.0
        border.width: root.destructive || !root.enabled ? 0 : 1
        border.color: root.destructive || !root.enabled ? "transparent" : Theme.accentBorder

        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        Behavior on opacity { NumberAnimation { duration: Theme.animFast } }
    }

    // While loading the label stays (callers set a "Signing in…" text) and
    // a small spinner takes the icon's place.
    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: Theme.spacingSM

        Spinner {
            visible: root.loading
            size: 16
            color: root._ink
        }
        Icon {
            visible: root.icon.length > 0 && root.icon !== "arrow-right" && !root.loading
            name: root.icon
            color: root._ink
            size: 16
        }
        Text {
            textFormat: Text.PlainText
            id: label
            text: root.text
            color: root._ink
            font.pixelSize: root.compact ? Theme.fontSM : Theme.fontMD
            font.weight: Font.DemiBold
            font.family: Theme.fontFamily
        }
        Icon {
            visible: root.icon === "arrow-right"
            name: "arrow-right"
            color: root._ink
            size: 16
            transform: Translate {
                x: mouseArea.containsMouse && root._live ? Math.round(Theme.motionOffset / 3) : 0
                Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            }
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
