# ui_editor: notes for agents

- The source is the only truth: an edit replaces bytes (`patch.odin`), then `DocumentRead` reads the file again and every node index and AST pointer is new. Keep a selection as a `Selection` (places in the tree), never as an index over an edit.
- Everything read from the source lives in `Document.arena`; texts of a frame point into it. So the editor only makes requests while it declares its widgets (`RequestProperty`, `problem_wanted`, ...), and `EditorFinish` draws first and carries them out after `UiRender`. `test_no_text_is_drawn_after_its_memory_was_freed` fails when that order breaks (a test fills freed memory; a window crashed about one time in ten).
- After an edit the canvas is laid out again at once (`changedLayout`): the inspector of the next frame reads its elements, which name nodes and styles.
- The styles the interpreter made are on the heap and are read by `UiRender`: `StylesForget` (also in `InterpreterInit`) only between frames.
- A new proc a layout may call is one row in `PROCEDURES` (`procedures.odin`) and its argument names in `argumentName` (`inspector.odin`). A container is opened there without its deferred close; `childrenRun` closes it.
- The tests of `ui_editor_test.odin` compare the compiled examples with the interpreted ones, element by element: a new feature of the interpreter goes into `example/` first.
- The app never keeps where a value came from: the part styles are looked up own, then shared, then theme (`part_style.odin` in the core), and the editor reads the origin from the literal (`provenance.odin`).
- `contract.odin`: a read of a result counts only through something that holds the state of the layout (`holdsState`), else a field of another type with the same name is reported.
- A request with a field name that is no property (`align_both`) must not be the name of one: `align` is a field of `TextStyle`.
- A demo or test opens nothing of the person: `Editor.no_disk` is on in a scripted run (random input would open and save files), the script turns it off for its own temp folder.
- More random play, split over programs: `odin test demo_common -define:RANDOM_SEED=100 -define:RANDOM_SEEDS=15`.
- Texts that are typed (`Editor.fields`) are on the heap one by one: the frame points into them, and a map moves its values when it grows.
- Numbers go through `numberTake`: a rounded `-0.2` is the zero below zero, whose bytes are not zero, so it was written as a value and the theme came back.
- A value nobody set is shown as it is drawn (`numberDefault`, `paddingDefault`): when the core or `default_style` changes a fallback, change it there. `theme.odin` names a field of the theme by its path (`theme.max_radius`, `metrics.gap`).
- Themes: `theme.odin` reads and writes them, `theme_panel.odin` is the inspector. A change of a theme is not an edit of the source: it goes into `Project.draft` (`ThemeDraft`), which `ThemeFunctionApply` puts over what the source says, for the canvas and the sections; `themeWrite` makes it one step of the undo and saves only that file. While a draft is open undo and redo are its own.
- `themeWrite` and everything else that changes a source runs after `UiRender` (requests and commands), never from a dialog or a button: "Save and quit" is a command for that reason.
- A section (`UiThemed`) is a container without an element and without a name: ids, names and layout look through it. `SectionOf` says when it belongs to one element only.
- What was learned from other editors: `docs/REFERENCES.md`.
