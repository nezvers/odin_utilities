# tui: what is left

- [ ] (medium) Try `tool/demo` in a real cmd.exe, PowerShell and Windows Terminal window, and in a macOS terminal (human check, `(later)`).
- [ ] (low) A backend for our own terminal program once it exists.
- [x] (medium) A terminal multiplexer like tmux (plan: `docs/MULTIPLEXER.md`): `vt`, `pty` and `mux` with server and clients (`mux/tool/mux`); what it does is in `mux/README.md`.
- [x] (low) `mux`: `customize-mode` (no hooks or environment in it).
- [ ] (low) `mux`: `server-access`, tmux's list of other users allowed in (not there: the pipe and socket are for one user).
- [x] (low) `mux`: control mode (`-C`), with flow control and subscriptions; iTerm2 itself is not tried (a person with a Mac, `(later)`).
- [ ] (low) The extras of the multiplexer plan: pictures kept inside their pane, sessions shared over `p2p`, an `ai_messaging` channel or an agent in a pane.
