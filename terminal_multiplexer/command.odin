package mux

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import pty_lib "pseudo_terminal"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

// The commands of tmux (the text they are written in is read by `parse.odin`): the flags of a command are read the
// way tmux's `args_parse` does (`-hb`, `-l 10`, `-l10`, `--`), and the commands run on a window. The words and commands live in buffers the caller gives:
// nothing here allocates except the temp allocator for messages.

COMMAND_WORDS_MAX :: 512
COMMANDS_MAX :: 64
COMMAND_BYTES_MAX :: 4096

// One command of a line: the word at `first` is its name, the next `count - 1` are its arguments.
CommandRange :: struct {
    first, count: int,
}

// The flags of a command. `spec` lists the letters, a letter followed by `:` takes a value (tmux's `args_parse` template).
Arguments :: struct {
    present: [128]bool,
    value: [128]string,
    count: [128]u8,                                      // how often a flag was given (`-vv`)
    variables: [16]string,                               // every `-e` (the one flag that is given more than once for more than a count)
    variable_count: int,
    positional: []string,
}

ArgsParse :: proc(spec: string, args: []string) -> (a: Arguments, reason: string, ok: bool) {
    index: int
    for index < len(args) {
        word: string = args[index]
        if len(word) < 2 || word[0] != '-' {
            break
        }
        index += 1
        if word == "--" {
            break
        }
        for position := 1; position < len(word); position += 1 {
            letter: u8 = word[position]
            at: int = strings.index_byte(spec, letter)
            if letter >= 128 || at < 0 || letter == ':' {
                return {}, fmt.tprintf("unknown flag -%c", letter), false
            }
            a.present[letter] = true
            a.count[letter] += 1
            if at + 1 < len(spec) && spec[at + 1] == ':' {
                switch {
                case position + 1 < len(word):
                    a.value[letter] = word[position + 1:]
                case index < len(args):
                    a.value[letter] = args[index]
                    index += 1
                case:
                    return {}, fmt.tprintf("-%c expects an argument", letter), false
                }
                if letter == 'e' && a.variable_count < len(a.variables) {
                    a.variables[a.variable_count] = a.value[letter]
                    a.variable_count += 1
                }
                break
            }
        }
    }
    a.positional = args[index:]
    return a, "", true
}

// A size as a command line says it: `10` cells or `30%` of `of`. False when it is neither.
ParseSize :: proc(text: string, of: int) -> (size: int, ok: bool) {
    if strings.has_suffix(text, "%") {
        percent, valid := strconv.parse_int(text[:len(text) - 1])
        return of * percent / 100, valid && percent >= 0 && percent <= 100
    }
    size, ok = strconv.parse_int(text)
    return size, ok && size >= 0
}

KeyName :: struct {
    name: string,
    code: tui.KeyCode,
}

// The key a name stands for: `x`, `C-b`, `M-x`, `Up`, `F5`, `Space` ... (tmux's key names). False for an unknown name.
KeyFromName :: proc(name: string) -> (key: tui.Key, ok: bool) {
    rest: string = name
    for len(rest) > 2 && rest[1] == '-' {
        switch rest[0] {
        case 'C':
            key.modifiers += {.CTRL}
        case 'M':
            key.modifiers += {.ALT}
        case 'S':
            key.modifiers += {.SHIFT}
        case:
            return {}, false
        }
        rest = rest[2:]
    }
    names := [?]KeyName{
        {"Up", .UP}, {"Down", .DOWN}, {"Left", .LEFT}, {"Right", .RIGHT}, {"Home", .HOME}, {"End", .END}, {"PageUp", .PAGE_UP}, {"PgUp", .PAGE_UP},
        {"PPage", .PAGE_UP}, {"PageDown", .PAGE_DOWN}, {"PgDn", .PAGE_DOWN}, {"NPage", .PAGE_DOWN}, {"IC", .INSERT}, {"Insert", .INSERT}, {"DC", .DELETE},
        {"Delete", .DELETE}, {"Enter", .ENTER}, {"Tab", .TAB}, {"Escape", .ESCAPE}, {"BSpace", .BACKSPACE}, {"F1", .F1}, {"F2", .F2}, {"F3", .F3},
        {"F4", .F4}, {"F5", .F5}, {"F6", .F6}, {"F7", .F7}, {"F8", .F8}, {"F9", .F9}, {"F10", .F10}, {"F11", .F11}, {"F12", .F12},
    }
    for entry in names {
        if entry.name == rest {
            key.code = entry.code
            return key, true
        }
    }
    switch {
    case rest == "Space":
        key.code, key.character = .CHARACTER, ' '
    case rest == "BTab":
        key.code, key.modifiers = .TAB, key.modifiers + {.SHIFT}
    case strings.rune_count(rest) == 1:
        for character in rest {
            key.code, key.character = .CHARACTER, character
        }
    case:
        return {}, false
    }
    return key, true
}

// Two keys are the same key: a letter with Shift is the capital letter, so Shift is not compared for characters.
KeyEqual :: proc(a: tui.Key, b: tui.Key) -> bool {
    if a.code != b.code || a.character != b.character {
        return false
    }
    if a.code == .CHARACTER {
        return a.modifiers - {.SHIFT} == b.modifiers - {.SHIFT}
    }
    return a.modifiers == b.modifiers
}

BINDINGS_MAX :: 384
BINDING_TEXT_MAX :: 1536                                // a menu is long: those over `BINDING_TEXT_SHORT` take one of the long places
BINDING_TEXT_SHORT :: 256
BINDING_LONG_MAX :: 24
BINDING_NOTE_MAX :: 80

KEY_TABLES_OWN :: 16                                    // key tables a configuration can name itself (`bind-key -T name`)
KEY_TABLE_NAME_MAX :: 32

// The key tables a binding can be in: after the prefix, without it (`-n`), the two of copy mode (`mode-keys`), and from the fifth value on the ones of
// `Bindings.names`.
KeyTable :: enum u8 {
    PREFIX,
    ROOT,
    COPY,
    COPY_VI,
}

KEY_TABLE_NONE :: KeyTable(255)                          // a name no binding was made in
KEY_TABLE_FIXED :: len(KeyTable)

KEY_TABLE_NAMES := [KeyTable]string{.PREFIX = "prefix", .ROOT = "root", .COPY = "copy-mode", .COPY_VI = "copy-mode-vi"}

Binding :: struct {
    key: tui.Key,
    table: KeyTable,
    short: [BINDING_TEXT_SHORT]u8,                       // the command (see `BindingText`)
    long: ^[BINDING_TEXT_MAX]u8,                         // nil: it is in `short`; else a place of `Bindings.long`
    length: int,
    note: [BINDING_NOTE_MAX]u8,                          // `bind-key -N`, what `list-keys -N` shows
    note_length: int,
    repeat: bool,                                        // `bind-key -r`: it can follow again without the prefix for `repeat-time`
}

// The keys and the commands they run (tmux's key tables).
Bindings :: struct {
    list: [BINDINGS_MAX]Binding,
    count: int,
    long: [BINDING_LONG_MAX][BINDING_TEXT_MAX]u8,        // free when no binding of `list` points at it
    names: [KEY_TABLES_OWN][KEY_TABLE_NAME_MAX]u8,       // of the own tables, each free when no binding of `list` is in it
    name_lengths: [KEY_TABLES_OWN]int,
}

@(private)
KeyTableUsed :: proc(b: ^Bindings, table: KeyTable) -> bool {
    for &binding in b.list[:b.count] {
        if binding.table == table {
            return true
        }
    }
    return false
}

KeyTableName :: proc(b: ^Bindings, table: KeyTable) -> string {
    if int(table) < KEY_TABLE_FIXED {
        return KEY_TABLE_NAMES[table]
    }
    own: int = int(table) - KEY_TABLE_FIXED
    return string(b.names[own][:b.name_lengths[own]])
}

// The table of a name: one of the four that always are, or one with a binding in it.
KeyTableFind :: proc(b: ^Bindings, name: string) -> (table: KeyTable, ok: bool) {
    for fixed, kind in KEY_TABLE_NAMES {
        if fixed == name {
            return kind, true
        }
    }
    if b != nil {
        for own in 0 ..< KEY_TABLES_OWN {
            table = KeyTable(KEY_TABLE_FIXED + own)
            if string(b.names[own][:b.name_lengths[own]]) == name && KeyTableUsed(b, table) {
                return table, true
            }
        }
    }
    return KEY_TABLE_NONE, false
}

// As `KeyTableFind`, and a name nothing has takes a free place (false: there is none, or the name is too long).
KeyTableAdd :: proc(b: ^Bindings, name: string) -> (table: KeyTable, ok: bool) {
    if found, known := KeyTableFind(b, name); known {
        return found, true
    }
    if name == "" || len(name) > KEY_TABLE_NAME_MAX {
        return KEY_TABLE_NONE, false
    }
    for own in 0 ..< KEY_TABLES_OWN {
        table = KeyTable(KEY_TABLE_FIXED + own)
        if !KeyTableUsed(b, table) {
            b.name_lengths[own] = copy(b.names[own][:], name)
            return table, true
        }
    }
    return KEY_TABLE_NONE, false
}

BindingSet :: proc(b: ^Bindings, key: tui.Key, text: string, table: KeyTable = .PREFIX, note: string = "", repeat: bool = false) -> bool {
    at: int = b.count
    for i in 0 ..< b.count {
        if b.list[i].table == table && KeyEqual(b.list[i].key, key) {
            at = i
        }
    }
    if at == BINDINGS_MAX || len(text) > BINDING_TEXT_MAX {
        return false
    }
    long: ^[BINDING_TEXT_MAX]u8
    if len(text) > BINDING_TEXT_SHORT {
        // a place nothing else points at
        search: for &place in b.long {
            for &other, i in b.list[:b.count] {
                if i != at && other.long == &place {
                    continue search
                }
            }
            long = &place
            break
        }
        if long == nil {
            return false
        }
    }
    binding: ^Binding = &b.list[at]
    binding.key, binding.table, binding.long, binding.length = key, table, long, len(text)
    copy(binding.long[:] if long != nil else binding.short[:], text)
    binding.note_length = copy(binding.note[:], note)
    binding.repeat = repeat
    b.count = max(b.count, at + 1)
    return true
}

// The command a binding runs.
BindingText :: proc(b: ^Binding) -> string {
    return string(b.long[:b.length]) if b.long != nil else string(b.short[:b.length])
}

BindingRemove :: proc(b: ^Bindings, key: tui.Key, table: KeyTable = .PREFIX) {
    for i in 0 ..< b.count {
        if b.list[i].table == table && KeyEqual(b.list[i].key, key) {
            b.list[i] = b.list[b.count - 1]
            b.count -= 1
            return
        }
    }
}

BindingGet :: proc(b: ^Bindings, key: tui.Key, table: KeyTable = .PREFIX) -> ^Binding {
    for i in 0 ..< b.count {
        if b.list[i].table == table && KeyEqual(b.list[i].key, key) {
            return &b.list[i]
        }
    }
    return nil
}

// The command of a key, "" when it has none.
BindingFind :: proc(b: ^Bindings, key: tui.Key, table: KeyTable = .PREFIX) -> string {
    binding: ^Binding = BindingGet(b, key, table)
    return BindingText(binding) if binding != nil else ""
}

// What the commands work on, and what they report.
CommandContext :: struct {
    session: ^Session,                                   // the session the running command works on (a `-t` can name another); nil: one window on its own (`window`)
    home: ^Session,                                      // the session of the client: `session` goes back to it for every command (set by the first command, changed by switch-client and new-session)
    last_session: ^Session,                              // the one before (`switch-client -l`)
    attached: bool,                                      // a client is looking (tmux's `session_attached`)
    read_only: bool,                                     // its keys, paste and mouse reach no pane and it runs only `CommandReadOnly` commands (`attach -r`, `server-access -r`)
    guest: bool,                                         // a client of another user than the server's (`server-access`): it cannot make itself writable again
    server: ^Server,                                     // for a server that may have no session yet (`session` is nil then)
    slot: int,                                           // which client this is (`Server.client_homes`)
    columns, rows: int,                                  // the size of the client's terminal, 0 when it is not known
    kill_server: bool,                                   // `kill-server` ran
    folder: string,                                      // the client's working folder, "" when it is not known
    environ: []string,                                   // the client's environment ("NAME=value"), empty when it is not known
    outside: bool,                                       // the command was typed in a shell, not at a client that is looking at a session
    input: string,                                       // the standard input of that shell, when the command reads it
    more: bool,                                          // commands wait behind the running one: `if-shell` and `run-shell` then wait for their program
    window: ^Window,                                     // what the command works on: the current window, or the one a `-t` named
    bindings: ^Bindings,
    quit: bool,                                          // detach-client or kill-server ran
    message: string,                                     // the last error or answer, in temp memory
    copied: string,                                      // what a copy command took, for the client's clipboard (temp memory)
    mouse: MouseState,                                   // the client's buttons and clicks (`mouse.odin`)
    waiting: int,                                        // the waiter of a `wait-for` that holds up the commands, + 1 (0: none does)
    popup: Popup,                                        // the client's `display-popup`, while it is open
    prompt: Prompt,                                      // the client's `command-prompt` or `confirm-before`, while it is open
    tree: Tree,                                          // the client's `choose-tree`, while it is open
    menu: Menu,                                          // the client's `display-menu`, while it is open
    printed: bool,                                       // `message` is what a command printed, not a notice (`ClientShow`)
    shell_output: bool,                                  // `message` is what `run-shell` was told: control mode writes it as it is
    raw: bool,                                           // `message` is a buffer's bytes: a shell gets them as they are, with no line end added
    numbers: PaneNumbers,                                // the client's `display-panes`, while it shows
    key_table: [KEY_TABLE_NAME_MAX]u8,                   // the table the next key is looked up in, empty: the one of `key-table`
    key_table_length: int,
    key_table_set: time.Tick,                            // when it was switched to (`prefix-timeout`)
    repeat_until: time.Tick,                             // after a `-r` binding: its table stays until then ({}: it does not)
    repeat_key: tui.Key,                                 // the key of that binding (`initial-repeat-time` is for the first press of one)
    hook_depth: int,                                     // command lists inside one another: the events run when the outermost ends (`hooks.odin`)
    hooks_server: ^Server,                               // the server of the outermost one (its session may be gone by the end)
    in_hook: bool,                                       // a hook's commands are running: they raise no hooks
    hook_window: ^Window,                                // the window a hook is about, which its commands work on
    flow: ^ControlFlow,                                  // the client is a program in control mode (`control.odin`), nil: it is not
    control_size: [2]int,                                // what `refresh-client -C` asked for, {}: nothing
}

