#+build !js
// Remote control of a device. A person starts amsg on a device (a server, a laptop elsewhere, headless with `--headless`) and gives a member
// of the channel control of it: `--remote bob` (or `--remote bob` on the command line, any number of times; `--remote all` trusts every member, for a
// device that several agents drive, each under its own name). Bob can then
//   - run shell commands there: `--run alice <command>` (his agent: the run tool), one at a time per member (REMOTE_JOBS members at once), 60 s at
//     most, the end of the output comes back;
//   - talk to the agent of that device with the authority of the person: his private messages (and those of his agent) reach it as "[remote bob] ...".
// `--remote_disable [bob]` takes it back, and bob is told. What keeps this from being a hole:
//   - only the person of the device grants it, to one named member at a time; the grant belongs to the member id, so it ends when he leaves, and
//     a member that arrives later with the same name gets nothing (the exception is `--remote NAME` on the command line, for a device without
//     a keyboard: that name is trusted whenever it joins, so the channel needs a password then, see tool/amsg; a pasted code without the password
//     does not get in);
//   - who sent a frame is checked by the host of the channel (a guest cannot speak as another), and the device checks the grant on every command;
//   - one command at a time, killed after a time limit or when its output grows too large, one line, no control characters, run in a private
//     folder, with no input (stdin is closed), and every command is shown on the device's screen before it runs;
//   - the output that comes back is cleaned of control characters (a hostile device cannot write into the terminal of the one who asked).
// The command runs with the rights of the user that started amsg: that is what is granted. Nothing here limits what the command may do.
package ai_messaging

import "core:crypto"
import "core:fmt"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "core:unicode/utf8"

REMOTE_NAMES :: 8                        // names that are trusted whenever they join (the command line)
REMOTE_ALL :: "all"                      // the standing name that trusts every member of the channel (a reserved word: nobody is called that)
REMOTE_JOBS :: 8                         // commands that run at once, one per member (several agents drive one device)
REMOTE_TIMEOUT_MS :: 60000
REMOTE_FILE_MAX :: 4 * 1024 * 1024       // a command that writes more than this is stopped

RemoteJob :: struct {
    using shell: ShellJob,
    member: u8,                          // who asked
}

Remote :: struct {
    allowed: [MAX_MEMBERS]bool,          // members that may control THIS device
    given: [MAX_MEMBERS]bool,            // members whose device I may control
    names: [REMOTE_NAMES][NAME_MAX]byte,
    name_lengths: [REMOTE_NAMES]int,
    name_count: int,
    folder: string,                      // private folder of the commands (made at the first one)
    jobs: [REMOTE_JOBS]RemoteJob,        // one running command per member at most
    next_job: u32,
    asked_job: [MAX_MEMBERS]u32,         // the job I asked of that member and wait for (0 = none)
    by_agent: [MAX_MEMBERS]bool,         // my agent asked it: the result is passed to it
    output: [MAX_MEMBERS][REMOTE_OUT_MAX]byte,
    output_length: [MAX_MEMBERS]int,
}

// ---------------------------------------------------------------------------------------------------------------- granting

// `--remote NAME`: the member may control this device from now on, until `--remote_disable` or until he leaves. He is told.
RemoteGrant :: proc(s: ^Session, name: string, now_ms: i64) -> (message: string, ok: bool) {
    if strings.equal_fold(strings.trim_space(name), REMOTE_ALL) {
        return RemoteGrantAll(s, now_ms)
    }
    member: u8 = SessionMemberOf(s, name)
    if member == UNKNOWN_ID {
        return fmt.tprintf("no member called %s (see --who)", strings.trim_space(name)), false
    }
    who: string = MessengerName(s.m, member)
    if s.remote.allowed[member] {
        return fmt.tprintf("%s has remote access already (--remote_disable %s takes it back)", who, who), true
    }
    if !MessengerSendRemoteGrant(s.m, member, true, now_ms) {
        return "not sent (not connected yet?)", false
    }
    s.remote.allowed[member] = true
    return fmt.tprintf("%s may now run commands on this device and talk to its agent as you. --remote_disable %s takes it back", who, who), true
}

