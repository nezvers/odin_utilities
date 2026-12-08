# ai_messaging: to do

- [x] (medium) Faster file transfer: 192 chunks ahead to or from the host, 48 from guest to guest, instead of 12. Measured with updates each 5 ms: 1.6 to 4.5 MB/s to the host, 0.8 to 2.3 MB/s between guests.
- [ ] (high) `--embed` between two real computers: done with a Windows lender and a Linux borrower (relay path, 2026-12-08); a Linux lender (its Claude login had expired) and a streamed answer over the network are left.
- [x] (medium) `--embed` shows the answer while the agent writes it.
- [x] (low) Your own agent (`--agent`) streams its answer too.
- [x] (medium) `--embed`: `list_files` and `search_files`, free in the folder, so that looking around needs no shell command.
- [x] (low) The wizard offers pasted codes (no relay, another network) and a prompts file.
- [ ] (later) Try `--setup-wizard` and the quiet output by hand and say what is missing.
- [x] (medium) `--embed` list and search run on a thread and leave out what `.gitignore` names.
- [x] (medium) amsg that is force killed no longer leaves its `claude` process running on Windows: the agent had inherited the write end of its own input.
- [x] (high) A command run for another member is stopped with everything it started (timeout, end of session, amsg force killed). A program that leaves its process group (`setsid`) escapes on Linux and macOS.
- [ ] (medium) Two session tests missed a 10 s wait once on GitHub and passed on the rerun (run 48114437416, cause unknown): `EmbedSessionTest` on Windows (the answer of a list call came late), `ModerationTest` on macOS (the ban step). Not seen in 24 runs under full load on Windows and 11 on Linux; their waits now print an `UNTIL state:` line: read it when it happens again.
- [x] (medium) Tool calls, changed lines and the start of the output show without `--verbose`.
- [x] (medium) `--agent-tools Bash` on Windows also asks for `PowerShell` (Claude Code offered no `Bash` there).
- [x] (medium) Your own agent's commands and changes wait for `--yes tool` (`--agent-allow all` turns it off).
- [x] (medium) Answer an agent with 1/2/3 or a reason; "2" remembers rules for the session.
- [x] (medium) Command rules like Claude Code's: allow / ask / deny, exact and `*`, read only commands, kept per repository.
- [ ] (low) Path rules for reading and changing files (`Read(...)`, `Edit(...)` in Claude Code).
- [ ] (low) A plain "no" interrupts the turn instead of only telling the agent to stop.