// tmux's default `prefix` table (the part of it that exists here), as the text tmux has in `key-bindings.c`.
DEFAULT_BINDINGS :: `
bind-key -N 'Suspend the current client' C-z suspend-client
bind-key -N 'Send the prefix key' C-b send-prefix
bind-key -N 'Redraw the current client' r refresh-client
bind-key -N 'Set the main-horizontal-mirrored layout' M-6 select-layout main-horizontal-mirrored
bind-key -N 'Set the main-vertical-mirrored layout' M-7 select-layout main-vertical-mirrored
bind-key -N 'List all paste buffers' '#' list-buffers
bind-key -N 'Delete the most recent paste buffer' - delete-buffer
bind-key -N 'Describe key binding' / command-prompt -k -p key "list-keys -1N '%%'"
bind-key -N 'Show a clock' t clock-mode
bind-key -N 'Show messages' '~' show-messages
bind-key -N 'Toggle the marked pane' m select-pane -m
bind-key -N 'Clear the marked pane' M select-pane -M
bind-key -N 'Choose a paste buffer from a list' = choose-buffer -Z
bind-key -N 'Choose and detach a client from a list' D choose-client -Z
bind-key -N 'Customize options and key bindings' C customize-mode -Z
bind-key -N 'Display window menu' '<' display-menu -x W -y W` + WINDOW_MENU + `
bind-key -N 'Display pane menu' '>' display-menu -x P -y P` + PANE_MENU + `
bind-key -N 'Select the next window with an alert' M-n next-window -a
bind-key -N 'Select the previous window with an alert' M-p previous-window -a
bind-key -N 'Search for a pane' f command-prompt "find-window -Z '%%'"
bind-key -N 'Split window horizontally' % split-window -h
bind-key -N 'Split window vertically' '"' split-window -v
bind-key -N 'Zoom the active pane' z resize-pane -Z
bind-key -N 'Swap the active pane with the pane above' '{' swap-pane -U
bind-key -N 'Swap the active pane with the pane below' '}' swap-pane -D
bind-key -N 'Break pane to a new window' ! break-pane
bind-key -N 'Move to the previously active pane' \; last-pane
bind-key -N 'Select next layout' Space next-layout
bind-key -N 'Spread panes out evenly' E select-layout -E
bind-key -N 'Set the even-horizontal layout' M-1 select-layout even-horizontal
bind-key -N 'Set the even-vertical layout' M-2 select-layout even-vertical
bind-key -N 'Set the main-horizontal layout' M-3 select-layout main-horizontal
bind-key -N 'Set the main-vertical layout' M-4 select-layout main-vertical
bind-key -N 'Select the tiled layout' M-5 select-layout tiled
bind-key -N 'Rotate through the panes' C-o rotate-window
bind-key -N 'Rotate through the panes in reverse' M-o rotate-window -D
bind-key -N 'Move the current window' . command-prompt -T target "move-window -t '%%'"
bind-key -N 'Choose a session from a list' s choose-tree -Zs
bind-key -N 'Choose a window from a list' w choose-tree -Zw
bind-key -N 'Kill the active pane' x confirm-before -p "kill-pane #P? (y/n)" kill-pane
bind-key -N 'Prompt for a command' : command-prompt
bind-key -N 'Enter copy mode' [ copy-mode
bind-key -N 'Paste the most recent paste buffer' ] paste-buffer -p
bind-key -N 'Enter copy mode and scroll up' PPage copy-mode -u
bind-key -N 'Resize the pane up by 5' -r M-Up resize-pane -U 5
bind-key -N 'Resize the pane down by 5' -r M-Down resize-pane -D 5
bind-key -N 'Resize the pane left by 5' -r M-Left resize-pane -L 5
bind-key -N 'Resize the pane right by 5' -r M-Right resize-pane -R 5
bind-key -N 'Display window information' i display-message
bind-key -N 'Display pane numbers' q display-panes
bind-key -N 'List key bindings' ? list-keys -N
bind-key -T copy-mode ',' send-keys -X jump-reverse
bind-key -T copy-mode \; send-keys -X jump-again
bind-key -T copy-mode f command-prompt -1 -p "(jump forward)" "send-keys -X jump-forward -- '%%'"
bind-key -T copy-mode F command-prompt -1 -p "(jump backward)" "send-keys -X jump-backward -- '%%'"
bind-key -T copy-mode t command-prompt -1 -p "(jump to forward)" "send-keys -X jump-to-forward -- '%%'"
bind-key -T copy-mode T command-prompt -1 -p "(jump to backward)" "send-keys -X jump-to-backward -- '%%'"
bind-key -T copy-mode P send-keys -X toggle-position
bind-key -T copy-mode R send-keys -X rectangle-toggle
bind-key -T copy-mode X send-keys -X set-mark
bind-key -T copy-mode M-x send-keys -X jump-to-mark
bind-key -T copy-mode r send-keys -X refresh-from-pane
bind-key -T copy-mode M-l send-keys -X cursor-centre-horizontal
bind-key -T copy-mode C-l send-keys -X cursor-centre-vertical
bind-key -T copy-mode C-M-f send-keys -X next-matching-bracket
bind-key -T copy-mode C-M-b send-keys -X previous-matching-bracket
bind-key -T copy-mode M-1 command-prompt -N -I 1 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-2 command-prompt -N -I 2 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-3 command-prompt -N -I 3 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-4 command-prompt -N -I 4 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-5 command-prompt -N -I 5 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-6 command-prompt -N -I 6 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-7 command-prompt -N -I 7 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-8 command-prompt -N -I 8 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode M-9 command-prompt -N -I 9 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode C-Space send-keys -X begin-selection
bind-key -T copy-mode C-a send-keys -X start-of-line
bind-key -T copy-mode C-c send-keys -X cancel
bind-key -T copy-mode C-e send-keys -X end-of-line
bind-key -T copy-mode C-f send-keys -X cursor-right
bind-key -T copy-mode C-b send-keys -X cursor-left
bind-key -T copy-mode C-g send-keys -X clear-selection
bind-key -T copy-mode C-k send-keys -X copy-pipe-end-of-line-and-cancel
bind-key -T copy-mode C-n send-keys -X cursor-down
bind-key -T copy-mode C-p send-keys -X cursor-up
bind-key -T copy-mode C-r command-prompt -p "(search up)" "send-keys -X search-backward -- '%%'"
bind-key -T copy-mode C-s command-prompt -p "(search down)" "send-keys -X search-forward -- '%%'"
bind-key -T copy-mode C-v send-keys -X page-down
bind-key -T copy-mode C-w send-keys -X copy-pipe-and-cancel
bind-key -T copy-mode Escape send-keys -X cancel
bind-key -T copy-mode Space send-keys -X page-down
bind-key -T copy-mode N send-keys -X search-reverse
bind-key -T copy-mode g command-prompt -p "(goto line)" "send-keys -X goto-line -- '%%'"
bind-key -T copy-mode n send-keys -X search-again
bind-key -T copy-mode q send-keys -X cancel
bind-key -T copy-mode Home send-keys -X start-of-line
bind-key -T copy-mode End send-keys -X end-of-line
bind-key -T copy-mode NPage send-keys -X page-down
bind-key -T copy-mode PPage send-keys -X page-up
bind-key -T copy-mode Up send-keys -X cursor-up
bind-key -T copy-mode Down send-keys -X cursor-down
bind-key -T copy-mode Left send-keys -X cursor-left
bind-key -T copy-mode Right send-keys -X cursor-right
bind-key -T copy-mode M-< send-keys -X history-top
bind-key -T copy-mode M-> send-keys -X history-bottom
bind-key -T copy-mode M-R send-keys -X top-line
bind-key -T copy-mode M-b send-keys -X previous-word
bind-key -T copy-mode M-f send-keys -X next-word-end
bind-key -T copy-mode M-m send-keys -X back-to-indentation
bind-key -T copy-mode M-r send-keys -X middle-line
bind-key -T copy-mode M-v send-keys -X page-up
bind-key -T copy-mode M-w send-keys -X copy-pipe-and-cancel
bind-key -T copy-mode 'M-{' send-keys -X previous-paragraph
bind-key -T copy-mode 'M-}' send-keys -X next-paragraph
bind-key -T copy-mode M-Up send-keys -X halfpage-up
bind-key -T copy-mode M-Down send-keys -X halfpage-down
bind-key -T copy-mode C-Up send-keys -X scroll-up
bind-key -T copy-mode C-Down send-keys -X scroll-down
bind-key -T copy-mode-vi ',' send-keys -X jump-reverse
bind-key -T copy-mode-vi \; send-keys -X jump-again
bind-key -T copy-mode-vi f command-prompt -1 -p "(jump forward)" "send-keys -X jump-forward -- '%%'"
bind-key -T copy-mode-vi F command-prompt -1 -p "(jump backward)" "send-keys -X jump-backward -- '%%'"
bind-key -T copy-mode-vi t command-prompt -1 -p "(jump to forward)" "send-keys -X jump-to-forward -- '%%'"
bind-key -T copy-mode-vi T command-prompt -1 -p "(jump to backward)" "send-keys -X jump-to-backward -- '%%'"
bind-key -T copy-mode-vi P send-keys -X toggle-position
bind-key -T copy-mode-vi X send-keys -X set-mark
bind-key -T copy-mode-vi M-x send-keys -X jump-to-mark
bind-key -T copy-mode-vi r send-keys -X refresh-from-pane
bind-key -T copy-mode-vi v send-keys -X rectangle-toggle
bind-key -T copy-mode-vi C-v send-keys -X rectangle-toggle
bind-key -T copy-mode-vi z send-keys -X scroll-middle
bind-key -T copy-mode-vi '%' send-keys -X next-matching-bracket
bind-key -T copy-mode-vi '*' send-keys -FX search-forward -- "#{copy_cursor_word}"
bind-key -T copy-mode-vi '#' send-keys -FX search-backward -- "#{copy_cursor_word}"
bind-key -T copy-mode-vi BSpace send-keys -X cursor-left
bind-key -T copy-mode-vi C-Up send-keys -X scroll-up
bind-key -T copy-mode-vi C-Down send-keys -X scroll-down
bind-key -T copy-mode-vi 1 command-prompt -N -I 1 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 2 command-prompt -N -I 2 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 3 command-prompt -N -I 3 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 4 command-prompt -N -I 4 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 5 command-prompt -N -I 5 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 6 command-prompt -N -I 6 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 7 command-prompt -N -I 7 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 8 command-prompt -N -I 8 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi 9 command-prompt -N -I 9 -p (repeat) "send-keys -N '%%'"
bind-key -T copy-mode-vi C-c send-keys -X cancel
bind-key -T copy-mode-vi C-d send-keys -X halfpage-down
bind-key -T copy-mode-vi C-e send-keys -X scroll-down
bind-key -T copy-mode-vi C-b send-keys -X page-up
bind-key -T copy-mode-vi C-f send-keys -X page-down
bind-key -T copy-mode-vi C-h send-keys -X cursor-left
bind-key -T copy-mode-vi C-j send-keys -X copy-pipe-and-cancel
bind-key -T copy-mode-vi Enter send-keys -X copy-pipe-and-cancel
bind-key -T copy-mode-vi C-u send-keys -X halfpage-up
bind-key -T copy-mode-vi C-y send-keys -X scroll-up
bind-key -T copy-mode-vi Escape send-keys -X clear-selection
bind-key -T copy-mode-vi Space send-keys -X begin-selection
bind-key -T copy-mode-vi '$' send-keys -X end-of-line
bind-key -T copy-mode-vi / command-prompt -p "(search down)" "send-keys -X search-forward -- '%%'"
bind-key -T copy-mode-vi 0 send-keys -X start-of-line
bind-key -T copy-mode-vi : command-prompt -p "(goto line)" "send-keys -X goto-line -- '%%'"
bind-key -T copy-mode-vi ? command-prompt -p "(search up)" "send-keys -X search-backward -- '%%'"
bind-key -T copy-mode-vi A send-keys -X append-selection-and-cancel
bind-key -T copy-mode-vi B send-keys -X previous-space
bind-key -T copy-mode-vi D send-keys -X copy-pipe-end-of-line-and-cancel
bind-key -T copy-mode-vi E send-keys -X next-space-end
bind-key -T copy-mode-vi G send-keys -X history-bottom
bind-key -T copy-mode-vi H send-keys -X top-line
bind-key -T copy-mode-vi J send-keys -X scroll-down
bind-key -T copy-mode-vi K send-keys -X scroll-up
bind-key -T copy-mode-vi L send-keys -X bottom-line
bind-key -T copy-mode-vi M send-keys -X middle-line
bind-key -T copy-mode-vi N send-keys -X search-reverse
bind-key -T copy-mode-vi V send-keys -X select-line
bind-key -T copy-mode-vi W send-keys -X next-space
bind-key -T copy-mode-vi '^' send-keys -X back-to-indentation
bind-key -T copy-mode-vi b send-keys -X previous-word
bind-key -T copy-mode-vi e send-keys -X next-word-end
bind-key -T copy-mode-vi g send-keys -X history-top
bind-key -T copy-mode-vi h send-keys -X cursor-left
bind-key -T copy-mode-vi j send-keys -X cursor-down
bind-key -T copy-mode-vi k send-keys -X cursor-up
bind-key -T copy-mode-vi l send-keys -X cursor-right
bind-key -T copy-mode-vi n send-keys -X search-again
bind-key -T copy-mode-vi o send-keys -X other-end
bind-key -T copy-mode-vi q send-keys -X cancel
bind-key -T copy-mode-vi w send-keys -X next-word
bind-key -T copy-mode-vi '{' send-keys -X previous-paragraph
bind-key -T copy-mode-vi '}' send-keys -X next-paragraph
bind-key -T copy-mode-vi Home send-keys -X start-of-line
bind-key -T copy-mode-vi End send-keys -X end-of-line
bind-key -T copy-mode-vi NPage send-keys -X page-down
bind-key -T copy-mode-vi PPage send-keys -X page-up
bind-key -T copy-mode-vi Up send-keys -X cursor-up
bind-key -T copy-mode-vi Down send-keys -X cursor-down
bind-key -T copy-mode-vi Left send-keys -X cursor-left
bind-key -T copy-mode-vi Right send-keys -X cursor-right
bind-key -N 'Rename current window' , command-prompt -I "#W" "rename-window -- '%%'"
bind-key -N 'Rename current session' '$' command-prompt -I "#S" "rename-session -- '%%'"
bind-key -N 'Prompt for window index to select' "'" command-prompt -p index "select-window -t ':%%'"
bind-key -N 'Select the next pane' o select-pane -t +
bind-key -N 'Select the pane above the active pane' -r Up select-pane -U
bind-key -N 'Select the pane below the active pane' -r Down select-pane -D
bind-key -N 'Select the pane to the left of the active pane' -r Left select-pane -L
bind-key -N 'Select the pane to the right of the active pane' -r Right select-pane -R
bind-key -N 'Resize the pane up' -r C-Up resize-pane -U
bind-key -N 'Resize the pane down' -r C-Down resize-pane -D
bind-key -N 'Resize the pane left' -r C-Left resize-pane -L
bind-key -N 'Resize the pane right' -r C-Right resize-pane -R
bind-key -N 'Detach the current client' d detach-client
bind-key -N 'Create a new window' c new-window
bind-key -N 'Select the next window' n next-window
bind-key -N 'Select the previous window' p previous-window
bind-key -N 'Select the previously current window' l last-window
bind-key -N 'Kill current window' & confirm-before -p "kill-window #W? (y/n)" kill-window
bind-key -N 'Switch to previous client' ( switch-client -p
bind-key -N 'Switch to next client' ) switch-client -n
bind-key -N 'Switch to the last client' L switch-client -l
bind-key -N 'Select window 0' 0 select-window -t :0
bind-key -N 'Select window 1' 1 select-window -t :1
bind-key -N 'Select window 2' 2 select-window -t :2
bind-key -N 'Select window 3' 3 select-window -t :3
bind-key -N 'Select window 4' 4 select-window -t :4
bind-key -N 'Select window 5' 5 select-window -t :5
bind-key -N 'Select window 6' 6 select-window -t :6
bind-key -N 'Select window 7' 7 select-window -t :7
bind-key -N 'Select window 8' 8 select-window -t :8
bind-key -N 'Select window 9' 9 select-window -t :9
`