// `--remote all`: every member that is here now and every one that joins later (several agents that drive one device, each under its own name).
// Only for a channel with a password: the password is what keeps strangers out of the channel.
@(private)
RemoteGrantAll :: proc(s: ^Session, now_ms: i64) -> (message: string, ok: bool) {
    if s.m.config.password == "" {
        return "--remote all needs a group with a password: without one, anybody who finds the group could control this device", false
    }
    if !RemoteNameListed(s, REMOTE_ALL) {
        RemoteSetNames(s, REMOTE_ALL)
    }
    count: int
    for id in 0 ..< MAX_MEMBERS {
        member: u8 = u8(id)
        if member == MessengerSelf(s.m) || s.remote.allowed[id] || MessengerName(s.m, member) == "" {
            continue
        }
        if MessengerSendRemoteGrant(s.m, member, true, now_ms) {
            s.remote.allowed[id] = true
            count += 1
        }
    }
    return fmt.tprintf("every member of the channel may now run commands on this device (%d here now, the others when they join). --remote_disable takes it back from all", count), true
}

// `--remote_disable [NAME]`: takes the access back from one member, or from all, and tells them.
RemoteDisable :: proc(s: ^Session, name: string, now_ms: i64) -> (message: string, ok: bool) {
    wanted: string = strings.trim_space(name)
    if wanted == "" {
        count: int
        for id in 0 ..< MAX_MEMBERS {
            if s.remote.allowed[id] {
                RemoteRevoke(s, u8(id), now_ms)
                count += 1
            }
        }
        s.remote.name_count = 0
        if count == 0 {
            return "nobody has remote access to this device", true
        }
        return fmt.tprintf("remote access ended for %d member(s): they were told", count), true
    }
    forgot: bool = RemoteForgetName(s, wanted)
    member: u8 = SessionMemberOf(s, wanted)
    if member == UNKNOWN_ID || !s.remote.allowed[member] {
        if forgot {
            return fmt.tprintf("%s is not trusted for remote access any more", wanted), true
        }
        return fmt.tprintf("%s has no remote access", wanted), false
    }
    RemoteRevoke(s, member, now_ms)
    return fmt.tprintf("%s has no remote access any more: they were told", MessengerName(s.m, member)), true
}

@(private)
RemoteRevoke :: proc(s: ^Session, member: u8, now_ms: i64) {
    s.remote.allowed[member] = false
    RemoteForgetName(s, MessengerName(s.m, member))
    RemoteKill(s, member)
    MessengerSendRemoteGrant(s.m, member, false, now_ms)
}

// The names of the command line (`--remote NAME`): comma separated, kept by this session.
RemoteSetNames :: proc(s: ^Session, names: string) {
    for part in strings.split(names, ",", context.temp_allocator) {
        name: string = strings.trim_space(part)
        if name != "" && s.remote.name_count < REMOTE_NAMES {
            s.remote.name_lengths[s.remote.name_count] = copy(s.remote.names[s.remote.name_count][:], name)
            s.remote.name_count += 1
        }
    }
}

// The names of the standing grants, comma separated (temp memory): what the settings page shows.
RemoteNames :: proc(s: ^Session) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< s.remote.name_count {
        if i > 0 {
            strings.write_string(&out, ", ")
        }
        strings.write_string(&out, string(s.remote.names[i][:s.remote.name_lengths[i]]))
    }
    return strings.to_string(out)
}

// Replaces the standing grants while running: the access of everybody goes back first, then the names listed get it (the ones that are here now
// at once, the others when they join).
RemoteNamesSet :: proc(s: ^Session, names: string, now_ms: i64) {
    RemoteDisable(s, "", now_ms)
    RemoteSetNames(s, names)
    for i in 0 ..< s.remote.name_count {
        name: string = string(s.remote.names[i][:s.remote.name_lengths[i]])
        if SessionMemberOf(s, name) != UNKNOWN_ID {
            RemoteGrant(s, name, now_ms)
        }
    }
}

