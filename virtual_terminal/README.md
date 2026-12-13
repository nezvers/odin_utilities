# virtual_terminal

## Build and run

Run from the folder of the library (`cd virtual_terminal`).

```sh
odin test . -strict-style -vet
odin check . -no-entry-point -strict-style -vet
odin run tool/dump -- <file> [columns rows]     # plays a file of terminal output and prints the screen as text
odin run tool/tmuxdiff -- [cases] [seed] [resize] # compares the emulator with a real tmux (WSL on Windows) on fixed and random streams
```

`VtDraw(&v, &screen, area, back)` draws the screen (or the history, `back` lines up) into the back buffer of a `tui.Tui`, with clusters (accents, flags, emoji sequences) and OSC 8 hyperlinks when both sides were given tables (`VtConfig.clusters`/`links`, `TuiConfig.clusters`/`links`).

`VtResize(&v, columns, rows, cells, scratch)` re-wraps (reflows) the lines when a scratch slice of `VtReflowScratch(&v)` cells is given. `VtClipboard(&v)` is what the program copied with OSC 52.

A terminal emulator without a window: it reads what a program prints (text, control characters, escape sequences) and keeps the screen as a grid of `tui.Cell` with a history of the lines that scrolled off. `terminal_ui` parses what a terminal sends (keys); `virtual_terminal` parses what a program sends. A multiplexer pane, a terminal program, or a test that needs to know what a program put on the screen is built on it. No allocation: you give it the memory.

```odin
import vt "odin_utilities/vt"
import tui "odin_utilities/tui"

cells: [2 * 80 * 24]tui.Cell                      // main screen and alternate screen
history: [80 * 1000]tui.Cell                      // 1000 lines of scrollback (a ring)
replies: [256]byte

v: vt.Vt
vt.VtInit(&v, {columns = 80, rows = 24, cells = cells[:], history = history[:], replies = replies[:]})

vt.VtWrite(&v, output_of_the_program)             // any chunking: a sequence or a UTF-8 character may be cut between calls
answer := vt.VtTakeReplies(&v)                    // device status / attributes the program asked for: write them to its input
text := vt.VtRowText(&v, 0)                       // or look at vt.VtCell(&v, x, y), vt.VtHistoryRow, vt.VtModes, vt.VtTitle
```

## What it understands
Printing with the delayed wrap of a real terminal, wide characters, UTF-8; C0 controls (BS HT LF VT FF CR SO SI BEL); `ESC` 7 8 D E H M c = > ( ) # 8; the window name `ESC k name ST` (`VtRename`, nothing is renamed by itself; `Vt.title_locked` keeps the title; `Vt.scroll_on_clear` saves a cleared screen to the history; `Vt.no_alternate` keeps programs off the alternate screen); CSI cursor movement (A B C D E F G H I Z ` a d e f), erase (J K X), insert and delete (@ L M P), scroll (S T), scroll region (r), tab stops (g), repeat (b), SGR with 16, 256 and RGB colors in `;` and `:` forms, DECSC/DECRC (also `s`/`u`), modes: wrap, origin, insert, newline, cursor keys, keypad, cursor visibility, alternate screen (47, 1047, 1049), mouse (1000, 1002, 1003, 1006), focus (1004), bracketed paste (2004), synchronized output (2026), cursor shape (DECSCUSR), modifyOtherKeys as asked (`Vt.extended_keys`, the owner encodes the keys), soft reset; replies to device attributes (DA1, DA2), status (5n) and cursor position (6n); OSC 0 and 2 (title), OSC 7 (the folder, `VtFolder`); tmux's passthrough (`DCS tmux;`, collected in `Vt.passthrough` for the owner); other OSC, DCS, APC, PM and SOS strings are read and ignored; the DEC line drawing character set.

Not yet: combining characters and grapheme clusters (zero width characters are dropped), hyperlinks (OSC 8) and the clipboard (OSC 52), colors queries, sixel and kitty graphics, DECSLRM margins, re-wrapping of lines on resize.
