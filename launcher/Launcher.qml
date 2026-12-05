import QtQuick

// Small splash shown while the launcher checks for and installs updates.
// Dark brand surface with the Gigvanta lockup (chevron mark, "gigvanta." in
// Space Grotesk Bold with a lime period, the slogan in Inter). Colours are the
// dark-theme tokens of qml/themes/Theme.qml; fonts are the bundled OFL fonts
// (registered in launcher/main.cpp). Motion follows the app's rules: short
// transitions, one busy ring as the only loop, and nothing moves when the
// person turned on Reduce motion (`reduceMotion`, read from the settings).
Window {
    id: win
    width: 440
    height: 268
    visible: true
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.Window
    title: "Gigvanta"

    // Closing the splash (Alt+F4, the taskbar's Close window) must not leave
    // the person with nothing: Gigvanta opens now instead of after the message
    // or the download.
    onClosing: updater.openNow()

    // Theme tokens (dark).
    readonly property color cBackground: "#111310"
    readonly property color cSurface: "#292D27"
    readonly property color cBorder: "#2E332C"
    readonly property color cText: "#F2F3EC"
    readonly property color cMuted: "#ABB1A4"
    readonly property color cFaint: "#9DA396"
    readonly property color cAccent: "#C5F653"
    readonly property string heading: headingFamily
    readonly property string body: bodyFamily
    readonly property bool still: reduceMotion

    readonly property string chevrons: "M136 170 L202 170 L288 256 L202 342 L136 342 L222 256 Z "
                                       + "M186 124 L252 124 L384 256 L252 388 L186 388 L318 256 Z"

    Rectangle {
        anchors.fill: parent
        radius: 16
        color: win.cBackground
        border.color: win.cBorder
        border.width: 1

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 40
            anchors.rightMargin: 40
            anchors.verticalCenter: parent.verticalCenter
            spacing: 0

            // Lockup: mark aligned to the word, slogan under the word.
            Row {
                spacing: 12
                Image {
                    y: wordText.y + (wordText.height - height) / 2 + 1
                    width: 30
                    height: 30
                    sourceSize: Qt.size(120, 120)
                    smooth: true
                    source: "data:image/svg+xml;base64," + Qt.btoa(
                        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">'
                        + '<path transform="translate(-216.7 -209.4) scale(1.818)" d="' + win.chevrons
                        + '" fill="#C5F653"/></svg>')
                }
                Column {
                    spacing: 4
                    Text {
                        id: wordText
                        textFormat: Text.StyledText
                        text: "gigvanta<font color=\"#C5F653\">.</font>"
                        color: win.cText
                        font.family: win.heading
                        font.pixelSize: 30
                        font.weight: Font.Bold
                        font.letterSpacing: -0.9
                    }
                    Text {
                        text: "Start small. Go further."
                        color: win.cMuted
                        font.family: win.body
                        font.pixelSize: 13
                    }
                }
            }

            Item { width: 1; height: 32 }

            Row {
                width: parent.width
                spacing: 10
                // Busy ring while there is no figure to show (not while a
                // message waits to be read: nothing is happening then).
                Canvas {
                    id: ring
                    visible: updater.progress < 0 && !updater.startPending
                    width: 16
                    height: 16
                    anchors.verticalCenter: parent.verticalCenter
                    antialiasing: true
                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.reset();
                        const r = width / 2 - 1.5;
                        ctx.lineWidth = 2;
                        ctx.lineCap = "round";
                        ctx.strokeStyle = Qt.rgba(197 / 255, 246 / 255, 83 / 255, 0.25);
                        ctx.beginPath();
                        ctx.arc(width / 2, height / 2, r, 0, Math.PI * 2);
                        ctx.stroke();
                        ctx.strokeStyle = "#C5F653";
                        ctx.beginPath();
                        ctx.arc(width / 2, height / 2, r, -Math.PI / 2, Math.PI * 0.25);
                        ctx.stroke();
                    }
                    RotationAnimator on rotation {
                        from: 0
                        to: 360
                        duration: 1000
                        loops: Animation.Infinite
                        running: ring.visible && !win.still
                    }
                }
                Text {
                    id: statusText
                    objectName: "statusText"
                    width: parent.width - (ring.visible ? ring.width + parent.spacing : 0)
                    text: updater.status
                    color: win.cText
                    font.family: win.body
                    font.pixelSize: 14
                    elide: Text.ElideRight
                    anchors.verticalCenter: parent.verticalCenter
                    // What a screen reader reads for the splash: the status
                    // and the message under it.
                    readonly property string spoken: updater.detail ? updater.status + " " + updater.detail
                                                                    : updater.status
                    Accessible.role: Accessible.StaticText
                    Accessible.name: spoken
                    // Announced as it changes where Qt can (6.8 and later),
                    // but not each download progress tick ("0.1 of 480.0 MB",
                    // "0.2 of ..."): that would bury everything else.
                    readonly property string announcement: updater.progress >= 0 ? updater.status : spoken
                    signal announced(string text)
                    onAnnouncementChanged: {
                        announced(announcement);
                        if (typeof Accessible.announce === "function") Accessible.announce(announcement);
                    }
                }
            }

            Item { width: 1; height: 14 }

            // Download progress (only while there is a figure).
            Rectangle {
                id: track
                width: parent.width
                height: 4
                radius: 2
                color: win.cSurface
                opacity: updater.progress >= 0 ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: win.still ? 0 : 180 } }
                Rectangle {
                    height: parent.height
                    radius: 2
                    color: win.cAccent
                    width: track.width * Math.max(0, updater.progress)
                    Behavior on width { NumberAnimation { duration: win.still ? 0 : 140 } }
                }
            }

            Item { width: 1; height: 12 }

            Item {
                width: parent.width
                height: Math.max(20, detailText.height)
                // Wraps: an update or failure message must be read in full.
                Text {
                    id: detailText
                    objectName: "detailText"
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.topMargin: lineCount > 1 ? 0 : (20 - height) / 2
                    text: updater.detail || ("Version " + updater.currentVersion)
                    color: win.cFaint
                    font.family: win.body
                    font.pixelSize: 12
                    lineHeight: 1.15
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    width: parent.width - (skipButton.visible ? skipButton.width + 12 : 0)
                }
                // A real button: Tab reaches it, Return, Enter or Space press
                // it, and Escape anywhere on the splash skips too.
                Item {
                    id: skipButton
                    objectName: "skipButton"
                    anchors.right: parent.right
                    anchors.top: parent.top
                    width: skipLabel.implicitWidth
                    height: 20
                    visible: updater.canSkip
                    activeFocusOnTab: true
                    onVisibleChanged: if (visible) forceActiveFocus()
                    Accessible.role: Accessible.Button
                    Accessible.name: "Skip update"
                    Accessible.description: "Open Gigvanta now and update next time"
                    Accessible.onPressAction: updater.skip()
                    Keys.onReturnPressed: updater.skip()
                    Keys.onEnterPressed: updater.skip()
                    Keys.onSpacePressed: updater.skip()
                    Text {
                        id: skipLabel
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Skip for now"
                        color: win.cAccent
                        font.family: win.body
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        font.underline: skipHover.hovered || skipButton.activeFocus
                    }
                    // Focus ring (the app's: 2px, offset outside the label).
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: -4
                        radius: 4
                        color: "transparent"
                        border.width: 2
                        border.color: win.cAccent
                        visible: skipButton.activeFocus
                    }
                    HoverHandler { id: skipHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: updater.skip() }
                }
            }
        }

        Shortcut {
            sequence: "Esc"
            enabled: updater.canSkip || updater.startPending
            onActivated: updater.openNow()
        }
        // A message (an update is out, or one failed) shows for a few
        // seconds before the app starts: Return, Enter, Space or a click
        // starts it at once.
        Shortcut {
            sequences: ["Return", "Enter", "Space"]
            enabled: updater.startPending
            onActivated: updater.openNow()
        }
        TapHandler {
            enabled: updater.startPending
            onTapped: updater.openNow()
        }

        // Frameless window: let people drag it.
        DragHandler { onActiveChanged: if (active) win.startSystemMove() }
    }
}
