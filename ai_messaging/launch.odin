#+build !js
// `--get-config`: the settings in force as one line that starts amsg the same way again, passwords included. It is for the screen of the
// person only: it is never sent to the channel, given to the agent or written to the log. Two halves: the arguments from the settings
// (with what changed while running), and the quoting for the shell the line will be typed in.
package ai_messaging

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:testing"

LaunchShell :: enum {
    SH,
    POWERSHELL,
}

// The settings of a run, as the program was started and as they are now. Strings are borrowed.
Launch :: struct {
    messenger: MessengerConfig,
    session: SessionConfig,              // with the owner password, which the session itself does not keep
    prompts: ^Prompts,                   // nil: none
    folder: string,                      // the current folder: relative paths in the settings are read from it
    program: string,                     // the path of this program
    json, verbose, auto_reconnect, headless: bool,
    compact: bool,                       // --compact was typed (what is only found from the environment is not written)
    full_defaults: bool,                 // the program starts with everything allowed (tool/amsg): a restriction has to be written
    relay: bool,                         // a relay was asked for (messenger.derp_server 0: pick one at the start)
    excludes: []string,
    agent: bool,                         // an agent of this device is started
    agent_model: string,
    embed_name: string,                  // whose agent works here, "" = nobody's
    embed_model: string,
    join_name: string,                   // whose agent is joined, "" = nobody's
}

// What changed while running, written over the settings the program was started with. Strings point into the session.
LaunchFromSession :: proc(l: ^Launch, s: ^Session, allocator := context.temp_allocator) {
    l.session.listen = s.config.listen
    l.session.trust = s.config.trust
    l.session.trusted = s.config.trusted
    l.session.embed_allow = s.embed.allow
    l.session.embed_scope = s.embed.scope
    l.session.prompts_open = s.config.prompts_open
    l.session.agent_allow_all = s.config.agent_allow_all
    l.prompts = &s.prompts
    // remote access: the names trusted when they join, and who has it now
    names: [dynamic]string
    names.allocator = allocator
    for i in 0 ..< s.remote.name_count {
        append(&names, string(s.remote.names[i][:s.remote.name_lengths[i]]))
    }
    next_member: for id in 0 ..< MAX_MEMBERS {
        if !s.remote.allowed[id] {
            continue
        }
        who: string = MessengerName(s.m, u8(id))
        for name in names {
            if strings.equal_fold(name, who) {
                continue next_member
            }
        }
        if who != "" {
            append(&names, strings.clone(who, allocator))
        }
    }
    l.session.remote_names = strings.join(names[:], ",", allocator)
    // the shared view: the standing names, and who was typed
    shared: [dynamic]string
    shared.allocator = allocator
    for i in 0 ..< s.share.name_count {
        append(&shared, string(s.share.names[i][:s.share.name_lengths[i]]))
    }
    next_viewer: for id in 0 ..< MAX_MEMBERS {
        who: string = MessengerName(s.m, u8(id))
        if !s.share.allowed[id] || who == "" {
            continue
        }
        for name in shared {
            if strings.equal_fold(name, who) {
                continue next_viewer
            }
        }
        append(&shared, strings.clone(who, allocator))
    }
    l.session.share_names = strings.join(shared[:], ",", allocator)
    l.join_name = string(s.share.host_name[:s.share.host_name_length]) if s.share.view != .NONE else ""
    // a lent agent belongs to who borrows it, not to the settings of this device
    l.agent = AgentRunning(&s.agent) && s.embed.lend != .ACTIVE
    l.agent_model = strings.clone(AgentModel(&s.agent), allocator) if l.agent else ""
    l.embed_name, l.embed_model = "", ""
    if s.embed.borrow != .NONE {
        l.embed_name = string(s.embed.host_name[:s.embed.host_name_length])
        l.embed_model = string(s.embed.model[:s.embed.model_length])
    }
}

