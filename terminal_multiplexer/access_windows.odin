#+build windows
package mux

import "core:sys/windows"

// Users and groups for `server-access` (access.odin) on Windows: a `UserId` holds a SID. Who is on the other end of the pipe is read from the client's token
// while the server impersonates it for a moment (the client allows identification, `IpcConnect`).

foreign import advapi32_access "system:Advapi32.lib"

@(default_calling_convention = "system", private = "file")
foreign advapi32_access {
    ImpersonateNamedPipeClient :: proc(pipe: windows.HANDLE) -> windows.BOOL ---
    RevertToSelf :: proc() -> windows.BOOL ---
    GetLengthSid :: proc(sid: rawptr) -> windows.DWORD ---
}

@(private = "file")
SE_GROUP_ENABLED :: 0x00000004

// TOKEN_GROUPS: a count, then that many SID_AND_ATTRIBUTES (the pointer puts the list at offset 8).
@(private = "file")
TokenGroups :: struct {
    count: u32,
    groups: [1]windows.SID_AND_ATTRIBUTES,
}

@(private = "file")
SidId :: proc(sid: rawptr) -> (id: UserId, ok: bool) {
    if sid == nil {
        return
    }
    length: int = int(GetLengthSid(sid))
    if length <= 0 || length > USER_ID_MAX {
        return
    }
    copy(id.bytes[:], ([^]u8)(sid)[:length])
    id.length = length
    return id, true
}

// The user of a token, and its enabled groups when `peer` is given (a group that only denies gives no access).
@(private = "file")
TokenRead :: proc(token: windows.HANDLE, peer: ^Peer) -> (user: UserId, ok: bool) {
    buffer: [512]u64                                     // aligned for the pointers in it
    got: windows.DWORD
    if !windows.GetTokenInformation(token, .TokenUser, &buffer[0], size_of(buffer), &got) {
        return
    }
    user = SidId((^windows.TOKEN_USER)(&buffer[0]).User.Sid) or_return
    if peer == nil {
        return user, true
    }
    groups: []u64 = make([]u64, 2048, context.temp_allocator)          // 16 KiB: a token in a large domain has many groups
    if windows.GetTokenInformation(token, .TokenGroups, raw_data(groups), windows.DWORD(len(groups) * 8), &got) {
        list: ^TokenGroups = (^TokenGroups)(raw_data(groups))
        entries: [^]windows.SID_AND_ATTRIBUTES = ([^]windows.SID_AND_ATTRIBUTES)(&list.groups[0])
        for i in 0 ..< int(list.count) {
            if entries[i].Attributes & SE_GROUP_ENABLED == 0 || peer.group_count == PEER_GROUPS_MAX {
                continue                                 // a group past the list is not counted: that can only refuse, never allow
            }
            if id, valid := SidId(entries[i].Sid); valid {
                peer.groups[peer.group_count] = id
                peer.group_count += 1
            }
        }
    }
    return user, true
}

// The user this server runs as.
UserSelf :: proc() -> UserId {
    token: windows.HANDLE
    if !windows.OpenProcessToken(windows.GetCurrentProcess(), windows.TOKEN_QUERY, &token) {
        return {}
    }
    defer windows.CloseHandle(token)
    user, _ := TokenRead(token, nil)
    return user
}

// The system account (S-1-5-18), which may always connect as root may to tmux.
UserSystem :: proc() -> UserId {
    return {bytes = {0 = 1, 1 = 1, 7 = 5, 8 = 18}, length = 12}
}

UserIsSystem :: proc(id: UserId) -> bool {
    return UserIdEqual(id, UserSystem())
}

// The account of a name, a user (`group` false) or a group, and the name as the system writes it. Service accounts (`NETWORK SERVICE`) are users here
// although Windows calls them well known groups.
UserLookup :: proc(name: string, group: bool) -> (id: UserId, canonical: string, ok: bool) {
    wide := windows.utf8_to_wstring(name, context.temp_allocator)
    sid: [USER_ID_MAX]u8
    sid_size: windows.DWORD = len(sid)
    domain: [256]u16
    domain_size: windows.DWORD = len(domain)
    use: windows.SID_NAME_USE
    if !windows.LookupAccountNameW(nil, wide, (^windows.SID)(&sid[0]), &sid_size, cstring16(&domain[0]), &domain_size, &use) {
        return
    }
    kind: int = int(use)                                 // 1 user, 2 group, 4 alias (a local group), 5 well known group
    wanted: bool = (kind == 2 || kind == 4 || kind == 5) if group else (kind == 1 || kind == 5)
    if !wanted {
        return
    }
    id = SidId(&sid[0]) or_return
    return id, UserGroupName(id, group), true
}

// The name of an account ("unknown" when the system does not know it), temp memory. A SID says itself whether it is a group.
UserGroupName :: proc(id: UserId, group: bool) -> string {
    sid: [USER_ID_MAX]u8 = id.bytes
    name: [256]u16
    name_size: windows.DWORD = len(name)
    domain: [256]u16
    domain_size: windows.DWORD = len(domain)
    use: windows.SID_NAME_USE
    if id.length == 0 || !windows.LookupAccountSidW(nil, &sid[0], &name[0], &name_size, &domain[0], &domain_size, &use) {
        return "unknown"
    }
    text, _ := windows.utf16_to_utf8(name[:name_size], context.temp_allocator)
    return text
}

// The SID as text (`S-1-5-21-...`), for the access list of the pipe; temp memory.
UserIdText :: proc(id: UserId) -> string {
    sid: [USER_ID_MAX]u8 = id.bytes
    wide: windows.LPCWSTR
    if id.length == 0 || !windows.ConvertSidToStringSidW((^windows.SID)(&sid[0]), &wide) {
        return ""
    }
    defer windows.LocalFree(rawptr(wide))
    text, _ := windows.wstring_to_utf8(windows.wstring(wide), -1, context.temp_allocator)
    return text
}

// Who is on the other end of a pipe the server accepted. Called after the client wrote (a named pipe cannot be impersonated before that).
PeerOf :: proc(conn: ^IpcConn, peer: ^Peer) -> bool {
    peer^ = {}
    if !conn.open || !ImpersonateNamedPipeClient(conn.handle) {
        return false
    }
    token: windows.HANDLE
    opened: bool = bool(windows.OpenThreadToken(windows.GetCurrentThread(), windows.TOKEN_QUERY, true, &token))
    RevertToSelf()                                       // before anything else: the server must not go on as the client
    if !opened {
        return false
    }
    defer windows.CloseHandle(token)
    user, ok := TokenRead(token, peer)
    peer.user, peer.known = user, ok
    return ok
}