// Runs the commands of a text (one or several lines). Stops at the first that fails; `message` says why.
CommandRunText :: proc(c: ^CommandContext, text: string) -> bool {
    words: [COMMAND_WORDS_MAX]string
    bytes: [COMMAND_BYTES_MAX]byte
    commands: [COMMANDS_MAX]CommandRange
    count, _, reason, ok := CommandSplit(text, words[:], bytes[:], commands[:], c)
    if !ok {
        c.message = reason
        return false
    }
    more: bool = c.more
    defer c.more = more
    c.waiting = 0
    HooksEnter(c)
    defer HooksLeave(c)
    for i in 0 ..< count {
        range: CommandRange = commands[i]
        c.more = more || i < count - 1
        if !CommandRun(c, words[range.first:range.first + range.count]) {
            return false
        }
        if c.waiting > 0 {                               // the rest runs when the wait is over
            WaitKeepRest(c, words[:], commands[i + 1:count])
            break
        }
    }
    return true
}

// True for the commands whose answer is output, which tmux shows over the pane also when it is one line.
@(private)
CommandPrints :: proc(words: []string) -> bool {
    switch words[0] {
    case "list-buffers", "lsb", "list-sessions", "ls", "list-windows", "lsw", "list-panes", "lsp", "list-clients", "lsc", "list-commands", "lscm",
         "show-options", "show", "show-window-options", "showw", "show-buffer", "showb", "show-environment", "showenv", "show-hooks", "show-messages",
         "showmsgs", "show-prompt-history", "showphist":
        return true
    case "server-access":
        for word in words[1:] {
            if strings.has_prefix(word, "-") && strings.contains_rune(word, 'l') {
                return true                              // `-l` lists
            }
        }
        return false
    case "list-keys", "lsk":
        for word in words[1:] {
            if strings.has_prefix(word, "-") && strings.contains_rune(word, '1') {
                return false                             // `-1`: a notice in the status line
            }
        }
        return true
    case "display-message", "display":
        return slice.contains(words[1:], "-p")
    }
    return false
}

// Runs one command (`words[0]` is its name, aliases of tmux work).
CommandRun :: proc(c: ^CommandContext, words: []string) -> bool {
    if c.home != nil {
        c.session = c.home
    } else if c.session == nil && c.server != nil {
        c.session = ServerNewest(c.server, nil)          // a command from outside works on the session used last
    }
    if c.session == nil && c.server != nil {
        switch words[0] {
        case "set-hook", "show-hooks", "server-access", "new-session", "new", "start-server", "start", "show-prompt-history", "showphist", "clear-prompt-history", "clearphist", "kill-server", "list-sessions", "ls", "bind-key", "bind", "unbind-key", "unbind", "source-file", "source", "set-option", "set", "set-window-option", "setw", "show-options", "show", "set-environment", "setenv", "show-environment", "showenv", "if-shell", "if", "run-shell", "run", "list-keys", "lsk", "wait-for", "wait":
        case:
            c.message = "no sessions" if CommandKnown(words[0]) else fmt.tprintf("unknown command: %s", words[0])
            return false
        }
    }
    if c.session != nil {
        if c.home == nil {
            c.home = c.session
        }
        c.window = c.session.current
        for w in c.session.windows[:c.session.count] {
            if w == c.hook_window {
                c.window = w
            }
        }
    }
    HooksEnter(c)
    defer HooksLeave(c)
    c.raw = false
    ok: bool = CommandRunOne(c, words)
    c.printed = c.printed || (ok && CommandPrints(words))
    HookAfterCommand(c, words, ok)
    server: ^Server = c.server if c.server != nil else (c.home.server if c.home != nil else nil)
    if server != nil {
        server.client_homes[c.slot] = c.home if c.attached else nil
    }
    return ok
}

// The commands a read-only client may run (tmux's `CMD_READONLY`): what looks, moves its own view or leaves. Each of them has more rules of its own for such
// a client (attach without -d -x -c, detach only itself, switch only itself, send-keys only -X).
CommandReadOnly :: proc(name: string) -> bool {
    switch name {
    case "attach-session", "attach", "copy-mode", "detach-client", "detach", "list-clients", "lsc", "send-keys", "send", "switch-client", "switchc":
        return true
    }
    return false
}

// What a read-only client sends (a binding, a command line from a shell): tmux looks at the whole list first and runs none of it when one command may not
// run. False with "client is read-only". A list that does not parse is let through, so the run reports why.
ReadOnlyAllows :: proc(c: ^CommandContext, text: string) -> bool {
    if !c.read_only {
        return true
    }
    words: [COMMAND_WORDS_MAX]string
    bytes: [COMMAND_BYTES_MAX]byte
    commands: [COMMANDS_MAX]CommandRange
    count, _, _, ok := CommandSplit(text, words[:], bytes[:], commands[:])   // no context: reading it must not set anything
    if !ok {
        return true
    }
    for range in commands[:count] {
        if range.count > 0 && !CommandReadOnly(words[range.first]) {
            c.message = "client is read-only"
            return false
        }
    }
    return true
}

// A command of `CommandRunOne`: what has no session to work on yet is told apart from what does not exist.
@(private)
CommandKnown :: proc(name: string) -> bool {
    NAMES :: " new-window neww select-window selectw next-window next previous-window prev last-window last kill-window killw rename-window renamew resize-window resizew " +
        "split-window splitw kill-pane killp select-pane selectp resize-pane resizep kill-session rename-session rename has-session has switch-client switchc copy-mode " +
        "send-keys send paste-buffer pasteb set-buffer setb show-buffer showb load-buffer loadb save-buffer saveb capture-pane capturep pipe-pane pipep display-popup popup wait-for wait clear-history clearhist list-clients lsc list-buffers lsb delete-buffer deleteb show-messages showmsgs clock-mode choose-buffer choose-client display-menu menu respawn-pane respawnp respawn-window respawnw find-window findw command-prompt confirm-before confirm display-message display list-windows lsw " +
        "list-panes lsp show-window-options showw detach-client detach attach-session attach select-layout selectl next-layout nextl previous-layout prevl " +
        "swap-pane swapp rotate-window rotatew last-pane lastp break-pane breakp join-pane joinp move-pane movep move-window movew link-window linkw unlink-window unlinkw swap-window swapw send-prefix refresh-client refresh choose-tree customize-mode list-keys lsk display-panes displayp " +
        "server-access new-session new start-server start suspend-client suspendc show-prompt-history showphist clear-prompt-history clearphist kill-server lock-server lock lock-session locks lock-client lockc list-sessions ls bind-key bind unbind-key unbind source-file source set-option set set-window-option setw show-options show set-environment setenv show-environment showenv if-shell if run-shell run set-hook show-hooks "
    return strings.contains(NAMES, strings.concatenate({" ", name, " "}, context.temp_allocator))
}

// What changed is drawn without being asked, so all that is left is what a control client asks for: its size (`-C 100x30`, `-C 100,30`), flags
// (`-f pause-after=2,no-output`), the output of single panes (`-A '%1:continue'`; `on`, `off`, `pause`) and subscriptions (`-B name:what:format`).
@(private)
CmdRefreshClient :: proc(c: ^CommandContext, args: []string) -> bool {
    for arg, i in args {
        if len(arg) < 2 || arg[0] != '-' || strings.index_byte("CABfF", arg[1]) < 0 {
            continue
        }
        value: string = arg[2:] if len(arg) > 2 else args[i + 1] if i + 1 < len(args) else ""
        if arg[1] == 'f' || arg[1] == 'F' {
            if c.flow != nil {
                rest: string = value
                for flag in strings.split_iterator(&rest, ",") {
                    ControlFlag(c.flow, flag)
                }
            }
            continue
        }
        if c.flow == nil {
            c.message = "not a control client"
            return false
        }
        if arg[1] == 'B' {
            ControlSubscribe(c.flow, value)
            continue
        }
        if arg[1] == 'A' {
            // as tmux, what cannot be read is passed over
            colon: int = strings.index_byte(value, ':')
            if colon > 1 && value[0] == '%' {
                pane, ok := strconv.parse_int(value[1:colon], 10)
                switch value[colon + 1:] if ok else "" {
                case "on":
                    ControlPaneSet(c.flow, pane, .OFF, false)
                case "off":
                    ControlPaneSet(c.flow, pane, .OFF, true)
                case "continue":
                    ControlPaneSet(c.flow, pane, .PAUSED, false)
                case "pause":
                    ControlPaneSet(c.flow, pane, .PAUSED, true)
                }
            }
            continue
        }
        at: int = strings.index_any(value, "x,")
        columns, rows: int
        columns_ok, rows_ok: bool
        if at > 0 {
            columns, columns_ok = strconv.parse_int(value[:at], 10)
            rows, rows_ok = strconv.parse_int(value[at + 1:], 10)
        }
        if !columns_ok || !rows_ok || columns < 1 || columns > DAEMON_COLUMNS_MAX || rows < 1 || rows > DAEMON_ROWS_MAX {
            c.message = "bad size argument"
            return false
        }
        c.control_size = {columns, rows}
    }
    return true
}

@(private)
CommandRunOne :: proc(c: ^CommandContext, words: []string) -> bool {
    name: string = words[0]
    args: []string = words[1:]
    switch name {
    case "new-window", "neww":
        return CmdNewWindow(c, args)
    case "select-window", "selectw", "next-window", "next", "previous-window", "prev", "last-window", "last":
        return CmdSelectWindow(c, name, args)
    case "kill-window", "killw":
        return CmdKillWindow(c, args)
    case "rename-window", "renamew":
        return CmdRenameWindow(c, args)
    case "resize-window", "resizew":
        return CmdResizeWindow(c, args)
    case "split-window", "splitw":
        return CmdSplitWindow(c, args)
    case "kill-pane", "killp":
        return CmdKillPane(c, args)
    case "select-pane", "selectp":
        return CmdSelectPane(c, args)
    case "resize-pane", "resizep":
        return CmdResizePane(c, args)
    case "select-layout", "selectl", "next-layout", "nextl", "previous-layout", "prevl":
        return CmdSelectLayout(c, name, args)
    case "swap-pane", "swapp":
        return CmdSwapPane(c, args)
    case "rotate-window", "rotatew":
        return CmdRotateWindow(c, args)
    case "last-pane", "lastp":
        return CmdLastPane(c, args)
    case "break-pane", "breakp":
        return CmdBreakPane(c, args)
    case "join-pane", "joinp", "move-pane", "movep":
        return CmdJoinPane(c, args)
    case "move-window", "movew":
        return CmdMoveWindow(c, args, false)
    case "swap-window", "swapw":
        return CmdSwapWindow(c, args)
    case "link-window", "linkw":
        return CmdMoveWindow(c, args, true)
    case "unlink-window", "unlinkw":
        return CmdUnlinkWindow(c, args)
    case "send-prefix":
        return CmdSendPrefix(c, args)
    case "start-server", "start":
        return true                                      // whoever sent it has started one (`tool/mux`)
    case "suspend-client", "suspendc":
        return CmdSuspendClient(c, args)
    case "show-prompt-history", "showphist", "clear-prompt-history", "clearphist":
        return CmdPromptHistory(c, name, args)
    case "refresh-client", "refresh":
        return CmdRefreshClient(c, args)
    case "list-buffers", "lsb":
        return CmdListBuffers(c, args)
    case "delete-buffer", "deleteb":
        return CmdDeleteBuffer(c, args)
    case "show-messages", "showmsgs":
        return CmdShowMessages(c, args)
    case "clock-mode":
        return CmdClockMode(c, args)
    case "choose-buffer":
        return CmdChoose(c, .BUFFERS, args)
    case "choose-client":
        return CmdChoose(c, .CLIENTS, args)
    case "customize-mode":
        return CmdCustomize(c, args)
    case "display-menu", "menu":
        return CmdDisplayMenu(c, args)
    case "respawn-pane", "respawnp", "respawn-window", "respawnw":
        return CmdRespawn(c, name, args)
    case "find-window", "findw":
        return CmdFindWindow(c, args)
    case "new-session", "new":
        return CmdNewSession(c, args)
    case "kill-session":
        return CmdKillSession(c, args)
    case "list-sessions", "ls":
        return CmdListSessions(c, args)
    case "rename-session", "rename":
        return CmdRenameSession(c, args)
    case "has-session", "has":
        return CmdHasSession(c, args)
    case "switch-client", "switchc":
        return CmdSwitchClient(c, args)
    case "list-keys", "lsk":
        return CmdListKeys(c, args)
    case "display-panes", "displayp":
        return CmdDisplayPanes(c, args)
    case "choose-tree":
        return CmdChooseTree(c, args)
    case "copy-mode":
        return CmdCopyMode(c, args)
    case "send-keys", "send":
        return CmdSendKeys(c, args)
    case "paste-buffer", "pasteb":
        return CmdPasteBuffer(c, args)
    case "wait-for", "wait":
        return CmdWaitFor(c, args)
    case "display-popup", "popup":
        return CmdDisplayPopup(c, args)
    case "pipe-pane", "pipep":
        return CmdPipePane(c, args)
    case "capture-pane", "capturep":
        return CmdCapturePane(c, args)
    case "clear-history", "clearhist":
        return CmdClearHistory(c, args)
    case "list-clients", "lsc":
        return CmdListClients(c, args)
    case "server-access":
        return CmdServerAccess(c, args)
    case "set-buffer", "setb", "show-buffer", "showb", "load-buffer", "loadb", "save-buffer", "saveb":
        return CmdBuffer(c, name, args)
    case "command-prompt":
        return CmdCommandPrompt(c, args)
    case "confirm-before", "confirm":
        return CmdConfirmBefore(c, args)
    case "display-message", "display":
        return CmdDisplayMessage(c, args)
    case "list-windows", "lsw":
        return CmdListWindows(c, args)
    case "list-panes", "lsp":
        return CmdListPanes(c, args)
    case "set-option", "set", "set-window-option", "setw":
        return CmdSetOption(c, name, args)
    case "set-hook":
        return CmdSetHook(c, args)
    case "show-hooks":
        return CmdShowHooks(c, args)
    case "show-options", "show", "show-window-options", "showw":
        return CmdShowOptions(c, name, args)
    case "set-environment", "setenv":
        return CmdSetEnvironment(c, args)
    case "show-environment", "showenv":
        return CmdShowEnvironment(c, args)
    case "if-shell", "if":
        return CmdIfShell(c, args)
    case "run-shell", "run":
        return CmdRunShell(c, args)
    case "source-file", "source":
        return CmdSourceFile(c, args)
    case "bind-key", "bind":
        return CmdBindKey(c, args)
    case "unbind-key", "unbind":
        return CmdUnbindKey(c, args)
    case "lock-server", "lock", "lock-session", "locks", "lock-client", "lockc":
        return CmdLock(c, name, args)
    case "detach-client", "detach":
        return CmdDetachClient(c, args)
    case "kill-server":
        c.quit, c.kill_server = true, true
        return true
    case "attach-session", "attach":
        return CmdAttachSession(c, args)
    }
    c.message = fmt.tprintf("unknown command: %s", name)
    return false
}

