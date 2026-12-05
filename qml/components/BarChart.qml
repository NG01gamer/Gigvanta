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

    // Values are written centred over their bars but kept inside the chart.
    // Where neighbouring values would touch (large amounts, a narrow chart),
    // the highlighted bar's value is written and the others only where they
    // still fit, rather than as overlapping text. Measured in the bold
    // weight, the wider one.
    FontMetrics {
        id: valueMetrics
        font.pixelSize: Theme.fontXS
        font.family: Theme.headingFamily
        font.weight: Font.Bold
    }
    readonly property var _valueWidths: values.map(function (v) {
        return v > 0 ? Math.ceil(valueMetrics.advanceWidth(root.formatValue(v))) : 0;
    })
    function _valueLeft(i) {
        const w = _valueWidths[i] || 0;
        const centre = i * (_slot + Theme.spacingSM) + _slot / 2;
        return Math.max(0, Math.min(width - w, centre - w / 2));
    }
    readonly property var _valueShown: {
        const n = _valueWidths.length;
        const shown = [];
        for (let i = 0; i < n; ++i) shown.push(false);
        // The highlighted bar first, then the tallest (they give the scale).
        const order = [];
        for (let i = 0; i < n; ++i) order.push(i);
        order.sort(function (a, b) {
            if ((a === highlightIndex) !== (b === highlightIndex)) return a === highlightIndex ? -1 : 1;
            return (values[b] - values[a]) || (b - a);
        });
        const taken = [];
        for (const i of order) {
            if (_valueWidths[i] <= 0) continue;
            const left = _valueLeft(i), right = left + _valueWidths[i];
            if (taken.some(function (t) { return left < t[1] + Theme.spacingXS && right + Theme.spacingXS > t[0]; }))
                continue;
            taken.push([left, right]);
            shown[i] = true;
        }
        return shown;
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
                    // In the bar's own coordinates; see _valueLeft().
                    x: root._valueLeft(barItem.index) - barItem.x
                    anchors.bottom: bar.top
                    anchors.bottomMargin: Theme.spacingXS
                    objectName: "barValueLabel"
                    text: root.formatValue(barItem._value)
                    color: barItem._current ? Theme.text : Theme.textMuted
                    font.pixelSize: Theme.fontXS
                    font.weight: barItem._current ? Font.Bold : Font.Medium
                    font.family: Theme.headingFamily
                    visible: root._valueShown[barItem.index] === true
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
