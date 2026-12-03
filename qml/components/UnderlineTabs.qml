import QtQuick
import QtQuick.Layouts
import MicroWork

// Plain text tabs, the current one in accentText weight 600 with a 2px
// accent underline; an optional faint count after each label. Wraps onto
// a second line when narrow. Put a Divider under it.
//   UnderlineTabs { model: [{ label: "All", value: "" }, { label: "Reviews", value: 2, count: 4 }]
//                   current: root.filter; onSelected: function(value) { root.filter = value } }
Flow {
    id: root

    property var model: []
    property var current
    signal selected(var value)

    spacing: Theme.spacingXL
    Accessible.role: Accessible.PageTabList

    Repeater {
        model: root.model
        delegate: Item {
            id: tab
            required property var modelData
            readonly property bool isCurrent: root.current === modelData.value
            readonly property bool hasCount: modelData.count !== undefined

            implicitWidth: label.implicitWidth
            implicitHeight: Theme.controlHeight
            width: implicitWidth
            height: implicitHeight

            activeFocusOnTab: true
            Accessible.role: Accessible.PageTab
            Accessible.name: modelData.label + (hasCount ? ", " + modelData.count : "")
            Accessible.selected: isCurrent
            Accessible.onPressAction: select()
            Keys.onReturnPressed: select()
            Keys.onEnterPressed: select()
            Keys.onSpacePressed: select()
            function select() { root.selected(modelData.value) }

            RowLayout {
                id: label
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.spacingSM
                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignBaseline
                    text: tab.modelData.label
                    color: tab.isCurrent ? Theme.accentText
                         : tabMouse.containsMouse ? Theme.text : Theme.textMuted
                    font.pixelSize: Theme.fontMD
                    font.weight: tab.isCurrent ? Font.DemiBold : Font.Medium
                    font.family: Theme.fontFamily
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignBaseline
                    visible: tab.hasCount
                    text: String(tab.modelData.count)
                    color: Theme.textFaint
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                }
            }
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 2
                color: Theme.accent
                visible: tab.isCurrent
            }
            FocusRing { target: tab; radius: Theme.radiusSM }
            MouseArea {
                id: tabMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: tab.select()
            }
        }
    }
}
