# tui/widgets

## Build and run

Run from odin_utilities.

```sh
odin test tui/widgets -strict-style -vet
odin check tui/widgets -no-entry-point -strict-style -vet
```

Immediate mode widgets for the `tui` library: call a widget, it draws, handles its input and tells you what happened. No allocation; state structs and buffers are yours. Colors come from one `Theme`.

```odin
ui: widgets.Ui                                   // keep it where it is: it points into itself during a frame
widgets.UiInit(&ui, &screen)

widgets.UiBegin(&ui)
inner := widgets.Box(&ui, tui.TuiScreenRect(&screen), "[b]Hello[/]")
tui.TuiText(&screen, inner.x, inner.y, "inside the box", {})
widgets.UiEnd(&ui)
tui.TuiPresent(&screen)
```
