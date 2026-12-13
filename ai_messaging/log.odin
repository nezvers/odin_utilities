// The log of one amsg instance: everything it says, hears, is told and does, one line per record, small on disk, and traceable between instances.
// Each instance writes its own file, so several on one device never share anything (no locking); `tool/logview` merges files and follows a
// message from the one that sent it to the ones that heard it and on to what their agents did with it.
//
// File: a series of gzip members (the BGZF layout: a member holds the size of the member in a header field, so a reader can skip or split them,
// and plain `zcat file` reads the whole file). A member holds up to LOG_BLOCK bytes of text and is written when it is full, LOG_FLUSH_MS after
// its first record, or when the program ends: a crash loses at most the last block. After LOG_ROTATE bytes of text a new file (the next part) starts.
//
// The text: the first line of each file is the header
//     #amsglog TAB 1 TAB <instance hex> TAB <pid> TAB <start, unix ms> TAB <channel> TAB <name> TAB <part>
// and then one record per line, fields separated by a TAB:
//     <ms after the previous record> TAB <kind> TAB <who> TAB <ref> TAB <text>
// The text escapes only \ (as \\), newline (\n), carriage return (\r) and TAB (\t), so every record is one line and `split on TAB, 5 parts`
// parses it. Names are written once (kind @, who = member id, text = name), not on every line.
//
//   kind  who                ref            text
//   @     member id          -              the name of that member (again when the id gets another member)
//   I     member id          -              the instance (hex) of that member's program: what makes refs global
//   j / l member id          -              joined / left (the name is in the @ record before it)
//   g / p sender id (+"a")   sender.seq     a group / private message heard ("a": said by the sender's agent)
//   G / P * or receiver id   my.seq         a group / private message sent by the person at this keyboard
//   GA/PA * or receiver@turn my.seq         the same, sent by this instance's agent during that turn
//   c     -                  -              a command typed at this terminal (--spawn, --run, ...; messages to a member or the group are G / P)
//   u     my id              my.seq         a line typed to the private agent (text as typed)
//   i     my id              turn           a message handed to the agent that starts its turn: text "@sender.seq" when the message is logged
//                                           (g, p, u) elsewhere, else the text itself (idle report, spawn notice, command result)
//   a / t / e / d  my id     turn           the agent's reply / tool call / tool error / end of the turn (text: cost in USD, seconds, ok|error)
//   k     my id              turn           the tokens of that turn, written just before its d: text "input output cache_read cache_write" (a reader that does not know k skips it)
//   x     member id          -              a file or folder transfer: offered / done / failed
//   n     -                  -              something the program reported (agent started, remote command run, errors, ...)
// A ref "m.seq" means message number seq of the instance of member m: with the I records it becomes the global id "<instance>:<seq>".
package ai_messaging

import "core:compress/deflate"
import "core:crypto"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:time"
import "core:testing"
import p2p "../peer_to_peer"

LOG_BLOCK :: 48 * 1024
LOG_FLUSH_MS :: 10000                    // a program that is killed (a headless device) loses what is younger than this
LOG_ROTATE :: 8 * 1024 * 1024
LOG_TEXT_MAX :: 4000                     // longer text is cut (and says by how much)
LOG_VERSION :: 1

Log :: struct {
    enabled: bool,
    file: ^os.File,
    stem: string,                        // "<dir>/<channel>.<name>.<pid>.<instance>": the part number and the extension follow
    header_tail: string,                 // "<channel> TAB <name>" for the header of every part
    instance: u32,
    seq: u32,                            // messages numbered by this instance
    part: int,
    last_ms: i64,                        // time of the last record (the records hold the difference)
    block: [LOG_BLOCK]byte,
    block_length: int,
    block_since_ms: i64,
    raw_total: int,                      // text written to the current part
    packed: [dynamic]u8,
    named: [MAX_MEMBERS][NAME_MAX]byte,
    named_length: [MAX_MEMBERS]int,
    known_instance: [MAX_MEMBERS]u32,
    turn: [24]byte,                      // see LogSetTurn
    turn_length: int,
    rotate_at: int,                      // text per part before the next one starts (0 = LOG_ROTATE)
}