// The pane a `-t` target names (the active pane without one): `%3` is the pane with that number, `2` the third pane in the list, `+` and `-` (with a count) the
// next and previous, `{next}`, `{previous}`, `{top}`... of tmux are not here. A `session:window.` prefix is ignored (there is one window).
ResolvePane :: proc(w: ^Window, target: string) -> (index: int, ok: bool) {
    text: string = target
    if dot := strings.last_index_byte(text, '.'); dot >= 0 {
        text = text[dot + 1:]
    } else if colon := strings.last_index_byte(text, ':'); colon >= 0 {
        text = text[colon + 1:]
        if len(text) > 0 && text[0] != '%' && text[0] != '+' && text[0] != '-' {
            return w.active, true                        // a window name or number: the one window, its active pane
        }
    }
    switch {
    case text == "" || text == "{active}":
        return w.active, true
    case text[0] == '%':
        id, valid := strconv.parse_int(text[1:])
        for i in 0 ..< w.count {
            if valid && w.panes[i].id == id {
                return i, true
            }
        }
        return 0, false
    case text[0] == '+' || text[0] == '-':
        step: int = 1
        valid: bool = true
        if len(text) > 1 {
            step, valid = strconv.parse_int(text[1:])
        }
        if !valid {
            return 0, false
        }
        if text[0] == '-' {
            step = -step
        }
        return ((w.active + step) % w.count + w.count) % w.count, true
    case text == "{next}":
        return (w.active + 1) % w.count, true
    case text == "{previous}":
        return (w.active + w.count - 1) % w.count, true
    }
    number, valid := strconv.parse_int(text)
    number -= OptionNumber(&w.options, "pane-base-index")
    if valid && number >= 0 && number < w.count {
        return number, true
    }
    return 0, false
}

// "[session:]window[.pane]", "window.pane" or a pane alone, cut into its window and pane parts.
SplitTarget :: proc(target: string) -> (window: string, pane: string, has_window: bool) {
    text: string = target
    if colon := strings.index_byte(text, ':'); colon >= 0 {
        text = text[colon + 1:]
        if dot := strings.last_index_byte(text, '.'); dot >= 0 {
            return text[:dot], text[dot + 1:], true
        }
        return text, "", true
    }
    if dot := strings.last_index_byte(text, '.'); dot >= 0 {
        return text[:dot], text[dot + 1:], true
    }
    return "", text, false
}

// The window part of a window target ("s:2", "2", "+", "s:").
WindowPart :: proc(target: string) -> string {
    if colon := strings.index_byte(target, ':'); colon >= 0 {
        return target[colon + 1:]
    }
    return target
}

// The session part of a target (`name:window.pane`) makes that session the one the command works on.
@(private)
ApplySession :: proc(c: ^CommandContext, target: string) -> bool {
    colon: int = strings.index_byte(target, ':')
    if colon <= 0 || c.session == nil {
        return true
    }
    s, ok := ServerResolve(c.session.server, target[:colon])
    if !ok {
        c.message = fmt.tprintf("can't find session: %s", target[:colon])
        return false
    }
    c.session, c.window = s, s.current
    return true
}

// The session a session target names: nothing is the current one.
@(private)
TargetSession :: proc(c: ^CommandContext, text: string) -> (s: ^Session, ok: bool) {
    if c.session == nil {
        c.message = "no session"
        return nil, false
    }
    if text == "" {
        return c.session, true
    }
    s, ok = ServerResolve(c.session.server, text)
    if !ok {
        c.message = fmt.tprintf("can't find session: %s", text)
    }
    return
}

@(private)
TargetPane :: proc(c: ^CommandContext, a: ^Arguments) -> (index: int, ok: bool) {
    pane_text: string = a.value['t']
    if !ApplySession(c, a.value['t']) {
        return 0, false
    }
    if c.session != nil {
        window_text: string
        has_window: bool
        window_text, pane_text, has_window = SplitTarget(a.value['t'])
        if has_window {
            window: ^Window
            window, ok = SessionResolve(c.session, window_text)
            if !ok {
                c.message = fmt.tprintf("can't find window: %s", window_text)
                return
            }
            c.window = window
        } else if len(pane_text) > 1 && pane_text[0] == '%' {
            // a pane number is looked for in every session, the caller's own first: a linked window is in several
            id, valid := strconv.parse_int(pane_text[1:])
            server: ^Server = c.session.server
            own: ^Session = c.session
            search: for k in -1 ..< server.count {
                s: ^Session = own if k < 0 else server.sessions[k]
                for w in s.windows[:s.count] {
                    for p in w.panes[:w.count] {
                        if valid && p.id == id {
                            c.session, c.window = s, w
                            break search
                        }
                    }
                }
            }
        }
    }
    index, ok = ResolvePane(c.window, pane_text)
    // a name alone that is no pane is a window of the session, else a session (`send-keys -t work`)
    if !ok && c.session != nil && pane_text == a.value['t'] && len(pane_text) > 0 && pane_text[0] != '%' {
        if window, found := SessionResolve(c.session, pane_text); found {
            c.window = window
            return window.active, true
        }
        if s, found := ServerResolve(c.session.server, pane_text); found {
            c.session, c.window = s, s.current
            return s.current.active, true
        }
    }
    if !ok {
        c.message = fmt.tprintf("can't find pane: %s", a.value['t'])
    }
    return
}

@(private)
CmdSplitWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bdfhvZc:e:l:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window                                // after the target: a pane of another window or session moves it
    kind: LayoutKind = .LEFT_RIGHT if a.present['h'] else .TOP_BOTTOM
    size: int = -1
    if a.present['l'] {
        of: int
        switch {
        case a.present['f']:
            of = w.layout.sx if kind == .LEFT_RIGHT else w.layout.sy
        case:
            r: tui.Rect = WindowRect(w, w.panes[index])
            of = r.width if kind == .LEFT_RIGHT else r.height
        }
        size, ok = ParseSize(a.value['l'], of)
        if !ok {
            c.message = fmt.tprintf("size %s: not a size", a.value['l'])
            return false
        }
    }
    // as tmux does it: the size above is of what is shown, the split is of the layout, and a split that fails leaves the window unzoomed
    WindowUnzoom(w)
    failed_to_start: bool
    if !WindowSplitWith(w, index, kind, size, a.present['b'], a.present['f'], !a.present['d'], PaneStartFor(c, &a, c.session, w), &failed_to_start) {
        c.message = "cannot start the program" if failed_to_start else "no space for a new pane"
        return false
    }
    if a.present['Z'] {
        WindowZoom(w)
    }
    return true
}

@(private)
CmdKillPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("at:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window
    if a.present['a'] {
        // in the order of the pane list, as tmux does: which pane ends up active depends on it
        keep: int = w.panes[index].id
        i: int
        for i < w.count {
            if w.panes[i].id != keep {
                WindowClosePane(w, i)
            } else {
                i += 1
            }
        }
        return true
    }
    if w.count == 1 && c.session != nil {
        // the last pane of a window takes the window with it (the session ends with its last window)
        WindowKill(c, w)
        return true
    }
    if !WindowClosePane(w, index) {
        c.quit = true                                    // the last pane: the window ends
    }
    return true
}

@(private)
CmdSelectPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("DLMRUZgmt:P:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window
    // `-P style` gives the pane colours of its own, `-g` says what it has (tmux's old form of `set -p window-style`)
    if style, has := a.value['P'], a.present['P']; has || a.present['g'] {
        options: ^Options = PaneOptions(w, w.panes[index])
        if has {
            if reason, ok = OptionSet(options, "window-style", style); !ok {
                c.message = reason
                return false
            }
            OptionSet(options, "window-active-style", style)
        }
        if a.present['g'] {
            c.message = strings.clone(OptionText(options, "window-style"), context.temp_allocator)
        }
        return true
    }
    // `-m` marks the pane (or takes the mark off it), `-M` takes off whatever mark there is
    if a.present['m'] || a.present['M'] {
        sv: ^Server = c.session.server
        id: int = w.panes[index].id
        sv.marked = 0 if a.present['M'] || sv.marked == id + 1 else id + 1
        return true
    }
    // the direction is looked for from the target pane; with no neighbour nothing is selected (not even the target)
    found: int = index
    switch {
    case a.present['L']:
        found = WindowPaneFind(w, index, -1, 0)
    case a.present['R']:
        found = WindowPaneFind(w, index, 1, 0)
    case a.present['U']:
        found = WindowPaneFind(w, index, 0, -1)
    case a.present['D']:
        found = WindowPaneFind(w, index, 0, 1)
    }
    if found >= 0 && found != w.active {
        zoomed: bool = w.zoomed
        WindowSetActive(w, found)
        if zoomed && a.present['Z'] {
            WindowZoom(w)
        }
    }
    return true
}

@(private)
CmdResizePane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("DLRUZt:x:y:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window
    pane: ^Pane = w.panes[index]
    if a.present['Z'] {
        if w.zoomed {
            WindowUnzoom(w)
        } else if w.count > 1 {
            WindowSetActive(w, index)
            WindowZoom(w)
        }
        return true
    }
    WindowUnzoom(w)
    if a.present['x'] || a.present['y'] {
        if a.present['x'] {
            size, valid := ParseSize(a.value['x'], w.layout.sx)
            if !valid || size < 1 {
                c.message = fmt.tprintf("width %s: not a size", a.value['x'])
                return false
            }
            LayoutResizePaneTo(&w.layout, pane.id, .LEFT_RIGHT, size)
        }
        if a.present['y'] {
            size, valid := ParseSize(a.value['y'], w.layout.sy)
            if !valid || size < 1 {
                c.message = fmt.tprintf("height %s: not a size", a.value['y'])
                return false
            }
            LayoutResizePaneTo(&w.layout, pane.id, .TOP_BOTTOM, size)
        }
        WindowFit(w)
        return true
    }
    adjust: int = 1
    if len(a.positional) > 0 {
        valid: bool
        adjust, valid = strconv.parse_int(a.positional[0])
        if !valid || adjust < 1 {
            c.message = fmt.tprintf("adjustment %s: not a number", a.positional[0])
            return false
        }
    }
    switch {
    case a.present['L']:
        LayoutResizePane(&w.layout, pane.id, .LEFT_RIGHT, -adjust, true)
    case a.present['R']:
        LayoutResizePane(&w.layout, pane.id, .LEFT_RIGHT, adjust, true)
    case a.present['U']:
        LayoutResizePane(&w.layout, pane.id, .TOP_BOTTOM, -adjust, true)
    case a.present['D']:
        LayoutResizePane(&w.layout, pane.id, .TOP_BOTTOM, adjust, true)
    }
    WindowFit(w)
    return true
}

// The window `-t` names (the current one without it), for the commands that act on a window.
@(private)
TargetWindow :: proc(c: ^CommandContext, a: ^Arguments) -> (window: ^Window, ok: bool) {
    if c.session == nil {
        c.message = "no session"
        return nil, false
    }
    if !ApplySession(c, a.value['t']) {
        return nil, false
    }
    window, ok = SessionResolve(c.session, WindowPart(a.value['t']))
    // a name alone that is no window is a session
    if !ok && !strings.contains_rune(a.value['t'], ':') {
        if s, found := ServerResolve(c.session.server, a.value['t']); found {
            c.session, c.window = s, s.current
            return s.current, true
        }
    }
    if !ok {
        c.message = fmt.tprintf("can't find window: %s", WindowPart(a.value['t']))
    }
    return
}

@(private)
CmdNewWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("abc:de:kn:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    if !ApplySession(c, a.value['t']) {
        return false
    }
    s: ^Session = c.session
    // the target is a window number (it need not exist) or a window; "s:" and nothing mean the first free number
    index: int = -1
    target: ^Window = s.current
    if text := WindowPart(a.value['t']); text != "" {
        if number, is_number := strconv.parse_int(text); is_number {
            index, target = number, SessionFind(s, number)
        } else if found, valid := SessionResolve(s, text); valid {
            index, target = WindowNumber(s, found), found
        } else {
            c.message = fmt.tprintf("can't find window: %s", text)
            return false
        }
    }
    if a.present['a'] || a.present['b'] {
        // a number that is no window has nothing to move aside: the window is made there
        if target != nil {
            if moved := SessionShuffleUp(s, target, a.present['b']); moved >= 0 {
                index = moved
            }
        }
    }
    start: PaneStart = PaneStartFor(c, &a, s, s.current)
    if a.present['k'] && index >= 0 {
        // the only window of the session may go: the new one takes its place
        if existing := SessionFind(s, index); existing != nil {
            SessionKillWindow(s, existing, false, false)       // the group gets the new one in its place
        }
    }
    window: ^Window
    window, reason = SessionNewWindow(s, index, a.value['n'], nil, !a.present['d'] || s.count == 0, start)
    if window == nil {
        GroupSync(s)
        if s.count == 0 {
            SessionEmptied(c, s)
        }
        c.message = fmt.tprintf("create window failed: %s", reason)
        return false
    }
    return true
}

@(private)
CmdSelectWindow :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("lnpTat:", args)
    if !ok {
        c.message = reason
        return false
    }
    next: bool = a.present['n'] || name == "next-window" || name == "next"
    previous: bool = a.present['p'] || name == "previous-window" || name == "prev"
    last: bool = a.present['l'] || name == "last-window" || name == "last"
    window: ^Window
    if name == "next-window" || name == "next" || name == "previous-window" || name == "prev" || name == "last-window" || name == "last" {
        c.session, ok = TargetSession(c, a.value['t'])      // these take a session as -t
        if !ok {
            return false
        }
    } else {
        window, ok = TargetWindow(c, &a)
        if !ok {
            return false
        }
    }
    s: ^Session = c.session
    switch {
    case next:
        if SessionNext(s, a.present['a']) != 0 {
            c.message = "no next window"
            return false
        }
    case previous:
        if SessionPrevious(s, a.present['a']) != 0 {
            c.message = "no previous window"
            return false
        }
    case last:
        if SessionLast(s) != 0 {
            c.message = "no last window"
            return false
        }
    case a.present['T'] && window == s.current:
        if SessionLast(s) != 0 {
            c.message = "no last window"
            return false
        }
    case:
        SessionSetCurrent(s, window)
    }
    c.window = s.current
    return true
}

@(private)
CmdKillWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("at:", args)
    if !ok {
        c.message = reason
        return false
    }
    window: ^Window
    window, ok = TargetWindow(c, &a)
    if !ok {
        return false
    }
    s: ^Session = c.session
    if a.present['a'] {
        // in the order of the numbers, as tmux does: which window is current at the end depends on it
        i: int
        for i < s.count {
            if s.windows[i] != window {
                WindowKill(c, s.windows[i], false)
            } else {
                i += 1
            }
        }
        for other in s.server.sessions[:s.server.count] {
            if OptionNumber(&other.options, "renumber-windows") != 0 {
                SessionRenumber(other)
            }
        }
        c.window = s.current
        return true
    }
    WindowKill(c, window)
    return true
}

