package mux

// `lock-server`, `lock-session`, `lock-client` and `lock-after-time`, after `server_lock_client` of tmux: the server only says which clients are
// locked; the daemon sends each its session's `lock-command`, the client runs it on its own terminal and says when it ended.

import "core:fmt"
import "core:strconv"
import "core:strings"

LOCK_COMMAND_MAX :: 1024

// `lock-server` (every client), `lock-session [-t session]`, `lock-client [-t client-N]`
@(private)
CmdLock :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:", args)
    if !ok {
        c.message = reason
        return false
    }
    switch name {
    case "lock-server", "lock":
        sv: ^Server = c.server if c.server != nil else c.home.server
        for home, slot in sv.client_homes {
            sv.lock[slot] = sv.lock[slot] || home != nil
        }
    case "lock-session", "locks":
        target: ^Session
        target, ok = TargetSession(c, a.value['t'])
        if !ok {
            return false
        }
        LockSession(target)
    case:
        sv: ^Server = c.server if c.server != nil else c.home.server
        slot: int = c.slot if c.attached else -1
        if a.present['t'] {
            parsed, valid := strconv.parse_int(strings.trim_prefix(a.value['t'], "client-"))
            slot = parsed if valid else -1
        }
        if slot < 0 || slot >= len(sv.client_homes) || sv.client_homes[slot] == nil {
            c.message = fmt.tprintf("can't find client: %s", a.value['t']) if a.present['t'] else "no current client"
            return false
        }
        sv.lock[slot] = true
    }
    return true
}

// Every client that looks at the session.
LockSession :: proc(s: ^Session) {
    for home, slot in s.server.client_homes {
        s.server.lock[slot] = s.server.lock[slot] || home == s
    }
}

// `suspend-client [-t client-N]`: the client stops as after Ctrl+Z in a shell (nothing happens on Windows).
@(private)
CmdSuspendClient :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:", args)
    if !ok {
        c.message = reason
        return false
    }
    sv: ^Server = c.server if c.server != nil else c.home.server
    slot: int = c.slot if c.attached else -1
    if a.present['t'] {
        parsed, valid := strconv.parse_int(strings.trim_prefix(a.value['t'], "client-"))
        slot = parsed if valid else -1
    }
    if slot < 0 || slot >= len(sv.client_homes) || sv.client_homes[slot] == nil {
        c.message = fmt.tprintf("can't find client: %s", a.value['t']) if a.present['t'] else "no current client"
        return false
    }
    sv.suspend[slot] = true
    return true
}
