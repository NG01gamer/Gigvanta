import QtQuick
import MicroWork

// Busy indicator: a 2px three-quarter ring turning once a second, in
// `color` (Theme.indicator by default; pass Theme.textOnAccent on lime).
// With Theme.reduceMotion it stands still.
Item {
    id: root

    property int size: 20
    property color color: Theme.indicator
    property bool running: visible

    implicitWidth: size
    implicitHeight: size

    Accessible.role: Accessible.Animation
    Accessible.name: "Loading"

    Canvas {
        id: ring
        anchors.fill: parent
        antialiasing: true
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            const r = Math.min(width, height) / 2 - 1.5;
            ctx.lineWidth = 2;
            ctx.lineCap = "round";
            ctx.strokeStyle = Qt.rgba(root.color.r, root.color.g, root.color.b, 0.25);
            ctx.beginPath();
            ctx.arc(width / 2, height / 2, r, 0, Math.PI * 2);
            ctx.stroke();
            ctx.strokeStyle = root.color;
            ctx.beginPath();
            ctx.arc(width / 2, height / 2, r, -Math.PI / 2, Math.PI * 0.25);
            ctx.stroke();
        }
        Connections {
            target: root
            function onColorChanged() { ring.requestPaint(); }
        }

        RotationAnimator on rotation {
            from: 0
            to: 360
            duration: Theme.spinPeriod
            loops: Animation.Infinite
            running: root.running && !Theme.reduceMotion
        }
    }
}
