import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import MicroWork

// A line icon from the bundled Lucide set (see Icons.qml), drawn as SVG at
// `size` px in `color`. `filled` also fills the shape (e.g. a saved star).
Image {
    id: root

    property string name: ""
    property color color: Theme.text
    property int size: 18
    property bool filled: false
    // Lucide draws at 2 on a 24 grid; Gigvanta runs a touch finer.
    property real strokeWidth: 1.75

    function _hex(v) { return ("0" + Math.round(v * 255).toString(16)).slice(-2); }
    readonly property string _rgb: "#" + _hex(root.color.r) + _hex(root.color.g) + _hex(root.color.b)
    readonly property string _shape: Icons.shapes[root.name] || ""

    visible: _shape.length > 0
    width: size
    height: size
    // The image is rendered at size * devicePixelRatio for a sharp result, and
    // an Image's implicit size is that of its pixels, so a RowLayout or
    // ColumnLayout (which sizes items from their implicit size) drew icons
    // twice as big at 200% display scaling. Tell layouts the logical size.
    Layout.preferredWidth: size
    Layout.preferredHeight: size
    fillMode: Image.PreserveAspectFit
    smooth: true
    sourceSize: Qt.size(size * Screen.devicePixelRatio, size * Screen.devicePixelRatio)
    source: _shape.length === 0 ? "" : "data:image/svg+xml;base64," + Qt.btoa(
        '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" '
        + 'fill="' + (root.filled ? root._rgb : "none") + '" stroke="' + root._rgb + '" '
        + 'stroke-opacity="' + root.color.a + '" fill-opacity="' + root.color.a + '" '
        + 'stroke-width="' + root.strokeWidth + '" stroke-linecap="round" stroke-linejoin="round">'
        + root._shape + '</svg>')
}
