import QtQuick
import QtQuick.Layouts
import MicroWork

// Pay set as a figure: the amount in the heading face (`size`, fontXL by
// default) with the unit small and muted beneath it, right-aligned.
// Give it `display` (a paymentDisplay string such as "1 200 Kč/h") and,
// when known, `paymentType` ("hourly" | "fixed"); the unit then reads
// "Kč/h" or "Kč fixed". `inline: true` puts the unit after the number.
Item {
    id: root

    property string display: ""
    property string paymentType: ""
    property int size: Theme.fontXL
    property bool inline: false
    property int alignment: Qt.AlignRight

    // "1 200 Kč/h" -> ["1 200", "Kč/h"]
    readonly property var _parts: {
        const m = /^(.*?)\s*(Kč.*)$/.exec(String(display).trim());
        return m ? [m[1], m[2]] : [String(display), ""];
    }
    readonly property string amountText: _parts[0]
    readonly property string unitText: {
        const u = _parts[1];
        if (paymentType === "fixed" || (paymentType === "" && u === "Kč")) return u.length ? "Kč fixed" : "";
        return u;
    }

    implicitWidth: inline ? amount.implicitWidth + 4 + unit.implicitWidth
                          : Math.max(amount.implicitWidth, unit.implicitWidth)
    implicitHeight: inline ? amount.implicitHeight : amount.implicitHeight + unit.implicitHeight
    visible: display.length > 0

    Accessible.role: Accessible.StaticText
    Accessible.name: amountText + " " + unitText

    Text {
        id: amount
        textFormat: Text.PlainText
        text: root.amountText
        color: Theme.text
        font.family: Theme.headingFamily
        font.pixelSize: root.size
        font.weight: Font.DemiBold
        font.letterSpacing: Theme.tracking(root.size)
        x: root.inline ? 0
           : root.alignment === Qt.AlignLeft ? 0 : root.width - width
    }
    Text {
        id: unit
        textFormat: Text.PlainText
        text: root.unitText
        color: Theme.textMuted
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontXS
        x: root.inline ? amount.width + 4
           : root.alignment === Qt.AlignLeft ? 0 : root.width - width
        y: root.inline ? amount.y + amount.baselineOffset - baselineOffset : amount.height - 2
    }
}
