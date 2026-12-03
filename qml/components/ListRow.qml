import QtQuick
import QtQuick.Layouts
import MicroWork

// A plain list row on the page background: content in a RowLayout, a
// hairline below, and, when `clickable`, a hover tint a little wider than
// the text column, keyboard focus with the 2px ring, and Return / Enter /
// Space to activate. `selected` keeps the tint on (the open conversation).
//   ListRow { clickable: true; onClicked: ...; Avatar {} ColumnLayout {} }
Item {
    id: root

    property bool clickable: false
    property bool selected: false
    property bool showDivider: true
    property int topPadding: 14
    property int bottomPadding: 14
    property int leftPadding: 0
    property int rightPadding: 0
    // How far the hover tint reaches past the content on each side.
    property int tintOutset: Theme.spacingSM
    property string accessibleName: ""
    property alias rowSpacing: rowBody.spacing
    default property alias content: rowBody.data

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

    Rectangle {
        anchors.fill: parent
        anchors.leftMargin: -root.tintOutset
        anchors.rightMargin: -root.tintOutset
        anchors.bottomMargin: root.showDivider ? 1 : 0
        color: Theme.surfaceAlt
        visible: root.selected || (rowHover.hovered && root.clickable)
    }
    FocusRing { target: root; radius: Theme.radiusSM }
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
    Divider {
        visible: root.showDivider
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
    }
}
