package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import mux "../.."

// The multiplexer: a server that keeps the sessions and their programs, and clients that show them. The first client starts the server; it goes on when the client
// leaves (prefix and `d`), until `kill-server` or the last session ends.
//
//     mux                             a new session, attached
//     mux new -s work -- program      the same with a name and a program
//     mux attach [-t work]            attaches to a running session
//     mux ls                          any other command is sent to the server: lists sessions, kills them, splits panes, sets options
//     mux kill-server
//
//     -C          control mode, for a program: commands are lines on standard input, answers and notifications lines on standard output (tmux's)
//     -CC         the same for a terminal program (iTerm2): wrapped in `ESC P 1000 p` ... `ESC \\`, what is typed is not echoed
//     -L name     which server (socket name, default "default")
//     -S path     the server at this pipe or socket, another user's (`server-access`): \\.\pipe\mux-<user>-<name> on Windows, /tmp/mux-<uid>/<name> elsewhere
//     -f file     a configuration (tmux's language) the server runs when it starts; without it `~/.mux.conf` when there is one

HISTORY_LINES :: 2000

main :: proc() {
    os.exit(Run(os.args[1:]))
}

Home :: proc() -> string {
    return os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
}

Run :: proc(arguments: []string) -> int {
    name: string = "default"
    config: string
    args: []string = arguments
    control: int                                         // 1: `-C`, 2: `-CC`
    for len(args) > 0 {
        if args[0] == "-C" || args[0] == "-CC" {
            control = max(control, len(args[0]) - 1)
            args = args[1:]
        } else if len(args) >= 2 && (args[0] == "-L" || args[0] == "-S" || args[0] == "-f") {
            if args[0] == "-L" || args[0] == "-S" {     // a path is a name too (`IpcConnect`)
                name = args[1]
            } else {
                config = args[1]
            }
            args = args[2:]
        } else {
            break
        }
    }
    if config == "" {
        default_config: string = fmt.tprintf("%s/.mux.conf", Home())
        if os.exists(default_config) {
            config = default_config
        }
    } else if full, error := filepath.abs(config, context.allocator); error == nil {
        config = full
    }
    if len(args) > 0 && args[0] == "server" {
        return Serve(name, config)
    }
    if len(args) > 0 && (args[0] == "-h" || args[0] == "--help" || args[0] == "help") {
        fmt.println("usage: mux [-C|-CC] [-L name | -S path] [-f config] [command [arguments]]\n  no command: a new session; attach [-t name]; ls; kill-server; any tmux command that is here")
        return 0
    }

    // the command line becomes one line of the command language; `--` ends the flags of the command as in tmux
    builder: strings.Builder = strings.builder_make()
    for word, i in args {
        if i > 0 {
            strings.write_byte(&builder, ' ')
        }
        strings.write_string(&builder, mux.QuoteWord(word))
    }
    text: string = strings.to_string(builder)
    command: string = args[0] if len(args) > 0 else "new-session"
    if len(args) == 0 {
        text = command
    }
    new_session: bool = command == "new-session" || command == "new"
    detached: bool
    for word in args {
        detached = detached || word == "-d"
    }
    attaches: bool = command == "attach" || command == "attach-session" || (new_session && !detached)
    server_arguments: []string = {"-L", name, "-f", config, "server"} if config != "" else {"-L", name, "server"}

    starts: bool = new_session || command == "start-server" || command == "start"
    conn, connected := mux.ClientConnect(name, starts, server_arguments)
    if !connected {
        fmt.eprintln("no server running" if !starts else "cannot start the server")
        return 1
    }
    if attaches && control > 0 {
        return 0 if mux.ClientControl(conn, text, control == 2) else 1
    }
    if attaches {
        if os.get_env("MUX", context.temp_allocator) != "" {
            fmt.eprintln("this terminal is inside mux already (unset MUX to nest it)")
            return 1
        }
        message, ok := mux.ClientAttach(conn, text)
        if message != "" {
            fmt.println(message)
        }
        return 0 if ok else 1
    }
    input: string
    if mux.CommandReadsInput(text) {
        input = ReadInput()
    }
    answer, ok := mux.ClientCommand(conn, text, input)
    if control > 0 {
        mux.ControlPrint(answer, ok, control == 2)
    } else if ok {
        fmt.print(answer)
    } else {
        fmt.eprint(answer)                               // what went wrong is not part of what was asked for
    }
    return 0 if ok else 1
}

// The standard input up to its end, as much of it as a command takes.
ReadInput :: proc() -> string {
    data: []byte = make([]byte, mux.INPUT_MAX)
    count: int
    for count < len(data) {
        read, error := os.read(os.stdin, data[count:])
        count += max(read, 0)
        if read <= 0 || error != nil {
            break
        }
    }
    return string(data[:count])
}

Serve :: proc(name: string, config: string) -> int {
    _ = os.set_env("MUX", name)                          // the programs in the panes know where they are
    d: ^mux.Daemon = new(mux.Daemon)
    reason, ok := mux.DaemonInit(d, name, nil, HISTORY_LINES, config, context.allocator)
    if !ok {
        fmt.eprintln(reason)
        return 1
    }
    // like tmux's server it does not stay in the folder it was started from (on Windows a program's folder cannot be removed); panes get their folder from clients
    _ = os.set_working_directory(Home())
    mux.DaemonRun(d)
    mux.DaemonDestroy(d)
    return 0
}
