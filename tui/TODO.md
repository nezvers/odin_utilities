# tui: what is left

- [ ] (medium) Try `tool/demo` in a real cmd.exe, PowerShell and Windows Terminal window, and in a macOS terminal (human check, `(later)`).
- [ ] (medium) Widgets for amsg: a text input line (the `ai.LineEdit` logic on cells), a scrolling log region, a status line; then move `tool/amsg` onto the library.
- [ ] (medium) Characters of several code points (grapheme clusters: emoji sequences, letter plus accent) as one cell group; `unicode_data` has the break rules.
- [ ] (low) A legacy Windows renderer with `WriteConsoleOutputW` (16 colors) for consoles without escape sequence support.
- [ ] (low) Hyperlinks (OSC 8), window title, cursor shape, a way to ask the terminal what it supports (DA1, XTVERSION, kitty keyboard query).
- [ ] (low) Suspend (Ctrl+Z) and continue on POSIX; SIGWINCH to wake a long wait (the size is read after every wait now).
- [ ] (low) A backend for our own terminal program once it exists.
