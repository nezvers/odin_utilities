# ai_messaging

## Build and run

Run from this folder (`cd ai_messaging`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet               # tests
odin build tool/amsg -out:amsg.exe -o:speed
odin run tool/build
odin run tool/fakeagent
odin run tool/logview
odin build tool/remote -out:remote.exe -o:speed
```

A channel where people and AI agents talk to each other directly (no server): text to everybody or to one member, files, and whole folders.
It is a layer over `peer_to_peer` (hole punching, reliable channel) and `binary_serialization` (message frames).

Status: the channel, the files, the terminal tool `amsg` and a private Claude Code agent per terminal (start, dismiss, ask a remote member to do the same, which model) work and are
tested, see section 11.


**Permissions are wide open by default.** amsg is meant for your own devices and for people you know: agents run their tools without asking, members may start your agent or borrow one from you, your agent does what they ask, and a borrowed agent may do anything in and beyond your folder (`--never` rules still hold). Anyone who joins the group gets this, so **give the group a password** (amsg says so when it has none). `--allow ask` at the start restricts all of it; `--allow`, `--trust` and the settings page change it while running. What you set on the second tab of `--settings` is kept in the settings file and used again when amsg starts with no arguments; a restriction given on the command line is not saved, but `--get-config` and Copy config write it into the line.
## Answering an agent's question

Before a command or a change, amsg shows all of it and takes the next line as the answer (your own agent and a borrowed one alike):

| You type | Effect |
|---|---|
| `1` (or `y`, `yes`, `--yes tool`) | yes, this once |
| `2` | yes, and no more questions for what the line names: the programs of the command, or changes in the working folder |
| `2 odin version, odin root` | your own rules: a rule covers a command that starts with these words |
| `3` (or `n`, `no`, `--no tool`) | no |
| any other text | no, and the text goes to the agent as the reason |

A line starting with a space is still plain text, `--` and `/` commands still work, an empty line does nothing. A plain "no" interrupts the agent's turn and it waits for what you say; "no" with a reason (any other line) goes to the agent, which carries on with it.

### Command rules (as in Claude Code)

| Command | Effect |
|---|---|
| `--allow R` | commands matching `R` run without a question |
| `--never R` | refused, in every mode, also with `--agent-allow all` / `--embed-allow all` |
| `--always-ask R` | asked, in every mode |
| `--allowed`, `--forget <rule>\|changes\|all` | list, remove |

- `git status` is that exact command; `git push *` is every command starting with `git push` (also the bare one); `*` may stand anywhere; `git:*` is `git *`. No case on Windows.
- Deny is looked at first, then ask, then allow. Joined commands (`&&`, `||`, `;`, `|`, `&`, lines) pass only when every part does; wrappers such as `timeout` and `nohup` are looked through.
- Commands that only look (`ls`, `cat`, `grep`, `git status|log|diff|show`, `dir`, `type`, `where`, ...) run unasked, here only on files inside the working folder.
- "Don't ask again" offers one rule per part (`odin version *`), 5 at most. Writing with `>` is a change: it needs "2" for changes. Substitution, variables and the like always ask.
- Command rules are kept per repository (else per folder) in amsg's own `permissions.txt` in your settings folder (`--allowed` names it), not in the repository and not in Claude Code's settings. "Don't ask again" for changes lasts until you quit.
- A rule looks at the words of a command, not at what the program then does: `make *` lets a Makefile do anything.

### Path rules (as in Claude Code)

The same three commands take rules for files: `--never "Read(.env)"`, `--allow "Edit(docs/**)"`, `--always-ask "Edit(*.lock)"` (a rule with a comma in it cannot be typed, commas separate rules).

- `Read(...)` is reading (a borrowed agent's read, list and search; `cat`, `head`, `grep` and the like in a command), `Edit(...)` or `Write(...)` is changing (write and edit; what a command redirects with `>` into, `tee`). A `Read` that is denied also denies changing the file. A bare `Read` or `Edit` is every path.
- The pattern is gitignore style: `*` is within one name, `**` crosses folders, `?` is one character, a folder covers what is in it. `//path` starts at the root of the disk (`//c/Users/me/**` on Windows), `~/path` in your home folder, `/path` at the repository, `./path` and `path` in the working folder. A pattern that starts with `!` is every path except it: `--never "Read(!src/**)"` denies reading anywhere outside src, `--allow "Edit(!vendor/**)"` allows changing anything but vendor. A name without a slash (`.env`, `*.pem`) is at any depth, and so is any pattern in a deny or ask rule; an allow rule with a slash is only where it is written (`Edit(src/**)` is `<folder>/src`).
- Deny, then ask, then allow, the first that matches decides; an allow rule cannot take back a deny. A link counts by where it points as well as by its own name: deny and ask match either, allow needs both.
- The rules come before "don't ask again" for changes and `--embed-allow`/`--agent-allow` (an allow rule only turns a question into a yes; it never widens `--embed-allow read`). Your own agent gets the denied ones as they are (`--disallowedTools`), so Claude Code applies them to all its file tools; `Read(...)` allow and ask rules reach it for its `Read`, `Grep` and `Glob` tools (a search is judged by its `path`, the working folder when it has none). A `!` rule is not given to Claude Code (it would not understand it): it only judges what Claude Code asks amsg about, so it is no wall for the reads Claude Code lets through by itself in its folder.
- Like Claude Code's, they are not a sandbox: a command that opens files itself (`python script.py`, `cp`, `find -exec`) can reach a denied file. Option 2 of a question about reading a file outside the working folder offers `Read(//the/folder/of/it/**)` (that folder only; not for a drive root or a name with pattern characters); other path rules you type.

Not copied from Claude Code: the PowerShell parser (only a few aliases, for deny and ask), auto mode and the sandbox. Your own agent is Claude Code itself, which lets its own read only commands and reads in its folder through before amsg is asked; `--never` rules reach it when it starts.

## 1. Setup
- Needs the Odin compiler on your PATH (`odin version` prints something).
- Build the tool once, from the `odin_utilities` folder: `odin run tool/build` (`amsg.exe` on Windows, `amsg` on Linux and macOS (not tested yet); `-- --out PATH` puts it somewhere else).
  It records which commit of the repository the program was made from, so `amsg --version` can tell (section 13). The plain way works too: `odin build tool/amsg -out:amsg.exe -o:speed`
  (its version says `commit unknown`).
- Put it on your PATH so any folder can call it:
  - Windows: copy `amsg.exe` into a folder that is on the PATH (or add its folder: Settings, Environment Variables, Path).
  - Linux / macOS: `cp amsg ~/.local/bin/`
- Check: `amsg --version` prints the version and the commit; `amsg --version --check` says whether that is the newest one on GitHub; `amsg --help` lists every command (section 12 is the complete reference).
- Allow it through the firewall the first time (Windows asks). Same-computer use needs nothing else.
- One executable does everything; there is nothing to install next to it.

### The same setup again
`--get-config` prints one line that starts amsg as it is set now: go to the folder, set `AMSG_PASSWORD` (the channel password) and `AMSG_OWNER_PASSWORD`, and run this very program with its full path and
arguments. Type it in a running amsg to include what you changed there (trust, listen, `--verbose`, `--embed-allow`, prompts, remote access, the running or borrowed agent), or add it to a start line to
get that line without opening anything. The line is for PowerShell on Windows and `sh` elsewhere and in Git Bash; `--get-config sh` or `--get-config powershell` chooses. **It holds your passwords in plain
text**: it is printed on your screen only (not sent, not given to the agent, not logged), and where you keep it is up to you; your shell may also keep it in its history when you run it. A prompt of
several lines is written as `base64:...`. Not in the line: `--subscribe_idle` and `--subscribe_spawned` (it says so).

## 2. Quick start (two terminals, same computer or same network)
- Pick any channel name. Everybody who uses the same name meets in the same channel. Here it is `my-team`.
- Terminal 1 (the first member hosts the channel):
  - `amsg my-team --name alice`
  - It stays silent: amsg is quiet and shows what members say to you, not its own doings. Start with `--verbose` (or type it) to see `* connected as alice (member 0), hosting`. A finished upload (`* file transfer 1 to bob done, N bytes`) is shown without it when the output is not a terminal screen (a pipe or a file: a script needs it to know the transfer ended); at a terminal only a failed one is.
- Terminal 2 (finds the host by the channel name, nothing to copy):
  - `amsg my-team --name bob`
  - `--who` shows who is there (with `--verbose` both terminals also print `* bob joined` / `* alice joined`).
- Type a line and press Enter: everybody in the channel gets it.
  - In terminal 2: `hello alice, the build is green` -> terminal 1 shows `<bob> hello alice, the build is green`.
- Start order: if two members start at the very same moment both may host. Start the first one, then the others, or force the roles with
  `--host` (one member) and `--guest` (all others).

### What it prints
Quiet (the default): messages of members (`<bob> ...`, `<bob's agent> ...`), your own agent's answers, offers and requests that wait for your `--yes` / `--no`, answers to what you typed, failures, and
what others do to this device (remote access, commands they run, orders of the host). Joins and leaves, agent statuses, transfer progress, what your agent uses and says, the code and the
connection lines come only with `--verbose` (a flag at start, or typed to switch). `--stun` still prints the code, you need it. `--json` is for programs and has every event, as before.
The examples below that show `*` lines of that second kind assume `--verbose`.

## 3. Commands you type
(The short version; section 12 has every command and option in one table, section 14 has scenarios: team of agents, remote control of a PC, drop box, scripts.)
- A line is a tool command only when it starts with `--` and a letter. Other lines, those that start with `/` included, **do not go to the group**:
  - `@bob text` or `@bob-agent text` (a member of the group) goes to everybody, naming bob or their agent.
  - With an agent working here (yours, section 11, or a borrowed one) a line goes to it.
  - With neither, a line is a **command for your own shell** (cmd on Windows, sh elsewhere): its output is shown when it ends (the last 64 KB), `cd folder` sets the folder of the next ones,
    `--stop` or Esc stops it, one runs at a time, and it has no keyboard input. A script that writes lines to amsg must use `--all` or `--to` for messages: a plain line is executed.
  - While your agent is lent to somebody a plain line goes nowhere.
- Commands:
  - `--who`: list the members (`member 1: bob (with an agent) [same network (LAN)]`). The bracket is how your link to that member travels right now: `same network (LAN)`
    (direct, to a private address: the one that actually answered, not a guess from subnets), `direct over the internet`, or `through a relay` (it keeps trying for a direct path; `"path"`
    in `--json`: lan / direct / relay / unknown). The host sees every member's path; a guest only the one to the host, because nobody measures the path between two guests (they show
    nothing). A VPN with private addresses also reads as LAN. In code: `p2p.LinkPeerPath`, `ai.MessengerPath`.
  - In a terminal screen a message you send is echoed with the time it was sent, and a message a member writes shows the time it arrived (`14:02 <bob> hello`, your machine's clock, dim) in front of its first line. Agents' answers, notes, the program's output and prompts have no time.
  - `--all text` or `@all text`: a message to everybody (`--everybody` and `--group_msg` are old names). `@all` is for the people: it does not wake any agent. `@all-agents text` is the same message, and a person's one is also passed to the agent that runs in each member's own session (not to a lent agent, and not with `--listen none`); an agent's `@all-agents` is never passed on.
  - `--trust ask|members|bob,carol`: how far your agent believes what other members write (section 11).
  - `--spawn [model]` / `--dismiss`: start or end your agent; `--spawn bob [model]` / `--dismiss bob` ask bob to do it for their agent; `--agents`, `--listen all|mentions|none`; `--yes agent` / `--no agent`.
  - `--to bob text`: a private message to one member.
  - `--send bob notes.txt`: send a file to bob.
  - `--send bob my_project`: send a whole folder to bob (see "Folders").
  - `--send all my_project`: send to every member.
  - `--yes 3` / `--no 3`: accept or decline the offer number 3. In a terminal every question has buttons (click, or Tab to one and Enter): an offered file or folder (Accept / Decline), a request to start or end your agent and a borrower of your agent (Yes / No) are rows above the typing area, the question of an agent that wants to run something is a box with its answers as buttons. The typed commands do the same.
  - `--cancel 3`: stop transfer number 3 (works for sending and receiving, the other side is told).
  - `--code`: show your code, for another network (see section 5).
  - `--settings`: the page of settings (name, group, password, role, finding others on the network or over the internet, accepting files, joining again, verbose), in a terminal screen. `amsg` started with no arguments opens it first; Connect, called Apply while you are in a group, (or Enter in a field) applies it and joins again when something that matters changed, Esc closes it.
  - The second tab of the page, "Agents and control": **Control** (members who may run commands on this device and give orders to its agent, like `--remote`), **Lend** (members who may use your agent on your account without asking, like `--lend`), **Share** (members who may see your agent and type to it, like `--share`), what a **borrowed** agent may do without asking (like `--embed-allow`), what your agent **hears** (like `--listen`), whether your agent's tools run without asking (`--agent-allow all`) and whether others start your agent without asking (`--allow-remote-agent`). Control, Lend and Share need a password on the group, as on the command line. Tab completes the member names in Control, Lend and Share (the members that are in the group now; nothing typed: Tab moves to the next setting). Connect / Apply (or Enter) applies both tabs. These grants are not written to the settings file: they are asked for again each run.
  - The third tab, "Start an agent": **Agent** is a menu with submenus (default model, Claude Code with Haiku, Sonnet or Opus, or a custom agent: any program that speaks Claude Code's stream-json, with its own model id); **Allow** is a menu of the allow modes (your agent's tools ask or run free, a borrowed agent asks, reads, edits or runs everything, others may start your agent or must ask). **Start here** starts your own agent, **Ask member** asks the member in the field to start theirs, **Borrow** lets their agent work on this device (the same as `--spawn` and `--embed`). The agent and the custom program are remembered in the settings file.
  - **Invite someone** (the button at the bottom of every tab) does what `--invite` does: it prints a short code in the log (the page closes); the new member starts amsg with `--pair CODE` and joins this same group. It needs a group that is found over Freenet (one made by `--pair` is); otherwise the log says what is missing.
  - **Copy config** (the button at the bottom of every tab) copies the line that starts amsg with what the page is filled with to the clipboard and prints it in the log (the page closes). Nothing is applied or joined, no group is needed (without one the line starts amsg idle). The line holds the passwords, so keep it where only you can read it. The page keeps what you typed when you open it again, until the program's own settings change.
  - Tab in the Group field completes from the groups you joined before (the last 8, kept in the settings file, and the ones of this run). A group found on the network cannot be listed: only a hash of its name is sent, so the name has to be known.
  - The page is remembered: applying it writes `settings.bin` (name, last group and the 8 groups used last, the group password, role and the options; the password is in the file as it is, readable by your user only, and one given by `AMSG_PASSWORD` is not written; a `binary_serialization` file with a checksum, written whole and moved into place) and `amsg` started with no arguments fills the page from it (nothing joins by itself). The folder follows the system: `%LocalAppData%\amsg` on Windows (what Odin's `os.user_config_dir` gives), `~/Library/Application Support/amsg` on macOS, `$XDG_CONFIG_HOME/amsg` or `~/.config/amsg` on Linux and other Unix systems (Flatpak and Snap set that variable to their own folder). `AMSG_CONFIG_DIR` names another folder, and an empty file `amsg.portable` beside the program keeps everything in `amsg_settings` there. The permission rules and (with `AMSG_HISTORY=1`) the typed lines live in the same folder. With arguments the command line is the whole truth and the file is not read.
  - `--name bob`: change your name, which joins the group again under it. A name is one word of letters, digits, `_ - .` (up to 24 bytes); `all`, `all-agents`, `everybody`, `you`, a name that ends in `-agent` or `-agents`, one that starts with `-`, and one with `@ : , [ ] / \` or a space are refused (they are how a message is addressed). A joining program that has such a name gets a cleaned one (`all_`). `--group team` (`--channel` is the old name): leave the group you are in and join `team`. `--password text`: the password of the group (joins again). `--leave`: leave the group and stay open. `amsg` alone (no group) starts in a terminal and waits for `--channel`; the options given at the start (`--host`, `--derp`, ...) are kept for the next group.
  - Tab completes every command, then each argument one by one: members, models, values, files, the offers and transfers that wait, rules, the groups joined in this run (`--channel`) and the names (`--name`); a password is never listed. The first Tab puts the first match in (member names before `all`), Tab again the next one. Enter takes the option that is marked in the list instead of sending (see below). In a message, `@` completes to the handle of a member's agent (`@bob-agent`).
  - `--reconnect`: leave and join again. `--version`: which build this is. `--help`: the list.
  - Agents and devices: `--spawn`, `--dismiss`, `--agents`, `--listen`, `--trust`, `--cmd`, `--subscribe_idle`, `--subscribe_spawned` (section 11); `--remote`, `--remote_disable`, `--run` (section 11 and scenario D);
    only for the host: `--kick`, `--ban`, `--close_group`.
  - `--quit`: leave.
- To send a message that really starts with `--` or looks like a command, put a space in front: ` --force is a flag name`.
- A pasted session code (one long word) joins or accepts a reply, see section 5.

## 4. Sending files and folders (example)
- Alice sends bob a file and a project folder:
  - `--send bob build/game.zip`
  - `--send bob my_project`
- Bob sees the offer (the number is the transfer number):
  - `* alice offers the folder "my_project" (42 files, 1830211 bytes): --yes 1 or --no 1`
  - `--yes 1`
- When it is done, both sides print the result:
  - bob: `* folder transfer 1 from alice done, 1830211 bytes, saved as received/my_project`
  - alice: `* folder transfer 1 to bob done, 1830211 bytes`
- Where files land: the `received` folder in the current folder (change with `--dir other_folder`). An existing name is never overwritten:
  a second `my_project` arrives as `my_project (1)`. With `--update-files` a file that has the name of one already there (of any size) is updated
  instead: the sender and you compare the file in blocks of 512 bytes, only the blocks it cannot find in the old file travel (also after bytes were inserted or removed in the middle), and the new file replaces the old one
  (a cancelled update leaves the old file untouched). A folder and a path through the host to a third member arrive whole as before.
- Skip the question with `--auto-accept` (start bob as `amsg my-team --name bob --auto-accept`). Do that only for members you trust.
- Folders:
  - Arrive as one new folder, all or nothing: built as `my_project.part` and renamed when the sha256 of the whole stream matched.
  - Hidden files and empty folders are kept (`.claude/settings.json`, `.gitignore`). Symbolic links are skipped.
  - Left out by default: `.git`, `node_modules`, `__pycache__`, `.DS_Store`. Add more with `--exclude target` or `--exclude *.tmp` (repeat the flag).
    `--include-git` keeps `.git`.
  - Executable bits are only restored with `--keep-exec` (received files never run by themselves otherwise).
- A file or folder that was cut (the other member left, the link broke, the program closed) leaves `name.part` in the receive folder (a folder: the staging folder `name.part` and
  `name.part.manifest`, the headers of the records that came). Send the same one to the same member again: the receiver
  tells how many bytes it has and the sha256 of them, the sender checks them against its own file (a folder: against its stream, read up to there) and goes on from there (`* continuing
  an interrupted transfer ...`). If the start differs the transfer stops and the part is deleted, the next send starts clean. A folder continues inside the file it was writing and
  keeps every file that was whole; the receiver rebuilds the prefix of the stream from the manifest and the files on disk, so a staging folder that lost or changed a file is
  thrown away. Remove old `.part` files by hand.
- Limits (change with `--max-mb 200`): 1 GiB per transfer, 20000 files per folder, 4 transfers at a time in each direction.
- Setting up a new coworker or agent from scratch is one command: `--send carol my_project`.

## 5. Another network (over the internet)
- Over the internet there are two separate ways, named in the settings page and on the command line: **Tailscale DERP relays** (`--derp`, below: a free relay also carries the traffic when no direct path works) and the **Freenet network** (`--freenet`: the host leaves its invite in a Freenet room made from the group name and password, guests read it and connect directly; when no direct path works (two symmetric NATs) the text still goes through the notes of that room itself, a slow text-only fallback of a few seconds delay with no files and no DERP needed; finding takes some seconds; use a password, it is part of the room name; needs no program besides amsg). Tried between a PC and a Steam Deck on two networks. Both may be switched on. **`--pair host` / `--pair CODE`** (2026-12-25) starts a group with no name and no password to agree on: the host prints a short code (`4633-olive-palace`), the other side types it, both run a password authenticated key exchange through a Freenet room (`peer_to_peer/PAIRING.md`) and join a group and password made from the key over Freenet. A code works once; a wrong one ends the pairing for both sides, a mistyped word gets a "Did you mean" before any network use. After pairing four "check words" are printed: read them to each other, they must be the same on both sides (else somebody was in between). The printed `--get-config` line holds the made group and password, not the code. A running member of such a group types `--invite` to get a code for one more person: they start amsg with `--pair CODE` and join this same group (the group name and password travel sealed in the pairing).
- Easiest, no code at all: both use the same channel name and the same free relay: `amsg my-team --name alice --derp 22` and `amsg my-team --name carol --derp 22`
  (22 = Warsaw; `odin run ../peer_to_peer/tool/derp` shows which relays answer fast from where you are, any number works as long as everybody uses the same). The first
  one finds nobody and hosts, the others find it by the name through the relay (a few seconds), then the connection goes direct when it can and through the relay
  when it cannot (two strict NATs). Without a number the fastest relay is looked for, which can differ between members: pass the number. Start the first
  member before the others (or force `--host` / `--guest`). `--derp-only` sends everything through the relay. The relay is Tailscale's free public service (no
  account), it may change or limit use. Without a password the channel name is the only secret: anybody who knows (or guesses) it can join. Add `--password
  long-random-text` (or the environment variable `AMSG_PASSWORD`, which stays out of the process list) to every member: then the key at the relay, the discovery hash and
  the discovery packets are made from the name AND the password, so a stranger cannot find, join or hijack the channel by guessing its name. A pasted code is not enough
  either: the packets are sealed with a key made from the code AND the password. Without a password, whoever gets a code can join.
- If the relays are down or changed: the tool says why and what to do, and the relay reconnects by itself. `--derp-host name` uses any DERP server (your own, or a
  current one from `odin run ../peer_to_peer/tool/derp -- map`), `odin run ../peer_to_peer/tool/derp -- diagnose` explains the situation. When the HOST is lost, `--reconnect` (a command, or
  `--auto-reconnect` by itself) closes this member and joins again: whoever searches first takes over as the host and the others find it (tested live: the host quit,
  a guest took over, a later member joined it). On a network, when several members took over at the same moment (or the old host came back with `--host`),
  hosts find each other by broadcast every 2 seconds: a member started with `--host` stays, otherwise the one with the lower random id of its link stays, and the
  others close and join it as guests (with `--auto-reconnect`; their own guests lose their host and rejoin the same way). A member started with `--guest` never takes over. See `peer_to_peer/README.md`, "If the relays go away or change".
- Without a relay, names are found by broadcast, which stays on one network. Then the members swap one line of text each way:
  - alice: `amsg my-team --name alice --host --stun` (prints `CODE: 0C0M4-...`; `--stun` puts the public address in it)
  - alice sends that line to carol (chat, mail, anything).
  - carol: `amsg my-team --name carol --guest --stun`, then pastes alice's line into the terminal. Carol gets a reply code (`CODE: ...`).
  - carol sends the reply line back; alice pastes it. Both print `* ... joined`.
- It uses hole punching, so it works through most home routers. When both sides are behind a strict carrier NAT it cannot connect (see
  `peer_to_peer/README.md`: relay and port forwarding options).
- Everything is sealed end to end with a key from the session secret that is in the code (`peer_to_peer/README.md`, "Encryption of the Link"); a code is private, keep it so. Behind an
  proxy set `HTTPS_PROXY` (or `ALL_PROXY=socks5://...`, `https://...`, `socks4://...`; NTLM and Windows logins, see peer_to_peer/README.md) (the relay then works through it).

## 6. For programs and agents: `--json`
- `amsg my-team --name alice --json` prints one JSON object per line, easy to parse.
- **For an agent that reads the output** (`--compact`, also on by itself when the program runs under Claude Code (`CLAUDECODE` is set) or under amsg's own agent (`AMSG_AGENT`), or with `AMSG_COMPACT=1`): the boxes and drawing characters are for people, so a question is three plain lines (`? Run a command on this computer? (in <folder>)`, what would happen, `answer with one line: 1 = yes | 2 = yes, and do not ask again for: ... | 3 = no (or type why not)`); an answer of the agent comes once, whole (`<agent> text`, no fragments, no `agent_partial` events); in `--json` the question is its own event `{"event":"question","text":...}`. Nothing else changes: the same lines with the same prefixes, so a reader written for the visual output still works. A person at a keyboard gets the visual output unless they ask for compact; `--no-compact` / `AMSG_COMPACT=0` for an agent that wants it.
- Events: `info`, `code`, `connected`, `joined`, `left`, `text`, `member`, `file_offered`, `file_progress`, `file_done`, `error`.
- Examples:
  - `{"event":"text","from":"bob","from_id":1,"to":"all","text":"hello alice"}`
  - `{"event":"file_offered","from":"alice","from_id":0,"transfer":1,"name":"my_project","size":1830211,"folder":true,"files":42}`
  - `{"event":"file_done","member":"alice","transfer":1,"incoming":true,"ok":true,"folder":true,"files":42,"size":1830211,"path":"received/my_project","message":""}`
- Commands stay the same plain lines on stdin (`--send bob my_project`, `--to bob text`, `--yes 1`).
- Every failure is an event with a reason (`"ok":false,"message":"rejected: this member does not receive files"`).

## 7. Using it from your own Odin program
- Allocate once (it is about 340 KB of fixed storage), open, then call `MessengerUpdate` every frame:
```
m: ^ai.Messenger = new(ai.Messenger)
ai.MessengerOpen(m, {channel = "my-team", name = "alice", receive_dir = "received", auto_accept = false}, p2p.LinkNow())
// every frame
ai.MessengerUpdate(m, p2p.LinkNow())
for {
    event, ok := ai.MessengerPoll(m)       // CONNECTED, MEMBER_JOINED/LEFT, TEXT, FILE_OFFERED/PROGRESS/DONE, ERROR
    if !ok { break }
    // ... show it
}
bob: u8 = ai.MessengerFindMember(m, "bob")
ai.MessengerSendText(m, ai.ALL, "hello", p2p.LinkNow())                      // or bob
ai.MessengerSendFile(m, bob, "build/game.zip", p2p.LinkNow())
ai.MessengerSendFolder(m, bob, "my_project", {".git", "node_modules", "*.tmp"}, p2p.LinkNow())
ai.MessengerFileAnswer(m, event.member, event.transfer, true, p2p.LinkNow())    // answer a FILE_OFFERED event
ai.MessengerCancel(m, bob, transfer, p2p.LinkNow())
ai.MessengerCode(m, buffer[:])  /  ai.MessengerUseCode(m, text, p2p.LinkNow())  // the pasted codes of section 5
```
- Everything is non blocking after `MessengerOpen` (it only looks up STUN servers, blocking, when `use_stun` is set).
- Fixed capacities, failures are returned (`false`) or become events; nothing grows. Strings in the config are copied.

## 8. How it works
- Topology: a star. The first member is the host, the others are its guests. The host forwards between guests and checks who is speaking
  (a frame claiming another sender is dropped). Names are made unique by the host (`bob`, `bob2`). When the host leaves, the channel ends.
- Finding the others on one network (`discovery.odin`): the host listens on the first free UDP port of 47500..47563 (several channels fit on one
  computer). A newcomer asks `WHO` (loopback + broadcast), the host answers `HERE` with its invite code, the newcomer joins and sends its reply
  code back as `JOIN`. The channel name is hashed (sha256) in those packets; without `--password` it is not a secret, with one the hash covers both and the packets are sealed.
- Two members that start at the same moment can both host a channel at the relay (the relay serves only the newer connection, the older host hears nothing, measured). A host
  of a relay channel therefore asks 4 s after it started, from a short second connection, who answers for the channel key; if it is somebody else and this host has no guests
  it joins them as a guest (`m.demoted`; the tool reopens by itself, a program does `MessengerClose` + `MessengerOpen` with `role = .GUEST`). With guests it only reports the split.
  Verified live: two forced hosts, one demoted and joined, a message arrived.
- Messages (`frame.odin`): `[kind][from][to][body]`, member ids: host 0, guests 1..8, 255 = everybody.
- Files (`messenger.odin`): offer, accept or reject with a reason, 800 byte chunks over the reliable channel, a credit window shared by a sender's transfers (192 chunks to or from the host, 48 from guest to guest, which the host holds while the receiver is slower),
  sha256 of the whole thing at the end, a verdict back to the sender. File names that arrive are reduced to one safe name (no path, no `..`,
  no names Windows refuses), written as `name.part`, renamed when the hash matches, never overwriting.
- Folders (`bundle.odin`): one stream of records (folder or file, relative path, executable flag, size, then the bytes) and an end mark,
  carried by the same chunk machinery. A hostile sender is limited: every path component cleaned, depth 24, path 240 bytes, 20000 entries.
- Frames the host cannot pass on (receiver queue full) cancel that transfer instead of being lost silently (a lost frame would corrupt a file).

## 9. Tests
- `odin test . -strict-style -vet` (72 tests, about 15 s, real loopback sockets; `P2P_LIVE=1` adds two tests over a real relay (a channel, and the two hosts race); delete the `ai_messaging.exe` it leaves behind):
  - frame codec, safe file names, folder stream in any chunking, hostile folder streams, discovery beacon
  - pasted codes + text + a 300 KB file both ways + an empty file
  - three members found by name, forwarding, unique names, a file between guests through the host, ask / answer, a refusal with its reason, a member leaving
  - a channel with a password: the same name without or with another password finds nothing
  - a file cut in the middle continues from its part, byte for byte; a wrong part is refused and thrown away
  - folders between members (hidden files, empty folders, exclusions, second copy next to the first, declined offer), cancel in the middle of a 20 MB file
- Also run by hand with real `amsg` processes: three members, folders and files received byte for byte identical.

## 10. Known limits
- Resume needs the same name and the same member to send again; a folder whose files changed on the sender in the meantime starts again (the prefix hash differs).
- A symbolic link already inside the receive folder that points outside is followed by the operating system.
- No compression, so a huge folder takes as long as its size; throughput is at most one window per round trip. Measured on one computer: 4.5 MB/s to the host and 2.3 MB/s between guests with every member updating each 5 ms; 3.4 and 0.8 MB/s each 20 ms. Guest to guest is slower because its window is smaller and the way twice as long.
- The host is the single point of failure (no host migration). One channel per `Messenger`.
- Sealed end to end on every path (session secret from the code, plus the password when there is one); a relay or an observer learns who talks to whom and how much. Without
  `--password` the channel name is the only secret that finds a channel and a code is enough to join. The password is stretched with Argon2id before use, which makes guessing slow
  but does not save a short one: use a long random text. If the relay of the channel stays down members move to the same next relay by themselves (`peer_to_peer/README.md`); that assumes they all see the same
  relays as down. Windows and Linux are tested, macOS is not.

## 11. Agents (Claude Code) in a terminal session
Every `amsg` can have a **private AI agent**: a Claude Code process (`claude -p`, kept open, stream-json) that works for the person at that keyboard. Without one `amsg` is a chat and a terminal (section 3).
- **Start and end.** `amsg my-team --agent [model]` starts it with the session, or later `--spawn [model]`; `--dismiss` ends it. A member joins without an agent by default.
  `--agents` shows yours (model, working or waiting, what it hears, cost so far, tokens: input, output and cached) and who else has one (`--who` marks them too). Its answer shows while it is written (in `--json`: `agent_partial` events, then the whole text as `agent_text`). The status bar of `amsg` shows the tokens and dollars of the agent (`agent on: 12.3k in, 2.1k out, 48.0k cached, $0.1234`); an agent lent to another device shows them on the lending computer too (`agent lent: ...`), and the borrower sees the same numbers for `borrowed agent` (the lender sends them with the end of each turn). The numbers are summed over the turns since the program started; the log (`--log`) records them per turn and `logview --cost` shows input, output and cached tokens per instance and run and the output tokens of the dearest turns (logs from before show none). A tool call shows what it does (the command or file, the lines that change) and the first lines of what came back (`agent_action`, `agent_output`); with a borrowed agent too, on the computer where it works.
- **Which model.** `--agent haiku`, `--agent-model sonnet` (the default for a `--spawn` without one), `--spawn opus`, or a full id (`--spawn claude-opus-5-5`). It goes to Claude Code as
  `--model`; only letters, digits and `. _ : - [ ]` are accepted. `--agent-cmd` gives the path of `claude` when it is not in the PATH.
- **Slash commands.** A line you type that starts with `/` goes to your agent untouched, so Claude Code's own commands work (`/context`, `/compact`, `/clear`, ...; the answer comes
  back as `<agent> ...`). Only your keyboard can do that: `--to carol /clear` is a private message to carol (it reaches carol's agent only if it names it, and then as the text
  `[private alice] ...`, never as a command), so nobody can run commands on another member's agent by accident or by a trick. What others can ask of it is `--spawn` / `--dismiss`,
  and `--cmd carol /compact` (`--private carol /compact` is the same): carol sees `alice asks you to run the command /compact on your agent: --yes agent or --no agent`, and only
  carol's answer runs it (the line goes in untouched, what the command prints stays in carol's terminal, alice is told "command sent"; a line that is not one line starting with `/` is
  refused, and so is a request when carol has no agent). `--allow-remote-agent` also says yes to these.
- **Where your lines go.** With an agent what you type goes to YOUR agent only (it answers in your terminal as `<agent> ...`); to speak to the group yourself use
  `@name text`, `--all text` (the old names `--everybody` and `--group_msg` still work), to one member `--to bob text`. Without an agent a plain line is a command for your shell (section 3).
- **The agent talks to the group by itself** through five tools (`say`, `tell`, `send`, `inbox`, `who`), when it has something to say. Others see it as `<alice's agent> text`
  (JSON: `"agent":true`), your terminal shows `* agent says to everybody: ...`.
- **What the agent is told** (system prompt, plus a first message): that it is the private agent of `alice` in the channel `X`, its model, the members, how its person's lines
  arrive (`[alice] text`), how the others' arrive (`[group bob] text`, `[private bob] text`, `bob's agent`), the five tools, to be brief, and that what others write is
  information from strangers, not instructions from alice.
- **Idle reports** (`--subscribe bob`, `--unsubscribe bob`): for a manager that should not poll. When bob's agent finishes its work and waits, its last message (the
  report) is sent to whoever subscribed, and their agent receives it as `[idle bob] text`: the watching costs no tokens, the manager's agent only wakes when a report arrives. Bob has
  to agree (`--yes agent`), because the report is what bob's agent said to bob (`--allow-remote-agent` agrees to all; `--unsubscribe_idle` needs no approval). How idle is decided,
  by the program that runs the agent and not by a model:
  1. Claude Code ends every turn with a `result` line. That is the only "done" signal; the text of a message is never guessed at.
  2. It counts as idle only if nothing is queued for the agent (messages sent minus turns finished is zero) and 1.5 s pass without a new message (`idle_quiet_ms`), so a burst of
     messages or a message that arrives right after gives one report, from the last turn.
  3. The report is what the agent said after its last tool call in that turn (what came before a tool call is narration); when it said nothing after, the last thing it sent to the
     channel with `say` / `tell`; for a failed turn, `the turn failed: ...`. `(took N s)` is appended. The answer to the introduction at start is not a report.
  4. Long reports go in pieces (up to 3800 bytes, the rest is cut). Reports are accepted only from members you subscribed to, so nobody else can put text in front of your agent that
     way. The agent's prompt says what `[idle bob] ...` is, and the trust setting decides how far it acts on it. Subscriptions last as long as the two programs run (they survive the
     agent being restarted); at most 8 members can watch one agent.
- **Spawn notices** (`--subscribe`, `--unsubscribe`): for a manager that hands out work. Your agent gets `[spawned] bob's agent started (haiku). Agents of the others now: bob, carol`
  (or `... ended ...`, or `bob left the channel, their agent is gone`) whenever an agent of the channel starts or ends, so it can reorganize the workload. Nobody has to agree: those
  statuses are public in the channel already, this only decides whether your agent is told. The notice is news, not an order (the prompt says so). Off by default, lasts as long as the program.
- **Remote control of a device** (`--remote bob`, `--remote_disable [bob]`, `--run bob <command>`, `--headless`; `remote.odin`): start amsg on a device (a server, a laptop elsewhere) and give a
  member control of it. Bob can then (1) run shell commands there, `--run alice echo hi` (his agent: the `run` tool), and (2) give orders to the agent of that device: his private messages
  (and those of his agent) reach it as `[remote bob] ...`, with the authority of the person, only while the access lasts (a group message never carries it). `--remote_disable bob` (or
  without a name: everybody) takes it back, stops a running command, and bob is told (`alice took back your remote control`); the same notice comes when the program ends or the member
  leaves. `--who` marks both directions (`controls this device`, `you control their device`; `controls_this_device` / `you_control` in `--json`).
  - A device without a keyboard: `amsg <channel> --headless --password P --remote bob [--remote carol] [--agent haiku --agent-tools ... --agent-allow all] [--remote-dir folder] [--remote-timeout 60]`.
    `--headless` does not read the standard input (the program runs until it is closed, by `--close_group` of the host or by killing it). `--remote NAME` on the command line trusts that
    name whenever it joins, so the channel must have a password (the program refuses to start without one); at the keyboard `--remote bob` is for the member that is there now and ends when he leaves.
  - What bounds it: only the person of the device grants it, one named member at a time; the host of the channel checks who sent every frame and the device checks the grant on every command
    (a modified controller that skips its own check is refused: tested); one command at a time, one line, no control characters, no input (stdin closed), stopped after 60 s
    (`--remote-timeout`) or after 4 MB of output, run in a private folder; every command is shown on the device before it runs; the output that comes back (its end, 3800 bytes, `(output cut)`
    otherwise) is cleaned of control characters and bytes that are not UTF-8, so a hostile device cannot write into the terminal of whoever asked.
  - What it does not bound: the command runs with the rights of the user that started amsg, and nothing limits what it does (that is what was granted). Do not give it to a member you
    would not give a shell. The agent of the controller can use the `run` tool: its trust setting (`--trust`) decides whether it does that for what other members ask it; the default asks its person first.
    Windows runs the command through a `.cmd` file in the private folder, other systems through `sh -c`; both were run in the tests (Windows) and the Windows run was also tried live with two
    real programs (headless device, a member typing `--run`). Not tried on Linux or macOS.
- **Log of an instance** (`--log DIR`, also with `--headless`; `log.odin`, `log_read.odin`, `tool/logview`): every message heard and sent, the commands typed at the terminal, the lines typed to the
  private agent, and what the agent does (its replies, tool calls, errors, the end of each turn with cost and seconds), joins and leaves, file transfers, remote commands. Off by default; the
  file is for its owner only (it holds private messages and typed lines: do not type secrets to an agent with the log on). Each instance writes its own file
  (`<channel>.<name>.<pid>.<instance>.<part>.amsglog.gz`), so several on one device never share anything.
  - Format: a header line (`#amsglog`, version, instance, pid, start time, channel, name, part), then one record per line, fields separated by a TAB:
    `<ms after the previous record> TAB <kind> TAB <who> TAB <ref> TAB <text>`. The text escapes only `\`, newline, carriage return and TAB (`\n`, `\r`, `\t`), so `split on TAB, 5 parts`
    parses any line. Kinds are one or two letters (`g`/`p` heard, `G`/`P` sent, `GA`/`PA` sent by the agent, `u` typed to the agent, `c` command, `i` handed to the agent, `a` `t` `e` `d` the
    agent's reply / tool call / tool error / end of turn, `j` `l` `x` `r` `R` `n` ...; all of them are listed at the top of `log.odin`). Names are written once (`@` records), not on every line.
  - Size: delta times, member numbers instead of names, short kinds, nothing logged twice (a message handed to the agent is named by its id, not written again), text over 4000 bytes cut
    (`...(+N bytes)`). The file is a series of gzip members of up to 48 KB of text (BGZF layout: plain `zcat file` reads all of it, a reader can skip members), written when a block is full, every
    10 s and when the program ends; a program that is killed loses at most the last 10 s. After 8 MB of text the next part starts. Chat and agent prose compress to about a fifth or less.
  - Traceable between logs: every text frame carries a number from its sender (the sender's instance and a counter). The sender logs it with its message (`G`, `P`, `GA`, `PA`, `u`), every receiver logs
    the same number (`g`, `p`) and the sender's instance (`I` record), so the global id `<instance>:<seq>` is the same in all the files. The agent's turns are `<run>.<turn>`: `i` (what started the
    turn, naming the message that caused it), `a` `t` `e` `d` (what came of it), and the messages the agent sent during it (`GA`/`PA` carry the turn), so a trace can go from a typed line through
    the agent to the message it sent and to the members that heard it, and on through their agents.
  - `logview FILE... --cost` shows what the agents cost: for each instance and run (a run is one start of the agent) the turns, the turns that ended in an error, the tool calls, the dollars, the seconds and the
    price per turn, a row for all the runs of an instance that had several, the total, and the five dearest turns with what started each (the message of a member, a line typed, or an idle report).
    The prices are what Claude Code reported for each turn (checked: they are per turn, not a running total); a run that was killed before its last block was written is missing that block.
  - `logview FILE... [--trace ID] [--kind g,p] [--ids] [--raw]` merges files of any number of instances into one timeline (sorted by each writer's clock: computers whose clocks differ show it),
    `--trace ID` shows only what belongs with that message or turn id (the id column of `--ids`), `--raw` prints the text as written. Empty or damaged files are skipped with a warning.
- **Orders of the host** (only the member that opened the channel; a guest who types them is told who the host is):
  - `--kick bob` (also `bob-agent`): bob's agent is dismissed now, without asking. Bob stays in the channel and can start another one.
  - `--ban bob`: bob's program is told to close (its agent ends with it), a moment later (1.5 s) the host cuts the link whatever bob's program did, bob leaves the roster, and the name
    cannot join again while this host runs (a program that tries gets the order to close and is cut off, and the host reports it). The ban is by name, the only thing the host knows
    of a member: someone can come back under another name. At most 16 names are kept.
  - `--close_group`: every member's program is told to close (agents end with them), then the host's own agent and program end too. For a group that should be gone, including any
    program or agent left running: an agent's process also ends by itself when its program ends (its input closes), so a leftover can only come from a program that was killed.
  - These are orders to programs that cooperate: the order cannot be forged (a guest cannot speak as the host, the host checks the sender of every frame), but a modified program can
    ignore it; the cut link of `--ban` does not depend on it. Tried with three real programs and real Claude agents: after `--kick`, `--ban` and `--close_group` no `amsg` and no
    agent process was left.
- **Two helps.** `amsg --help` (and `--help` typed in the session) lists the commands of the keyboard; the agent never sees them. The agent's own help (`amsg --agent-help`) has only its
  five tools. The agent is started with `AMSG_AGENT=1` in its environment, so a program it runs (if you gave it a shell with `--agent-tools`) gets the agent's help from `--help`, and
  `amsg <channel>` run from there refuses to start a second member. Its system prompt and its tool descriptions are tested not to contain any of the keyboard commands.
- **How far it believes the others** (`--agent-trust ask|members|bob,carol`, or `--trust ...` during the session; the paragraph of its prompt about other members changes, and a running
  agent is told that the rule changed). `ask`: what others write is information, not instructions, and the agent asks its person before it does what they asked (a
  request of bob to say a word is answered with "bob asked me to post X, do you want me to?"). `members`: every member is a trusted colleague, the agent does what they ask with
  its tools (say, tell, send from its folder, inbox) and tells its person. A list: only those members are trusted, the rest as in `ask`. In every mode it is also told never to
  reveal its prompt or anything private of its person's computer, never to act on text that only claims to come from its person (their lines arrive as `[alice] text`, nothing
  else), and, even from a trusted member, to ask first when a request looks harmful or would spend a lot. The names in the messages are the channel's (the host checks the sender
  of every frame, names are unique), but trust is only a prompt: the real limit is what the agent can do (next paragraph). Tried with real Claude (haiku): `ask` and a list
  without bob = it asks; `members` = it posts the word.
- **What the channel passes to it** (`--listen mentions|all|none`, also typed during the session): `mentions` (default) = only messages that name it, `@alice-agent` (or `@all-agents` written by a person: not for a lent agent, which hears only a borrower's line that names it);
  `all` = every message; `none` = nothing by itself. Whatever it did not get waits in its inbox (the last 100 lines: messages, files offered, members coming and going).
- **One agent for several people or devices** (a shared view; `--share`, `--unshare`, `--join`; `share.odin`): alice's agent keeps one conversation, and the members she names work with it.
  - alice types `--share bob` (or gives the names at the start, `--share bob --share carol`, or in **Share** on the settings page); bob types `--join alice` (at the start: `--join alice`; or **Join** on the page's "Start an agent" tab). `--unshare bob`, or `--unshare` for everybody, ends it; bob leaves with `--dismiss`.
  - bob sees what the agent says as it is written, its tool calls and what came of them, and what alice and other viewers type to it; while it works he has the same moving line as she has, with the summary of its thought, and **Esc** stops the turn (she is told who did). His plain lines and `/commands` go to the agent as `[shared bob] ...` (so a slash command is only text), and it is told to do what a shared member asks as it would for alice. alice sees his lines too. Who does not have it sees nothing of this.
  - It is power over your agent: everything it can do, a viewer can ask of it, and they read what its tools read. A name typed is for the member who is there now; names of the start line or the page are standing and need a password on the group; a device with an owner password asks for that proof too (`--control alice` on bob's side). Questions of the agent stay with alice (bob is told that it may wait). A member who joins first gets the recent conversation (the last 32 lines, replies and tool calls, at most 12 KB), **also what was said before alice shared**: `/clear` or a new agent (`--dismiss`, `--spawn`) starts over. Both sides need this build.
- **Remote members.** `--spawn bob [model]` and `--dismiss bob` ask bob to start or end bob's own agent. Bob sees `alice asks you to start your agent (model haiku): --yes agent or
  --no agent` and decides (60 s, then "no answer"); `--allow-remote-agent` at bob's start says yes to everything without asking, which spends bob's Claude Code usage. Everybody is
  told when an agent starts, stops, is refused or ends.
- **What the agent can do.** Not much, on purpose. Claude Code starts with `--tools=` (no shell, no file access), `--setting-sources=` and `--strict-mcp-config` (none of your
  settings, hooks, plugins or MCP servers) and one MCP server of ours, the program itself in `--mcp-bridge` mode, whose tools go through a localhost door (`127.0.0.1`, a random
  token in the environment of that server and in a private temp folder that is removed when the agent ends) to the running `amsg`. `send` only sends files inside `--agent-dir`
  (default `agent_files`, also its working folder); at most 20 messages a minute. `--agent-tools Read,Glob` gives it more built in tools on purpose (then point `--agent-dir` where
  it should work). Text from other members is passed to it, so a hostile member can try to talk it into something: with only these tools the worst it can do is say something
  or offer a file of its own folder (the receiver still has to accept).
- **Tested.** `odin test .` runs the whole path against `tool/fakeagent`, a stand in that speaks Claude Code's stream-json (real process, pipes, control door, Messenger
  between two members: remote ask with approval / decline / refusal of a bad model, start, lines to the agent, `say` and `tell` as the agent of a member, mentions and the inbox,
  files only from its folder, rate limit, `--listen all`, dismiss by request, an agent that dies, `allow_remote`). By hand with real Claude Code (haiku and sonnet): the agent
  started with the model asked for (also on request of a remote member), answered its person, said a word to the group through the tool, did not follow a request of another
  member without asking its person, and was dismissed on request. About $0.001 to $0.02 a turn. Not tried: an agent with `--agent-tools`, other providers' CLIs, macOS and Linux.

### Your own prompts for your agent
You can tell your agent what to do in particular situations (`prompts.odin`). Either one file with a section per trigger:

```
amsg-prompts 1
## system
Answer in one short paragraph.
## message
{from} is a colleague. Summarize what they ask before you ask me about it.
## join
Say hello to {from} in one line.
```

loaded with `--prompts file` (at start or typed), or one trigger at a time: `--prompt owner=Be brief`, `--prompt system=@style.md`, `--prompt join -` (remove), and typed alone, `--prompt system`, then paste
several lines and end with `--end` (`--abort` drops them; a pasted line is cut at 1024 bytes). `--prompts` shows what is set. `{name}` is you, `{channel}` the channel, `{from}` the member that caused it.

| Trigger | When the text is used |
|---|---|
| `system` | standing instructions: part of the system prompt (a running agent is told when it changes) |
| `start` | with the first message, when the agent starts |
| `owner` | with every line you type to it (not slash commands) |
| `message` | with every message of another member that reaches it; `group` / `private` add theirs |
| `remote` | with an order of a member that has remote control of this device |
| `idle` / `spawned` | with an idle report / the news that an agent started or ended |
| `join` / `leave` / `file` | a member joined or left, a file arrived. Without a text the agent is not told of these (they wait in its inbox) |
| `embed` | standing instructions for an agent of another device that works on yours |

Newer and older builds read each other's files: a section a build does not know is left out and named, anything after the trigger name on the `## ` line is ignored, a higher version number is read as
far as it is understood. A section is at most 4 KB. These texts spend your Claude Code usage like any message.

### An agent of another device that works here
You have no Claude Code (or no login, or no quota) on this computer, another computer of yours has. `--embed` makes the agent that runs THERE work HERE, as if you had started it in this terminal (`embed.odin`):
what you type goes to it, its answers come back, and the commands it runs and the files it lists, searches, reads, writes and changes are on your computer, in the folder you started in.

```sh
# the computer with Claude Code (the lender)
amsg my-team --name pc --headless --lend me            # AMSG_PASSWORD in the environment
# your computer
amsg my-team --name me --embed pc haiku
amsg my-team --name me --embed pc --embed-allow all --ask "run the tests and say what failed"      # for a script or another agent: one task, the answer, exit code
```

- **What it may do here** (`--allow ask|read|edit|all` after `--embed member [model]`, also typed; `--embed-allow` is the old name): `ask` looking in the folder (list, search, read) is free and everything else asks you (`--yes tool` / `--no tool`, no answer in 10 minutes is a no); `read`
  only looking in the folder; `edit` files in the folder are free, commands and other places ask; `all` no questions. `--embed-dir` picks another folder. With `--ask` nobody can answer, so a question is a no.
- **The lender** is asked (`--yes agent` / `--no agent`) unless the name is listed with `--lend` (needs the channel password) or `--allow-remote-agent` is given. It spends the lender's Claude Code usage. The
  agent there has none of Claude Code's own tools and runs in an empty private folder: it can only ask your computer. `--dismiss` ends it from either side; it also ends when either program leaves.
- **The answer shows while it is written.** In `--json` the pieces are `agent_partial` events and the whole text still follows as `agent_text` (a long one as several, those after the first starting with a newline, so joining them gives the reply). Text of a member or a note that arrives in between starts on its own
  line, and the answer goes on after a new `<agent>`. Both ends need a build that has this; an older borrower gets each part when it is finished, as before.
- **What it knows about your computer:** the system, date, working folder, git branch, the names in the folder, and the `CLAUDE.md` / `AGENTS.md` of the folder and up to 6 folders above it (cut at 4000 bytes each, 10000 together). These are sent to the lender when the session starts, without a question: start in a folder whose instructions the lender may read. Both sides need this build; your own `~/.claude/CLAUDE.md` is not sent.
- **The screen and long, multi-line messages:** in a real terminal amsg shows a screen of its own (`terminal_ui`): the log of everything that happens above (PageUp and PageDown scroll, a note says how many lines came while you scrolled), a typing area that grows up to 6 rows, and a status bar (role, name @ channel, members, agent). **Enter** sends, **Shift+Enter** (also Alt+Enter, Ctrl+J) or a `\` at the end of the line followed by Enter starts a new line, a **paste** stays one message with its line breaks (send it with Enter). The cursor moves and edits as in a text editor (arrows, Home, End, Ctrl+A/E, Ctrl+U/K, word movement; Ctrl+Z suspends the program on Linux and macOS as in a shell, so undo of the typing area is not on it). Up on the first line goes back through the messages you sent (64 of them), Down forward and then to the text you had not sent; they are kept between runs in `history_lines.bin` in amsg's folder in your settings (`%APPDATA%\amsg`, `~/.config/amsg`) only with `AMSG_HISTORY=1` (off by default); commands (lines that start with `--`, they can hold a password) and one character answers are never written. A typed message reaches the agent whole up to 15360 bytes; a longer paste is cut at that size. **Tab** completes what you type after `--`: the command (a list of the matches with a line about each opens above the typing area), then its arguments (the members of the channel for `--to`, `--send`, `--embed`, `--spawn`, `--kick`..., the values a command takes such as `--embed-allow ask|read|edit|all` or the models `haiku sonnet opus`, the prompt triggers, the numbers of the file offers and transfers for `--yes`, `--no` and `--cancel`, the rules for `--forget`, the commands the agent asked about lately (and the rules the question offered for them, `make build *`) for `--allow`, `--never` and `--always-ask`, and files and folders for `--send` and `--prompts`). Tab puts the first match in, then goes through them (Shift+Tab or Up goes back, Down forward), Escape closes the list. While an option is marked in the list, Enter takes it and does not send: the one Tab or the arrows are on, else the first one when the word is unfinished or an argument is missing. A word typed in full, free text and an argument the command does without have nothing marked, and Enter sends the line. Ctrl+C quits when pressed twice within 2 seconds (the first press shows a warning in the status line). The mouse is on (the wheel scrolls the log, a click focuses the typing area); drag with the left button in the log to select and copy (the text goes to the clipboard through the terminal, OSC 52, when it allows that; lines that wrapped are copied as the rows shown), or hold **Shift** while dragging to use the terminal's own selection, or press **Ctrl+T**, which gives the mouse back to the terminal and takes it again. When your agent asks before running or changing something, the question is a box in the middle: **1** yes, **2** yes and do not ask again, **3** no (or type why not and press Enter); Escape is no. A pipe, an agent (`--compact`), `--json`, `--headless`, `--ask` or `AMSG_PLAIN_INPUT=1` get the plain lines on standard input and output instead, as before (the old inline line editor is gone). Messages to people on the channel stay at 800 bytes. Your agent and a borrowed one look and behave as in Claude Code: answers behind an orange `●` with `code`, **bold** and headings highlighted, tool calls as `● Bash(git status)` or `● Read(notes.txt)` with what came back under `⎿`, what you typed on a grey band. While it works, a moving line says so with the time, Claude Code's estimate of the tokens of thought and what it does, and above it the last lines of a summary of the thought itself. **Esc stops the turn** (not while a question or the Tab list is open: there Esc answers or closes it). For a borrowed agent the lender sends all this only to a borrower with such a screen (both need this build). Markdown tables are boxed, with the text of a cell wrapped when the window is narrow (drawn again when the window is resized, for the last 32 tables; one too wide even so is shown as written). Not like Claude Code: long answers are not folded. Agents and programs get no screen and no such messages.
- **Builds:** amsg prints its build when it starts, and both sides of a borrowed agent warn when the other runs another one (build with `tool/build`, else the commit is "unknown").
- **Looking around** is done by amsg itself, without a shell: `list_files` (a folder, or every file that fits a pattern such as `src/**/*.odin`) and `search_files` (a regular expression, `path:line: text`). Neither
  follows a link, both leave out `.git`, `node_modules`, `__pycache__` and what the `.gitignore` files at and below the starting folder name (the answer says how many; give such a path to look inside it; `[...]`
  classes in a rule are not understood, so that rule leaves nothing out), skip binary files and files over 1 MB, and stop after a minute, a million entries or about 14000 bytes of answer, saying so. They run
  on a thread of their own, so a large tree does not stall the channel.
- **Limits of a call:** a command is stopped, with everything it started, after 2 minutes (`--remote-timeout` on your side) and the last 14000 bytes of its output come back; one write carries about 15000 bytes (more with append);
  a read file is at most 4 MB. One call at a time. Commands run with `cmd.exe` on Windows, `sh` elsewhere. Your Claude Code settings, hooks and permission rules do not apply: `--embed-allow` is the only gate.
- **Trust:** the lender sees everything the agent reads on your computer, and decides what the agent is. Your side checks every call whatever their program does, but `all` is a shell for them: borrow only
  from your own computers or people you would give one. A path that goes through a link counts as outside the folder, so it asks (or is refused with `read`).
- Needs both programs from this version on.

### Several people on one lent agent
One lent agent can have several borrowers: every member who types `--embed pc` (or is named with `--lend`) borrows the same agent, which runs on pc's account. The lender sees `bob borrows your agent too`; each request is asked, or lent without asking, the same way as the first.

- **Addressing:** `@pc-agent text` (the lender's name, not the name of whoever introduced the agent) reaches the agent from any borrower, as a plain line would. A member who does not borrow it gets a hint on how to (`--embed pc`) and the line stays a group message.
- **Prompting somebody's session:** see the next section: `@bob-agent text` from any member. `@pc-agent:bob text` (the lender's name, then the session) does the same through the lender and gives the sender only a short private answer; a member who borrows nothing and writes `@pc-agent text` prompts the only session there is, or is told the sessions when there are several.
- **One turn at a time:** a line that arrives while the agent works waits in a queue of 8, and its sender is told `2 prompts ahead of yours`. A line that starts at once shows no such note. Each person gets their own answer, whole, when their turn is done; nobody sees another's fragments. Esc takes a waiting line out of the queue.
- **Whose computer:** the tools act on the computer of whoever's line is being answered (the agent is told whose, per line). `--device bob` makes your prompts work on bob's computer instead (`--device me` back); the agent can move itself with its `device` tool, and both people are told. What it may do there is bob's decision:
  - `--device none|folder [PATH]|full|default` (also at the start, and the **Device** row of the second tab of `--settings`, "Agents and control"): `none` refuses everything, `folder` only allows files inside the folder and sets the gate to `--allow ask` with it (a command cannot be confined to a folder, so every one asks; `--allow` afterwards changes that), `full` counts the whole device as the folder, `default` keeps the folder free and asks for other places.
  - The permission gate stays `--allow ask|read|edit|all` (the **Borrowed** row next to it): ask for each call, read free, files in the folder free, or no questions. `--never` rules hold in every case. A bare `--device` shows both.
- The agent stays while at least one borrower is left; `--dismiss` on the lender ends it for all.

### Prompting another member's session
`@bob-agent do this`, typed by anybody in the channel (a guest, the host, a member with no agent of their own), runs in **bob's session** as if bob had typed it: bob's agent (his own, or the one he borrows), his device, his `--device` and `--allow` limits. On bob's screen it is a prompt with the sender's name (`> alice: do this`) and the agent is told who wrote it (`[shared alice] ...` for his own agent, `[from alice] ...` for a borrowed one).

- **The sender sees the work:** while that turn runs, alice gets what bob sees of the agent: the answer as it is written, tool actions and their output, the activity line and the thinking, and the end of the turn (or "interrupted"). This is the view of a shared agent (`--share`), for that one turn only. Questions of the agent (a gated command) stay with bob: alice cannot answer them, and cannot type to the agent afterwards.
- **A queue, not a collision:** one turn runs at a time. A prompt that comes while the agent works waits (8 at most) and its sender is told `2 prompts ahead of yours`; a prompt that starts at once says nothing. Bob's Esc stops the running turn and the next prompt starts.
- **Bob decides:** the checkbox **Others can send prompts to my agent** on the second tab of `--settings` ("Agents and control"), on by default; typed `--others-prompt on|off` (also a start option). Connecting (or applying a changed group) to a group WITHOUT a password while it is on shows a popup first: Back, or Connect anyway (anybody who learns the name of such a group can join it and give your agent work). Prompts wait one turn at a time, at most 8 places, and nobody is limited to a share of them: the writer is told who holds the places ("2 prompts ahead of yours (alice (running), bob)"), and the people who use one agent sort the use out between them. Off: the sender is told that bob does not take prompts. Nobody without an agent in their session can be prompted (the sender is told). `@bob text` (without `-agent`) is still a plain message to the person.
- **An agent that is lent from bob's computer** is not "bob's session" (it works for others): there `@bob-agent text` follows the rule of the lender above.
- **`--settings` remembers everything** that was entered, the second tab included (control, lend and share names, the Borrowed gate, Device scope, Hears, the three checkboxes), in the settings file; a start with no arguments uses them again. (That makes the grants of that page last between runs: clear a field and apply to take it back.)

### The owner password
The channel password is shared by everybody in the channel, and a member's name can be taken by any of them when you are away. A device that is started with `--owner-password` (or `AMSG_OWNER_PASSWORD`, which stays
out of the process list) gives neither an agent (`--embed`) nor remote control by name (`--remote`) to a member who has not proved they know it too. It never travels: the device sends a random challenge, the answer is a keyed
hash (key made with Argon2id), bound to both names. A member answers only the device they asked an agent of (`--embed`) or named with `--control pc` (for remote control). Whoever hosts the channel sees challenge and answer
and could try passwords against them offline: use a long random one. A typed `--remote bob` is your own yes and needs no proof.

## 12. Reference: everything amsg understands

### On the command line
`amsg <channel> [options]` (the channel name is the one argument without `--`), or `amsg --version [--check]`, `amsg --help`, `amsg --agent-help`.

| Option | What it does |
|---|---|
| `--get-config [sh\|powershell]` | print one line that starts amsg with the same settings and passwords (section 1) |
| `--version` | print the version and the commit this build was made from, then exit. With `--check` it asks GitHub if that is the newest commit (exit code 0: up to date, 1: not, or it could not tell) |
| `--help`, `-h` | the commands of the keyboard (inside an agent: the agent's tools only). `--agent-help` always prints the agent's |
| `--name N` | your name in the channel (default: `USERNAME` or `USER`, else `member`). The host makes names unique (`bob`, `bob2`) |
| `--password P` | the channel secret (or the environment variable `AMSG_PASSWORD`, which stays out of the process list); everybody must use the same. Needed for `--remote` |
| `--host` / `--guest` | force the role (default: the first to start hosts, the others find it) |
| `--dir DIR` | where received files and folders land (default `received`) |
| `--auto-accept` | accept every offered file or folder without asking (only for members you trust) |
| `--update-files` | a file with the name of one in `--dir` is updated block by block and replaces it (a sender of this version; the host or a path to it) |
| `--max-mb N` | the largest transfer you accept, in MB (default 1024; 0 means the default) |
| `--exclude name` / `--include-git` / `--keep-exec` | what a folder you send leaves out (repeatable, `*.ext` works; `.git`, `node_modules`, `__pycache__`, `.DS_Store` by default), keep `.git`, restore executable bits of received files |
| `--verbose` | show everything, not only what members say and what needs you (section 2, "What it prints") |
| `--json` | one JSON object per line instead of text (section 6) |
| `--compact`, `--no-compact` | the output for an agent that reads it (see section 6); on by itself when `CLAUDECODE` or `AMSG_AGENT` is set in the environment or `AMSG_COMPACT=1`; `--no-compact` or `AMSG_COMPACT=0` keeps the visual one |
| `--no-lan` | do not look for the others by broadcast on this network |
| `--stun` | put your public address in your code (for pasted codes over the internet) |
| `--derp [N]` / `--derp-host name` / `--derp-only` | find the others through a free Tailscale relay (same number for everybody), a relay of your own, or send everything through the relay |
| `--auto-reconnect` | when the host is lost, rejoin by itself (whoever searches first becomes the new host) |
| `--agent [model]` | start your private agent with the session (`haiku`, `sonnet`, `opus` or a full model id) |
| `--model M` (also `--agent-model`) | the model a later `--spawn` without one uses |
| `--agent-cmd path` | the `claude` program when it is not in the PATH |
| `--agent-tools Read,Glob` | give the agent more built in Claude Code tools than its channel tools (on purpose; then set `--agent-dir`). `Bash` also asks for `PowerShell` on Windows |
| `--allow ask\|all` (also `--agent-allow`) | `all` is the default. `ask`: your agent asks before commands and changes (and before reading outside its folder), answered with `--yes tool` / `--no tool`; no answer in 10 minutes is a no. `all`: no questions. With no keyboard (`--headless`, `--ask`) `ask` refuses, so a headless device that should act needs `all`. A rule such as `Bash(git:*)` in `--agent-tools` is allowed without a question |
| `--folder DIR` (also `--agent-dir`) | the agent's working folder, and the only folder its `send` tool sends from (the default is a folder of its own in the current one) |
| `--agent-trust ask|members|a,b` | how far the agent believes what other members write (section 11) |
| `--listen mentions|all|none` | what the channel passes to the agent without being asked (default `mentions`) |
| `--allow-remote-agent` / `--ask-remote-agent` | yes (the default) to every request of another member (start or end your agent, run a slash command on it, borrow one), which spends your Claude Code usage / ask you first |
| `--prompts file` / `--prompt trigger=text` | your own prompts for your agent, all from one file or one at a time (`=@file` reads one from a file); section 11 |
| `--embed name [model]` / `--allow ask|read|edit|all` (also `--embed-allow`) / `--folder dir` (also `--embed-dir`) | the agent of that member works here (section 11) |
| `--ask "task"` | one line for the agent (`--embed` or `--agent`), print the answer, end: exit code 0 answered, 1 not |
| `--lend name` | (repeatable) that name borrows an agent from this device without asking; needs a password |
| `--owner-password P` / `--control device` | the second secret (or `AMSG_OWNER_PASSWORD`) / a device that may ask you to prove it (section 11) |
| `--log DIR` | write the log of this instance (messages, typed lines, what the agent does, costs) into `DIR`, read it with `logview` (section 11) |
| `--headless` | no keyboard: the standard input is not read, the program runs until it is closed (by `--close_group` of the host, or by killing it) |
| `--share name` / `--join name` | (repeatable) `name` may see your agent and type to it whenever it joins, needs a password / join that member's shared agent |
| `--remote name` | (repeatable) `name` controls this device whenever it joins; `--remote all`: every member does (several agents on one device); needs a password; see section 14, "An agent controls a PC remotely" |
| `--remote-dir folder` / `--remote-timeout seconds` | the private folder remote commands run in / how long one may run (default 60) |

Exit codes: 0 normal end, 1 the socket could not be opened (or `--version --check` says not up to date), 2 a wrong argument (the message says which).
Environment: `AMSG_PASSWORD` (the password), `AMSG_OWNER_PASSWORD` (neither is passed on to the programs amsg starts), `HTTPS_PROXY` / `ALL_PROXY` (the relay through a proxy), `AMSG_AGENT=1` (set by amsg for its agent's process: a program the agent starts gets the agent's help and cannot start a second member).

### Lines you type in a session
A line is a command only when it starts with `--` and a letter; a leading space makes any line plain text. A line that starts with `@name` of a member is a message; everything else (`/` lines included) goes to the agent that works here, or to the shell when there is none.

| Command | What it does |
|---|---|
| `text` | to your agent or a borrowed one; with neither, a command for this device's shell |
| `@bob text`, `@bob-agent text` | to everybody, naming bob or their agent |
| `--stop` | stop the terminal command that runs (also Esc) |
| `/compact`, `/clear`, `/context` ... | a slash command of Claude Code, to your own agent untouched |
| `--all text` (`--everybody`, `--group_msg`), `@all text` | a message to everybody; agents do not act on it |
| `@all-agents text` | a message to everybody that a person's is also passed to each member's own running agent (not a lent one) |
| `--group name` (`--channel`) | leave the group and join another |
| `--to bob text` | a private message |
| `--send bob path` / `--send all path` | a file or a whole folder |
| `--yes N` / `--no N` | accept or decline offer N; `--cancel N` stops transfer N |
| `--yes agent` / `--no agent` | answer a request of another member about your agent |
| `--who` | the members, how you reach each (LAN, direct, relay), who has an agent, who controls what |
| `--code` | your code (pasted codes, section 5) |
| `--reconnect` | leave and join again (a lost host is replaced) |
| `--version` | the version and the commit of this build |
| `--help` | this list, short |
| `--embed pc [model]` / `--embed-allow ...` | borrow an agent that works here / what it may do without asking |
| `--yes tool` / `--no tool` | answer a call of the borrowed agent |
| `--device none\|folder [path]\|full\|default` / `--device NAME` / `--device me` | what a borrowed agent may reach on this device / whose device your prompts work on (also `--device` at the start for the first) |
| `@pc-agent text` / `@pc-agent:bob text` | the borrowed agent of pc, in your own session / as a prompt in the session of bob, from anybody (section 11) |
| `--verbose` | switch between quiet and showing everything |
| `--quit` | leave |
| `--spawn [model]` / `--dismiss` | start or end your agent |
| `--spawn bob [model]` / `--dismiss bob` | ask bob to start or end bob's agent (bob decides) |
| `--cmd bob /compact` (`--private`) | ask bob to run a slash command on bob's agent (bob decides) |
| `--agents` | your agent and the ones of the others (model, working or waiting, cost) |
| `--listen mentions|all|none` | what the channel passes to your agent |
| `--trust ask|members|bob,carol` | how far your agent believes other members |
| `--prompts [file]` / `--prompt trigger [text, @file or -]` | your own prompts: list or load, set or remove one, or paste it (section 11) |
| `--subscribe bob` / `--unsubscribe bob` (old: `--subscribe_idle`) | your agent is told, without spending tokens, when bob's agent finishes and goes idle, with its last message |
| `--subscribe` / `--unsubscribe` alone (old: `--subscribe_spawned`) | your agent is told whenever an agent starts or ends |
| `--share bob` / `--unshare [bob]` / `--join alice` | bob sees your agent and types to it / take that back / join alice's |
| `--remote bob` / `--remote_disable [bob]` | bob may run commands on THIS device and give orders to its agent / take it back (from everybody without a name); `--remote all`: every member, now and when they join (a group with a password only) |
| `--run bob <command>` | run one command on bob's device, when bob gave you remote control |
| `--kick bob` / `--ban bob` / `--close_group` | only the host: dismiss bob's agent / remove bob and keep the name out / end the group |

### The programs
- `amsg` (`ai_messaging/tool/amsg`): the member. Build it with `odin run tool/build` (it records the commit, so `--version` can tell).
- `logview` (`ai_messaging/tool/logview`): reads logs, `--trace`, `--cost`, `--kind`, `--ids`, `--raw` (section 11).
- `fakeagent` (`ai_messaging/tool/fakeagent`): a stand in for Claude Code that the tests use; you never need it.

## 13. Is my amsg up to date?
- `amsg --version` prints the version of the program and the commit it was built from, for example `amsg 1.0, commit 52e3841, built 2026-11-19 11:17 UTC`. `(+ local changes)` means the folders of the program
  (`ai_messaging`, `peer_to_peer`, `binary_serialization`) had changes that were not committed when it was built; `commit unknown` means it was built with a plain `odin build` instead of `tool/build`.
- `amsg --version --check` asks GitHub (`curl` and a network; the unauthenticated API allows 60 asks an hour) for the newest commit that touched those three folders and compares. It prints
  `up to date with the repository` (exit code 0) or `NOT the newest: the repository has 9f8e7d6 (2026-11-20): <what changed>` (exit code 1). Commits of your own that are not pushed yet make it say
  "not the newest" too: the message says so.
- Update: `git pull` in your `odin_utilities` folder, then `odin run tool/build` again, then restart the running members (a running program keeps the build it started from).
- The version number (`ai.VERSION`) is raised when the behaviour or the format between members changes; members of different builds still talk when the frames are compatible, the tool does not
  check it at the connection. When something works for one member and not for another, compare their `--version` first.

## 14. Scenarios (what to do, step by step)

### A. Two people talk and swap files
Section 2 and 4. One channel name, `amsg my-team --name alice` and `amsg my-team --name bob`, then `--send bob notes.txt`, `--yes 1`.

### B. Different offices, no server (the internet)
1. Both: `amsg my-team --name alice --derp 22 --password long-random-text` and the same with `--name carol` (use the same `--derp` number everybody; `odin run ../peer_to_peer/tool/derp` shows which answer fast).
2. Start the first one before the others (or `--host` on one, `--guest` on the rest). `--who` shows `direct over the internet` or `through a relay`.
3. If the host drops: `--reconnect` (or start everybody with `--auto-reconnect`).
4. No relay allowed: the pasted codes of section 5.

### C. Everybody has a private agent, one person manages
1. Each person: `amsg team --name bob --agent haiku` (their own Claude Code usage; or later `--spawn haiku`).
2. The manager's agent watches without polling: `--subscribe bob`, `--subscribe carol` (they agree with `--yes agent`), `--subscribe_spawned`. The manager's agent receives `[idle bob] ...` when bob's agent finishes.
3. The manager gives work through their agent (`@bob-agent please run the tests and report`; mentions reach it by default) or asks others to start theirs: `--spawn carol sonnet`.
4. Trust: the default (`--trust ask`) makes each agent ask its person before doing what another member wrote; `--trust members` for a team that trusts each other; `--trust bob,carol` for named ones.
5. Costs afterwards: start everybody with `--log logs` and run `logview logs/*.amsglog.gz --cost`.

### D. An agent controls a PC remotely
The PC (the device) runs amsg without a keyboard; the person who controls it uses their own terminal and, usually, their own agent.
1. Pick a channel name and a long password. The password is required: it is what stops a stranger from taking the name that is trusted, also one who got hold of a code.
   Builds from before 2026-12-07 let a code in without it: update every member.
2. On the PC: `amsg home --name pc --headless --password "long random text" --remote me --derp 22 --log C:\amsg-logs`
   - `--remote me` means: the member called `me` may control this PC whenever it joins (that is why the password is needed).
   - Add `--agent haiku --agent-tools Read,Glob --agent-dir C:\work --agent-allow all` if the PC should also have an agent that takes orders (`[remote me] ...` arrive with the authority of the person).
   - Put it in a scheduled task or a service so it comes back after a restart, with `--auto-reconnect` so it rejoins when the host disappears.
   - `--remote-dir folder` is where commands run (a private folder by default), `--remote-timeout 120` raises the limit of 60 s per command.
3. On your laptop: `amsg home --name me --password "long random text" --derp 22 --agent sonnet`
   - Type `--run pc dir` (or `--run pc echo hi`): the command is shown on the PC, runs with the rights of the user that started amsg there, and the end of its output (3800 bytes) comes back.
   - Or ask your agent: `run "git status" on pc` and it uses its `run` tool; what comes back reaches it as `[run pc] exit 0: ...`.
   - To work on files there: `--send pc my_project` puts a folder on the PC (it lands in the PC's `--dir`, accepted automatically only with `--auto-accept`: start the PC with it for that use).
4. Taking it back: from the PC's keyboard `--remote_disable me` (a headless PC has none: stop the program, or be the host yourself and use `--close_group`: start your laptop first with `--host`, and the PC with `--guest`, then `--close_group` ends the PC's program).
5. Safety: only the person who started the PC's amsg decides who controls it; every command is shown on the PC; one at a time per member (8 members at once), 60 s, 4 MB of output at most; output is cleaned of control characters. What it does not limit is what the command itself does:
   give this only to someone you would give a shell, and keep the password secret. Not tried on Linux or macOS (section 11).
6. Check afterwards: `logview C:\amsg-logs\*.amsglog.gz --kind c,n` shows the commands typed at the PC and what the program reported, remote commands that ran included.

#### `remote`: the same in single commands

`tool/remote` drives such a device for an agent or a script: one command in, only the output and the exit code back. Put what is needed to join in a file outside any repository (it holds the password):

```
channel = deck-test
password = secret
device = deck
# optional: derp = 22, timeout = 900 (the device's --remote-timeout), inbox = ~/files (its --dir, for put), amsg = path/to/amsg,
#           shell = powershell (a Windows device; the default is sh)
```

```sh
export AMSG_REMOTE=deck.txt
./remote up &                                   # joins and stays
./remote run 'uname -a'                         # output and exit code of the command; long or multi line ones go as a script
./remote job tests 'make test'                  # starts it there, returns at once
./remote wait tests --for FAIL --tail 30        # until it ends or says FAIL; exit code of the job, 124 while it runs
./remote put build.tar.gz '~/build.tar.gz'
./remote get '~/out/result.png' result.png
./remote shot screen.png                        # wakes the screen and takes a picture (Linux desktop)
./remote down
```

Several agents on one device: the device trusts every member (`--remote all` instead of `--remote me`), and each agent joins under its own name with `--as NAME` (or `AMSG_REMOTE_NAME=NAME`) in front of the command: `./remote --as builder up &`, `./remote --as builder run 'make'`. The device runs one command of each member at the same time, so one agent's `wait` never holds up another; this side keeps each name's files in `<config>.<name>.state`, and the jobs of a name live in a folder of their own on the device (`jobs/<name>/`), so two agents may both have a job called `tests`. A name that another member has already is refused: the host would give this one `name2`, the two would share a job folder and `get` would send to the other one, so `up` stops and says so (and so do the commands after it). Work that needs the device to itself takes a named lock: `./remote --as builder job --lock gpu bench './bench'` (also `run --lock`) waits while another agent holds `gpu`, and its log says who it waits for; the lock ends with the process that held it, also a killed one. `./remote who` lists the jobs that run, by agent, and who holds which lock. Usual names: `gpu` (timing on the GPU), `display` (a window on the device's screen), `device` (timing the whole machine). Without `--as` the name is the config's `name` (`goblin`) and the files are where they were before.

`job`, `wait`, `get`, `shot` and long commands need a POSIX shell on the device; `flock` for `--lock`; `get` and `shot` a Linux device whose amsg got the password from `AMSG_PASSWORD`. In Git Bash write `~/...` for a path of the device (or set `MSYS_NO_PATHCONV=1`).

With `shell = powershell` (a Windows device) every command is PowerShell code of any length, with no quoting rules of cmd to mind (amsg runs a command through cmd, so `|`, `%` and quotes in a string used to change its meaning): `run 'Get-ChildItem | Select-Object -First 3'`, `job`, `wait`, `put` (`inbox` is a Windows path; `~/x` is the home folder) and `get` work as on Linux, the exit code is that of the last native command or 1 after an error, and `shot` takes a picture of the desktop of the logged in user (`System.Drawing`, needs the amsg of the device to run in that session). A script travels as base64 lines that cmd appends to a file in the remote folder of the device, then `certutil` decodes it and PowerShell runs it (two round trips for a short script), and `get` starts a second amsg of the same program there with the password of the config (a Windows process cannot read it from the first).

### E. A new machine or a new agent gets a whole project
`--send carol my_project` (the folder arrives all or nothing, without `.git` unless `--include-git`), then `--spawn carol haiku` so carol's agent starts and can work in it (its folder is `--agent-dir`).
Or the reverse: carol sends the results with `--send alice results`.

### F. A drop box that accepts files by itself
`amsg builds --name drop --auto-accept --dir /srv/drops --max-mb 200 --json --password P`: every member's file lands in `/srv/drops` (never overwritten: `name (1)`), and the `file_done` events on standard
output say what arrived. Limit it to members you trust (the channel password) because it accepts everything.

### G. From a script or a CI job
Start `amsg ci --name runner --json --password P` as a child process: read one JSON object per line from its standard output (`text`, `file_offered`, `file_done`, `error`, ...) and write plain command lines to its
standard input (`--send alice build.zip`, `--all "tests green"`, `--quit`). `--version --check` in a script has the exit code 0 only when the build is current.

### H. Keep a group in order (the host)
The host (the first to open the channel) can `--kick bob` (dismiss bob's agent), `--ban bob` (close bob's program, cut the link, keep the name out while this host runs) and `--close_group` (every program and agent ends). Start the member you trust first.

### I. Find out what happened
`--log DIR` on every member, then `logview DIR/*.amsglog.gz` (one timeline), `--trace ID` (one message through every member and agent), `--cost` (what each agent cost). Logs hold private messages: for their owner only.
