# tui/widgets: notes for agents

Immediate mode widgets on top of `tui` (package `widgets`, imports `tui ".."`). A port of the widget set of hnoss (`odin_utilities/references/hnoss/widgets`, git ignored checkout, read as the reference of behavior and names of features, never copied line by line) rewritten for our rules. The user facing description is README.md; the rules for every library are in [../../AGENTS.md](../../AGENTS.md).

## Shape
- `ui.odin`: `Ui` (all the state across frames in one fixed struct, no allocation), `UiBegin/UiEnd`, focus (`UiFocus`, `UiFocused`, `UiFocusOrder`), pointer (`UiHover`, `UiHovered`, `UiPointerOn`), events (`UiNextKey`, `UiNextMouse`, `UiConsume`, `UiUnhandled`), popups (`UiOverlay`), clipboard (`UiCopy`, OSC 52), the frame's scratch line for pens (`ui.glyphs`).
- `theme.odin`: `Theme` (every color a widget uses), `THEME_DEFAULT`, `StylePatch(base, over)` (a default color in `over` leaves `base` alone, attributes add up).
- `text.odin`: `TextCluster` (grapheme walking), `TextCells`, `TextDraw`, the `Pen` (styled, wrapped, aligned text, `PenMarkup` reads `[b red]..[/]` tags), `MarkupWidth`.
- `box.odin`: `Box`. `rig.odin`: `UiRig`, a Ui on a memory terminal for tests. `stubs.odin`: placeholders for state that toast, tooltip and modal keep inside the Ui (the writer of those files deletes its stub).
- One widget (or a few that belong together) per file, named after the widget, tests at the bottom of that file.

## How a widget is written
- A widget is a procedure `Name(ui: ^Ui, area: tui.Rect, ..., state: ^NameState, options := NameOptions{}) -> (result)`: it draws, handles the events meant for it, reports what happened (`changed`, `clicked`, ...). The state pointer is the widget's identity for focus and hover. State structs are the caller's, zero value valid, and hold no allocations: a widget that needs memory (text, undo history, items, rows) takes a buffer or slice of the caller in its state or its arguments, and fails (returns false, cuts) when it is full. Never `make`, `append` to a `[dynamic]`, `new`, `context.allocator` or `context.temp_allocator` in a widget.
- Procedures are PascalCase named after the widget (`Button`, `TextInput`, `ListSelect`), types PascalCase (`TextInputState`), constants UPPER_CASE, enums UPPER_CASE members, locals typed `name: Type = value`, 4 spaces, `assert` for preconditions. Comments say why, not what. Private helpers get the widget's name as prefix (`ListRows`), because the whole package shares one namespace.
- Key events: `tui.Key{code, character, modifiers}`; Ctrl+A is `code = .CHARACTER, character = 'a', modifiers = {.CTRL}`; Shift+Tab is `.TAB` with `.SHIFT`. Mouse events carry `clicks` (1, 2, 3) on a left press. A paste is `tui.Paste{text}`; its text is valid for the frame only.
- Use `UiNextKey`, `UiNextMouse`, `UiConsume`; draw with `tui.TuiPut/TuiText/TuiFill/TuiBox`, `TextDraw`, pens (`PenBegin(ui.t, area, ui.glyphs[:], ...)`), clips (`tui.TuiClip/TuiClipEnd` around anything that must not leak). Widths come from `TextCells`/`TextCluster`, never `len`.
- Popups (a select's options, an open menu): register with `UiOverlay(ui, draw_proc, data)`, `data` is the widget's state. A modal sets `ui.modal_open`, a popup `ui.popup_open` (see `UiBegin`).
- Time: `ui.now` (a `time.Tick`), so tests can set it; an animation sets `ui.animating = true` while it moves.
- Windows, Linux, macOS and the web target: no `core:os`, no threads (a file picker is the one allowed `core:os`, behind `#+build !js`).

## Tests
- `odin test tui/widgets -strict-style -vet` from odin_utilities. Tests at the bottom of the file they test, `@(test)` procs named `<Widget>Test`, using `UiRig` (`new(UiRig)` on the heap): push events, `UiRigBegin`, call the widget, `UiRigEnd`, read rows with `UiRigRow`, cells with `UiRigCell`. Test what a user sees (drawn rows, styles of cells) and what the widget answers to keys and clicks, plus the edges: zero size area, text wider than the area, wide characters, an empty list, a full buffer.