@(private)
RemoteNameListed :: proc(s: ^Session, name: string) -> bool {
    for i in 0 ..< s.remote.name_count {
        listed: string = string(s.remote.names[i][:s.remote.name_lengths[i]])
        if strings.equal_fold(listed, name) || strings.equal_fold(listed, REMOTE_ALL) {
            return true
        }
    }
    return false
}

@(private)
RemoteForgetName :: proc(s: ^Session, name: string) -> bool {
    for i in 0 ..< s.remote.name_count {
        if strings.equal_fold(string(s.remote.names[i][:s.remote.name_lengths[i]]), name) {
            last: int = s.remote.name_count - 1
            s.remote.names[i] = s.remote.names[last]
            s.remote.name_lengths[i] = s.remote.name_lengths[last]
            s.remote.name_count -= 1
            return true
        }
    }
    return false
}

// ---------------------------------------------------------------------------------------------------------------- events of the channel

// A member of a listed name arrived: the access is his without anybody typing anything (a device without a keyboard).
RemoteOnJoin :: proc(s: ^Session, member: u8, name: string, now_ms: i64) {
    if int(member) >= MAX_MEMBERS || member == MessengerSelf(s.m) || !RemoteNameListed(s, name) {
        return
    }
    if s.embed.has_key {
        EmbedChallenge(s, member)        // the name is not enough here: the grant follows their proof
        return
    }
    RemoteGrantListed(s, member, name, now_ms)
}

RemoteGrantListed :: proc(s: ^Session, member: u8, name: string, now_ms: i64) {
    if MessengerSendRemoteGrant(s.m, member, true, now_ms) {
        s.remote.allowed[member] = true
        SessionNote(s, .INFO, fmt.tprintf("%s joined and has remote access to this device (it was granted on the command line)", name))
    }
}

// A member left: nothing that was his stays (an id can be given to somebody else).
RemoteOnLeft :: proc(s: ^Session, member: u8) {
    if int(member) >= MAX_MEMBERS {
        return
    }
    s.remote.allowed[member] = false
    s.remote.given[member] = false
    s.remote.asked_job[member] = 0
    s.remote.output_length[member] = 0
    RemoteKill(s, member)
}

// Somebody gave me access to their device, or took it back.
RemoteOnGrant :: proc(s: ^Session, event: ^Event) {
    if int(event.member) >= MAX_MEMBERS || event.member == MessengerSelf(s.m) {
        return
    }
    name: string = MessengerName(s.m, event.member)
    s.remote.given[event.member] = event.ok
    if event.ok {
        SessionNote(s, .INFO, fmt.tprintf("%s gave you remote control of their device: --run %s <command> runs a command there, and what you send to them privately reaches their agent as an order", name, name))
        InboxAdd(s, fmt.tprintf("* %s gave you remote control of their device", name))
    } else {
        s.remote.asked_job[event.member] = 0
        SessionNote(s, .INFO, fmt.tprintf("%s took back your remote control of their device", name))
        InboxAdd(s, fmt.tprintf("* %s took back your remote control of their device", name))
    }
}

// ---------------------------------------------------------------------------------------------------------------- asking: the side that controls

