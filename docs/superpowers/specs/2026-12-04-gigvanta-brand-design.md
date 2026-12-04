# Gigvanta brand and visual identity

Status: implemented (visual foundation). Supersedes the colours, type and
radii of `2026-12-03-ui-redesign-design.md`; its information architecture and
hairline-list structure stay.

## 1. Brief and principles

Gigvanta: short-term work for young people, from a first small job to the next
one. Slogan: **Start small. Go further.** It should read like an independent
European technology company: confident, quiet, precise. Not a job board.

1. **Ink and lime.** Near-black ink (`#111310`) carries the app; lime
   (`#C5F653`) is a signal, used where something is current, primary or new.
   One lime fill per view, at most.
2. **Type does the work.** Space Grotesk headings, large and tight; Inter for
   everything read. Hierarchy from size and weight, not boxes.
3. **Room.** Generous gaps between sections (40-56 px), lists as hairline
   rows, surfaces only for forms, dialogs and menus.
4. **Geometry.** Straight lines, 45-degree chevrons, small consistent radii.
   The chevron appears in the logo, the hover arrow on rows and links, and at
   most one section marker per page.
5. **Calm motion.** 140-220 ms fades and 8 px rises; nothing loops except a
   busy spinner; one switch turns it all off.
6. **Sentence case** everywhere. Lowercase only in the wordmark.

## 2. Colour tokens (`qml/themes/Theme.qml`)

Contrast is WCAG 2.x, computed by a script against `background` unless noted
(dark / light). Text tokens are >= 4.5:1 on `background`, `surface` and
`surfaceAlt`; non-text indicators >= 3:1.

| Token | Dark | Light | Use | Contrast d / l |
|---|---|---|---|---|
| background | #111310 | #F5F5EF | page | - |
| surface | #292D27 | #FFFFFF | dialogs, cards, menus, forms | - |
| surfaceAlt | #32372F | #ECECE4 | input fill, hover on a surface, disabled button | - |
| hover | text @ 5% | ink @ 4.5% | translucent hover tint, any surface | - |
| pressed | text @ 9% | ink @ 8% | translucent press tint | - |
| border | #2E332C | #E2E2D9 | decorative hairline | 1.45 / 1.19 |
| borderStrong | #767D70 | #878B7E | inputs, outlines | 4.39 / 3.19 |
| text | #F2F3EC | #111310 | body, headings | 16.73 / 17.07 |
| textMuted | #ABB1A4 | #50564C | secondary text | 8.50 / 6.91 |
| textFaint | #9DA396 | #62675C | timestamps, placeholders | 7.21 / 5.31 (>=4.7 on surfaceAlt) |
| accent | #C5F653 | #C5F653 | lime fills, never text on light | ink on it 14.83 |
| accentHover | #D4FA7C | #B9EE3C | primary hover | ink 15.80 / 13.66 |
| accentPressed | #B4E83F | #ABE02E | primary pressed | |
| accentBorder | transparent | #9CC52F | 1px edge on lime fills (light only) | |
| accentText | #C5F653 | #4A6400 | links, selected text, active icons | 14.83 / 6.16 (6.74 on white) |
| accentSoft | #232B15 | #E8F6C2 | selected row / nav item / own bubble | text 13.17 / 16.36 |
| indicator | #C5F653 | #4A6400 | tab underline, selection bar, chart highlight | 14.83 / 6.16 |
| focus | #C5F653 | #4A6400 | focus ring | 14.83 / 6.16 |
| textOnAccent | #111310 | #111310 | ink on lime | 14.83 |
| textOnDanger | #FFFFFF | #FFFFFF | on dangerFill | 4.85 / 5.45 |
| counterFill / counterText | #C5F653 / #111310 | #111310 / #C5F653 | unread counters | 14.83 |
| success | #6FD9B4 | #187552 | mint, cooler than lime | 10.90 / 5.18 |
| warning | #F4BD50 | #8C5B00 | amber | 10.89 / 5.31 |
| danger | #FF8A7A | #C2362B | coral text, never near lime | 8.15 / 4.98 |
| dangerFill | #CF3A3E | #C2362B | destructive fill | white 4.85 / 5.45 |
| demo | #F4BD50 | #8C5B00 | DEMO stamp | 10.89 / 5.31 |
| inverseSurface / inverseText | #F2F3EC / #111310 | #111310 / #F2F3EC | toasts | 16.73 |
| shadow | black @ 55% | ink @ 10% | dialogs, menus, toasts only | |
| overlay | #080908 @ 66% | @ 45% | behind dialogs | |

Lime is never text on the light background (1.15:1); light mode uses olive
`accentText` for words and `indicator` for lines, and keeps lime for fills
with ink text. Danger is coral/red, success mint: neither can be mistaken for
lime (danger vs lime luminance contrast 1.8 dark / 4.3 light, and opposite
hue).

## 3. Typography

