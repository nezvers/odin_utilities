# A terminal multiplexer on terminal_ui (tmux compatible, with extras)

Goal: recreate what tmux does as closely as possible (same commands, key bindings, options, formats, layouts, `.tmux.conf`), in Odin, on `terminal_ui`, then extend it with what `terminal_ui` gives. This note is the plan from reading `references/tmux` (master, with floating panes, protocol version 8) and `references/terminal` (Microsoft Terminal, read only for ConPTY). Both are untrusted, git ignored, shallow checkouts; nothing is copied, behavior is matched.

## What tmux is made of (file → job, sizes in lines)
| Part | tmux files | Job |
|---|---|---|
| VT emulator | `input.c` 4208, `grid.c` 2141, `screen-write.c` 3547, `screen.c`, `utf8.c`, `colour.c` | parses what a program prints (CSI, OSC, DCS, SGR, scroll regions, alt screen, modes) into a cell grid with history |
| Pane renderer | `screen-redraw.c` 2412, `tty.c` 3291, `tty-term.c`, `tty-keys.c` 2076 | draws panes and borders for a client's terminal, parses that terminal's keys |
| Model | `session.c`, `window.c` 3165, `layout.c` 2397, `layout-set.c`, `layout-custom.c` | sessions hold windows, a window holds a layout tree (`LEFTRIGHT`, `TOPBOTTOM`, `WINDOWPANE`, floating cells), a pane has a pty and a grid |
| Server and clients | `server.c`, `server-client.c` 3773, `client.c`, `proc.c`, `tmux-protocol.h` | one server process owns the ptys; `tmux` clients attach over a unix socket (`MSG_IDENTIFY_*`, `MSG_COMMAND`, `MSG_RESIZE`, `MSG_DETACH`...) |
| Commands | 63 `cmd-*.c`, `cmd.c`, `arguments.c`, `cmd-find.c` 1363 (targets `-t sess:win.pane`), `cmd-queue.c` | the command language, also used by key bindings, the prompt and the config file |
| Config | `options-table.c` 2292, `options.c`, `key-bindings.c` (324 default `bind` lines as command text), `format.c` 7416 (`#{...}`), `status.c`, `format-draw.c` | options by scope (server, session, window, pane), key tables (`prefix`, `root`, `copy-mode`, `copy-mode-vi`), formats |
| Modes | `window-copy.c` 8004, `window-tree.c`, `window-customize.c`, `mode-tree.c`, `window-clock.c`, `cmd-display-menu.c`, `prompt.c` | copy mode with search and selection, choose-tree, customize, menus, popups, prompts |
| Extras | `control.c` (`-C` control mode), `image-*.c` (sixel, kitty), `hyperlinks.c`, `cmd-pipe-pane.c`, buffers | |

## Decisions
1. **Rendering reuses tui.** Each attached client is a `tui.Tui` with a memory style backend whose output goes to the client's socket (the model `backend_memory.odin` already is). The server composes the panes and status line into that Tui's back buffer and `TuiPresent` sends only the diff, as tmux's `tty.c` does but with our renderer (frame sync, clusters, links, images). The client program is thin: raw mode, forward key, paste and size events, write what the server sends. (Done differently than first planned: the client parses its input with its own `terminal_ui` and sends events, because a Windows console gives events, not bytes.)
2. **A second parser is needed: the emulator.** `terminal_ui/parser.odin` parses input (keys, mouse). A pane needs the opposite machine, parsing a program's output into a grid (port of the `input.c` state machine, same states as the DEC ANSI parser of vt100.net). The grid stores `tui.Cell` (cluster and link ids per pane tables, or the client's), history as a ring (caller sized, no hidden growth), alt screen, scroll region, tab stops, saved cursor, origin and wrap modes, `DECSET` private modes (mouse 1000/1002/1003/1006, bracketed paste, focus, sync 2026, kitty keyboard), OSC 0/2 title, 7 cwd, 8 links, 52 clipboard, 133 prompt marks, and the replies a program expects (DA1, DA2, DSR, XTVERSION, kitty query) answered by the pane itself.
3. **Process model.** Server and client are the same program (`terminal_multiplexer`), as tmux. Socket: unix domain on POSIX; on Windows a named pipe or loopback TCP with a token (the way a private program does it). Protocol is our own, versioned (`PROTOCOL_VERSION`), shaped like tmux's messages so a control client can be added. One server per user and socket name (`-L`, `-S`).
4. **Pty.** POSIX: `posix_openpt/grantpt/unlockpt/ptsname`, `fork`, `setsid`, `TIOCSCTTY` (ioctl through a foreign declaration, `core:sys/posix` has no ioctl), `dup2`, `execvp`; resize with `TIOCSWINSZ`; `SIGCHLD` for exit. Windows: `CreatePseudoConsole` and `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE` are in `core:sys/windows`; `references/terminal/src/winconpty/winconpty.cpp` shows how conhost is started (pipes, `STARTUPINFOEX`, flags `INHERIT_CURSOR`, glyph width modes). ConPTY re-renders the child's screen through conhost, which is the slow and lossy part (it can reorder or redraw, drops some sequences): use it only to host child consoles, parse its output with our emulator, and probe the passthrough flag of newer Windows 11 builds at run time (fall back otherwise). Nothing else of Microsoft Terminal (renderer, UI) is of use.
5. **Command language first.** Parse commands exactly like tmux (`arguments.c`: flags with values, `{ }` blocks, `;` separators, `%if/%hidden` in config files, `$VAR` and `~` expansion) into a command list, run through a queue (`cmd-queue.c`: commands may wait, e.g. `run-shell`, `confirm-before`). Default key bindings are stored as tmux text, as tmux does (324 lines in `key-bindings.c`), so a `.tmux.conf` works as written. Target resolution (`cmd-find.c`: `=`, `!`, `+`, `-`, `{last}`, `{marked}`, session, window index or name, pane index) is its own module with tests.
6. **Formats** (`#{pane_current_path}`, conditionals `#{?x,a,b}`, comparisons, loops `#{W:...}`, modifiers `=N:`, `s///`, `m:`) are used by the status line, `display-message`, `list-*` and `-F`. tmux's `format.c` is large; implement the evaluator and then variables as needed, by the usage in the default config and common user configs.
7. **Layouts**: the tree with the same arithmetic as `layout.c` (borders take one cell, remainders to the last child, minimum pane size, `layout_resize_adjust`), presets `even-horizontal`, `even-vertical`, `main-horizontal`, `main-vertical` (and mirrored), `tiled`, custom layout strings with the checksum (`layout-custom.c`, so `select-layout` strings from tmux load), and floating panes as in master. Unit tests compare against numbers from a real tmux (see Tests).
8. **Memory strategy** (project rule: no hidden allocation): a pane's grid, history and pty buffers come from the server's arenas per pane lifetime (history lines as a ring of fixed capacity per pane, a `history-limit` that is a hard bound, not a growth), panes/windows/sessions in handle maps with generation (stable ids `%3 @2 $1` like tmux), per client frame buffers fixed at attach time and re-allocated on a size change only.

