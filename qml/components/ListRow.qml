import QtQuick
import QtQuick.Layouts
import MicroWork

// A plain list row on the page background: content in a RowLayout, a
// hairline below, and, when `clickable`, a rounded hover tint a little wider
// than the text column, keyboard focus with the 2px ring, and Return /
// Enter / Space to activate. `selected` keeps an accentSoft tint on (the open
// conversation). `showChevron` adds a forward chevron at the right edge that
// slides in on hover (leave room for it: rightPadding >= 24).
// Rows fade and rise into place while their page has just opened
// (Theme.entering()); rows rebuilt later by a model refresh just appear.
//   ListRow { clickable: true; onClicked: ...; Avatar {} ColumnLayout {} }
Item {
    id: root

    property bool clickable: false
    property bool selected: false
    property bool showDivider: true
    property bool showChevron: false
    property bool animateIn: true
    property int topPadding: 16
    property int bottomPadding: 16
    property int leftPadding: 0
    property int rightPadding: 0
    // How far the hover tint reaches past the content on each side.
    property int tintOutset: Theme.spacingMD
    property string accessibleName: ""
    property alias rowSpacing: rowBody.spacing
    default property alias content: rowBody.data

    readonly property bool hovered: rowHover.hovered && root.clickable

    signal clicked()

    Layout.fillWidth: true
    implicitHeight: rowBody.implicitHeight + topPadding + bottomPadding + (showDivider ? 1 : 0)

    activeFocusOnTab: clickable
    Accessible.role: clickable ? Accessible.Button : Accessible.ListItem
    Accessible.name: accessibleName
    Accessible.onPressAction: if (root.clickable) root.clicked()
    Keys.onReturnPressed: if (root.clickable) root.clicked()
    Keys.onEnterPressed: if (root.clickable) root.clicked()
    Keys.onSpacePressed: if (root.clickable) root.clicked()

    // Entrance: fade and rise, only while the page has just opened
    // (Theme.entering()); rows rebuilt by a model refresh simply appear.
    transform: Translate { id: rise }
    Component.onCompleted: if (animateIn && Theme.entering()) { opacity = 0; rise.y = Theme.motionOffset; enter.start(); }
    ParallelAnimation {
        id: enter
        NumberAnimation { target: root; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
        NumberAnimation { target: rise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
    }

    Rectangle {
        id: tint
        anchors.fill: parent
        anchors.leftMargin: -root.tintOutset
        anchors.rightMargin: -root.tintOutset
        anchors.topMargin: 2
        anchors.bottomMargin: root.showDivider ? 3 : 2
        radius: Theme.radiusSM
        color: root.selected ? Theme.accentSoft : root.hovered ? Theme.hover : "transparent"
        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }
    // Around the hover tint, which reaches past the text, so the ring
    // doesn't run along the first letter.
    FocusRing { target: tint; show: root.activeFocus; targetRadius: Theme.radiusSM }
    HoverHandler { id: rowHover; cursorShape: root.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor }
    TapHandler { enabled: root.clickable; onTapped: root.clicked() }

    RowLayout {
        id: rowBody
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: root.topPadding
        anchors.leftMargin: root.leftPadding
        anchors.rightMargin: root.rightPadding
        spacing: Theme.spacingLG
    }

    Icon {
        visible: root.showChevron
        name: "chevron-right"
        size: 16
        color: Theme.accentText
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        opacity: root.hovered || root.activeFocus ? 1 : 0
        transform: Translate { x: root.hovered || root.activeFocus ? 0 : -Theme.motionOffset / 2
            Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } } }
        Behavior on opacity { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }

    Divider {
        visible: root.showDivider
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
    }
}
