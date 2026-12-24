package mux

import "core:fmt"
import "core:mem"
import "core:strings"

SERVER_SESSIONS_MAX :: 32
SERVER_CLIENTS_MAX :: 16

// The sessions of one server (tmux's global `sessions` tree, sorted by name) and what all of them share: the numbers of panes (%N), windows (@N) and sessions
// ($N), the counter of active points, and the global options (`set-option -g`). A session made by `SessionInit` has a server of its own with itself in it.
Server :: struct {
    sessions: [SERVER_SESSIONS_MAX]^Session,              // sorted by name
    count: int,
    environment: Environment,                             // `set-environment -g`
    started: i64,                                        // seconds since 1970
    global: Options,
    next_pane_id: int,
    next_window_id: int,
    next_session_id: int,
    next_point: int,                                      // see Window.points
    client_homes: [SERVER_CLIENTS_MAX]^Session,           // the session each attached client looks at (`session_attached` counts them)
    groups: [SERVER_SESSIONS_MAX]SessionGroup,            // `new-session -t`
    command: []string,                                    // what a new session runs when none was named (a server without sessions has no other source)
    history_lines: int,
    activity: int,                                        // counts the uses of sessions, `Session.activity` is a value of it
    history: [PROMPT_HISTORY_MAX]string,                 // what was typed at command prompts, the oldest first, for all clients
    history_count: int,
    buffers: [PASTE_BUFFERS_MAX]string,                  // what was copied, the newest last
    buffer_count: int,
    buffer_ids: [PASTE_BUFFERS_MAX]int,                  // the number in the name of each, `buffer3`
    buffer_serial: int,
    buffer_times: [PASTE_BUFFERS_MAX]i64,
    buffer_names: [PASTE_BUFFERS_MAX]string,             // `buffer3` for the server's own, else the one given
    buffer_automatic: [PASTE_BUFFERS_MAX]bool,           // the server named it: it counts for `buffer-limit` and can be the top one
    buffer_number: int,                                  // of the next one the server names
    client_views: [SERVER_CLIENTS_MAX]ClientView,        // the terminals of `client_homes`
    client_serial: int,                                  // the last `ClientView.serial` given
    client_offset: [2]int,                               // of that client's window, when it does not fit (`ClientSeen`)
    client_bigger: bool,
    client_size: [2]int,                                 // of that client's terminal, 0 when it is not known
    listing_buffer: int,                                 // the same for `list-buffers`: the index of the buffer + 1
    listing_client: int,                                 // the slot + 1 of the client `list-clients` expands its format for
    detach: [SERVER_CLIENTS_MAX]bool,                    // `detach-client -t`: the daemon sends these away
    access: [ACCESS_MAX]AccessEntry,                     // `server-access` (access.odin)
    access_count: int,
    access_serial: int,                                  // counts the changes: the daemon checks its clients and its listener again
    client_who: [SERVER_CLIENTS_MAX]ClientWho,           // who each client is and its flags, for formats (`client_user`, `client_flags`); the daemon keeps it
    client_seen: int,                                    // the slot + 1 of the client `ClientSeen` served last, for its formats outside of `list-clients`
    socket_path: string,                                 // the pipe or socket the daemon listens on (`#{socket_path}`, what `mux -S` takes)
    lock: [SERVER_CLIENTS_MAX]bool,
    suspend: [SERVER_CLIENTS_MAX]bool,                   // `suspend-client`, as `lock`                      // `lock-client` and its kin: the daemon locks these (`lock.odin`)
    alerts: [ALERTS_MAX]Alert,                           // what `AlertsCheck` found for the clients
    alert_count: int,
    marked: int,                                         // the id of the marked pane and 1, 0: none
    messages: [MESSAGES_MAX]string,                      // what the status line showed, the oldest first (`show-messages`)
    message_times: [MESSAGES_MAX]i64,
    message_count: int,
    jobs: [JOBS_MAX]Job,                                 // programs of `if-shell` and `run-shell` that run beside the server
    format_jobs: [FORMAT_JOBS_MAX]FormatJob,             // the programs of `#()` in formats and what they printed
    hooks: HookQueue,
    hook: ^HookEvent,                                    // the one whose commands are running, for formats
    allocator: mem.Allocator,
    client_table: [KEY_TABLE_NAME_MAX]u8,                // of the client being drawn or served (`ClientSeen`)
    waits: Waits,                                        // `wait-for`
    client_table_length: int,
    client_prefix: bool,                                 // that client is in another table than its default one (tmux's `client_prefix`)
}

