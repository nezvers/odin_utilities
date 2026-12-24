# terminal_ui/widgets: what is left

- [x] The widgets of hnoss that are not ported yet: checked 2026-12-19, every file of `references/hnoss/widgets` exists here (its `doc.odin` is a package comment only); `chart.odin` and `image_graphics.odin` are ours.
- [x] Widgets that must list themselves in `UiAccess`: checked 2026-12-19 by file, every drawing widget lists itself; `Box` was the last (role `GROUP`, name = the title without markup, `MarkupPlain`). The rest (`edit`, `text`, `tween`, `chart` helpers, `fuzzy`, `keymap`, `theme`) draw nothing of their own.
- [x] The file picker pages through a directory of any size in its fixed buffers (one pass a page, "↑ N more" / "↓ N more" rows load the neighbours); the filter and the extensions narrow the page shown, not the whole directory.
- [x] A left drag in a list, a table or a tree (ListSelectRows, so the file picker too; the tree has the same in its own code) moves the selection with the pointer and scrolls past the top or bottom edge.
- [x] The calendar and the date picker choose a day on the release: a drag over the days moves the cursor (within the month shown), a release off them chooses nothing.
- [x] The demo test plays the popups after the tour (select by click and keys, Esc, Help > About modal, a press outside, OK); passed 2026-12-24 in a Windows console and a Linux pty at 80x24.

