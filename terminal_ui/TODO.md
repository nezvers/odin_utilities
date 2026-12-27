# terminal_ui: what is left

- [ ] (medium) Try `tool/demo` in a real cmd.exe, PowerShell and Windows Terminal window, and in a macOS terminal (human check, `(later)`).
- [ ] (low) A backend for our own terminal program once it exists.
- [x] (medium) A terminal multiplexer like tmux (plan: `docs/MULTIPLEXER.md`): `virtual_terminal`, `terminal_multiplexer/pseudo_terminal` and `terminal_multiplexer` with server and clients (`terminal_multiplexer/tool/mux`); what it does is in `terminal_multiplexer/README.md`.
- [x] (low) `terminal_multiplexer`: `customize-mode` (no hooks or environment in it).
- [x] (low) `terminal_multiplexer`: `server-access`, tmux's list of other users allowed in (not there: the pipe and socket are for one user).
- [x] (low) `terminal_multiplexer`: control mode (`-C`), with flow control and subscriptions; iTerm2 itself is not tried (a person with a Mac, `(later)`).
- [ ] (low) The extras of the multiplexer plan: pictures kept inside their pane, sessions shared over `peer_to_peer`, an a private messaging program channel or an agent in a pane.
- [x] (medium) `ConsoleFontsTest` (`glyphs.odin`) checks only single character literals: scan string literals too (the frames of spinners and loading bars, borders written as strings), so a symbol in a string that Consolas or Lucida Console lacks after `BasicGlyph` is caught.
- [x] (low) `virtual_terminal`: `VtKeepCells` takes one slice of copied cells; a second holder (another view drawn from a pane's history beside copy mode) needs a short list of them, else a full table renumbers under it.
- [x] (medium) `terminal_multiplexer`: a `DaemonTest` step with a popup (`display-popup`) and a menu over the pane, so the bytes sent for those are compared by the mirror too (today: panes, resize, copy mode with history, clusters and links).
- [x] (low) `terminal_multiplexer`: what tmux shows of other users' clients: `list-clients` with `[user alice]` and the `readonly` flag, the formats `client_user`, `client_uid` and `client_readonly`, and `#{socket_path}`, so the owner can tell a guest the `-S` path.
- [ ] (low, later) `terminal_multiplexer`: try `server-access` on Windows with a second local account (needs an administrator to make one): only one user was tried there; Linux was tried with two.