// What the line cannot carry, for the person to know ("" = nothing).
LaunchLeftOut :: proc(l: ^Launch, s: ^Session) -> string {
    left: [dynamic]string
    left.allocator = context.temp_allocator
    if l.session.remote_names != "" && l.messenger.password == "" {
        append(&left, "remote access (it needs a channel password at the start)")
    }
    if l.session.share_names != "" && l.messenger.password == "" {
        append(&left, "--share (it needs a channel password at the start)")
    }
    if s != nil {
        if s.spawn_watch {
            append(&left, "--subscribe_spawned")
        }
        for watching in s.watching {
            if watching {
                append(&left, "--subscribe_idle")
                break
            }
        }
    }
    return strings.join(left[:], ", ", context.temp_allocator)
}

// The arguments after the program, the channel first.
LaunchArguments :: proc(l: ^Launch, allocator := context.temp_allocator) -> []string {
    out: [dynamic]string
    out.allocator = allocator
    flag :: proc(out: ^[dynamic]string, name: string, on: bool) {
        if on {
            append(out, name)
        }
    }
    value :: proc(out: ^[dynamic]string, name: string, text: string, usual: string = "") {
        if text != "" && text != usual {
            append(out, name, text)
        }
    }
    m: ^MessengerConfig = &l.messenger
    s: ^SessionConfig = &l.session
    if m.channel != "" {
        append(&out, m.channel)                          // without a group amsg starts idle
    }
    append(&out, "--name", m.name)
    flag(&out, "--host", m.role == .HOST)
    flag(&out, "--guest", m.role == .GUEST)
    flag(&out, "--no-lan", !m.lan)
    flag(&out, "--stun", m.use_stun)
    switch {
    case m.derp_host != "":
        append(&out, "--derp-host", m.derp_host)
    case l.relay:
        append(&out, "--derp")
        if m.derp_server > 0 {
            append(&out, fmt.aprintf("%d", m.derp_server, allocator = allocator))
        }
    }
    flag(&out, "--derp-only", m.link.derp_only)
    flag(&out, "--freenet", m.freenet)
    flag(&out, "--auto-reconnect", l.auto_reconnect)
    value(&out, "--dir", m.receive_dir, "received")
    flag(&out, "--auto-accept", m.auto_accept)
    if m.max_file_size > 0 {
        append(&out, "--max-mb", fmt.aprintf("%d", m.max_file_size / (1024 * 1024), allocator = allocator))
    }
    flag(&out, "--keep-exec", m.keep_executable)
    git_excluded: bool
    for name in l.excludes {
        switch name {
        case ".git":
            git_excluded = true
        case "node_modules", "__pycache__", ".DS_Store":
        case:
            append(&out, "--exclude", name)
        }
    }
    flag(&out, "--include-git", !git_excluded)
    flag(&out, "--json", l.json)
    flag(&out, "--verbose", l.verbose)
    flag(&out, "--compact", l.compact)
    flag(&out, "--headless", l.headless)
    value(&out, "--log", s.log_dir)
    // the agent
    if l.agent {
        append(&out, "--agent")
        if l.agent_model != "" {
            append(&out, l.agent_model)
        }
    }
    value(&out, "--agent-model", s.agent_model)
    value(&out, "--agent-cmd", s.agent_command, "claude")
    value(&out, "--agent-tools", s.agent_tools)
    if s.agent_allow_all {
        append(&out, "--agent-allow", "all")
    }
    value(&out, "--agent-dir", s.agent_dir, "agent_files")
    switch s.listen {
    case .MENTIONS:
    case .ALL:
        append(&out, "--listen", "all")
    case .NONE:
        append(&out, "--listen", "none")
    }
    switch s.trust {
    case .ASK:
    case .MEMBERS:
        append(&out, "--agent-trust", "members")
    case .LISTED:
        value(&out, "--agent-trust", s.trusted)
    }
    flag(&out, "--allow-remote-agent", s.allow_remote)
    if l.full_defaults {
        // left out, the next start would allow it again
        if !s.agent_allow_all {
            append(&out, "--agent-allow", "ask")
        }
        if s.embed_allow == .ASK {
            append(&out, "--embed-allow", "ask")
        }
        if s.trust == .ASK {
            append(&out, "--agent-trust", "ask")
        }
        flag(&out, "--ask-remote-agent", !s.allow_remote)
        if !s.prompts_open {
            append(&out, "--others-prompt", "off")
        }
    }
    // power over devices
    names :: proc(out: ^[dynamic]string, name: string, list: string, allocator := context.temp_allocator) {
        for part in strings.split(list, ",", allocator) {
            if strings.trim_space(part) != "" {
                append(out, name, strings.trim_space(part))
            }
        }
    }
    if m.password != "" {
        names(&out, "--remote", s.remote_names, allocator)
    }
    value(&out, "--remote-dir", s.remote_dir)
    if s.remote_timeout_ms > 0 {
        append(&out, "--remote-timeout", fmt.aprintf("%d", s.remote_timeout_ms / 1000, allocator = allocator))
    }
    names(&out, "--lend", s.lend_names, allocator)
    if m.password != "" {
        names(&out, "--share", s.share_names, allocator)
    }
    if l.join_name != "" {
        append(&out, "--join", l.join_name)
    }
    names(&out, "--control", s.control_names, allocator)
    if l.embed_name != "" {
        append(&out, "--embed", l.embed_name)
        if l.embed_model != "" {
            append(&out, l.embed_model)
        }
    }
    switch s.embed_scope {
    case .DEFAULT:
    case .NONE:
        append(&out, "--device", "none")
    case .FOLDER:
        append(&out, "--device", "folder")
    case .FULL:
        append(&out, "--device", "full")
    }
    switch s.embed_allow {
    case .ASK:
    case .READ:
        append(&out, "--embed-allow", "read")
    case .EDIT:
        append(&out, "--embed-allow", "edit")
    case .ALL:
        append(&out, "--embed-allow", "all")
    }
    value(&out, "--embed-dir", s.embed_dir)
    if l.prompts != nil {
        prompt_names := PROMPT_NAMES
        for trigger in PromptTrigger {
            text: string = PromptText(l.prompts, trigger)
            if text != "" {
                append(&out, "--prompt", fmt.aprintf("%s=%s", prompt_names[trigger], PromptWritten(text, allocator), allocator = allocator))
            }
        }
    }
    return out[:]
}

