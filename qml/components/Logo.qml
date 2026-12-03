import QtQuick
import MicroWork

Image {
    property int size: 32

    width: size
    height: size
    source: "qrc:/icons/microwork.svg"
    sourceSize: Qt.size(size * 2, size * 2)
    smooth: true
    mipmap: true
}
