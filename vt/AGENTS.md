# vt: notes for agents

What is not obvious from the code. Rules for every library, commands and the map are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md. The plan it belongs to (a tmux compatible multiplexer on `tui`) is `tui/docs/MULTIPLEXER.md`; this is its step 1.

## Shape
- `vt.odin`: `Vt` (all state), `VtInit` (caller owned cells, history ring, reply buffer), `VtReset`, `VtResize`, grid operations (`Print`, `ScrollUp/Down`, `LineFeed`, erase, insert and delete), history ring. `parser.odin`: the DEC ANSI state machine (`Feed`), C0 controls, ESC sequences, OSC, and the tests. `csi.odin`: CSI dispatch, SGR, modes, the replies.
- Cells are `tui.Cell` (same wide character convention: HEAD then TAIL, `Detach` rules), so a pane is copied into a `Tui` back buffer cell by cell. The grid is `columns * rows` in one slice, rows by `VtRow`; the alternate screen is the second half of the config's cells.

## Rules
- One `Vt` per pty, one thread. Nothing allocates in `VtWrite`; replies that do not fit in the reply buffer are dropped (nobody read them).
- The parser follows vt100.net/emu/dec_ansi_parser: CAN and SUB abort a sequence, C0 controls act inside a CSI, DEL is ignored, an ESC inside a string is the start of ST. An unknown final byte does nothing.
- Pending wrap: writing the last column does not move the cursor to the next line; the next printable does (every cursor movement clears it). Tests check it.
- Only a scroll of a region that starts at row 0 of the main screen feeds the history; `VtResize` that makes the screen shorter pushes the lines that no longer fit.
- A resize does not re-wrap lines (history lines keep the width they had; a different width drops the history). A multiplexer that needs reflow has to add it here.
- Behavior is matched to tmux (`references/tmux`: `input.c`, `grid.c`, `screen-write.c`): same replies (DA1 `ESC [ ? 1 ; 2 c`, DA2 `ESC [ > 84 ; 0 ; 0 c`). New behavior gets a test and, when unsure, is compared against a real tmux in WSL (`capture-pane -p -e`).

## Tests
- `odin test vt -strict-style -vet` from odin_utilities. Tests are at the bottom of `parser.odin` (they drive `VtWrite` with escape strings and compare rows, cells, replies).
