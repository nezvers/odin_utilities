# terminal_ui/widgets: what is left

- [x] The widgets of hnoss that are not ported yet: checked 2026-12-19, every file of `references/hnoss/widgets` exists here (its `doc.odin` is a package comment only); `chart.odin` and `image_graphics.odin` are ours.
- [x] Widgets that must list themselves in `UiAccess`: checked 2026-12-19 by file, every drawing widget lists itself; `Box` was the last (role `GROUP`, name = the title without markup, `MarkupPlain`). The rest (`edit`, `text`, `tween`, `chart` helpers, `fuzzy`, `keymap`, `theme`) draw nothing of their own.
- [ ] (low) The file picker lists a directory into fixed buffers and cuts at its capacity (`truncated`); a very large directory needs paging.
- [ ] (low) Mouse support inside the date picker popup is by cell; touch like drags (scroll by drag in lists) are not handled.
- [ ] (low) The demo test checks the first screens only; a second script for popups (select, menu, modal) in a real console.

