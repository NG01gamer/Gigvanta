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
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
            Layout.fillWidth: true
        }

        ComboBox {
            id: cb
            Layout.fillWidth: true
            implicitHeight: 40
            font.pixelSize: Theme.fontMD
            font.family: Qt.application.font.family

            onActivated: (idx) => root.activated(idx)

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
                radius: Theme.radiusMD
                color: Theme.surface
                border.width: 1
                border.color: cb.activeFocus ? Theme.accent : (hoverHandler.hovered ? Qt.darker(Theme.border, 1.1) : Theme.border)

                Behavior on border.color { ColorAnimation { duration: Theme.animFast } }

                HoverHandler { id: hoverHandler }
            }

            indicator: Text {
                textFormat: Text.PlainText
                x: cb.width - width - Theme.spacingMD
                y: (cb.height - height) / 2
                text: "▾"
                color: Theme.textMuted
                font.pixelSize: Theme.fontMD
                font.family: Qt.application.font.family
            }

            popup: Popup {
                y: cb.height + 4
                width: cb.width
                implicitHeight: Math.min(contentItem.implicitHeight + Theme.spacingSM * 2, 280)
                padding: Theme.spacingXS

                background: Rectangle {
                    radius: Theme.radiusMD
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.border
                }

                contentItem: ListView {
                    clip: true
                    implicitHeight: contentHeight
                    model: cb.popup.visible ? cb.delegateModel : null
                    currentIndex: cb.highlightedIndex
                    ScrollIndicator.vertical: ScrollIndicator {}
                }
            }

            delegate: ItemDelegate {
                width: cb.width
                height: 36

                contentItem: Text {
                    textFormat: Text.PlainText
                    text: cb.textRole
                          ? (Array.isArray(cb.model) ? modelData[cb.textRole] : model[cb.textRole])
                          : (Array.isArray(cb.model) ? modelData : (model.modelData !== undefined ? model.modelData : model))
                    color: Theme.text
                    font.pixelSize: Theme.fontMD
                    font.family: Qt.application.font.family
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    leftPadding: Theme.spacingSM
                }

                background: Rectangle {
                    radius: Theme.radiusSM
                    color: cb.highlightedIndex === index ? Theme.accentSoft
                           : (hovered ? Theme.surfaceAlt : "transparent")

                    Behavior on color { ColorAnimation { duration: Theme.animFast } }
                }
            }
        }
    }
}
