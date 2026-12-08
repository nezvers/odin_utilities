# ai_messaging: to do

- [x] (medium) Faster file transfer: 192 chunks ahead to or from the host, 48 from guest to guest, instead of 12. Measured with updates each 5 ms: 1.6 to 4.5 MB/s to the host, 0.8 to 2.3 MB/s between guests.
- [ ] (high) `--embed` between two real computers: done with a Windows lender and a Linux borrower (relay path, 2026-12-08); a Linux lender (its Claude login had expired) and a streamed answer over the network are left.
- [x] (medium) `--embed` shows the answer while the agent writes it.
- [ ] (low) Your own agent (`--agent`) still shows each part when it is finished: stream it the same way.
- [x] (medium) `--embed`: `list_files` and `search_files`, free in the folder, so that looking around needs no shell command.
- [x] (low) The wizard offers pasted codes (no relay, another network) and a prompts file.
- [ ] (later) Try `--setup-wizard` and the quiet output by hand and say what is missing.
- [x] (medium) `--embed` list and search run on a thread and leave out what `.gitignore` names.
- [ ] (medium) amsg that is force killed (Task Manager, `Stop-Process`) leaves its `claude` process running on Windows (seen after tests, hours later): end the agent with the program (a job object), and look at Linux.
