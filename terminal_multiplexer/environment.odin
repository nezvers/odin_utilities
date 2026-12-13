package mux

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import vt_lib "../virtual_terminal"
import pty_lib "../pseudo_terminal"

// Where a new pane starts and what it finds in its environment, the rules of tmux 3.6 (`spawn.c`, `environ.c`, `server_client_get_cwd`):
//
//  - the folder: `-c` (a format; a relative one is taken from the folder that would have been used), else the folder of the client for a command typed
//    outside of the server, else the session's (the client's folder when the session was made, `attach-session -c`).
//  - the environment: the server's own (`set-environment -g` changes it), over it the session's (`set-environment`, and the variables `update-environment`
//    names, taken from the client that makes or attaches to the session), `-e NAME=value` of the command, and `PATH` of a client that typed the command outside.

ENVIRONMENT_MAX :: 128

EnvironmentVariable :: struct {
    name: string,
    value: string,
    removed: bool,                                       // the program does not get it although the server has it
    hidden: bool,                                        // `%hidden`, `set-environment -h`: for the configuration, programs do not get it
}

// A set of changes; the strings are owned.
Environment :: struct {
    variables: [ENVIRONMENT_MAX]EnvironmentVariable,
    count: int,
    allocator: mem.Allocator,
}

// Names of variables do not differ by case on Windows.
@(private)
SameName :: proc(a: string, b: string) -> bool {
    when ODIN_OS == .Windows {
        return strings.equal_fold(a, b)
    } else {
        return a == b
    }
}

EnvironmentFind :: proc(e: ^Environment, name: string) -> int {
    for i in 0 ..< e.count {
        if SameName(e.variables[i].name, name) {
            return i
        }
    }
    return -1
}

// Sets a variable, or with `removed` marks it as one a program does not get. False when there is no room.
EnvironmentSet :: proc(e: ^Environment, name: string, value: string, removed: bool = false, hidden: bool = false) -> bool {
    at: int = EnvironmentFind(e, name)
    if at < 0 {
        if e.count >= ENVIRONMENT_MAX {
            return false
        }
        at = e.count
        e.count += 1
        e.variables[at] = {name = strings.clone(name, e.allocator)}
    }
    delete(e.variables[at].value, e.allocator)
    e.variables[at].value = strings.clone(value, e.allocator) if !removed else ""
    e.variables[at].removed = removed
    e.variables[at].hidden = hidden
    return true
}

// "NAME=value" as one change; false for text without a name.
EnvironmentPut :: proc(e: ^Environment, entry: string) -> bool {
    equals: int = strings.index_byte(entry, '=')
    return equals > 0 && EnvironmentSet(e, entry[:equals], entry[equals + 1:])
}

// Forgets the change: the program gets what is under it.
EnvironmentUnset :: proc(e: ^Environment, name: string) {
    at: int = EnvironmentFind(e, name)
    if at < 0 {
        return
    }
    delete(e.variables[at].name, e.allocator)
    delete(e.variables[at].value, e.allocator)
    e.count -= 1
    e.variables[at] = e.variables[e.count]
}

EnvironmentDestroy :: proc(e: ^Environment) {
    for e.count > 0 {
        EnvironmentUnset(e, e.variables[0].name)
    }
}

// `update-environment`: for every pattern of the list (separated by spaces or commas) the client's variables that match are taken over; a pattern that matches
// none marks its name as removed, so a pane does not see what the server happened to be started with.
EnvironmentUpdate :: proc(e: ^Environment, patterns: string, client: []string) {
    rest: string = patterns
    for pattern in strings.fields_iterator(&rest) {
        list: string = pattern
        for one in strings.split_iterator(&list, ",") {
            if one == "" {
                continue
            }
            matched: bool
            for entry in client {
                equals: int = strings.index_byte(entry, '=')
                if equals > 0 && GlobMatch(one, entry[:equals], ODIN_OS == .Windows) {
                    EnvironmentSet(e, entry[:equals], entry[equals + 1:])
                    matched = true
                }
            }
            if !matched {
                EnvironmentSet(e, one, "", true)
            }
        }
    }
}

