import QtQuick
import QtQuick.Layouts
import MicroWork

// A line of muted metadata separated by thin " · " dividers, each part
// optionally led by a 14px Lucide icon:
//   MetaLine { parts: [{ icon: "map-pin", text: "Praha 7" }, { text: "A few hours" }] }
// Plain strings work too. Wraps onto a second line when narrow. A part
// longer than the whole line is cut short with "…" (or wrapped, with
// wrapParts), so it never runs past the line's edge.
Flow {
    id: root

    property var parts: []
    // Stamps led into the line (JobCard puts them here when the title wraps),
    // so the metadata flows on after them rather than beside them.
    property bool demo: false
    property bool closed: false
    property color color: Theme.textMuted
    property int fontSize: Theme.fontSM
    // Where the whole text must stay readable (a job's address on its own
    // page), a part too long for the line wraps instead of being cut short.
    property bool wrapParts: false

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

            // On a wrapped part the icon stays by its first line and the
            // separator follows its last.
            readonly property real _lineHeight: t.lineCount > 1 ? t.implicitHeight / t.lineCount : height

            Icon {
                id: icon
                visible: part.modelData.icon.length > 0
                name: part.modelData.icon
                color: root.color
                size: 14
                y: (part._lineHeight - height) / 2
            }
            Text {
                id: t
                textFormat: Text.PlainText
                // Never wider than a line of its own leaves once the icon and
                // separator are placed. When nothing sets the line's width it
                // follows its parts, so then this cuts nothing. Not cut below
                // 60 px: on Qt 6.4 a profile header first laid out at no width
                // kept the height of parts cut to nothing, leaving its line
                // drawn over the figures below.
                width: Math.min(implicitWidth, Math.max(60, root.width - (icon.visible ? icon.width + part.spacing : 0)
                                                                    - (sep.visible ? sep.width + part.spacing : 0)))
                elide: root.wrapParts ? Text.ElideNone : Text.ElideRight
                wrapMode: root.wrapParts ? Text.WrapAtWordBoundaryOrAnywhere : Text.NoWrap
                text: part.modelData.text
                color: root.color
                font.pixelSize: root.fontSize
                font.family: Theme.fontFamily
                y: (part.height - height) / 2
            }
            Text {
                id: sep
                visible: !part.last
                opacity: part.nextPart && part.nextPart.y !== part.y ? 0 : 1
                textFormat: Text.PlainText
                text: "·"
                color: Theme.textFaint
                font.pixelSize: root.fontSize
                font.family: Theme.fontFamily
                y: part.height - (part._lineHeight + height) / 2
                width: implicitWidth + 8
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }
}
