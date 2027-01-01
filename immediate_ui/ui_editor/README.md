# ui_editor: edit the layout functions of a program

## Build and run
```
odin run demo_raylib                        # opens a copy of the example (my_example, kept; delete it to start again)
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
- `//ui:shared` above a procedure `proc(parts: ^ui.PartStyles)`: the styles of all widgets of a kind, and their layouts. The program calls it once after it made its style. The editor writes it when a shared style is changed for the first time.

- `//ui:theme` above a procedure `proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics)`: a theme, which is what it changes of the built in one. A project can have several. A color is set for the dark or the light theme, the one the canvas shows (View, Light canvas); the rest for both. With `theme^ = ui_default.THEME_LIGHT` (or `THEME_DARK`) as its first line it starts from that built in theme, whatever is around it: a light card in a dark program. With `MainTheme(theme, metrics)` under that, above the lines that set something, it has all of another theme of the package too, and follows it: the accent and the radius of the program in that light card.
- `//ui:theme_default` above `DefaultTheme :: MainTheme`: the theme of the whole program. The program calls `DefaultTheme(&painter.theme, &style.metrics)` whenever it has chosen dark or light, and never has to change that call: the editor changes the name behind it.

See `example/theme.odin`. The editor writes all of this itself when it is needed first.

## The layout of the widgets
A button is a layout function too: a box with a picture and a text. The library has one for each kind of widget (`ui.ButtonLayout`, in `part_style.odin` and `part_widgets.odin`), and a program can put its own in its place, for every button it has:

```odin
//ui:shared
SharedStyles :: proc(parts: ^ui.PartStyles) {
    parts.layouts.toggle = SwitchLayout         // proc(ctx: ^ui.Context, s: ^ui.ToggleState), see example/widgets.odin
}
```

In the editor select a widget and look at the row **Made by**: `edit` opens its layout. The library itself is never changed: the first time its function is copied into the project. The list chooses another one with the same state, `New copy...` makes one from what is there, `Built in` goes back to the library (the function stays in the source). **Edit, Layout of a widget** leads to all kinds, also to the ones that are not in the layout that is open. What a widget does stays in the library; the layout gets its state (`s.text`, `s.on`) and has one `ui.UiWidget` with the parts in it.

<img src="demo_common/captures/karl2d/widget_layout.png" alt="The layout of every button of the program: its label is an element of its own" width="480">

## Which theme is where
- **The whole program** has the default theme.
- **A section** of a layout has another one: `if ui_default.UiThemed(ctx, WarningTheme) { ... }`. Inside of it everything has the theme around it with the changes of `WarningTheme`. In the editor select an element, or the layout itself, and choose a theme in the row **Theme**; "New theme..." makes one for it and opens it; "The one around it" takes the section away.
- The compiler knows both, so a theme that is gone is an error of the build, and Problems says it before.

Inside of a layout: calls of the widgets in the Add panel, calls of other layouts, sections with a theme, `if` with an `else`, `for` over a list of the state, fields of the state, literals, comparisons, `!`, `&&` and `||`. Any other statement is shown as code and is kept as it is.

## The widget families
The widgets of `immediate_ui/widgets/` (knobs and meters, a chart, a color picker, dates, a tree, a timeline, ...) are in the Add panel under the name of their family. Adding one writes the import of its package (`import ui_chart "../../widgets/chart"`, beside the one of the library), the fields of the state it needs and the call; removing the last one takes the import away again. A family may have another name in the file, a call is known by what is imported.

<img src="demo_common/captures/karl2d/editor_family.png" alt="A layout with dates, a chart and a color picker, and a knob that was just added from the panel" width="480">

A field with a type of a family (`sales: []ui_chart.ChartSeries`, `since: ui_date.Date`) has a sample value on the canvas. The program fills its own: a `ui_chart.ChartView` starts with `ChartViewInit`, a `ui_tree.TreeView` with `TreeViewInit`, and a state with a `ui_tree.Tree` or a `ui_timeline.Timeline` in it is big: it belongs on the heap, not on the stack. See `example/dashboard.odin`, and `example/added.odin` for one of each.