// A prompt as the value of `--prompt`: as it is when that survives a line and every shell, else "base64:...".
@(private = "file")
PromptWritten :: proc(text: string, allocator := context.temp_allocator) -> string {
    plain: bool = text != "-" && text[0] != '@' && !strings.has_prefix(text, PROMPT_BASE64) && strings.trim_space(text) == text
    for c in transmute([]byte)text {
        if c < ' ' || c >= 127 || c == '"' {
            plain = false
        }
    }
    if plain {
        return text
    }
    encoded, _ := base64.encode(transmute([]byte)text, allocator = allocator)
    return fmt.aprintf("%s%s", PROMPT_BASE64, encoded, allocator = allocator)
}

// One word of a command line. `argument` false: the value of a variable, where PowerShell needs no care for the program that is run.
ShellQuote :: proc(shell: LaunchShell, text: string, argument: bool = true, allocator := context.temp_allocator) -> string {
    safe: bool = text != ""
    for c in transmute([]byte)text {
        switch c {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '.', '/', ':', '=', '-':
        case '\\':
            safe &&= shell == .POWERSHELL
        case ',', '@', '+':
            safe &&= shell == .SH              // a list and a splat for PowerShell
        case:
            safe = false
        }
    }
    if safe && argument {
        return text
    }
    out: strings.Builder = strings.builder_make(allocator)
    strings.write_byte(&out, '\'')
    switch shell {
    case .SH:
        for r in text {
            if r == '\'' {
                strings.write_string(&out, `'\''`)
            } else {
                strings.write_rune(&out, r)
            }
        }
    case .POWERSHELL:
        // Windows PowerShell hands a program its arguments without escaping the double quotes in them
        backslashes: int
        for r in text {
            switch r {
            case '\'', '\u2018', '\u2019', '\u201A', '\u201B':         // all of them end a string there
                strings.write_rune(&out, r)
            case '"':
                if argument {
                    for _ in 0 ..= backslashes {
                        strings.write_byte(&out, '\\')
                    }
                }
            }
            strings.write_rune(&out, r)
            backslashes = backslashes + 1 if r == '\\' else 0
        }
        // a last backslash would escape the quote that is put around an argument with spaces
        if argument && strings.contains_rune(text, ' ') {
            for _ in 0 ..< backslashes {
                strings.write_byte(&out, '\\')
            }
        }
    }
    strings.write_byte(&out, '\'')
    return strings.to_string(out)
}

