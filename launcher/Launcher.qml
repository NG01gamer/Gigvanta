import QtQuick

// Small splash shown while the launcher checks for and installs updates.
Window {
    id: win
    width: 420
    height: 260
    visible: true
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.Window
    title: "Gigvanta"

    Rectangle {
        anchors.fill: parent
        radius: 16
        color: "#111310"
        border.color: "#2F342D"
        border.width: 1

        Column {
            anchors.centerIn: parent
            width: parent.width - 64
            spacing: 14

            Image {
                anchors.horizontalCenter: parent.horizontalCenter
                source: "qrc:/icons/gigvanta.svg"
                sourceSize: Qt.size(128, 128)
                width: 64
                height: 64
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "Gigvanta"
                color: "#F5F5EF"
                font.pixelSize: 22
                font.bold: true
            }
            Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: updater.status
                color: "#D9DCD2"
                font.pixelSize: 14
                elide: Text.ElideRight
            }

            // Determinate bar while downloading, a sliding segment otherwise.
            Rectangle {
                id: track
                width: parent.width
                height: 6
                radius: 3
                color: "#292D27"
                clip: true
                Rectangle {
                    height: parent.height
                    radius: 3
                    color: "#C5F653"
                    width: updater.progress >= 0 ? track.width * updater.progress : track.width * 0.3
                    x: updater.progress >= 0 ? 0 : track.slideX
                    Behavior on width { NumberAnimation { duration: 120 } }
                }
                property real slideX: 0
                NumberAnimation on slideX {
                    from: -track.width * 0.3
                    to: track.width
                    duration: 1100
                    loops: Animation.Infinite
                    running: updater.progress < 0
                }
            }

            Item {
                width: parent.width
                height: 20
                Text {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: updater.detail || ("Version " + updater.currentVersion)
                    color: "#A3A89C"
                    font.pixelSize: 12
                    elide: Text.ElideRight
                    width: parent.width - (skipLink.visible ? skipLink.width + 12 : 0)
                }
                Text {
                    id: skipLink
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    visible: updater.canSkip
                    text: "Skip for now"
                    color: "#C5F653"
                    font.pixelSize: 12
                    font.underline: skipHover.hovered
                    HoverHandler { id: skipHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: updater.skip() }
                }
            }
        }

        // Frameless window: let people drag it.
        DragHandler { onActiveChanged: if (active) win.startSystemMove() }
    }
}
