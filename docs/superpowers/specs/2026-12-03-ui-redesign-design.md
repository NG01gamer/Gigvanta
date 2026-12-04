# Gigvanta UI redesign: "Prague noticeboard"

> Written when the app was called MicroWork; the brand is now Gigvanta.
> **Superseded for colour, type and the logo** by
> `2026-12-04-gigvanta-brand-design.md` (ink #111310, lime #C5F653, Space Grotesk and
> Inter, the chevron mark). The purple #7955F5 / navy palette and the Bricolage
> Grotesque / Instrument Sans fonts named below are no longer used; the layout,
> information architecture and hairline-list structure still apply.

Date: 2026-12-03. Status: approved direction, ready for implementation plan.

## 1. Intent and why

The current UI works but reads as a generic generated dashboard. Every block sits in
a rounded bordered card (often cards inside cards), every piece of metadata is a pill,
pay is a purple pill, the Home page opens with a centred hero card of filler copy and
three identical stat cards with tiny uppercase labels, DEMO is a bright orange pill,
and category chips, counters and inline meta use emoji or Unicode glyphs
(📍 ⏱ ★ ♡ 💬 ▾ ▸, plus 🎓 💻 🎨 … from `CategoriesListModel`). Spacing and radii
(10-14px) are uniform everywhere, so nothing has hierarchy.

The new direction is a printed noticeboard or a tram timetable: editorial and
utilitarian. Content sits on the page, sections are introduced by a heading and a
hairline, lists are rows, numbers are set like a timetable. The brand stays: purple
`#7955F5`, midnight navy in dark mode; light mode becomes warm paper. Nothing changes
in features, models, objectNames or navigation; this is a visual layer change plus a
few small model roles (section 7).

Non-goals: new features, new dependencies, new fonts, changing copy beyond removing
filler and exclamation marks, touching `supabase/migrations`.

## 2. Principles

Fewer boxes (heading + hairline, rows not cards); small radii; muted text metadata;
pay as a figure; accent only for action, selection, links and focus; dot status labels;
outlined DEMO stamp; type-led hierarchy; left-aligned asymmetric layouts; flat sidebar;
plain sentence-case copy. Sections 3-5 make each one concrete.

## 3. Tokens (`qml/themes/Theme.qml`)

Existing property names are kept (they have 30-125 users each); values change and a
few properties are added. `radiusXL` and `fontHero` keep their names but get new
values. All contrast ratios below are WCAG 2.x, computed against the stated
background (script: `contrast.py` in the redesign scratchpad, formula as in
`Badge._luminance`).

### 3.1 Dark palette (midnight navy)

| Token | Hex | Use | Contrast |
|---|---|---|---|
| `background` | `#0B1020` | page | - |
| `surface` | `#121A2E` | dialogs, forms, menus, sidebar | - |
| `surfaceAlt` | `#19223A` | row hover, input fill, code | - |
| `border` (hairline, decorative) | `#232C45` | rules between rows/sections | 1.37 bg (decorative, exempt) |
| `borderStrong` (new) | `#5D6A8E` | input, secondary button, stamp outlines | 3.53 bg, 3.23 surface |
| `text` | `#ECEEF5` | body, headings | 16.33 bg, 14.93 surface |
| `textMuted` | `#9CA4BF` | meta, labels | 7.64 bg, 6.99 surface |
| `textFaint` (new) | `#828AA6` | timestamps, placeholders | 5.53 bg, 4.61 surfaceAlt |
| `accent` | `#7955F5` | primary fill, selection bar, focus ring | white on it 4.74 |
| `accentHover` | `#6845E6` | primary hover/pressed fill | white on it 5.86 |
| `accentText` (new) | `#A890FF` | links, selected nav text, selected filter | 7.30 bg, 6.68 surface |
| `accentSoft` | `#221C45` | selected-row tint (rare) | accentText on it 6.13 |
| `success` | `#3FC97F` | status dot + label | 8.90 bg |
| `warning` | `#E0A63A` | status dot + label | 8.73 bg |
| `danger` | `#F0656A` | status, destructive text | 6.11 bg |
| `dangerFill` (new) | `#C2353C` | destructive button fill, unread counter | white on it 5.43 |
| `demo` (new) | `#D9A441` | DEMO stamp text + border | 8.42 bg |

