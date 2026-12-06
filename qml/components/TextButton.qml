import QtQuick
import QtQuick.Layouts
import MicroWork

// Tertiary action: accentText (lime on dark, olive on light), underlined on
// hover, no box; a trailing "arrow-right" / "chevron-right" nudges forward.
// `danger` for Report / Block / Delete links. Optional 16px leading icon
// (`icon`) or trailing icon (`trailingIcon`, e.g. "chevron-down").
Item {
    id: root

    property string text: ""
    property string icon: ""
    property string trailingIcon: ""
    property bool danger: false
    property bool muted: false      // textMuted instead of accentText
    property int fontSize: Theme.fontMD
    // What a screen reader calls it. Where the same label repeats on a page
    // (Delete on every job), name what it acts on: "Delete job Dog walking".
    property string accessibleName: text
    // A link opens a page (Back, Create one); everything else is a button.
    property bool link: false

    signal clicked()

    readonly property color _color: danger ? Theme.danger : muted ? Theme.textMuted : Theme.accentText

    implicitHeight: Theme.controlHeightCompact
    implicitWidth: contentRow.implicitWidth

    activeFocusOnTab: true
    Accessible.role: link ? Accessible.Link : Accessible.Button
    Accessible.name: accessibleName
    Accessible.onPressAction: _activate()
    Keys.onReturnPressed: _activate()
    Keys.onEnterPressed: _activate()
    Keys.onSpacePressed: _activate()
    function _activate() { if (root.enabled) root.clicked() }

    // The button is just its label, so the ring keeps a little air on the
    // sides instead of touching the first and last letter.
    FocusRing { target: root; targetRadius: Theme.radiusSM; horizontalPadding: Theme.spacingXS }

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
            font.weight: Font.DemiBold
            font.family: Theme.fontFamily
            font.underline: mouseArea.containsMouse && root.enabled
        }
        Icon {
            visible: root.trailingIcon.length > 0
            name: root.trailingIcon
            color: root._color
            size: 16
            transform: Translate {
                x: mouseArea.containsMouse && root.enabled
                   && (root.trailingIcon === "arrow-right" || root.trailingIcon === "chevron-right")
                   ? Math.round(Theme.motionOffset / 3) : 0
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
