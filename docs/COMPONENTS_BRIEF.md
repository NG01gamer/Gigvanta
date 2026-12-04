# Gigvanta — QML Components contract

> Gigvanta was called MicroWork up to version 1.0.0; internal names (the `mw` namespace,
> the `MicroWork` QML module URI, `MW_*` variables, the repository) keep the old name.

Every component file lives at `qml/components/<Name>.qml` and uses `pragma Singleton`
only where noted. Every component:

* imports `QtQuick`, `QtQuick.Controls.Basic`, `QtQuick.Layouts`, and `MicroWork` (the internal QML module, for the
  Theme singleton + `App` singleton as needed) using the import strings:
      import QtQuick
      import QtQuick.Controls.Basic
      import QtQuick.Layouts
      import MicroWork
* NEVER hardcodes a color/padding/radius/font — read from `Theme.*`
* has a clear public-property / signal header at the top
* adds a subtle hover via `HoverHandler` or `MouseArea.hoverEnabled`
* respects dark + light theme (verified by checking contrast against `Theme.background`)

## 1. Sidebar.qml
* props: `property string currentPage: "home"`, `property int notificationCount: 0`,
  `property int unreadMessageCount: 0`, `property bool collapsed: false`
* signal `navigate(string page)`  // "home", "find", "post", "applications", "saved", "messages", "profile", "settings"
* renders a vertical column (240 wide, 72 when collapsed) with surface background and 1px right border.
  Wordmark (lime chevron mark + "gigvanta." in Space Grotesk Bold) at top. 8 nav items with icon glyph
  (use ASCII / Unicode symbols: ⌂ ⌕ ✎ ⎘ ★ ✉ ◉ ⚙). Active item has `Theme.accentSoft` background, left 3px
  accent bar. Hover items shift background to `Qt.darker(Theme.surfaceAlt, 0.9)`. Shows notification
  badge on Messages + bell items.
* Clicking the collapse chevron at the bottom toggles `collapsed`.

## 2. TopBar.qml
* props: `property string pageTitle`, `property int unreadNotifications`
* signal `searchSubmitted(string term)`; signal `logout()`; signal `openNotifications()`
* Left: page title (fontXL, bold). Right: SearchField (bound to internal text, enter → emit), bell IconButton
  with badge for unread, Avatar with dropdown MenuButton — items: "Profile", "Settings", "Switch demo account",
  "Logout". The Avatar shows `App.session.currentUserName`'s initials and the user's avatar color.

## 3. ThemeSwitch.qml
* A rounded pill switch (width 48, height 26) sync'd to `App.settings.dark`. Flips on click with 150ms animation.
* Accessible — pass `accessibleName: "Toggle dark mode"`.

## 4. PrimaryButton.qml  (subclass of Button Basic)
* public: `property alias text: label.text`, `property string iconText: ""`, `property bool loading: false`
* 40px tall default; lime background (`Theme.accent`); ink text (`Theme.textOnAccent`); hover → `Theme.accentHover`;
  pressed → `Qt.darker(Theme.accentHover, 1.1)`; disabled → background with 50% opacity.
* `loading=true` replaces label with a BusyIndicator. Still catches clicks but doesn't re-emit (guard inside).
* When `iconText` non-empty show that text/glyph on the left in a 20px label.

## 5. SecondaryButton.qml
* Transparent background, 1px `Theme.border` outline, text in `Theme.text`.
* Hover: background `Theme.surfaceAlt`.

## 6. IconButton.qml
* `property string glyph`, `property int diameter: 36`, `property int badgeCount: 0`
* Circular button — hover background `Theme.surfaceAlt`, pressed `Theme.accentSoft`.
* Badge: small danger-colored circle top-right if `badgeCount > 0` (shows "9+" when > 9).
* signal `clicked()`.

## 7. MwTextField.qml  (TextField wrapper)
* `property alias text: field.text`, `property string placeholder: ""`, `property string labelText: ""`,
  `property string errorText: ""`, `property bool password: false`, `property string iconText: ""`.
* Label above field (when labelText set), field with 1px border (danger when errorText), focused border
  `Theme.accent`, 40px tall, radius `Theme.radiusMD`. Below: errorText in `Theme.danger` fontXS when set.
* Expose signals: `editingFinished`, `accepted` (enter) — forward field's.

## 8. MwTextArea.qml
* Analogous but 4-line default, grows to 10-line max.

## 9. SearchField.qml
* MwTextField variant with magnifier glyph "⌕" and placeholder "Search opportunities…". Clearable X button
  when non-empty. `signal submitted(string term)` fired on enter.

## 10. MwComboBox.qml
* ComboBox styled to match MwTextField. `property string labelText`, `property alias model: cb.model`,
  `property alias currentIndex: cb.currentIndex`, `property alias currentText: cb.currentText`.

