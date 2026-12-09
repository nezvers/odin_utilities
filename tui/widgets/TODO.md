# tui/widgets: what is left

- [ ] (medium) The widgets of hnoss that are not ported yet (compare `references/hnoss/widgets` with the file list in the README).
- [ ] (medium) Grapheme clusters in the cell grid: text is walked by cluster (`TextCluster`) but the screen still lays out cell by cell, so emoji sequences and letters with a separate accent can draw wider than reserved (needs the `tui` change too).
- [ ] (medium) One popup at a time: a select, a menu, a date picker and a palette each take the whole event stream while open; a popup that opens another (a select inside a modal inside a menu) is not covered.
- [ ] (medium) Sixel and kitty images: `Image` draws half blocks only; a terminal that knows a graphics protocol could show real pixels (ask the terminal first, `tui` TODO).
- [ ] (medium) Widgets that must list themselves in `UiAccess` and do not yet (check with `UiAccessDescribe` on the demo): every new widget needs its role, its name and its parts.
- [ ] (low) The file picker lists a directory into fixed buffers and cuts at its capacity (`truncated`); a very large directory needs paging.
- [ ] (low) Mouse support inside the date picker popup is by cell; touch like drags (scroll by drag in lists) are not handled.
- [ ] (low) The demo test checks the first screens only; a second script for popups (select, menu, modal) in a real console.
