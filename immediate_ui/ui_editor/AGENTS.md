# ui_editor: notes for agents

- The source is the only truth: an edit replaces bytes (`patch.odin`), then `DocumentRead` reads the file again and every node index and AST pointer is new. Keep a selection as names (`NodePath`), never as an index over an edit.
- Everything read from the source lives in `Document.arena`. The styles the interpreter made are on the heap and are read by `UiRender`: `StylesForget` (also in `InterpreterInit`) only before a frame, not between `UiEnd` and `UiRender`.
- A new proc a layout may call is one row in `PROCEDURES` (`interpret.odin`). A container is opened there without its deferred close; `childrenRun` closes it.
- `test_the_editor_shows_what_the_program_shows` compares the compiled example with the interpreted one, element by element: a new feature of the interpreter goes into `example/` first.
- The app never keeps where a value came from: the part styles are looked up own, then base, then theme (`part_style.odin` in the core), and the editor reads the origin from the literal (`StyleField`).
- What was learned from other editors: `docs/REFERENCES.md`.
