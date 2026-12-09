# tui: what is left

- [ ] (medium) Try `tool/demo` in a real cmd.exe, PowerShell and Windows Terminal window, and in a macOS terminal (human check, `(later)`).
- [ ] (medium) Widgets for amsg: a text input line (the `ai.LineEdit` logic on cells), a scrolling log region, a status line; then move `tool/amsg` onto the library.
- [ ] (low) A backend for our own terminal program once it exists.
- [ ] (medium) A terminal multiplexer like tmux (sessions, windows, panes, detach/attach, copy mode, key tables, status line) built on `tui` with extras of ours. Reference checkouts (git ignored, shallow, untrusted): `references/tmux` (the behavior to match: `cmd-*.c`, `layout*.c`, `window*.c`, `screen-write.c`, `input.c`, `tty-keys.c`) and `references/terminal` (Microsoft Terminal: ConPTY in `src/winconpty`, `src/terminal/parser` for a VT parser, `src/host`; read for Windows pseudo console support, its renderer is slow so only the ConPTY use is of interest).