PASTE_BUFFERS_MAX :: 50
MESSAGES_MAX :: 100

BufferAdd :: proc(sv: ^Server, text: string, name: string = "") {
    // `buffer-limit` counts the buffers the server named, those with names stay
    limit: int = OptionNumber(&sv.global, "buffer-limit")
    automatic: int
    for own in sv.buffer_automatic[:sv.buffer_count] {
        automatic += 1 if own else 0
    }
    for i := 0; automatic >= max(limit, 1) && i < sv.buffer_count; {
        if sv.buffer_automatic[i] {
            BufferRemove(sv, i)
            automatic -= 1
        } else {
            i += 1
        }
    }
    if sv.buffer_count == PASTE_BUFFERS_MAX {
        BufferRemove(sv, 0)
    }
    sv.buffers[sv.buffer_count] = strings.clone(text, sv.allocator)
    sv.buffer_ids[sv.buffer_count] = sv.buffer_serial
    sv.buffer_times[sv.buffer_count] = Now()
    sv.buffer_automatic[sv.buffer_count] = name == ""
    if name == "" {
        sv.buffer_names[sv.buffer_count] = fmt.aprintf("buffer%d", sv.buffer_number, allocator = sv.allocator)
        sv.buffer_number += 1
    } else {
        sv.buffer_names[sv.buffer_count] = strings.clone(name, sv.allocator)
    }
    sv.buffer_serial += 1
    sv.buffer_count += 1
}

BufferRemove :: proc(sv: ^Server, index: int) {
    delete(sv.buffers[index], sv.allocator)
    delete(sv.buffer_names[index], sv.allocator)
    copy(sv.buffer_names[index:], sv.buffer_names[index + 1:sv.buffer_count])
    copy(sv.buffer_automatic[index:], sv.buffer_automatic[index + 1:sv.buffer_count])
    sv.buffer_names[sv.buffer_count - 1] = ""
    copy(sv.buffers[index:], sv.buffers[index + 1:sv.buffer_count])
    copy(sv.buffer_ids[index:], sv.buffer_ids[index + 1:sv.buffer_count])
    copy(sv.buffer_times[index:], sv.buffer_times[index + 1:sv.buffer_count])
    sv.buffer_count -= 1
}

// The place of a buffer by its name (`buffer3`), -1 when there is none.
BufferFind :: proc(sv: ^Server, name: string) -> int {
    for i in 0 ..< sv.buffer_count {
        if BufferName(sv, i) == name {
            return i
        }
    }
    return -1
}

MessageLog :: proc(sv: ^Server, text: string) {
    // `message-limit` as tmux (older messages go first); the storage is fixed, so more than MESSAGES_MAX are not kept
    limit: int = min(OptionNumber(&sv.global, "message-limit"), MESSAGES_MAX)
    for sv.message_count > 0 && sv.message_count >= limit {
        delete(sv.messages[0], sv.allocator)
        copy(sv.messages[:], sv.messages[1:])
        copy(sv.message_times[:], sv.message_times[1:])
        sv.message_count -= 1
    }
    if limit <= 0 {
        return
    }
    if sv.message_count == MESSAGES_MAX {
        delete(sv.messages[0], sv.allocator)
        copy(sv.messages[:], sv.messages[1:])
        copy(sv.message_times[:], sv.message_times[1:])
        sv.message_count -= 1
    }
    sv.messages[sv.message_count] = strings.clone(text, sv.allocator)
    sv.message_times[sv.message_count] = Now()
    sv.message_count += 1
}

BuffersDestroy :: proc(sv: ^Server) {
    for text, i in sv.buffers[:sv.buffer_count] {
        delete(text, sv.allocator)
        delete(sv.buffer_names[i], sv.allocator)
        sv.buffer_names[i] = ""
    }
    sv.buffer_count = 0
    for text in sv.messages[:sv.message_count] {
        delete(text, sv.allocator)
    }
    sv.message_count = 0
}