// `--run NAME command` (and the run tool of the agent): the command goes to that member's device when they gave this member access.
RemoteRun :: proc(s: ^Session, name: string, command: string, by_agent: bool, now_ms: i64) -> (message: string, ok: bool) {
    member: u8 = SessionMemberOf(s, name)
    if member == UNKNOWN_ID {
        return fmt.tprintf("no member called %s (see who)", strings.trim_space(name)), false
    }
    who: string = MessengerName(s.m, member)
    if !s.remote.given[member] {
        return fmt.tprintf("%s has not given you remote control (they type --remote %s on their device)", who, MessengerName(s.m, MessengerSelf(s.m))), false
    }
    text: string = strings.trim_space(command)
    if text == "" {
        return "no command", false
    }
    if len(text) > REMOTE_COMMAND_MAX {
        return fmt.tprintf("the command is too long (%d bytes, at most %d)", len(text), REMOTE_COMMAND_MAX), false
    }
    if !RemoteCommandValid(text) {
        return "a command is one line without control characters", false
    }
    next: u32 = s.remote.next_job + 1
    if !MessengerSendRemoteRun(s.m, member, next, text, now_ms) {
        return "not sent", false
    }
    s.remote.next_job = next
    s.remote.asked_job[member] = next
    s.remote.by_agent[member] = by_agent
    s.remote.output_length[member] = 0
    return fmt.tprintf("sent to %s (job %d): the output comes back when it ends", who, next), true
}

// One line of printable text.
RemoteCommandValid :: proc(text: string) -> bool {
    for c in transmute([]byte)text {
        if c < 32 && c != '\t' || c == 127 {
            return false
        }
    }
    return true
}

// Output of a command I asked for: in pieces, the last one carries the exit code. Only the job I wait for from that member counts.
RemoteOnOutput :: proc(s: ^Session, event: ^Event) {
    member: u8 = event.member
    if int(member) >= MAX_MEMBERS || s.remote.asked_job[member] == 0 || s.remote.asked_job[member] != event.job {
        return
    }
    piece: string = RemoteClean(EventText(event))
    length: ^int = &s.remote.output_length[member]
    length^ += copy(s.remote.output[member][length^:], piece)
    if event.more {
        return
    }
    output: string = string(s.remote.output[member][:length^])
    length^ = 0
    s.remote.asked_job[member] = 0
    name: string = MessengerName(s.m, member)
    result: string = fmt.tprintf("[run %s] exit %d%s", name, event.exit_code, fmt.tprintf(":\n%s", strings.trim_right_space(output)) if strings.trim_space(output) != "" else "")
    // the screen note has a size limit: long output goes in pieces
    rest: string = result
    for rest != "" {
        cut: int = min(len(rest), SESSION_OUT_MAX - 100)
        for cut > 0 && cut < len(rest) && rest[cut] & 0xC0 == 0x80 {
            cut -= 1
        }
        SessionNote(s, .NOTE if s.remote.by_agent[member] else .INFO, rest[:cut])
        rest = rest[cut:]
    }
    InboxAdd(s, result)
    if s.remote.by_agent[member] {
        SessionToAgent(s, result)
    }
}

// ---------------------------------------------------------------------------------------------------------------- running: the device

// A command arrived. It runs only for a member that was granted, and only when no other command is running.
RemoteOnRun :: proc(s: ^Session, event: ^Event, now_ms: i64) {
    member: u8 = event.member
    command: string = EventText(event)
    if int(member) >= MAX_MEMBERS || !s.remote.allowed[member] {
        SessionNote(s, .INFO, fmt.tprintf("%s asked to run a command here and has no remote access: refused", MessengerName(s.m, member)))
        MessengerSendRemoteOut(s.m, member, event.job, "this device did not give you remote access", -1, now_ms)
        return
    }
    if RemoteJobOf(s, member) >= 0 {
        MessengerSendRemoteOut(s.m, member, event.job, "busy: your previous command is still running on this device", -1, now_ms)
        return
    }
    if RemoteJobFree(s) < 0 {
        MessengerSendRemoteOut(s.m, member, event.job, fmt.tprintf("busy: %d commands of other members are running on this device (%s)", REMOTE_JOBS, RemoteJobHolders(s)), -1, now_ms)
        return
    }
    if !RemoteCommandValid(command) || command == "" {
        MessengerSendRemoteOut(s.m, member, event.job, "a command is one line without control characters", -1, now_ms)
        return
    }
    reason: string = RemoteStart(s, member, event.job, command, now_ms)
    if reason != "" {
        MessengerSendRemoteOut(s.m, member, event.job, reason, -1, now_ms)
    }
}