Bundled static instances (assets/fonts, SIL OFL 1.1, no Reserved Font Name):
Inter 400/500/600/700 (opsz 14) and Space Grotesk 500/600/700, cut by
`assets/fonts/make_static.py`. Qt families: **"Inter"** (app default font,
`Theme.fontFamily`) and **"Space Grotesk"** (`Theme.headingFamily`).

| Token | px | Face / weight | Tracking (`Theme.tracking(px)`) | Role |
|---|---|---|---|---|
| fontDisplay | 60 | SG Bold | -2.0 | login / register statement |
| fontHero | 44 | SG Bold | -1.3 | job title, greeting |
| fontXXL | 32 | SG Bold (stats Medium) | -0.9 | page titles, stat numbers |
| fontXL | 22 | SG Bold | -0.5 | section headings, top bar title, pay in rows |
| fontLG + 2 | 18 | SG SemiBold | -0.2 | job / empty-state titles |
| fontLG | 16 | Inter 500-600 | -0.2 | dialog body, row titles |
| fontMD | 14 | Inter 400-600 | 0 | body, buttons (600), inputs |
| fontSM | 13 | Inter 400-500 | 0 | metadata, labels, compact buttons |
| fontXS | 12 | Inter 500 | 0 | captions, status, timestamps |

Line height: body 1.5 (`lineHeightBody`), headings 1.1 (`lineHeightHeading`).
Caps labels (the stamp): `trackingCaps` 1.2 px. Numbers (pay, stats, chart
values, counts after headings) use Space Grotesk.

## 4. Spacing, radii, elevation

Spacing (4 px base): XS 4, SM 8, MD 12, LG 16, XL 24, XXL 40, 3XL 56, 4XL 80.
Page gutter `gutter(w)`: 56 at >= 1280, 40 at >= 1100, else 28. Content max
1200, text columns 720. Controls 40 px (compact 32). Rows 16 px vertical
padding (job rows 20).

Radii: XS 3 (stamp, bars), SM 8 (buttons, inputs, rows, nav items), MD 12
(cards, dialogs, menus), XL 16 (hero surface). Tags and the theme switch are
full pills. Elevation: none on the page; dialogs, menus and toasts take
`Shadow`. Hover is a translucent tint, so it works on any surface.

## 5. Motion

| Token | ms | Use |
|---|---|---|
| animFast | 140 | hover, press, colour, focus ring fade, toast exit |
| animMedium | 180 | page change, list rows / empty state entering, toasts, menus, tabs, switch knob |
| animSlow | 220 | dialogs, sidebar width |
| easing / easingInOut | OutCubic / InOutCubic | entering / moving between two states |
| motionOffset | 8 px | how far an entering item rises |

`Theme.reduceMotion` (writable bool) makes every duration and the offset 0.
The Settings page binds a persisted "Reduce motion" switch to it; the only
looping animation (Spinner, one turn per `spinPeriod` = 1000 ms) also
stops. Never bounce, never longer than 220 ms otherwise. Page code never
writes a literal duration: `duration: Theme.animFast` etc.

Where motion is used: page change (StackView fade, animMedium in, animFast
out), ListRow / JobCard / EmptyState entering (fade + rise by
motionOffset), hover / press / focus colour (animFast), dialogs (fade, rise,
98% -> 100% scale, animSlow), menus and combo popups (fade, animMedium),
toasts (rise in, fade out), switch knob and tab underline (animMedium),
sidebar collapse (animSlow), bar chart bars growing once (animSlow).

## 6. Logo

**Mark.** Two forward chevrons on a 512 grid: a small one nested in the
mouth of a larger one, "start small, go further". Each is a 45-degree
arrowhead with vertical cut ends and the same horizontal stroke T = 66
(46.7 square to the arm). Half heights H1 = 86 and H2 = 132; the gap between
their parallel edges is G = 30 horizontally. Overall 248 x 264, centred on
the grid with a 4 px optical nudge right. Path:
`M136 170 L202 170 L288 256 L202 342 L136 342 L222 256 Z M186 124 L252 124
L384 256 L252 388 L186 388 L318 256 Z`.

**App icon.** Lime chevrons on an ink rounded square (480/512, r 112);
macOS uses the same tile inside the 824/1024 safe area. At 16-32 px a
small-size cut is used instead (full-bleed tile, r 96, chevrons 1.18x) so
the gap between the chevrons survives. Clear space around the tile: T
(66/512 of its edge). Minimum: 16 px (icon), 20 px in the UI. Generated by
`assets/icons/make_brand.py` (one source of numbers) into `gigvanta.svg`,
`.png` (256), `.ico` (16-256), `.icns` (16-1024), `website/img/logo.svg`,
`website/img/apple-touch-icon.png` (full-bleed) and the NSIS bitmaps.

**Wordmark.** "gigvanta." in Space Grotesk Bold, lowercase, -2% tracking; the
period is part of the name and is lime on dark, olive on light. Lockup: tile
at 1.4x the word's pixel size, gap 0.55x. Slogan under the word in Inter,
textMuted, half the word size (min 13). Clear space: the stroke width T
around the tile; the mark alone at >= 16 px, the lockup at >= 14 px word.

## 7. Iconography