// The value of a name in a list of "NAME=value" entries.
EntryValue :: proc(entries: []string, name: string) -> (value: string, ok: bool) {
    for entry in entries {
        equals: int = strings.index_byte(entry, '=')
        if equals > 0 && SameName(entry[:equals], name) {
            return entry[equals + 1:], true
        }
    }
    return "", false
}

// How a pane starts.
PaneStart :: struct {
    folder: string,                                      // "": the server's own
    environment: []string,                               // changes to the server's environment, as `pty.PtyConfig.environment` takes them
    command: []string,                                   // the program a command named for this pane, empty: the one its window runs
    line: string,                                        // the same as one word, which the shell runs (tmux: `$SHELL -c`)
    shell: string,                                       // `default-shell`, "": the system's
}

// `default-command` for a pane no command was named for, and `default-shell`.
@(private)
PaneDefaults :: proc(start: ^PaneStart, options: ^Options) {
    if len(start.command) == 0 && start.line == "" {
        start.line = OptionText(options, "default-command")
    }
    start.shell = OptionText(options, "default-shell")
}

@(private)
HomeFolder :: proc() -> string {
    return os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
}

// tmux's `server_client_get_cwd`: the folder a command works from.
CommandFolder :: proc(c: ^CommandContext, s: ^Session) -> string {
    if c.outside && c.folder != "" {
        return c.folder
    }
    if s != nil && s.folder != "" {
        return s.folder
    }
    return c.folder
}

// A path as the client of a command means it (temp memory).
CommandPath :: proc(c: ^CommandContext, s: ^Session, path: string) -> string {
    base: string = CommandFolder(c, s)
    if path == "" {
        return base
    }
    if base == "" || filepath.is_abs(path) {
        return path
    }
    return fmt.tprintf("%s/%s", base, path)
}

// The folder and the environment changes of a pane that is about to start in a session whose changes are `session` (the session itself may not exist yet).
// `flag` is `-c` already expanded ("" without it), `extra` the `-e` entries. Temp memory.
SpawnStart :: proc(c: ^CommandContext, server: ^Server, s: ^Session, session: ^Environment, flag: string, extra: []string) -> PaneStart {
    folder: string = CommandPath(c, s, flag)
    if folder != "" && !os.is_dir(folder) {
        folder = HomeFolder()                            // a folder that is gone does not stop the pane
    }
    changes: Environment = {allocator = context.temp_allocator}
    layers: [2]^Environment = {&server.environment if server != nil else nil, session}
    for layer in layers {
        if layer == nil {
            continue
        }
        for v in layer.variables[:layer.count] {
            if !v.hidden {
                EnvironmentSet(&changes, v.name, v.value, v.removed)
            }
        }
    }
    if server != nil {
        if term := OptionText(&server.global, "default-terminal"); term != "" {
            EnvironmentSet(&changes, "TERM", term)
        }
    }
    for entry in extra {
        EnvironmentPut(&changes, entry)
    }
    if c.outside {
        // `mux new-window program` finds the program the way the shell it was typed in would
        if path, ok := EntryValue(c.environ, "PATH"); ok {
            EnvironmentSet(&changes, "PATH", path)
        }
    }
    if server != nil {
        EnvironmentSet(&changes, "MUX_PANE", fmt.tprintf("%%%d", server.next_pane_id))
    }
    if ODIN_OS != .Windows && folder != "" {
        EnvironmentSet(&changes, "PWD", folder)
    }
    entries: []string = make([]string, changes.count, context.temp_allocator)
    for v, i in changes.variables[:changes.count] {
        entries[i] = v.name if v.removed else fmt.tprintf("%s=%s", v.name, v.value)
    }
    return {folder = folder, environment = entries}
}