### 3.2 Light palette (warm paper)

| Token | Hex | Use | Contrast |
|---|---|---|---|
| `background` | `#F7F5F0` | page (paper) | - |
| `surface` | `#FFFDF9` | dialogs, forms, menus, sidebar | - |
| `surfaceAlt` | `#EFECE5` | row hover, input fill | - |
| `border` | `#E2DED4` | hairlines | 1.23 bg (decorative) |
| `borderStrong` | `#8C8778` | inputs, secondary buttons, stamp | 3.29 bg, 3.04 surfaceAlt |
| `text` | `#1B1A1F` | ink | 15.87 bg, 17.02 surface |
| `textMuted` | `#5C5862` | meta | 6.37 bg, 5.88 surfaceAlt |
| `textFaint` | `#6A6670` | timestamps, placeholders | 5.14 bg, 4.75 surfaceAlt |
| `accent` | `#7955F5` | primary fill, bar, focus | white on it 4.74 |
| `accentHover` | `#6845E6` | hover fill | white on it 5.86 |
| `accentText` | `#5B37DB` | links, selected text | 6.39 bg, 6.86 surface |
| `accentSoft` | `#ECE6FC` | selected-row tint | accentText on it 5.74 |
| `success` | `#1B7446` | status | 5.30 bg, 4.90 surfaceAlt |
| `warning` | `#94600A` | status | 4.90 bg |
| `danger` | `#B8323A` | status, destructive text | 5.42 bg |
| `dangerFill` | `#C2353C` | destructive fill, counter | white on it 5.43 |
| `demo` | `#8A5A0B` | DEMO stamp | 5.43 bg |

`shadow`: dark `rgba(0,0,0,0.5)`, light `rgba(40,30,10,0.10)`; only dialogs, menus and
toasts cast a shadow (8px blur, 2px y). `overlay` unchanged.
Rule: `accent` (#7955F5) is never used for text on the page background (3.99 dark,
4.35 light); text uses `accentText`.

### 3.3 Type scale

Headings: Bricolage Grotesque (`Theme.headingFamily`). Body: Instrument Sans
(`Theme.fontFamily`). Numbers in stats, pay, counts and times are
right-aligned in fixed-width slots so they line up like a timetable. `font.features`
(tabular figures) is Qt 6.6+ and must not be used: local Qt is 6.4 and smoke_ui fails on
any QML warning.

| Token | px | Role | Family / weight | Letter spacing |
|---|---|---|---|---|
| `fontXS` | 12 | captions, stamp, status label, timestamps | body 500 | 0; stamp +1.2 |
| `fontSM` | 13 | metadata lines, tags, helper text | body 400 | 0 |
| `fontMD` | 14 | body, buttons, inputs, list titles secondary | body 400 / buttons 500 | 0 |
| `fontLG` | 16 | row titles (job title in list), dialog body | body 600 | -0.1 |
| `fontXL` | 20 | section headings, pay figure in rows | heading 600 | -0.3 |
| `fontXXL` | 28 | page titles, stat numbers | heading 700 | -0.6 |
| `fontHero` | 40 | job title on JobDetail, greeting stat on Home | heading 700 | -1.0 |

Line height 1.4 for body (`lineHeight: 1.4`), 1.15 for headings. Lowercase stat labels
at `fontSM` muted. No uppercase except the DEMO stamp.

### 3.4 Spacing, radii, lines

Spacing (4px base): `spacingXS 4`, `SM 8`, `MD 12`, `LG 16`, `XL 24`, `XXL 32`, new
`spacing3XL 48`, `spacing4XL 64`. Page gutter: 48 at width >= 1280, 32 below, 24 under
1100. Max readable column 760 for text-heavy content (JobDetail body, Feed).
Rhythm: 12 between a heading and its content, 32-48 between sections, rows 14-16 vertical
padding. Do not use the same gap everywhere.

Radii: new `radiusXS 2` (tags, stamp), `radiusSM 4` (buttons, inputs, combo, switch
track stays round), `radiusMD 6` (dialogs, menus, toasts, form surfaces),
`radiusLG 6`, `radiusXL 6` (kept for compatibility; no new users).

