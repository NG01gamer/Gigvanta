import QtQuick
import QtQuick.Window
import MicroWork

// The Gigvanta mark: a small chevron nested in a larger one ("start small,
// go further"), drawn from the same geometry as assets/icons/make_brand.py.
//   Logo { size: 32 }                  ink tile with lime chevrons (app icon)
//   Logo { size: 20; tile: false }     chevrons alone, in `color`
// `size` is the square's edge in px either way.
Image {
    id: root

    property int size: 32
    property bool tile: true
    // Chevron colour without the tile: lime on dark, olive on light.
    property color color: Theme.accentText

    // Shared with make_brand.py: 512 grid, chevrons centred.
    readonly property string chevrons: "M136 170 L202 170 L288 256 L202 342 L136 342 L222 256 Z "
                                       + "M186 124 L252 124 L384 256 L252 388 L186 388 L318 256 Z"

    function _hex(v) { return ("0" + Math.round(v * 255).toString(16)).slice(-2); }
    readonly property string _rgb: "#" + _hex(root.color.r) + _hex(root.color.g) + _hex(root.color.b)

    width: size
    height: size
    sourceSize: Qt.size(size * Screen.devicePixelRatio * 2, size * Screen.devicePixelRatio * 2)
    smooth: true
    fillMode: Image.PreserveAspectFit
    source: "data:image/svg+xml;base64," + Qt.btoa(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">'
        + (root.tile ? '<rect x="16" y="16" width="480" height="480" rx="112" fill="#111310"/>'
                       + '<path d="' + root.chevrons + '" fill="#C5F653"/>'
                     : '<path transform="translate(-216.7 -209.4) scale(1.818)" d="' + root.chevrons
                       + '" fill="' + root._rgb + '"/>')
        + '</svg>')
    Accessible.role: Accessible.Graphic
    Accessible.name: "Gigvanta"
}
