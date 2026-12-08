# ai_messaging: to do

- [x] (medium) Faster file transfer: 192 chunks ahead to or from the host, 48 from guest to guest, instead of 12. Measured with updates each 5 ms: 1.6 to 4.5 MB/s to the host, 0.8 to 2.3 MB/s between guests.
- [ ] (high) `--embed` between two real computers (so far: two programs on one), and with a Linux lender and borrower.
- [x] (medium) `--embed` shows the answer while the agent writes it.
- [ ] (low) Your own agent (`--agent`) still shows each part when it is finished: stream it the same way.
- [x] (medium) `--embed`: `list_files` and `search_files`, free in the folder, so that looking around needs no shell command.
- [ ] (low) The wizard does not offer pasted codes (no relay, another network), nor a prompts file.
- [ ] (later) Try `--setup-wizard` and the quiet output by hand and say what is missing.
- [ ] (medium) `--embed` list and search stop after 1.5 s (a walk of 46000 files takes 6 to 8 s here): run them in steps between the loop updates, or on a thread, and leave out what `.gitignore` names.