Lines: hairline = 1px `border`. Section rule = 1px `border` full width under the
heading. Meaningful outlines (inputs, secondary buttons, stamp, focus) = 1px
`borderStrong`; focus ring = 2px `accent` outside the control, 2px offset.

### 3.5 Status labels

6px circle + 6px gap + `fontXS` 500 label in `text`. The dot carries the colour, the
word carries the meaning, so colour is never the only cue.

| Status | Dot |
|---|---|
| pending, open | `textMuted` (neutral) |
| accepted | `accentText` |
| in progress | `warning` |
| completed | `success` |
| rejected, cancelled, closed | `danger` |
| new (unread counts) | `dangerFill` dot without number in lists; numbered counter only in Sidebar/TopBar |

### 3.6 DEMO stamp

Text "DEMO", `fontXS` (12) weight 600, letter spacing 1.2px, colour `demo`; 1px border
`demo`; no fill; radius `radiusXS` (2); padding 2px vertical, 5px horizontal; height
18. Placed after the title on the same baseline row (or at the start of the meta line
when the title wraps). Present on every demo item in every list and on JobDetail.
`DemoRibbon` keeps its file name and API; only its look changes. Accessible name
"Demo listing".

## 4. Components

- **Sidebar**: `surface` background, right hairline. Items 40px tall, 16px icon
  (`textMuted`) + `fontMD` text in `text`. Hover: `surfaceAlt` row, no radius. Current:
  `accentText` text and icon, 2px `accent` bar at the left edge, no fill. Unread
  counter: `dangerFill` circle 18px, white `fontXS` tabular. Logo row unchanged;
  collapse button stays at the bottom.
- **TopBar**: `background`, 56px, 1px bottom hairline only. Page title `fontXL` heading.
  Search field 320px (240 under 1100), avatar 32. Demo header expander uses
  `chevron-right`/`chevron-down` icons instead of ▸ ▾.
- **PrimaryButton**: solid `accent`, hover `accentHover`, white `fontMD` 500, radius 4,
  height 36 (compact 32), padding 16. Disabled: 40% opacity. Optional 16px icon.
  Destructive variant: `dangerFill`.
- **SecondaryButton**: transparent, 1px `borderStrong`, `text`, radius 4, same heights;
  hover `surfaceAlt`. `selected`: 1px `accent` border + `accentText` text + check icon.
- **TextButton** (new, `qml/components/TextButton.qml`): no border, `accentText`
  `fontMD` 500, underline on hover, height 32; `danger` variant for Report/Block/Delete
  links. Replaces small bordered buttons such as "See all", "Open inbox", "Back".
- **Badge -> status label**: same file and `text`/`color` API; renders dot + text
  (section 3.5). The filled pill disappears.
- **Tag**: plain `fontSM` `textMuted` text by default; outlined variant (1px `border`,
  radius 2, 2/6 padding) only for skills on JobDetail and selectable filter tags. A
  selected filter tag: 1px `accent` border, `accentText`.
- **DemoRibbon -> stamp**: section 3.6.
- **Card**: kept only for forms (PostJob, Settings groups, Login/Register, Profile edit),
  dialogs and the message composer. `surface`, 1px `border`, radius 6, padding 24, no
  shadow. Never nested.
- **JobCard -> job row**: full-width row, 16px vertical padding, hairline below. Left
  column: title `fontLG` 600 + DEMO stamp; meta line `fontSM` `textMuted`:
  `[map-pin] Praha 7 · [clock] A few hours · No experience needed · Pet sitting`;
  employer line `fontSM`: avatar 20 + name + `star` 12 + rating (tabular). Right column
  (min 140, right-aligned): pay figure `fontXL` heading tabular + unit `fontXS`
  `textMuted` ("Kč/h", "Kč fixed"); below it the save icon button and Apply
  (PrimaryButton compact) / "Applied" status label. Description: one line, `textMuted`,
  only at width >= 1200. Whole row clickable (hover `surfaceAlt`).
