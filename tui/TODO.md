# tui: what is left

- [ ] (medium) Try `tool/demo` in a real cmd.exe, PowerShell and Windows Terminal window, and in a macOS terminal (human check, `(later)`).
- [ ] (low) A backend for our own terminal program once it exists.
- [x] (medium) A terminal multiplexer like tmux (plan: `docs/MULTIPLEXER.md`): `vt`, `pty` and `mux` with server and clients (`mux/tool/mux`); what it does is in `mux/README.md`.
- [ ] (low) `mux`: tmux's commands that are not there: `link-window`, `unlink-window` and session groups (`new-session -t`), `customize-mode`, `suspend-client`, `start-server`, `server-access`, `show-prompt-history`, `clear-prompt-history`.
- [ ] (low) `mux`: control mode (`-C`), which some terminal programs use to show tmux windows as their own.
- [ ] (low) The extras of the multiplexer plan: pictures kept inside their pane, sessions shared over `p2p`, an `ai_messaging` channel or an agent in a pane.
