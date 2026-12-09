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
- `odin run tool/tmuxdiff -- 250 <seed>` (from `vt`) plays fixed and random streams through a real tmux (`cat` in a pane, `capture-pane -p`; WSL Ubuntu on Windows, `ODIN_WSL_DISTRO` to change it) and through `vt` and compares the six rows. Run it after any change to the grid, the parser or the sequences; a difference prints the stream, turn it into a test in `parser.odin` (`TmuxCornersTest`). Seeds 5, 8, 21, 31, 32, 77, 99, 123 pass (about 2000 streams). The reference is tmux 3.6 as installed (apt), not the master in `references/tmux`: they differ for IL/DL outside the scroll region (3.6 moves lines of the whole screen, with a quirk when the count is more than half the screen; master ignores the sequence), so follow the binary. Deliberate differences: the random streams have no tabs (tmux keeps a tab as a cell of its own, this emulator moves the cursor) and no wide characters where an erase starts on their second cell (tmux leaves the first half, this emulator blanks it so the grid stays valid for `tui`). Found by it so far: IL/DL keep the column, DECSTBM homes to the screen corner also in origin mode and a bottom of 0 is 1, CPR reports the absolute row, a bottom past the screen is clamped, DECSC keeps the origin mode.
- `odin test vt -strict-style -vet` from odin_utilities. Tests are at the bottom of `parser.odin` (they drive `VtWrite` with escape strings and compare rows, cells, replies).