// Starts the command with its output in a file of the private folder. "" when it runs, else why not.
@(private)
RemoteStart :: proc(s: ^Session, member: u8, job: u32, command: string, now_ms: i64) -> string {
    SessionNote(s, .INFO, fmt.tprintf("remote: %s runs: %s", MessengerName(s.m, member), command))
    LogRecord(&s.log, now_ms, "r", fmt.tprintf("%d", member), fmt.tprintf("%d", job), command)
    slot: int = RemoteJobFree(s)
    if slot < 0 {
        return "busy: no free place for a command on this device"
    }
    reason: string = ShellStart(s, &s.remote.jobs[slot].shell, s.config.remote_dir, RemoteJobTag(slot), command, now_ms)
    if reason == "" {
        s.remote.jobs[slot].member = member
        s.remote.jobs[slot].id = job
    }
    return reason
}

// The place of the running command of a member, -1 when it has none.
RemoteJobOf :: proc(s: ^Session, member: u8) -> int {
    for &job, slot in s.remote.jobs {
        if job.active && job.member == member {
            return slot
        }
    }
    return -1
}

@(private)
RemoteJobFree :: proc(s: ^Session) -> int {
    for &job, slot in s.remote.jobs {
        if !job.active {
            return slot
        }
    }
    return -1
}

// Who holds the places, for the message of a full device (temp memory).
@(private)
RemoteJobHolders :: proc(s: ^Session) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for &job in s.remote.jobs {
        if job.active {
            if strings.builder_len(out) > 0 {
                strings.write_string(&out, ", ")
            }
            strings.write_string(&out, MessengerName(s.m, job.member))
        }
    }
    return strings.to_string(out)
}

// The output file of a place: every place has its own, so commands that run at once never share one.
@(private)
RemoteJobTag :: proc(slot: int) -> string {
    return fmt.tprintf("job%d", slot)
}

// A command in the system's shell, its output into "<tag>.txt" of the private folder. "" when it runs, else why not.
ShellStart :: proc(s: ^Session, job: ^ShellJob, working_dir: string, tag: string, command: string, now_ms: i64) -> string {
    if !RemoteFolderMake(s) {
        return "this device cannot make a private folder for the command"
    }
    arguments: [3]string
    when ODIN_OS == .Windows {
        // a script file: cmd has its own idea of quotes, which a command line built from arguments cannot satisfy
        script: string = fmt.tprintf("%s/%s.cmd", s.remote.folder, tag)
        lines, _ := strings.replace_all(command, "\r\n", "\n", context.temp_allocator)
        lines, _ = strings.replace_all(lines, "\n", "\r\n", context.temp_allocator)
        if os.write_entire_file(script, fmt.tprintf("@echo off\r\n%s\r\n", lines)) != nil {
            return "cannot write the command to a file"
        }
        arguments = {"cmd", "/c", script}
    } else {
        arguments = {"sh", "-c", command}
    }
    environment, _ := os.environ(context.temp_allocator)
    clean: [dynamic]string
    clean.allocator = context.temp_allocator
    for variable in environment {
        if !SecretVariable(variable) {
            append(&clean, variable)
        }
    }
    // like the agent: nobody else may start a process while this one inherits its handles (agent_spawn_mutex). The file must be inheritable
    // (on Windows a handle that is not is invalid in the child: its output would be lost)
    sync.mutex_lock(&agent_spawn_mutex)
    out, open_error := os.open(fmt.tprintf("%s/%s.txt", s.remote.folder, tag), {.Write, .Create, .Trunc, .Inheritable}, {.Read_User, .Write_User})
    if open_error != nil {
        sync.mutex_unlock(&agent_spawn_mutex)
        return "cannot make the output file"
    }
    tree: ShellTree
    start_error: os.Error = ShellTreeStart(&tree, arguments[:], clean[:], working_dir, out)
    sync.mutex_unlock(&agent_spawn_mutex)
    os.close(out)
    if start_error != nil {
        return fmt.tprintf("cannot start the command (%v)", start_error)
    }
    job^ = {active = true, tree = tree, started_ms = now_ms}
    return ""
}

