# immediate_ui

## Build and run

Run from this folder (`cd immediate_ui`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet                                                         # tests
odin run demo_raylib                                                                   # demo on raylib
odin run demo_karl2d                                                                   # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin run figma/tool -- --in design.json --out screen.odin --package screen --ui ../immediate_ui
odin run tool/ansi_bench -o:speed
odin run tool/automation_bench -o:speed
odin run tool/styles
odin run tool/vector_text
odin test demo_common -strict-style -vet                                               # demo scripts, headless
```

<img src="demo_common/captures/karl2d/gallery_dark.png" alt="Gallery demo: buttons, inputs, choices, tags, a tree and a table in the dark theme (Karl2D)." width="480">

An immediate mode ui for release applications and for test harness tools, with a style callback for every widget.
The layout is a port of [Clay](https://github.com/nicbarker/clay) (MIT, Nic Barker):
sizing fit / grow / fixed / percent with min and max, padding, margin (as in CSS, also `auto`), child gap, alignment, children spread over the room, rows that wrap, floating elements (popups, tooltips, windows), clipping and
scrolling containers, text wrapping, aspect ratio. Clay's element ids and its two pass sizing are kept, the macros, transitions and the debug
view are not, and the output is not rectangles but `DrawInfo` for your style procs.

Boxes follow CSS where it has a word for it (the tests compare with the numbers of Chrome):

| `Layout` / `BoxStyle` | CSS |
|---|---|
| `spread = .BETWEEN`, `.AROUND`, `.EVENLY` | `justify-content: space-between`, `space-around`, `space-evenly`; without room that is left the children start at the start |
| `place = .ASIDE` | `flex-shrink: 0` and a width that does not count for the container: the others make room. The number of a slider, before which the name ends in "..." |
| `auto_margin = {.LEFT, .RIGHT}` | `margin: 0 auto`: the sides that take the room that is left. `margin` of such a side is the least it is |
| `align_self = .CENTER`, `.START`, `.END`, `.STRETCH` | `align-self`: where one child sits across the direction, whatever `align` of the container says |
| `stretch = true` (style: `.YES`) | `align-items: stretch` (what CSS does without a word, here it has to be said). A child with a fixed size stays as it is and is placed by `align`; a text that is stretched is aligned in the whole width |
| `wrap = true` (style: `.YES`) | `flex-wrap: wrap`; `gap` is also between the lines unless `line_gap` (`row-gap`, in a column `column-gap`) says otherwise, and `align` across the direction places a child in its line. The lines of a column stand side by side: it needs a height, a greatest one (`Fit(0, 300)`) or a parent that leaves it less than it needs (as with `min-height: 0`) |
| `align_lines = .START`, `.CENTER`, `.END`, `.BETWEEN`, `.AROUND`, `.EVENLY` | `align-content`: where the lines are when they leave room; without it they share the room (`stretch`) |
| `Grow(200)` along a container that wraps | `flex: 1 1 200px`: a new line when less than 200 is left |
| `Percent(0.25)` along a container that wraps | a quarter of the line with its gaps, so four fill one (CSS leaves the gaps out, and the fourth wraps) |
| `TextStyle.line_height = 1.5` | `line-height: 1.5`; the size of a text here is the height of its line in the font, so 1 is what CSS calls `normal` |
| `TextStyle.letter_spacing = 1` | `letter-spacing: 1px`, after the last letter too. A mark that goes with a letter (combining) counts as one of its own |
| `TextStyle.wrap = .WORDS`, `.NO`, `.DOTS` | `white-space: normal`, `pre`, `text-overflow: ellipsis`; it goes before the `wrap` of the call of `UiText` |
| `BoxStyle.border_widths = {left = 3}` | `border-width` per side (left, right, top, bottom). The border is drawn inside of the box and takes no room from what is in it: that is the padding |
| `BoxStyle.border_colors = {bottom = {role = .ACCENT}}` | `border-color` per side; the others have `border`, and without one they are not there. Two colors meet on the slanted line from corner to corner. A border of a state (`states`) is one for all sides |
| `BoxStyle.radii = {12, 12, 0, 0}` | `border-radius` per corner (left top, right top, right bottom, left bottom); corners that do not fit together get smaller by the same share |
| `BoxStyle.opacity = 0.5` (`Layout.fade = 0.5`) | `opacity: 0.5`, for the box with everything in it; at 0 it still takes the pointer. The box fades as one picture, as in CSS: what lies over something else hides it however faint both are (a glue of your own needs `Painter.group_begin` and `group_end` for it, else every drawing gets fainter by itself). Popups and windows that open from it do not fade |

## Figma to code
`figma/` turns the JSON of a Figma file into Odin source that builds the design with this library (layout, panels, labels, buttons, sliders, toggles, text fields): `odin run figma/tool -- --in design.json --out screen.odin --package screen --ui ../immediate_ui`. It imports only `core`, so the folder copies to another project as it is. See `figma/README.md`.

## Idea
- **The library never draws.** For every element with something to show it calls a style proc of yours with the rectangle and what is known:
  `DrawInfo{kind, rect, flags, name, text, value 0..1, actual, minimum, maximum, hover, press, font_size, cursor, user}`.
  A slider from 0 to 200 at 50 gets `value = 0.25`, `actual = 50`, `text = "50.00"`, `name = "Volume"`.
- **Same batch as your frame.** `UiRender(&ctx)` only calls the style procs, so call it where the ui belongs in the frame; it opens no pass, no batch, no texture.
- **No hidden allocations.** Memory is a `ui.Storage(elements, commands, text lines, text bytes)` you own; widgets with state (scroll offset, text
  cursor, hover fade) live in a fixed `core:container/handle_map` (`UI_STATES`, `-define:UI_STATES=512`) and are dropped when not declared for a frame.
- **Problems do not crash a frame**: a full storage, a duplicate id, a floating element without its parent set a bit in `UiProblems(&ctx)`.
- **Pointer** is tested against the layout of the last frame (hit boxes kept in draw order), so a click always means what the person saw.
  `UiPointerOverUi` tells a game not to take the click.

## Use
```odin
storage: ui.Storage(512, 1024, 128, 8192)
ctx: ui.Context
ui.UiInit(&ctx, &storage, ui_default.Measure, &painter)        // the measure proc of your font, `painter` is ctx.user

// every frame
ui.UiBegin(&ctx, input, delta_time, screen_size, &style)
if ui.UiWindow(&ctx, "Settings", {40, 40}) {                    // `if` blocks close themselves
    if ui.UiButton(&ctx, "Save") { Save() }
    ui.UiToggle(&ctx, "Music", &music)
    ui.UiSlider(&ctx, "Volume", &volume, 0, 100)
    ui.UiProgress(&ctx, "Loading", loaded)
    ui.UiTextField(&ctx, "Name", buffer[:], &length)
    ui.UiDropdown(&ctx, "Quality", options[:], &quality)
    if ui.UiScroll(&ctx, "list", {ui.Grow(), ui.Fixed(200)}) { ... }
}
ui.UiEnd(&ctx)
ui.UiRender(&ctx)
```
Widgets: `UiWindow UiPanel UiRow UiColumn UiBox UiScroll UiScrollX UiContextMenu UiLabel UiButton UiToggle UiSlider UiProgress UiTextField UiDropdown UiSeparator UiSpacer UiCustom`.
More widgets (`widgets_more.odin`): `UiCollapsing` / `UiTreeNode` (headers with a body; opening one scrolls the container to show what it opened, with the header kept in view), `UiRadio`, `UiSelectable`, `UiListBox`, `UiTabBar`, `UiArrowButton` (repeats),
`UiDrag` / `UiDragInt`, `UiSliderInt` / `UiSliderAngle`, `UiInputInt` / `UiInputFloat`, `UiPlotLines` / `UiPlotHistogram`, `UiColorEdit3` / `UiColorButton`,
`UiLabelColored` / `UiBullet` / `UiLabelText` / `UiSeparatorText`, `UiTooltip` (a slider whose name is cut short shows all of it by itself after 0.4 s, unless the program has a tooltip there; not under a finger), `UiDisabled` (a block of disabled widgets), menus (`UiMenuBar`, `UiMenu` with submenus, `UiMenuItem` with shortcut and check),
`UiModal` (a dialog over a dimmed screen that keeps the focus), `UiWindowTitled` (a window with a title bar that is dragged), `UiWindowResizable` and `UiSplit` (see below).
Resizing by the pointer (`resize.odin`, demo `resize`), with nothing to configure and nothing for the program to keep:
```odin
if ui.UiWindowResizable(&ctx, "Workspace", initial_position = {60, 40}, initial_size = {520, 360}) {
    if ui.UiSplit(&ctx, "main", .HORIZONTAL, 0.3) {          // side by side; .VERTICAL: one above the other
        if ui.UiSplitFirst(&ctx) { ... }
        if ui.UiSplitSecond(&ctx) { ... }                     // a UiSplit inside of a section makes three sections
    }
}
```
- `UiSplit` is a container with two sections and the handle between them. It keeps the proportion (`ratio` is where it starts, or `first_size` pixels when the program thinks in pixels: the pixels are used in the first frame and become a proportion once the room is known; `UiSplitRatio` / `UiSplitSetRatio` read and set it, to save a layout), so the
  proportion stays when the container or the window changes size. It builds the handle (a bar; dragging it, or the arrow keys when it has the focus, moves the border), sizes both sections from the room
  it has, keeps each above its minimum (`min_first`, `min_second`, 40 px by default) whatever the ratio and the room, and cuts what does not fit at the edge of its section. It takes all the room it is given
  unless `size` says otherwise. A pointer pushed past a limit does not pull the border away: the border follows again from where it is. Used wrongly it still lays out right: a section left out is made empty,
  the second declared before the first works, a third one is not shown, and the `SPLIT_MISUSE` problem tells (`UiProblems`).
- `UiWindowResizable` is `UiWindowTitled` that the user also resizes: its four edges and four corners take the pointer (cursors `RESIZE_HORIZONTAL`, `RESIZE_VERTICAL` and the two diagonals, mapped by the glue),
  the edge that moves follows the pointer and the opposite one stays. It keeps its own position and size (`UiWindowPosition`, `UiWindowSize` tell them), or the program owns them: pass `position` and `size`.
  The size stays between `min_size` and `max_size` (0: none) and never above the screen, the window cannot be pushed off the screen (its title bar stays reachable) and follows a screen that shrinks.
  The body fills what is below the title bar: widgets that are `Grow()` take the room a bigger window gives, and what does not fit is cut. The bottom right corner is drawn by the style as `RESIZE_GRIP`, a
  handle as `SPLITTER` (`actual` 0 for a vertical bar, 1 for a horizontal one). The edges and the title bar take the pointer but not the keyboard focus (`HitKind.NO_FOCUS`).
- `Clip.cut`: a clipping container that only hides what does not fit. Its children are sized as in any other container (they grow and shrink to the room), a content bigger than the room does not make them
  bigger. The sections of a split, the split and the body of a resizable window use it.
``UiBox` takes a whole `Decl`, `UiCustom` draws a widget of your own with a proc. A zero `Size` is what the style metrics say, `{ui.Grow(), ui.Fixed(30)}` is yours.
Names are ids inside their container: `"Save##slot2"` shows "Save" and hashes the whole string. `UiIdPath("Settings", "Volume")` finds an id from outside.

## Navigation without a pointer
`nav.odin` is input agnostic. The default actions of Godot's input map are `ui.Action`s; a glue maps keys and gamepad buttons to `Input.actions`
(immediate_ui/kit, glue_raylib and glue_karl2d do, with the keyboard and the first gamepad) and `UiBegin` applies them before the widgets are declared:

| Godot action | `ui.Action` | keys / gamepad | what the ui does |
|---|---|---|---|
| `ui_accept` / `ui_select` | `ACCEPT` / `SELECT` | Enter, Space / A | clicks the focused widget (button, toggle; a dropdown opens on its chosen option) |
| `ui_cancel` | `CANCEL` | Escape / B | closes a dropdown, a text field lets go; what is left is `UiCancelled(&ctx)` for the program to close its dialog |
| `ui_focus_next` / `ui_focus_prev` | `FOCUS_NEXT` / `FOCUS_PREV` | Tab, Shift+Tab / shoulders | the order of the layout, around the end |
| `ui_up` `ui_down` `ui_left` `ui_right` | `UP` `DOWN` `LEFT` `RIGHT` | arrows / d-pad | the nearest widget that way; a slider takes left and right as steps; a text field keeps them for its caret |
| `ui_home` / `ui_end` | `HOME` / `END` | Home, End | the first / the last widget |
| `ui_page_up` / `ui_page_down` | `PAGE_UP` / `PAGE_DOWN` | Page up, Page down | a page of widgets (the height of the scrolling container the focus is in) |

The focus is one id for mouse and keyboard (`UiFocused`, `UiFocus`, `UiIsFocused`); the style sees the `FOCUSED` flag (the default style draws a ring). A
scrolling container scrolls the focused widget into view. Overrides, right after a widget: `UiNavLink(&ctx, .DOWN, UiId(&ctx, "Quit"))` jumps to a given
widget, `UiNavBlock(&ctx, .UP)` allows no move that way. `UiAction(&ctx, .PAGE_DOWN)` does an action from code (tests, scripted input) and
`UiNavigate` / `UiActivate` are the plain moves. See `demo_common/demo_navigation.odin`: a menu, a dropdown, a scrolling list and a dialog, driven by keys only.

## Frames, animation, cursor, usage
Widget state is kept for 2 frames after the last declaration (`STATE_GRACE_FRAMES`). Hover and press fades are frame rate independent; `UiAnimating(&ctx)` is true while any of them
(or a `UiAnimate(&ctx, id, target)` value of a style) is still moving, so an app that draws on demand keeps drawing while it is true. `Interaction.double_clicked` reports a second press
within 0.35 s. `UiCursor(&ctx)` is what the mouse cursor should look like (the glue's `ApplyCursor` sets it). `UiUsage(&ctx)` returns the use of the buffers now and the highest so far,
to size a `Storage` and `UI_STATES`.

## Focus memory, tags, truncated text, drag and drop, shrink priority
- Moving the focus with Tab into another window or popup returns to the widget that had the focus there (`UiFocusRoot(&ctx, window_id)` does it from code).
- `UiPushTag(&ctx, "danger")` / `UiPopTag` or the block `if ui.UiTagged(&ctx, "danger") { ... }` put tags on the widgets declared inside; a style asks `DrawInfoHasTag(info, "danger")`
  (the default style tints "danger" and "primary" controls).
- `UiLabelTruncated(&ctx, text)` (or `TextConfig{wrap = .TRUNCATE}`) ends in "..." when its container is too narrow and shows the whole text in a tooltip while hovered.
- `UiDragSource(&ctx, "kind", bytes)` / `UiDragSourceValue` after a widget, `UiDropTarget(&ctx, "kind")` and `UiDropHover` after another, `UiDragPreview(&ctx, text)`: a payload of up to 64 bytes
  kept by the ui, a drag starts 5 px from the press.
- `SizingAxis.shrink`: in an overfull container the elements with the lowest number shrink first, the others only once those are at their minimum.

## Styles
A `Style` is a table of procs per `StyleKind` (PANEL, LABEL, BUTTON, TOGGLE, SLIDER, PROGRESS, TEXT_FIELD, SEPARATOR, DROPDOWN, DROPDOWN_ITEM, SCROLLBAR,
CUSTOM), a `clip` proc for the scissor (nested clips are resolved for you) and `Metrics` (font size, padding, control height).
`default_style/` (package `ui_default`) is a ready style and the model for yours: it draws through a small `Painter` (fill rect / polygon / rounded,
text, measure, clip) that the glue fills in. `demo_common/demo_styles.odin` swaps single procs for a neon look and draws a gauge as a custom element.

Rounded rectangles: `RoundedRadius(rect, rounding, max_radius)` takes the rounding as a part of the shortest side (1 = full round, a pill or a circle),
clamped to half of it and to `max_radius` pixels; `RoundedPoints` writes the polygon into a buffer of yours (`RoundedBuffer`) for a triangle fan.

Touch sizes: while a finger is used, what is tapped (buttons, sliders, rows, menu items, tabs, fields) is at least 44 pixels high, the thumb of a scroll bar can be dragged by a finger, and the handle of a split and the edges of a window are wider. It starts after the first touch and ends when the mouse moves, never while a finger is down. On a device that has only a touch screen set `ui.UiSettings(&ctx).touch_size = .ALWAYS`, so that nothing grows under the first tap; `.NEVER` turns it off, `touch_height` is another height. In a widget of your own take the height from `ui.UiControlHeight(ctx)` instead of `style.metrics.control_height`. Limits: a size that you give stays as it is, so a window of a fixed size may need more room; the pixels are those of the layout (a program that draws in the pixels of a phone with three of them per point sets `touch_height` to 132, or scales the whole ui); rows with a style of their own and the pins of a graph do not grow (swatches, knobs, faders, wheels and pads keep their look but take a finger from as far as a finger is big). A phone: the kit gives the painter the density of the screen (`Backend.density`, `Painter.density`), so the layout stays in points and a touch device draws three pixels to a point. Touch: a long press on a text selects the word and the release asks for the menu, two fingers pinch (the wheel of the zoom views) or scroll, a scroll that reaches the end of a list goes on with the page around it. Limits: no handles at the ends of a selected text, a view that zooms with the wheel zooms under a two finger scroll too.

On-screen keyboard (touch devices): a focused text field or area sets `UiKeyboardWanted(&ctx)` (read it after `UiEnd`: show the system keyboard while it is true, with the field's rect). Tell the ui how much of the window the keyboard covers with `Input.keyboard_height` and that the person closed it with `Input.keyboard_hide`: `UiBegin` makes `ctx.screen` that much shorter (windows you place from `ctx.screen` stay above the keyboard, scroll containers show the focused field) and a closed keyboard drops the focus. The demo kit's Karl2D web glue does all of it (a hidden `<input>`); the raylib glue and native Karl2D have no keyboard yet.

Value bar: `UiValueBar(&ctx, "Send", &value, {maximum = 100, format = "%.0f %%", snap = 1})` is a number as a bar that fills with the value written in it: drag sideways (relative, Shift for fine), double click or Enter to type it, Ctrl + click or Delete to reset, the arrows step it. `ValueBarPan()` is a bipolar bar written 30L / C / 12R; the tag "modulation" hatches the fill. Limits: horizontal drag only, one bar is typed into at a time, no begin / end events of a drag.

Piano roll: `UiPianoRoll(&ctx, "Hook", &roll, &view)` edits the notes of a clip in a storage you give (`PianoRollInit`, `PianoRollAdd`): keys, ruler in bars and beats, grid with a snap, a scale highlight (`view.scale_mask`), a lane of velocities. Double click adds or removes a note, drag moves it (all selected notes, on the grid), its right edge resizes, Shift adds to the selection, Delete removes, a press on a key sends preview events, the ruler moves the playhead; `roll.on_event` tells what happened. Wheel scrolls pitches, Shift + wheel time, Ctrl + wheel zooms, Alt + wheel row height. Limits: no box selection, copy / paste or undo (`roll.serial` for your own history), one velocity lane (no controllers), no triplet or swing grids, notes may overlap.
Controller lane: set `view.controls` (a `PianoControls` over points you give, value 0 to 1) and the lane under the grid shows that controller instead of the velocities, each point held until the next. A drag sets a point on every snap step, Shift wipes, Ctrl lays a straight line (needs `backup`), Alt selects with a box and moves the selected points, Delete removes them; a `CONTROLS` event tells that a gesture ended.

Frequency graph: `UiFreqGraph(&ctx, "EQ", &graph, &view)` shows bands (bell, shelves, cuts, notch; `FreqGraphAdd` into your storage) on a logarithmic frequency axis, the response curve computed from the biquad formulas (`FreqGraphResponse`), an optional spectrum fill, and draggable nodes (Shift fine, wheel = Q, double click adds or removes, Delete). Limits: one biquad per band (no steeper cut cascades), no stereo or mid / side bands, the spectrum is yours (no analyser), fixed axes (no graph zoom).

Waveform: `UiWaveform(&ctx, "Clip", &wave, &view)` draws one channel of samples as min / max columns (`WaveformBuildPeaks` makes a table of peaks for long samples), a ruler in seconds, wheel zoom around the pointer, drag to select, markers to add, drag and remove, a playhead from the ruler. Limits: one channel, one peak level, no editing, fades or gain handles, markers do not snap.

Mixer fader: `UiMixerFader(&ctx, "Drums", &gain_db, &levels)` is a channel fader in dB (-60 .. +6, mixer taper) with the scale written beside it, a stereo meter on the same scale (`MixerLevels` {left, right, peak left, peak right} in dB, the held peak is yours) and the value under it; drag (Shift fine, sticks at 0 dB), Ctrl + click or double click for 0 dB, wheel, arrows. Limits: fixed range, one stereo meter (no gain reduction or loudness scales), the value cannot be typed.

Bars and beats: set `TimelineView.tempo` (and `beats_per_bar`) and the timeline ruler counts bars and beats; `TimelineApplySnap(&view, .BAR / .BEAT / .HALF_BEAT .. / .AUTO)` sets the grid from a musical step, `TimelineBarsBeatsText` writes a position ("12.3.2"). Limits: one tempo and one time signature, no triplets or swing.

Device chain and track list (composed from the library widgets, so a theme change changes them): `UiPresetSelector` (arrows around a dropdown, wrapping), `UiDeviceCard(&ctx, "eq", {title = .., on = &on, folded = &folded, close = &closed, presets = names[:], preset = &preset})` with `UiDeviceSection` blocks divided by rules, and `UiTrackHeader` (colour strip, fold, name and kind, M / S / R, volume and pan bars, input). Limits: cards do not reorder by dragging, headers have a fixed set of parts (no meter, no group indentation), no rename field.
A compact `UiTrackHeader` given `route` (a `^bool`) has a "Route" button beside the pan bar: a click sets the flag and the program opens what it likes.

Small controls (`widgets_pads.odin`): `UiRangeSlider` (two handles that never cross), `UiXYPad` (0..1 on both axes, Shift fine, double click default, optional ghost point), `UiWheel` (pitch bend with `spring`, modulation wheel without), `UiScrollBar` (a thin pill for views that scroll by their own data, either direction, thumb drag, paging), `UiKeyboard` (lit notes, root marked, a press or glide returns the pitch that went down and the one that went up; the optional `velocity` pointer gets the height of the press on the key, `KeyboardVelocity`), `UiStepGrid` (press and drag paint steps, playhead column; with the `details` slice Alt + drag sets how many steps one lasts and Ctrl + click cycles its ratchet 1 to 4). Limits: the range slider cannot be moved by keys, the XY pad is 0..1 (the program maps it), the keyboard velocity is the height of the press (not a speed), one value per step plus the optional length and ratchet (no length over the end of the row, no ratchet timing).

Picker (`picker.odin`): `UiPicker` is a searchable list popup, the parameter picker under an anchor rectangle or a command palette over the dimmed window when there is none; words match the name or the detail, best first, arrows and Enter or a click pick, Escape or a click outside closes. Buffers for the query and the matches are the program's. Limits: 128 matches, 10 rows in view, no fuzzy matching of apart letters, no headings between rows, an anchored list does not flip above.

Overview strip (`overview.odin`): `UiOverview` shows the whole arrangement in a thin bar (a block for every clip in the row of its track, sections as a named band, the playhead) with the window of the `TimelineView` as a frame: drag it to scroll, drag its edges to zoom, press outside to centre it. Sections are marked by Shift + drag and removed by Ctrl + click when the program gives `sections_buffer` (`sections_serial` and `last_section` say what changed, so it can name a new one). Limits: a section is made or removed, not moved or renamed in the strip, no vertical scroll of the tracks, clips are plain blocks.

Clip content (`clip_body.odin`): `TimelineClipSetBody(timeline, clip, body)` makes a clip show notes as dashes, mirrored waveform peaks or the cells of a pattern inside of itself; the data is the program's slices, `content_length` repeats it along the clip. `offset` is the time inside of the content at the left edge of the clip (a trimmed clip keeps what it showed there; needs `content_length`; a pointer trim at the left edge sets it, wrapped into the content, a program that places clips itself sets it). Limits: no velocity shading, no pitch names, mono peaks.

Key and scale (`scale_picker.odin`): `UiScalePicker(ctx, name, &root, &mask)` is two dropdowns (root note, one of 15 scales or Custom) and a strip of the twelve notes that lights the notes of the scale and toggles one on a click; root and mask are what `PianoRollView.scale_root` and `scale_mask` take. `ScaleContains`, `ScaleName`, `ScaleNoteName` and the table `SCALES` are the maths without a widget. Limits: twelve tone scales only, sharps in the names (C#, not Db), the root cannot be taken out, an edited mask is called Custom, no chord detection.

Modulation matrix (`mod_matrix.odin`): `UiModMatrix(ctx, name, &routing)` shows sources down the left and targets across the top with a cell per crossing (an amount from -1 to 1 as a bar from the middle, empty cells a dot): a click connects an empty cell at 50 %, a drag up or down sets the amount (a cell height is a fifth of the range, Shift a tenth of that), the wheel nudges by 5 %, a double click clears; `ModMatrixSelected` says which cell was pressed last. Limits: one amount per crossing, names cut to their column, at most 64 sources and 64 targets drawn, no drag from a source to a target, no keyboard control.

History view (`history_view.odin`): `UiTimelineHistory(ctx, name, &history, &timeline)` and `UiGraphHistory` list the steps of an undo history (oldest at the top, the current one marked, the steps a redo would bring dimmed) and go to a step on a click; every step has a name, the last event of the step ("Move clip", "Connect") or the label given to `TimelineHistoryCommit(history, timeline, "Slice")`. `UiHistoryList` is the same list for a history of the program's own (count, current, a proc that names a step). Limits: names of at most 32 bytes, a step with several events is named by the last, no thumbnails, no branches, no grouping of similar steps.

Dialogs (`dialogs.odin`): `UiConfirm` (a question, with an optional `icon` beside the message; `AboutInfo.icon` for the about window with a row of buttons, the index that was clicked), `UiAboutDialog`, `UiWelcome` (headline, action buttons, recent files), `UiProgressDialog` (a message, a bar, Cancel) and `UiPreferences` (a list of categories and the page of the chosen one: `if UiPreferences(...) { switch page { ... } }`), all modals that close on Escape. `icons` of `UiConfirm` and `UiWelcome` gives each button a picture (`{.CHECK, .CLOSE}`, in the order of the buttons), `cancel_icon` the one of the progress window. A picture of the program's own (`ui.Image`): `image` of `UiConfirm` is a preview beside the message, `AboutInfo.image` a logo beside the name (both in place of the icon), `WelcomeInfo.image` a banner over the headline; each is shown in its own shape, as big as its room allows, and a picture that is not loaded (texture 0) leaves the window as it is without one. Demo `pictures in dialogs`. Limits: one row of buttons, one icon or picture in a confirm and in the about window, no icon on a Close button, no picture in the progress window, welcome shows 8 recent entries, preferences has no search and no apply (the controls change things at once), progress has one bar and one message.

What is new (`dialogs.odin`): `UiWhatsNew(ctx, name, &open, releases, unseen)` shows `Release` entries (version, date, markdown notes) newest first, the first `unseen` marked New (`WhatsNewUnseen(releases, last_seen_version)`). Limits: no images, no "do not show again" (the program keeps the seen version), one list.

Shortcut editor (`shortcut_editor.odin`): `UiShortcutEditor(ctx, name, commands, pressed, key_name, filter, &filter_length)` lists commands (`ShortcutCommand`: name, chord, default) with a `UiShortcutField`, a Reset button and a filter, and notes a chord that two commands share (`ShortcutConflict`); it returns the index of the changed command. Limits: one chord per command, no sequences or groups, a conflict is shown and not refused, the filter matches the name only, at most 256 commands.

Skins with fonts (`default_style/skin.odin`): a style may name a font file for each of the eight faces of the painter (regular, strong, italic, mono, mono_strong, strong_italic, mono_italic, mono_strong_italic); a face with no file keeps the built in Inter or JetBrains Mono. The names are lines `font_<face> = <file>` in the same `<name>.style` file as the colors (a relative file is read from the folder of the style); `StyleStore` has the optional `load_fonts` / `save_fonts`, the file and memory stores keep the colors when the fonts are saved and the fonts when the colors are. `SkinFontsRead` reads the files (not for web builds), `ui_kit.UseSkinFonts` and the `skin` parameter of `glue_karl2d.FontsLoad` / `glue_raylib.FontsLoad` draw in them. Limits: the widgets that are not made of parts yet (all but the button) measure their names in the regular face, so a strong face much wider than the regular one overflows them (give them a size); two sizes of fonts at most (a title font for the large texts, regular and strong only; a theme section has the title size of the program); the icons stay Lucide; the style file holds the name of a font, not the font; a file that is not a font leaves the built in face. A line `scale = 1.25` in the style file makes the whole ui a quarter bigger (see UI scale). The style can also hold the font files themselves, so it is one file that looks the same on any computer: `odin run tool/styles -- --embed my.style` puts them in, `--take-out` removes them again (a font of 190 KB adds 250 KB; whoever gets the style gets the font, so its license has to allow that). A program does it with `store.save_font_bytes` and reads them with `store.load_font_bytes` (from the style, else from the file it names); a web page takes the text from `#load` and calls `ThemeParse`, `SkinFontsParse` and `SkinFontsDecode`.

A font for titles (`default_style/title_font.odin`): a line `font_title = Display.ttf` in the style draws the large texts in a font of their own while the small ones stay easy to read; without the line nothing changes. A text is large from 20 on, the size of a `UiTitle`; `title_size = 26` (`Theme.title_size`) moves that, and neither the UI scale nor a zoom counts. It takes the place of the regular and the strong face; italic and code texts keep theirs. Letters the title font lacks come from the face the text has without it, then from the fallback font. In a program it is the face `.TITLE` of `SkinFonts` and `SkinFontBytes`, with text from outlines the `title` parameter of `PainterUseVectorFonts`. A program that changes `title_size` or the fonts while it runs calls `ui.UiMeasureCacheScale(&ctx, scale, ui_default.MeasureFontsNumber(&painter, fonts))` each frame, `fonts` being a number it changes with the fonts (`ui_kit.Begin` does). Pictures: `skin_title`, `skin_title_scripts`.

Another script (Thai, Chinese): the built in fonts have latin, greek and cyrillic letters. A line `font_fallback = NotoSansThai.ttf` in the style names the font of every character that a face lacks; in a program it is the face `.FALLBACK` of `SkinFonts` and `SkinFontBytes`, with text from outlines the `fallback` parameter of `PainterUseVectorFonts`. Both fonts stand on one baseline with the same em, and the boxes are as wide as what is drawn. Name a `.ttf` or `.otf` file: raylib reads no `.ttc`. On raylib the glyphs are made when a text first has them (up to 2048 different characters of a font; the frame of a new character is slower), and the characters after 1279 that the fonts do have (`→`, `∑`, `—`) are drawn too instead of a question mark.

Soft edges: `aa.odin` makes anti-aliased rounded rectangles, rings, discs, lines of any width with round/square/butt ends and mitered joins, and Bezier curves as triangle lists whose edge vertices fade over one pixel (the fringe of NanoVG), written to a storage of yours (`AaMesh`). No shader and no texture: the glue draws the triangles with a color per vertex, in the batch that is open, so a window of soft shapes stays one draw call with its rectangles and text. `ui_default.FillRounded`, `RingRounded`, `Line`, graph cables and ports use it by themselves when the painter has a mesh (`glue_karl2d`, `glue_raylib`, `kit` do); for your own drawing: `ui_default.Polyline`, `Bezier`, `RouteLine`, `Disc`, `PolygonSmooth`. Notes and limits: `docs/ANTI_ALIASING.md`; the `smooth` demo shows them next to the plain shapes.

## The look: themes, fonts, icons
The default style follows **Baldr** (https://github.com/BuLEEto/Baldr, by Lee Fry and the Baldr contributors, zlib License): its colors, its corners, its typeface and its icons.
No code of Baldr is in this library; the numbers come from its theme generator and its pictures, and are credited in `default_style/default_style.odin`.
- `ui_default.THEME_DARK` and `THEME_LIGHT` are plain data (`painter.theme = ui_default.THEME_LIGHT`): the window, cards one step lighter, wells for fields, a surface above the
  cards for popups, the accent as a fill and as a soft fill, a focus ring, danger / warning / success, a shadow (a light theme needs it), state washes of 8 and 14 percent. Controls
  have corners of 8 pixels, cards of 12.
- `ui_default.ThemeFromAccent(color, dark)` makes a whole theme from one color (a brand color): the surfaces get a breath of its hue, the accent gets the lightness that reads in
  the mode, and every text is moved away from what it lies on until it has the contrast text needs (4.5 to 1 for labels, 7 to 1 for body text). The two constants are this
  generator run for a blue; a grey accent gives a grey theme that still warns in red. `ColorFromOklch`, `ColorToOklch` and `ColorContrast` are the color math under it. The
  generator is a port of Baldr's (`theme_from_seed`, zlib License), credited and marked as altered in `default_style/theme_make.odin`.
- Text is drawn in a `Face` of the painter: REGULAR, STRONG (the labels of controls, titles), ITALIC, MONO. The style sets the face, a glue draws it: `immediate_ui/kit` loads Inter and
  JetBrains Mono into the demo kit; a program on raylib or Karl2D calls `FontsLoad(&fonts)` and `PainterUseFonts(&painter, &fonts)` of the glue (or `PainterUseVectorFonts` when
  the text is drawn from outlines by the font library). A glue with one font draws every face in it.
- Icons are numbers (`ui.Icon`): the few the library names itself (FOLDER, FILE, CLOSE, CHECK, the chevrons...) and every Lucide icon through `ui_default.LucideIcon(.SAVE)`
  (the `icon_font` library of this repository: 188 icons as a font). `ui.UiIcon` shows one; `ui.UiButton(ctx, "Save", icon = ui_default.LucideIcon(.SAVE))` puts one before the name, a
  button with an icon and a hidden name (`"##settings"`) is a square. A painter without icons draws the file and folder pictures and the arrows with rectangles and triangles.
- A button is picked by the tag around it: `if ui.UiTagged(&ctx, "primary") { ui.UiButton(...) }`; "primary" (the accent), "secondary" (the soft accent), "outline", "ghost",
  "danger", none (a neutral fill). A slider or a progress bar with the tag "thin" is a line with a round handle. A text with the tag "title" is strong, with "dim" dim, with "mono"
  in the code face (`ui.UiTitle`, `ui.UiLabelDim`). A panel with the tag "popup" is a raised surface, with "flat" it has no shadow.
- The fonts and the icons have licenses that ask for their notices to go with a program: Inter and JetBrains Mono are under the SIL Open Font License (`assets/fonts/inter/Inter-OFL.txt`,
  `assets/fonts/jetbrains_mono/OFL.txt`), Lucide is ISC with a part under MIT (`icon_font/lucide/LICENSE`).

## Small widgets
`widgets_extra.odin`, after the gallery of Baldr: `UiSwitch` (a toggle as a track with a knob that slides), `UiBadge` (a word in a pill, colored by a `Tone`), `UiChip` (a choice
in a pill, with a check mark when it is on), `UiTag` (a pill with a cross: it tells whether the cross or the rest was clicked), `UiAvatar` (letters on a disc), `UiSegmented` (one of a
few options in one track), `UiBreadcrumbs` (the parts of a path, the index of the one that was clicked; with a width a long one wraps), `UiSpinner`, `UiTitle`, `UiLabelDim`, `UiCard` (a panel with a title), and
`UiInteract` (the pointer and the keyboard for an element the program declares itself: a row of an icon and texts that can be clicked).

## Markdown
`markdown.odin`: `ui_rich.UiMarkdown(&ctx, source)` shows a text written in Markdown as widgets: headings as titles, paragraphs that wrap, lists (bullets and numbers, nested by
indent), quotes with a bar, fenced code in the code face in a well, rules, tables (columns of the same width, a cell wraps and has its marks, the header is strong; `MarkdownTableCell` reads a cell). It reads the text again every frame, block by block (`MarkdownNext` is the reader, for a program
that wants the blocks itself), with no tree and no memory of its own: a note that is edited is shown as it is typed. Inside of a paragraph, an entry of a list and a quote the marks are styles (rich text, below); a heading is one text in the
strong face, its marks are taken away (`MarkdownInline`). No images, no alignment of the columns of a table. `ui_rich.UiMarkdown(&ctx, source, name)`: two views in one container need two names.

## Rich text
`richtext.odin`: `ui_rich.UiRichText(&ctx, name, "plain, **strong**, *italic*, `code` and a [link](address)")` is a paragraph that wraps at words with several styles in it. The
layout only knows texts of one style, so the widget breaks the lines itself for the width it had in the last frame (its first frame is a plain wrapped text) and declares a
row of texts per line: one text per run of a style, with the tags "strong", "italic", "mono" and "link" for the style to draw (the default style: strong face, italic
face, code face, accent with a line under it) and to measure in. `RichNext` reads a text piece by piece for a program that wants the pieces. With `max_width` it is as wide as its text up to that width (a bubble of a chat). A paragraph keeps one widget
state (its width) and one per link. A link takes the pointer (the hand cursor) and the keyboard focus; `address, clicked := ui_rich.UiRichText(...)` (and `ui_rich.UiMarkdown(...)`)
give the address of a clicked link, a part of the source: opening it is the program's.

## Date and time
`date.odin`: `ui_date.UiDateField(&ctx, name, &date)` shows a `Date` (day/month/year) and opens a month of days: arrows go a month back and on, a click on a day takes it. The
calendar math is in the library (`DateDaysInMonth`, `DateWeekday` with Monday as 0, `DateAddMonths`, `DateIsValid`, `DateFormat`). `ui_date.UiTimeField(&ctx, name, &minutes, step)`
is a list of the times of a day in steps (a combo: typing "07" finds the time); the time is minutes after midnight.

## Charts
`chart.odin`: `ui_chart.UiChart(&ctx, name, &view, series, kind, x_labels, size)` draws one or more series of points as a LINE, an AREA, BARs or a SCATTER. The axes pick round
numbers (`ChartStep`: 1, 2 or 5 times a power of ten), bars and areas stand on 0. The pointer finds the nearest point (a bar: the one under it), a click picks it, the arrows
of the navigation walk the points of the picked series; `hit, picked := ui_chart.UiChart(...)` tells the program. The `ChartView` is the program's (what is picked) and is what
the style draws from, so **the series and the labels have to live until the frame is drawn** (keep them in the state of the program, not in a local array of the proc that
declares the frame: the compiler warns about that). The default style draws the lines across with their numbers, the names of the x values, a legend for two series or
more, a ring around the hovered and the picked point with its value, in a palette of eight colors that people who do not see every color can tell apart (Baldr's, credited
in `default_style/chart.odin`). A style of your own draws with `ChartPlotRect`, `ChartPosition` and `ChartBarRect`.

## The gallery of Baldr, remade
`demo_common/demo_emoji.odin` is Baldr's 31_emoji as the `emoji` demo: a composer with an Emoji button that opens a picker in a popover (`UiMenu` with any content; the app sets `ctx.open_menu = 0` to close it), a skin tone, categories, recents, and the chosen emoji written at the caret with `UiTextInsert`. There is no color emoji font, so each emoji is drawn from shapes (circles, quads, triangles) by a CUSTOM draw proc: 25 of them (faces, hands that take the skin tone, symbols); the text holds a shortcode (`:thumbs_up~3:`) that the messages draw as the shape again, inline with the words.

**Colour picker modes.** `UiColorPicker` has a mode box under the swatch: Field (the square of saturation and brightness with a hue bar), HSV, HSL, RGB and OKLCH show a bar for each channel instead, with the alpha as a bar too. Every bar and the square are made of strips one screen pixel wide (the painter has no gradients: for the square the saturation is one layer of vertical strips and the brightness a layer of black strips over it, which is exactly brightness times colour), so there is no stepping. `ColorChannelColor` gives the colour of a strip, `ColorHslToRgb`, `ColorRgbToHsl`, `ColorOklchToRgb` and `ColorRgbToOklch` are there for a program with its own picker. OKLCH keeps the lightness, chroma and hue that the person set in the widget state, because a chroma that sRGB cannot show is lost in the colour.

**Many tracks.** `AutomationCompileAll` makes a plan for every track from one storage (`AutomationSegmentCount` sizes it), `AutomationRenderAll(plans, cursors, time, step, out, length)` fills one lane of a buffer for each plan (`AutomationRenderLanes` for lanes of their own memory), `AutomationValuesAt` reads every plan at one time. The caller owns the arrays and the cursors.

**Edit mode and saved styles.** `ui.UiEditMode(&ctx, true, panel_rect_or_id)` masks the ui for pointing: a press outside of the editing panel does not reach a widget (it is the pick), the element under the pointer is covered by an `EDIT_COVER` command at the end of the frame (above everything; the style draws it: `Theme.edit_overlay`, a veil of white of alpha 6 of 255, about 0.025, and `Theme.edit_selected` for the picked element), `ui.UiEditHover` / `UiEditPicked` tell which element (its `StyleKind`, rectangle, id and name). A program keeps `Theme`s through a `StyleStore` (`FileStyleStoreMake`: a folder of `<name>.style` text files, see `ThemeText` / `ThemeParse`; `MemoryStyleStoreMake` for a program without files). `immediate_ui/styles` has `dark.style` and `light.style` (`odin run tool/styles`); a copy named `current.style` (git ignored) is the look of every demo window. The editor of layouts and styles is `ui_editor/` (`odin run ui_editor/demo_raylib -- <folder>`). A program can give all widgets of a kind a layout of its own: `style.parts.layouts.toggle = SwitchLayout` (`ui.WidgetLayouts`, `ui_editor/README.md`).

**Timeline block renderer.** `AutomationRender` fills a block of the audio thread; its ramp and exponential loops are kernels per instruction set level (`timeline_automation_kernels.odin`), 3.8 to 5 times faster than the scalar loops on AVX2 hardware: `odin run tool/automation_bench -o:speed`.

**Curves on the timeline.** The handle of a CURVE or EXP segment sits where half of the change is done and is pulled along the segment: to the right the change is fast at the end, to the left it is fast at the start, the same for a segment that rises and one that falls. The other shapes keep the vertical handle (S curve: steepness; counted shapes: the count).

**Demos.** The menu names say what they are: `rebind controls` (a game's input rebinding, first), `baldr gallery`, `baldr examples` (the tabs of Baldr's examples), `baldr shell`, `baldr windows`, `baldr emoji`.

`demo_common/demo_windowing.odin` is the `windows` demo: Baldr's 23_chrome, 38_windows and 14_bar_applets. A window draws its own frame (title bar with `UiInteract`: drag, double click maximises; three grips resize; a press raises it by the order of the floating z indices), two windows read and write one state, and the bar holds applet slots that show a Restart button when their applet stopped. The windows are floating elements of one kit window, not windows of the operating system.

`demo_common/demo_shell.odin` is the `shell` demo: Baldr's desktop shell examples with the same widgets and plain data in place of a compositor: a control centre (round icon toggles, sliders whose icon follows the value and mutes, a segmented power mode, a Sound page), a launcher (a search field over results walked with the arrows while it keeps the focus, Ctrl+P pins, Shift+Delete removes), a dock (icons grow with the distance of the pointer, a download on one, marks under the running ones), a taskbar (windows with raise, minimise, maximise, close, titles cut with an ellipsis, workspaces), a desktop (icons that stay where they are dropped) and a clock applet with a calendar.

`demo_common/demo_gallery.odin` is the first page of Baldr's gallery (`examples/00_gallery`) with this library: the same cards (Buttons, Inputs, Menus, Choices, Project, Badges,
Date and time, Files), the same sample data, dark and light. Baldr is retained (a view builds a tree, messages change a state); here the page is declared every frame. What this
library does not do (frosted glass: the blur of what is behind a card) is left out. A second page shows every icon with its name. Its script finds the widgets by their rectangles of the last frame
(`ui.UiElementRect`, `kit.ClickAt`), because the page is laid out by the widths of its texts.

## Examples of Baldr, remade
`demo_common/demo_examples.odin` has eighteen of Baldr's examples, one per tab: `01_hello` (a counter: `if ui.UiButton(...) { count += 1 }` where the original sends a message to an
`update`), `04_controls` (check boxes, a switch and thin sliders that change the state of the program in place; the switch turns the page to the light theme), `03_scroll` (forty
cards in a scrolling region, a ghost button on each), `17_toasts` (raised cards at the top right that a click takes away: floating elements with `ui.UiInteract`) and
`02_theme_lab` (a page to judge a theme by: here its accent is picked by a tile or a hue and the theme is made on the spot with `ThemeFromAccent`) and `05_overlays` (a select,
a menu that opens from a button: `ui.UiMenu` inside of a button tag, tooltips, a card that takes a click while the cross in it keeps its own, a dialog) and `21_charts` (the
same numbers as a line, an area, bars and a scatter with `ui_chart.UiChart`) and `09_jobs` (three downloads with their progress while the page stays live: the original
runs each on a thread that posts messages, here a download is a number that grows with the time of the frame) and `19_markdown` (a text in Markdown and how it reads, side
by side, with `ui_text.UiTextArea` and `ui_rich.UiMarkdown`; the original is an editor that shows the styles while one types; its Stream button is `26_reply`: the note shown
as it arrives, some characters a frame; the buttons over the source are `08_rich`: Bold, Italic, Code, Link, Heading and List write their marks into the text) and `32_chat` with the bubbles of `29_styled_text`
(bubbles as wide as their text with styles inside, a list that stays at its newest message, a field that sends; the messages are one selectable text, which is
`27_conversation`; the panel tags "bubble" and "mine" of the default style) and `33_reading` (a page in Paper, Sepia, Dusk or Night with its
controls in the same colors, inside of a window that keeps its theme: a section) `20_shortcuts` (shortcuts that are set by pressing them) `07_code` (the text area with a highlighter for Odin) and `37_custom` (a star rating made in the demo: the pattern for a widget of one's own, with
`ui.UiInteract`, an element of the kind CUSTOM whose draw proc uses `ui_default.PainterOf(ctx)`, and `ui.UiNavBlock` for the arrows it takes itself) `34_mentions` (a text whose `@` offers the files of a project) and `35_spring` (folders that open under a file that is dragged and held over them:
`ui.UiDragRest(&ctx, kind, seconds)` after a widget is true once when a drag has stood still over it) and `28_lines` (the overlays of an image editor in one
CUSTOM element: a selection in dashes that march, a crop frame with its thirds, a transform box turned with its layer; `ui_default.LineDashed`, `PathDashed`,
`PathLines`, `RectCorners` in `default_style/lines.odin`) and `25_terminal` (the output of a program in its colors, with a prompt). The texts
and the sample data are the originals'. Each has its part of the script and a stored picture.

## The demo of Dear ImGui, remade
`demo_common/demo_imgui.odin` is the layout of `ShowDemoWindow` (`imgui_demo.cpp` of ocornut/imgui): a window with a title bar and
a menu bar (Menu with submenus, Examples, Tools), collapsing headers (Help, Configuration, Window options, Widgets, Layout & Scrolling, Popups & Modal windows, Tables, Inputs & Focus)
and under Widgets the tree nodes Basic, Trees, Collapsing Headers, Bullets, Text, Combo, Selectables, Tabs, Plotting, Color, Multi-component, Querying status. What the
library does not have (multi-line text input, sortable tables, docking, drag and drop, resizing) is left out. Its script drives it with the keyboard only.

## Node graph
A retained model with immediate mode widgets. The graph is the program's data (`graph.odin`: `Graph`, nodes, ports, links, zip ties in fixed storage with checked handles,
no allocation; `GRAPH_NODES`, `GRAPH_PORTS`, `GRAPH_LINKS`, `GRAPH_TIES`, `GRAPH_EVENTS` are `#config`), the widgets (`graph_widgets.odin`) draw it and change it with the pointer.
```
if ui_graph.UiGraph(&ctx, "Audio", &graph, &view) {                  // the canvas: it pans, selects cables and ties, takes Delete
    for node in order[:ui_graph.GraphNodesByDepth(&graph, order[:])] {   // the front node last
        if ui_graph.UiGraphNode(&ctx, &graph, node) {                    // the title bar drags it; any widget fits in the body
            for each port: ui_graph.UiGraphPin(&ctx, &graph, port)       // dragging a pin draws a cable, letting go over a pin it fits connects
        }
    }
}
ui_graph.UiGraphCanvas(&ctx, "Audio", &graph, &view)                     // or all of the above in one call; `content` adds widgets to the nodes
ui_graph.UiGraphMinimap(&ctx, "map", &graph, &view)                      // the content span (nodes and view together) and the view in it; press or drag to move the view
```
- **Rules.** `GraphCanConnect` / `GraphConnect` answer with a `ConnectResult` (`OK`, `REPLACES`, `SAME_NODE`, `SAME_KIND`, `TYPE`, `DUPLICATE`, `FULL`, `CYCLE`). Defaults: an output goes to any
  number of inputs, an input takes one cable (a second replaces it, or is refused with `refuse_when_full`; `PortFlag.MERGE` takes any number, `.SINGLE` on an output limits it),
  data types must be equal (0 fits all), loops are refused (`allow_cycles` for feedback). The program replaces or extends them with `GraphRules` (`can_connect`, `types_fit`).
- **Tell the program.** Every change is a `GraphEvent` (`CONNECTED`, `DISCONNECTED` with a `DisconnectReason`, `NODE_ADDED/REMOVED/MOVED`, `TIE_*`, `DROPPED_ON_EMPTY`) that carries the handles and
  the `user` pointers of both ports, both nodes and the graph, so a handler needs no lookup: through `graph.on_event` right when it happens and/or `GraphPollEvent` (a ring, `events_lost` counts what was never read).
- **Data transition (audio, buffers).** A port keeps a doubly linked list of its links, so splitting (an output to many) and merging (an input with `MERGE`) are walked in link order without searching.
  `GraphOrder` gives an order in which every node follows what feeds it (stable, iterative, `OrderResult.CYCLE` names a loop). `GraphCompile` writes a flat plan into your arrays: steps in order, one binding per
  (port, buffer) with a merging input as several bindings in a row, and the number of buffers needed: a buffer is reused as soon as its last reader has run (never in place). The audio thread runs the plan, the
  UI thread edits the graph: compile again after an edit.
- **Cables.** The style decides how a cable runs (`GraphStyle`, `graph_style.odin`): `route_connected` and `route_dragged` make the route (a few cubic Bezier segments, one more than the ties it passes) and can differ
  (a straight line while dragging, right angles when connected), `pickup` (take the cable of a connected input, or start a new one), `draw_cable` / `draw_tie` draw. Each cable has a **rectangle** (`bounds`, default: the control
  points) that the draw loop and the hit test use as a broad phase, and a **distance function** (`distance`, default: the nearest of 16 pieces per segment, 0 on the cable) for the exact hit test; the same arithmetic in
  a shader draws a cable with a width or a glow (`CableSegmentPoint`, `CableSegmentDistance`, `CableFlatten`). Only cables whose rectangle meets the view are drawn.
- **Zip ties.** With the tie tool (`view.tool = .TIES`) a stroke across cables gathers them into a tie: a strap that every cable passes in its own lane (side by side, in the order the stroke met them) so a bundle
  of cables runs as a ribbon and comes apart after it. A tie is moved by its middle, turned by its head (steps of `rotate_snap` degrees), removed by a stroke across it or by Delete; a cable passes up to `GRAPH_LINK_TIES`
  ties, ties made later keep the lane order of earlier ones, and a tie without cables goes away. The idea follows the zip ties of the ComfyUI extension `comfyui-zip-ties` (MIT) and the Blender add-on
  `Zip-ties-for-Blender` (GPL-3): no code was taken from either.
- **Selecting and moving nodes.** Selection is a flag of the node (`GraphNodeSelect`, `GraphSelectClear`, `GraphSelectedCount`). Pressing a title selects that node alone, unless it is already selected: then a drag moves all selected nodes
  together, in the same frame (snapped to `GraphStyle.snap` at the end, one `NODE_MOVED` each). With `view.tool = .BOX` a drag on the canvas draws a rectangle that selects the nodes it touches. Delete removes the selected nodes
  (with their cables, events included), a cable or a tie.
- **Many nodes.** `GraphNodesByDepth(graph, order, &view)` leaves out the nodes that are known to be outside of the view: they are not declared, so they cost nothing in layout. Cables and ties are drawn from the model, and `GraphNodeMove`
  keeps the anchors of the pins right for a node that is not on screen (the offsets of the pins are measured while it is).
- **Zoom.** `GraphView.zoom` (`GraphViewZoom`, 0 is 1, `GRAPH_ZOOM_MIN` .. `GRAPH_ZOOM_MAX`): the wheel over the empty canvas zooms around the pointer. The nodes, their text and widgets are laid out once in canvas units and shown bigger or smaller
  (`Decl.zoom`, below), so everything inside of a node zooms with it; the model (`node.size`, `port.anchor`, `view.viewport`) stays in canvas units whatever the zoom. Cables, ties and the grid are drawn from the model at the zoom.
- **Minimap and view.** `GraphView` (plain data: the origin of the view, tool, selection) can be saved with the graph. `GraphMinimapTransform` gives a style the scale and the offset of the content span in its rectangle.
- A node is an absolute child of the canvas (`Decl.absolute`: out of the flow of its parent, placed at an offset from its top left corner, drawn and hit in declaration order, not a floating root), so the number of nodes is limited only by the elements of the `Storage`. Demo: `demo_common/demo_graph.odin`.

A node collapses to its title (`GraphNodeCollapse`, a double click on the title; `NODE_COLLAPSED`): its pins are not declared (`UiGraphNode` returns false for it) and its cables go to the middle of the edges of the title. A cable has a text (`GraphLinkLabel`, `LINK_LABELED`) that the style draws half way along it (`CableDraw.label`). A reroute point (`GraphRerouteAdd(graph, link, position)`) splits a cable into two through a small node (`node.reroute`: one input, one output, drawn as a dot with the two pins side by side, moved by dragging it); the color, `user` and label of the cable stay on both halves, the rules are asked first and the graph stays as it was when they refuse; with `view.reroute_on_double_click` a double click on a cable puts one there. A program that runs the plan passes the data straight through a node with `reroute` set.

Copy and paste (`graph_copy.odin`): `GraphCopy(&graph, &clipboard)` copies the selected nodes with their ports, the links that join two of them and the zip ties that gather only such links into a `GraphClipboard` that the program provides (fixed capacities `GRAPH_COPY_*`, it outlives the nodes and can be pasted into another graph); `GraphPaste(&graph, &clipboard, position)` puts the top left of the copy at a place, selects the new nodes and lets the rules decide for every link (a refused link is left out); `GraphDuplicate` does both with an offset. A pasted node tells it in its `NODE_ADDED` event (`copied_from`): a program that keeps data for a node (a plugin instance, its parameters) makes its own copy then, the `user` pointers are copied as they are. With `view.clipboard` set the canvas takes Ctrl + C, X, V (at the pointer) and D.

Undo and redo (`graph_history.odin`): `GraphHistoryInit(&history, states[:], &graph)` with storage the program provides (a ring of `GraphState` snapshots of nodes, ports, links and zip ties; a snapshot is large, so size `GRAPH_NODES`, `GRAPH_PORTS`, `GRAPH_LINKS` and `GRAPH_TIES` to the need), then `view.history = &history`: finished gestures and actions become steps (`GraphHistoryCommit` compares `graph.serial`, the count of changes) and the canvas takes Ctrl + Z and Ctrl + Y. The handles of what an undo brings back are the old ones; the program hears `RESTORED` and brings the data behind `user` in line.

Auto layout (`graph_layout.odin`): `GraphAutoLayout(&graph, origin, gap)` puts the nodes in columns by their depth from the sources, orders each column by where its inputs are (few crossings), centers the columns on each other and tells `NODE_MOVED` for every node that moved; a graph with a loop is left alone (false).

Docking (`dock.odin`): `Dock` is plain data (fixed capacities `DOCK_NODES`, `DOCK_PANELS`, no pointers into it, so it can be saved and loaded as bytes): a tree of splits whose leaves hold panels as tabs. `DockPanelAdd`, `DockPanelDock(&dock, panel, leaf, zone)` (`CENTER` makes a tab, `LEFT`, `RIGHT`, `TOP`, `BOTTOM` split the leaf), `DockPanelClose` / `DockPanelOpen`, `DockLeafOf`, `DockCheck` (the layout is consistent, for a loaded one). `UiDock(&ctx, "workspace", &dock, content)` draws it and calls `content(ctx, dock, panel, user)` for the panel shown in each leaf; a tab dragged over a panel shows where it would go (the middle or the nearest edge) and the move happens when the button goes up, after the frame was built. The handle between the parts of a split is dragged like `UiSplit`'s; `dock.serial` counts changes of the layout for a program that saves it. `DockPanelSetClosable` gives a tab a close button (`DockPanelOpen` brings the panel back, the program offers the way). Dropping a tab on the tab bar of a leaf puts it among the tabs at that place (a line shows where; `DockPanelInsert`), which also reorders the tabs of one leaf. A tab (or a title) let go where no panel takes it becomes a window of its own there (`DockPanelFloat(&dock, panel, position, size)`, `DockPanelIsFloating`); the title of such a window is dragged like a tab: let go over a panel it docks there, let go elsewhere it moves the window. A press on a floating window brings it to the front; a tab or title let go over another floating window is for nobody (nothing changes). A floating window is resized by its edges and corners like `UiWindowResizable` (`DOCK_FLOAT_MIN` is the least, the screen the most); its size and place are in the panel (`float_size`, `float_position`), so they are saved with the layout. Demo `dock` with screenshots.

## Audio controls
`widgets_audio.odin`: `UiKnob` (drag up and down, `KNOB_DRAG_PIXELS` for the whole range; wheel, navigation keys and a double click that sets the default also turn it), `UiFader` (stands up, the middle of the handle is at the pointer, `FaderHandleHeight`)
and `UiMeter` (a level and a peak mark that the program holds and lets fall, standing or lying). Each is one element with a style kind (`KNOB`, `FADER`, `METER`): value 0..1, the real number, its text, where the default is. Nothing allocates;
the scroll areas have a draggable scrollbar (the thumb keeps its place under the pointer, a press on the track centers it).

## Tree
`tree.odin`: a tree of rows that open and close (a file browser, an outline, presets in folders). The model is the program's, in fixed storage with checked handles (`Tree`, `TreeAdd` as the last child of a parent, `TreeRemove` with the subtree,
`TreeExpand`, `TreeReveal`, a node with `branch = true` shows an arrow before it has children). `UiTree(&ctx, "Files", &tree, &view, size, row_height)` shows the visible nodes (the children of open nodes) as a virtual list (only the rows in view are
declared): the arrow opens and closes, a click on a name selects, a double click or Enter activates (a branch opens too), right opens a closed branch or goes to its first child, left closes an open branch or goes to the parent, up, down, page up, page down, Home and End move.
`TreeView` tells what happened in the frame: `changed`, `activated`, `toggled` (the node that was opened or closed: a program that reads a folder when it is opened adds the children then, see the demo), and holds the selection (`selected`).
Several nodes: Ctrl and a click marks or unmarks one (the selected node is the first mark), Shift and a click marks the visible rows from the last node clicked, a plain click selects one again; `TreeMarked(&tree, out)` gives the marked nodes in the order of the tree (none marked: the selection is `view.selected`). A press on a marked node keeps the marks, so a drag moves all of them (the nodes under another moving node go with it; `view.moved_count`, `view.moved` is the first). Drag a row onto another: on a branch the middle half moves it in (as the last child, the branch opens) and the top or bottom quarter puts it before or after the branch as a sibling, on a file the top half is before and the bottom half after (a line shows where; `view.drop_zone`); Escape cancels; `view.moved` says which node moved (it is moved already: `TreeMove` is the model proc, it refuses to put a node under itself) and `view.can_drop` is the program's veto. The right button selects the node under it (the marks stay when it is one of them) and `view.context_node` names it for that frame: open a `UiContextMenu` there. F2 (the action `RENAME`, or `TreeViewRename` from a menu) edits the name of the selected node in place with the whole name selected: Enter keeps it (`view.renamed`, `TreeRename`), Escape drops it.
Icons: `TreeAdd(..., icon = .FOLDER)` draws a small picture before the name (a folder that is open shows `FOLDER_OPEN`); `Icon` has a few built in (folder, file, text, image, audio, drawn by the default style with rectangles) and the numbers from `Icon.USER` up are the program's, which its own style draws (a texture, a glyph of an icon font); `UiIcon(ctx, icon, size, color)` is the same picture as a widget. For more in a row set `view.row` to a `TreeRowProc`: the program declares what comes after the arrow (a badge, a visibility toggle, colored text) and calls `UiTreeRowDefault` for the usual icon and name. `TreeViewFilter(&view, text)` shows only the nodes whose name contains the text (any case) and the nodes above them, all open (`TreeVisibleFiltered` for a program with its own rows); the nodes themselves are not changed, an empty text brings the tree back. `TreeVisible` flattens the tree into rows for a program that wants its own row look (with `UiVirtual`). Demo: `demo_common/demo_tree.odin`.

## Inspector
`UiInspector(&ctx, "Inspector", size)` (`inspector.odin`) is a panel for looking at the ui while it runs: the tree of the elements of the last frame (kind, name, indented by depth, `Text` adds the text elements), what the buffers cost against the sizes of the
The tree opens and closes: a double click or Enter on an element with children leaves its children out (`[-]` open, `[+]` closed). **Commands** lists the draw commands of the frame in order (style kind or clip or zoom, rectangle, name or text: `InspectorCommands`), **History** plots the time to declare and lay out the frame (UiBegin to UiEnd), the elements and the commands of the last 120 frames; `UiInspectorView(ctx, commands, history)` sets both from a program.
`Storage` (elements with their peak, commands, text bytes, lines, roots, states, hits), the measure cache and the frame time, and picking: with `Pick` on (or `UiInspectorPick(&ctx)` from a key) a press outside of the panel does not click what is under the pointer, it selects
that element in the tree (marked on the screen with a `HIGHLIGHT` rectangle, the hovered one orange, the selected one blue); the details show its id, rect and hit kinds. The elements are copied at the end of a frame that declared the panel into a fixed table
(`INSPECTOR_ROWS`, 1024), so a frame without it costs nothing, and its own elements are left out. The details of the selected element show what its layout was told (the sizing of each axis, padding, gap, direction, the size it got and the least one, floating, absolute, zoom, clipping and scroll); `UiInspectorDetail` gives them to a program.
A filter field keeps the rows whose name, text or kind contain what is typed (the selected one stays), and the selection follows its element when the rows change (a filter, the texts coming in). `InspectorRows`, `UiInspectorSelected` give the data to a program. Demo: `demo_common/demo_inspector.odin`.
A `Context` is big now (about 300 KB: the tables of the measure cache, the inspector, the text area rows): make it a global or allocate it, as the `Storage`.

## Lists and tables of many rows
`virtual.odin`: only the rows in view are declared, the rest of the height is a spacer, so a hundred thousand rows cost the rows on screen. The program owns the data and the selection (`VirtualList`, `selected` is `VIRTUAL_NONE` for none).
`if ui.UiVirtual(&ctx, "Files", &list, len(files), 24, size) { for row in list.first ..< list.last { if ui.UiVirtualRow(&ctx, &list, row) { ...widgets... } } }`: a click selects the row under the pointer (`list.changed`), a double click or
Enter sets `list.activated`, up, down, page up, page down, Home and End move the selection while the list has the focus (they do not move the keyboard focus away), the view follows it, the wheel and the scrollbar scroll, a button inside of a row takes its own clicks.
With `table.cells = true` the keys work inside of a row: the cell of the selected row that is the current one (`table.cell`, a column) is marked while the table has the focus, left and right move it (by place, so it follows moved columns), up and down move the row and keep the column, a click sets both, and Enter or a double click sets `table.cell_activated` (the program toggles the value, opens its editor, ... in `list.selected`, `cell`); `cell_changed` says it moved. With `table.reorderable = true` a header can be dragged to another place (a drag is not a click: it does not sort; Escape drops it): the program declares the cells of a row by place, `UiTableText(ctx, table, TableColumnAt(table, place), ...)`, and `table.moved` tells the column that was dropped. A double click on the edge of a header sets `table.fit` to its column: the table declares only the rows in view, so the program measures its cells (`UiTextWidth`) and calls `TableFit(&table, column, widest)`. `UiTable` adds a header: a click on a column makes it ascending, descending, then none (`table.sort_changed`, `sort_column`, `sort_descending`: the program sorts its own list of row numbers), the edge of a header is dragged to resize the column (`TableColumn.width`,
never below `min_width`), `UiTableRow` / `UiTableCell` / `UiTableText` declare the cells at the width of their column. A table wider than its room scrolls sideways (the wheel with Shift, a sideways wheel, or the bar under the rows; the header goes with the rows, `UiTableScrollX` / `UiTableScrollSet`); `table.fill_last` makes the last column take
the room that the others leave, so a narrow table has no empty strip. Before the size of the view is known the first frame declares a fixed height worth of rows (or ten): give a table a fixed height when its rows have many elements
and the storage is small. A tree is a list of the rows that are visible: the program flattens its tree and draws the indentation and the arrow in the row. Demo: `demo_common/demo_table.odin`.

## Timeline
A retained model with an immediate mode widget, like the node graph. The model (`timeline.odin`: `Timeline`, tracks, clips in fixed storage with checked handles, `TIMELINE_TRACKS`, `TIMELINE_CLIPS`, `TIMELINE_EVENTS` are `#config`, no allocation) is the
program's: a clip has a start and a length in the unit of the program (seconds, beats, samples), a track keeps its clips and a `user` pointer. `TimelineRules.can_place` says where a clip may be (`TimelineRuleNoOverlap` is one), `min_length` the shortest.
Every change is a `TimelineEvent` (`CLIP_ADDED`, `CLIP_REMOVED`, `CLIP_MOVED`, `CLIP_RESIZED` with what it was before, `PLAYHEAD`, `EMPTY_DOUBLE_CLICK`, `TRACK_*`) with the user pointers of the clip, its track and the timeline, through `timeline.on_event`
and/or `TimelinePollEvent`. A program that plays the clips reads them in the order of their start (`TimelineTrackClips`, `TimelineClipAt`).
`UiTimeline(&ctx, "Arrangement", &timeline, &view, size)` (`timeline_widgets.odin`) draws a ruler (ticks at 1, 2 or 5 times a power of ten), the lanes, the clips and the playhead, and returns true when the person changed something: a press on the ruler puts the playhead
(and drags it), a press on a clip selects it (Shift adds or removes) and drags it with every selected clip to another start or track, the edges resize it, an empty lane pans, a double click on one is an event, the wheel zooms around the pointer
(Shift + wheel pans), Delete removes the selected clips, a locked track (`TrackFlag.LOCKED`) keeps its clips. `TimelineView` (origin, zoom in pixels per unit, scroll, playhead, snap) is plain data a project can save.
Ctrl and a drag over the lanes (or `view.tool = .BOX`, then a drag on an empty lane) draws a box that selects the clips it touches, live (Shift keeps the selection). Shift and a drag on the ruler makes a loop range (`view.loop_start`, `loop_end`, `loop_enabled`,
`LOOP_CHANGED` events): its edges are dragged on the ruler, the style draws it as a band (`RulerDraw.loop_x`, `loop_end_x`); a plain press on the ruler is still the playhead.
Copy, cut, paste and select all work while the timeline has the focus (Ctrl + C, X, V, A, the actions of the glue): `TimelineCopy` keeps the selected clips in the timeline (up to `TIMELINE_COPIES`, with where they were relative to the earliest one and the top track),
`TimelinePaste(timeline, time, track)` makes them again, the earliest at `time` (the playhead for the pointer), the top one on `track` (the lane under the pointer, else where it was), selected, each one through the rules. A pasted clip comes as a `CLIP_ADDED` event with `copied_from`,
the clip it is a copy of, so a program that keeps data for a clip can copy that data now (the `user` pointer is the same). Automation lanes: `TimelineAutomationAdd(timeline, "Cutoff", minimum, maximum, user = &parameter)` makes a track of points (`TimelinePointAdd`, `Move`, `Remove`, up to `TIMELINE_POINTS` for all of them; the value is kept in the range, clips cannot go on it) with events (`POINT_ADDED`,
`POINT_MOVED` with the old time and value, `POINT_REMOVED`, the user pointer of the track says which parameter). The program that plays it asks `TimelineAutomationValue(timeline, track, time)` (a straight line between points, or held until the next one with `track.steps`)
or the points in order (`TimelineTrackPoints`). The lane draws the curve through `TimelineStyle.draw_curve` (the points in view and one on each side, `CurveDraw`); a point is dragged in time and value (every selected point moves by the same part of its own range), a double
click on the empty lane adds one, Delete removes the selected points, a box (Ctrl) selects them with the clips. Curve shapes: the curve that leaves a point is `LINEAR`, `HOLD` (a step), `SMOOTH` (3x^2 - 2x^3), `CURVE` (Schlick's bias: fast first and slowing down, or slow first, by `point.curve` from -1 to 1) or `S_CURVE` (Schlick's gain: steeper or flatter in the middle):
rational functions with one division and no pow, exp or log, always monotonic, end points exact (`timeline_curve.odin`: `CurveEval`, `CurveCoefficient`, `CurveSegmentPoints` for a style). `EXP` is an exponential (`(e^(c x) - 1) / (e^c - 1)`, c up to 8: a factor of about 3000 between the end and the start): the way pitch and loudness are heard; the renderer takes one multiply a sample from an exact start every 64 samples. `HERMITE` has a tangent at each end (`TimelinePointTangents(in, out)`, 0 to `TANGENT_LIMIT` = 3 times the slope of the straight line: monotone, no overshoot, 0 and 0 is the smooth step): `((a x + b) x + c) x`, no division, evaluated like the other smooth shapes; its two handles are the control points of the Bezier curve (a third of the way along, at the height of the slope), dragging one sets the tangent of its point (`CurveHandles` for a style). The shapes that repeat (`STAIRS`, `SMOOTH_STAIRS`, `PULSE`, `TRIANGLE`, `WAVE`) take their count from `curve` (`CurveCount`: 1 at 0, 30 at the limit, growing with the square so the small counts are easy; below 0 a pulse starts high), the idea of the point types of
[TIME-12](https://github.com/tiagolr/time12) (GPL, only looked at; the code is not used). The ones with edges (STAIRS, SMOOTH_STAIRS, PULSE) are evaluated exactly per sample by the renderer (2 to 3 ns a sample); TRIANGLE is a ramp per run and WAVE anchored ramps inside of a run (about 1 ns a sample). The bend macro of a track (`TimelineTrackBend(rise, fall)`) is added to the curve of every CURVE and S_CURVE
segment that goes up or down (`TimelineSegmentCurve`), it is in the coefficients of the plan, so the renderer pays nothing for it.
Ctrl and a click on a point makes its curve the next shape, a handle in the middle of
a segment bends it (or sets the count) (`POINT_SHAPED` events with the old shape). `TimelineAutomationValue` and the drawing use the same functions as the audio renderer, so what is drawn is what plays.
For the audio thread: `AutomationCompile` makes a flat plan of segments (copy it while the person edits), `AutomationRender(&plan, &cursor, time, step, block)` fills a block: the segment is found by a cursor that only moves forward (a jump back is one binary search), everything a segment
needs is computed in the plan, HOLD and the stretches before and after the points are a fill, LINEAR is a ramp started again from an exact value every 64 samples, the curved shapes are evaluated exactly only every few samples (a 125th of the segment, at most 64) and ramped between,
so the error is a small part of the change whatever the length (2e-6 for linear, 2e-4 for the curved shapes, 3e-3 for a very strong bend, exact for segments shorter than 125 samples); `AutomationRenderExact` is the per-sample reference. Measured (48 kHz, blocks of 512, 60 segments, one core):
the block renderer costs 0.1 ns a sample (hold), 0.3 (linear), 0.4 (smooth, bias, S) against 62 ns for asking `TimelineAutomationValue` for every sample and 3.4 to 4.2 ns for the exact value of every sample from the plan with a binary search, about 150 to 650 times faster than the first; the cheap bias costs about a seventh of
a `pow` (0.95 ns against 6.6 ns including the loop). The ideas: [exp without exp()](https://musicdsp.readthedocs.io/en/latest/Synthesis/189-fast-exponential-envelope-generator.html) and its drift (re-anchor in chunks), [Schlick's bias and gain](https://arxiv.org/abs/2010.09714) (Barron generalizes them), sample accurate automation as a
target and a delta per sample ([JUCE forum](https://forum.juce.com/t/sample-accurate-parameter-automation/50277?page=2)).
Ctrl + C, X, V work on the selected points when no clip is selected (`TimelineCopyPoints`, `TimelinePastePoints`: at the playhead, on the lane under the pointer, curves with them); `view.value_snap` puts the values of dragged and added points on a grid of the lane. Alt and a drag of one of two or more selected clips stretches the clips and the selected markers from the end that is farther from the pointer: the starts and the lengths scale together (`TimelineClipsSnapshot`, `TimelineClipsStretch`, which always work from the snapshot; the rules decide for each clip, one that may not be there keeps its last place). Alt and a drag of the first or last selected point (of two or more) stretches the selection from the other end: sideways scales the times, up makes the far end taller (a rising wedge): `TimelinePointsSnapshot` and `TimelinePointsStretch`, which always work from the snapshot. Pattern tools on the selected points, with events like any edit
(`timeline_points_edit.odin`): `TimelinePointsFlip` (values upside down), `TimelinePointsMirror` (backwards, curves reversed with it), `TimelinePointsRotate(from, to, amount)` (around inside a range), `TimelinePointsRepeat` (a copy after the selection); in the widget they are Alt + I (`INVERT`), Alt + R (`REVERSE`), Alt + D (`REPEAT`) and Alt + Left / Right (`ROTATE_LEFT`, `ROTATE_RIGHT`: by the snap step, around the loop or the whole timeline) on the selected points. The bend macro of an automation lane is set by the control in its top right corner (two bars, the segments that rise and the ones that fall: drag up or down; shown while the lane is hovered or bent) or by the wheel with Alt over the lane (Shift: the segments that fall).
Undo and redo (`timeline_history.odin`): `TimelineHistoryInit(&history, states[:], &timeline)` with storage the program provides (a ring of `TimelineState` snapshots, the handle maps, so handles stay right), `view.history = &history`: finished edits become steps and Ctrl + Z, Ctrl + Y (Ctrl + Shift + Z) walk through them, a `RESTORED` event says that everything was replaced.
A clip with `locked` set can be selected and copied (the copy is locked too) but the widget does not move, trim, stretch, fade, mute, change or remove it; it is drawn without its colour, with a lock. The program can still change it.
`Modifier.ALT` is new in the input (the glues set it). Duplicate (Ctrl + D, the action `DUPLICATE`) puts a copy of the selected clips right after the last of them, on the tracks they are on, selected (it uses the copy of the timeline). Ctrl and the wheel make the tracks taller or shorter
around the pointer (`view.track_zoom`, `TIMELINE_TRACK_ZOOM_MIN` .. `MAX`; the time zoom stays); the style gets the heights already multiplied. Markers (`TimelineMarkerAdd`, `Move`, `Remove`, `TIMELINE_MARKERS`) are named points of time with events (`MARKER_ADDED`, `MARKER_MOVED` with the old time, `MARKER_REMOVED`): a flag in the upper half of the ruler and a line down through the tracks, dragged by the flag,
removed by Delete when selected; a double click on the ruler is a `RULER_DOUBLE_CLICK` event for the program to put a marker there. With `view.snap_to_edges` starts and ends of clips (the start or the end, whichever is nearer), markers, the loop and the playhead snap to the edges of other
clips, to markers and to the playhead when they are within `view.snap_pixels` (8), else to the grid. Lanes, clips, the ruler and the playhead are drawn by `TimelineStyle` procs (`timeline_style.odin`, default in `default_style/timeline.odin`) from the model, only what is in view, so thousands of clips cost the ones on screen. Demo: `demo_common/demo_timeline.odin`.

## Colors in a text area
`highlight.odin`: `ui_text.UiTextArea(..., highlight = ui_text.HighlightCode, highlight_user = &ui_text.HIGHLIGHT_ODIN)` draws the words of every row in view in the colors of what they
are. A highlighter (`ui_text.TextHighlight`) cuts a row into `ui_text.TextSpan`s, each with a tag; the area declares a text per span, placed by the same measure as the caret. The
default style has the colors of the tags `ui_text.SYNTAX_KEYWORD`, `_TYPE`, `_STRING`, `_NUMBER`, `_COMMENT` (`ui_default.SyntaxColor`). `HighlightCode` reads languages that
look like C or Odin by a `HighlightLanguage` (keywords, types, the marks of comments, the quote of raw strings). What goes over several lines (a block comment, nested
in Odin, a raw string) is carried from row to row in a `state` number: the area runs the highlighter over all rows once when the text changed and keeps the state of every
row with its cached rows, so a frame only asks for the rows in view. A string in quotes ends with its row. Nothing is allocated; at most `AREA_SPANS` (96) spans a row.

## The output of a program
`ansi.odin`: `ui_terminal.UiAnsiText(&ctx, output)` draws a text with the colors and styles its escape sequences ask for (what a compiler, a test runner or git writes): bold, dim,
italic, the 16 colors (`ANSI_COLORS_DARK` / `ANSI_COLORS_LIGHT`, or a palette of the program), the 256 colors and a color by its parts. `ui_terminal.UiAnsiLine` draws one line and
carries the style to the next (`AnsiState`): for a long log declare only the lines in view with it. `AnsiNext` is the reader, run by run, for a program that wants the
runs. The text is read every frame it is shown, nothing is kept or allocated. Bold and italic are the tags "strong" and "italic" on a text in the code face: the default style draws them in JetBrains Mono Bold, Italic and Bold Italic
(`Face.MONO_STRONG`, `MONO_ITALIC`, `MONO_STRONG_ITALIC`). A ground behind a run is a rectangle of the kind FILL, underline the tag "underline". Every other escape sequence (moving the cursor,
clearing) is skipped: `UiAnsiText` shows a log. A program that moves the cursor needs the screen below.

## A screen of cells
**Print by slices.** A program that writes a line at a time may call `AnsiScreenWrite` once per chunk: the cost is per byte and per control sequence, not per call (a cut letter or sequence is carried to the next call).

`ansi_screen.odin`: `screen := ui_terminal.AnsiScreenMake(cells[:], 80, 24)`, `ui_terminal.AnsiScreenWrite(&screen, bytes)` (in any pieces: an escape sequence or a letter may be cut between two
writes), `ui_terminal.UiAnsiScreen(&ctx, &screen)`. The caller owns the cells (`ui_terminal.AnsiCell`: a letter and its style), nothing is allocated. Read: letters (UTF-8, one cell each),
`\r \n \b \t`, the cursor moves (`A B C D E F G H f d s u`, ESC 7 and 8), erasing (`J K X P @`, an erased cell keeps the ground that is set), inserting and deleting lines
(`L M`), reverse index, reset, and the styles of `UiAnsiText`. Modes, titles and character sets are skipped. The lines that scroll off the top go to a history that the caller gives (`AnsiScreenMake(cells, columns, rows, history)`, a ring of rows: the oldest is lost
when it is full, `ESC [ 3 J` empties it); the wheel over `UiAnsiScreen` scrolls the view back through it (`AnsiScreenScroll`, `AnsiScreenFollow`, `AnsiScreenViewCell`), and
a view that is scrolled back stays on what it shows while lines arrive. A wide letter (`AnsiRuneWidth` is 2: Chinese, Japanese, Korean, emoji) takes two cells and is a text
of its own, two cells wide, so that what follows it stays on the grid; what goes with a letter (a combining mark, a joiner and the emoji it joins, a skin tone, the second half of a flag, the variation selector 16 that turns a heart into a picture) goes into its cell: `AnsiCell.extra0` and `extra1` (`ANSI_EXTRA`, 2 characters), and is drawn and copied with it. Writing or erasing over half of a wide letter
makes the other half an empty cell. Output is taken fast: printable ASCII runs fill a row in one loop and the rows of the screen are a ring (a scroll of the whole screen turns it and clears a row: no copy), 780 MB/s on long lines, 300 on `ls` like output, 430 with colors, 480 with cursor movement and erase, 290 with wide letters, on a 200 x 50 screen with a history, from a cell of 16 bytes (`odin run tool/ansi_bench -o:speed`). `AnsiRuneWidth` is the width of the Unicode data (`unicode_data.RuneWidth`); characters of ambiguous width (box drawing, Greek, Cyrillic, arrows, ...) are 1 unless `AnsiScreen.ambiguous_wide` is set. Clusters follow UAX #29 (`unicode_data.GraphemeBreak`). A full screen program (an editor, a pager) asks for the alternate
screen with `ESC [ ? 1049 h` (the older 47 and 1047 too): with room for a second buffer (`AnsiScreenMake(..., history, alternate)`) the two buffers swap places, the program
draws on a clean screen (1049 saves the cursor and the style) and the screen as it was comes back with `l`; while it is shown nothing feeds the history and the view
cannot be scrolled back (`AnsiScreenAlternate`). Without room for it the sequences are skipped. The cursor is a block over its cell. `AnsiScreenRow` gives the text of a row (a test, a copy). Selection of the cells is not done.

## Editing commands for a text
`textformat.odin`: what the buttons of an editor do to the text of a `ui_text.UiTextArea` or `ui.UiTextField` from outside of it. `ui_text.UiTextWrap(&ctx, id, buffer[:], &length,
"**", "**")` puts marks around the selection (around the cursor when nothing is selected, the cursor between them) and takes them away when they are already there;
`ui_text.UiTextLinePrefix(&ctx, id, buffer[:], &length, "- ")` does the same with a mark at the start of the line of the cursor; `ui_text.UiTextSelectionOf(&ctx, id)` gives the
selection. The widget gets the focus back, so the typing goes on, and the change is a step of its undo history.

## Selecting text that is read
`select.odin`: everything declared inside of `ui.UiTagged(&ctx, ui.TEXT_SELECTABLE)` (labels, wrapped texts, the paragraphs of rich text and Markdown) is one text to the
pointer: a press on it and a drag select from letter to letter, over lines and from one text into the next (the messages of a chat, the blocks of a page). The copy
action puts the selection on the clipboard (a new line between two texts, none between the runs of one paragraph), a press somewhere else or the cancel action lets it
go; `ui.UiTextSelected(&ctx)` gives the text, `ui.UiTextSelectionClear` lets it go. A press on a widget (a button, a link) stays the widget's and lets the selection go, except a press on a scroll bar, the header of a table or the edge of a column
(`ui.UiTextSelectionKeep`): the selection stays while the list is scrolled or the columns are moved. One selection for the
whole ui, kept as a text (its place among the elements of the frame) and a byte in it: right while the texts before it stay the same. A list that only declares its
rows in view (`UiVirtual`, `UiTable`) is told to the selection: `group := ui.UiSelectRows(&ctx, "log", count, row_text, user)` right before it and `if ui.UiSelectRow(&ctx,
group, row) { ... }` around the text of every row it declares. A place in a row is the row and a byte of its text, so it stays right while the list scrolls, and the rows
between the ends of the selection, in view or not, are copied from `row_text(user, row)` (the text of any row; valid until the end of the frame). A row may have several texts (a table:
`cells` of `UiSelectRows`; the selectable texts of a row are its cells in the order they are declared, in a `UiTableCell` the cell is the column, so the selection stays on
its columns when they are moved: give `cells` the number of columns and `row_text` the text of a column; a copy has the columns in column order) and `row_text(user, row, cell)` gives the text of one of them: a copy has
a tab between the cells of a row and a new line between the rows. With the id of the scrolling list and the height of its rows (`UiSelectRows(..., cells, scroll, row_height)`) Shift with the up and down arrows, the left and right arrows (over the border of a cell into the next cell, of a row into the
next row) and Page up and down also moves the end to rows that are out of view and scrolls the list to show it. A double click selects the word under the pointer (held and moved it goes on by words; a word that goes over the runs of a paragraph is one), a third click the whole text, held and moved by paragraphs (a label, or the
paragraph with all of its runs and lines). Shift and a click extend the selection to there; the select all action takes every selectable text (while the pointer is over the
text or a part is selected, and no text field is edited). The selection follows the pointer one frame behind. Shift with the arrows, Home or End moves its end by a letter, a line or to the end of its line (not while a text field is edited).

## Completion in a text area or field
`complete.odin`: `inserted, item := ui_text.UiComplete(&ctx, "Message", buffer[:], &length, items[:])` right before the `ui_text.UiTextArea` of the same name: after a trigger
(`@` by default) at the start of a word, the items that contain what was typed since are offered in a list under the caret (at most `COMPLETE_ROWS`, 8). The arrows
choose, Enter or a click writes the item in place of the typed word with a space after it, Escape closes the list for that word. The items that start with the word come
first, then those that have it at the start of a part (after a dot, a dash, a slash, an underscore, a space or at a capital), then the others, in the order of the items
within each; the part that matched is drawn in the strong face and the accent color (the range is in `cursor` and `anchor` of the DROPDOWN_ITEM). It is declared before the area because
it takes the keys of the open list out of the input, so the area does not move its caret or break the line by them. The items are looked through every frame the list
is open; `CompleteQuery` finds the word at the caret for a program that searches by itself. It works the same before a `ui.UiTextField` (Enter then picks and does not
submit, the arrows stay in the list). An inserted item is a step of the undo history of the widget.

## Shortcut field
`shortcut.odin`: `changed, listening := ui.UiShortcutField(&ctx, name, &chord, pressed, key_name)` is a shortcut that is set by pressing it. A click or the confirm key makes it
listen; the next key that goes down, with the modifiers held, is written into the `ui.Chord` (modifiers and a key number of the program). Escape lets go, Backspace
takes the shortcut away, the focus going elsewhere ends it. The ui does not know the keys of a framework: the program passes the key that went down in this frame
(`pressed`, never a key that only is a modifier) and a proc that names a key; `ChordFormat` writes "Ctrl+Shift+S". While `listening` a program keeps its own
shortcuts off. What the operating system takes for itself (Alt+Tab) never arrives: holding those off is the work of the window system, not of the ui.

## A list that is read
`ui.VirtualList.text = true` (a `ui.Table` has one: `table.list.text`): the list takes the wheel and the bar but not the pointer or the keys (no row is picked), so a press on a row is for the selection of text.
See the selection below.

## Themes: the program, and sections of it
A program has one theme, the one of its painter. What it changes of it is a proc, which it calls whenever it has chosen the dark or the light one:
```odin
MainTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {
    theme.max_radius = 4
    if theme.dark { theme.accent = {90, 160, 250, 255} }
}
MainTheme(&painter.theme, &style.metrics)       // before UiBegin
```
A section of the ui has another one with `if ui_default.UiThemed(ctx, WarningTheme) { ... }`: what is declared inside has the theme around it with the changes of `WarningTheme`, its colors, shapes and measures, its
controls and a popup declared there too. Sections can be in each other. `UiThemedAs(ctx, &theme)` takes a whole `Theme` the program has made (a page in sepia, a preview). Up to `THEME_SECTIONS` (16,
`-define:UI_THEME_SECTIONS`) different ones in a frame. `ui_editor/` writes both and changes which theme is where. It works through `Style.before_draw`, a proc the renderer calls before every draw command, and
`DrawInfo.section`.

## Measuring text
A text is measured with the tags it was declared in (`ctx.measure_tags`, `ui.UiMeasureHasTag(&ctx, "mono")` for a measure proc): the default style measures a "title" in its
strong face and a "mono" text in its code face, so they get the room they are drawn in and wrap where they should. A text area measures its lines the same way.

Every size of a text goes through a cache (`measure.odin`): a table of `UI_MEASURE_CACHE` slots (2048) in the context, found by a 64 bit hash of the bytes, the length and the font size, overwritten by a text that lands on the same slot (no growing, no aging).
A frame that shows the same texts as the last one calls the measure proc of the glue zero times. `UiMeasureCacheClear` forgets everything (a new font), `UiMeasureCacheScale(ctx, scale)` clears when the UI scale changed (`ui_kit.Begin` calls it; call it
yourself with the raylib and Karl2D glue when the scale can change), `UiMeasureCacheStats` gives the hits and the misses.

## Editing text
`UiTextField` has a selection (anchor and cursor in bytes: `WidgetState`, `DrawInfo.anchor` for the style): the pointer drags one, a double click takes a word, Shift with the arrows, Home and End extends it, Ctrl moves and deletes by words, typing and pasting replace it.
**Long text**: a text longer than the field moves to the left to keep the caret in view (`WidgetState.scroll.x`, `DrawInfo.scroll`; the style clips to the box: `DrawTextField` does), a click and a drag land on the character under the pointer whatever the scroll is, and a field that lost the focus shows the start of its text again. For a text that people read or paste (an invite code, an address, a token) use a `UiTextArea`: it wraps, scrolls and selects. **Read only**: `read_only = true` (`UiTextField` and `UiTextArea`) keeps the focus, the caret, the selection and Copy, and blocks cut, paste, typing, backspace, delete, Enter and undo: a text to be read and copied.
**Keys that repeat**: holding Backspace, Delete, the arrows, Home or End repeats like in any editor (after 0.4 s, 25 a second). The raylib and Karl2D glues ask their framework; the kit makes `Input.keys_repeat` itself (`demo_kit/input.odin`, `InputRepeat`, called by the runner after the scripted input, so a script that holds a key repeats it too) and `immediate_ui/kit` uses it for the editing keys and the directions and pages of the actions; Enter, Escape and Tab act once.
The rows of a text area (where its lines wrap) are kept from one frame to the next for up to `UI_TEXT_AREA_CACHES` areas (4): they are found again only when the text, the width, the wrap, the font size or the measure cache (a new font or scale, `UiMeasureCacheClear`) changed, so an area that is only shown costs a hash of its bytes and a copy of its rows.
`Input.modifiers` (Shift, Ctrl, the command key of a Mac is Ctrl) and the actions `COPY`, `CUT`, `PASTE`, `SELECT_ALL` (Ctrl + C, X, V, A; glues map them, and drop the typed letter when Ctrl is held) drive it.
Vector text (the font library, `odin_utilities/font`): `ui_raylib.PainterUseVectorText(&painter, &system)` and `ui_karl2d.PainterUseVectorText` draw the text of the ui from the outlines of a font (the Slug method or the Scanline Sweeper) instead of the framework's bitmap font, so text is sharp at any size and under the UI scale. `system` is a `font_raylib.TextSystem` / `font_karl2d.TextSystem` made after the window exists (`TextSystemInit(&system, font_bytes, .SLUG)`). The size of a text stays the height of its line, so the layout does not change (the glyphs are a few percent wider than raylib's bitmap font, which cuts every advance to a whole pixel). With the vector text of the glue the labels are batched: the text of a run of widgets is one draw call, drawn when a shape, a clip or the end of `UiRender` comes (`Style.render_end`, `Painter.flush`, `ui_default.PainterFlush`: a glue that collects something flushes in the procs that draw shapes). `odin run tool/vector_text` shows it on raylib. `PainterUseVectorFonts(&painter, &system, fallback, title)` after it adds the other faces of the style, the icons and, when given, a fallback and a title font: `demo_raylib/outline.odin` and `demo_karl2d/outline.odin` are the whole setup, demo `outline text` shows it (pictures `outline_text`, `outline_text_scaled`). `-define:DEMO_VECTOR_TEXT=slug` (or `scanline`) runs every kit demo with vector text, and `odin run ../demo_kit/tool/captures -- --karl2d --vector-text slug immediate_ui` checks the pictures (`demo_common/captures/raylib_slug`, `karl2d_slug`).

Accessibility (`accessibility.odin`): after `UiEnd`, `UiAccessNodes(&ctx, nodes[:])` lists what the last frame showed as nodes with a role (`TEXT`, `BUTTON`, `CHECKBOX`, `SLIDER`, `TEXT_FIELD`, `COMBO_BOX`, `TAB`, `DISCLOSURE`, ...), a name, the shown value, the state (`focused`, `disabled`, `on`, `selected`, `open`), the rectangle and whether Tab stops there, in the order of the layout; `UiAccessFocused` gives the node that has the keyboard, `UiAccessDescribe(&ctx, buffer)` writes one line per node (`button "Save" [focused]`). It is made from the draw commands and hit boxes of the last frame, so a frame that does not ask pays nothing. A screen reader bridge reads it, and so can a test or an agent that drives the ui by what it says and not by where it is.

Combo box (`widgets_combo.odin`): `UiCombo(&ctx, "Font", options, &selected, size, max_rows)` is a dropdown with a search field on top of its list: typing narrows the options to those that contain the text (`UiMatchText`, any case), up and down and Page up and down walk the matches, Enter or a click takes one, Escape or a click elsewhere closes it, and at most `max_rows` matches show (the wheel and the keys scroll the rest). It returns true when the choice changed; with `report_same = true` taking the chosen option again returns true too (reload a preset), Escape and a click elsewhere never do. `icons` gives each option a picture at the right end of its row (the box shows the text only). Only one list is open at a time, so its text is a fixed buffer of the context (`UI_COMBO_FILTER`). Demo `combo` with a screenshot.

Color picker (`colorpicker.odin`): `UiColorPicker(&ctx, "Tint", &color, &alpha, size)` is a square for saturation and brightness, a hue bar, an optional alpha bar, a swatch and the three channels as drag values; true in the frames the person changes the color. Tab reaches the square and each bar, and the arrow keys move the focused one. The picker keeps the hue and the saturation that were chosen in its state (a gray or a black has none in RGB), and takes a color that the program set meanwhile. `ColorHsvToRgb`, `ColorRgbToHsv`, `ColorToHex` and `ColorFromHex` (`#rgb`, `#rrggbb`, `#rrggbbaa`) are plain helpers. Style kinds `COLOR_FIELD` and `COLOR_STRIP` (the default style draws small cells: the painter has no gradients). Demo `color` with screenshots.

Undo and redo in text (`textundo.odin`): the text field and the text area that have the focus take Ctrl + Z and Ctrl + Y (Ctrl + Shift + Z). The history is the whole text after each edit, in a fixed pool of the context (`UI_TEXT_UNDO_BYTES`, `UI_TEXT_UNDO_STEPS`): a typed word is one step, a run of backspaces is one, a paste, a cut or a delete is one each. Another field getting the focus, or a text that the program changed itself, starts a new history; a text over half of the pool has none.

The clipboard: `UiClipboardSet` / `UiClipboardGet`; a glue that knows the system's connects it (`ui_raylib.ClipboardInstall(&ctx)`), without it the text stays in a buffer of the context (`CLIPBOARD_LOCAL` bytes), so copy and paste work inside of the program and in the tests.
Karl2D has no clipboard: its glue uses the local one. Pasted newlines and tabs become spaces (a field is one line).
`UiTextArea(ctx, name, buffer, &length, size, wrap)` is the same for several lines (`textarea.odin`): Enter makes a new line, up and down keep the column, Home and End go to the start and the end of a row (with Ctrl: of the text), page up and down move by the rows in view,
a selection runs over rows, the view follows the cursor and has a scrollbar. The rows are found each frame from the text and the width in a fixed table (`UI_TEXT_AREA_LINES`, 2048: a longer text shows its first rows) and only the rows in view become elements
(the line of text, the rectangles of the selection and the caret are absolute children), so a long text costs the rows on screen. Style kinds `TEXT_AREA`, `TEXT_SELECTION`, `TEXT_CARET`. `UiTextCursor` tells where the cursor is.

## Zoom of one container
`Decl.zoom` (0 or 1: none): the children of the container are laid out in logical units (the room they have is its size divided by the zoom, the origin is its top left corner) and shown `zoom` times bigger around that corner. Drawing goes through
`Style.zoom` (the default style moves its painter: `Painter.scale` and `Painter.offset`, the glue draws a point as `p * scale + offset`), hit boxes, `UiElementRect` and the pointer stay in screen space, so widgets inside need no change
(a slider still reads the pointer against its rectangle). A floating element attached to something inside of the container (a popup, a tooltip, a dropdown list) is laid out in the same logical units and shown zoomed with it (its root announces the zoom: `ZOOM_BEGIN` and `ZOOM_END` around it, the clip of an element outside of the zoom is converted); its rect is on the screen like every other. A scroll area inside of it keeps its offset in logical units, and the wheel moves it by a step of the screen (`WidgetState.zoom`), so it scrolls the same distance on the screen at every zoom. A zoomed container inside of a zoomed one is not zoomed again.

## UI scale
`ui_default.Painter.scale` (0 is 1) makes the whole ui bigger or smaller, for a high DPI screen or a setting for people who want it bigger. The layout and every style keep working in logical units; the glue does the rest at the two borders:
the painter multiplies every coordinate and size it draws (text is measured at the drawn size and the answer is divided, so the layout gets logical sizes) and the pointer and the screen size are divided
(`InputPoll(scale)`, `ScreenSize(scale)` of the raylib and Karl2D glue, `ui_kit.Begin` reads the painter). A style that draws through the painter needs no change (borders, radii and lines scale with it).
Pass `ui_default.PainterScale(&painter)` to the glue; the scale can change from one frame to the next. Demo: `demo_common/demo_scale.odin`.

A skin can have a size of its own: `scale = 1.25` in the style file (`Theme.scale`; 1 or no line: as it is, 0.25 to 4) makes text, controls and spacing a quarter bigger. It is multiplied with `Painter.scale`, so a program's own setting still works, and `ui_default.PainterScale` has both. Set the theme before `UiBegin`; a program that changes it while it runs calls `ui.UiMeasureCacheScale(&ctx, scale)` each frame (`ui_kit.Begin` does). Limits: a section with its own theme (`UiThemed`) keeps the size of the program, and the canvas of `ui_editor` shows layouts without it. Picture: `skin_scaled`.

## Layout of the folder
```
core files       package `ui`: common, id, element (types), context (Begin/End/state), layout (Clay port), widgets (+ _more, _extra, _combo), style, render, rounded, droplist, select, virtual, resize, text editing, nav, dragdrop, keymap, settings, icons, glyph, image, extension, ui_test.odin
widgets/<name>/ one package per family of widgets, `ui_<name>`, each with its own tests: timeline (timeline, automation, curve, grid, history, points edit, clip body, overview), graph (node graph, cables, layout, copy, history), audio (knob, fader, meter, pads, value bar, device cards, mixer fader, mod matrix, frequency graph, waveform, piano roll, scale picker),
                text (text area, highlight, completion, text format), rich (rich text, markdown), terminal (ansi, ansi screen), dock, tree, inspect (inspector), chart, color (color picker), date, picker (picker, dialogs), shortcut (shortcut editor, chords of the key map)
harness/        `ui_harness`: the fake font, storage and frame helpers that the tests of the widget packages share (tests only, not built for the web)
default_style/  the default style + Painter (themes, faces, icons), extra.odin (the look of widgets_extra)
kit/            Painter and input over demo_kit (the demos use it)         glue_raylib/, glue_karl2d/   Painter + InputPoll for a plain program
demo_common/    widgets, layout, styles demos with scripted input          demo_raylib/, demo_karl2d/   thin mains
```
The widget packages import the core (`import ui "../.."`), a core never imports a widget package: what a widget keeps in the context or in the style lives in an extension slot (`ui.UiExtension`, `ui.StyleExtension`, `extension.odin`), so the core stays free of widget types.
A program imports the families it uses: `import ui_timeline "../immediate_ui/widgets/timeline"` and calls `ui_timeline.UiTimeline(&ctx, ...)`; core widgets stay `ui.UiButton`. A style of your own for a family: `ui_graph.GraphStyleOf(&style).draw_cable = MyCable`, `ui_timeline.TimelineStyleOf(&style)`.
Run: `odin test .`, `odin test widgets/timeline` (one per family), `odin test demo_common` (the scripts click real widgets), `odin run demo_raylib`, `odin run demo_karl2d`.

## Testing the look
Three levels: `odin test .` (layout and behavior with a fake font) and `odin test default_style` (the default style draws a frame of every widget into a painter that only counts: both themes, with and without icons), `odin test demo_common` (scripted clicks on real widgets, headless) and screen captures:
The ui demos draw with Inter, JetBrains Mono and the Lucide icons (`immediate_ui/kit` loads them with `kit.FontLoad`; with `-define:DEMO_VECTOR_TEXT=slug` they are faces of the text system of the kit). The other demos of the repository draw with Fira Code, the font of every text of `demo_kit` that asks for no other.
`odin run demo_raylib -define:DEMO_TEST=true -define:DEMO_CAPTURE=true` compares frames with `demo_common/captures/<backend>/*.png`
(see `demo_kit/README.md`). `UiCommands(&ctx)` is the third way: assert on what the style would be asked to draw, without pixels.

## Settings and hotkeys
`ui.UiSettings(&ctx)` gives the `Settings` of a context (`settings.odin`): `double_click_seconds` (0.35, also the time of a triple click), `multi_click_limit` (3: a
triple click selects a paragraph; 2: a third quick press starts again; 1: no selection by double click), `drag_start_distance` (5 pixels) and `drag_rest_distance` (4),
`extend_modifier` (Shift: held with a click or an arrow it extends a selection). A program with a settings page writes them; the widgets read them every frame.

`ui_text.UiTextInsert(&ctx, id, buffer, &length, text)` writes a text at the caret of a text field or area from a button (an emoji picker, a snippet), with the caret after it and one undo step.

Hotkeys are a `ui.KeyMap` (`keymap.odin`): for every `Action` (accept, cancel, the arrows, page up and down, copy, paste, undo, rename ...) `KEYMAP_SLOTS` (4) bindings, any one
of which does it. A `Binding` is a device (`KEYBOARD`, `MOUSE`, `GAMEPAD`), a code (the program's own number for the key or the button) and `ctrl`, `alt`, `shift` that are
`ANY`, `YES` or `NO` (so Tab and Shift + Tab are two actions). `ui.KeyMapSet`, `KeyMapClear`, `KeyMapFreeSlot` and `KeyMapConflict` edit and check it; `ui.KeyMapActions` turns
the inputs that went down in a frame into `Input.actions`. The kit (`ui_kit`) keeps the table of every demo in `ui_kit.KeyMapOf()` and starts from
`ui_kit.KeyMapDefault()`, the keys that were fixed before: `ui.KeyMapSet(ui_kit.KeyMapOf(), .COPY, 0, {device = .KEYBOARD, code = u16(kit.Key.K), ctrl = .YES})`.
The raylib and Karl2D glues keep a table of their own (`ui_raylib.KeyMapOf()`, `ui_karl2d.KeyMapOf()`, in the numbers of the framework, the pad buttons included; the arrows and page keys repeat while held); all three start from `ui.KeyMapFromCodes`, so they begin alike. Their painters draw glyph textures: `ui_raylib.TextureRegister(texture)` / `ui_karl2d.TextureRegister(texture)` give the number for `ui.Glyph.texture`.

Pictures of the program (`image.odin`): `ui.UiImage(&ctx, {texture = number, size = {640, 360}, name = "Preview"}, {240, 240})` shows a texture as big as fits into the room, in its own shape. The number comes from `TextureRegister(texture)` of the raylib or Karl2D glue (in the demo kit it is the `kit.Texture`); previews that come and go give theirs back with `TextureUnregister(number)` before the texture is unloaded (32 at the same time). Its corners are square; `corners = .THEME` makes them as round as the controls, `.ROUND` as round as possible (a circle for the face of a person), `.RADIUS` takes `radius`. The preview of `UiConfirm` and the banner of `UiWelcome` have the corners of the theme unless the picture says `.SQUARE` or another one. Picture: `pictures_corners`.
A large picture that is shown small (a logo of 1024 pixels in a dialog) is made with `ui_raylib.TextureSmooth(rgba, width, height)` or `ui_karl2d.TextureSmooth(rgba, width, height)`: the texture then has smaller copies of itself (`image_smooth.odin`), and thin lines and round edges stay whole. `ui.ImageMipmaps` makes the same copies for a glue of your own. Picture: `pictures_small`.
`name` is what `UiAccessNodes` tells about it. Limits: never bigger than its `size`, smoothed when it is shown much smaller only with a texture from `TextureSmooth`, the four corners alike, not interactive, an empty box with a painter that draws no textures.

Pictures of inputs (`glyph.odin`): `ui.UiGlyph(&ctx, glyph)` draws a keycap, a face button, a bumper, a trigger, a d-pad, a stick or a mouse button; `UiBindingGlyph` asks a
`GlyphProc` (binding to glyph; the kit has `ui_kit.GlyphOf`) and `UiBindingField(&ctx, name, &binding, pressed, lookup)` is the button of a rebinding page: it shows the picture,
a click makes it listen, the next input the program reports (`ui_kit.BindingPressed(&input)`) is the binding, Backspace takes it away, Escape lets go. A `Glyph` can carry a texture of the
program's own (`texture`, `source`): the style draws it through `Painter.draw_texture` (the kit sets it; `ui_kit.GlyphTextures[.FACE_DOWN] = {texture, source}` replaces the shape of a pad
button). The first example tab, Rebind, is a controls page of a game with two inputs per action (a key and a gamepad button), conflicts, a count of the actions done and the switch
that gives the face buttons pictures. The kit has gamepad input now: `kit.PadButton`, `Input.pad_down` / `pad_pressed` (the first pad, raylib and Karl2D), `kit.PadTap` in scripts.

## Known limits

- `UiContextMenu` is a popup at a point (the program opens it on a right click: the ui input has no right button yet): entries are `UiMenuItem`s, no submenus, no type-ahead, one at a time.
- `UiScroll` takes a lane of its own for the bar (right padding of the scrollbar width plus 2) from the frame after its content overflows. `UiScrollX` scrolls sideways (wheel, bar under it, same lane rule); it has no keyboard reveal and no two direction scrolling.
- Popups stay on the screen (`Floating.keep_inside`: they flip to the side with room, else are pushed in). `UiDropdown` makes the list wider than a box that is too narrow for its options, splits a long one into columns and scrolls them sideways when they are wider than the screen; `UiCombo` shows fewer rows; `UiDropList` keeps one column as wide as its widest option, on the side of the box with more room, and scrolls it (bar, wheel, keys) when it does not fit, with the arrow keys, Home, End, pages and Enter (a plugin window); `UiMenu` content is only moved, never split.
a text field edits one line of UTF-8 and scrolls it sideways (a text area has several lines, wrapped by words); a field fades the edges where its text is cut (the default style; no ellipsis), and a drag past an edge walks the cursor along the text;
an element that is declared after the floating element that names it as parent is not found (declare the parent first).

- **Settings and hotkeys** (`settings.odin`, `keymap.odin`): plain numbers and a table read every frame, nothing is saved and nothing tells the program that they changed; a double click is by time and place, not by the button; a binding is one input with modifiers (no sequences, no two inputs at once, no hold); two actions on one input both fire unless the program checks `KeyMapConflict`; a key that is not in the table does nothing (Backspace, Delete and the text keys of a field are `Input.keys`, not actions).

- **Pictures** (`image.odin`): never shown bigger than their `size`, smoothed when shown much smaller only with a texture from `TextureSmooth` (8 bits RGBA, not premultiplied, a third more memory, made once; a part of a shared texture gets a bit of its neighbors), all four corners alike and no border, round corners are not for a texture the kit holds upside down (`kit.TextureWrap(..., flipped)`), not interactive, an empty box with a painter without `draw_texture`; the glues hold 32 textures at a time.
- **Input glyphs** (`glyph.odin`): the strings of a glyph have to live until the frame is drawn; a glyph is one picture (no "Ctrl + C" made of two caps); textures only through a painter with `draw_texture` (the kit and the two glues, by a number from `TextureRegister`); the field takes one input and Backspace cannot be bound; a stick direction or a trigger axis has to be reported by the program as a button press; the kit reads the first gamepad only.

### Widgets

What the widgets do not do (yet): the same words are in the header of the source file of each (`Limits:`), and a limit that is lifted is changed in both places and
ticked off in `TODO.md`. Look here before relying on a widget for something it may not do.

- **UiMarkdown** (`widgets/rich/markdown.odin`):
  - no images, no HTML, no footnotes, no reference links or bare addresses as links, no language for a fenced block
  - a list is nested by two spaces of indent and is not checked (a list item holds one paragraph: no block of its own inside), a quote is its lines as text (no block inside)
  - a heading is one text in the strong face: its marks are taken away, not drawn; every column of a table is as wide as the others (its alignment, `:--` `:-:` `--:`, is kept)
- **UiRichText** (`widgets/rich/richtext.odin`):
  - marks: strong, italic, code, links; `~~strike~~` (the tag "strike"); no underline, no colors, no images
  - a link that is broken over two lines is two links with the same address; a run keeps the innermost `ui.DRAW_TAGS` (4) tags, so a paragraph inside of three tags loses the outer ones
  - lines are broken by the width the paragraph had in the last frame (the first frame is plain); a word wider than the line is not cut
- **selection of read text** (`select.odin`):
  - one selection for the whole ui; a text outside of a list is a place by its index among the elements, right only while the texts before it stay the same
  - a list needs UiSelectRows and a row_text proc (at most UI_SELECT_GROUPS, 8, lists in a frame); a row has a cell for each selectable text and a copy has a tab between them (columns in column order for a table)
  - a copy is cut at UI_SELECT_BYTES (4096); letters are runes (a mark or an emoji sequence is several); no right-to-left text, no menu; a finger selects like the mouse (a long press takes the word, and a round handle under each end of a selection moves that end: `TouchHandleBegin`, `TouchHandlesDraw`; no magnifier, no copy bar over the selection); the end follows the pointer one frame behind
  - no selection in an icon, an image or a text of a widget (a field has its own selection); Shift + arrows move the end of a selection by letters, lines and pages; a double click selects a word and a drag from it goes on by words, a triple click a paragraph and a drag from it by paragraphs
- **UiComplete** (`widgets/text/complete.odin`):
  - one trigger character, ASCII letters only match without regard to case, one match of the word in an item (the first) and a ranking by where it is, not by how often an item
  - is used; COMPLETE_ROWS (8) rows in view and at most COMPLETE_MATCHES (64) items that scroll with the arrow keys and the wheel
  - the list opens below the caret of the last frame, or above its row when it would not fit below and does; it is declared right before its field or area
- **UiShortcutField** (`shortcut.odin`):
  - one chord, no sequences; a modifier alone is not a chord; what the operating system takes (Alt + Tab) never arrives; no conflict check (the program does it, as the demo does)
  - the keys are numbers of the program: the ui has no key names and no layout of the keyboard
- **syntax colors** (`widgets/text/highlight.odin`):
  - HighlightCode reads languages like C or Odin by a table of words: no grammar, no language detection, a string in quotes ends with its row, numbers are a guess (digits and letters)
  - at most AREA_SPANS (96) spans in a row; the state of a row is one number, so it carries block comments and raw strings and nothing more; all rows are read again when the text changes
- **UiAnsiText** (`widgets/terminal/ansi.odin`):
  - SGR only: bold, dim, italic, underline, strike, hidden text, reverse video, the 16, 256 and RGB colors and the ground; no blink, no hyperlinks
  - it is a log: the cursor moves and clears are skipped, and the text is read again every frame it is shown (declare only the lines in view for a long one)
- **AnsiScreen** (`widgets/terminal/ansi_screen.odin`):
  - a fixed grid (no resize: make another screen and write the output again), no origin or wrap modes, no tab stops that are set; a scroll region feeds no history unless it is the whole screen
  - the width and the clusters come from the `unicode_data` library (Unicode 18: widths by the East Asian Width and the general categories, the cluster rules of UAX #29 including emoji sequences, flags, Hangul and Indic conjuncts), ambiguous widths are 1 unless `ambiguous_wide`, a cell keeps 2 characters besides its own (a family of four people loses its last two, a Thai syllable with a vowel and a tone fits), a cluster is joined only while the text arrives in order (a cursor move or a control character starts afresh), no right-to-left text, no shaping (a ligature or a conjunct is drawn as its code points, the font decides)
  - the history and the second buffer for the alternate screen are the caller's memory, and without the second buffer the alternate screen is skipped; a selection is by cells, a block of rows read in order (a press and a drag), by words (a double click, and a drag goes on by words) or by lines (a triple click), no mouse or paste modes, no cursor shapes or hiding
  - it only draws: nothing reads the keyboard or talks to a process; a cell is as wide as the code face's M, and a wide letter takes two of them whatever the font does
- **History view** (`history_view.odin`, `widgets/timeline`, `widgets/graph`): a name is at most HISTORY_LABEL_MAX (32) bytes and comes from the kind of the last event of a step; no thumbnails, no branches (a new edit after an undo drops the steps a redo would bring), no grouping of similar steps.
- **Timeline grid and strip** (`widgets/timeline/timeline_grid.odin`, `overview.odin`, `clip_body.odin`): one tempo and one time signature for the whole timeline (no tempo map), a beat is a quarter note, no triplet or swing steps. A section of the overview is made or removed, not moved or resized (remove and mark again), no rename in the strip, sections may overlap (the later one is on top), every clip is one block. A clip body has no velocity shading or pitch names, its waveform is mono peaks, a drum row has no names.
- **Piano roll** (`widgets/audio/piano_roll.odin`): notes do not collide (they may overlap, the same pitch may start twice at one time); no box selection, no cut, copy and paste, no undo (`roll.serial` grows with every change for a program that keeps its own history); the lane under the grid shows the velocities or one controller, held steps only (no curves, no several lanes); no triplets or swing grids; events are told when a gesture ends.
- **Frequency graph and waveform** (`widgets/audio/freq_graph.odin`, `waveform.odin`): a band is one biquad (no cascades, no dynamic or linked bands), the response ignores oversampling and phase, the spectrum is bins in dB that the program fills (no analyser inside), no zoom of the graph, no mid / side bands. A waveform is one channel (a stereo view is two views), its peaks are one level, no editing of samples, no fades or gain handles, markers do not snap.
- **Mixer and device widgets** (`widgets/audio/mixer_fader.odin`, `widgets_device.odin`, `widgets_valuebar.odin`, `mod_matrix.odin`, `scale_picker.odin`): the mixer fader range is fixed (-60 .. +6 dB), one stereo meter, the value cannot be typed (use `UiValueBar`), no pre / post toggle or loudness scales. A device card does not reorder itself, its header has no rename field, a track header has a fixed set of parts and no meter. A value bar is typed into one at a time (24 bytes), no unit conversion, a horizontal drag only, `changed` is true on every frame it moves. A mod matrix has one amount per crossing, 64 sources and 64 targets at most, no drag from a source to a target, no keyboard control of cells. A scale picker knows twelve tone scales, names with sharps only, no chord detection.
- **Pads** (`widgets/audio/widgets_pads.odin`): no keyboard control of the handles of a range slider (use two `UiSlider`s), the XY pad is 0..1 on both axes, the keyboard has no multitouch and its velocity is the height of the press, the step grid keeps one value per step and, with `details`, a length and a ratchet (up to 4) each: no ratchet timing or velocity shape.
- **UiPicker and dialogs** (`widgets/picker/picker.odin`, `dialogs.odin`): the match list holds at most PICKER_MATCHES (128) items, PICKER_ROWS (10) are in view; ASCII letters match without regard to case, no fuzzy matching of letters that are apart, no groups or headings between rows, an anchored picker does not flip above its anchor. Dialogs have one row of buttons (no wrap), one icon or picture beside the message, no picture in the progress dialog, no icon on a Close button, a welcome screen of at most WELCOME_RECENT (8) entries, preferences without search or "apply", one bar and one message in the progress dialog, a what is new window without images or "do not show again".
- **UiShortcutEditor** (`widgets/shortcut/shortcut_editor.odin`, `keymap_chords.odin`): one chord for a command, no sequences, no groups or headings (the list is flat), a conflict is shown and not refused, the filter matches the name only, at most SHORTCUT_EDITOR_ROWS (256) commands are shown; Shift is "any" for the text editing actions and "must not be down" for the others when a key map is carried over.
- **Themes of sections** (`default_style/theme_section.odin`): `THEME_SECTIONS` (16) different ones in a frame, one after that has the theme around it; the width of the scroll bars is the one of the program.
- **Lines** (`default_style/lines.odin`): dashes are cut at their ends, no round caps or joins on dashed paths; the pattern is by length along the path.
- **Skins** (`default_style/skin.odin`): the layout measures every text in the regular face (the context has one measure proc), so a much wider strong face overflows buttons that are sized by their text (give such a control a size); two sizes of fonts at most (a title font for the large texts, regular and strong only; a theme section has the title size of the program); one fallback font for all the faces, so its letters are not bold in a strong text, and letters taller than the line reach out of it; no right to left text and no joined letters (Arabic, Hindi); a program draws a `\n` inside of one text only without a fallback font; the icons are always Lucide; a style holds its font files only after `save_font_bytes` or the tool put them in, before that a moved skin takes its font files with it; a file that cannot be read or is not a font leaves the built in face.
- **Faces** (`default_style`): the vector text of the standalone glues has 8 faces for the ui; a face a glue lacks is drawn in the nearest one it has (`FaceFallback`).
- **Dates** (`widgets/date/date.odin`): the Gregorian calendar, Monday first, English month names; no time zones, no ranges.