// The whole line: go to the folder, set the passwords, run the program.
LaunchLine :: proc(l: ^Launch, shell: LaunchShell, allocator := context.temp_allocator) -> string {
    out: strings.Builder = strings.builder_make(allocator)
    secrets: [2][2]string = {{"AMSG_PASSWORD", l.messenger.password}, {"AMSG_OWNER_PASSWORD", l.session.owner_password}}
    switch shell {
    case .SH:
        fmt.sbprintf(&out, "cd %s && ", ShellQuote(shell, l.folder))
        for secret in secrets {
            if secret[1] != "" {
                fmt.sbprintf(&out, "%s=%s ", secret[0], ShellQuote(shell, secret[1], false))
            }
        }
        strings.write_string(&out, ShellQuote(shell, l.program))
    case .POWERSHELL:
        fmt.sbprintf(&out, "cd %s; ", ShellQuote(shell, l.folder, false))
        for secret in secrets {
            if secret[1] != "" {
                fmt.sbprintf(&out, "$env:%s=%s; ", secret[0], ShellQuote(shell, secret[1], false))
            }
        }
        fmt.sbprintf(&out, "& %s", ShellQuote(shell, l.program, false))
    }
    for argument in LaunchArguments(l, allocator) {
        fmt.sbprintf(&out, " %s", ShellQuote(shell, argument))
    }
    return strings.to_string(out)
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
ShellQuoteTest :: proc(t: ^testing.T) {
    testing.expect_value(t, ShellQuote(.SH, "plain-word_1.txt"), "plain-word_1.txt")
    testing.expect_value(t, ShellQuote(.SH, "it's $HOME"), `'it'\''s $HOME'`)
    testing.expect_value(t, ShellQuote(.SH, `a\b`), `'a\b'`)
    testing.expect_value(t, ShellQuote(.SH, ""), "''")
    testing.expect_value(t, ShellQuote(.POWERSHELL, `C:\x\amsg.exe`), `C:\x\amsg.exe`)
    testing.expect_value(t, ShellQuote(.POWERSHELL, "a,b"), "'a,b'")
    testing.expect_value(t, ShellQuote(.POWERSHELL, "it's"), "'it''s'")
    testing.expect_value(t, ShellQuote(.POWERSHELL, `say "x"`), `'say \"x\"'`)
    testing.expect_value(t, ShellQuote(.POWERSHELL, `say "x"`, false), `'say "x"'`)
    testing.expect_value(t, ShellQuote(.POWERSHELL, `C:\my dir\`), `'C:\my dir\\'`)
}

@(test)
LaunchLineTest :: proc(t: ^testing.T) {
    prompts: ^Prompts = new(Prompts)
    defer free(prompts)
    // the least: nothing that is as usual is written
    l: Launch = {
        messenger = {channel = "team", name = "me", lan = true, receive_dir = "received"},
        session = {agent_command = "claude", agent_dir = "agent_files"},
        prompts = prompts,
        folder = "/home/me/work",
        program = "/usr/bin/amsg",
        excludes = {".git", "node_modules", "__pycache__", ".DS_Store"},
    }
    testing.expect_value(t, LaunchLine(&l, .SH), "cd /home/me/work && /usr/bin/amsg team --name me")

    // everything, with passwords
    l.messenger = {channel = "team", name = "me", password = "pass word's", role = .HOST, lan = false, use_stun = true, derp_server = 22, receive_dir = "in", auto_accept = true, max_file_size = 5 * 1024 * 1024, keep_executable = true}
    l.relay, l.auto_reconnect, l.verbose, l.headless = true, true, true, true
    l.excludes = {"node_modules", "*.o"}
    l.agent, l.agent_model = true, "haiku"
    l.session = {agent_command = "claude", agent_dir = "agent_files", owner_password = "owner-secret", listen = .ALL, trust = .LISTED, trusted = "bob,carol", remote_names = "bob", remote_timeout_ms = 30000, lend_names = "bob", share_names = "carol", control_names = "pc,box", embed_allow = .EDIT}    // local-ok: the default folder of the agent
    testing.expect_value(t, LaunchLine(&l, .SH), `cd /home/me/work && AMSG_PASSWORD='pass word'\''s' AMSG_OWNER_PASSWORD='owner-secret' /usr/bin/amsg team --name me --host --no-lan --stun --derp 22 --auto-reconnect --dir in --auto-accept --max-mb 5 --keep-exec --exclude '*.o' --include-git --verbose --headless --agent haiku --listen all --agent-trust bob,carol --remote bob --remote-timeout 30 --lend bob --share carol --control pc --control box --embed-allow edit`)
    l.folder, l.program = `C:\work`, `C:\Program Files\amsg.exe`
    l.session = {embed_dir = "src"}
    l.agent = false
    l.embed_name, l.embed_model = "pc", "sonnet"
    l.messenger = {channel = "team", name = "me", password = "secret-1", lan = true}
    l.relay, l.auto_reconnect, l.verbose, l.headless = false, false, false, false
    l.excludes = {".git"}
    testing.expect_value(t, LaunchLine(&l, .POWERSHELL), `cd 'C:\work'; $env:AMSG_PASSWORD='secret-1'; & 'C:\Program Files\amsg.exe' team --name me --embed pc sonnet --embed-dir src`)

    // a prompt that fits a line is written as it is, any other one so that reading it back gives the same bytes
    long: string = "line one\nsay \"hello\" to {from}\n"
    PromptSet(prompts, .START, "be brief")
    PromptSet(prompts, .OWNER, long)
    arguments: []string = LaunchArguments(&l)
    written: string
    for argument in arguments {
        if strings.has_prefix(argument, "owner=base64:") {
            written = argument
        }
    }
    testing.expect(t, written != "" && !strings.contains_any(written, "\n \""))
    found: bool
    for argument in arguments {
        found ||= argument == "start=be brief"
    }
    testing.expect(t, found)
    again: ^Prompts = new(Prompts)
    defer free(again)
    message, ok := PromptsApply(again, written)
    testing.expect(t, ok, message)
    testing.expect_value(t, PromptText(again, .OWNER), PromptText(prompts, .OWNER))
}

// A program that starts with everything allowed writes what was restricted, and nothing changes for one that does not.
@(test)
LaunchRestrictedTest :: proc(t: ^testing.T) {
    l: Launch = {messenger = {channel = "team", name = "a", lan = true}, program = "amsg", folder = "."}
    plain: string = LaunchLine(&l, .SH)
    testing.expect(t, !strings.contains(plain, "ask"), plain)
    l.full_defaults = true
    line: string = LaunchLine(&l, .SH)
    for part in ([?]string{"--agent-allow ask", "--embed-allow ask", "--agent-trust ask", "--ask-remote-agent"}) {
        testing.expect(t, strings.contains(line, part), line)
    }
    l.session.agent_allow_all, l.session.embed_allow, l.session.trust, l.session.allow_remote = true, .ALL, .MEMBERS, true
    line = LaunchLine(&l, .SH)
    testing.expect(t, strings.contains(line, "--agent-allow all") && strings.contains(line, "--allow-remote-agent") && !strings.contains(line, "ask"), line)
}