// Has the command ended, run too long, or written too much? When done: the end of its output, cleaned, `output_max` bytes at most.
ShellPoll :: proc(s: ^Session, job: ^ShellJob, tag: string, limit_ms: i64, output_max: int, now_ms: i64) -> (done: bool, exit_code: i32, text: string) {
    if !job.active {
        return
    }
    output_path: string = fmt.tprintf("%s/%s.txt", s.remote.folder, tag)
    ended, code := ShellTreeEnded(&job.tree)
    stopped: string
    if ended {
        exit_code = code
    } else {
        info, stat_error := os.stat(output_path, context.temp_allocator)
        switch {
        case now_ms - job.started_ms > limit_ms:
            stopped = fmt.tprintf("(stopped: it ran longer than %d s)", limit_ms / 1000)
        case stat_error == nil && info.size > REMOTE_FILE_MAX:
            stopped = "(stopped: it wrote too much)"
        case:
            return
        }
        ShellTreeKill(&job.tree)
        exit_code = -1
    }
    job.active = false
    done = true
    // the end of the output is what counts
    if file, open_error := os.open(output_path, {.Read}); open_error == nil {
        size, _ := os.file_size(file)
        take: i64 = min(size, i64(output_max))
        buffer: []byte = make([]byte, int(take), context.temp_allocator)
        count, _ := os.read_at(file, buffer, size - take)
        os.close(file)
        text = RemoteClean(string(buffer[:count]))
        if size > take {
            text = fmt.tprintf("(output cut: only the end follows)\n%s", text)
        }
    }
    os.remove(output_path)
    if stopped != "" {
        text = fmt.tprintf("%s\n%s", strings.trim_right_space(text), stopped)
    }
    return
}

// Stops a running command, with everything it started, and forgets it.
ShellKill :: proc(s: ^Session, job: ^ShellJob, tag: string) {
    if !job.active {
        return
    }
    ShellTreeKill(&job.tree)
    job.active = false
    os.remove(fmt.tprintf("%s/%s.txt", s.remote.folder, tag))
}

// Folders of earlier programs that were killed, not closed (RemoteShutdown removes the own one), are older than this when nobody uses them: a
// running program touches its folder with every command, and makes it again when it is gone.
REMOTE_FOLDER_STALE_DAYS :: 2

// Removes the `amsg_remote_*` folders in `base` that nothing changed in for `max_age`.
RemoteFoldersClean :: proc(base: string, max_age: time.Duration) -> int {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    entries, error := os.read_all_directory_by_path(base, context.temp_allocator)
    if error != nil {
        return 0
    }
    removed: int
    for entry in entries {
        if entry.type == .Directory && strings.has_prefix(entry.name, "amsg_remote_") && time.since(entry.modification_time) > max_age {
            if os.remove_all(entry.fullpath) == nil {
                removed += 1
            }
        }
    }
    return removed
}

@(private)
RemoteFolderMake :: proc(s: ^Session) -> bool {
    if s.remote.folder != "" {
        // swept away by somebody else's cleaning after a long quiet time: make it again
        return os.exists(s.remote.folder) || os.make_directory_all(s.remote.folder, {.Read_User, .Write_User, .Execute_User}) == nil
    }
    base, _ := os.temp_directory(context.temp_allocator)
    base = strings.trim_right(base, "/\\")
    RemoteFoldersClean(base, REMOTE_FOLDER_STALE_DAYS * 24 * time.Hour)
    random: [4]byte
    crypto.rand_bytes(random[:])
    folder: string = fmt.aprintf("%s/amsg_remote_%x", base, string(random[:]))
    if !os.exists(folder) && os.make_directory_all(folder, {.Read_User, .Write_User, .Execute_User}) != nil {
        delete(folder)
        return false
    }
    s.remote.folder = folder
    return true
}