## The window
- **Canvas**: a click selects the part under the pointer (the label of a button), Escape its widget, then the container of it. Ctrl or Shift and a click takes another element into the selection or out of it, and the right button opens the menu of what can be done with it, as in the layers. A drag that starts beside the elements draws a frame, which selects the widgets it touches and the containers that are in it as a whole; with Ctrl or Shift it starts anywhere and adds to what is selected. Drag moves what is selected (Escape takes a drag back), the handles set its size, the wheel zooms, the middle button (or Alt and drag) moves the canvas. **Use** in the bar lets the widgets work instead.
- **Left**: the layers (drag to move, F2 to rename, the right button for the menu of what can be done; Ctrl or Shift and a click selects several, which are then moved, copied, deleted, wrapped or changed together as one undo), what can be added (a click puts it in or after what is selected, a drag onto the canvas where the line shows; with a field to find it by its name or its group), and the sample values the canvas shows.
- **Inspector**: direction, alignment, spread, wrap, gap, padding, margin, size and paint of the selected part; only what does something for it is there (a line has no padding, and only a container has a gap: the one between the picture and the text of a button is in the layout of the button; a box of a widget with one part in it, as a button without a picture, has an alignment but no direction and no spread, one with nothing in it, as the knob of a slider, has none of them). The boxes follow CSS: the gap is between the children, the padding inside of the box, the margin around it, outside of its background. "Spread" puts the room that is left between the children (they have no alignment along the direction then), "Stretch" makes the children as wide as the column or as high as the row, "Align self" places one element whatever its container says, "Wrap" starts a new line when a row is full, and the switches `auto` under a margin let its sides take the room that is left: left and right for the middle, left alone for the right end. Under the width of the border and under the radius is a number for each side and each corner ("mixed" when they differ; the number for all takes their place), and the opacity is the one of the box with everything in it. A text has a face, a size, an alignment, a line height (in sizes of the text), a room between its letters, and what happens without room: it goes on, breaks between words or ends in dots. The mark at the end of a row says who gives the value: `reset` it is set here (a click takes it away), `shared` the style of all widgets of the kind gives it (a click goes there), `theme` nobody set it and the theme gives it (a click opens the theme at that value), `default` it is how a box is without it. A number is dragged, or typed after a click (Enter keeps it, Escape takes it back). It shows what the canvas draws, also when nobody set it. The small color beside a role leads to that color of the theme.
- **Arguments of a call** (the section "Element"): a switch, a number that is dragged or typed after a click, a choice, a text, and for a size the rule and the pixels of each side. What the call leaves out shows the default of the library, `reset` leaves an argument out again. What points at the state (the value of a slider, the names of a list, the mark of a menu item) is chosen from the fields that have its type; "New field" makes one in the struct of the state, "none" leaves the argument out. `=` beside a switch, a number or a text opens the same list, for what the program decides (`disabled = s.busy`); In a loop the fields of its element come first (`card.title`), "New field of card" puts one into its struct, and a widget that writes into the element makes the loop give it by reference (`for &card in`). "Plain value" writes out what it is now, and "Type source" is for anything else (`s.count > 3`).
- **Several elements**: a change in the inspector is one of all that are selected and have the value, as one undo. What differs says `mixed`. One side of a padding or one corner leaves the others of every element as they are. A size of the text is the one of the label in a button, a margin the one of the whole button. The name, the text and the field of the state stay those of one element.
- **One style for several**: "Use LOGIN for all 2" in the section "Style", or "Share one style" in the menu, gives the selected elements of a kind one style: the one of the element that is shown, else of the first that has one, else a new one. A later change of any of them is one of all. A style that nothing names any more is taken out of the source, and one undo brings everything back. "Make own style here" is the way back, also for several of those that share it.
- **Styles by name**: the list in the row "Name" of the section "Style" has the styles of the package that fit, for everything that is selected; the style an element had stays in the source. The open list marks the ones that nothing uses; its last entry deletes those, and **Edit, Delete unused styles** has them one by one, of every kind. Used is what an element, another style or any code of the opened folder names (a comment does not count); a program outside of that folder is not seen. One undo brings them back. **Rename...** changes the name everywhere ("primary button" becomes `PRIMARY_BUTTON`). When the program names the style, or the same word is something else too, nothing is changed and the place is told.
- **Elements that are not on the canvas** (a condition is false, a list is empty, a section is closed) have their style in the inspector all the same. It says what has to be true for the element to be shown, and **Sample values** leads to the values that decide it, when a value does. **Show it** puts the selected element on the canvas anyway, in the place it would have, without changing the sample values (an empty list shows one element); it goes again when something else is selected. A closed section, menu or folded card around it is open only for that time. It stays on for the next hidden element, and does nothing in Use. Select them in the layers.
- **Themes** (Edit, Themes, or a mark `theme`): the theme that is shown is chosen at the top, with its file and line under it. Changes are seen on the canvas at once and wait: **Apply** puts them into the theme (one undo, written to the disk by File, Save like every edit), **Cancel** (**Back** without changes) drops them. **Starts from** at the top of the panel chooses what the theme changes: the theme around it, or the built in light or dark one; **With all of** adds the changes of another theme of the project. **Apply as new...** keeps the theme as it was and makes another one with the changes. "Used in" lists where the theme is applied, a click goes there; "Make it the default" gives it to the whole program. **Rename...** changes the name everywhere it is used, **Delete** takes the theme out and gives its sections the theme around them (not for the theme of the program); both are one undo. File, Save applies what waits too.
- **Background for a few elements**: Edit, Wrap in a row or in a column puts one box with a style around everything that is selected in one container (elements with others between them come together at the place of the first), so fill, border and padding can be set at once. It has no name, so the paths of the elements in it (`UiIdPath`) stay. A `UiRow` or `UiColumn` of the source becomes such a box when something is set that it cannot say.
- **Menus**: File, Edit, Insert, View, Build, Help. Every change can be undone, over all files. Quit, the close button of the window, opening another project and reading again from the disk ask first when something is not saved; Escape with nothing left to go out of always asks.
- **Problems**: what the program uses of a layout and does not get any more (a result that is read, an element that is looked up by name), with the file and line. Saving asks first when there is one. A build command (Project settings) shows its errors there too.