// Opens the log of this instance in `dir`. The file is for its owner only. False: no folder, no file (the program goes on without a log).
LogOpen :: proc(l: ^Log, dir: string, channel: string, name: string, now_ms: i64) -> (path: string, ok: bool) {
    l^ = {}
    // POSIX answers .Exist for a folder that is there already, Windows answers nil
    if !os.exists(dir) && os.make_directory_all(dir, {.Read_User, .Write_User, .Execute_User}) != nil {
        return "", false
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    l.instance = u32(random[0]) << 24 | u32(random[1]) << 16 | u32(random[2]) << 8 | u32(random[3])
    safe :: proc(text: string) -> string {
        builder: strings.Builder
        strings.builder_init(&builder, context.temp_allocator)
        for c in transmute([]byte)text {
            strings.write_byte(&builder, c if c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '-' || c == '_' else '_')
        }
        return strings.to_string(builder)
    }
    l.stem = fmt.aprintf("%s/%s.%s.%d.%08x", strings.trim_right(dir, "/\\"), safe(channel), safe(name), os.get_pid(), l.instance)
    l.header_tail = fmt.aprintf("%s\t%s", LogEscape(channel), LogEscape(name))
    l.last_ms = now_ms
    if !LogPart(l, now_ms) {
        delete(l.stem)
        delete(l.header_tail)
        l^ = {}
        return "", false
    }
    l.enabled = true
    return fmt.tprintf("%s.%d.amsglog.gz", l.stem, l.part), true
}

// Starts the next file of this instance (the first one at the open).
@(private)
LogPart :: proc(l: ^Log, now_ms: i64) -> bool {
    if l.file != nil {
        os.close(l.file)
        l.file = nil
    }
    l.part += 1
    file, error := os.open(fmt.tprintf("%s.%d.amsglog.gz", l.stem, l.part), {.Write, .Create, .Trunc}, {.Read_User, .Write_User})
    if error != nil {
        return false
    }
    l.file = file
    l.raw_total = 0
    header: string = fmt.bprintf(l.block[:], "#amsglog\t%d\t%08x\t%d\t%d\t%s\t%d\n", LOG_VERSION, l.instance, os.get_pid(), time.to_unix_nanoseconds(time.now()) / 1_000_000, l.header_tail, l.part)
    l.block_length = len(header)
    l.block_since_ms = now_ms
    return true
}

// Ends the log: the last block is written.
LogClose :: proc(l: ^Log) {
    if !l.enabled {
        return
    }
    LogFlush(l)
    os.close(l.file)
    l.file = nil
    l.enabled = false
    delete(l.stem)
    delete(l.header_tail)
    delete(l.packed)
    l.stem = ""
    l.header_tail = ""
    l.packed = nil
}

// The path of the file being written.
LogPath :: proc(l: ^Log) -> string {
    return fmt.tprintf("%s.%d.amsglog.gz", l.stem, l.part)
}

// What the agent is doing now ("<run>.<turn>"): the messages it sends carry it, so a message can be traced to the turn that made it.
LogSetTurn :: proc(l: ^Log, turn: string) {
    l.turn_length = copy(l.turn[:], turn)
}

// The number of the next message of this instance (0 when there is no log: the others then cannot trace it).
LogNewRef :: proc(l: ^Log) -> u64 {
    if l == nil || !l.enabled {
        return 0
    }
    l.seq += 1
    return u64(l.instance) << 32 | u64(l.seq)
}

// "<member>.<seq>" for the ref that came with a message of that member ("" for none).
LogRefText :: proc(member: u8, ref: u64) -> string {
    if ref == 0 {
        return ""
    }
    return fmt.tprintf("%d.%d", member, ref & 0xFFFFFFFF)
}

// One record. `who` and `ref` are short fields without TAB; the text is escaped and cut at LOG_TEXT_MAX.
LogRecord :: proc(l: ^Log, now_ms: i64, kind: string, who: string, ref: string, text: string) {
    if l == nil || !l.enabled {
        return
    }
    shown: string = text
    cut: int
    if len(shown) > LOG_TEXT_MAX {
        end: int = LOG_TEXT_MAX
        for end > 0 && shown[end] & 0xC0 == 0x80 {
            end -= 1
        }
        cut = len(shown) - end
        shown = shown[:end]
    }
    if l.block_length + 2 * len(shown) + len(kind) + len(who) + len(ref) + 64 > LOG_BLOCK {
        LogFlush(l)
    }
    if l.block_length == 0 {
        l.block_since_ms = now_ms
    }
    delta: i64 = max(0, now_ms - l.last_ms)
    l.last_ms = now_ms
    head: string = fmt.bprintf(l.block[l.block_length:], "%d\t%s\t%s\t%s\t", delta, kind, who, ref)
    l.block_length += len(head)
    for c in transmute([]byte)shown {
        switch c {
        case '\\':
            LogPut(l, "\\\\")
        case '\n':
            LogPut(l, "\\n")
        case '\r':
            LogPut(l, "\\r")
        case '\t':
            LogPut(l, "\\t")
        case:
            l.block[l.block_length] = c
            l.block_length += 1
        }
    }
    if cut > 0 {
        tail: string = fmt.bprintf(l.block[l.block_length:], "...(+%d bytes)", cut)
        l.block_length += len(tail)
    }
    l.block[l.block_length] = '\n'
    l.block_length += 1
}

@(private)
LogPut :: proc(l: ^Log, text: string) {
    l.block_length += copy(l.block[l.block_length:], text)
}

// For the header: no TAB or newline.
@(private)
LogEscape :: proc(text: string) -> string {
    first, _ := strings.replace_all(text, "\t", " ", context.temp_allocator)
    second, _ := strings.replace_all(first, "\n", " ", context.temp_allocator)
    return second
}

// The name of a member, written when it is new or changed.
LogMember :: proc(l: ^Log, now_ms: i64, member: u8, name: string) {
    if l == nil || !l.enabled || int(member) >= MAX_MEMBERS || name == "" {
        return
    }
    if string(l.named[member][:l.named_length[member]]) == name {
        return
    }
    l.named_length[member] = copy(l.named[member][:], name)
    LogRecord(l, now_ms, "@", fmt.tprintf("%d", member), "", name)
}

// The instance of the program of a member, learnt from the ref of its messages: written when it is new.
LogInstance :: proc(l: ^Log, now_ms: i64, member: u8, ref: u64) {
    if l == nil || !l.enabled || int(member) >= MAX_MEMBERS || ref == 0 || l.known_instance[member] == u32(ref >> 32) {
        return
    }
    l.known_instance[member] = u32(ref >> 32)
    LogRecord(l, now_ms, "I", fmt.tprintf("%d", member), "", fmt.tprintf("%08x", u32(ref >> 32)))
}

// Every frame: a block that waited LOG_FLUSH_MS is written.
LogTick :: proc(l: ^Log, now_ms: i64) {
    if l.enabled && l.block_length > 0 && now_ms - l.block_since_ms >= LOG_FLUSH_MS {
        LogFlush(l)
    }
}

// Writes the block as one gzip member: header with the size of the member (BGZF), the deflated text, crc32 and length of the text.
LogFlush :: proc(l: ^Log) {
    if !l.enabled || l.block_length == 0 || l.file == nil {
        return
    }
    input: []byte = l.block[:l.block_length]
    clear(&l.packed)
    if deflate.compress_raw_to_dynamic(&l.packed, input, .Level_6) != nil {
        l.block_length = 0                                  // cannot compress (memory): the block is lost, the log goes on
        return
    }
    total: int = 18 + len(l.packed) + 8
    size: u16 = u16(total - 1)
    header: [18]byte = {0x1f, 0x8b, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 'B', 'C', 2, 0, byte(size & 0xFF), byte(size >> 8)}
    crc: u32 = hash.crc32(input)
    length: u32 = u32(len(input))
    trailer: [8]byte = {byte(crc), byte(crc >> 8), byte(crc >> 16), byte(crc >> 24), byte(length), byte(length >> 8), byte(length >> 16), byte(length >> 24)}
    os.write(l.file, header[:])
    os.write(l.file, l.packed[:])
    os.write(l.file, trailer[:])
    l.raw_total += l.block_length
    l.block_length = 0
    if l.raw_total >= (l.rotate_at if l.rotate_at > 0 else LOG_ROTATE) {
        if !LogPart(l, l.last_ms) {                         // the header of the new part is the start of its first block
            l.enabled = false
        }
    }
}

// ============================================================ tests

// The file format: records with awkward text come back whole, the file is a series of gzip members that survives a cut end, and a long log
// goes on in the next part.
@(test)
LogFormatTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("logformat")
    defer os.remove_all(folder)
    defer delete(folder)
    log: Log
    path, ok := LogOpen(&log, folder, "chan/x", "ann bob", 1000)
    testing.expect(t, ok)
    path = strings.clone(path)
    defer delete(path)
    testing.expect(t, strings.contains(path, "chan_x.ann_bob."))                // names in a file name are made safe
    log.rotate_at = 100 * 1024
    LogMember(&log, 1010, 0, "ann")
    LogRecord(&log, 1020, "g", "0", "0.1", "tab\there, newline\nhere, backslash \\ and \r more")
    LogRecord(&log, 1020, "n", "", "", "")
    LogMember(&log, 1030, 0, "ann")                                              // the same name again: nothing is written
    testing.expect_value(t, log.block_length > 0, true)
    // many records: several blocks, then one more part
    filler: string = strings.repeat("line of agent text that repeats and compresses well. ", 20, context.temp_allocator)
    for i in 0 ..< 400 {
        LogRecord(&log, 2000 + i64(i), "a", "0", "1.1", filler)
    }
    LogRecord(&log, 9000, "n", "", "", "the end")
    stem: string = strings.clone(log.stem)
    defer delete(stem)
    LogClose(&log)

    data, error := os.read_entire_file(path, context.temp_allocator)
    testing.expect(t, error == nil)
    text, decoded := LogDecode(data, context.temp_allocator)
    testing.expect(t, decoded)
    lines: []string = strings.split_lines(text, context.temp_allocator)
    testing.expect(t, strings.has_prefix(lines[0], "#amsglog\t1\t"))
    testing.expect(t, strings.has_suffix(lines[0], "\tchan/x\tann bob\t1"))
    testing.expect_value(t, lines[1], "10\t@\t0\t\tann")
    testing.expect_value(t, lines[2], "10\tg\t0\t0.1\ttab\\there, newline\\nhere, backslash \\\\ and \\r more")
    testing.expect_value(t, LogUnescape(strings.split_n(lines[2], "\t", 5, context.temp_allocator)[4], context.temp_allocator), "tab\there, newline\nhere, backslash \\ and \r more")
    testing.expect(t, os.exists(fmt.tprintf("%s.2.amsglog.gz", stem)))          // 440 KB of text with 100 KB parts: the log went on in the next ones
    testing.expect(t, !strings.contains(text, "the end"))
    last_part: int = 1
    for os.exists(fmt.tprintf("%s.%d.amsglog.gz", stem, last_part + 1)) {
        last_part += 1
    }
    testing.expect(t, last_part >= 3)
    last_data, _ := os.read_entire_file(fmt.tprintf("%s.%d.amsglog.gz", stem, last_part), context.temp_allocator)
    last_text, last_ok := LogDecode(last_data, context.temp_allocator)
    testing.expect(t, last_ok)
    testing.expect(t, strings.has_suffix(strings.split_lines(last_text, context.temp_allocator)[0], fmt.tprintf("\tann bob\t%d", last_part)))     // every part has its header
    testing.expect(t, strings.contains(last_text, "\tthe end\n"))
    testing.expect(t, len(data) < len(text) / 4)                                 // it is small: this text compresses to a fraction

    // a program that died while writing leaves a cut last member: everything before it is still readable
    cut: []byte = data[:len(data) - 7]
    cut_text, cut_ok := LogDecode(cut, context.temp_allocator)
    testing.expect(t, cut_ok)
    testing.expect(t, strings.has_prefix(cut_text, "#amsglog\t1\t"))
    testing.expect(t, len(cut_text) < len(text) && len(cut_text) > len(text) / 2)

    // rotation: the next part starts with its own header
    second: Log
    _, ok = LogOpen(&second, folder, "chan", "rot", 0)
    testing.expect(t, ok)
    second.rotate_at = 20 * 1024
    for i in 0 ..< 400 {
        LogRecord(&second, i64(i), "a", "0", "1.1", fmt.tprintf("%d %s", i, filler))
    }
    second_stem: string = strings.clone(second.stem)
    defer delete(second_stem)
    LogClose(&second)
    testing.expect(t, os.exists(fmt.tprintf("%s.2.amsglog.gz", second_stem)))
}

