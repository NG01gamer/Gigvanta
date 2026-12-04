import QtQuick
import MicroWork

// A MouseArea for text and avatars that act as links: pointer cursor,
// keyboard focus with the 2px ring, Return / Enter / Space to activate.
// Use `activated` rather than `clicked`, which only fires for the mouse.
//   Text { text: name; font.underline: link.containsMouse
//          LinkArea { id: link; anchors.fill: parent; accessibleName: name; onActivated: ... } }
MouseArea {
    id: root

    property string accessibleName: ""
    property real focusRadius: Theme.radiusXS
    // Extra room on the sides of the focus ring, so it doesn't touch the
    // first and last letter of a text link (0 for an avatar or a padded row).
    property real focusPadding: Theme.spacingXS

    signal activated()

    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    activeFocusOnTab: enabled
    Accessible.role: Accessible.Link
    Accessible.name: accessibleName
    Accessible.onPressAction: root.activated()
    Keys.onReturnPressed: root.activated()
    Keys.onEnterPressed: root.activated()
    Keys.onSpacePressed: root.activated()
    onClicked: root.activated()

    FocusRing { target: root; targetRadius: root.focusRadius; horizontalPadding: root.focusPadding }
}