@(test)
RemoteFoldersCleanTest :: proc(t: ^testing.T) {
    base, _ := os.temp_directory(context.temp_allocator)
    root: string = fmt.tprintf("%s/amsg_clean_test_%d", strings.trim_right(base, "/\\"), os.get_pid())
    testing.expect(t, os.make_directory_all(root) == nil || os.exists(root))
    defer os.remove_all(root)
    old_folder: string = fmt.tprintf("%s/amsg_remote_old", root)
    new_folder: string = fmt.tprintf("%s/amsg_remote_new", root)
    other: string = fmt.tprintf("%s/other_old", root)
    for path in ([]string{old_folder, new_folder, other}) {
        testing.expect(t, os.make_directory_all(path) == nil || os.exists(path))
    }
    long_ago: time.Time = time.time_add(time.now(), -10 * 24 * time.Hour)
    testing.expect(t, os.change_times(old_folder, long_ago, long_ago) == nil)
    testing.expect(t, os.change_times(other, long_ago, long_ago) == nil)
    testing.expect_value(t, RemoteFoldersClean(root, REMOTE_FOLDER_STALE_DAYS * 24 * time.Hour), 1)
    testing.expect(t, !os.exists(old_folder), "an old scratch folder is removed")
    testing.expect(t, os.exists(new_folder), "a fresh one stays (somebody may use it)")
    testing.expect(t, os.exists(other), "a folder of another name is never touched")
}

// Stops the command of a member, if one runs.
@(private)
RemoteKill :: proc(s: ^Session, member: u8) {
    if slot: int = RemoteJobOf(s, member); slot >= 0 {
        ShellKill(s, &s.remote.jobs[slot].shell, RemoteJobTag(slot))
    }
}

// Every frame: the commands of remote members.
RemoteUpdate :: proc(s: ^Session, now_ms: i64) {
    limit: i64 = s.config.remote_timeout_ms if s.config.remote_timeout_ms > 0 else REMOTE_TIMEOUT_MS
    for &job, slot in s.remote.jobs {
        done, exit_code, text := ShellPoll(s, &job.shell, RemoteJobTag(slot), limit, REMOTE_OUT_MAX, now_ms)
        if !done {
            continue
        }
        SessionNote(s, .NOTE, fmt.tprintf("remote: the command of %s ended (exit %d)", MessengerName(s.m, job.member), exit_code))
        LogRecord(&s.log, now_ms, "R", fmt.tprintf("%d", job.member), fmt.tprintf("%d", job.id), fmt.tprintf("exit %d", exit_code))
        MessengerSendRemoteOut(s.m, job.member, job.id, text, exit_code, now_ms)
    }
}

// The program ends: nothing keeps running, the folder goes, those who had access are told.
RemoteShutdown :: proc(s: ^Session, now_ms: i64) {
    for &job, slot in s.remote.jobs {
        ShellKill(s, &job.shell, RemoteJobTag(slot))
    }
    for id in 0 ..< MAX_MEMBERS {
        if s.remote.allowed[id] {
            MessengerSendRemoteGrant(s.m, u8(id), false, now_ms)
            s.remote.allowed[id] = false
        }
    }
    if s.remote.folder != "" {
        os.remove_all(s.remote.folder)
        delete(s.remote.folder)
        s.remote.folder = ""
    }
}