// `set-environment [-ghru] [-t session] name [value]`
@(private)
CmdSetEnvironment :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("Fghrt:u", args)
    if !ok || len(a.positional) < 1 || len(a.positional) > 2 {
        c.message = reason if !ok else "usage: set-environment [-Fghru] [-t session] name [value]"
        return false
    }
    name: string = a.positional[0]
    if name == "" || strings.index_byte(name, '=') >= 0 {
        c.message = "empty variable name" if name == "" else "variable name contains ="
        return false
    }
    has_value: bool = len(a.positional) == 2
    if has_value && (a.present['u'] || a.present['r']) {
        c.message = "can't specify a value with -u" if a.present['u'] else "can't specify a value with -r"
        return false
    }
    set: ^Environment
    set, ok = EnvironmentFor(c, &a)
    if !ok {
        return false
    }
    switch {
    case a.present['u']:
        EnvironmentUnset(set, name)
        return true
    case a.present['r']:
        ok = EnvironmentSet(set, name, "", true)
    case !has_value:
        c.message = "no value specified"
        return false
    case:
        value: string = a.positional[1]
        if a.present['F'] && c.session != nil {
            value = FormatExpand({c.session, c.session.current, -1}, value)
        }
        ok = EnvironmentSet(set, name, value, hidden = a.present['h'])
    }
    if !ok {
        c.message = "too many variables"
    }
    return ok
}

@(private)
EnvironmentFor :: proc(c: ^CommandContext, a: ^Arguments) -> (set: ^Environment, ok: bool) {
    if a.present['g'] {
        server: ^Server = c.server if c.session == nil else c.session.server
        if server != nil {
            return &server.environment, true
        }
    }
    s: ^Session
    s, ok = TargetSession(c, a.value['t'])
    if !ok {
        return nil, false
    }
    return &s.environment, true
}

// `show-environment [-ghs] [-t session] [name]`: "NAME=value", "-NAME" for a removed one, with `-s` as shell commands. `-g` is the whole environment of the
// server with its changes.
@(private)
CmdShowEnvironment :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("ghst:", args)
    if !ok || len(a.positional) > 1 {
        c.message = reason if !ok else "usage: show-environment [-ghs] [-t session] [name]"
        return false
    }
    set: ^Environment
    set, ok = EnvironmentFor(c, &a)
    if !ok {
        return false
    }
    shown: [dynamic]EnvironmentVariable = make([dynamic]EnvironmentVariable, context.temp_allocator)
    if a.present['g'] {
        own, error := os.environ(context.temp_allocator)
        if error == nil {
            for entry in own {
                equals: int = strings.index_byte(entry, '=')
                if equals > 0 && EnvironmentFind(set, entry[:equals]) < 0 {
                    append(&shown, EnvironmentVariable{name = entry[:equals], value = entry[equals + 1:]})
                }
            }
        }
    }
    append(&shown, ..set.variables[:set.count])
    slice.sort_by(shown[:], proc(x: EnvironmentVariable, y: EnvironmentVariable) -> bool {return x.name < y.name})
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    found: bool
    for v in shown {
        if v.hidden != a.present['h'] || (len(a.positional) == 1 && !SameName(v.name, a.positional[0])) {
            continue
        }
        found = true
        if strings.builder_len(out) > 0 {
            strings.write_byte(&out, '\n')
        }
        switch {
        case !a.present['s'] && v.removed:
            fmt.sbprintf(&out, "-%s", v.name)
        case !a.present['s']:
            fmt.sbprintf(&out, "%s=%s", v.name, v.value)
        case v.removed:
            fmt.sbprintf(&out, "unset %s;", v.name)
        case:
            fmt.sbprintf(&out, `%s="`, v.name)
            for r in v.value {
                if r == '$' || r == '`' || r == '"' || r == '\\' {
                    strings.write_byte(&out, '\\')
                }
                strings.write_rune(&out, r)
            }
            fmt.sbprintf(&out, `"; export %s;`, v.name)
        }
    }
    if len(a.positional) == 1 && !found {
        c.message = fmt.tprintf("unknown variable: %s", a.positional[0])
        return false
    }
    c.message = strings.to_string(out)
    return true
}