// Gives a window a size (and keeps it: the size is fixed, a layout that came from elsewhere is brought back to it).
@(private)
CmdResizeWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("aADLRt:Ux:y:", args)
    if !ok {
        c.message = reason
        return false
    }
    window: ^Window = c.window
    if c.session != nil {
        window, ok = TargetWindow(c, &a)
        if !ok {
            return false
        }
    }
    columns, rows: int = window.layout.sx, window.layout.sy
    if a.present['x'] {
        columns, ok = ParseSize(a.value['x'], columns)
        if !ok || columns < 1 {
            c.message = fmt.tprintf("width %s: not a size", a.value['x'])
            return false
        }
    }
    if a.present['y'] {
        rows, ok = ParseSize(a.value['y'], rows)
        if !ok || rows < 1 {
            c.message = fmt.tprintf("height %s: not a size", a.value['y'])
            return false
        }
    }
    // by that many cells (one without a number)
    adjust: int = 1
    if len(a.positional) > 0 {
        adjust, ok = strconv.parse_int(a.positional[0])
        if !ok || adjust < 1 {
            c.message = fmt.tprintf("adjustment %s: not a number", a.positional[0])
            return false
        }
    }
    columns += adjust if a.present['R'] else -adjust if a.present['L'] else 0
    rows += adjust if a.present['D'] else -adjust if a.present['U'] else 0
    // the largest or the smallest of the clients
    if (a.present['A'] || a.present['a']) && c.session != nil && c.session.server != nil {
        if x, y, found := ClientsSize(c.session.server, c.session, window, .LARGEST if a.present['A'] else .SMALLEST, false); found {
            columns, rows = x, y
        }
    }
    OptionSet(&window.options, "window-size", "manual")
    WindowResize(window, max(columns, 1), max(rows, 1))
    return true
}

@(private)
CmdRenameWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:", args)
    if !ok || len(a.positional) != 1 {
        c.message = reason if !ok else "rename-window: usage: rename-window [-t target] new-name"
        return false
    }
    window: ^Window
    window, ok = TargetWindow(c, &a)
    if !ok {
        return false
    }
    WindowRename(window, a.positional[0])
    return true
}

// The window options that a pane may have of its own (tmux's `OPTIONS_TABLE_PANE`); user options too.
@(private)
PANE_OPTIONS := [?]string{"allow-passthrough", "allow-rename", "allow-set-title", "alternate-screen", "copy-mode-position-format", "cursor-colour", "cursor-style",
    "pane-border-format", "pane-colours", "pane-scrollbars-style", "remain-on-exit", "remain-on-exit-format", "scroll-on-clear", "synchronize-panes",
    "window-active-style", "window-style"}

// The set of options a command works on: `-g` the session's (the global one), else the window's for a window option and the session's for the rest.
@(private)
OptionsFor :: proc(c: ^CommandContext, a: ^Arguments, name: string, window_command: bool) -> (set: ^Options, ok: bool) {
    // a server option (or `-s`) has one place, with or without `-g` and before there is a session
    base: string = name[:strings.index_byte(name, '[')] if strings.contains_rune(name, '[') else name
    index: int = OptionFind(base)
    server: ^Server = c.server if c.server != nil else (c.session.server if c.session != nil else nil)
    if server != nil && ((index >= 0 && OPTION_TABLE[index].scope == .SERVER) || a.present['s']) {
        return &server.global, true
    }
    if a.present['g'] && c.session == nil && c.server != nil {
        return &c.server.global, true                    // the configuration of a server that has no session yet
    }
    if c.session == nil {
        c.message = "no session"
        return nil, false
    }
    if a.present['g'] {
        return c.session.global, true
    }
    if a.present['p'] && (name == "" || strings.has_prefix(name, "@") || slice.contains(PANE_OPTIONS[:], base)) {
        pane: int
        pane, ok = TargetPane(c, a)
        if !ok {
            return nil, false
        }
        return PaneOptions(c.window, c.window.panes[pane]), true
    }
    if window_command || (index >= 0 && (OPTION_TABLE[index].scope == .WINDOW || (OptionIsHook(index) && OPTION_TABLE[index].scope == .PANE))) {
        window: ^Window
        window, ok = TargetWindow(c, a)
        if !ok {
            return nil, false
        }
        return &window.options, true
    }
    return &c.session.options, true
}

// `default-size` (`<columns>x<rows>`): the size of a session no client looks at; 80x24 when it is not that.
@(private)
DefaultSize :: proc(options: ^Options) -> (columns: int, rows: int) {
    text: string = OptionText(options, "default-size")
    if cut := strings.index_byte(text, 'x'); cut > 0 {
        wide, wide_ok := strconv.parse_int(text[:cut])
        high, high_ok := strconv.parse_int(text[cut + 1:])
        if wide_ok && high_ok && wide > 0 && wide <= 1000 && high > 0 && high <= 1000 {
            return wide, high
        }
    }
    return 80, 24
}

@(private)
CmdSetOption :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("aFgopqsuUwt:", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) < 1 || len(a.positional) > 2 {
        c.message = "usage: set-option [-aFgopqsuUw] [-t target] option [value]"
        return false
    }
    option: string = a.positional[0]
    set: ^Options
    set, ok = OptionsFor(c, &a, option, name == "set-window-option" || name == "setw" || a.present['w'])
    if !ok {
        return false
    }
    base: string = option[:strings.index_byte(option, '[')] if strings.contains_rune(option, '[') else option
    if !strings.has_prefix(base, "@") && OptionFind(base) < 0 {
        if a.present['q'] {
            return true
        }
        c.message = fmt.tprintf("invalid option: %s", base)
        return false
    }
    if a.present['u'] || a.present['U'] {
        if base == option {
            OptionUnset(set, base)
        } else if OptionIsSet(set, base) {
            OptionSet(set, option, "")                   // one item of an array
        }
        // `-U`: a window option goes from the panes of the window too
        if a.present['U'] && !a.present['g'] && slice.contains(PANE_OPTIONS[:], base) && c.window != nil {
            for pane in c.window.panes[:c.window.count] {
                OptionUnset(PaneOptions(c.window, pane), base)
            }
        }
        OptionChanged(c, base)
        return true
    }
    if a.present['o'] && OptionIsSet(set, base) {
        c.message = fmt.tprintf("already set: %s", base)
        return false
    }
    has_value: bool = len(a.positional) == 2
    if !has_value && OPTION_KIND_NEEDS_VALUE(base) {
        c.message = fmt.tprintf("empty value: %s", base)
        return false
    }
    value: string = a.positional[1] if has_value else ""
    if has_value && a.present['F'] {
        value = strings.clone(FormatExpand({session = c.session, window = c.window, pane = -1}, value), context.temp_allocator)
    }
    index: int = OptionFind(base)
    if index >= 0 && OptionIsHook(index) {
        if reason, ok = CheckCommands(c, value); !ok {
            c.message = reason
            return false
        }
    }
    reason, ok = OptionSet(set, option, value, a.present['a'], has_value)
    if ok {
        OptionChanged(c, base)
    }
    if !ok {
        c.message = reason
    } else if index >= 0 && OptionIsHook(index) {
        if sv: ^Server = HookServer(c); sv != nil && !sv.hooks.used {
            sv.hooks.used = true
            HooksBaseline(sv)
        }
    }
    return ok
}

// What an option changes besides what is drawn next.
@(private)
OptionChanged :: proc(c: ^CommandContext, name: string) {
    sv: ^Server = HookServer(c)
    if sv == nil || (name != "pane-border-status" && name != "automatic-rename") {
        return
    }
    for s in sv.sessions[:sv.count] {
        for w in s.windows[:s.count] {
            if name == "automatic-rename" {
                WindowNameSync(w)
            } else {
                WindowFit(w)
            }
        }
    }
}

// A flag (and an on/off choice) may come without a value, everything else needs one.
@(private)
OPTION_KIND_NEEDS_VALUE :: proc(name: string) -> bool {
    index: int = OptionFind(name)
    if index < 0 {
        return true                                      // a user option
    }
    info: OptionInfo = OPTION_TABLE[index]
    return !(info.kind == .FLAG || (info.kind == .CHOICE && len(info.choices) == 2))
}

@(private)
CmdShowOptions :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("AgHpqsvwt:", args)
    if !ok {
        c.message = reason
        return false
    }
    option: string = a.positional[0] if len(a.positional) > 0 else ""
    set: ^Options
    set, ok = OptionsFor(c, &a, option, name == "show-window-options" || name == "showw" || a.present['w'])
    if !ok {
        return false
    }
    if option == "" {
        lines: strings.Builder = strings.builder_make(context.temp_allocator)
        for info, index in OPTION_TABLE {
            if set.values[index].set && (!OptionIsHook(index) || a.present['H']) {
                text, _ := OptionShow(set, info.name)
                fmt.sbprintfln(&lines, "%s %s", info.name, text)
            }
        }
        c.message = strings.trim_right(strings.to_string(lines), "\n")
        return true
    }
    if index: int = OptionFind(option); index >= 0 && OptionIsHook(index) {
        lines: strings.Builder = strings.builder_make(context.temp_allocator)
        HookLines(&lines, set, index, a.present['g'])
        c.message = strings.trim_right(strings.to_string(lines), "\n")
        return true
    }
    text: string
    text, ok = OptionShow(set, option)
    if !ok {
        if a.present['q'] {
            return true
        }
        c.message = fmt.tprintf("invalid option: %s", option)
        return false
    }
    if !a.present['v'] {
        // text with spaces or shell characters is shown quoted, as tmux does (`status-left "[#{session_name}] "`)
        if info := OptionFind(option); strings.has_prefix(option, "@") || (info >= 0 && (OPTION_TABLE[info].kind == .STRING)) {
            if text == "" || strings.contains_any(text, " \"\\$'") {
                escaped: strings.Builder = strings.builder_make(context.temp_allocator)
                for r in text {
                    if r == '"' || r == '\\' || r == '$' {
                        strings.write_byte(&escaped, '\\')
                    }
                    strings.write_rune(&escaped, r)
                }
                text = fmt.tprintf("\"%s\"", strings.to_string(escaped))
            }
        }
        text = fmt.tprintf("%s %s", option, text)
    }
    c.message = text
    return true
}

// What a hook runs has to read as commands.
@(private)
CheckCommands :: proc(c: ^CommandContext, text: string) -> (reason: string, ok: bool) {
    words: [COMMAND_WORDS_MAX]string
    bytes: [COMMAND_BYTES_MAX]byte
    commands: [COMMANDS_MAX]CommandRange
    count: int
    count, _, reason, ok = CommandSplit(text, words[:], bytes[:], commands[:], c)
    if !ok {
        return
    }
    for range in commands[:count] {
        if !CommandKnown(words[range.first]) {
            return fmt.tprintf("unknown command: %s", words[range.first]), false
        }
    }
    return "", true
}

// `set-hook` is `set-option` for the hooks; `-R` runs one now.
@(private)
CmdSetHook :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("agpRt:uw", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) < 1 || len(a.positional) > 2 {
        c.message = "usage: set-hook [-agpRuw] [-t target] hook [command]"
        return false
    }
    if !a.present['R'] {
        return CmdSetOption(c, "set-hook", args)
    }
    sv: ^Server = HookServer(c)
    if sv == nil || c.in_hook {
        return true
    }
    window: ^Window = c.window
    if a.present['t'] {
        window, ok = TargetWindow(c, &a)
        if !ok {
            return false
        }
    }
    HookRun(c, sv, {name = a.positional[0], session_id = c.session.id if c.session != nil else -1, window_id = window.id if window != nil else -1, pane_id = -1})
    return true
}

// The lines `show-hooks` prints for one hook of a set: `name[i] command`, or the name alone for one without commands (only listed with `-g`).
@(private)
HookLines :: proc(out: ^strings.Builder, set: ^Options, index: int, all: bool) {
    name: string = OPTION_TABLE[index].name
    shown: bool
    if set.values[index].set {
        text: string = set.values[index].text
        i: int
        for line in strings.split_lines_iterator(&text) {
            if line != "" {
                fmt.sbprintfln(out, "%s[%d] %s", name, i, line)
                shown = true
            }
            i += 1
        }
    }
    if !shown && (all || set.values[index].set) {
        fmt.sbprintfln(out, "%s", name)
    }
}

@(private)
CmdShowHooks :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("gpwt:", args)
    if !ok {
        c.message = reason
        return false
    }
    option: string = a.positional[0] if len(a.positional) > 0 else ""
    if strings.has_prefix(option, "@") {
        return CmdShowOptions(c, "show-options", args)
    }
    index: int = OptionFind(option)
    if option != "" && (index < 0 || !OptionIsHook(index)) {
        c.message = fmt.tprintf("invalid option: %s", option)
        return false
    }
    window: bool = a.present['w'] || a.present['p']
    set: ^Options
    set, ok = OptionsFor(c, &a, option, window)
    if !ok {
        return false
    }
    lines: strings.Builder = strings.builder_make(context.temp_allocator)
    if option != "" {
        HookLines(&lines, set, index, a.present['g'])
    } else {
        for i in OPTION_HOOKS_FIRST ..< len(OPTION_TABLE) {
            if (OPTION_TABLE[i].scope != .SESSION) == window {
                HookLines(&lines, set, i, a.present['g'])
            }
        }
    }
    c.message = strings.trim_right(strings.to_string(lines), "\n")
    return true
}

// Runs a configuration file as tmux does: the whole text is read first (`%if`, variables and assignments take effect then; text that cannot be read runs
// nothing), then the commands run. A command that fails drops the rest of its line, the others run. The lines that fail are counted and their messages
// ("line 3: unknown command: x") are written to `errors`.
CommandRunConfig :: proc(c: ^CommandContext, text: string, errors: ^strings.Builder) -> int {
    Line :: struct {
        words: []string,
        number: int,
    }
    list: [dynamic]Line = make([dynamic]Line, context.temp_allocator)
    p: Parser
    ParserInit(&p, text, c)
    words: [COMMAND_WORDS_MAX]string
    bytes: [COMMAND_BYTES_MAX]byte
    for {
        count, number, _ := ParserNext(&p, words[:], bytes[:])
        if p.reason != "" {
            fmt.sbprintfln(errors, "line %d: %s", p.start_line, p.reason)
            return 1
        }
        if count == 0 {
            break
        }
        kept: []string = make([]string, count, context.temp_allocator)
        for word, i in words[:count] {
            kept[i] = strings.clone(word, context.temp_allocator)
        }
        append(&list, Line{kept, number})
    }
    failed: int
    dropped: int                                         // the line whose rest does not run
    more: bool = c.more
    defer c.more = more
    c.more = true                                        // a file is done in order: its programs are waited for
    HooksEnter(c)
    defer HooksLeave(c)
    for line in list {
        if line.number != dropped && !CommandRun(c, line.words) {
            failed += 1
            dropped = line.number
            fmt.sbprintfln(errors, "line %d: %s", line.number, c.message)
        }
    }
    return failed
}

// Makes the bindings tmux starts with (`DEFAULT_BINDINGS`). False when one failed (`message` says which).
CommandRunDefaults :: proc(c: ^CommandContext) -> bool {
    errors: strings.Builder = strings.builder_make(context.temp_allocator)
    if CommandRunConfig(c, DEFAULT_BINDINGS, &errors) == 0 {
        return true
    }
    c.message = strings.to_string(errors)
    return false
}

