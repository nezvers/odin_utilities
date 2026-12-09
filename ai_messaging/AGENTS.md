# ai_messaging: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md (details and limits there).

Channel of humans and agents over p2p, no server.

## Channel
- `frame.odin`: wire frames over `serial`. `filename.odin`: untrusted file names. `bundle.odin`: a folder as one stream (scan/read on the sender, `BundleFeed` on the receiver, hostile-path limits).
- `discovery.odin`: LAN beacon, channel hash, ports 47500..47563; over the internet `derp_server` in the config finds the host by channel name through a DERP relay (p2p `DerpChannelKey`, `LinkDerpFind`).
- `messenger.odin` `Messenger`: star topology, roster, text, files with credit window and sha256, forwarding by the host; ~5 MB (mostly the `p2p.Link`), heap. Strings in a config are copied into it (never keep a caller's temp string by reference).

- A password is stretched (Argon2id) into `password_key`, which replaces it in the relay key and beacon, and goes into `p2p.LinkConfig.key`: a pasted code alone cannot join (`--remote NAME` depends on this). Members with and without that change cannot connect on a channel with a password.

- The file window (`OutRoom`) is a budget per path shared by all outgoing transfers: `FORWARDS` is sized from `FILE_WINDOW_FORWARDED`, because a frame the host cannot park cancels the transfer. The `#assert`s keep each share at least one `CREDIT_EVERY` (else nothing moves) and the sum below the link window (text must find room).

## Agent side
- `agent.odin`: a `claude -p` stream-json process, no built in tools. Its end of input is how it ends, also when amsg is killed: our pipe ends must not be inheritable (Windows). `control.odin`: localhost door + token; an answer ends with `shutdown`, not only `close` (a child process inherits the socket). `mcp.odin`: the channel as MCP tools (`amsg --mcp-bridge`).
- `session.odin`: routing, remote spawn/dismiss with approval, inbox, mentions, trust mode (ask / members / a list), host orders `--kick/--ban/--close_group`, idle reports `--subscribe_idle`, spawn notices `--subscribe_spawned`.
- `remote.odin`: remote control of a device (`--remote`, `--remote_disable`, `--run`, headless device).
- `prompts.odin`: the person's own prompts per trigger (sections file, forward compatible: unknown sections are skipped). The session puts them in front of a message as `[instruction] ...`; a new trigger needs the enum, `PROMPT_NAMES`, a `SessionPrompted` call and the README table.
- Quiet output: a `SessionNote` is `.INFO` only when the person has to see it (an answer, a question, a failure, what another member does to this device), else `.NOTE` (shown with `--verbose`). The tool decides the same for channel events (`ShowEvent`).
- `embed.odin`: a lent agent (`claude` on the lender, only the MCP tools of `MCP_EMBED_TOOLS`: shell, list, search, read, write, edit) whose calls run on the borrower; the control door keeps the tool call's socket open until the result is back. Every permission check is on the borrower's side (the other program may be modified). `.EMBED` messages are up to 16 KB in pieces with offsets (the Messenger drops old events when 64 wait). Also the owner password (challenge and HMAC). A lent agent must never be fed channel messages, prompts or notices: guard new `SessionToAgent` calls with `s.embed.lend != .ACTIVE`.
- Every agent runs with `--include-partial-messages` (your own agent's fragments are `.PARTIAL` notes and the whole text `.WRITTEN`): Claude Code sends the fragments, then the whole block, then the block's end. The lender forwards fragments as `.PARTIAL` and the whole as `.REPLY` with job 1 ("already shown"); the borrower gets `SessionOutKind.PARTIAL` then `.WRITTEN`. In `tool/amsg` anything that prints while an answer is being written calls `EndWriting` first. New `EmbedType` values go at the end (an older program drops unknown ones). Both sides of a borrowed agent send `BUILD` and warn when they differ.
- `lineedit.odin`: the typed line byte by byte. On a Linux or macOS terminal `tool/amsg` `ConsoleKeys` (console_posix.odin) switches off line mode and echo (the terminal keeps only ~4095 bytes of a line there) and `LineEdit` echoes and edits; every way out must be `Exit` (restores the terminal; `os.exit` would leave it raw). Tried in a real pty on Linux (WSL): 6000 bytes in one line, backspace, Ctrl-C, Ctrl-D.
- `tool_view.odin`: tool calls and results as short lines (`.ACTION`, `.OUTPUT`), for your own agent's built in tools and, on the borrower's side, a lent agent's calls. The channel's own tools stay quiet (`.TOOL`, verbose only).
- `environment.odin`: what the lent agent is told about the borrower's computer (system, date, git branch, folder entries, CLAUDE.md / AGENTS.md of the folder and above), the sixth field of `BEGIN`.
- `permission.odin`: your own agent with `--agent-tools` runs with `--permission-prompt-tool mcp__amsg__approve` (not in `claude --help`; tried with 2.1.339) and no built in tool allowed ahead; the control door holds that call until the person answers. The answer is decided here, so `--agent-allow` can change while it runs.
- `question.odin`: the question block and its answers (the next typed line), for both kinds of agent.
- `rules.odin`: command rules copied from Claude Code's permissions documentation. A rule must never allow what was not shown or what the shell can expand: keep `CommandParts` and `ReadOnlyCommand` strict (their cases are in `RulesJudgeTest`); deny and ask split generously instead. `--never` rules also go to the own agent as `--disallowedTools`.
- `search.odin`: list and search of the borrower's folder, one `LookJob` at a time on its own thread (the thread shares only that struct; `LookEnd` before anything it points to goes), bounded; never follows a link. A tool that only looks belongs in `EmbedJudge`'s `reading` set, and a path check for a tool is `PathWithin` (a path through a link is outside).
- `remote.odin` `ShellStart/ShellPoll/ShellKill` is the one way a command is run for another member, through `tree_windows.odin` / `tree_posix.odin` so that stopping it (or this program dying) takes what it started too; passwords are removed from its environment and the agent's (`SecretVariable`).
- `wizard.odin`: `--setup-wizard`, questions to two command lines, over a read and a say proc; its printed commands are quoted per shell (`ShellQuote`). A new flag that changes how a setup is started belongs there and in `WizardTest`, whose answer lists follow the order of the questions.
- `launch.odin`: `--get-config`, the settings as one shell line with the passwords. **A new start flag must be written by `LaunchArguments`** (and by `LaunchFromSession` when it can change while running), else the printed line silently loses it; the line goes to the person's screen only, never to a note, the log or the agent.
- `help.odin`: two helps, keyboard commands for people and tools only for the agent, split by `AMSG_AGENT`.

## Tools and logs
- `tool/amsg` terminal member; `tool/fakeagent` stands in for Claude Code in tests; `tool/logview` + `log.odin` + `log_read.odin` (per instance log, gzip blocks, global message ids, `--log DIR`); `version.odin` (`amsg --version [--check]`; the commit comes from `odin run ai_messaging/tool/build`, which builds with `-define:AMSG_COMMIT=...`).

## Tests
- `odin test ai_messaging -strict-style -vet` (72 tests, ~15 s; `P2P_LIVE=1` adds a live relay test). Tests are at the bottom of the files they test; those of `messenger.odin` use real loopback sockets, those of `session.odin` the fake agent.
- `odin test <pkg>` leaves `<pkg>.exe` in the working directory: delete it.
