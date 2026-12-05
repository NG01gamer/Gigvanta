import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Plain bar chart: the highlighted bar (the current period, last by default)
// in `barColor` (lime on dark, olive on light: Theme.indicator), the others
// in `restColor`; 3px top corners, a hairline baseline, values above the
// bars and labels below in fontXS. Bars grow in from the baseline.
Item {
    id: root

    property var values: []
    property var labels: []
    property color barColor: Theme.indicator
    property color restColor: Theme.dark ? "#3E443A" : "#CFD0C6"
    property int highlightIndex: values.length - 1
    property int chartHeight: 140
    // How a bar's value is written above it: whole numbers by default; a
    // money chart passes its own format (e.g. "2 000 Kč").
    property var formatValue: function(v) { return String(Math.round(v)); }

    implicitHeight: chartHeight + Theme.spacingXL
    implicitWidth: Math.max(120, values.length * 32)

    readonly property real _maxValue: {
        var m = 0;
        for (var i = 0; i < values.length; ++i) if (values[i] > m) m = values[i];
        return m > 0 ? m : 1;
    }
    readonly property real _slot: (barsRow.width - (values.length - 1) * Theme.spacingSM) / Math.max(1, values.length)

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
                width: root._slot
                height: barsRow.height

                readonly property real _value: root.values[index] !== undefined ? root.values[index] : 0
                // Room above the tallest bar for its value.
                readonly property real _avail: height - Theme.spacingLG - Theme.spacingSM
                readonly property bool _current: index === root.highlightIndex
                property bool _grown: false
                Component.onCompleted: _grown = true

                Text {
                    textFormat: Text.PlainText
                    id: valueLabel
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: bar.top
                    anchors.bottomMargin: Theme.spacingXS
                    objectName: "barValueLabel"
                    text: root.formatValue(barItem._value)
                    color: barItem._current ? Theme.text : Theme.textMuted
                    font.pixelSize: Theme.fontXS
                    font.weight: barItem._current ? Font.Bold : Font.Medium
                    font.family: Theme.headingFamily
                    visible: barItem._value > 0
                }

                Rectangle {
                    id: bar
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    width: Math.min(parent.width * 0.6, 28)
                    height: barItem._grown ? (barItem._value / root._maxValue) * barItem._avail : 0
                    radius: Theme.radiusXS
                    color: barItem._current ? root.barColor : root.restColor
                    opacity: hover.hovered ? 0.85 : 1.0

                    // Square off the bottom corners.
                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: Math.min(parent.height, Theme.radiusXS)
                        color: parent.color
                    }

                    Behavior on height {
                        NumberAnimation { duration: Theme.animMedium; easing.type: Easing.OutCubic }
                    }

                    HoverHandler { id: hover }
                }
            }
        }
    }

    // Baseline
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: barsRow.bottom
        height: 1
        color: Theme.border
    }

    Row {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: barsRow.bottom
        anchors.topMargin: Theme.spacingXS + 1
        spacing: Theme.spacingSM

        Repeater {
            model: root.values.length
            delegate: Item {
                required property int index
                width: root._slot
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