// A command given to a pane: one word is the shell's to read, it stays with its pane, and a pane without one runs the shell.
@(test)
PaneCommandTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
        line: string = `echo one-%MUX_PANE%&& echo two&& ping -n 30 127.0.0.1 >nul`
        words: string = `cmd /k echo several words`
    } else {
        command: []string = {"/bin/sh"}
        line: string = `echo one-$MUX_PANE && echo two && sleep 30`
        words: string = `/bin/sh -c "echo several words; sleep 30"`
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command = command
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}

    // the text on the pane's screen, once `wanted` is part of it
    Shows :: proc(c: ^CommandContext, wanted: string) -> bool {
        started: time.Time = time.now()
        for time.since(started) < 10 * time.Second {
            w: ^Window = c.home.current
            p: ^Pane = w.panes[w.active]
            PanePump(p)
            for y in 0 ..< p.vt.rows {
                if strings.contains(vt_lib.VtRowText(&p.vt, y), wanted) {
                    return true
                }
            }
            pty_lib.PtyWait(&p.pty, 10)
        }
        return false
    }

    testing.expect(t, CommandRunText(&c, fmt.tprintf("new-session -d -s a %s", QuoteWord(line))), c.message)
    c.session, c.home = sv.sessions[0], sv.sessions[0]
    testing.expect(t, Shows(&c, "one-%0") && Shows(&c, "two"))
    when ODIN_OS == .Windows {
        testing.expect_value(t, WindowName(c.home.current), "echo")
    }
    // a split and a window without a command run the shell, not the command again
    testing.expect(t, CommandRunText(&c, "split-window"), c.message)
    testing.expect_value(t, WindowName(c.home.current), ProgramName(command[0]))
    testing.expect(t, CommandRunText(&c, "new-window"), c.message)
    testing.expect_value(t, WindowName(c.home.current), ProgramName(command[0]))
    testing.expect(t, CommandRunText(&c, fmt.tprintf("split-window %s", QuoteWord(line))), c.message)
    testing.expect(t, Shows(&c, "one-%3"))
    testing.expect(t, CommandRunText(&c, fmt.tprintf("new-window %s", words)), c.message)
    testing.expect(t, Shows(&c, "several words"))
}

@(test)
EnvironmentTest :: proc(t: ^testing.T) {
    e: Environment = {allocator = context.allocator}
    defer EnvironmentDestroy(&e)
    testing.expect(t, EnvironmentPut(&e, "A=1"))
    testing.expect(t, !EnvironmentPut(&e, "nothing"))
    EnvironmentUpdate(&e, "SSH_* DISPLAY,GONE", {"SSH_AGENT_PID=7", "SSH_AUTH_SOCK=/s", "DISPLAY=:0", "OTHER=x"})
    testing.expect_value(t, e.count, 5)
    testing.expect_value(t, e.variables[EnvironmentFind(&e, "SSH_AUTH_SOCK")].value, "/s")
    testing.expect(t, e.variables[EnvironmentFind(&e, "GONE")].removed)
    testing.expect_value(t, EnvironmentFind(&e, "OTHER"), -1)

    server: Server = {next_pane_id = 4, environment = {allocator = context.allocator}}
    defer EnvironmentDestroy(&server.environment)
    EnvironmentSet(&server.environment, "A", "global")
    EnvironmentSet(&server.environment, "B", "global")
    c: CommandContext = {outside = true, environ = {"PATH=/client/bin"}}
    start: PaneStart = SpawnStart(&c, &server, nil, &e, "", {"B=extra"})
    value, _ := EntryValue(start.environment, "A")
    testing.expect_value(t, value, "1")                  // the session's over the global one
    value, _ = EntryValue(start.environment, "B")
    testing.expect_value(t, value, "extra")
    value, _ = EntryValue(start.environment, "PATH")
    testing.expect_value(t, value, "/client/bin")
    value, _ = EntryValue(start.environment, "MUX_PANE")
    testing.expect_value(t, value, "%4")
    testing.expect(t, slice.contains(start.environment, "GONE"))
}