@(private)
CmdSourceFile :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("Fnqv", args)
    if !ok || len(a.positional) < 1 {
        c.message = reason if !ok else "usage: source-file [-Fnqv] path ..."
        return false
    }
    errors: strings.Builder = strings.builder_make(context.temp_allocator)
    failed: int
    for path in a.positional {
        file: string = path
        if strings.has_prefix(file, "~/") {
            home: string = os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
            file = strings.concatenate({home, file[1:]}, context.temp_allocator)
        }
        data, error := os.read_entire_file(CommandPath(c, nil, file), context.temp_allocator)
        if error != nil {
            if !a.present['q'] {
                fmt.sbprintfln(&errors, "%s: no such file", path)
                failed += 1
            }
            continue
        }
        if a.present['n'] {
            continue                                     // only checked that it can be read
        }
        failed += CommandRunConfig(c, string(data), &errors)
    }
    if failed > 0 {
        c.message = strings.trim_right(strings.to_string(errors), "\n")
        return false
    }
    return true
}

DISPLAY_DEFAULT :: "[#{session_name}] #{window_index}:#{window_name}, current pane #{pane_index} - (%H:%M %d-%b-%y)"
LIST_WINDOWS_DEFAULT :: "#{window_index}: #{window_name}#{window_raw_flags} (#{window_panes} panes) [#{window_width}x#{window_height}] [layout #{window_layout}] #{window_id}#{?window_active, (active),}"
LIST_WINDOWS_ALL :: "#{session_name}:#{window_index}: #{window_name}#{window_raw_flags} (#{window_panes} panes) [#{window_width}x#{window_height}] "
LIST_PANES_SESSION :: "#{window_index}." + LIST_PANES_DEFAULT
LIST_PANES_ALL :: "#{session_name}:#{window_index}." + LIST_PANES_DEFAULT
LIST_PANES_DEFAULT :: "#{pane_index}: [#{pane_width}x#{pane_height}] [history #{history_size}/#{history_limit}, #{history_bytes} bytes] #{pane_id}#{?pane_active, (active),}#{?pane_dead, (dead),}"

// The text a command prints goes to `c.message` (lines are joined with \n).
// Makes a session the one the client looks at (the one before it is `last_session`).
@(private)
SwitchTo :: proc(c: ^CommandContext, s: ^Session) {
    if c.attached && !c.outside && c.home != s {
        HookPush(s.server, {name = "client-session-changed", session_id = s.id, window_id = -1, pane_id = -1, session_name = s.name})
    }
    if s != c.home {
        c.last_session = c.home
    }
    c.home = s
    s.server.activity += 1
    s.activity = s.server.activity
}

@(private)
CmdNewSession :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("Ac:dDEPn:F:f:e:Xs:t:x:y:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil && c.server == nil {
        c.message = "no server"
        return false
    }
    server: ^Server = c.server if c.session == nil else c.session.server
    name: string
    if a.present['s'] {
        name, ok = ServerCheckName(FormatExpand({nil, nil, -1}, a.value['s']))        // tmux expands it without a session
        if !ok {
            c.message = fmt.tprintf("invalid session: %s", a.value['s'])
            return false
        }
    }
    if a.present['A'] && name != "" {
        if existing := ServerFindName(server, name); existing != nil {
            SessionRefresh(c, &a, existing)
            if !a.present['d'] {
                SwitchTo(c, existing)
            }
            return true
        }
    }
    if name != "" && ServerFindName(server, name) != nil {
        c.message = fmt.tprintf("duplicate session: %s", name)
        return false
    }
    // `-t`: a session to share the windows of (or the name of its group), else the name of a new group
    group: ^SessionGroup
    groupwith, join: ^Session
    prefix: string
    if a.present['t'] {
        if len(a.positional) > 0 || a.present['n'] {
            c.message = "command or window name given with target"
            return false
        }
        text: string = a.value['t']
        if colon := strings.index_byte(text, ':'); colon >= 0 {
            text = text[:colon]
        }
        groupwith, _ = ServerResolve(server, text)
        group = groupwith.group if groupwith != nil else GroupFind(server, a.value['t'])
        switch {
        case group != nil:
            prefix = group.name
        case groupwith != nil:
            prefix = groupwith.name
            group = GroupFind(server, prefix)            // a group that got this name earlier
        case:
            prefix, ok = ServerCheckName(a.value['t'])
            if !ok {
                c.message = fmt.tprintf("invalid session group: %s", a.value['t'])
                return false
            }
        }
        join = group.members[0] if group != nil else groupwith
    }
    columns, rows: int = DefaultSize(&server.global)
    if !a.present['d'] {
        // a client looks at it: the size of its terminal, less the status line
        if c.columns > 0 {
            columns, rows = c.columns, max(c.rows - 1, 1)
        } else if c.session != nil {
            columns, rows = c.session.columns, c.session.rows
        }
    }
    if a.present['x'] {
        columns, ok = ParseSize(a.value['x'], columns)
        if !ok || columns < 1 {
            c.message = fmt.tprintf("width %s: not a size", a.value['x'])
            return false
        }
    }
    if a.present['y'] {
        rows, ok = ParseSize(a.value['y'], rows)
        if !ok || rows < 1 {
            c.message = fmt.tprintf("height %s: not a size", a.value['y'])
            return false
        }
    }
    setup: SessionSetup = {environment = {allocator = server.allocator}}
    if !a.present['E'] && len(c.environ) > 0 {
        EnvironmentUpdate(&setup.environment, OptionText(&server.global, "update-environment"), c.environ)
    }
    for entry in a.variables[:a.variable_count] {
        EnvironmentPut(&setup.environment, entry)
    }
    setup.folder = CommandPath(c, nil, FormatExpand({nil, nil, -1}, a.value['c']) if a.present['c'] else "")
    setup.start = SpawnStart(c, server, nil, &setup.environment, setup.folder, nil)
    StartCommand(&setup.start, a.positional)
    setup.prefix, setup.join = prefix, join
    s: ^Session
    s, reason = ServerNewSession(server, name, columns, rows, c.session.command if c.session != nil else server.command, c.session.history_lines if c.session != nil else server.history_lines, a.value['n'], setup)
    if s == nil {
        c.message = fmt.tprintf("create session failed: %s", reason)
        return false
    }
    if a.present['t'] {
        if group == nil {
            group = GroupNew(server, prefix)
        }
        if groupwith != nil {
            GroupAdd(group, groupwith)
        }
        GroupAdd(group, s)
    }
    if !a.present['d'] {
        SwitchTo(c, s)
    }
    if a.present['P'] {
        c.message = FormatExpand({s, s.current, -1}, a.value['F'] if a.present['F'] else "#{session_name}:")
    }
    return true
}

// The client lost its session: what `detach-on-destroy` says (on: the client ends, off and no-detached: the session used last, previous and next: by name).
@(private)
AfterKill :: proc(c: ^CommandContext, killed: ^Session, server: ^Server) {
    if c.home != killed {
        if c.last_session == killed {
            c.last_session = nil
        }
        return
    }
    mode: int = OptionNumber(&killed.options, "detach-on-destroy")
    other: ^Session
    switch mode {
    case 0, 2:
        other = ServerNewest(server, killed)
    case 3:
        other = ServerNext(server, killed, -1)
    case 4:
        other = ServerNext(server, killed, 1)
    }
    c.last_session = nil
    if other == nil {
        c.quit = true
        c.home = nil
        return
    }
    c.home = other
}

@(private)
CmdKillSession :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("aCt:", args)
    if !ok {
        c.message = reason
        return false
    }
    target: ^Session
    target, ok = TargetSession(c, a.value['t'])
    if !ok {
        return false
    }
    server: ^Server = target.server
    if a.present['C'] {
        for w in target.windows[:target.count] {
            w.alerts = {}
        }
        return true
    }
    if a.present['a'] {
        i: int
        for i < server.count {
            if server.sessions[i] != target {
                victim: ^Session = server.sessions[i]
                AfterKill(c, victim, server)
                ServerKillSession(server, victim)
            } else {
                i += 1
            }
        }
    } else {
        AfterKill(c, target, server)
        ServerKillSession(server, target)
    }
    if c.home != nil {
        c.session, c.window = c.home, c.home.current
    } else {
        c.session, c.window = nil, nil
    }
    return true
}

@(private)
CmdListSessions :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("F:f:O:r", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil && c.server == nil {
        c.message = "no server"
        return false
    }
    template: string = a.value['F'] if a.present['F'] else "#{session_name}: #{session_windows} windows#{?session_grouped, (group ,}#{session_group}#{?session_grouped,),}#{?session_attached, (attached),}"
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    server: ^Server = c.server if c.session == nil else c.session.server
    for i in 0 ..< server.count {
        s: ^Session = server.sessions[i]
        ListRow(&out, {s, s.current, -1}, template, a.value['f'])
    }
    c.message = strings.to_string(out)
    return true
}

@(private)
CmdRenameSession :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:", args)
    if !ok || len(a.positional) != 1 {
        c.message = reason if !ok else "usage: rename-session [-t target-session] new-name"
        return false
    }
    target: ^Session
    target, ok = TargetSession(c, a.value['t'])
    if !ok {
        return false
    }
    name: string
    name, ok = ServerCheckName(FormatExpand({target, target.current, -1}, a.positional[0]))
    if !ok {
        c.message = fmt.tprintf("invalid session: %s", a.positional[0])
        return false
    }
    reason = ServerRename(target.server, target, name)
    if reason != "" {
        c.message = fmt.tprintf("%s: %s", reason, name)
        return false
    }
    return true
}

@(private)
CmdHasSession :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:", args)
    if !ok {
        c.message = reason
        return false
    }
    _, ok = TargetSession(c, a.value['t'])
    return ok
}

@(private)
CmdSwitchClient :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("c:EZlnprt:T:O:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.home == nil {
        c.message = "no client"
        return false
    }
    if c.read_only && a.present['c'] && a.value['c'] != fmt.tprintf("client-%d", c.slot) {
        c.message = "client is read-only"            // it switches no other client
        return false
    }
    if a.present['T'] {                                  // the table of the next key, nothing else
        if _, known := KeyTableFind(c.bindings, a.value['T']); !known {
            c.message = fmt.tprintf("table %s doesn't exist", a.value['T'])
            return false
        }
        KeyTableSet(c, a.value['T'])
        return true
    }
    target: ^Session
    switch {
    case a.present['l']:
        if c.last_session == nil {
            c.message = "can't find last session"
            return false
        }
        target = c.last_session
    case a.present['n']:
        target = ServerNext(c.home.server, c.home, 1)
    case a.present['p']:
        target = ServerNext(c.home.server, c.home, -1)
    case:
        target, ok = TargetSession(c, a.value['t'])
        if !ok {
            return false
        }
    }
    if target == nil {
        c.message = "no other session"
        return false
    }
    if a.present['r'] {
        // `-r` toggles; a guest that is read-only stays so (only the server's user may make a read-only client writable)
        if c.read_only && c.guest {
            c.message = "client is read-only"
            return false
        }
        c.read_only = !c.read_only
    }
    a.present['c'] = false                               // here `-c` names a client, not a folder
    SessionRefresh(c, &a, target)
    SwitchTo(c, target)
    return true
}

// `attach-session -t name`: the client looks at that session (the one used last without `-t`).
@(private)
CmdAttachSession :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("c:dEf:rt:x", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.read_only && (a.present['d'] || a.present['x'] || a.present['c']) {
        c.message = "client is read-only"                // it detaches nobody and changes no session
        return false
    }
    target: ^Session
    target, ok = TargetSession(c, a.value['t'])
    if !ok {
        return false
    }
    if a.present['r'] {
        if c.read_only && c.guest {
            c.message = "client is read-only"
            return false
        }
        c.read_only = true
    }
    SessionRefresh(c, &a, target)
    SwitchTo(c, target)
    return true
}

// A client comes to a session (`attach-session`, `new-session -A`, `switch-client`): `-c` gives the session another folder, and unless `-E` the variables of
// `update-environment` are taken from the client.
@(private)
SessionRefresh :: proc(c: ^CommandContext, a: ^Arguments, s: ^Session) {
    if a.present['c'] {
        folder: string = CommandPath(c, s, FormatExpand({s, s.current, -1}, a.value['c']))
        delete(s.folder, s.allocator)
        s.folder = strings.clone(folder, s.allocator)
    }
    if !a.present['E'] && len(c.environ) > 0 {
        EnvironmentUpdate(&s.environment, OptionText(&s.options, "update-environment"), c.environ)
    }
}

// The words after the flags are the program of the new pane, for this pane only: several are the program and its arguments, one is a line for the shell.
@(private)
StartCommand :: proc(start: ^PaneStart, words: []string) {
    if len(words) == 1 {
        start.line = words[0]
    } else {
        start.command = words
    }
}

// The start of a pane a command makes in `s`: the command, `-c` (a format of the target) and `-e`.
@(private)
PaneStartFor :: proc(c: ^CommandContext, a: ^Arguments, s: ^Session, w: ^Window) -> PaneStart {
    folder: string = FormatExpand({s, w, -1}, a.value['c']) if a.present['c'] else ""
    // a window without a session (`WindowInit` alone) has no changes of one
    start: PaneStart = SpawnStart(c, s.server if s != nil else nil, s, &s.environment if s != nil else nil, folder, a.variables[:a.variable_count])
    StartCommand(&start, a.positional)
    return start
}

@(private)
CmdCopyMode :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("deHMqSus:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    p: ^Pane = c.window.panes[index]
    if a.present['q'] {
        CopyModeLeave(p)
        return true
    }
    CopyModeEnter(p, a.present['e'])
    if a.present['u'] {
        return CopyCommand(c, p, "page-up", "")
    }
    return true
}

// `send-keys [-l] key|text ...` types into a pane; with `-X` the words are a command of the pane's mode.
@(private)
CmdSendKeys :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("FlXN:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.read_only && !a.present['X'] {
        c.message = "client is read-only"                // it moves in its copy mode, it types nothing
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    p: ^Pane = c.window.panes[index]
    count: int = 1
    if a.present['N'] {
        number, valid := strconv.parse_int(a.value['N'])
        if !valid || number < 1 {
            c.message = "repeat count: not a number"
            return false
        }
        count = min(number, 10000)
    }
    words: []string = a.positional
    if a.present['F'] {
        for &word in words {
            word = FormatExpand({c.session, c.window, index}, word)
        }
    }
    // `-N` alone in copy mode: how often the next copy mode command runs
    if a.present['N'] && !a.present['X'] && len(words) == 0 && p.copy != nil {
        p.copy.repeat = count
        return true
    }
    if a.present['X'] {
        if p.copy == nil {
            c.message = "not in a mode"
            return false
        }
        if len(words) == 0 {
            c.message = "send-keys: -X needs a command"
            return false
        }
        argument: string
        if len(words) > 1 {
            argument = words[2] if words[1] == "--" && len(words) > 2 else words[1]
        }
        if !a.present['N'] && p.copy.repeat > 0 {
            count = p.copy.repeat
        }
        p.copy.repeat = 0
        switch words[0] {
        case "rectangle-toggle", "toggle-position", "jump-to-mark":
            count = 1
        }
        for _ in 0 ..< count {
            if p.copy == nil {
                break
            }
            if !CopyCommand(c, p, words[0], argument) {
                return false
            }
        }
        return true
    }
    for _ in 0 ..< count {
        for word in words {
            if !a.present['l'] {
                if key, named := KeyFromName(word); named && (key.code != .CHARACTER || key.modifiers != {} || word == "Space") {
                    WindowKey(c.window, p, key)
                    continue
                }
            }
            WindowWrite(c.window, p, word)
        }
    }
    return true
}

