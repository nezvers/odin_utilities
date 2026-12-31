# ui_editor: edit the layout functions of a program

## Build and run
```
odin test . -strict-style -vet
```

Opens the Odin source of a program, shows its layout functions with the real `immediate_ui` library while they are edited, and writes the changes back into the source. The program itself never needs the editor: its layouts stay compiled immediate mode code.

**State: a proof, not an application yet.** Reading, showing and changing styles work and are tested; the window with the menus, the tree and the inspector is not there.

## A layout function
See `example/login.odin`. A comment marks what the editor may open:

- `//ui:layout` above a procedure `proc(ctx: ^ui.Context, s: ^State)`. It reads what it shows from the state and writes results into it (`s.login = ui.UiButton(...)`). The logic of the program is elsewhere.
- `//ui:style` above a package variable with a style (`ui.BoxStyle`, `ui.TextStyle`, `ui.ButtonStyle`).

Inside of a layout: calls of the ui library, `if` with an `else`, fields of the state, literals, comparisons, `!`, `&&` and `||`. Any other statement is shown as locked and is kept as it is.

Limits: `UiContainer`, `UiText` and `UiButton` only, no loops, no calls of other layout functions, no sizes or icons as arguments.
