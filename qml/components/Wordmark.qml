import QtQuick
import QtQuick.Layouts
import MicroWork

// The Gigvanta lockup: the chevron mark (no tile, so it reads the same on the
// dark and the light background), then "gigvanta." in Space Grotesk Bold,
// lowercase, tight, with the period in Theme.accentText. The mark sits on the
// word's line, not on the word + slogan block. `showSlogan` adds
// "Start small. Go further." under the word.
//   Wordmark {}                                   sidebar size (20 px word)
//   Wordmark { size: 28; showSlogan: true }       login
//   Wordmark { showMark: false }                  the word alone
Item {
    id: root

    property int size: 20               // word height in px (font pixel size)
    property bool showMark: true
    property int markSize: size
    property bool showSlogan: false
    property color color: Theme.text
    property color dotColor: Theme.accentText
    // Fades the word out (keeps the mark) for the collapsed sidebar.
    property real wordOpacity: 1

    readonly property string slogan: "Start small. Go further."

    implicitWidth: row.implicitWidth
    implicitHeight: row.implicitHeight

    Accessible.role: Accessible.StaticText
    Accessible.name: "Gigvanta" + (showSlogan ? ". " + slogan : "")

    RowLayout {
        id: row
        spacing: Math.round(root.size * 0.4)

        Logo {
            visible: root.showMark
            tile: false
            color: Theme.accentText
            size: root.markSize
            Layout.preferredWidth: root.markSize
            Layout.preferredHeight: root.markSize
            Layout.alignment: Qt.AlignTop
            // Centre on the word's x-height band (a little below the line box's middle).
            Layout.topMargin: Math.round((word.height - root.markSize) / 2 + root.size * 0.06)
        }

        ColumnLayout {
            spacing: Math.round(root.size * 0.2)
            opacity: root.wordOpacity
            Layout.alignment: Qt.AlignTop

            Text {
                id: word
                textFormat: Text.StyledText
                text: "gigvanta<font color=\"" + root.dotColor + "\">.</font>"
                color: root.color
                font.family: Theme.headingFamily
                font.pixelSize: root.size
                font.weight: Font.Bold
                font.letterSpacing: -root.size * 0.02
                Accessible.ignored: true
            }
            Text {
                visible: root.showSlogan
                textFormat: Text.PlainText
                text: root.slogan
                color: Theme.textMuted
                font.family: Theme.fontFamily
                font.pixelSize: Math.max(Theme.fontSM, Math.round(root.size * 0.5))
                Accessible.ignored: true
            }
        }
    }
}