// Two programs: what one sends is found in the log of the other under the same id, and the trace of a typed line follows it through the agent
// of its program to the message that agent sent and the member that heard it.
@(test)
LogTraceTest :: proc(t: ^testing.T) {
    fake: string = FakeAgent()
    testing.expect(t, fake != "")
    if fake == "" {
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.aprintf("logtrace-%x", random)
    defer delete(channel)
    folder: string = TempFolder("logtrace")
    defer os.remove_all(folder)
    defer delete(folder)

    names: [2]string = {"alice", "bob"}
    nodes: [2]^Node
    paths: [2]string
    for name, i in names {
        directory: string = fmt.aprintf("%s/%s", folder, name)
        defer delete(directory)
        receive: string = fmt.aprintf("%s/in", directory)
        defer delete(receive)
        agent_dir: string = fmt.aprintf("%s/agent", directory)
        defer delete(agent_dir)
        logs: string = fmt.aprintf("%s/logs", folder)
        defer delete(logs)
        nodes[i] = NodeOpen({channel = channel, name = name, role = .HOST if i == 0 else .GUEST, lan = true, receive_dir = receive})
        testing.expect(t, nodes[i] != nil)
        nodes[i].session = new(Session)
        testing.expect(t, SessionInit(nodes[i].session, nodes[i].m, {agent_command = fake, agent_dir = agent_dir, log_dir = logs}))
        testing.expect(t, nodes[i].session.log.enabled)
        paths[i] = strings.clone(LogPath(&nodes[i].session.log))
    }
    alice, bob := nodes[0], nodes[1]
    both: []^Node = nodes[:]
    testing.expect(t, PumpUntil(both, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected
    }))
    message, started := SessionSpawn(alice.session, "", p2p.LinkNow())
    testing.expect(t, started, message)
    testing.expect(t, Until(both, proc(nodes: []^Node) -> bool {
        return nodes[0].session.ready
    }))
    // "up" is said while the intro turn still runs: a line typed now belongs to the agent's turn that is open (the group message would carry the id of the intro), so wait for it to end
    testing.expect(t, Until(both, proc(nodes: []^Node) -> bool {
        return !AgentBusy(&nodes[0].session.agent)
    }))
    // alice types a line for her agent; the agent says "pong" to the group; bob hears it. Bob answers privately to alice
    testing.expect(t, SessionLine(alice.session, "say:pong", p2p.LinkNow()))
    testing.expect(t, Until(both, proc(nodes: []^Node) -> bool {
        return len(nodes[1].texts) > 0
    }))
    testing.expect(t, MessengerSendText(bob.m, HOST_ID, "thanks, bob here", p2p.LinkNow()))
    testing.expect(t, Until(both, proc(nodes: []^Node) -> bool {
        return len(nodes[0].texts) > 0
    }))
    // the turn that sent "pong" is logged as ended only when the agent says so, which can be after bob has already answered
    testing.expect(t, Until(both, proc(nodes: []^Node) -> bool {
        return !AgentBusy(&nodes[0].session.agent)
    }))
    Pump(both, 300)
    for node in nodes {
        SessionClose(node.session, p2p.LinkNow())
        free(node.session)
        NodeClose(node)
    }

    entries, _, loaded := LogLoad(paths[:], context.temp_allocator)
    testing.expect(t, loaded)
    typed: LogEntry
    heard: LogEntry
    reply: LogEntry
    for entry in entries {
        switch {
        case entry.kind == "u" && entry.text == "say:pong":
            typed = entry
        case entry.kind == "g" && entry.text == "pong":
            heard = entry
        case entry.kind == "p" && strings.contains(entry.text, "bob here"):
            reply = entry
        }
    }
    testing.expect(t, typed.msg != "", "the typed line has an id")
    testing.expect(t, heard.msg != "", "bob logged the message of alice's agent with its id")
    testing.expect(t, strings.has_prefix(heard.who, "alice"), heard.who)
    testing.expect(t, strings.has_suffix(heard.who, "'s agent"), heard.who)
    testing.expect(t, reply.msg != "", "alice logged the private message of bob with its id")
    testing.expect(t, strings.has_prefix(typed.owner, "alice/") && strings.has_prefix(heard.owner, "bob/"))
    // the instance in the id is the one of the sender: the typed line of alice and the id of what bob heard come from the same program
    testing.expect_value(t, strings.split(typed.msg, ":", context.temp_allocator)[0], strings.split(heard.msg, ":", context.temp_allocator)[0])
    // bob's private message carries bob's instance
    testing.expect(t, strings.split(reply.msg, ":", context.temp_allocator)[0] != strings.split(typed.msg, ":", context.temp_allocator)[0])

    // the trace of the typed line: the line, the agent's turn that it caused, the message the agent sent, and who heard it
    traced: []LogEntry = LogTrace(entries, typed.msg, context.temp_allocator)
    seen: map[string]bool
    seen.allocator = context.temp_allocator
    for entry in traced {
        seen[fmt.tprintf("%s %s", entry.owner[:strings.index_byte(entry.owner, '/')], entry.kind)] = true
    }
    testing.expect(t, "alice u" in seen)
    testing.expect(t, "alice i" in seen)                       // handed to the agent, caused by the typed line
    if !("alice GA" in seen) {
        // the trace says what was logged when the race shows (a loaded machine): every entry with its ids
        for entry in entries { fmt.eprintfln("trace failed: LOGTRACE %s kind=%s msg=%q turn=%q who=%q text=%q t=%d", entry.owner, entry.kind, entry.msg, entry.turn, entry.who, entry.text, entry.time_ms) }
        fmt.eprintfln("trace failed: LOGTRACE typed=%q", typed.msg)
    }
    testing.expect(t, "alice GA" in seen)                      // and sent a group message
    testing.expect(t, "alice d" in seen)                       // the turn ended
    testing.expect(t, "bob g" in seen)                         // bob heard it
    testing.expect(t, !("bob p" in seen))                      // what bob said afterwards has nothing to do with it
    for entry in traced {
        if entry.kind == "GA" {
            testing.expect_value(t, entry.msg, heard.msg)        // the same id on both sides
        }
    }
    // commands and the rest are in the logs too
    commands: int
    for entry in entries {
        if entry.kind == "n" && strings.contains(entry.text, "your agent is up") {
            commands += 1
        }
    }
    testing.expect_value(t, commands, 1)
    for path in paths {
        delete(path)
    }
}

