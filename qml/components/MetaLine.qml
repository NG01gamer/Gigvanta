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
    // Stamps led into the line (JobCard puts them here when the title wraps),
    // so the metadata flows on after them rather than beside them.
    property bool demo: false
    property bool closed: false
    property color color: Theme.textMuted
    property int fontSize: Theme.fontSM
    // Set where the line has a fixed width: a part longer than that is cut
    // short with "…" instead of running past the edge (a part can't wrap).
    property real maximumPartWidth: 0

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

    DemoRibbon { visible: root.demo }
    Badge {
        visible: root.closed
        text: "Closed"
        color: Theme.danger
    }

    Repeater {
        id: rep
        model: root._items
        // Each part knows the one after it, so its separator can tell
        // whether that part wrapped onto the next line.
        onItemAdded: function (index, item) {
            const prev = rep.itemAt(index - 1);
            if (prev) prev.nextPart = item;
            item.nextPart = rep.itemAt(index + 1);
        }
        // The separator trails each part, so a wrapped line never starts
        // with a dot; it turns transparent (keeping its width, so the flow
        // doesn't shift) when the next part starts a new line.
        delegate: Row {
            id: part
            required property var modelData
            required property int index
            property Item nextPart: null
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
                width: root.maximumPartWidth > 0 ? Math.min(implicitWidth, root.maximumPartWidth) : implicitWidth
                elide: Text.ElideRight
                text: part.modelData.text
                color: root.color
                font.pixelSize: root.fontSize
                font.family: Theme.fontFamily
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                visible: !part.last
                opacity: part.nextPart && part.nextPart.y !== part.y ? 0 : 1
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
