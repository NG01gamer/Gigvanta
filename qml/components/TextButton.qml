import QtQuick
import QtQuick.Layouts
import MicroWork

// Tertiary action: accent-coloured text, underlined on hover, no box.
// `danger` for Report / Block / Delete links. Optional 16px leading icon
// (`icon`) or trailing icon (`trailingIcon`, e.g. "chevron-down").
Item {
    id: root

    property string text: ""
    property string icon: ""
    property string trailingIcon: ""
    property bool danger: false
    property bool muted: false      // textMuted instead of accentText
    property bool enabled: true
    property int fontSize: Theme.fontMD

    signal clicked()

    readonly property color _color: danger ? Theme.danger : muted ? Theme.textMuted : Theme.accentText

    implicitHeight: Theme.controlHeightCompact
    implicitWidth: contentRow.implicitWidth

    activeFocusOnTab: enabled
    Accessible.role: Accessible.Link
    Accessible.name: text
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root.enabled) root.clicked() }

    FocusRing { target: root; radius: Theme.radiusSM }

    RowLayout {
        id: contentRow
        anchors.verticalCenter: parent.verticalCenter
        // Given less than its natural width, the label is cut short with "…".
        width: Math.min(implicitWidth, root.width)
        spacing: Theme.spacingXS
        opacity: root.enabled ? 1.0 : 0.4

        Icon {
            visible: root.icon.length > 0
            name: root.icon
            color: root._color
            size: 16
        }
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            elide: Text.ElideRight
            text: root.text
            color: root._color
            font.pixelSize: root.fontSize
            font.weight: Font.Medium
            font.family: Theme.fontFamily
            font.underline: mouseArea.containsMouse && root.enabled
        }
        Icon {
            visible: root.trailingIcon.length > 0
            name: root.trailingIcon
            color: root._color
            size: 16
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
