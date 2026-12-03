import QtQuick
import QtQuick.Layouts
import MicroWork

// A line of muted metadata separated by thin " · " dividers, each part
// optionally led by a 14px Lucide icon:
//   MetaLine { parts: [{ icon: "map-pin", text: "Praha 7" }, { text: "A few hours" }] }
// Plain strings work too. Wraps onto a second line when narrow.
Flow {
    id: root

    property var parts: []
    property color color: Theme.textMuted
    property int fontSize: Theme.fontSM

    spacing: 4

    readonly property var _items: {
        const out = [];
        for (let i = 0; i < root.parts.length; ++i) {
            const p = root.parts[i];
            if (!p) continue;
            const o = typeof p === "string" ? { text: p, icon: "" } : { text: p.text || "", icon: p.icon || "" };
            if (o.text.length > 0) out.push(o);
        }
        return out;
    }

    Repeater {
        model: root._items
        // The separator trails each part, so a wrapped line never starts
        // with a dot.
        delegate: Row {
            id: part
            required property var modelData
            required property int index
            readonly property bool last: index === root._items.length - 1
            spacing: 4
            height: Math.max(16, t.implicitHeight)

            Icon {
                visible: part.modelData.icon.length > 0
                name: part.modelData.icon
                color: root.color
                size: 14
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                id: t
                textFormat: Text.PlainText
                text: part.modelData.text
                color: root.color
                font.pixelSize: root.fontSize
                font.family: Theme.fontFamily
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                visible: !part.last
                textFormat: Text.PlainText
                text: "·"
                color: Theme.textFaint
                font.pixelSize: root.fontSize
                font.family: Theme.fontFamily
                anchors.verticalCenter: parent.verticalCenter
                width: implicitWidth + 8
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }
}