## Known limits
- Of the families in `widgets/` the node graph, docking, the picker and its dialogs, the shortcut editor and the inspector cannot be added: they need procedures or children of the program. A call of one is shown as code. So is `UiOverview` of the timeline.
- A widget of a family has no style of its own: its arguments are changed, its colors are those of the theme. A struct among them (`card`) is typed as Odin source. The highlighting of a text area is not shown.
- The layout of a widget is one for all widgets of its kind, not for a single one. Containers, texts, pictures and conditions go into it; a widget that keeps a value does not, since the state of the widget has no field for it.
- The parts a text field, a plot or a family of `widgets/` draws itself cannot be opened.
- In `//ui:theme` one field is set per line, with a plain value, for both themes or inside of `if theme.dark` / `if !theme.dark`. Other lines are kept and named in the problems.
- A theme and the layouts that name it have to be in one package. A theme that a file without layouts or themes names is not renamed or deleted: the file is named, to change it there first. A theme that starts from a built in one has nothing of the theme of the program but its measures (text size, gaps), unless it has that theme in it ("With all of"). One theme can be in another, not two; that one may have a third in it. A section paints no background: give a box in it one (a card has it).
- Of CSS there are no columns that wrap, no `align-content` (the lines of a row that wraps share its height) and one color for all sides of a border. An opacity makes each drawing fainter by itself, not the box as one picture.
- A file with a syntax error is not opened.
- Desktop only.
