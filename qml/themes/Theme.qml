pragma Singleton
import QtQuick

QtObject {
    id: theme

    // Bridge to persistent settings — written by QML via App.settings.dark setter.
    // Main.qml will do: Component.onCompleted: Theme.dark = App.settings.dark;
    // and Theme.darkChanged → App.settings.dark = Theme.dark.
    property bool dark: true

    readonly property color background:  dark ? "#0B0F1C" : "#F7F8FB"
    readonly property color surface:     dark ? "#131A2C" : "#FFFFFF"
    readonly property color surfaceAlt:  dark ? "#1A2238" : "#EEF0F7"
    readonly property color border:      dark ? "#283150" : "#E1E5EE"
    readonly property color text:        dark ? "#F3F5FA" : "#0B0F1C"
    readonly property color textMuted:   dark ? "#8892B5" : "#5A6487"
    readonly property color accent:      "#7955F5"
    readonly property color accentHover: dark ? "#8A6CF7" : "#6845E6"
    readonly property color accentSoft:  dark ? "#2A2050" : "#EDE7FF"
    readonly property color success:     dark ? "#2FBF71" : "#1F9458"
    readonly property color warning:     dark ? "#F5A623" : "#B77608"
    readonly property color danger:      dark ? "#E5484D" : "#C9333A"
    readonly property color shadow:      Qt.rgba(0, 0, 0, dark ? 0.6 : 0.12)
    readonly property color overlay:     Qt.rgba(0, 0, 0, dark ? 0.55 : 0.4)

    readonly property int spacingXS:  4
    readonly property int spacingSM:  8
    readonly property int spacingMD:  12
    readonly property int spacingLG:  16
    readonly property int spacingXL:  24
    readonly property int spacingXXL: 32

    readonly property int radiusSM: 6
    readonly property int radiusMD: 10
    readonly property int radiusLG: 14
    readonly property int radiusXL: 20

    readonly property int fontXS:   11
    readonly property int fontSM:   13
    readonly property int fontMD:   14
    readonly property int fontLG:   16
    readonly property int fontXL:   20
    readonly property int fontXXL:  28
    readonly property int fontHero: 36

    // Bundled in assets/fonts and registered by main.cpp; the system font
    // stands in if they ever fail to load.
    readonly property string fontFamily: Qt.application.font.family
    readonly property string headingFamily: Qt.fontFamilies().indexOf("Bricolage Grotesque") >= 0
                                            ? "Bricolage Grotesque" : fontFamily

    readonly property int animFast:   120
    readonly property int animMedium: 180
    readonly property int animSlow:   240
}