ServerInit :: proc(sv: ^Server, allocator: mem.Allocator) {
    sv^ = {allocator = allocator, started = Now()}
    AccessInit(sv)
    OptionsInit(&sv.global, nil, allocator)
    sv.environment.allocator = allocator
}

// The session with this exact name.
ServerFindName :: proc(sv: ^Server, name: string) -> ^Session {
    for i in 0 ..< sv.count {
        if sv.sessions[i].name == name {
            return sv.sessions[i]
        }
    }
    return nil
}

// The session a target names (tmux's `cmd_find_get_session`): `$3` (the number), a name, the start of one name that no other session has, or a glob. Trailing `:`
// is allowed (`s:`).
ServerResolve :: proc(sv: ^Server, target: string) -> (s: ^Session, ok: bool) {
    text: string = strings.trim_suffix(target, ":")
    if text == "" {
        return nil, false
    }
    if text[0] == '$' {
        for i in 0 ..< sv.count {
            if text[1:] == fmt_int(sv.sessions[i].id) {
                return sv.sessions[i], true
            }
        }
        return nil, false
    }
    if found := ServerFindName(sv, text); found != nil {
        return found, true
    }
    for i in 0 ..< sv.count {
        if strings.has_prefix(sv.sessions[i].name, text) {
            if s != nil {
                s = nil
                break                                    // two sessions start like this: look at globs
            }
            s = sv.sessions[i]
        }
    }
    if s != nil {
        return s, true
    }
    for i in 0 ..< sv.count {
        if GlobMatch(text, sv.sessions[i].name, false) {
            if s != nil {
                return nil, false
            }
            s = sv.sessions[i]
        }
    }
    return s, s != nil
}

@(private)
fmt_int :: proc(n: int) -> string {
    buffer: [32]byte
    i: int = len(buffer)
    value: int = n
    if value == 0 {
        return "0"
    }
    for value > 0 {
        i -= 1
        buffer[i] = byte('0' + value % 10)
        value /= 10
    }
    return strings.clone(string(buffer[i:]), context.temp_allocator)
}

// tmux's `session_check_name`: `:` and `.` become `_`; an empty name is no name.
ServerCheckName :: proc(name: string) -> (checked: string, ok: bool) {
    if name == "" {
        return "", false
    }
    bytes: []byte = make([]byte, len(name), context.temp_allocator)
    for i in 0 ..< len(name) {
        bytes[i] = '_' if name[i] == ':' || name[i] == '.' else name[i]
    }
    return string(bytes), true
}

@(private)
ServerInsert :: proc(sv: ^Server, s: ^Session) {
    at: int
    for at < sv.count && sv.sessions[at].name < s.name {
        at += 1
    }
    copy(sv.sessions[at + 1:sv.count + 1], sv.sessions[at:sv.count])
    sv.sessions[at] = s
    sv.count += 1
}

@(private)
ServerRemove :: proc(sv: ^Server, s: ^Session) {
    for i in 0 ..< sv.count {
        if sv.sessions[i] == s {
            copy(sv.sessions[i:sv.count - 1], sv.sessions[i + 1:sv.count])
            sv.count -= 1
            sv.sessions[sv.count] = nil
            return
        }
    }
}

// A new session with one window (`window_name` may be empty). A session without a name is named after its number; an existing name is an error (`reason`).
// What `new-session` says about the session beside its name and size.
SessionSetup :: struct {
    folder: string,                                      // the session's (copied)
    environment: Environment,                            // the session's changes (the strings are taken over)
    start: PaneStart,                                    // of the first pane
    prefix: string,                                      // of a session without a name in a group: `prefix-3`
    join: ^Session,                                      // whose windows it gets instead of one of its own
}

