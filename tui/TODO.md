# tui: what is left

- [ ] (medium) Try `tool/demo` in a real cmd.exe, PowerShell and Windows Terminal window, and in a macOS terminal (human check, `(later)`).
- [ ] (medium) Widgets for amsg: a text input line (the `ai.LineEdit` logic on cells), a scrolling log region, a status line; then move `tool/amsg` onto the library.
- [ ] (low) A legacy Windows renderer with `WriteConsoleOutputW` (16 colors) for consoles without escape sequence support.
- [ ] (low) Hyperlinks (OSC 8), window title, cursor shape, XTVERSION and the kitty keyboard query (graphics, DA1 and cell size are asked), the same questions on the Windows console (its input is console events, the answers do not arrive).
- [ ] (low) Suspend (Ctrl+Z) and continue on POSIX; SIGWINCH to wake a long wait (the size is read after every wait now).
- [ ] (low) A backend for our own terminal program once it exists.
