package mux

import "core:fmt"
import "core:strings"
import "core:testing"

// `server-access`, after `server-acl.c` and `cmd-server-access.c` of tmux (master: users and `-g` groups): the users and groups that may connect, each
// writable or read-only. The user that runs the server and root (Windows: the system account) are always in it and cannot be changed. A client is checked
// when its first message comes (`DaemonAdmit`), and all of them again after a change (`DaemonAccessUpdate`): one that is no longer allowed is sent away
// with "access not allowed". Unlike tmux, which leaves the file system to the user, the pipe or socket lets the listed users connect by itself
// (`IpcListenerAllow`): Windows has no `chmod` for a named pipe. Platform parts: `access_windows.odin` (SIDs), `access_posix.odin` (uid and gid).

USER_ID_MAX :: 68                                        // SECURITY_MAX_SID_SIZE; a uid or gid takes 4
PEER_GROUPS_MAX :: 32                                    // of a client's groups, the rest is not looked at (Windows tokens can have many)
ACCESS_MAX :: 32

UserId :: struct {
    bytes: [USER_ID_MAX]u8,
    length: int,
}

UserIdEqual :: proc(a: UserId, b: UserId) -> bool {
    a, b := a, b
    return a.length == b.length && a.length > 0 && string(a.bytes[:a.length]) == string(b.bytes[:b.length])
}

// Who is on the other end of a connection.
Peer :: struct {
    user: UserId,
    groups: [PEER_GROUPS_MAX]UserId,
    group_count: int,
    known: bool,
}

// What formats tell of a client (tmux's `client_uid`, `client_user`, `client_flags`), kept by the daemon in `Server.client_who`.
ClientWho :: struct {
    user: UserId,                                        // length 0: not known (no daemon, or the system could not name it)
    attached, focused, control, read_only: bool,
}

// The flags of a client as tmux's `server_client_get_flags` names them; `ignore-size` goes with `read-only`, since a read-only client has no say on sizes
// here (`DaemonFit`). temp memory.
ClientFlagsText :: proc(who: ClientWho) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    add :: proc(out: ^strings.Builder, on: bool, name: string) {
        if on {
            if strings.builder_len(out^) > 0 {
                strings.write_byte(out, ',')
            }
            strings.write_string(out, name)
        }
    }
    add(&out, who.attached, "attached")
    add(&out, who.focused, "focused")
    add(&out, who.control, "control-mode")
    add(&out, who.read_only && !who.control, "ignore-size")
    add(&out, who.read_only, "read-only")
    add(&out, who.attached && !who.control, "UTF-8")       // the client's terminal_ui writes UTF-8
    return strings.to_string(out)
}

AccessEntry :: struct {
    id: UserId,
    group: bool,
    read_only: bool,
}

// The list a server starts with: root (or the system account) and its own user, as tmux's `server_acl_init`.
AccessInit :: proc(sv: ^Server) {
    sv.access_count = 0
    self: UserId = UserSelf()
    if self.length == 0 {
        return
    }
    system: UserId = UserSystem()
    if !UserIdEqual(self, system) {
        sv.access[0], sv.access_count = {id = system}, 1
    }
    sv.access[sv.access_count] = {id = self}
    sv.access_count += 1
}

AccessFind :: proc(sv: ^Server, id: UserId, group: bool) -> ^AccessEntry {
    for &entry in sv.access[:sv.access_count] {
        if entry.group == group && UserIdEqual(entry.id, id) {
            return &entry
        }
    }
    return nil
}

// The entry that lets a peer in: its user, else one of its groups. nil: it may not connect.
AccessCheck :: proc(sv: ^Server, peer: ^Peer) -> ^AccessEntry {
    if !peer.known {
        return nil
    }
    if entry: ^AccessEntry = AccessFind(sv, peer.user, false); entry != nil {
        return entry
    }
    for group in peer.groups[:peer.group_count] {
        if entry: ^AccessEntry = AccessFind(sv, group, true); entry != nil {
            return entry
        }
    }
    return nil
}

// The server's own user and root are not guests: the rest is what the listener must let in.
AccessOwner :: proc(id: UserId) -> bool {
    return UserIsSystem(id) || UserIdEqual(id, UserSelf())
}

// The entries other than the owner and root: what the pipe or socket has to let in (`IpcListenerAllow`).
AccessGuests :: proc(sv: ^Server, into: []UserId) -> int {
    count: int
    for entry in sv.access[:sv.access_count] {
        if (entry.group || !AccessOwner(entry.id)) && count < len(into) {
            into[count] = entry.id
            count += 1
        }
    }
    return count
}