ServerNewSession :: proc(sv: ^Server, name: string, columns: int, rows: int, command: []string, history_lines: int, window_name: string, setup: SessionSetup = {}) -> (s: ^Session, reason: string) {
    setup: SessionSetup = setup
    defer EnvironmentDestroy(&setup.environment)          // empty once the session has it
    if sv.count >= SERVER_SESSIONS_MAX {
        return nil, "too many sessions"
    }
    if name != "" && ServerFindName(sv, name) != nil {
        return nil, "duplicate session"
    }
    s = new(Session, sv.allocator)
    s^ = {columns = columns, rows = rows, command = command, history_lines = history_lines, allocator = sv.allocator, server = sv}
    if name != "" {
        s.name = strings.clone(name, sv.allocator)
    } else {
        for {
            candidate: string = fmt_int(sv.next_session_id)
            if setup.prefix != "" {
                candidate = fmt.tprintf("%s-%d", setup.prefix, sv.next_session_id)
            }
            if ServerFindName(sv, candidate) == nil {
                s.name = strings.clone(candidate, sv.allocator)
                break
            }
            sv.next_session_id += 1                      // tmux takes the next number when the name is in use (the loop of `session_create`)
        }
    }
    s.folder = strings.clone(setup.folder, sv.allocator)
    s.environment = setup.environment
    s.environment.allocator = sv.allocator
    setup.environment.count = 0
    ServerInsert(sv, s)
    if !SessionStart(s, setup.start, setup.join) {
        ServerRemove(sv, s)
        EnvironmentDestroy(&s.environment)
        delete(s.folder, sv.allocator)
        delete(s.name, sv.allocator)
        free(s, sv.allocator)
        return nil, "cannot start the program"
    }
    if window_name != "" {
        s.current.name = strings.clone(window_name, sv.allocator)
    }
    sv.activity += 1
    s.activity = sv.activity
    return s, ""
}

// Renames a session; the list stays sorted.
ServerRename :: proc(sv: ^Server, s: ^Session, name: string) -> string {
    if name == s.name {
        return ""
    }
    if ServerFindName(sv, name) != nil {
        return "duplicate session"
    }
    ServerRemove(sv, s)
    delete(s.name, s.allocator)
    s.name = strings.clone(name, s.allocator)
    ServerInsert(sv, s)
    return ""
}

// The next (or previous) session by name, wrapping; nil when there is none besides this one (tmux's `session_next_session`).
ServerNext :: proc(sv: ^Server, s: ^Session, step: int) -> ^Session {
    for i in 0 ..< sv.count {
        if sv.sessions[i] == s {
            other: ^Session = sv.sessions[(i + step + sv.count) % sv.count]
            return other if other != s else nil
        }
    }
    return nil
}

// The session used most recently besides `s` (what `detach-on-destroy off` falls back to).
ServerNewest :: proc(sv: ^Server, s: ^Session) -> ^Session {
    best: ^Session
    for i in 0 ..< sv.count {
        if sv.sessions[i] != s && (best == nil || sv.sessions[i].activity > best.activity) {
            best = sv.sessions[i]
        }
    }
    return best
}

// Ends a session: its windows, its options, its memory. Clients that had it must be given another one first.
ServerKillSession :: proc(sv: ^Server, s: ^Session) {
    ServerRemove(sv, s)
    GroupLeave(s)
    if s.embedded {
        return                                           // SessionDestroy of the owner does the rest
    }
    SessionDestroy(s)
    free(s, s.allocator)
}

// Ends a session and the rest of its group: what happens when one of them has no window left.
ServerKillGroup :: proc(sv: ^Server, s: ^Session) {
    members, count := GroupMembers(s)
    for member in members[:count] {
        ServerKillSession(sv, member)
    }
}

ServerDestroy :: proc(sv: ^Server) {
    FormatJobsDestroy(sv)
    for sv.count > 0 {
        s: ^Session = sv.sessions[sv.count - 1]
        if s.embedded {
            sv.count -= 1
            continue
        }
        ServerKillSession(sv, s)
    }
    JobsDestroy(sv)                                      // after the panes: their pipes are closed
    WaitsDestroy(sv)
    PromptHistorySave(sv)
    OptionsDestroy(&sv.global)
    EnvironmentDestroy(&sv.environment)
    PromptHistoryDestroy(sv)
    BuffersDestroy(sv)
}