Lucide line icons as before, stroke 1.75 on the 24 grid (`Icon.strokeWidth`),
16 px in controls, 18 px in navigation, 20 px in empty states. Icons take
textMuted at rest, text on hover, accentText when active.

## 8. Components (all public APIs kept; additions marked +)

- **Logo** `size`; + `tile` (false = chevrons only), + `color`.
- **Wordmark** (new): `size`, `showMark`, `markSize`, `showSlogan`, `color`,
  `dotColor`, `wordOpacity`; read-only `slogan`.
- **PrimaryButton**: lime, ink 600 text, radius 8, 1px accentBorder on light,
  hover brightens, `icon: "arrow-right"` trails and nudges, Spinner while
  `loading`, quiet surfaceAlt when disabled; destructive = dangerFill/white.
- **SecondaryButton**: hairline outline turning text-coloured on hover;
  `selected` = indicator outline + accentSoft.
- **TextButton**: accentText 600, underline on hover, trailing arrow nudges.
- **IconButton**: translucent hover, icon brightens; counter = counterFill.
- **Fields** (MwTextField / MwTextArea / MwComboBox / SearchField): 40 px,
  radius 8, borderStrong -> text on hover -> 2px focus; lime selection;
  combo chevron rotates, popup fades.
- **MwSwitch** 36x20: lime track + ink knob on; **ThemeSwitch** pill.
- **Tag**: pill; selected = accentSoft + indicator outline + accentText.
- **DemoRibbon**: DEMO in Space Grotesk Bold caps, demo colour outline on a
  12% (dark) / 8% (light) wash. Always visible on seeded content.
- **Badge**: status dot + label; `counter` uses counterFill/counterText.
- **ListRow**: rounded translucent hover, accentSoft when `selected`;
  + `showChevron` (lime chevron slides in on hover), + `animateIn`
  (default true), + read-only `hovered`. **JobCard** + `animateIn`.
- **SectionHeader**: SG Bold 22, action gets a trailing arrow; + `marker`.
- **Sidebar**: on the page background, Wordmark at the top, inset rounded
  items, current = accentSoft + accentText icon + 600 label; 240 / 72 px.
- **TopBar**: 64 px, SG Bold title, quiet search field, menu fades in.
- **MwDialog**: radius 12, 28 px padding, rises 8 px and settles from 98%.
- **Toast**: dark = surface + hairline, light = ink panel; leading square
  marker (lime info, mint success, coral danger); rises in, fades out.
- **Avatar**: same API; the stored colour (legacy palette, kept in the DB)
  is shown softened (same hue, saturation <= 62%, lightness 74%) with ink
  initials, so discs sit with ink and lime.
- **EmptyState**: icon in a 44 px outlined square, SG title, rises in.
- **BarChart**: highlight in `indicator`, rest neutral, bars grow in.
- **Spinner** (new): `size`, `color` (default indicator), `running`.
- **LoadingIndicator**: Spinner + caption. **FocusRing**: Theme.focus, fades.
- **Labels.statusColor**: accepted = accentText, in progress = warning,
  completed = success, rejected/closed = danger.

Page rule of thumb: lime fills only for the primary action and counters;
bars and dots on the background use `indicator` (not `accent`, invisible on
light); hover uses `hover`, not `surfaceAlt`.

## 9. Pages

- **Login / Register**: two columns on the background. Left: `Wordmark { size:
  28; showSlogan: true }`, then one statement in fontDisplay/fontHero Space
  Grotesk (e.g. "Start small. Go further." treatment is the slogan; the
  statement says what the app does), demo note in textMuted. Right: Card
  (radius XL) with the form; demo accounts as hairline rows with
  `showChevron`.
- **Home (worker)**: greeting fontXXL+, inline stats (SG Medium numbers with
  vertical hairlines), upcoming jobs and recommendations as rows; one primary
  action (Find work). **Home (employer)**: same with applicants, posted jobs,
  earnings BarChart.
- **Find work**: FilterPanel column (pill categories) + job rows with pay
  figures; sort as a TextButton with chevron.
- **Job details**: title fontHero with `lineHeight: Theme.lineHeightHeading`
  and `font.letterSpacing: Theme.tracking(Theme.fontHero)` (wrapped titles
  must not take body line height), PayFigure fontXXL, meta line, skills as
  pills, one primary Apply.
- **Saved / My applications / My jobs**: UnderlineTabs + rows, status labels,
  EmptyState when empty.
- **Post a job**: one Card form in the 720 column, section labels in SG.
- **Messages**: conversation list rows (selected = accentSoft), bubbles: own
  accentSoft, theirs surfaceAlt, radius 12; composer on background.
- **Notifications**: rows with an `indicator` dot for unread.
- **Community**: PostCard on hairlines; like/comment icons accentText when on.
- **Profile / User profile**: large avatar, name fontXXL, stats inline,
  reviews as rows.
- **Settings**: sections with SectionHeader, rows with MwSwitch; Appearance
  holds Theme and **Reduce motion** (persisted, bound to Theme.reduceMotion).
