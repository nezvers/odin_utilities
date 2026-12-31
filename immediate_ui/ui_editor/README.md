# ui_editor: edit the layout functions of a program

## Build and run
```
odin run demo_raylib                        # opens the example
odin run demo_raylib -- <folder>            # opens the layouts of a project
odin run demo_karl2d -- <folder>
odin test . -strict-style -vet
odin test demo_common -strict-style -vet
```

<img src="demo_common/captures/karl2d/editor_container.png" alt="A container of the example is selected: its direction and the alignment of its children are changed in the inspector" width="480">

Opens the Odin source of a program, shows its layout functions with the real `immediate_ui` library while they are edited, and writes the changes back into the source. The program never needs the editor: its layouts stay compiled immediate mode code.

## A layout function
See `example/login.odin` and `example/settings.odin`. A comment marks what the editor may open:

- `//ui:layout` above a procedure `proc(ctx: ^ui.Context, s: ^State)`. It reads what it shows from the state and writes results into it (`s.login = ui.UiButton(...)`). The logic of the program is elsewhere.
- `//ui:style` above a package variable with a style (`ui.BoxStyle`, `ui.TextStyle`, `ui.ButtonStyle`, ...).
- `//ui:shared` above a procedure `proc(parts: ^ui.PartStyles)`: the styles of all widgets of a kind. The program calls it once after it made its style. The editor writes it when a shared style is changed for the first time.

- `//ui:theme` above a procedure `proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics)`: what the project changes of the theme. The program calls it with the theme of its painter and the measures of its style (`ThemeStyles(&painter.theme, &style.metrics)`) whenever it has chosen a theme. The editor writes it when a value of the theme is changed for the first time (Edit, Theme, or the mark `theme`). A color is set for the dark or the light theme, the one the canvas shows (View, Light canvas); the rest for both.

Inside of a layout: calls of the widgets in the Add panel, calls of other layouts, `if` with an `else`, `for` over a list of the state, fields of the state, literals, comparisons, `!`, `&&` and `||`. Any other statement is shown as code and is kept as it is.

## The window
- **Canvas**: a click selects the part under the pointer (the label of a button), Escape its widget, then the container of it. Drag moves an element, the handles set its size, the wheel zooms, the middle button (or Alt and drag) moves the canvas. **Use** in the bar lets the widgets work instead.
- **Left**: the layers (drag to move, F2 to rename), what can be added, and the sample values the canvas shows.
- **Inspector**: direction, alignment, spacing, size and paint of the selected part. The mark at the end of a row says who gives the value: `reset` it is set here (a click takes it away), `shared` the style of all widgets of the kind gives it (a click goes there), `theme` nobody set it and the theme gives it (a click opens the theme at that value), `default` it is how a box is without it. A number is dragged, or typed after a click (Enter keeps it, Escape takes it back). It shows what the canvas draws, also when nobody set it. The small color beside a role leads to that color of the theme.
- **Menus**: File, Edit, Insert, View, Build, Help. Every change can be undone, over all files.
- **Problems**: what the program uses of a layout and does not get any more (a result that is read, an element that is looked up by name), with the file and line. Saving asks first when there is one. A build command (Project settings) shows its errors there too.

## Known limits
- The widgets of the core only: the families in `widgets/` cannot be added yet, a call of one is shown as code.
- The layouts of the library's own widgets cannot be opened. Their parts can be styled, not moved.
- In `//ui:theme` one field is set per line, with a plain value, for both themes or inside of `if theme.dark` / `if !theme.dark`. Other lines are kept and named in the problems.
- A file with a syntax error is not opened.
- Closing the window with its own close button does not ask about changes that are not saved; File, Quit does.
- Desktop only.
