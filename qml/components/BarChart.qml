import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property var values: []
    property var labels: []
    property color barColor: Theme.accent
    property int chartHeight: 140

    implicitHeight: chartHeight + Theme.spacingXL
    implicitWidth: Math.max(120, values.length * 32)

    readonly property real _maxValue: {
        var m = 0;
        for (var i = 0; i < values.length; ++i) if (values[i] > m) m = values[i];
        return m > 0 ? m : 1;
    }

    Row {
        id: barsRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: root.chartHeight
        spacing: Theme.spacingSM

        Repeater {
            model: root.values.length

            delegate: Item {
                id: barItem
                required property int index
                width: (barsRow.width - (root.values.length - 1) * Theme.spacingSM) / Math.max(1, root.values.length)
                height: barsRow.height

                readonly property real _value: root.values[index] !== undefined ? root.values[index] : 0
                // Room above the tallest bar for its value.
                readonly property real _avail: height - Theme.spacingLG - Theme.spacingSM

                // Each day's count, shown above its bar (empty days show none).
                Text {
                    textFormat: Text.PlainText
                    id: valueLabel
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: bar.top
                    anchors.bottomMargin: Theme.spacingXS
                    text: Math.round(barItem._value)
                    color: Theme.text
                    font.pixelSize: Theme.fontXS
                    font.bold: true
                    font.family: Theme.fontFamily
                    visible: barItem._value > 0
                }

                Rectangle {
                    id: bar
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    width: parent.width * 0.7
                    height: (barItem._value / root._maxValue) * barItem._avail
                    radius: Theme.radiusSM
                    color: root.barColor
                    opacity: hover.hovered ? 1.0 : 0.85

                    Behavior on height {
                        NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                    }
                    Behavior on opacity {
                        NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                    }

                    HoverHandler { id: hover }
                }
            }
        }
    }

    Row {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: barsRow.bottom
        anchors.topMargin: Theme.spacingXS
        spacing: Theme.spacingSM

        Repeater {
            model: root.values.length
            delegate: Item {
                required property int index
                width: (barsRow.width - (root.values.length - 1) * Theme.spacingSM) / Math.max(1, root.values.length)
                height: label.implicitHeight

                Text {
                    textFormat: Text.PlainText
                    id: label
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.labels[index] !== undefined ? root.labels[index] : ""
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontXS
                    font.family: Theme.fontFamily
                    elide: Text.ElideRight
                }
            }
        }
    }
}
