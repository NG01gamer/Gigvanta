import QtQuick
import MicroWork

// The MicroWork mark drawn flat: a solid accent square with a 20% radius and
// a white "M" stroke. (The app icon files keep their own artwork.)
Image {
    property int size: 32

    width: size
    height: size
    sourceSize: Qt.size(size * 2, size * 2)
    smooth: true
    source: "data:image/svg+xml;base64," + Qt.btoa(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">'
        + '<rect x="16" y="16" width="480" height="480" rx="96" fill="#7955F5"/>'
        + '<polyline points="146,352 146,168 256,284 366,168 366,352" fill="none" '
        + 'stroke="#FFFFFF" stroke-width="58" stroke-linecap="round" stroke-linejoin="round"/>'
        + '</svg>')
    Accessible.role: Accessible.Graphic
    Accessible.name: "MicroWork"
}