// `server-access [-adglrw] [user|group]`.
@(private)
CmdServerAccess :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("adglrwt:", args)
    if !ok {
        c.message = reason
        return false
    }
    sv: ^Server = c.server if c.server != nil else c.home.server
    if a.present['l'] {
        AccessDisplay(c, sv)
        return true
    }
    if len(a.positional) == 0 {
        c.message = "missing user or group argument"
        return false
    }
    argument: string = FormatExpand({c.session, c.window, -1}, a.positional[0]) if c.session != nil else a.positional[0]
    group: bool = a.present['g']
    kind: string = "group" if group else "user"
    id, name, found := UserLookup(argument, group)
    if !found {
        c.message = fmt.tprintf("unknown %s: %s", kind, argument)
        return false
    }
    if !group && AccessOwner(id) {
        c.message = fmt.tprintf("%s owns the server, can't change access", name)
        return false
    }
    if a.present['a'] && a.present['d'] {
        c.message = "-a and -d cannot be used together"
        return false
    }
    if a.present['w'] && a.present['r'] {
        c.message = "-r and -w cannot be used together"
        return false
    }
    entry: ^AccessEntry = AccessFind(sv, id, group)
    if a.present['d'] {
        if entry == nil {
            c.message = fmt.tprintf("%s %s not found", kind, name)
            return false
        }
        index: int = int(uintptr(entry) - uintptr(&sv.access[0])) / size_of(AccessEntry)
        copy(sv.access[index:sv.access_count - 1], sv.access[index + 1:sv.access_count])   // in order: `-l` shows them as they came
        sv.access_count -= 1
        sv.access_serial += 1
        return true
    }
    if a.present['a'] && entry != nil {
        c.message = fmt.tprintf("%s %s is already added", kind, name)
        return false
    }
    // -a adds; -r or -w add when it is not there yet
    if entry == nil && (a.present['a'] || a.present['r'] || a.present['w']) {
        if sv.access_count == ACCESS_MAX {
            c.message = "too many users and groups"
            return false
        }
        sv.access[sv.access_count] = {id = id, group = group}
        entry = &sv.access[sv.access_count]
        sv.access_count += 1
        sv.access_serial += 1
    }
    if entry != nil && (a.present['r'] || a.present['w']) {
        entry.read_only = a.present['r']
        sv.access_serial += 1
    }
    return true
}

// `-l`: users then groups (tmux's tree order), root left out, `name (U,W)` per line.
@(private)
AccessDisplay :: proc(c: ^CommandContext, sv: ^Server) {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for pass in 0 ..< 2 {
        for entry in sv.access[:sv.access_count] {
            if entry.group != (pass == 1) || (!entry.group && UserIsSystem(entry.id)) {
                continue
            }
            if strings.builder_len(out) > 0 {
                strings.write_byte(&out, '\n')
            }
            fmt.sbprintf(&out, "%s (%c,%c)", UserGroupName(entry.id, entry.group), 'G' if entry.group else 'U', 'R' if entry.read_only else 'W')
        }
    }
    c.message = strings.to_string(out)
}