@(private)
CmdPasteBuffer :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("dprb:s:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    p: ^Pane = c.window.panes[index]
    sv: ^Server = c.session.server
    if sv.buffer_count == 0 || !p.active || p.exited {
        return true
    }
    chosen: int = BufferTop(sv)
    if a.present['b'] {
        chosen = BufferFind(sv, a.value['b'])
        if chosen < 0 {
            c.message = fmt.tprintf("no buffer %s", a.value['b'])
            return false
        }
    }
    if chosen < 0 {
        return true                                      // only buffers with names
    }
    // lines end as the Enter key does (`-r`: as they are)
    text: string = sv.buffers[chosen]
    if !a.present['r'] {
        text, _ = strings.replace_all(text, "\n", a.value['s'] if a.present['s'] else "\r", context.temp_allocator)
    }
    bracketed: bool = a.present['p'] && .BRACKETED_PASTE in vt_lib.VtModes(&p.vt)
    if bracketed {
        pty_lib.PtyWrite(&p.pty, transmute([]byte)string("\e[200~"))
    }
    pty_lib.PtyWrite(&p.pty, transmute([]byte)text)
    if bracketed {
        pty_lib.PtyWrite(&p.pty, transmute([]byte)string("\e[201~"))
    }
    if a.present['d'] {
        BufferRemove(sv, chosen)
    }
    return true
}

@(private)
CmdDisplayMessage :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("aCIlNpvc:d:t:F:", args)
    if !ok {
        c.message = reason
        return false
    }
    pane: int
    pane, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    template: string = a.positional[0] if len(a.positional) > 0 else (a.value['F'] if a.present['F'] else DISPLAY_DEFAULT)
    c.message = FormatExpandTime({c.session, c.window, pane}, template)
    return true
}

// Adds the rows of the panes or windows a list command shows: the format is expanded for each, the filter (`-f`) must come out true.
@(private)
ListRow :: proc(out: ^strings.Builder, ctx: FormatContext, template: string, filter: string) {
    if filter != "" && !FormatTrue(FormatExpand(ctx, filter)) {
        return
    }
    if strings.builder_len(out^) > 0 {
        strings.write_byte(out, '\n')
    }
    strings.write_string(out, FormatExpand(ctx, template))
}

@(private)
CmdListWindows :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("aF:f:O:rt:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    template: string = a.value['F'] if a.present['F'] else (LIST_WINDOWS_ALL if a.present['a'] else LIST_WINDOWS_DEFAULT)
    sessions, found := ListedSessions(c, &a, a.present['a'])
    if !found {
        return false
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for session in sessions {
        for i in 0 ..< session.count {
            ListRow(&out, {session, session.windows[i], -1}, template, a.value['f'])
        }
    }
    c.message = strings.to_string(out)
    return true
}

// The sessions a list is about (temp memory): all of the server's, else the one `-t` names.
@(private)
ListedSessions :: proc(c: ^CommandContext, a: ^Arguments, all: bool) -> (sessions: []^Session, ok: bool) {
    if all && c.session.server != nil {
        return c.session.server.sessions[:c.session.server.count], true
    }
    one: []^Session = make([]^Session, 1, context.temp_allocator)
    one[0], ok = TargetSession(c, a.value['t'])
    return one, ok
}

@(private)
CmdListPanes :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("asF:f:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    all: bool = a.present['a']
    whole: bool = all || a.present['s']                      // every window of the session
    template: string = a.value['F'] if a.present['F'] else (LIST_PANES_ALL if all else (LIST_PANES_SESSION if whole else LIST_PANES_DEFAULT))
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    if !whole {
        window: ^Window
        window, ok = TargetWindow(c, &a)
        if !ok {
            return false
        }
        for j in 0 ..< window.count {
            ListRow(&out, {c.session, window, j}, template, a.value['f'])
        }
    } else {
        sessions, found := ListedSessions(c, &a, all)
        if !found {
            return false
        }
        for session in sessions {
            for window in session.windows[:session.count] {
                for j in 0 ..< window.count {
                    ListRow(&out, {session, window, j}, template, a.value['f'])
                }
            }
        }
    }
    c.message = strings.to_string(out)
    return true
}

@(private)
CmdBindKey :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("nrN:T:", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) < 2 {
        c.message = "bind-key: usage: bind-key key command [arguments]"
        return false
    }
    if MouseKeyName(a.positional[0]) {
        return true                                      // the mouse does what tmux's default bindings do (mouse.odin): these are not kept
    }
    key: tui.Key
    key, ok = KeyFromName(a.positional[0])
    if !ok {
        c.message = fmt.tprintf("unknown key: %s", a.positional[0])
        return false
    }
    // one argument is command text already (a `{ }` block, or quoted: `';'` in it splits); several are one command (`\;` between more), kept as text that
    // reads back the same
    command: string = a.positional[1]
    if len(a.positional) > 2 {
        words: []string = make([]string, len(a.positional) - 1, context.temp_allocator)
        for word, i in a.positional[1:] {
            words[i] = QuoteWord(word)
        }
        command = strings.join(words, " ", context.temp_allocator)
    }
    if len(command) > BINDING_TEXT_MAX {
        c.message = "bind-key: the command is too long"
        return false
    }
    table: KeyTable
    if a.present['T'] {
        table, ok = KeyTableAdd(c.bindings, a.value['T'])
        if !ok {
            c.message = "bind-key: too many key tables" if len(a.value['T']) <= KEY_TABLE_NAME_MAX else "bind-key: the table name is too long"
            return false
        }
    } else {
        table = .ROOT if a.present['n'] else .PREFIX
    }
    if !BindingSet(c.bindings, key, command, table, a.value['N'], a.present['r']) {
        c.message = "too many key bindings"
        return false
    }
    return true
}

@(private)
CmdUnbindKey :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("anqT:", args)
    if !ok {
        c.message = reason
        return false
    }
    if a.present['a'] == (len(a.positional) > 0) {
        c.message = "unbind-key: usage: unbind-key -a, or unbind-key key"
        return false
    }
    key: tui.Key
    if !a.present['a'] {
        if MouseKeyName(a.positional[0]) {
            return true
        }
        key, ok = KeyFromName(a.positional[0])
        if !ok {
            c.message = fmt.tprintf("unknown key: %s", a.positional[0])
            return a.present['q']
        }
    }
    table: KeyTable = .ROOT if a.present['n'] else .PREFIX
    if a.present['T'] {
        table, ok = KeyTableFind(c.bindings, a.value['T'])
        if !ok {
            c.message = fmt.tprintf("table %s doesn't exist", a.value['T'])
            return a.present['q']
        }
    }
    if !a.present['a'] {
        BindingRemove(c.bindings, key, table)
        return true
    }
    for i := c.bindings.count - 1; i >= 0; i -= 1 {
        if c.bindings.list[i].table == table {
            BindingRemove(c.bindings, c.bindings.list[i].key, table)
        }
    }
    return true
}

// tmux's names of what the mouse does: an event and where (`MouseDown1Pane`, `WheelUpStatus`, `MouseDragEnd1Border`).
@(private)
MouseKeyName :: proc(name: string) -> bool {
    text: string = name
    if strings.has_prefix(text, "C-") || strings.has_prefix(text, "M-") || strings.has_prefix(text, "S-") {
        text = text[2:]
    }
    EVENTS :: [?]string{"MouseDown", "MouseUp", "MouseDragEnd", "MouseDrag", "WheelUp", "WheelDown", "DoubleClick", "TripleClick", "SecondClick"}
    for event in EVENTS {
        if strings.has_prefix(text, event) {
            return strings.has_suffix(text, "Pane") || strings.has_suffix(text, "Border") || strings.contains(text, "Status") || strings.contains(text, "Scrollbar")
        }
    }
    return false
}

// `send-prefix [-2] [-t pane]`: the prefix key goes to the program.
@(private)
CmdSendPrefix :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("2t:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int = TargetPane(c, &a) or_return
    if c.window.panes[index].copy != nil {
        return true                                      // the key would go to copy mode, which has no use for it
    }
    name: string = OptionText(&c.session.options, "prefix2" if a.present['2'] else "prefix") if c.session != nil else "C-b"
    if key, named := KeyFromName(name); named {
        WindowKey(c.window, c.window.panes[index], key)
    }
    return true
}

@(test)
CommandSplitTest :: proc(t: ^testing.T) {
    words: [32]string
    bytes: [256]byte
    commands: [8]CommandRange
    count, used, _, ok := CommandSplit(`split-window -h -l "30 %" ; select-pane -t 'a b'\ c # comment
kill-pane`, words[:], bytes[:], commands[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 3)
    testing.expect_value(t, used, 8)
    testing.expect_value(t, words[commands[0].first + 2], "-l")
    testing.expect_value(t, words[commands[0].first + 3], "30 %")
    testing.expect_value(t, words[commands[1].first + 2], "a b c")
    testing.expect_value(t, words[commands[2].first], "kill-pane")
    _, _, reason, valid := CommandSplit(`display "open`, words[:], bytes[:], commands[:])
    testing.expect(t, !valid)
    testing.expect_value(t, reason, "unterminated quote")
    count, _, _, ok = CommandSplit(`a ''`, words[:], bytes[:], commands[:])       // an empty quoted word is a word
    testing.expect(t, ok && commands[0].count == 2 && words[1] == "")
}

@(test)
ArgsParseTest :: proc(t: ^testing.T) {
    a, reason, ok := ArgsParse("bfhvl:t:", {"-hb", "-l", "10", "-t%2", "rest", "-x"})
    testing.expect(t, ok, reason)
    testing.expect(t, a.present['h'] && a.present['b'] && !a.present['v'])
    testing.expect_value(t, a.value['l'], "10")
    testing.expect_value(t, a.value['t'], "%2")
    testing.expect_value(t, len(a.positional), 2)            // after the first word that is no flag everything is positional
    _, reason, ok = ArgsParse("h", {"-z"})
    testing.expect(t, !ok)
    _, reason, ok = ArgsParse("l:", {"-l"})
    testing.expect(t, !ok)
    size, valid := ParseSize("25%", 80)
    testing.expect(t, valid && size == 20)
    key, known := KeyFromName("C-Left")
    testing.expect(t, known && key.code == .LEFT && key.modifiers == {.CTRL})
    key, known = KeyFromName("M-x")
    testing.expect(t, known && key.character == 'x' && key.modifiers == {.ALT})
    _, known = KeyFromName("Nonsense")
    testing.expect(t, !known)
}

@(test)
CommandRunTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    bindings: Bindings
    c: CommandContext = {window = &w, bindings = &bindings}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    testing.expect_value(t, bindings.count, 229)
    // same strings as tmux 3.6 gives for these commands (see tool/layoutdiff)
    testing.expect(t, CommandRunText(&c, "split-window -h; split-window -v"), c.message)
    testing.expect_value(t, LayoutDump(&w.layout), "d67e,80x24,0,0{40x24,0,0,0,39x24,41,0[39x12,41,0,1,39x11,41,13,2]}")
    testing.expect(t, CommandRunText(&c, "select-pane -t %0"))
    testing.expect_value(t, w.active, 0)
    testing.expect(t, CommandRunText(&c, "resize-pane -R 5"))
    testing.expect_value(t, WindowRect(&w, w.panes[0]).width, 45)
    testing.expect(t, CommandRunText(&c, "kill-pane -t 1"))
    testing.expect_value(t, w.count, 2)
    testing.expect(t, !CommandRunText(&c, "no-such-command"))
    testing.expect(t, !CommandRunText(&c, "split-window -Q"))
    testing.expect(t, !CommandRunText(&c, "select-pane -t %9"))
    testing.expect(t, CommandRunText(&c, "bind-key C-x split-window -h -l '30%'"))
    key, _ := KeyFromName("C-x")
    testing.expect_value(t, BindingFind(&bindings, key), "split-window -h -l 30%")
    testing.expect(t, CommandRunText(&c, "kill-pane -a"))
    testing.expect_value(t, w.count, 1)
    WindowDestroy(&w)
}

// The layouts tmux 3.6 printed for the same commands (new-session -x 80 -y 24).
@(test)
CommandTmuxTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    bindings: Bindings
    c: CommandContext = {window = &w, bindings = &bindings}
    Step :: struct {
        text: string,
        layout: string,
    }
    steps := [?]Step{
        {"split-window -t %0 -h -l 30%", "b855,80x24,0,0{55x24,0,0,0,24x24,56,0,1}"},
        {"split-window -t %1 -v -l 25%", "44fe,80x24,0,0{55x24,0,0,0,24x24,56,0[24x17,56,0,1,24x6,56,18,2]}"},
        {"split-window -t %0 -v -b -f -l 4", "1601,80x24,0,0[80x4,0,0,3,80x19,0,5{55x19,0,5,0,24x19,56,5[24x13,56,5,1,24x5,56,19,2]}]"},
        {"resize-pane -t %1 -x 20 -y 3", "3190,80x24,0,0[80x4,0,0,3,80x19,0,5{59x19,0,5,0,20x19,60,5[20x3,60,5,1,20x15,60,9,2]}]"},
        {"resize-pane -t %0 -L 3", "d83f,80x24,0,0[80x4,0,0,3,80x19,0,5{56x19,0,5,0,23x19,57,5[23x3,57,5,1,23x15,57,9,2]}]"},
        {"kill-pane -t %2", "68de,80x24,0,0[80x4,0,0,3,80x19,0,5{56x19,0,5,0,23x19,57,5,1}]"},
        {"kill-pane -a -t %1", "b25e,80x24,0,0,1"},
    }
    for step in steps {
        testing.expect(t, CommandRunText(&c, step.text), c.message)
        testing.expect_value(t, LayoutDump(&w.layout), step.layout)
    }
    WindowDestroy(&w)
}

// The pane tmux 3.6 had active after each command (80x24, panes %0 | %1 over %2): the neighbour search from any pane, the most recently active of several
// neighbours, the wrap at the window's edge, the pane that takes over when the active one is killed.
@(test)
CommandSelectTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    bindings: Bindings
    c: CommandContext = {window = &w, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "split-window -t %0 -h; split-window -t %1 -v"), c.message)
    Step :: struct {
        text: string,
        active: int,
    }
    steps := [?]Step{
        {"select-pane -t %0 -R", 2},                     // %1 and %2 are both on the right: %2 was active last
        {"select-pane -t %0 -D", 2},                     // below %0 wraps to the top row of the window: nothing is there, nothing changes
        {"select-pane -t %2 -D", 1},                     // below the bottom pane is the top one
        {"select-pane -t %1 -U", 2},
        {"select-pane -t %0 -L", 2},                     // left of the left edge wraps to the right edge: %1 and %2 again, %2 was active more recently
        {"select-pane -t %1 -R", 0},
        {"kill-pane -t %1", 0},
    }
    for step in steps {
        testing.expect(t, CommandRunText(&c, step.text), c.message)
        testing.expect_value(t, w.panes[w.active].id, step.active)
    }
    WindowDestroy(&w)
}