// The commands, with programs that say what they got.
@(test)
EnvironmentCommandTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/q", "/k", "echo got [%MUX_TEST%] [%MUX_PANE%]"}
    } else {
        command: []string = {"/bin/sh", "-c", "echo got [$MUX_TEST] [$MUX_PANE]; sleep 30"}
    }
    temp: string = os.temp_dir(context.temp_allocator) or_else "."
    temp = strings.trim_right(temp, "/\\")
    sv: ^Server = new(Server)
    defer free(sv)
    ServerInit(sv, context.allocator)
    defer ServerDestroy(sv)
    sv.command = command
    sv.history_lines = 20
    bindings: Bindings
    c: CommandContext = {server = sv, bindings = &bindings, outside = true, folder = temp, environ = {"DISPLAY=:7"}}

    // waits until a row of the pane says the text
    says :: proc(sv: ^Server, p: ^Pane, text: string) -> bool {
        started: time.Time = time.now()
        for time.since(started) < 10 * time.Second {
            ServerPump(sv)
            for y in 0 ..< p.vt.rows {
                if strings.contains(vt_lib.VtRowText(&p.vt, y), text) {
                    return true
                }
            }
            IpcSleep(5)
        }
        return false
    }
    testing.expect(t, CommandRunText(&c, "new-session -d -s one -e MUX_TEST=flag"), c.message)
    s: ^Session = sv.sessions[0]
    testing.expect_value(t, s.folder, temp)
    testing.expect(t, says(sv, s.windows[0].panes[0], "got [flag] [%0]"))
    testing.expect(t, CommandRunText(&c, "show-environment -t one"), c.message)
    testing.expect(t, strings.contains(c.message, "DISPLAY=:7") && strings.contains(c.message, "-SSH_AUTH_SOCK") && strings.contains(c.message, "MUX_TEST=flag"), c.message)

    testing.expect(t, CommandRunText(&c, "set-environment -t one MUX_TEST later ; split-window -d -t one:"), c.message)
    testing.expect(t, says(sv, s.windows[0].panes[1], "got [later] [%1]"))
    testing.expect(t, CommandRunText(&c, "display-message -p -t one: '#{session_path}|#{pane_start_path}'"), c.message)
    testing.expect_value(t, c.message, fmt.tprintf("%s|%s", temp, temp))

    // `-c`: a format, a relative folder from the client's; a command outside starts in the client's folder, one at the session in the session's
    inner: string = fmt.tprintf("mux_folder_test_%d", os.get_pid())
    full: string = fmt.tprintf("%s/%s", temp, inner)
    testing.expect(t, os.exists(full) || os.make_directory(full) == nil)
    defer os.remove(full)
    testing.expect(t, CommandRunText(&c, fmt.tprintf("new-window -d -t one: -c %s", inner)), c.message)
    testing.expect_value(t, s.windows[1].panes[0].folder, full)
    c.folder = full
    testing.expect(t, CommandRunText(&c, "new-window -d -t one:"), c.message)
    testing.expect_value(t, s.windows[2].panes[0].folder, full)
    c.outside = false
    testing.expect(t, CommandRunText(&c, "new-window -d -t one:"), c.message)
    testing.expect_value(t, s.windows[3].panes[0].folder, temp)
    testing.expect(t, CommandRunText(&c, fmt.tprintf("attach-session -t one -c %s", QuoteWord(full))), c.message)
    testing.expect_value(t, s.folder, full)

    // a binding keeps a quoted format as it was written
    testing.expect(t, CommandRunText(&c, `bind-key x new-window -d -t one: -c "#{session_path}"`), c.message)
    key, _ := KeyFromName("x")
    testing.expect(t, CommandRunText(&c, BindingFind(c.bindings, key)), c.message)
    testing.expect_value(t, s.windows[4].panes[0].folder, full)
}
