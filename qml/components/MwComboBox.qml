import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property string labelText: ""
    property alias model: cb.model
    property alias currentIndex: cb.currentIndex
    property alias currentText: cb.currentText
    property alias textRole: cb.textRole
    property alias valueRole: cb.valueRole
    readonly property alias currentValue: cb.currentValue
    // With a model of objects: the key naming each item's group. The open
    // list then shows the group's name above its first item (a heading that
    // can't be chosen; the arrow keys go past it), and a screen reader
    // hears an item with its group ("Brno, Outside Prague").
    property string sectionRole: ""

    function indexOfValue(value) { return cb.indexOfValue(value) }

    property color fill: Theme.background
    // The combo box itself (what a screen reader reads and focus lands on).
    readonly property Item control: cb

    signal activated(int index)

    implicitHeight: col.implicitHeight
    implicitWidth: 220

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Theme.spacingXS

        Text {
            textFormat: Text.PlainText
            visible: root.labelText.length > 0
            text: root.labelText
            color: Theme.text
            font.pixelSize: Theme.fontSM
            font.weight: Font.Medium
            font.family: Theme.fontFamily
            Layout.fillWidth: true
            Layout.bottomMargin: 2
        }

        ComboBox {
            id: cb
            Layout.fillWidth: true
            implicitHeight: Theme.controlHeight
            font.pixelSize: Theme.fontMD
            font.family: Theme.fontFamily

            onActivated: (idx) => root.activated(idx)
            // Its label and its current value ("Location: Praha 1"). Qt names
            // a combo box by its value only when nothing else names it, and
            // exposes the value nowhere else, so a name of just the label
            // hid the value, also when it changed from the keyboard. The
            // name changing is what a screen reader hears then.
            Accessible.name: root.labelText.length > 0 ? root.labelText + ": " + cb.displayText : cb.displayText

            contentItem: Text {
                textFormat: Text.PlainText
                leftPadding: Theme.spacingMD
                rightPadding: cb.indicator.width + Theme.spacingSM
                text: cb.displayText
                color: Theme.text
                font: cb.font
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }

            background: Rectangle {
                radius: Theme.radiusSM
                color: root.fill
                border.width: cb.activeFocus ? Theme.focusRing : 1
                border.color: cb.activeFocus ? Theme.focus : hoverHandler.hovered || cb.popup.visible ? Theme.text : Theme.borderStrong

                Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }

                HoverHandler { id: hoverHandler }
            }

            indicator: Icon {
                x: cb.width - width - Theme.spacingMD
                y: (cb.height - height) / 2
                name: "chevron-down"
                color: hoverHandler.hovered || cb.popup.visible ? Theme.text : Theme.textMuted
                size: 16
                rotation: cb.popup.visible ? 180 : 0
                Behavior on rotation { NumberAnimation { duration: Theme.animMedium; easing.type: Theme.easing } }
            }

            popup: Popup {
                y: cb.height + 4
                width: cb.width
                implicitHeight: Math.min(contentItem.implicitHeight + Theme.spacingSM * 2, 280)
                padding: Theme.spacingXS
                // With group headings the list first places the chosen item
                // as if they had no height, which left one near the end
                // (Online) just out of sight: place it again once laid out.
                onOpened: if (root.sectionRole.length > 0) Qt.callLater(function() {
                    if (cb.popup.visible) cb.popup.contentItem.positionViewAtIndex(cb.highlightedIndex, ListView.Contain)
                })

                enter: Transition {
                    NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                }
                exit: Transition {
                    NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                }

                background: Rectangle {
                    radius: Theme.radiusMD
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.border
                    Shadow { radius: Theme.radiusMD }
                }

                contentItem: ListView {
                    clip: true
                    implicitHeight: contentHeight
                    model: cb.popup.visible ? cb.delegateModel : null
                    currentIndex: cb.highlightedIndex
                    ScrollIndicator.vertical: ScrollIndicator {}
                    section.property: root.sectionRole
                    section.criteria: ViewSection.FullString
                    section.delegate: Text {
                        required property string section
                        objectName: "comboSection"
                        textFormat: Text.PlainText
                        width: cb.width - Theme.spacingXS * 2
                        // Items without a group ("Any location") get none.
                        height: section.length > 0 ? implicitHeight : 0
                        visible: section.length > 0
                        text: section
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontXS
                        font.weight: Font.DemiBold
                        font.family: Theme.fontFamily
                        elide: Text.ElideRight
                        leftPadding: Theme.spacingSM
                        topPadding: Theme.spacingSM
                        bottomPadding: Theme.spacingXS
                        Accessible.ignored: true
                    }
                }
            }

            delegate: ItemDelegate {
                id: item
                objectName: "comboItem"
                width: cb.width - Theme.spacingXS * 2
                height: 34

                readonly property string label: cb.textAt(index)
                // The item's group (sectionRole) from an object in an array
                // model, or a role of a list model.
                readonly property string group: {
                    if (root.sectionRole.length === 0) return "";
                    const v = typeof modelData === "object" && modelData !== null && modelData[root.sectionRole] !== undefined
                              ? modelData[root.sectionRole] : model[root.sectionRole];
                    return v === undefined || v === null ? "" : String(v);
                }
                Accessible.name: group.length > 0 && group !== label ? label + ", " + group : label

                contentItem: Text {
                    textFormat: Text.PlainText
                    text: item.label
                    color: cb.currentIndex === index ? Theme.accentText : Theme.text
                    font.pixelSize: Theme.fontMD
                    font.weight: cb.currentIndex === index ? Font.Medium : Font.Normal
                    font.family: Theme.fontFamily
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    leftPadding: Theme.spacingSM
                }

                background: Rectangle {
                    radius: Theme.radiusSM - 2
                    color: cb.highlightedIndex === index || hovered ? Theme.hover : "transparent"

                    Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                }
            }
        }
    }
}