## 11. Avatar.qml
* `property string name`, `property string color: Theme.accent`, `property int size: 36`.
* Circle filled with a softened brand tone derived from `color` (older stored colours are mapped
  onto the earth/olive avatar palette), ink or white initials, whichever contrasts more. Uses `fmt`-equivalent initials computation
  inline in QML: take first chars of up to 2 whitespace-split words.

## 12. Badge.qml
* small pill — `property string text`, `property color color: Theme.accent`,
  `property color textColor: "white"`.

## 13. Tag.qml
* subtle chip for skills/category — background `Theme.surfaceAlt`, text `Theme.textMuted`, 2px vertical
  padding, 8px horizontal. `property string text`. Interactive variant: `property bool interactive: false`,
  signal `clicked()`; when interactive, hover darkens background.

## 14. Card.qml
* Container with `Theme.surface` background, `Theme.radiusLG` radius, 1px `Theme.border` outline,
  padding `Theme.spacingLG` on all sides. A `default property alias content: inner.data` so it's used like
  `Card { Text { ... } }`. Supports `property bool hoverable: false` — on hover, raise by 2px (translate)
  and switch border to `Theme.accent` 40% opacity. Animate border + translate with Behavior.

## 15. StatCard.qml
* `property string title`, `property string value`, `property string sub` (e.g. "+12% this week"),
  `property string trend: ""` // "up", "down", "neutral"
* Uses Card internally. Shows title in fontSM textMuted, value in fontXXL bold Theme.text, sub in fontXS
  with success/danger color based on trend.

## 16. JobCard.qml
* `property var jobData` — the QVariantMap returned by model `get(row)`
* `signal clicked()`, `signal saveToggled()`, `signal applyRequested()`
* Big card (full width minus margin) showing:
    - top row: category Tag, "Remote" Tag (if remote), demo ribbon (if description starts with "(Demo)")
    - title (fontLG bold), description (fontSM textMuted, elide: ElideRight, maxLines 2)
    - skills: Row of Tag components mapped from jobData.skills
    - bottom: left = Avatar + employer name + star rating "★ 4.6"; right = payment pill
      (PayFigure with jobData.paymentDisplay), Save bookmark IconButton (filled vs outline based on
      jobData.savedByMe), Apply SecondaryButton.
* Entire card is hoverable via Card.hoverable, and clicking anywhere (not on the buttons) emits `clicked`.

## 17. EmptyState.qml
* `property string title`, `property string body`, `property string iconText: "◌"`, `property string actionText: ""`
* Centered column; large muted icon, title bold, body textMuted, optional PrimaryButton (visible iff
  actionText) that emits `signal actionClicked()`.

## 18. LoadingIndicator.qml
* Centered BusyIndicator with optional `property string text`.

## 19. Toast.qml  (singleton-like host — use as a child of Main.qml root)
* Exposes `function show(message, kind)` where kind ∈ {"info","success","danger"}.
* Slides in from bottom-right, auto-dismisses after 3s. Stacks up to 4.
* Styled card with success/danger/accent accent stripe.
* Sits in `Overlay` or at the top of Main.qml; Main.qml wires global `toast.show(...)` calls to this.

## 20. MwDialog.qml
* A modal dialog overlay. `property string title`, `property string body`, `property string confirmText: "OK"`,
  `property string cancelText: "Cancel"`, `property bool danger: false`. Signals `accepted` + `rejected`.
* Dim background (`Theme.overlay`), centered Card containing header + body + button row.

## 21. FilterPanel.qml
* A sticky card inside FindWork. `property var jobsModel` (expects JobsListModel-ish bindings for
  `category`, `location`, `minPayment`, `remoteOnly`, `searchTerm`).
* Shows: category chip row backed by `App.categories`, location MwComboBox (prefilled with:
  "All of Prague", "Praha 1"…"Praha 10", "Remote"), min payment Slider with live label, remote-only Switch.
* Mutations write back to `jobsModel.<property>`.

## 22. BarChart.qml
* Compact bar chart. `property var values: []` (numbers), `property var labels: []` (same length),
  `property color barColor: Theme.accent`, `property int height: 140`.
* Pure QML — Row of Rectangles with heights proportional to max(values). Hover tooltip on each bar.

## 23. DemoRibbon.qml
* Small floating ribbon pill "DEMO" in warning color with `Theme.warning` background + `Theme.background` text.

## 24. Divider.qml
* 1px tall Rectangle, `Theme.border` color, Layout.fillWidth.

Hard constraints:
* Every component file begins with `import QtQuick` (no version) and other imports as shown. Qt 6 QML modules
  auto-pick the newest. Do NOT write `import QtQuick 2.15`.
* Any file with more than one top-level import keeps imports alphabetised.
* Behaviors on color/opacity use `ColorAnimation` or `NumberAnimation` with duration `Theme.animFast` or `Theme.animMedium`.
