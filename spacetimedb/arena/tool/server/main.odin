package main

// A machine that only hosts: the arena server and the p2p side, no window and no player of its own. Friends join with the printed code (or room name).
//
//   odin run spacetimedb/arena/tool/server -- [--derp] [--room NAME] [--internet] [--port N] [--root FOLDER] [--name NAME] [--relays a,b] [--invite-file FILE] [--relay-only]
//
// With `--derp` (a free relay) a guest needs only the code. Without it each friend sends back a reply code: paste it here and press Enter.
// The world is kept in the root folder (`arena_server`), so the next start continues it. Commands, typed in the console (or sent to its standard input by a service manager):
// `stop` ends the game server and the program cleanly (exit 0), `status` prints the stage, the friends connected and how long it runs, `help` lists them. Any other line is a reply code.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import session "../../session"

Mailbox :: struct {
    line: [2048]u8,
    length: int,
    full: bool,
    lock: sync.Mutex,
}

mailbox: Mailbox

// One thread blocks on stdin and leaves each line in a one slot mailbox (the same way as the window version does).
read_lines :: proc() {
    buffer: [2048]u8
    for {
        count, error := os.read(os.stdin, buffer[:])
        if error != nil || count <= 0 { return }
        for {
            sync.mutex_lock(&mailbox.lock)
            if !mailbox.full { break }
            sync.mutex_unlock(&mailbox.lock)
            time.sleep(5 * time.Millisecond)
        }
        mailbox.length = copy(mailbox.line[:], buffer[:count])
        mailbox.full = true
        sync.mutex_unlock(&mailbox.lock)
    }
}

take_line :: proc(out: []u8) -> string {
    sync.mutex_lock(&mailbox.lock)
    defer sync.mutex_unlock(&mailbox.lock)
    if !mailbox.full { return "" }
    length: int = copy(out, mailbox.line[:mailbox.length])
    mailbox.full = false
    return strings.trim_space(string(out[:length]))
}

main :: proc() {
    options: session.HostOptions = {root = "arena_server", name = "server"}
    invite_file: string
    for i := 1; i < len(os.args); i += 1 {
        switch os.args[i] {
        case "--derp": options.derp = true
        case "--internet": options.internet = true
        case "--loopback": options.loopback = true            // for a friend on this computer (tests)
        case "--relay-only": options.relay_only, options.derp = true, true    // no address in the code: all play goes through the relay (what the fallback costs)
        case "--room", "--root", "--name", "--relays", "--port", "--invite-file":
            flag: string = os.args[i]
            i += 1
            if i >= len(os.args) {
                fmt.eprintfln("%s needs a value", flag)
                os.exit(2)
            }
            switch flag {
            case "--room": options.room = os.args[i]
            case "--root": options.root = os.args[i]
            case "--name": options.name = os.args[i]
            case "--relays": options.relays = os.args[i]
            case "--port": options.port, _ = strconv.parse_int(os.args[i])
            case "--invite-file": invite_file = os.args[i]
            }
        case:
            fmt.eprintfln("unknown argument %s (see the top of this file)", os.args[i])
            os.exit(2)
        }
    }
    if options.room != "" { options.derp = true }

    host: ^session.Host = new(session.Host)
    if !session.HostBegin(host, options) {
        fmt.eprintln("arena server:", host.error)
        os.exit(1)
    }
    thread.create_and_start(read_lines, context)
    started: time.Tick = time.tick_now()
    printed: bool
    guests: int = -1
    notice: string
    reply: [2048]u8
    for host.stage != .FAILED {
        session.HostUpdate(host)
        if host.stage == .READY && !printed {
            printed = true
            fmt.println("Give this code to your friends (arena join <code>):")
            fmt.println(session.HostInvite(host))
            // for a script or a service manager that does not read the console: the same code in a file
            if invite_file != "" { _ = os.write_entire_file(invite_file, transmute([]u8)session.HostInvite(host)) }
            if room := session.HostRoom(host); room != "" { fmt.printfln("Or the room name (arena join %s).", room) }
            if !options.derp { fmt.println("Without a relay: paste the reply code of each friend here and press Enter.") }
        }
        if line: string = take_line(reply[:]); line != "" {
            switch line {
            case "stop":
                fmt.println("stopping")
                session.HostStop(host)
                os.exit(0)
            case "status":
                fmt.printfln("stage %v, friends connected: %d, running %d s", host.stage, session.HostConnectedGuests(host), int(time.duration_seconds(time.tick_since(started))))
            case "help":
                fmt.println("stop: end the server. status: stage, friends, uptime. A reply code of a friend: accept it.")
            case:
                if session.HostAcceptReply(host, line) { fmt.println("reply accepted") } else { fmt.println("that is not a reply code of this host (stop, status and help are the commands)") }
            }
        }
        if now: int = session.HostConnectedGuests(host); now != guests {
            guests = now
            fmt.printfln("friends connected: %d", guests)
        }
        if text: string = session.HostNotice(host); text != notice && text != "" {
            notice = strings.clone(text)
            fmt.println("notice:", notice)
        }
        time.sleep(10 * time.Millisecond)
    }
    fmt.eprintln("arena server:", host.error)
    session.HostStop(host)
    os.exit(1)
}
