pragma Singleton
import QtQuick

// Gigvanta design tokens (docs/superpowers/specs/2026-12-04-gigvanta-brand-
// design.md). Contrast ratios in the comments are WCAG 2.x against
// `background` unless stated otherwise (dark / light).
QtObject {
    id: theme

    // Bridge to persistent settings: Main.qml keeps Theme.dark and
    // App.settings.dark in step.
    property bool dark: true

    // Motion switch. When true every duration token is 0 and the entrance
    // offset is 0, so nothing moves. Bound from Settings ("Reduce motion");
    // settable from QML or C++ (it's a plain writable property).
    property bool reduceMotion: false

    // --- Colour: dark is the default look ---------------------------------
    readonly property color background:   dark ? "#111310" : "#F5F5EF"
    readonly property color surface:      dark ? "#292D27" : "#FFFFFF"   // dialogs, cards, menus, forms
    readonly property color surfaceAlt:   dark ? "#32372F" : "#ECECE4"   // hover / pressed on a surface, input fill
    // Translucent tints for hover / press, so they work on any surface
    // (on the background they come out about #1C1E1B / #EBEBE5).
    readonly property color hover:        dark ? Qt.rgba(242 / 255, 243 / 255, 236 / 255, 0.05)
                                               : Qt.rgba(17 / 255, 19 / 255, 16 / 255, 0.045)
    readonly property color pressed:      dark ? Qt.rgba(242 / 255, 243 / 255, 236 / 255, 0.09)
                                               : Qt.rgba(17 / 255, 19 / 255, 16 / 255, 0.08)
    readonly property color border:       dark ? "#2E332C" : "#E2E2D9"   // decorative hairline
    readonly property color borderStrong: dark ? "#767D70" : "#878B7E"   // inputs, outlines (4.4 / 3.2 non-text)
    readonly property color text:         dark ? "#F2F3EC" : "#111310"   // 16.7 / 17.1
    readonly property color textMuted:    dark ? "#ABB1A4" : "#50564C"   // 8.5 / 6.9
    readonly property color textFaint:    dark ? "#9DA396" : "#62675C"   // 7.2 / 5.3 (>= 4.5 on every surface)
    readonly property color accent:       "#C5F653"                      // lime: fills and indicators
    readonly property color accentHover:  dark ? "#D4FA7C" : "#B9EE3C"
    readonly property color accentPressed: dark ? "#B4E83F" : "#ABE02E"
    // 1px edge for lime fills on the light background (lime vs #F5F5EF is
    // only 1.15:1); transparent in dark.
    readonly property color accentBorder: dark ? "transparent" : "#9CC52F"
    readonly property color accentText:   dark ? "#C5F653" : "#4A6400"   // links, selected text (14.8 / 6.2; 6.7 on white)
    readonly property color accentSoft:   dark ? "#232B15" : "#E8F6C2"   // selected-row tint, own message bubble
    readonly property color indicator:    dark ? "#C5F653" : "#4A6400"   // selection bars, tab underline, chart highlight
    readonly property color focus:        dark ? "#C5F653" : "#4A6400"   // focus ring (14.8 / 6.2)
    readonly property color textOnAccent: "#111310"                      // ink on lime: 14.8
    readonly property color textOnDanger: "#FFFFFF"                      // on dangerFill: 4.9 / 5.5
    readonly property color success:      dark ? "#6FD9B4" : "#187552"   // mint, not lime (10.9 / 5.2)
    readonly property color warning:      dark ? "#F4BD50" : "#8C5B00"   // 10.9 / 5.3
    readonly property color danger:       dark ? "#FF8A7A" : "#C2362B"   // coral, never lime (8.2 / 5.0)
    readonly property color dangerFill:   dark ? "#CF3A3E" : "#C2362B"   // destructive fill, unread counter
    readonly property color demo:         dark ? "#F4BD50" : "#8C5B00"   // DEMO stamp (10.9 / 5.3)
    // Unread counters: lime pill with an ink figure on dark, the reverse on
    // light (where a lime pill would vanish into the paper). 14.8 either way.
    readonly property color counterFill:  dark ? "#C5F653" : "#111310"
    readonly property color counterText:  dark ? "#111310" : "#C5F653"
    readonly property color inverseSurface: dark ? "#F2F3EC" : "#111310" // toast fill
    readonly property color inverseText:    dark ? "#111310" : "#F2F3EC"
    readonly property color shadow:       dark ? Qt.rgba(0, 0, 0, 0.55) : Qt.rgba(17 / 255, 19 / 255, 16 / 255, 0.10)
    readonly property color overlay:      Qt.rgba(8 / 255, 9 / 255, 8 / 255, dark ? 0.66 : 0.45)

    // --- Spacing (4px base, generous at the top end) -----------------------
    readonly property int spacingXS:  4
    readonly property int spacingSM:  8
    readonly property int spacingMD:  12
    readonly property int spacingLG:  16
    readonly property int spacingXL:  24
    readonly property int spacingXXL: 40
    readonly property int spacing3XL: 56
    readonly property int spacing4XL: 80

    // Page side margin for a given content width: 56 at >= 1280, 40 below,
    // 28 under 1100.
    function gutter(width) {
        return width >= 1280 ? spacing3XL : width >= 1100 ? spacingXXL : 28;
    }
    readonly property int contentMaxWidth: 1200   // page content column
    readonly property int textMaxWidth:    720    // text-heavy columns (job body, feed, forms)

    // --- Radii: geometric, small ------------------------------------------
    readonly property int radiusXS: 3    // tags, DEMO stamp, chart bars
    readonly property int radiusSM: 8    // buttons, inputs, combo boxes
    readonly property int radiusMD: 12   // dialogs, menus, toasts, cards
    readonly property int radiusLG: 12   // compatibility; prefer radiusMD
    readonly property int radiusXL: 16   // large hero surfaces (login card)

    // --- Lines and controls ----------------------------------------------
    readonly property int hairline: 1
    readonly property int focusRing: 2
    readonly property int controlHeight: 40
    readonly property int controlHeightCompact: 32

    // --- Type scale: Space Grotesk headings, Inter body ---------------------
    readonly property int fontXS:      12   // captions, stamp, status label, timestamps
    readonly property int fontSM:      13   // metadata, tags, helper text
    readonly property int fontMD:      14   // body, buttons, inputs
    readonly property int fontLG:      16   // row titles, dialog body
    readonly property int fontXL:      22   // section headings, pay figure in rows
    readonly property int fontXXL:     32   // page titles, stat numbers
    readonly property int fontHero:    44   // job title on JobDetail, greeting
    readonly property int fontDisplay: 60   // login / register statement

    // Letter spacing for a heading size (Space Grotesk, about -2.5% at
    // display sizes, none at body sizes).
    function tracking(px) {
        return px >= fontDisplay ? -2.0 : px >= fontHero ? -1.3 : px >= fontXXL ? -0.9
             : px >= fontXL ? -0.5 : px >= fontLG ? -0.2 : 0;
    }
    readonly property real lineHeightBody: 1.5
    readonly property real lineHeightHeading: 1.1

    // Letter spacing in px for the one uppercase label, the DEMO stamp.
    // Everything else is sentence case.
    readonly property real trackingCaps: 1.2

    // Bundled in assets/fonts and registered by main.cpp; the system font
    // stands in if they ever fail to load.
    readonly property string fontFamily: Qt.application.font.family
    readonly property string headingFamily: Qt.fontFamilies().indexOf("Space Grotesk") >= 0
                                            ? "Space Grotesk" : fontFamily

    // --- Motion: short, calm, never looping --------------------------------
    // Every animation in the app reads one of these, so reduceMotion turns
    // them all off at once.
    readonly property int animFast:   reduceMotion ? 0 : 140   // hover, press, colour
    readonly property int animMedium: reduceMotion ? 0 : 180   // page change, list items, toasts
    readonly property int animSlow:   reduceMotion ? 0 : 220   // dialogs, sidebar width
    readonly property int easing:     Easing.OutCubic          // entering / settling
    readonly property int easingInOut: Easing.InOutCubic       // moving between two states
    readonly property int motionOffset: reduceMotion ? 0 : 8   // px an entering item travels
    // List entrances. Rows fade and rise only while a page (or a
    // conversation) has just opened, not every time a model refreshes and
    // its delegates are rebuilt (a send, a sync, a filter change, scrolling
    // back). Main.qml opens the window on each page change.
    property double _entranceUntil: 0
    readonly property int entranceWindow: 600   // ms after opening
    function openEntrance() { _entranceUntil = Date.now() + entranceWindow; }
    function entering() { return !reduceMotion && Date.now() < _entranceUntil; }
    // The one looping motion: a busy spinner's turn. Stopped (not just
    // zeroed) under reduceMotion by Spinner itself.
    readonly property int spinPeriod: 1000
}
