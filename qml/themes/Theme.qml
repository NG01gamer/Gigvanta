pragma Singleton
import QtQuick

// Design tokens for the "Prague noticeboard" look (docs/superpowers/specs/
// 2026-12-03-ui-redesign-design.md, section 3). Contrast ratios in the
// comments are WCAG 2.x against `background` unless stated otherwise.
QtObject {
    id: theme

    // Bridge to persistent settings — written by QML via App.settings.dark setter.
    // Main.qml will do: Component.onCompleted: Theme.dark = App.settings.dark;
    // and Theme.darkChanged → App.settings.dark = Theme.dark.
    property bool dark: true

    // --- Colour: dark is midnight navy, light is warm paper ---------------
    readonly property color background:   dark ? "#0B1020" : "#F7F5F0"
    readonly property color surface:      dark ? "#121A2E" : "#FFFDF9"   // dialogs, forms, menus, sidebar
    readonly property color surfaceAlt:   dark ? "#19223A" : "#EFECE5"   // row hover, input fill
    readonly property color border:       dark ? "#232C45" : "#E2DED4"   // decorative hairline
    readonly property color borderStrong: dark ? "#5D6A8E" : "#8C8778"   // inputs, secondary buttons, stamp (>= 3:1)
    readonly property color text:         dark ? "#ECEEF5" : "#1B1A1F"   // 16.3 / 15.9
    readonly property color textMuted:    dark ? "#9CA4BF" : "#5C5862"   // 7.6 / 6.4
    readonly property color textFaint:    dark ? "#828AA6" : "#6A6670"   // 5.5 / 5.1: timestamps, placeholders
    readonly property color accent:       "#7955F5"                      // fills, selection bar, focus only
    readonly property color accentHover:  "#6845E6"
    readonly property color accentText:   dark ? "#A890FF" : "#5B37DB"   // links, selected text (7.3 / 6.4)
    readonly property color accentSoft:   dark ? "#221C45" : "#ECE6FC"   // selected-row tint
    readonly property color textOnAccent:     "#FFFFFF"                      // text on accent / dangerFill
    readonly property color success:      dark ? "#3FC97F" : "#1B7446"
    readonly property color warning:      dark ? "#E0A63A" : "#94600A"
    readonly property color danger:       dark ? "#F0656A" : "#B8323A"   // status, destructive text
    readonly property color dangerFill:   "#C2353C"                      // destructive fill, unread counter
    readonly property color demo:         dark ? "#D9A441" : "#8A5A0B"   // DEMO stamp
    readonly property color shadow:       dark ? Qt.rgba(0, 0, 0, 0.5) : Qt.rgba(40 / 255, 30 / 255, 10 / 255, 0.10)
    readonly property color overlay:      Qt.rgba(0, 0, 0, dark ? 0.55 : 0.4)

    // --- Spacing (4px base) ----------------------------------------------
    readonly property int spacingXS:  4
    readonly property int spacingSM:  8
    readonly property int spacingMD:  12
    readonly property int spacingLG:  16
    readonly property int spacingXL:  24
    readonly property int spacingXXL: 32
    readonly property int spacing3XL: 48
    readonly property int spacing4XL: 64

    // Page side margin for a given content width: 48 at >= 1280, 32 below,
    // 24 under 1100.
    function gutter(width) {
        return width >= 1280 ? spacing3XL : width >= 1100 ? spacingXXL : spacingXL;
    }
    readonly property int contentMaxWidth: 1200   // page content column
    readonly property int textMaxWidth:    760    // text-heavy columns (job body, feed, forms)

    // --- Radii -------------------------------------------------------------
    readonly property int radiusXS: 2   // tags, DEMO stamp, chart bars
    readonly property int radiusSM: 4   // buttons, inputs, combo boxes
    readonly property int radiusMD: 6   // dialogs, menus, toasts, form surfaces
    readonly property int radiusLG: 6   // compatibility; prefer radiusMD
    readonly property int radiusXL: 6   // compatibility; prefer radiusMD

    // --- Lines and controls ----------------------------------------------
    readonly property int hairline: 1
    readonly property int focusRing: 2
    readonly property int controlHeight: 36
    readonly property int controlHeightCompact: 32

    // --- Type scale ------------------------------------------------------
    readonly property int fontXS:   12   // captions, stamp, status label, timestamps
    readonly property int fontSM:   13   // metadata, tags, helper text
    readonly property int fontMD:   14   // body, buttons, inputs
    readonly property int fontLG:   16   // row titles, dialog body
    readonly property int fontXL:   20   // section headings, pay figure in rows
    readonly property int fontXXL:  28   // page titles, stat numbers
    readonly property int fontHero: 40   // job title on JobDetail, greeting

    // Letter spacing that goes with each heading size (Bricolage Grotesque).
    function tracking(px) {
        return px >= fontHero ? -1.0 : px >= fontXXL ? -0.6 : px >= fontXL ? -0.3 : px >= fontLG ? -0.1 : 0;
    }
    readonly property real lineHeightBody: 1.4
    readonly property real lineHeightHeading: 1.15

    // Bundled in assets/fonts and registered by main.cpp; the system font
    // stands in if they ever fail to load.
    readonly property string fontFamily: Qt.application.font.family
    readonly property string headingFamily: Qt.fontFamilies().indexOf("Bricolage Grotesque") >= 0
                                            ? "Bricolage Grotesque" : fontFamily

    readonly property int animFast:   120
    readonly property int animMedium: 180
    readonly property int animSlow:   240
}