// The command against the accounts every system has: the server's own user cannot be changed, others are added, made read-only and writable, removed.
@(test)
ServerAccessTest :: proc(t: ^testing.T) {
    sv: Server
    ServerInit(&sv, context.allocator)
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    when ODIN_OS == .Windows {
        GUEST :: "NETWORK SERVICE"
        GROUP :: "Users"
    } else when ODIN_OS == .Linux {
        GUEST :: "nobody"
        GROUP :: "nogroup"
    } else {
        GUEST :: "nobody"
        GROUP :: "nobody"
    }
    self: string = UserGroupName(UserSelf(), false)
    testing.expect(t, CommandRunText(&c, "server-access -l"), c.message)
    testing.expect_value(t, c.message, fmt.tprintf("%s (U,W)", self))
    testing.expect(t, !CommandRunText(&c, fmt.tprintf("server-access -d '%s'", self)))
    testing.expect_value(t, c.message, fmt.tprintf("%s owns the server, can't change access", self))
    testing.expect(t, !CommandRunText(&c, "server-access -a"))
    testing.expect_value(t, c.message, "missing user or group argument")
    testing.expect(t, !CommandRunText(&c, "server-access -a no_such_user_here"))
    testing.expect_value(t, c.message, "unknown user: no_such_user_here")

    serial: int = sv.access_serial
    testing.expect(t, CommandRunText(&c, fmt.tprintf("server-access -a '%s'", GUEST)), c.message)
    testing.expect(t, sv.access_serial > serial, "a change is told to the daemon")
    guest: string = UserGroupName(sv.access[sv.access_count - 1].id, false)
    testing.expect(t, !CommandRunText(&c, fmt.tprintf("server-access -a '%s'", GUEST)))
    testing.expect_value(t, c.message, fmt.tprintf("user %s is already added", guest))
    testing.expect(t, CommandRunText(&c, fmt.tprintf("server-access -r '%s'", GUEST)), c.message)
    testing.expect(t, CommandRunText(&c, "server-access -l"), c.message)
    testing.expect_value(t, c.message, fmt.tprintf("%s (U,W)\n%s (U,R)", self, guest))
    testing.expect(t, !CommandRunText(&c, fmt.tprintf("server-access -r -w '%s'", GUEST)))
    testing.expect_value(t, c.message, "-r and -w cannot be used together")
    testing.expect(t, !CommandRunText(&c, fmt.tprintf("server-access -a -d '%s'", GUEST)))
    testing.expect_value(t, c.message, "-a and -d cannot be used together")

    // a group, and who is let in by what
    added: bool = CommandRunText(&c, fmt.tprintf("server-access -g -w '%s'", GROUP))
    if !added && strings.has_prefix(c.message, "unknown group") {
        fmt.printfln("SKIPPED: this system has no group called %s (Android has none)", GROUP)
        return
    }
    testing.expect(t, added, c.message)
    group_id: UserId = sv.access[sv.access_count - 1].id
    guests: [ACCESS_MAX]UserId
    testing.expect_value(t, AccessGuests(&sv, guests[:]), 2)
    stranger: Peer = {known = true}
    stranger.user = {bytes = {0 = 0xee, 1 = 0xee, 2 = 0xee, 3 = 0xee}, length = 4}     // no account has it (a group's number can be a user's: nogroup and nobody)
    testing.expect(t, AccessCheck(&sv, &stranger) == nil, "neither its user nor a group is listed")
    stranger.groups[0], stranger.group_count = group_id, 1
    entry: ^AccessEntry = AccessCheck(&sv, &stranger)
    testing.expect(t, entry != nil && entry.group && !entry.read_only, "let in by its group")
    unknown: Peer
    testing.expect(t, AccessCheck(&sv, &unknown) == nil, "a peer nobody could name is refused")
    owner: Peer = {known = true, user = UserSelf()}
    testing.expect(t, AccessCheck(&sv, &owner) != nil)

    testing.expect(t, CommandRunText(&c, fmt.tprintf("server-access -d '%s'", GUEST)), c.message)
    testing.expect(t, !CommandRunText(&c, fmt.tprintf("server-access -d '%s'", GUEST)))
    testing.expect_value(t, c.message, fmt.tprintf("user %s not found", guest))
    testing.expect(t, CommandRunText(&c, fmt.tprintf("server-access -d -g '%s'", GROUP)), c.message)
    testing.expect_value(t, AccessGuests(&sv, guests[:]), 0)
}

// The pipe or socket lets the listed users in and shuts again when none is left; a client of the owner still connects after both changes.
@(test)
ListenerAccessTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        GUEST :: "NETWORK SERVICE"
    } else {
        GUEST :: "nobody"
    }
    l: IpcListener
    reason, ok := IpcListen(&l, "access_test")
    testing.expect(t, ok, reason)
    if !ok {
        return
    }
    defer IpcListenerClose(&l)
    shut: string = IpcListenerAccessText(&l)
    guest, _, found := UserLookup(GUEST, false)
    testing.expect(t, found)
    testing.expect(t, IpcListenerAllow(&l, {guest}))
    opened: string = IpcListenerAccessText(&l)
    // Windows writes well known SIDs short (`NS`): the entry with the guest's rights is looked for
    when ODIN_OS == .Windows {
        testing.expect(t, !strings.contains(shut, "(A;;0x12008b;;;"), shut)
        testing.expectf(t, strings.count(opened, "(A;;0x12008b;;;") == 1, "read and write data for the guest, no instance right: %s", opened)
    } else {
        testing.expect(t, strings.has_prefix(shut, "700 "), shut)
        testing.expect_value(t, opened, "711 666")
    }
    conn, connected := IpcConnect("access_test")
    testing.expect(t, connected, "the owner connects to the new instance")
    IpcClose(&conn)
    testing.expect(t, IpcListenerAllow(&l, nil))
    when ODIN_OS == .Windows {
        testing.expect_value(t, IpcListenerAccessText(&l), shut)
    } else {
        testing.expect_value(t, IpcListenerAccessText(&l), "700 600")
    }
    conn, connected = IpcConnect("access_test")
    testing.expect(t, connected)
    IpcClose(&conn)
}
