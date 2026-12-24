#+build linux, darwin, freebsd, openbsd, netbsd
package mux

import "core:fmt"
import "core:strings"
import "core:sys/posix"

// Users and groups for `server-access` (access.odin) on POSIX: a `UserId` holds a uid or gid. Who is on the other end of the socket is what the kernel says
// (Linux `SO_PEERCRED`, the BSDs and macOS `getpeereid`): the user and its primary group, as tmux reads them.

when ODIN_OS != .Linux {
    foreign import libc_access "system:c"

    @(default_calling_convention = "c", private = "file")
    foreign libc_access {
        getpeereid :: proc(socket: posix.FD, uid: ^posix.uid_t, gid: ^posix.gid_t) -> posix.result ---
    }
}

@(private = "file")
NumberId :: proc(number: u32) -> UserId {
    id: UserId = {length = 4}
    (^u32)(&id.bytes[0])^ = number
    return id
}

@(private = "file")
IdNumber :: proc(id: UserId) -> u32 {
    id := id
    return (^u32)(&id.bytes[0])^
}

// The user this server runs as.
UserSelf :: proc() -> UserId {
    return NumberId(u32(posix.getuid()))
}

// root, which may always connect (tmux).
UserSystem :: proc() -> UserId {
    return NumberId(0)
}

UserIsSystem :: proc(id: UserId) -> bool {
    return UserIdEqual(id, UserSystem())
}

// The account of a name, a user (`group` false) or a group, and its name as the system writes it.
UserLookup :: proc(name: string, group: bool) -> (id: UserId, canonical: string, ok: bool) {
    name_c: cstring = strings.clone_to_cstring(name, context.temp_allocator)
    if group {
        entry: ^posix.group = posix.getgrnam(name_c)
        if entry == nil {
            return
        }
        return NumberId(u32(entry.gr_gid)), strings.clone_from_cstring(entry.gr_name, context.temp_allocator), true
    }
    entry: ^posix.passwd = posix.getpwnam(name_c)
    if entry == nil {
        return
    }
    return NumberId(u32(entry.pw_uid)), strings.clone_from_cstring(entry.pw_name, context.temp_allocator), true
}

// The number of a uid or gid as text (`client_uid`), temp memory.
UserIdText :: proc(id: UserId) -> string {
    return fmt.tprintf("%d", IdNumber(id)) if id.length == 4 else ""
}

// The name of a user or group ("unknown" when the system does not know it), temp memory.
UserGroupName :: proc(id: UserId, group: bool) -> string {
    if id.length != 4 {
        return "unknown"
    }
    if group {
        entry: ^posix.group = posix.getgrgid(posix.gid_t(IdNumber(id)))
        return strings.clone_from_cstring(entry.gr_name, context.temp_allocator) if entry != nil else "unknown"
    }
    entry: ^posix.passwd = posix.getpwuid(posix.uid_t(IdNumber(id)))
    return strings.clone_from_cstring(entry.pw_name, context.temp_allocator) if entry != nil else "unknown"
}

// Who is on the other end of a socket the server accepted.
PeerOf :: proc(conn: ^IpcConn, peer: ^Peer) -> bool {
    peer^ = {}
    if !conn.open {
        return false
    }
    uid, gid: u32
    when ODIN_OS == .Linux {
        Credentials :: struct {
            pid: i32,
            uid: u32,
            gid: u32,
        }
        SO_PEERCRED :: 17
        credentials: Credentials
        size: posix.socklen_t = size_of(credentials)
        if posix.getsockopt(conn.fd, posix.SOL_SOCKET, posix.Sock_Option(SO_PEERCRED), &credentials, &size) != .OK {
            return false
        }
        uid, gid = credentials.uid, credentials.gid
    } else {
        user: posix.uid_t
        group: posix.gid_t
        if getpeereid(conn.fd, &user, &group) != .OK {
            return false
        }
        uid, gid = u32(user), u32(group)
    }
    peer.user, peer.known = NumberId(uid), true
    peer.groups[0], peer.group_count = NumberId(gid), 1
    return true
}