// What the agents cost, from a log that was written by hand: two runs of one agent, an error, a turn that bob's message started and one that
// an idle report started, and the agent of another instance.
@(test)
LogCostTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("logcost")
    defer os.remove_all(folder)
    defer delete(folder)
    paths: [2]string
    names: [2]string = {"alice", "carol"}
    for name, i in names {
        log: Log
        path, ok := LogOpen(&log, folder, "chan", name, 1000)
        testing.expect(t, ok)
        paths[i] = strings.clone(path)
        if i == 0 {
            LogMember(&log, 1001, 0, "alice")
            LogMember(&log, 1002, 1, "bob")
            LogInstance(&log, 1003, 1, u64(0xB0B) << 32 | 7)
            LogRecord(&log, 1100, "g", "1", "1.7", "please summarise the report")           // bob's message, as alice heard it
            LogRecord(&log, 1110, "i", "0", "1.1", "@1.7")                                   // it started turn 1 of run 1
            LogRecord(&log, 1200, "t", "0", "1.1", "Read report.txt")
            LogRecord(&log, 1300, "a", "0", "1.1", "the summary")
            LogRecord(&log, 1400, "k", "0", "1.1", "10 200 3000 100")
            LogRecord(&log, 1400, "d", "0", "1.1", "0.0100 8 ok")
            LogRecord(&log, 1500, "i", "0", "1.2", "[idle carol] all done")                  // turn 2: an idle report
            LogRecord(&log, 1600, "d", "0", "1.2", "0.0020 2 error the turn failed")
            LogRecord(&log, 2000, "i", "0", "2.1", "@1.7")                                   // a second run of the agent
            LogRecord(&log, 2100, "t", "0", "2.1", "Glob *")
            LogRecord(&log, 2200, "t", "0", "2.1", "Read a")
            LogRecord(&log, 2300, "k", "0", "2.1", "5 50 0 0")
            LogRecord(&log, 2300, "d", "0", "2.1", "0.0300 20 ok")
        } else {
            LogRecord(&log, 1100, "i", "0", "1.1", "[amsg] you are online")
            LogRecord(&log, 1200, "d", "0", "1.1", "0.0005 1 ok")
        }
        LogClose(&log)
    }
    entries, _, loaded := LogLoad(paths[:], context.temp_allocator)
    testing.expect(t, loaded)
    rows, turns := LogSummary(entries, context.temp_allocator)
    find :: proc(rows: []LogCost, name: string, run: int) -> LogCost {
        for row in rows {
            if strings.has_prefix(row.owner, name) && row.run == run { return row }
        }
        return {}
    }
    first: LogCost = find(rows, "alice/", 1)
    testing.expect_value(t, first.turns, 2)
    testing.expect_value(t, first.errors, 1)
    testing.expect_value(t, first.tools, 1)
    testing.expect_value(t, first.replies, 1)
    testing.expect_value(t, first.seconds, 10)
    testing.expect(t, abs(first.cost - 0.0120) < 1e-9)
    testing.expect_value(t, first.usage, Usage{10, 200, 3000, 100})                          // turn 1.2 had no k record: old logs and turns without tokens count as nothing
    second: LogCost = find(rows, "alice/", 2)
    testing.expect_value(t, second.turns, 1)
    testing.expect_value(t, second.tools, 2)
    all: LogCost = find(rows, "alice/", 0)                                                  // an instance with two runs also gets a row for both
    testing.expect_value(t, all.turns, 3)
    testing.expect(t, abs(all.cost - 0.0420) < 1e-9)
    testing.expect_value(t, all.usage, Usage{15, 250, 3000, 100})
    testing.expect_value(t, find(rows, "carol/", 0).turns, 0)                               // one run: no row for "all"
    testing.expect_value(t, find(rows, "carol/", 1).turns, 1)

    // the dearest turn first, with what started it: the message of bob, the idle report, the intro
    testing.expect_value(t, len(turns), 4)
    testing.expect(t, abs(turns[0].cost - 0.0300) < 1e-9 && turns[0].run == 2)
    testing.expect_value(t, turns[0].started_by, "please summarise the report")           // the same message started the second run's turn
    testing.expect_value(t, turns[0].usage, Usage{5, 50, 0, 0})
    testing.expect(t, abs(turns[1].cost - 0.0100) < 1e-9)
    testing.expect_value(t, turns[1].started_by, "please summarise the report")
    testing.expect(t, abs(turns[2].cost - 0.0020) < 1e-9 && !turns[2].ok)
    testing.expect_value(t, turns[2].started_by, "[idle carol] all done")
    testing.expect_value(t, turns[3].started_by, "[amsg] you are online")
    for path in paths {
        delete(path)
    }
}