- **StatCard -> inline stat**: no box. Number `fontXXL` heading tabular, label `fontSM`
  lower case `textMuted` beneath. Stats sit in one Row separated by 1px vertical
  hairlines (32px gap either side). Optional sub-label in `textFaint`.
- **Avatar**: circle, initials `fontXS`-`fontMD` 600 depending on size, `color` from the
  stored avatar colour, always; `Theme.accent` only as fallback.
- **EmptyState**: left-aligned, 24px Lucide icon `textFaint`, title `fontLG`, one line
  of `textMuted` copy, optional TextButton/SecondaryButton. Not centred in a box;
  sits 32px below the section heading.
- **SearchField**: height 36, `surfaceAlt` fill, no border until focus (then 2px
  accent ring), radius 4, 16px search icon `textFaint`.
- **MwTextField / MwTextArea / MwComboBox**: label above `fontSM` 500 `text`; control
  height 36 (TextArea min 96), fill `background` on Cards / `surface` on page, 1px
  `borderStrong`, radius 4, focus 2px accent. ComboBox indicator: `chevron-down` 16
  icon, not ▾. Error text `fontXS` `danger`.
- **MwSwitch**: track 32x18 round, off `borderStrong`, on `accent`; knob white.
- **IconButton**: 32x32 (compact 28), no border, radius 4, hover `surfaceAlt`, 16 icon
  `textMuted`, active (saved, liked) `accentText`.
- **MwDialog**: `surface`, radius 6, 1px `border`, shadow, padding 24, title `fontXL`
  heading left-aligned, actions bottom-right: TextButton cancel + Primary.
- **Toast**: `text` background with `background`-coloured text (inverted), radius 6,
  `fontMD`, bottom-left of content, 4s.
- **FilterPanel**: no outer card. Left column 248 wide, sections with `fontSM` 600
  labels and hairlines between. Categories as a vertical list of text options (radio
  semantics, selected = accentText + 2px bar like Sidebar), not chip clouds. Combo
  boxes as above; "Reset filters" TextButton at the top right of the panel.
- **PostCard**: no card. Author row (avatar 32, name `fontMD` 600, time `textFaint`),
  body `fontMD` max 680 wide, actions row of IconButton + count: `heart` (filled tint
  when liked) and `message-square` with tabular counts; "Hide comments" as TextButton.
  Hairline between posts. Comments indented 44px, no inner box.
- **BarChart**: bars `accent` at 100% for current month, `borderStrong` for others,
  radius 2 top only, axis labels `fontXS` `textMuted` tabular, baseline hairline, no
  grid box.
- **ApplicantActions / ReviewDialog / ReportDialog**: follow buttons and dialog
  specs; ReviewDialog stars use the `star` icon (outlined vs filled tint), not ★ ☆.
- **LoadingIndicator, Logo, ThemeSwitch, Divider**: Divider becomes the hairline
  primitive (1px `border`); ThemeSwitch uses sun/moon icons in a 4px radius segmented
  control.

## 5. Pages

General: page title is in the TopBar; the page body starts with an optional one-line
intro in `textMuted` only when it says something specific. Sections: heading `fontXL`
+ hairline + content. Content max width 1200, left-aligned with the page gutter.

**Home (worker)**: greeting line "Hi, Eva" `fontXXL`, then one muted sentence. Inline
stats row: applications · completed · upcoming · earned this month (Kč, demo note as
`textFaint` caption "demo figures, no real payments"). Two columns at >= 1200
(8/4): left "Upcoming jobs" rows (title, employer, pay, status label, DEMO stamp),
"Recommended for you" job rows (3) with TextButton "See all"; right "Categories" as a
plain text list with counts, "Earnings" BarChart. At 1024 the right column drops below.
Explore jobs / My applications become a PrimaryButton + TextButton in the greeting line.

```
Hi, Eva                                             [Find work] My applications
4            | 1          | 2          | 200 Kč
applications | completed  | upcoming   | earned this month (demo figures)
Upcoming jobs ───────────────────────────────  Categories ──────────────
Music tutoring, classical piano  DEMO   500    Tutoring              8
With Prague Language School  ● in progress Kč/h  Programming        4
Recommended for you ─────────────── See all   Earnings ───────────────
Dog walking in Letná park  DEMO          200   ▁ ▃ ▅ █
⌖ Praha 7 · ◷ A few hours · No experience Kč/h
```
(In sketches ⌖ ◷ ☆ stand for Lucide `map-pin`, `clock` and `star` icons; ▌ is the 2px accent bar.)

