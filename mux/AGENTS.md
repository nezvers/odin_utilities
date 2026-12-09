# mux: notes for agents

What is not obvious from the code. Rules for every library, commands and the map are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md. The plan it belongs to is `tui/docs/MULTIPLEXER.md` (this is its step 3, the layout tree; `vt` is step 1).

## Shape
- `layout.odin`: the tree (`Layout` over a caller slice of `LayoutCell`, indexes instead of pointers, a free list; `NONE` = -1), `LayoutSplit`, `LayoutClose`, `LayoutResizeWindow`, `LayoutResizePane`/`ResizePaneTo`, `LayoutSpreadOut`, and the layout strings (`LayoutDump`, `LayoutParse`, checksum). `layout_set.odin`: the presets of `select-layout`. A line by line port of tmux 3.6 `layout.c`, `layout-set.c`, `layout-custom.c` (the checkout `references/tmux36` holds those three files plus `cmd-resize-pane.c`, `cmd-split-window.c`: `references/tmux` is the master, which has floating panes and scrollbars and differs).
- Sizes are plain `int`, tmux uses `u_int`: where tmux relies on a wrap (the split size with `-b`, `NewPaneSize`'s maximum) the code does the unsigned arithmetic on purpose (comments say so).

- `pane.odin` (a `Pty` + `Vt` with their memory from one allocator, taken at open and at a size change, `PanePump` reads at most 64 chunks per call), `window.odin` (`Window`: layout + pane list + active pane, split/close/select/draw with borders; it must stay where it is, the layout points into it), `keys.odin` (`KeyBytes`, xterm encoding, tests). `tool/mux1`: one process, polls the keyboard 5 ms then the panes (no server, no select on both); `-t 5 -s 100x20 -i '...' -- cmd` runs on an in-memory screen and prints it (`\b` is Ctrl+B): the way to test it without a console.

- `command.odin`: the command language, as far as it exists. `CommandSplit` cuts text into words and commands (quotes, backslash, `;`, newline, `#` comments; caller storage), `ArgsParse(spec, args)` is tmux's `args_parse` (`-hb`, `-l10`, `-l 10`, `--`), `CommandRun/CommandRunText` run `split-window` (`-h -v -b -f -d -l size|N% -t`), `kill-pane` (`-a -t`), `select-pane` (`-L -R -U -D -t`), `resize-pane` (`-L -R -U -D N`, `-x -y`), `bind-key`, `unbind-key`, `detach-client`; `ResolvePane` takes `%id`, index, `+`/`-`, `{next}`, `{previous}`. `DEFAULT_BINDINGS` is the prefix table as tmux text. `CommandTmuxTest` holds layouts tmux 3.6 printed for the same commands. Not yet: `{ }` blocks, `%if`, `$VAR`/`~` expansion, options, other key tables, the other targets of `cmd-find` (sessions, windows, `{last}`, marks), `-Z`, wrap around when selecting a direction.

## Behaviors found by `tool/layoutdiff` (about 900 random cases of 14 to 20 commands passed)
- The pane list of a window (the order presets use, `list-panes`) is not the tree order: a split inserts the new pane after the target in the list (before with `-b`), a full size split (`-f`) puts it at the end (the start with `-b`). The caller keeps that list; `LayoutSelect` and `LayoutParse` take it.
- `resize-window` fixes the window size (`manual`): a layout string or a preset that makes the tree another size is followed by a resize back to it. Closing a pane fits the tree to the window again (a window made smaller than its panes need grows its tree back down when a pane goes).
- A preset makes the window as big as the tree needs when there are many panes.

## Tests
- `odin test mux -strict-style -vet` from odin_utilities; the strings in the tests are from tmux 3.6. `odin run tool/layoutdiff -- 150 <seed> 20` (from `mux`) needs tmux (WSL on Windows, `ODIN_WSL_DISTRO`): seeds 1 to 6 pass. Run it after a change to the arithmetic and turn a difference into a test.