// What tmux 3.6 printed (list-windows: number, * current, - last; the layout of the current window) for these commands, a session made with -x 80 -y 24.
@(test)
CommandWindowTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "rename-session s"))
    Step :: struct {
        text: string,
        windows: string,
        layout: string,
    }
    steps := [?]Step{
        {"resize-window -t s: -x 50 -y 10", "0* ", "9f9d,50x10,0,0,0"},
        {"new-window -t s:", "0- 1* ", "b25e,80x24,0,0,1"},                           // a new window has the session's size, not the one of the window that was resized
        {"split-window -t s:1 -h", "0- 1* ", "020a,80x24,0,0{40x24,0,0,1,39x24,41,0,2}"},
        {"new-window -d -t s:5", "0- 1* 5 ", "020a,80x24,0,0{40x24,0,0,1,39x24,41,0,2}"},
        {"new-window -a -t s:0", "0 1* 2- 5 ", "b261,80x24,0,0,4"},                   // after window 0: the numbers from 1 move up
        {"new-window -b -t s:0", "0* 1 2- 3 5 ", "b262,80x24,0,0,5"},
        {"kill-window -t s:2", "0* 1 3- 5 ", "b262,80x24,0,0,5"},                     // the one that was last goes: the one before it is last now
        {"select-window -t s:0", "0* 1 3- 5 ", "b262,80x24,0,0,5"},                  // already the current one
        {"next-window -t s", "0- 1* 3 5 ", "9f9d,50x10,0,0,0"},
        {"last-window -t s", "0* 1- 3 5 ", "b262,80x24,0,0,5"},
    }
    for step in steps {
        testing.expect(t, CommandRunText(&c, step.text), c.message)
        builder: strings.Builder = strings.builder_make(context.temp_allocator)
        for i in 0 ..< s.count {
            fmt.sbprintf(&builder, "%d%s%s ", s.numbers[i], "*" if s.windows[i] == s.current else "", "-" if s.last_count > 0 && s.last[0] == s.windows[i] else "")
        }
        testing.expect_value(t, strings.to_string(builder), step.windows)
        testing.expect_value(t, LayoutDump(&s.current.layout), step.layout)
    }
}

// What tmux 3.6 printed for these commands (see the probe in AGENTS.md).
@(test)
CommandOptionsTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "rename-session s"))
    testing.expect(t, CommandRunText(&c, "set -g base-index 1; set -g renumber-windows on; new-window -d; new-window -d; new-window -d; kill-window -t s:2"), c.message)
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< s.count {
        fmt.sbprintf(&builder, "%d%s%s ", s.numbers[i], "*" if s.windows[i] == s.current else "", "-" if s.last_count > 0 && s.last[0] == s.windows[i] else "")
    }
    testing.expect_value(t, strings.to_string(builder), "1* 2 3 ")
    show :: proc(c: ^CommandContext, text: string) -> string {
        CommandRunText(c, text)
        return c.message
    }
    testing.expect_value(t, show(&c, "show-options -g base-index"), "base-index 1")
    testing.expect_value(t, show(&c, "show-options -gv base-index"), "1")
    testing.expect_value(t, show(&c, "show-options -g status-left"), "status-left \"[#{session_name}] \"")
    testing.expect_value(t, show(&c, "show-options -g prefix"), "prefix C-b")
    testing.expect_value(t, show(&c, "show-options -g mode-keys"), "mode-keys emacs")
    CommandRunText(&c, "set -g @x 'hello world'")
    testing.expect_value(t, show(&c, "show-options -g @x"), "@x \"hello world\"")
    CommandRunText(&c, "set -g status-left x; set -ga status-left y")
    testing.expect_value(t, show(&c, "show-options -gv status-left"), "xy")
    CommandRunText(&c, "set -g renumber-windows")                       // a flag without value toggles
    testing.expect_value(t, show(&c, "show-options -gv renumber-windows"), "off")
    testing.expect(t, !CommandRunText(&c, "set -g nope 1"))
    testing.expect_value(t, c.message, "invalid option: nope")
    testing.expect(t, !CommandRunText(&c, "set -g base-index x"))
    testing.expect(t, CommandRunText(&c, "set -gu base-index"))
    testing.expect_value(t, show(&c, "show-options -gv base-index"), "0")
    // a configuration: the failing lines are reported, the others run
    errors: strings.Builder = strings.builder_make(context.temp_allocator)
    failed: int = CommandRunConfig(&c, "# comment\nset -g base-index 2\nbogus\nset -g status-left 'a \\\n  b'\n\nset -g nope 1\n", &errors)
    testing.expect_value(t, failed, 2)
    testing.expect_value(t, strings.to_string(errors), "line 3: unknown command: bogus\nline 7: invalid option: nope\n")
    testing.expect_value(t, OptionNumber(s.global, "base-index"), 2)
}

// What tmux 3.6 printed for these commands: session names, numbers ($N), the counters of panes and windows shared by all sessions.
@(test)
CommandSessionTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    // before there is a session (the configuration of a server) what needs one is told apart from what is no command
    bare: Server
    ServerInit(&bare, context.allocator)
    defer ServerDestroy(&bare)
    early: CommandContext = {server = &bare, bindings = &bindings}
    testing.expect(t, !CommandRunText(&early, "split-window"))
    testing.expect_value(t, early.message, "no sessions")
    testing.expect(t, !CommandRunText(&early, "nonsense"))
    testing.expect_value(t, early.message, "unknown command: nonsense")
    list :: proc(c: ^CommandContext) -> string {
        CommandRunText(c, "list-sessions -F '#{session_name}|#{session_id}|#{session_windows}|#{pane_id}|#{window_id}'")
        text, _ := strings.replace_all(c.message, "\n", " ", context.temp_allocator)
        return text
    }
    testing.expect(t, CommandRunText(&c, "rename-session s; new-session -d; new-session -d -s t -n w; new-session -d -s 'a.b:c'"), c.message)
    testing.expect_value(t, list(&c), "1|$1|1|%1|@1 a_b_c|$3|1|%3|@3 s|$0|1|%0|@0 t|$2|1|%2|@2")
    testing.expect(t, !CommandRunText(&c, "new-session -d -s t"))
    testing.expect_value(t, c.message, "duplicate session: t")
    testing.expect(t, CommandRunText(&c, "new-session -d; rename-session -t t u"), c.message)      // a failed new-session takes no number
    testing.expect_value(t, list(&c), "1|$1|1|%1|@1 4|$4|1|%4|@4 a_b_c|$3|1|%3|@3 s|$0|1|%0|@0 u|$2|1|%2|@2")
    testing.expect(t, !CommandRunText(&c, "rename-session -t u s"))
    testing.expect_value(t, c.message, "duplicate session: s")
    testing.expect(t, CommandRunText(&c, "new-window -t u: ; kill-session -t 1; new-session -d"), c.message)
    testing.expect_value(t, list(&c), "4|$4|1|%4|@4 5|$5|1|%6|@6 a_b_c|$3|1|%3|@3 s|$0|1|%0|@0 u|$2|2|%5|@5")
    testing.expect(t, CommandRunText(&c, "kill-session -a -t s"), c.message)
    testing.expect_value(t, list(&c), "s|$0|1|%0|@0")
    testing.expect(t, !CommandRunText(&c, "has-session -t zz"))
    testing.expect_value(t, c.message, "can't find session: zz")
    testing.expect(t, CommandRunText(&c, "new-session -d -s abc; new-session -d -s abd; has-session -t abc; has-session -t 'abc*'; has-session -t '$0'"), c.message)
    testing.expect(t, !CommandRunText(&c, "has-session -t ab"))                  // two sessions start so
    testing.expect(t, !CommandRunText(&c, "has-session -t 'ab*'"))
    testing.expect(t, !CommandRunText(&c, "new-session -d -s ''"))
    testing.expect_value(t, c.message, "invalid session: ")
    testing.expect(t, CommandRunText(&c, "new-session -d -s '#{session_id}x'"), c.message)
    testing.expect_value(t, list(&c), "abc|$6|1|%7|@7 abd|$7|1|%8|@8 s|$0|1|%0|@0 x|$8|1|%9|@9")
    // the client: killing its session ends it (detach-on-destroy on), switch-client moves it
    testing.expect(t, CommandRunText(&c, "switch-client -t abd"))
    testing.expect_value(t, c.home.name, "abd")
    testing.expect(t, CommandRunText(&c, "switch-client -l"))
    testing.expect_value(t, c.home.name, "s")
    testing.expect(t, CommandRunText(&c, "switch-client -n"))
    testing.expect_value(t, c.home.name, "x")                                   // by name, wrapping
    testing.expect(t, CommandRunText(&c, "kill-session -t x"))
    testing.expect(t, c.quit)
}

// What the options do that no other test touches.
@(test)
OptionEffectsTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    Run :: proc(t: ^testing.T, c: ^CommandContext, text: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, text), c.message, loc = loc)
    }
    Show :: proc(t: ^testing.T, c: ^CommandContext, format: string, expected: string, loc := #caller_location) {
        Run(t, c, fmt.tprintf("display-message -p '%s'", format), loc)
        testing.expect_value(t, c.message, expected, loc = loc)
    }

    // default-size and default-terminal
    Run(t, &c, "set -g default-size 100x30")
    Run(t, &c, "set -s default-terminal screen")
    Run(t, &c, "new-session -d -s a")
    s: ^Session = sv.sessions[0]
    testing.expect_value(t, s.columns, 100)
    testing.expect_value(t, s.rows, 30)
    start: PaneStart = SpawnStart(&c, &sv, s, nil, "", nil)
    testing.expect(t, slice.contains(start.environment, "TERM=screen"))

    // synchronize-panes: what is typed goes to every pane that is not in a mode
    Run(t, &c, "split-window")
    w: ^Window = s.current
    testing.expect_value(t, len(WindowTyped(w, WindowActive(w))), 1)
    Run(t, &c, "set -w synchronize-panes on")
    testing.expect_value(t, len(WindowTyped(w, WindowActive(w))), 2)
    Run(t, &c, "copy-mode -t 0")
    testing.expect_value(t, len(WindowTyped(w, WindowActive(w))), 1)
    Run(t, &c, "send-keys -t 0 -X cancel")
    Run(t, &c, "kill-pane -t 1")

    // wrap-search
    p: ^Pane = WindowActive(w)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[2J\e[Hneedle\r\nhay\r\n"))
    Run(t, &c, "copy-mode")
    Run(t, &c, "send-keys -X history-top")
    Run(t, &c, "send-keys -X search-forward needle")                // from the first column: only round the end
    Run(t, &c, "set -w wrap-search off")
    testing.expect(t, !CommandRunText(&c, "send-keys -X search-again"))
    Run(t, &c, "send-keys -X cancel")

    // automatic-rename: off keeps the name, a name that was given turns it off for the window
    name: string = ProgramName(command[0])
    Show(t, &c, "#{window_name}", name)
    Run(t, &c, "set -g automatic-rename off")
    testing.expect_value(t, w.name, name)
    Run(t, &c, "set -g automatic-rename on")
    testing.expect_value(t, w.name, "")
    Run(t, &c, "rename-window mine")
    Run(t, &c, "set -g automatic-rename on")                        // the window's own setting wins
    Show(t, &c, "#{window_name} #{automatic-rename}", "mine 0")
    Run(t, &c, "set -w automatic-rename on")
    Show(t, &c, "#{window_name}", name)

    // allow-rename: `ESC k` of a program names the window only when it is on, an empty name gives the automatic one back
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\ekbuild\e\\"))
    WindowPump(w)
    Show(t, &c, "#{window_name}", name)
    Run(t, &c, "set -g allow-rename on")
    WindowPump(w)                                                     // the one from before stays ignored
    Show(t, &c, "#{window_name}", name)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\ekbuild\e\\"))
    WindowPump(w)
    Show(t, &c, "#{window_name} #{automatic-rename}", "build 0")
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\ek\e\\"))
    WindowPump(w)
    Show(t, &c, "#{window_name} #{automatic-rename}", fmt.tprintf("%s 1", name))

    // allow-set-title off: the program cannot change the pane's title
    Run(t, &c, "set -g allow-set-title off")
    WindowPump(w)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e]2;not this\a"))
    testing.expect(t, vt_lib.VtTitle(&p.vt) != "not this")
    Run(t, &c, "set -g allow-set-title on")
    WindowPump(w)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e]2;this\a"))
    testing.expect_value(t, vt_lib.VtTitle(&p.vt), "this")

    // remain-on-exit: the pane stays with a line that says how it ended
    Run(t, &c, "set -w remain-on-exit failed")
    Run(t, &c, "set -w remain-on-exit-format 'gone #{pane_dead_status}'")
    p.exited, p.exit_code = true, 3
    ServerPump(&sv)
    testing.expect_value(t, w.count, 1)
    testing.expect(t, p.dead)
    Run(t, &c, "capture-pane -p")
    testing.expect(t, strings.contains(c.message, "gone 3"), c.message)
    Run(t, &c, "respawn-pane")
    testing.expect(t, !WindowActive(w).dead)
    Run(t, &c, "set -w remain-on-exit off")
    WindowActive(w).exited = true
    ServerPump(&sv)
    testing.expect_value(t, sv.count, 0)
}

// `set-option -p`: a pane has options of its own over its window's, they go where the pane goes.
@(test)
PaneOptionsTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings}
    Run :: proc(t: ^testing.T, c: ^CommandContext, text: string, location := #caller_location) -> string {
        testing.expect(t, CommandRunText(c, text), c.message, loc = location)
        return c.message
    }
    Run(t, &c, "new-session -d -x 40 -y 10 -s work")
    s: ^Session = sv.sessions[0]
    c.session, c.home, c.window = s, s, s.current
    Run(t, &c, "split-window")
    w: ^Window = s.current
    Run(t, &c, "set -p -t 0 remain-on-exit on")
    Run(t, &c, "set -p -t 0 @who first")
    testing.expect(t, OptionNumber(PaneOptions(w, w.panes[0]), "remain-on-exit") != 0)
    testing.expect_value(t, OptionNumber(PaneOptions(w, w.panes[1]), "remain-on-exit"), 0)
    testing.expect_value(t, OptionNumber(&w.options, "remain-on-exit"), 0)
    testing.expect_value(t, Run(t, &c, "show -pv -t 0 @who"), "first")
    testing.expect_value(t, Run(t, &c, "display -p -t 0 '#{@who}:#{remain-on-exit}'"), "first:on")
    testing.expect_value(t, Run(t, &c, "display -p -t 1 '#{@who}:#{remain-on-exit}'"), ":off")
    // an option that is not a pane's keeps its own place
    Run(t, &c, "set -p -t 0 automatic-rename off")
    testing.expect_value(t, OptionNumber(&w.options, "automatic-rename"), 0)

    // both panes have to have `synchronize-panes`
    Run(t, &c, "set -p -t 0 synchronize-panes on")
    testing.expect_value(t, len(WindowTyped(w, w.panes[0])), 1)
    Run(t, &c, "set -p -t 1 synchronize-panes on")
    testing.expect_value(t, len(WindowTyped(w, w.panes[0])), 2)
    Run(t, &c, "set -wU synchronize-panes")
    testing.expect_value(t, len(WindowTyped(w, w.panes[0])), 1)

    Run(t, &c, "select-pane -t 0 -P bg=red")
    testing.expect_value(t, Run(t, &c, "select-pane -t 0 -g"), "bg=red")
    testing.expect_value(t, OptionText(PaneOptions(w, w.panes[0]), "window-active-style"), "bg=red")

    // the pane takes them along to a window of its own
    Run(t, &c, "break-pane -d -s 0")
    testing.expect_value(t, len(s.windows[1].panes[:s.windows[1].count]), 1)
    moved: ^Window = s.windows[1]
    testing.expect_value(t, OptionText(PaneOptions(moved, moved.panes[0]), "@who"), "first")
}