**Home (employer)**: same frame. Stats: active jobs · new applicants · avg rating ·
paid this month. Left: "Latest applications" rows (avatar in stored colour, worker
name, job title on its own line, status label, Accept/Reject compact buttons,
Message TextButton), "Upcoming jobs". Right: "Payments" chart, "Post a job"
PrimaryButton in greeting line, "Open inbox" TextButton.

**FindWork**: two columns: FilterPanel (248) + results. Results header: "30 jobs"
`fontLG` tabular + sort combo right. Job rows with hairlines. At 1024 the filter
column stays (248) and job rows hide the description.

```
Search jobs…           |  30 jobs                              Sort: newest v
Category               |  ─────────────────────────────────────────────────
  All                  |  Mathematics tutoring for high-schoolers DEMO   350
▌ Tutoring             |  ⌖ Praha 1 · ◷ A few hours · Some experience   Kč/h
  Programming          |  PL Prague Language School ☆ 5.0           ☆ [Apply]
Location   [Any    v]  |  ─────────────────────────────────────────────────
Remote only      (o )  |  Dog walking in Letná park  DEMO               200
Duration   [Any    v]  |  ⌖ Praha 7 · ◷ A few hours · No experience     Kč/h
Reset filters          |  ─────────────────────────────────────────────────
```

**JobDetail**: TextButton "Back" with arrow-left. Two columns (main max 720, aside
300). Main: category + DEMO stamp as a small line, title `fontHero`, employer line,
meta line, "About this job" section, "Skills" outlined tags, "Employer reputation"
(rating figure + review rows). Aside, sticky top: pay figure `fontXXL` + unit,
PrimaryButton "Apply" full width, SecondaryButton Save, SecondaryButton Message
employer, TextButtons Report job / Block employer (danger). At 1024 aside becomes a
row under the title. `jobUnavailable`, `applyDialog`, `blockDialog`, `reportDialog`
objectNames unchanged.

```
← Back
Pet sitting · DEMO
Dog walking in Letná park                          200 Kč/h
CN Café Novák · no ratings yet                     [      Apply      ]
⌖ Praha 7 · ◷ A few hours (1 h / walk) · Age 15+   [ Save ] [ Message ]
About this job ─────────────────────────           Report job  Block employer
(Demo) Looking for a reliable person…
Skills ─────────────────────────────────
[dogs] [outdoor] [reliable]
```

**SavedJobs**: job rows, intro line with count, EmptyState with TextButton "Find work".
**MyApplications**: grouped sections (Active, Finished) of rows: job title + DEMO, employer,
pay right, status label, applied time `textFaint`; actions as TextButtons (Withdraw,
Message, Review).
**MyJobs**: sections "Open (13)", "In progress", "Closed" with intro sentence; each job
is a row (title, DEMO, meta, pay right, Edit/Close TextButtons, Delete danger TextButton).
Applicants expander: TextButton "1 applicant" with chevron icon; applicant rows indented
48px under a hairline, no inner card; avatar in stored colour. "Post a job" PrimaryButton
in the page intro line. `deleteJobDialog` kept.
**PostJob**: one form Card, max 760, two-column fields at >= 1100, single column below.
Payment type as a two-option segmented control (SecondaryButton `selected`). Primary
"Publish job" + TextButton "Cancel" bottom-left.
**Messages**: list column 320 on `background` with right hairline; conversation rows
(avatar in stored colour, name `fontMD` 600, preview `textMuted` one line, time
`textFaint` tabular right, unread dot). Selected row: 2px accent bar + `surfaceAlt`.
Thread: header row with hairline, messages as bubbles kept minimal: own = `accentSoft`
fill radius 6, other = `surfaceAlt`; composer is a surface at the bottom.
`conversationSearch` kept.
**Notifications**: rows with 16px type icon, text, time right; unread rows get a 6px
accent dot at left and `text` weight 600. "Mark all read" TextButton.
**Feed** (Community): composer Card at top (the only box), then PostCard rows in a
680 column; right column at >= 1280 with "About Community" plain text rules.
**Profile**: header without card: avatar 72, name `fontXXL`, role + district muted,
Edit SecondaryButton. Inline stats row (rating, reviews, completed jobs). Sections:
About, Skills (tags), Reviews (rows with `star` icon rating). `editDialog` kept.
**UserProfile**: same as Profile, actions Message / Report / Block as Secondary + TextButtons.
Review stars via icon.
**Settings**: left-aligned sections with headings and hairlines; each setting is a
row: label + help text left, control right. Blocked users as rows with avatar (stored
colour). `resetPreferencesDialog` kept. Language and category preference options as plain
text (no emoji prefix).
**Login / Register**: paper/navy page, left column with logo and one plain sentence
about Gigvanta, right a 400px form Card. Demo account hints as a small `textMuted`
list with TextButtons. No hero art.

