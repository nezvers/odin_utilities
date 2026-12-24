# terminal_multiplexer

## Build and run

Run from the folder of the library (`cd terminal_multiplexer`).

```sh
odin test . -strict-style -vet
odin check . -no-entry-point -strict-style -vet
odin run tool/mux                                       # the multiplexer: a new session on a server that goes on when you leave
odin run tool/mux -- attach                             # back to it; also: ls, new -s work, kill-session -t work, kill-server
odin run tool/mux1                                      # the same in one process, no server (prefix Ctrl+B: % " x o arrows d)
odin run tool/layoutdiff -- [cases] [seed] [steps] [commands]     # compares the layout tree with a real tmux (WSL on Windows) on random commands
```

The parts of a terminal multiplexer (a tmux compatible one built on `terminal_ui` and `virtual_terminal`, plan in `terminal_ui/docs/MULTIPLEXER.md`). So far: the layout tree of a window (how its panes share the screen), panes (a program in a [pseudo terminal](pseudo_terminal/README.md) and the `virtual_terminal` that holds its screen), a window of panes, the keys turned back into bytes for the program (`KeyBytes`), sessions (`new-session`, `kill-session`, `list-sessions`, `switch-client`) of numbered windows (`new-window`, `select-window`, `next-window`, `last-window`, `kill-window`, `rename-window`, `resize-window`), formats (`display-message`, `list-windows -F`, `list-panes -F`, `#{?cond,a,b}` and the rest of tmux's format language), options (`set-option`, `show-options`, `source-file`, a tmux config file), and the command language (`CommandRunText(&ctx, "split-window -h -l 30%")`, key bindings as tmux text). `tool/mux1` is the multiplexer in one process, `tool/mux` is the one with a server and clients.

## Server and clients

`mux` starts a server when there is none and attaches to a new session; Ctrl+B then `d` leaves it running, `mux attach [-t name]` comes back, also after the terminal was closed. Several clients can attach, to the same session or to others; a session takes the size of one of them. Any other command line is sent to the server and its answer printed: `mux ls`, `mux split-window -t work:`, `mux set -g status off`. `mux kill-server` ends it, and so does the end of the last session.

`mux attach -r` attaches read-only, as in tmux: the client watches. Its keys, paste and mouse reach no pane, and of its bindings only those made of `attach-session` (no `-d -x -c`), `copy-mode`, `detach-client` (itself), `list-clients`, `send-keys -X` (moving in copy mode) and `switch-client` (itself) run; any other says "client is read-only". While a writable client is attached its size does not count. `switch-client -r` toggles it.

`-L name` picks another server (socket), `-f file` a configuration in tmux's language that runs when the server starts (else `~/.mux.conf`). Only the user who started a server can connect to it: a named pipe with an owner only access list on Windows (no remote machines), a Unix socket in a private folder (`/tmp/mux-<uid>`, or under `MUX_TMPDIR`) elsewhere.

`server-access` lets other users in, as in tmux: `server-access -a alice` (writable), `-r alice` read-only (her clients watch, see `attach -r` above), `-w alice` writable again, `-d alice` sends her clients away with "access not allowed", `-g staff` a group, `-l` the list (`alice (U,R)`). The user who runs the server and root (Windows: the system account) are always in it. She connects with `mux -S <path> attach`, the path `mux display -p '#{socket_path}'` prints (`\\.\pipe\mux-<your user>-default` on Windows, `/tmp/mux-<your uid>/default` elsewhere). `mux list-clients` shows her clients as tmux does: `client-1: work [80x24] [user alice] (attached,focused,ignore-size,read-only,UTF-8)`; the formats `client_user`, `client_uid` (a SID on Windows), `client_readonly`, `client_flags`, `user`, `uid` and `socket_path` are there for your own lists. Unlike tmux the pipe or socket opens for the listed users by itself (Windows has no `chmod` for a named pipe; on POSIX the folder becomes passable and the socket writable while anyone is listed, and private again when nobody is): who stays is decided by the list, a user the list does not name is refused. A user's clients are checked when they connect and again at every change. Windows: a guest gets read and write of data on the pipe, not the right to serve it. Windows Terminal or another console that knows escape sequences is needed.

### Copy mode and scrollback

The configuration language is tmux's: quotes and escapes (`\n`, `\t`, `\u00e9`; outside single quotes a backslash escapes, so write a Windows path in single quotes), `;`, `{ }` blocks, `%if`/`%elif`/`%else`/`%endif` with a format as the condition, `$NAME`, `${NAME}`, `~`, and `NAME=value` or `%hidden NAME=value` lines (a hidden variable is not given to programs):

```
EDITOR_NAME=vim
%if "#{==:$EDITOR_NAME,vim}"
set -g mode-keys vi
%endif
bind-key v {
  split-window -h
  select-pane -L
}
```

As in tmux the whole file is read before any of it runs: conditions and variables do not see what the file's own commands set, and text that cannot be read (an open quote or `{`, a missing `%endif`) runs nothing. A command that fails drops the rest of its line, the other lines run. Not here: `~otheruser`.

`if-shell` (`-b -F -t`) and `run-shell` (`-b -C -E -c -t`) run a line in `cmd.exe` on Windows and `/bin/sh` elsewhere, so a line written for one is not always good for the other:

```
if-shell 'where nvim' 'set -g @editor nvim' 'set -g @editor vim'
bind-key g run-shell 'git status --short'
```

`pipe-pane [-o] [command]` gives what a pane's program writes from now on to another program, without a command it stops (`bind P pipe-pane -o 'cat >> ~/pane.log'` switches a log on and off). The server never waits for that program: it holds 256 KB for it and drops what does not fit. `-I` is not here. In copy mode `copy-pipe` and `pipe` give the selection to a command, or to `copy-command` when they have none (`set -s copy-command clip.exe` on Windows, `pbcopy` or `xclip -i` elsewhere; the default keys for copying use it).

What a program wrote is printed when `mux run-shell` was typed in a shell, else shown to the client (below). tmux serves on while it waits for one of these; this server is one thread and does so only with `-b`, or when a key or the prompt ran it as the last command. Else (a configuration file, a command typed in a shell) it waits up to 10 seconds and answers nobody meanwhile: **a program that calls `mux` needs `-b`**. Not here: `-d` and `-n` of `run-shell`.

What a command prints (`list-windows`, `show-options`, `run-shell`, the errors of a configuration file) is shown in the status line when it is one line. A longer answer opens over the active pane, from its first line, as in copy mode: the same keys scroll, search and copy, `q` closes it, and later answers go under it. The program goes on running underneath. (tmux opens the view for one line too.)

`display-popup` (`-E -EE -k -b -B -w -h -x -y -T -s -S -d -e -C`) opens a program in a box over your panes, for a shell or a picker: `bind g display-popup -E -w 80% -h 80% lazygit`. It takes all keys; without `-E`, and once its program ended, Escape or C-c close it. It needs a client (a key or the prompt, not `mux display-popup` typed in a shell), commands behind it do not wait for it, and it cannot be moved with the mouse.

`status-keys vi` gives the command prompt tmux's vi keys (Escape for the command keys, shown in `message-command-style`). `lock-server`, `lock-session` and `lock-client`, and `lock-after-time` seconds without a key or the mouse, make the attached client run `lock-command` on its terminal (the default, `lock -np`, is tmux's; set one that exists on your system, such as `vlock`); nothing is shown until it ends. Only with the server, not `mux1`. With `scroll-on-clear` (on by default) a screen that a program clears goes to the history first. `alternate-screen off` keeps full screen programs on the normal screen, so what they showed can be scrolled back to. `set-titles on` names the terminal after `set-titles-string`. `allow-rename on` lets a program name its window (`ESC k name ESC \`; an empty name gives the automatic one back), `allow-set-title off` keeps programs from changing their pane's title.

The status line has `status-left`, the window list and `status-right` (by default the pane's title, the time and the date), cut to `status-left-length` and `status-right-length`. The times are `strftime`'s (`%H:%M %d-%b-%y`, English names), also in `display-message` and through `#{t:session_created}`; it is drawn again every `status-interval` seconds (15, so a clock with `%S` wants `set -g status-interval 1`). Colours and styles are tmux's (`fg=#89b4fa,bg=black,bold`; names, `colour0` to `colour255`, `#rrggbb`, not the names of X11 or themes), in `status-style`, `status-left-style`, `status-right-style`, `window-status-style`, `window-status-current-style`, `window-status-last-style`, `message-style` and as `#[...]` inside of a format; a style with a word that is none is left out as a whole. `status-justify` places the window list, `status-position top` puts the line over the window. The borders between panes are in `pane-border-style`, every side of the active pane in `pane-active-border-style` (green, yellow while it is in copy mode); two panes share their one border, so each has the half of it. Where borders meet they join as in tmux (`├ ┤ ┬ ┴ ┼`). `pane-border-lines` is `single`, `double`, `heavy`, `simple` (`- | +`), `number` (the number of the pane) or `spaces`; `pane-border-indicators` is `colour` (the halves above), `arrows` (arrows pointing into the active pane), `both` or `off` (the whole shared border). 
`#(command)` in a format runs the command (`cmd.exe` on Windows, `/bin/sh` elsewhere) beside the server and shows the last line it printed:

```
set -g status-right '#(git -C "#{pane_current_path}" branch --show-current) %H:%M'
```

It runs again when the status line is drawn `status-interval` seconds after the last time (never again with 0), keeping the old line until then. A command that goes on printing shows its newest line, one that printed nothing for two seconds `<'command' not ready>`. Mind that `%` is read as the time first: write `%%` for the shell.

`set -g pane-border-status top` (or `bottom`) gives every pane a line on its border with `pane-border-format` (by default the pane's number and title); the panes at that edge of the window give a row to it. With `mouse on` the line between panes under each other is dragged on its status line, also with `top`, where tmux 3.6 selects text instead.

`set -g status 2` (up to 5) gives more lines: the second lists the panes of the window, the third the sessions. `status-format[0]` to `[4]` replace a line with a format of your own (`#[align=left|centre|right]` and styles work; tmux's long default formats do not all work here). With `set -g mouse on` a click on the pane or session line selects that pane or goes to that session; `pane-status-style`, `pane-status-current-style`, `session-status-style` and `session-status-current-style` colour them. A format of your own is clickable where it says `#[range=window|N]`, `range=pane|%id` or `range=session|$id`, up to `#[norange]`; the wheel and the window menu work on the first line without a format. `message-line` picks the line for messages and prompts.

Hooks run commands when something happens, set as in tmux (`set-hook`, `show-hooks`; `-g` for all sessions, `-a` adds one more, `-u` takes it away, `-R` runs it now):

```
set-hook -g after-split-window 'select-layout even-vertical'
set-hook -g session-created 'set -g status-style bg=blue'
set-hook -g pane-exited 'display-message "pane #{hook_pane} ended"'
```

They run for `after-<command>`, `command-error`, `session-created`, `session-closed`, `session-renamed`, `session-window-changed`, `window-linked`, `window-unlinked`, `window-renamed`, `window-layout-changed`, `window-pane-changed`, `window-resized`, `pane-exited`, `pane-mode-changed`, `client-attached`, `client-detached`, `client-session-changed`, `client-resized`, `client-focus-in` and `client-focus-out`, `alert-bell`, `alert-activity` and `alert-silence`. tmux's other hooks (`pane-died`, `pane-focus-*`, `pane-title-changed`, `pane-set-clipboard`, `client-active`, themes) can be set and never run. A hook's own commands run no hooks. `show-hooks` prints a command as it was typed (tmux writes `splitw` out as `split-window`).

Ctrl+B then `[` (or PageUp) looks back through a pane's output while the program goes on running. The keys are tmux's: emacs by default, vi after `set -g mode-keys vi` (or `set -g mode-keys` in `~/.mux.conf`). Search is Ctrl+S/Ctrl+R (vi: `/`, `?`, `n`, `N`), selecting starts with Ctrl+Space (vi: Space, `V` for lines), Ctrl+W or Alt+W copies (vi: Enter), `q` or Escape leaves (vi: `q`). Ctrl+B then `]` pastes. What is copied also goes to the system clipboard where the terminal takes OSC 52 (`set -g set-clipboard off`: not). `history-limit` (2000) is the lines kept.

Several terminals of different sizes can look at one session: `window-size` (`latest`, `largest`, `smallest`, `manual`) and `aggressive-resize` say which size a window gets. A terminal smaller than the window sees the part around the cursor, a larger one a line along the window's edges and `fill-character` beyond. `resize-window` (`-x -y -L -R -U -D -A -a`) makes a window `manual`; `set -w -u window-size` gives it back to the terminals.

`wait-for` (`-S`, `-L`, `-U`) lets scripts wait for each other, `mux send-keys 'make; mux wait-for -S done' Enter \; wait-for done`; unlike tmux, keys typed at a client whose key binding waits are not held back. `list-buffers` takes `-F` and `-f` with `#{buffer_name}`, `#{buffer_size}`, `#{buffer_sample}` and `#{buffer_created}`.

Key tables of your own work as in tmux, for shortcuts behind a second key: `bind g switch-client -T git`, `bind -T git s split-window` (16 of them; `-r`, `list-keys -T`, `unbind -a -T`, `set -g key-table`, `prefix2`, `prefix-timeout`, and `#{client_key_table}` / `#{client_prefix}` for the status line).

Bindings work as in tmux: `bind -T copy-mode-vi v send -X begin-selection`, `bind -n key command` without the prefix, `send-keys "ls" Enter`, `paste-buffer`, `set-buffer`, `show-buffer`. All the keys of tmux's two copy mode tables are bound: jumps to a character (`f` `F` `t` `T` `;` `,`), a number typed first (vi) or with Alt (emacs) repeats the next key, a rectangle (vi: `v`, emacs: `R`), a mark (`X`, Alt+X), matching brackets (`%`), the word under the cursor (`*` `#`), `r` takes the pane's lines again, `P` hides the position. Not there: the mouse bindings of those tables (the mouse works, but is not bound),.

### Moving panes and windows

As in tmux, with its default keys: `swap-pane` (`{` `}`), `rotate-window` (`C-o`), `last-pane` (`;`), `break-pane` (`!`), `join-pane`/`move-pane`, `move-window` (`.`), `swap-window`, `link-window`, `unlink-window`, `suspend-client` (`C-z`), and the layout presets `select-layout`, `next-layout` (`Space`, `M-1` to `M-5`, `E`). `M-6` and `M-7` are the mirrored main layouts, `prefix C-b` (`send-prefix`) sends the prefix to the program. `prefix m` marks a pane (`M` takes the mark off), which `swap-pane` and `join-pane` then take without `-s`; the window shows `M` in the status line, the pane's border is not drawn differently. `prefix #` lists the paste buffers and `-` deletes the newest, `prefix /` says what a key does, `t` shows a clock, `~` the last messages, `f` opens the tree with only the panes that have a text in their name, title or screen. Not there yet: `customize-mode` (`C`), panning (`S-arrows`), `select-layout -o`. Where `select-layout -E` cannot make the panes even (a pane would have to be smaller than what is split inside it) nothing changes; tmux 3.6 hangs there.

A configuration can bind and unbind the mouse's names (`WheelUpPane`, `MouseDragEnd1Pane`) without an error, but the bindings are not kept: the mouse does what tmux does by default.

### Picking a session, window or pane

`prefix w` (windows) and `prefix s` (sessions) open tmux's `choose-tree` over the window: a tree with a preview of what the cursor is on. `Enter` or the number in front of a line goes there, a double click too.

| Keys | |
|---|---|
| `Up` `Down` `k` `j`, `PageUp` `PageDown`, `g` `G` | move |
| `Right` `l` `+`, `Left` `h` `-`, `M-+` `M--` | open and close a branch, or all of them |
| `x` then `y` | kill the session, window or pane |
| `v` | preview: off, large, normal |
| `O`, `r` | sort by number or name, reversed |
| `<` `>` | show more of the windows or panes in the preview |
| `q` `Escape` | leave |

For scripts: `capture-pane` (`-p -e -J -N -C -S -E -b -a`, output as tmux's, but a tab comes out as the spaces it moved over), `clear-history`, `set-buffer`, `show-buffer`, `load-buffer`, `save-buffer` (buffers can be named with `-b`; `buffer-limit` counts the others; `load-buffer -` reads the standard input of the shell, up to 512 KB) and `list-clients`.

New panes run `default-command` when it is set, in `default-shell` when that is set (also PowerShell on Windows), else the system's shell. What a command bound to a key prints opens over the pane (`q` closes it); a notice stays in the status line for `display-time` milliseconds or until a key. The border of a marked pane is in reverse video.

`set -p` gives a pane options of its own over its window's (`remain-on-exit`, `window-style`, `synchronize-panes`, `allow-rename`, `scroll-on-clear`, `cursor-style`, `pane-border-format`, `@name` and the like), and they go with the pane when it moves. `select-pane -P bg=red` colours one pane. As in tmux, a pane takes what is typed into another only when both have `synchronize-panes`.

`set -g focus-events on` tells a program that asks for it (editors do) when its pane gets or loses the focus: another pane, window or session, or the terminal itself (with the server, not `mux1`). The `pane-focus-in` and `pane-focus-out` hooks run then.

`set -s extended-keys on` lets a program that asks for it (xterm's modifyOtherKeys) tell keys apart that are one byte otherwise, such as Ctrl+Enter, Shift+Enter or Ctrl+Tab; `always` does it without asking, `extended-keys-format csi-u` picks the shorter form. What arrives is what your own terminal reports. On Windows 10 a program in a pane cannot ask for these (the console layer between it and `mux` drops the sequences), so without `extended-keys always` Shift+Enter and Ctrl+Enter arrive as a line feed, which starts a new line in Claude Code, `amsg` and PowerShell and does not send; tmux would send a plain Enter. **The mouse does not reach programs in panes there either** (the same layer drops their request for it): a click or the wheel works on `mux` itself only, so use a program's keys (in `amsg` type `--yes 1` instead of clicking a button).

With `allow-passthrough on` a program can send sequences straight to your terminal as under tmux (`ESC P tmux; ... ESC \\`, every ESC inside doubled), which is how pictures and some clipboard tools work; `all` does it also from panes you do not see. It is off by default: what is passed is not checked (with the server, not `mux1`). On Windows 10 the console layer between a program and `mux` drops these sequences, so it has no effect there.

Links a program prints (OSC 8, as `ls --hyperlink` does) reach your terminal as under tmux 3.4 and later, up to 64 different ones on a pane's screen and history at once. The console layer of Windows 10 may drop them before `mux` sees them.

A window that was not named is called after `automatic-rename-format` for its active pane: by default the program, `[tmux]` in copy mode and `[dead]` after a kept pane's program ended. `set -g automatic-rename-format '#{b:pane_current_path}'` names windows after their folder.

`link-window -s session:window -t session:number` puts one window into a second session: the same panes and programs, with a number in each. `unlink-window` takes it out of one session again (`-k` also out of its only one, which ends it); `kill-window`, or the last pane ending, takes it out of all. Unlike tmux, a session has a window only once, and the activity, bell and silence flags are the window's, not each link's.

`new-session -t session` makes a second session with the same windows that has its own current window, so two terminals can look at different windows of one set. What opens, closes or moves in one does so in all of them. `-t` with a name that is no session names a group of its own. Killing a session leaves the others; the last window closing ends them all. `#{session_group}`, `#{session_group_size}`, `#{session_group_list}` and `list-sessions` show the group.

`suspend-client` (prefix Ctrl+Z) stops the client until the shell continues it with `fg` (on Windows, which has no job control, it only draws the screen again). `start-server` starts a server without a session; it runs until `kill-server`. `show-prompt-history` and `clear-prompt-history` work on the command prompt's history.

A bell in a window you are not looking at marks it with `!` in the status line (`monitor-bell`, on). `set -g monitor-activity on` marks output with `#`, `set -w monitor-silence 30` a quiet window with `~`; `prefix M-n` and `M-p` go to the next and previous marked one. `bell-action`, `activity-action`, `silence-action` and `visual-bell`, `visual-activity`, `visual-silence` work as in tmux.

`prefix <` opens tmux's window menu and `prefix >` its pane menu (the right button on a window's name or on a pane too: hold it, move to an item, let go). `display-menu [-T title] [-x place] [-y place] name key command ...` makes menus of your own, and `respawn-pane -k` / `respawn-window -k` start a pane's program anew. Not in the menus: tmux's items about the word and the link under the mouse. A right click acts on the pane or window it is on by selecting it first.

The command takes `-s -w -N -r -O -F -f -t` and a template (`choose-tree "kill-window -t '%%'"`). Unlike tmux it belongs to the client, not to a pane, and always covers the whole window (as with `-Z`, which the default keys have). `/` (or `?`, Ctrl+S) searches the names of sessions and windows and the programs of panes, hidden lines too, and `n` and `N` go to the next and the one before; a search without capitals takes both cases. `f` asks for a filter (a format, as `-f`), `t` tags a line, `T` takes the tags off, Ctrl+T tags every session and `X` kills the tagged. Not there: a history of searches, running a command on the tagged (`:`), marks, reordering with `J` `K`.

`prefix =` (`choose-buffer`) lists the paste buffers with a preview: Enter or `p` pastes, `d` deletes, `D` deletes and `P` pastes the tagged. `prefix D` (`choose-client`) lists the clients (`client-N`; there are no terminal names): Enter or `d` detaches one, `D` the tagged. `detach-client -t client-N` does the same from a shell.

### Changing options and keys

`prefix C` (`customize-mode`) lists the server, session, and window and pane options and the key tables, moved through like the lists above, with what the current option is for underneath. `Enter` or `s` sets it where you are (a flag or a choice goes to its next value, anything else is asked for on the status line), `S` sets the global value, `w` the window's instead of the pane's. `u` unsets, `d` goes back to the default, `U` and `D` do so for the tagged lines. On a key, `Enter` on the key or its `Command` asks for another command, on `Note` for a note, on `Repeat` switches it. `C-s` searches the names, `v` changes the size of the description.

Every change runs the `set-option`, `bind-key` or `unbind-key` you would type, so it lasts as long as the server: put what you want to keep in the configuration file. Not as in tmux: no hooks or environment in the list, no `a` (rename an array key) or `e` (edit in an editor), and `-F` and `-f` are ignored.

### Which keys do what, and pane numbers

`prefix ?` lists the keys after the prefix with what they do (`list-keys -N`); `mux list-keys` prints every binding as a `bind-key` line (`-T table`, `-a`, `-1`, `-P prefix`, one key). `bind-key -N 'text'` gives a binding of yours a line there. The command of a binding is printed as it was bound.

After a key bound with `bind-key -r` (the arrows, with and without `Ctrl` and `Alt`) the others of those work without the prefix for `repeat-time` milliseconds (500; 0 turns it off), so `prefix Up Up Up` moves three panes. Any other key is the program\'s again.

`prefix q` shows the numbers of the panes with their sizes (`display-panes`); a digit goes to that pane. They stay `display-panes-time` milliseconds (`-d`, 0: until a key; `-N`: digits do not choose; `display-panes "kill-pane -t '%%'"` does something else with the chosen one).

### Zoom

Ctrl+B then `z` (`resize-pane -Z`) gives the active pane the whole window and back; the status line marks the window with `Z`. Another pane, a split or a closed pane ends it, as in tmux; `select-pane -Z` and `split-window -Z` keep it.

### Mouse

A program in a pane that asks for the mouse (vim, `amsg`) gets it from the active pane, with the option on or off, as in tmux (not on Windows 10, see above). `set -g mouse on` (off at first, as in tmux): click a pane or a window name, drag a border to resize (where two cross, both move), drag in a pane to select and copy, double or triple click for a word or a line, wheel to scroll back (on the status line: to change windows), middle click to paste. A program that asked for the mouse gets it instead. On Windows 10 the console host does not pass that request on, so there `mux` does not know that a program wants the mouse. While `mux` has the mouse, most terminals give their own selection back with Shift held. The mouse bindings cannot be changed yet.

### Command prompt and questions

Ctrl+B then `:` opens a line at the bottom for any command (Left/Right, Home/End, Ctrl+U/K/W, Up/Down for what was typed before, Enter, Escape). `,` renames the window, `$` the session, `'` asks for a window number; `x` and `&` ask before they kill a pane or window. In a configuration, as in tmux: `command-prompt [-1] [-p "a,b"] [-I "a,b"] "template"` (`%%`, `%1`.. are the answers) and `confirm-before [-y] [-c key] [-p "question"] command`. The command is one quoted word or a `{ }` block. Only the first line of an answer such as `list-windows` is shown. `set -s history-file ~/.mux_history` keeps what was typed between runs of the server.

### What a pane runs

As in tmux. `new-session`, `new-window` and `split-window` take a command for the pane they make: one word is a line for the shell (`mux new "cd src && make"`; `$SHELL -c`, `cmd /d /s /c` on Windows), several words are a program and its arguments, run without a shell. Without one the pane runs the shell. The pane closes when its program ends.

### Folder and environment of new panes

As in tmux. A new session starts in the folder you type `mux` in. A command typed in a shell (`mux split-window`) starts its pane in that shell's folder, a key binding in the session's folder (`attach-session -c dir` changes it); `-c` names another one, and takes formats: `bind c new-window -c "#{pane_current_path}"` follows the pane (on Linux; elsewhere only with a shell that reports its folder with OSC 7, else the folder the pane started in).

A pane gets the server's environment (the one of the shell that started it), over it the variables `update-environment` names from the client that makes or attaches to the session (`SSH_AUTH_SOCK`, `DISPLAY`, ...), then `set-environment`, `-e NAME=value`, and the `PATH` of a shell the command was typed in. `show-environment` shows the changes. `MUX_PANE` is the pane's number.

```odin
import mux "odin_utilities/mux"

cells: [32]mux.LayoutCell                         // the memory is yours: two cells per pane at least
layout: mux.Layout
mux.LayoutInit(&layout, cells[:], 80, 24, 0)      // one pane, number 0
mux.LayoutSplit(&layout, 0, .LEFT_RIGHT, 1)       // pane 1 right of pane 0
mux.LayoutSplit(&layout, 1, .TOP_BOTTOM, 2, 5)    // pane 2 below pane 1, 5 rows
text := mux.LayoutDump(&layout)                   // "7605,80x24,0,0{...}": what tmux's #{window_layout} prints
mux.LayoutParse(&layout, text, {0, 1, 2})         // and the other way: a string of tmux loads
mux.LayoutResizeWindow(&layout, 100, 30)
mux.LayoutResizePane(&layout, 0, .LEFT_RIGHT, 5, true)
mux.LayoutSelect(&layout, .TILED, {0, 1, 2})      // the presets of select-layout
x, y, w, h, _ := mux.LayoutPaneRect(&layout, 1)
mux.LayoutClose(&layout, 2)
```

The arithmetic is tmux 3.6's (`layout.c`, `layout-set.c`, `layout-custom.c`): a border takes one cell between neighbours, a new pane is half (`-l` gives its size), remainders go to the last child, a pane is never smaller than one cell. Pane numbers are yours (tmux's `%N`). Not here: scrollbars and floating panes (tmux master only); the row of a `pane-border-status` line and zoom are handled outside of this arithmetic.

## Control mode

`mux -C` is tmux's control mode: a program starts `mux` with pipes and drives it with text. `mux -C` (a new session), `mux -C attach -t work`, `mux -C new -s name -- program`, or any other command (`mux -C ls`, answered and ended). Each line written to its standard input is a command (`;` joins several). Each command is answered between `%begin time number flags` and `%end` (or `%error`, with the reason). Between the blocks come:

- `%output %pane data` with what a program wrote, control characters and `\` as `\ooo`;
- `%window-add`, `%window-close`, `%window-renamed`, `%window-pane-changed` (and their `%unlinked-` forms for windows of other sessions), `%layout-change`, `%pane-mode-changed`;
- `%session-changed`, `%session-renamed`, `%session-window-changed`, `%sessions-changed`, `%client-session-changed`, `%client-detached`;
- `%paste-buffer-changed`, `%paste-buffer-deleted`, `%message`, `%config-error`, and `%exit` at the end.

A change from anywhere is told, also one typed in another terminal. An empty line, or the end of the input, detaches. The program sets its size with `refresh-client -C 100x30`; until then it does not change the size of the windows, and a session it makes is 80x24. `-CC` is the same for a terminal program such as iTerm2: wrapped in `ESC P 1000 p` ... `ESC \`, and what is typed is not echoed.

A program that cannot keep up can ask to be told: after `refresh-client -f pause-after=2` output comes as `%extended-output %pane age : data` (the age in milliseconds), and a pane whose output waited more than 2 seconds is paused: `%pause %pane`, what waited is dropped, and `refresh-client -A '%pane:continue'` goes on from now (`capture-pane` shows what is on it). `-A` also takes `pause`, `off` and `on`; `-f no-output` sends no output at all.

A program can also subscribe to a format instead of asking again and again: `refresh-client -B 'name:what:#{...}'`, where `what` is empty (the session), `%2` or `%*` (a pane or all of them), `@1` or `@*` (windows). The value comes once, then whenever it changed (looked at every second): `%subscription-changed name $session @window index %pane : value`, with `-` for what does not apply. `-B name` ends it.

A program that leaves 16 MB of output unread is told `%exit too far behind`. What appears and goes between two looks of the server (some milliseconds) is not told. As in tmux, what `run-shell` is told follows its block as plain lines, and the commands run after `if-shell` or `wait-for` have blocks of their own. The output of `run-shell -b` comes as `%message` (tmux shows it in a pane instead).

## Options that do nothing yet
Every option of tmux 3.6 can be set and shown, so that a tmux configuration loads without errors. These are kept and not acted on:

| Area | Options |
|---|---|
| Keys and typing | `xterm-keys`, `backspace`, `escape-time`, `assume-paste-time` |
| What programs may do | `input-buffer-size`, `variation-selector-always-wide` |
| Scrollbars (there are none) | `pane-scrollbars`, `pane-scrollbars-style`, `pane-scrollbars-position` |
| Other | `default-client-command`, `editor` |

Partly done: `destroy-unattached` acts when a client detaches or goes away, not when it switches to another session; `remain-on-exit` raises no `pane-died` hook; an ended program has no `pane_dead_signal`.
