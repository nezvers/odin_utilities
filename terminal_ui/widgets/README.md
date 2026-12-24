# terminal_ui/widgets

## Build and run

Run from odin_utilities.

```sh
odin test terminal_ui/widgets -strict-style -vet
odin check terminal_ui/widgets -no-entry-point -strict-style -vet
odin run terminal_ui/tool/demo                              # a tour that uses a button, a list and a text input, in a real terminal
odin run terminal_ui/tool/demo -define:DEMO_TEST=true       # the same, driven by a script; report on stderr, exit code 0 or 1
```

From the folder `terminal_ui` the same commands are `odin test widgets ...` and `odin run tool/demo`.

Immediate mode widgets for the `terminal_ui` library: call a widget, it draws, handles its input and tells you what happened. No allocation; state structs and buffers are yours. Colors come from one `Theme`.

```odin
ui: widgets.Ui                                   // keep it where it is: it points into itself during a frame
widgets.UiInit(&ui, &screen)

widgets.UiBegin(&ui)
inner := widgets.Box(&ui, tui.TuiScreenRect(&screen), "[b]Hello[/]")
tui.TuiText(&screen, inner.x, inner.y, "inside the box", {})
widgets.UiEnd(&ui)
tui.TuiPresent(&screen)
```

## What is in it

The core:
- `ui.odin`: `Ui`, all the state across frames (focus, pointer, events, popups, clipboard); `UiBegin` and `UiEnd`.
- `theme.odin`: `Theme`, every color a widget uses, and `StylePatch`. `theme_presets.odin`: ready made themes.
- `text.odin`: grapheme walking, cell widths, `TextDraw` and the `Pen` (styled, wrapped, aligned text, `[b red]..[/]` markup).
- `box.odin`: a titled frame that returns its inside.
- `tween.odin`: a value that eases toward a target on `ui.now`.
- `edit.odin`: the editing core shared by the text fields (caret, selection, clipboard, undo in a buffer of yours).
- `fuzzy.odin`: `FuzzyScore`, the ranking behind filters and the palette.
- `keymap.odin`: key bindings by action name, chords, rebinding, a list for a help page.

Input and choosing:
- `button.odin`: a button. `checkbox.odin`: checkbox, radio and toggle. `slider.odin`: slider and number field.
- `text_input.odin`: one line field (mask, placeholder, undo). `text_area.odin`: multi line field with word wrap.
- `select.odin`: a dropdown that opens over the rest. `menu.odin`: menu bar and context menus with submenus, mnemonics, shortcuts.
- `tabs.odin`: a row of tabs (keys, a click, a drag along the row, the wheel; titles wider than the row scroll the selected one into view, with ‹ › marks). `stepper.odin`: the steps of a wizard. `form.odin`: validation of a group of fields.
- `calendar.odin`: a month to pick a day from, the `DatePicker` field and the date helpers.
- `file_picker.odin`: a directory browser built on the list, any directory size in fixed memory, a page at a time (the one widget that uses `core:os`, not for the web).
- `palette.odin`: a command palette, a modal fuzzy search over commands.

Lists and data:
- `list.odin`: a scrollable, selectable list with a fuzzy filter. `table.odin`: columns with fixed, percent or weighted widths. `tree.odin`: a flat depth first tree with folding.
- `scrollbar.odin`, `scroll_view.odin`: a scrollbar and a viewport onto bigger content. `split_pane.odin`: two panes with a draggable divider.

Reading and showing:
- `paragraph.odin`: wrapped markup text. `markdown.odin`: markdown drawn from its source. `code_view.odin`: read only code with line numbers, a small highlighter and diff colors. `log_view.odin`: a streaming log that follows the tail.
- `gauge.odin`, `sparkline.odin`, `bar_chart.odin`, `graph.odin`, `heatmap.odin`: data displays (`chart.odin` is what they share). `canvas.odin`: a braille dot surface. `image.odin`: pixels as half blocks.
- `spinner.odin`: an activity indicator, with the 23 agent spinners of cli-kit and their verbs (`●··· Searching`). `status_bar.odin`: the one line bar of a screen. `key_hints.odin`: the `q quit · / search` bar and help page.

Loading art, a translation of [cli-kit](https://github.com/benjilx/cli-kit) by Ben Gordon (MIT; shapes and timings are his, `progress_art.odin` holds what they share). Every one draws at the time `elapsed` you give it, `ratio` is 0..1, `after` 0..1 is the moment after 100%:
- `loading_bar.odin`: `LoadingBar`, one line: 24 loading states (hearts, battery, pacman, fuse ...), 10 animals and the 12 bars of tqdm's `ascii` strings (`LOADING_BAR_TQDM`).
- `loading_toy.odin`: `LoadingToy`, two lines of braille: jingle bells, sleigh, toy train, trees, candy cane, snowfall, slinky, reindeer, fidget, presents.
- `text_effect.odin`: `TextEffect`, twelve ways for a line to arrive (typewriter, flip, decode, slide, unfold, squeeze, wave, fade, highlight, shuffle, glitch, rain).
- `download_waves.odin`: a download as water filling an area. `border_progress.odin`: the edge of an area is the bar (pair it with `tui.TuiTitle` for the percent on the tab).
- `heart_monitor.odin`: ping replies as a heart monitor, `HeartMonitorReadPing` reads ping's lines. `cat.odin`: a cat that sits, purrs, sleeps, meows and brings kittens. `subway_map.odin`: `git log` as a subway map (`SubwayParseLog`; the program runs git).
- `tool/showcase` shows them all moving.

Over everything:
- `modal.odin`: a dialog that dims the rest. `toast.odin`: messages that stack and expire. `tooltip.odin`: text that opens after the pointer rested.

Testing:
- `access.odin`: every widget lists itself while it is drawn. `script.odin`: scripted input and checks. `rig.odin`: a `Ui` on a memory terminal.

## Testing features

Every widget lists itself with `UiAccess` (role, name, text, rectangle, focused, selected, open ...), so a test or an agent finds things by what the screen says, not by where they are. `UiAccessFind(role, name)`, `UiElementRect(name)`, `UiAccessFocused` read the list, `UiAccessDescribe` prints a line per thing (`button "Save" [focused]`).

`script.odin` plays steps (`Wait`, `Key`, `Type`, `Paste`, `Click`, `ClickOn(role, name)`, `MoveTo`, `Drag`, `Scroll`, `Resize`, `Expect`, `WaitUntil`, `Capture`) through a `Player` that pushes events into the `Tui` before each frame. The program under test is unchanged and cannot tell a script from a person.

```odin
script := []widgets.Step{
    widgets.Wait(2),                                          // a frame of layout first: clicks need the rectangles of the last frame
    widgets.ClickOn(.BUTTON, "Save"),                         // by what the screen says, not where it is
    widgets.Type("hello"), widgets.Key(.ENTER),
    widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "saved") }, "the status says saved"),
    widgets.Capture("saved"),                                 // the screen as text against captures/saved.txt
}
report := widgets.ScriptRun(rig, script, draw_frame, &data)  // headless, on a UiRig; report.ok, report.failures (FailureMessage(&failure) reads one)
```

In a real program `widgets.PlayerFrame(&player, &ui, &data)` before `UiBegin` plays the script on any backend: `tool/demo` does it with `-define:DEMO_TEST=true`. Tests of a widget sit at the bottom of its file (`<Widget>ScriptTest` for the script level behavior).