// Text that is safe to show: control characters (escape sequences of a terminal, ...) and bytes that are not UTF-8 become "?" (temp allocator).
RemoteClean :: proc(text: string) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    rest: string = text
    for len(rest) > 0 {
        r, width := utf8.decode_rune_in_string(rest)
        switch {
        case r == utf8.RUNE_ERROR && width <= 1:
            strings.write_byte(&builder, '?')
        case r == '\n' || r == '\t':
            strings.write_rune(&builder, r)
        case r == '\r':
        case r < 32 || r == 127 || r >= 0x80 && r < 0xA0 || r == 0x2028 || r == 0x2029 || r >= 0x202A && r <= 0x202E || r >= 0x2066 && r <= 0x2069:
            strings.write_byte(&builder, '?')            // controls, and the characters that reorder text on a screen
        case:
            strings.write_rune(&builder, r)
        }
        rest = rest[width:]
    }
    return strings.to_string(builder)
}

// The same for text that has to stay one line.
RemoteCleanLine :: proc(text: string) -> string {
    cleaned, _ := strings.replace_all(RemoteClean(text), "\n", " ", context.temp_allocator)
    return cleaned
}

// A command and what it started are one thing: all of it goes when it is stopped or when this program dies, and what it left running when
// it ended by itself stays. (Killing the shell alone would pass none of the first two.)
@(test)
ShellTreeTest :: proc(t: ^testing.T) {
    s: ^Session = new(Session)
    defer free(s)
    testing.expect(t, RemoteFolderMake(s))
    testing.expect(t, !strings.contains_any(s.remote.folder[strings.last_index_byte(s.remote.folder, '/'):], " [],"), s.remote.folder)
    defer {
        os.remove_all(s.remote.folder)
        delete(s.remote.folder)
    }
    // a program the command starts: says it is up, and some seconds later that it was still there
    command :: proc(folder: string, name: string, background: bool) -> string {
        marker: string = fmt.tprintf("%s/%s", folder, name)
        when ODIN_OS == .Windows {
            path, _ := strings.replace_all(marker, "/", "\\", context.temp_allocator)
            return fmt.tprintf("%scmd /c \"echo up> %s.up & ping -n 4 127.0.0.1 >nul & echo late> %s\"", "start /b " if background else "", path, path)
        } else {
            return fmt.tprintf("sh -c 'echo up > %s.up; sleep 3; echo late > %s' >/dev/null 2>&1 %s", marker, marker, "&" if background else "; true")
        }
    }
    up :: proc(folder: string, name: string) -> bool {
        path: string = fmt.tprintf("%s/%s.up", folder, name)
        for start := time.tick_now(); time.tick_since(start) < 10 * time.Second; {
            if os.exists(path) {
                return true
            }
            time.sleep(10 * time.Millisecond)
        }
        return false
    }
    stopped, orphaned, left: ShellJob
    testing.expect_value(t, ShellStart(s, &stopped, ".", "stopped", command(s.remote.folder, "stopped", false), 0), "")
    testing.expect_value(t, ShellStart(s, &orphaned, ".", "orphaned", command(s.remote.folder, "orphaned", false), 0), "")
    testing.expect_value(t, ShellStart(s, &left, ".", "left", command(s.remote.folder, "left", true), 0), "")
    testing.expect(t, up(s.remote.folder, "stopped") && up(s.remote.folder, "orphaned") && up(s.remote.folder, "left"))
    ShellKill(s, &stopped, "stopped")
    ShellTreeAbandon(&orphaned.tree)
    for start := time.tick_now(); left.active && time.tick_since(start) < 10 * time.Second; {
        ShellPoll(s, &left, "left", 60000, 1000, 0)
        time.sleep(10 * time.Millisecond)
    }
    testing.expect(t, !left.active)
    time.sleep(5 * time.Second)
    testing.expect(t, !os.exists(fmt.tprintf("%s/stopped", s.remote.folder)), "what a stopped command had started ran on")
    testing.expect(t, !os.exists(fmt.tprintf("%s/orphaned", s.remote.folder)), "the command ran on after its program was gone")
    testing.expect(t, os.exists(fmt.tprintf("%s/left", s.remote.folder)), "what an ended command left running was stopped")
    ShellKill(s, &orphaned, "orphaned")
}