## What we add with tui (the extras)
- Widgets: `choose-tree`, menus, prompts, the status line, popups as `Modal`/`Popup` stack instead of hand drawn; mouse (click a pane, drag a border, wheel into copy mode, click window names) through the same `terminal_ui` events, with the `TuiMouse` toggle.
- Images (sixel, kitty graphics) through panes with `TuiRaw`, clipped to the pane; hyperlinks and cluster aware text kept in the pane grids (tmux needs workarounds for both).
- Scripted tests of the whole multiplexer with `terminal_ui/widgets` `Player` and the memory backend: no real terminal needed.
- Shared sessions between machines over `peer_to_peer` / a private messaging program channels (an attached remote client is just another client of the server; presence, read only attach), and amsg panes (a channel in a pane, an agent working in a pane).
- Faster paths where tmux is limited: diff based redraw per client with frame sync, a typed event queue instead of its libevent loop, SIMD scanning of plain text runs in the emulator.

## Order of work
1. `virtual_terminal` package: emulator + grid with golden tests (recorded outputs of `vttest`-like scripts and real programs, cell dumps compared). Biggest risk, everything depends on it.
2. `terminal_multiplexer/pseudo_terminal` package (POSIX and ConPTY), a `tool/ptyrun` that runs a command in a pty and prints its final grid (drives the emulator tests with real programs).
3. Layout tree and window model, with tests against tmux numbers.
4. Command language, targets, options, key tables, formats; `.tmux.conf` source.
5. Server/client, attach/detach, resize, multiple clients; a single window, then splits, then windows and sessions.
6. Status line, prompt, copy mode (selection, search, vi and emacs tables, paste buffers), choose-tree, menus.
7. Extras above.

## Tests
- Real tmux for comparison: WSL Ubuntu is installed here (`apt install tmux`), and the ARM64 VM. A differential tool runs the same scripted session in both (`send-keys`, `capture-pane -p -e`, `list-windows -F '#{window_layout}'`) and diffs the text and layouts.
- The emulator is checked cell by cell against recorded streams; layouts against `window_layout` strings from tmux; the command parser against `list-commands` and a corpus of config lines.
- Platform tests: pty on Linux x86_64 (WSL) and ARM64 (QEMU), ConPTY on this Windows machine (a hidden console is enough: no keys needed); macOS is checked with `--cross` only.

## Where it stands
Steps 1 to 6 are built: the libraries are `virtual_terminal`, `terminal_multiplexer/pseudo_terminal` and `terminal_multiplexer` (programs `terminal_multiplexer/tool/mux`, server and client, and `terminal_multiplexer/tool/mux1`, one process); Windows clients connect over a named pipe. What `terminal_multiplexer` does and does not do is in `terminal_multiplexer/README.md`, what is left in `terminal_ui/TODO.md` (control mode, a few commands, the extras of step 7).
