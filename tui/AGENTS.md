# tui: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md.

Terminal user interface: cells, a diff renderer, an input parser, backends. Built for `ai_messaging/tool/amsg` first (its typed line, output above it, a status line) and for a terminal program of our own later. Written from scratch; `references/hnoss`, `references/wncurses` and `references/PDCurses` (git ignored checkouts) were read for ideas, nothing is copied.

## Shape (like the platform interface of Karl2D)
- `tui.odin`: `Tui` (all state, caller owned memory: `TuiConfig` takes the cells, the output buffer, the event ring, the paste buffer; nothing allocates), `Backend` (a table of procedures `#all_or_none`, `state` is the backend's own struct), `TuiInit/TuiClose/TuiPoll/TuiNextEvent/TuiPushEvent/TuiResizeScreen`.
- `draw.odin`: drawing into the back buffer (`TuiClear/Put/Text/Fill/Box`, clip stack, `TuiRectCut*`, `TuiCursor`); `render.odin`: `TuiPresent` (diff of front and back, cursor moves, SGR deltas, frame sync, nothing written when nothing changed), `TuiEnter/TuiLeave` (the modes of the options), and a small terminal for the tests (`TestScreen`).
- `parser.odin`: bytes to events (UTF-8, control keys, CSI/SS3, kitty keyboard `CSI u`, modifyOtherKeys, SGR mouse, focus, bracketed paste; a lone Escape waits for `TuiParserFlush`, which `TuiPoll` calls when a read brought nothing).
- Backends: `backend_windows.odin` (`NativeBackend`, `TuiNativeBackend`: console API for keys, mouse, focus, size; escape sequences for output; `reports_keys = true` so the kitty protocol is not asked for), `backend_posix.odin` (termios raw mode with ISIG off so Ctrl+C is a key; a signal handler gives the terminal back when a signal still kills the program), `backend_memory.odin` (tests, headless frames, the model for a backend of our own terminal).
- `tool/demo`: a live tour, run in a real terminal.

## Rules
- A new backend fills every field of `Backend` (it is `#all_or_none`), feeds input with `TuiFeedBytes` (a terminal's bytes) or `TuiPushEvent` (events of its own), and must not allocate in `read`/`write`.
- A frame is `TuiClear` (or not), draw, `TuiPresent`. Cells hold a character and a style; a wide character is a HEAD cell and a TAIL cell, drawing over half of one blanks the other half (`Detach`). Zero width characters are dropped.
- Odin evaluates the bound of `for _ in 0 ..< f()` every round: keep a count in a variable when `f` has side effects.
- Widths come from `unicode_data.RuneWidth`, never a table of our own.
- Grapheme clusters (`cluster.odin`): a cell holds the first code point and, for a cluster of several, `Cell.cluster`, an index into the table the program gives `TuiConfig.clusters` (interned: equal index means equal cluster, so the diff compares cells as before; swept by `TuiPresent` when 3/4 full; without a table a cluster draws as its first code point). `TuiPutCluster` and `TuiText` draw clusters, `TuiClusterWidth` decides one or two cells (flag, skin tone, joiner sequence, VS16 give two), the renderer addresses the next cell by position after a multi code point cluster because a terminal may count its cells differently. Draw text with `TuiText`/`TuiPutCluster`, never rune by rune with `TuiPut` (that is for single characters such as box lines).
- Windows: output is VT only (Windows 10 or later, cmd.exe, PowerShell, Windows Terminal); an older console is refused with a reason. The old `WriteConsoleOutput` renderer (16 colors) is not written.

## Tests
- `odin test tui -strict-style -vet` from odin_utilities. Tests are at the bottom of the files they test: `ParserTest`, `DrawTest`, `RenderTest` (random drawing against `TestScreen`, which replays the written bytes), `WindowsInputTest` (windows only). A real console or a real Linux terminal is a human or pty check (`tool/demo`); `odin run tool/demo -define:DEMO_TEST=true` (VS Code task `Run demo test`) plays a `widgets.Player` script inside the demo's normal loop on any backend, prints the report to stderr and exits 0 or 1: it needs a real console (TuiInit refuses a pipe) but reads no real input, so it can run hidden (`Start-Process -WindowStyle Hidden`).