## 6. Accessibility and resizing

Body text >= 4.5:1, large text and meaningful borders >= 3:1 (verified in section 3).
Focus visible on every control (2px accent ring). Hit targets >= 32px. Status never by
colour alone (text label next to dot). Check 1024x700 and 1440x900 in both themes for
every page via the screenshot script; nothing clipped, no horizontal scroll.

## 7. Leftover items to fix as part of this work

Glyphs to replace (Lucide via `assets/icons/ui/generate_icons_qml.py`; add `map-pin`,
`clock`, `heart`, `chevron-down`, `circle-alert` if needed):
- `src/models/CategoriesListModel.cpp`: emoji in the `icon` role (🎓 💻 🎨 🐕 🌱 📷 🎉 🛍 📱
  💼 🏠). Make the role return an empty string or a Lucide name; the UI shows
  plain category names. Users: `qml/pages/Home.qml:511`, `qml/pages/Settings.qml:277`.
- `qml/components/JobCard.qml:48,51` 📍 ⏱ -> `map-pin`, `clock` icons; `:199` ★ -> `star` icon.
- `qml/pages/JobDetail.qml:226,371,381,468` 📍 ⏱ ★ -> icons.
- `qml/components/PostCard.qml:144,148` ♡ ♥ 💬 -> `heart`, `message-square` IconButtons.
- `qml/components/ReviewDialog.qml:75`, `qml/pages/UserProfile.qml:106,235`,
  `qml/pages/Profile.qml:279,384`, `qml/pages/Home.qml:268` ★ ☆ -> `star` icon.
- `qml/components/MwComboBox.qml:71` ▾, `qml/components/TopBar.qml:283` ▸ ▾,
  `qml/pages/MyJobs.qml:306` ▸ ▾ -> `chevron-down` / `chevron-right`.
- Empty rating "—" stays as text ("No ratings yet" preferred).

Avatars not using the stored colour:
- `qml/pages/Messages.qml:93,188`: `ConversationsListModel` already exposes
  `otherUserAvatarColor`; bind it (and add it to `activeConv` use).
- `qml/pages/MyJobs.qml:384` and `qml/pages/Home.qml:690` applicant rows:
  `ApplicationsListModel` has no worker colour; add `WorkerAvatarColorRole`
  ("workerAvatarColor") and `EmployerAvatarColorRole`, filled from `users.avatar_color`
  in the existing query, with a test in `tests/tst_workflow.cpp`.
- `qml/pages/Settings.qml:333` blocked users: include `avatarColor` in the blocked-users list map.

## 8. Implementation order

1. Theme tokens (values + new names) and Divider; build + smoke_ui.
2. Primitives: buttons, TextButton, Badge, Tag, DemoRibbon, inputs, IconButton,
   dialog, toast, icons added.
3. Sidebar, TopBar, JobCard row, StatCard inline, EmptyState, FilterPanel, PostCard, BarChart.
4. Pages in the order Home, FindWork, JobDetail, MyJobs, MyApplications, SavedJobs,
   Messages, Notifications, Feed, Profile, UserProfile, Settings, PostJob, Login, Register.
5. Leftovers (section 7), screenshots of every page at both sizes and themes, tests 6/6.
