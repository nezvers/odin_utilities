#+build !js
// `amsg --setup-wizard`: a few questions, and what to type on each computer comes out. The first questions split the setups the most (what
// it is for, where the person is, where the agent runs, where it works), later ones only ask what the chosen setup needs. It writes no
// file; it can start this computer's side. Everything is asked and printed through two procs, so it is tested without a keyboard.
package ai_messaging

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

WIZARD_RELAY :: "22"                     // the relay both sides get for another network

WizardPurpose :: enum {
    TALK,                                // messages and files
    AGENT,                               // an AI agent does work
    TERMINAL,                            // the person runs commands on another computer
}

WizardNetwork :: enum {
    LAN,                                 // this computer or the same network: the channel name finds them
    RELAY,                               // over the internet, a relay finds them
    CODES,                               // over the internet without a relay: a line is sent and pasted each way
}

Wizard :: struct {
    read: proc(user: rawptr) -> (line: string, ok: bool),
    say: proc(user: rawptr, text: string),
    user: rawptr,
    default_name: string,                // offered as this person's name
    // the answers
    purpose: WizardPurpose,
    here_is_owner: bool,                 // this computer gives the orders
    agent_at_owner: bool,                // Claude Code runs on the computer that gives the orders
    work_at_owner: bool,                 // its commands and files are on that computer
    network: WizardNetwork,
    prompts_file: string,                // "" = none
    channel, owner_name, other_name: string,
    password, owner_password: string,
    model: string,
    allow: EmbedAllow,
    change: bool,                        // an agent on the other computer may change files and run commands
    // what comes out: the arguments of `amsg` for each computer (temp allocator)
    this_args: []string,
    other_args: []string,                // nil: nothing is needed there
    start: bool,                         // start this side now
}

// Runs the questions. False: the input ended, nothing was decided.
WizardRun :: proc(w: ^Wizard) -> bool {
    purpose: int = WizardChoose(w, "What is it for?", {
        "talk: messages and files between people (and their agents)",
        "an AI agent (Claude Code) does work",
        "run commands on another computer yourself (a terminal)",
    }) or_return
    w.purpose = WizardPurpose(purpose)
    if w.purpose != .TALK {
        side: int = WizardChoose(w, "Which computer are you at now?", {
            "the one that gives the orders (yours, you type here)",
            "the other one (it takes the orders or lends its agent)",
        }) or_return
        w.here_is_owner = side == 0
    }
    if w.purpose == .AGENT {
        runs: int = WizardChoose(w, "Where does Claude Code run (installed and logged in)?", {
            "on the computer that gives the orders",
            "on the other computer",
        }) or_return
        w.agent_at_owner = runs == 0
        works: int = WizardChoose(w, "Where are the files it works on and the commands it runs?", {
            "on the computer that gives the orders",
            "on the other computer",
        }) or_return
        w.work_at_owner = works == 0
    }
    // one computer alone: an agent that runs and works where its person is
    alone: bool = w.purpose == .AGENT && w.agent_at_owner && w.work_at_owner
    if !alone {
        network: int = WizardChoose(w, "Where is everybody else?", {
            "this computer or the same network",
            "somewhere on the internet (a free relay finds them, nothing to paste)",
            "on the internet without a relay (you send each other one line once; somebody sits at both computers)",
        }) or_return
        w.network = WizardNetwork(network)
    }

    random: [3]byte
    crypto.rand_bytes(random[:])
    w.channel = WizardWord(w, "Channel name (everybody who uses it meets)", fmt.tprintf("amsg-%02x%02x%02x", random[0], random[1], random[2])) or_return
    mine_default: string = w.default_name
    if w.purpose != .TALK && !w.here_is_owner {
        mine_default = "pc"
    }
    mine: string = WizardWord(w, "Your name here", mine_default) or_return
    theirs: string = "friend"
    if !alone {
        theirs = WizardWord(w, "The name for the other computer or person", "me" if w.purpose != .TALK && !w.here_is_owner else ("friend" if w.purpose == .TALK else "pc")) or_return
        for strings.equal_fold(theirs, mine) {
            w.say(w.user, "The two names must differ.")
            theirs = WizardWord(w, "The name for the other computer or person", fmt.tprintf("%s2", mine)) or_return
        }
    }
    w.owner_name, w.other_name = mine, theirs
    if w.purpose != .TALK && !w.here_is_owner {
        w.owner_name, w.other_name = theirs, mine
    }
    w.password = WizardSecret(w, "Channel password (the same on every computer)") or_return
    // somebody gets power over a computer: a second secret that only the owner's computers know
    control: bool = w.purpose != .TALK && !alone
    if control {
        second: int = WizardChoose(w, "Also an owner password? The computer that takes orders then obeys the name only with it.", {
            "yes (do this when others know the channel password)",
            "no, only my own computers use this channel",
        }) or_return
        if second == 0 {
            w.owner_password = WizardSecret(w, "Owner password (only on your own computers)") or_return
        }
    }
    if w.purpose == .AGENT {
        model: int = WizardChoose(w, "Which model?", {"sonnet", "haiku (cheapest)", "opus", "whatever Claude Code uses by itself"}) or_return
        models: [4]string = {"sonnet", "haiku", "opus", ""}
        w.model = models[model]
        if !w.agent_at_owner && w.work_at_owner {
            allow: int = WizardChoose(w, "What may the agent do on the owner's computer without asking?", {
                "ask: read in the folder, everything else asks",
                "edit: files in the folder, commands ask",
                "read: only read in the folder, nothing else at all",
                "all: no questions (a full shell for the lender)",
            }) or_return
            choices: [4]EmbedAllow = {.ASK, .EDIT, .READ, .ALL}
            w.allow = choices[allow]
        } else if !w.agent_at_owner && !w.work_at_owner {
            may: int = WizardChoose(w, "What may the agent do on the other computer?", {
                "look: read and search files",
                "work: also change files and run commands (nobody is asked there)",
            }) or_return
            w.change = may == 1
        }
        // read where the agent's session is: with the owner, except for an agent that runs and works on the other computer
        on_other: bool = !w.agent_at_owner && !w.work_at_owner
        w.prompts_file = WizardPromptsFile(w, on_other == !w.here_is_owner) or_return
    }
    WizardCommands(w)
    WizardReport(w)
    start: int = WizardChoose(w, "Start this computer's side now?", {"yes", "no, I only wanted the commands"}) or_return
    w.start = start == 0
    return true
}

// The arguments of both sides, from the answers.
WizardCommands :: proc(w: ^Wizard) {
    owner, other: [dynamic]string
    owner.allocator = context.temp_allocator
    other.allocator = context.temp_allocator
    append(&owner, w.channel, "--name", w.owner_name)
    append(&other, w.channel, "--name", w.other_name)
    switch w.network {
    case .LAN:
    case .RELAY:
        append(&owner, "--derp", WIZARD_RELAY)
        append(&other, "--derp", WIZARD_RELAY)
    case .CODES:
        // this computer hosts: it prints the first code. --stun puts the public address in the codes.
        this_is_owner: bool = w.purpose == .TALK || w.here_is_owner
        append(&owner, "--host" if this_is_owner else "--guest", "--stun")
        append(&other, "--guest" if this_is_owner else "--host", "--stun")
    }
    // a pasted code has to be typed in, and a new start needs new ones
    unattended: bool = w.network != .CODES
    headless := proc(list: ^[dynamic]string, unattended: bool) {
        if unattended {
            append(list, "--headless")
        }
    }
    secret: bool = w.owner_password != ""
    needs_other: bool = true
    switch w.purpose {
    case .TALK:
    case .TERMINAL:
        headless(&other, unattended)
        append(&other, "--remote", w.owner_name)
        if secret {
            append(&owner, "--control", w.other_name)
        }
    case .AGENT:
        model := proc(list: ^[dynamic]string, flag: string, name: string) {
            append(list, flag)
            if name != "" {
                append(list, name)
            }
        }
        switch {
        case w.agent_at_owner && w.work_at_owner:
            model(&owner, "--agent", w.model)
            needs_other = false
        case w.agent_at_owner:
            // the owner's agent runs commands over there with its run tool
            model(&owner, "--agent", w.model)
            if secret {
                append(&owner, "--control", w.other_name)
            }
            headless(&other, unattended)
            append(&other, "--remote", w.owner_name)
        case w.work_at_owner:
            append(&owner, "--embed", w.other_name)
            if w.model != "" {
                append(&owner, w.model)
            }
            if w.allow != .ASK {
                words: [EmbedAllow]string = {.ASK = "ask", .READ = "read", .EDIT = "edit", .ALL = "all"}
                append(&owner, "--embed-allow", words[w.allow])
            }
            headless(&other, unattended)
            append(&other, "--lend", w.owner_name)
        case:
            if secret {
                append(&owner, "--control", w.other_name)
            }
            headless(&other, unattended)
            append(&other, "--remote", w.owner_name)
            model(&other, "--agent", w.model)
            append(&other, "--agent-tools", "Read,Glob,Grep,Edit,Write,Bash" if w.change else "Read,Glob,Grep", "--agent-dir", ".")
            append(&other, "--agent-allow", "all")                    // no keyboard there to say yes at
        }
        if !w.agent_at_owner && unattended {
            append(&other, "--auto-reconnect")
        }
        if w.prompts_file != "" {
            append(&other if !w.agent_at_owner && !w.work_at_owner else &owner, "--prompts", w.prompts_file)
        }
    }
    if w.purpose == .TALK || w.here_is_owner {
        w.this_args = owner[:]
        w.other_args = other[:] if needs_other else nil
    } else {
        w.this_args = other[:]
        w.other_args = owner[:] if needs_other else nil
    }
}

// What to type, for both kinds of shell.
@(private = "file")
WizardReport :: proc(w: ^Wizard) {
    w.say(w.user, "")
    sides: [2][]string = {w.this_args, w.other_args}
    titles: [2]string = {"On THIS computer, in the folder to work in:", "On the OTHER computer:"}
    for args, i in sides {
        if args == nil {
            continue
        }
        w.say(w.user, titles[i])
        w.say(w.user, fmt.tprintf("  PowerShell:  $env:AMSG_PASSWORD = '%s'%s", w.password, fmt.tprintf("; $env:AMSG_OWNER_PASSWORD = '%s'", w.owner_password) if w.owner_password != "" else ""))
        w.say(w.user, fmt.tprintf("  sh:          export AMSG_PASSWORD='%s'%s", w.password, fmt.tprintf(" AMSG_OWNER_PASSWORD='%s'", w.owner_password) if w.owner_password != "" else ""))
        // the two shells quote differently (a comma is a list to PowerShell): one line when they agree
        powershell: string = WizardLine(.POWERSHELL, args)
        sh: string = WizardLine(.SH, args)
        if powershell == sh {
            w.say(w.user, fmt.tprintf("  %s", sh))
        } else {
            w.say(w.user, fmt.tprintf("  PowerShell:  %s", powershell))
            w.say(w.user, fmt.tprintf("  sh:          %s", sh))
        }
    }
    switch {
    case w.purpose == .TALK:
        w.say(w.user, "Then type: a line goes to everybody.")
    case w.purpose == .TERMINAL:
        w.say(w.user, fmt.tprintf("Then, at your computer:  --run %s <command>", w.other_name))
    case w.agent_at_owner && w.work_at_owner:
        w.say(w.user, "Then type: your lines go to your agent.")
    case w.agent_at_owner:
        w.say(w.user, fmt.tprintf("Then tell your agent what to run on %s.", w.other_name))
    case w.work_at_owner:
        w.say(w.user, "Then type at your computer: your lines go to the agent, as if it ran there.")
    case:
        w.say(w.user, fmt.tprintf("Then, at your computer:  --to %s <what to do>   and the agent there answers you.", w.other_name))
    }
    if w.network == .CODES {
        w.say(w.user, "The codes, in this order (every new start needs new ones):")
        w.say(w.user, "  1. Start THIS computer. It prints a line \"CODE: ...\". Send it to the other computer (chat, mail, anything private).")
        w.say(w.user, "  2. Start the OTHER computer and paste that line into it. It prints a reply \"CODE: ...\".")
        w.say(w.user, "  3. Send the reply back and paste it here.")
        w.say(w.user, "Keep the passwords: this is the only time they are shown.")
    } else {
        w.say(w.user, "The first to start hosts the channel. Keep the passwords: this is the only time they are shown.")
    }
    w.say(w.user, "")
}

@(private = "file")
WizardLine :: proc(shell: LaunchShell, args: []string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&out, "amsg")
    for argument in args {
        fmt.sbprintf(&out, " %s", ShellQuote(shell, argument))
    }
    return strings.to_string(out)
}

// A prompts file, or "" for none. One that this computer will read is read now, so that a mistake shows here and not at the start.
@(private = "file")
WizardPromptsFile :: proc(w: ^Wizard, here: bool) -> (path: string, ok: bool) {
    for {
        w.say(w.user, "")
        w.say(w.user, fmt.tprintf("A prompts file with your own instructions for the agent? Its path on %s computer, or Enter for none:", "this" if here else "the other"))
        line: string = strings.trim_space(w.read(w.user) or_return)
        line = strings.trim_space(strings.trim(line, "\"'"))       // a file dragged into a terminal comes quoted
        if line == "" {
            return "", true
        }
        if here {
            check: ^Prompts = new(Prompts, context.temp_allocator)
            message, loaded := PromptsLoadFile(check, line)
            w.say(w.user, message)
            if !loaded {
                continue
            }
        }
        return strings.clone(line, context.temp_allocator), true
    }
}

// A numbered choice; Enter takes the first. Returns its index.
@(private = "file")
WizardChoose :: proc(w: ^Wizard, question: string, options: []string) -> (index: int, ok: bool) {
    w.say(w.user, "")
    w.say(w.user, question)
    for option, i in options {
        w.say(w.user, fmt.tprintf("  %d) %s", i + 1, option))
    }
    for {
        w.say(w.user, fmt.tprintf("number [1]:"))
        line: string = strings.trim_space(w.read(w.user) or_return)
        if line == "" {
            return 0, true
        }
        if len(line) == 1 && line[0] >= '1' && int(line[0] - '0') <= len(options) {
            return int(line[0] - '1'), true
        }
        w.say(w.user, fmt.tprintf("a number from 1 to %d", len(options)))
    }
}

// One word that is safe on a command line of any shell.
WizardWordValid :: proc(text: string) -> bool {
    if text == "" || len(text) > NAME_MAX || text[0] == '-' {
        return false
    }
    for c in transmute([]byte)text {
        if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.') {
            return false
        }
    }
    return true
}

@(private = "file")
WizardWord :: proc(w: ^Wizard, question: string, fallback: string) -> (word: string, ok: bool) {
    suggestion: string = fallback if WizardWordValid(fallback) else "member"
    for {
        w.say(w.user, "")
        w.say(w.user, fmt.tprintf("%s [%s]:", question, suggestion))
        line: string = strings.trim_space(w.read(w.user) or_return)
        if line == "" {
            return suggestion, true
        }
        if WizardWordValid(line) {
            return strings.clone(line, context.temp_allocator), true
        }
        w.say(w.user, "one word of letters, digits, - _ and .")
    }
}

// A long random secret: 20 characters that are hard to misread.
WizardGenerate :: proc() -> string {
    alphabet: string = "abcdefghjkmnpqrstuvwxyz23456789"
    random: [20]byte
    out: []byte = make([]byte, len(random), context.temp_allocator)
    crypto.rand_bytes(random[:])
    for value, i in random {
        out[i] = alphabet[int(value) % len(alphabet)]
    }
    return string(out)
}

@(private = "file")
WizardSecret :: proc(w: ^Wizard, question: string) -> (secret: string, ok: bool) {
    for {
        w.say(w.user, "")
        w.say(w.user, fmt.tprintf("%s. Enter makes a random one; it is shown on screen as you type:", question))
        line: string = strings.trim_space(w.read(w.user) or_return)
        if line == "" {
            return WizardGenerate(), true
        }
        // it is printed inside single quotes, which both shells keep literally unless the text has one
        if len(line) >= 8 && !strings.contains_rune(line, '\'') {
            return strings.clone(line, context.temp_allocator), true
        }
        w.say(w.user, "at least 8 characters, and no single quote")
    }
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(private = "file")
WizardScript :: struct {
    answers: []string,
    next: int,
    said: [dynamic]string,
}

@(private = "file")
WizardPlay :: proc(answers: []string) -> (w: Wizard, said: string, ok: bool) {
    script: ^WizardScript = new(WizardScript, context.temp_allocator)
    script.answers = answers
    script.said.allocator = context.temp_allocator
    w = {
        default_name = "alice",
        user = script,
        read = proc(user: rawptr) -> (string, bool) {
            script: ^WizardScript = cast(^WizardScript)user
            if script.next >= len(script.answers) {
                return "", false
            }
            script.next += 1
            return script.answers[script.next - 1], true
        },
        say = proc(user: rawptr, text: string) {
            append(&(cast(^WizardScript)user).said, strings.clone(text, context.temp_allocator))
        },
    }
    ok = WizardRun(&w)
    ok = ok && script.next == len(script.answers)
    return w, strings.join(script.said[:], "\n", context.temp_allocator), ok
}

@(private = "file")
Joined :: proc(args: []string) -> string {
    return strings.join(args, " ", context.temp_allocator)
}

@(test)
WizardTest :: proc(t: ^testing.T) {
    // an agent that runs over there and works here, from the owner's chair, over the internet
    w, said, ok := WizardPlay({"2", "1", "2", "1", "2", "team", "", "", "", "", "secret-owner-1", "2", "2", "", "1"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "team --name alice --derp 22 --embed pc haiku --embed-allow edit")
    testing.expect_value(t, Joined(w.other_args), "team --name pc --derp 22 --headless --lend alice --auto-reconnect")
    testing.expect_value(t, len(w.password), 20)
    testing.expect_value(t, w.owner_password, "secret-owner-1")
    testing.expect(t, strings.contains(said, "AMSG_OWNER_PASSWORD='secret-owner-1'"))
    testing.expect(t, w.start)

    // the same setup asked from the other chair gives the same two commands, swapped
    w, said, ok = WizardPlay({"2", "2", "2", "1", "1", "team", "", "", "password-1", "2", "", "1", "", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "team --name pc --headless --lend me --auto-reconnect")
    testing.expect_value(t, Joined(w.other_args), "team --name me --embed pc sonnet")
    testing.expect(t, !w.start)

    // one computer: only its own agent, no second command and no question about owner passwords
    w, said, ok = WizardPlay({"2", "1", "1", "1", "solo", "", "", "4", "", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "solo --name alice --agent")
    testing.expect(t, w.other_args == nil)

    // an agent that runs and works over there; bad words are asked again
    w, said, ok = WizardPlay({"2", "1", "2", "2", "1", "two words", "team", "", "alice", "box", "short", "", "2", "1", "2", "/home/box/my prompts.txt", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "team --name alice")
    testing.expect_value(t, Joined(w.other_args), "team --name box --headless --remote alice --agent sonnet --agent-tools Read,Glob,Grep,Edit,Write,Bash --agent-dir . --agent-allow all --auto-reconnect --prompts /home/box/my prompts.txt")
    // quoted where a shell needs it
    testing.expect(t, strings.contains(said, "PowerShell:  amsg team --name box --headless --remote alice --agent sonnet --agent-tools 'Read,Glob,Grep,Edit,Write,Bash' --agent-dir . --agent-allow all --auto-reconnect --prompts '/home/box/my prompts.txt'"), said)
    testing.expect(t, strings.contains(said, "sh:          amsg team --name box --headless --remote alice --agent sonnet --agent-tools Read,Glob,Grep,Edit,Write,Bash --agent-dir . --agent-allow all --auto-reconnect --prompts '/home/box/my prompts.txt'"), said)

    // the owner's agent runs commands over there; a terminal; a chat
    w, said, ok = WizardPlay({"2", "1", "1", "2", "1", "t", "", "", "", "1", "", "3", "", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "t --name alice --agent opus --control pc")
    testing.expect_value(t, Joined(w.other_args), "t --name pc --headless --remote alice")
    w, said, ok = WizardPlay({"3", "1", "1", "t", "", "", "", "2", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "t --name alice")
    testing.expect_value(t, Joined(w.other_args), "t --name pc --headless --remote alice")
    w, said, ok = WizardPlay({"", "", "t", "", "", "", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "t --name alice")
    testing.expect_value(t, Joined(w.other_args), "t --name friend")

    // Enter takes a channel name that is a word, different each time
    w, said, ok = WizardPlay({"", "", "", "", "", "", "2"})
    testing.expect(t, ok, said)
    testing.expectf(t, strings.has_prefix(w.channel, "amsg-") && len(w.channel) == 11 && WizardWordValid(w.channel), "%q", w.channel)
    // pasted codes: this side hosts, nobody is headless (a code has to be typed in), and the order of the pasting is told
    w, said, ok = WizardPlay({"2", "1", "2", "1", "3", "team", "", "", "password-1", "2", "", "1", "", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "team --name alice --host --stun --embed pc sonnet")
    testing.expect_value(t, Joined(w.other_args), "team --name pc --guest --stun --lend alice")
    testing.expect(t, strings.contains(said, "1. Start THIS computer") && strings.contains(said, "3. Send the reply back"))
    // asked at the other chair: that one hosts, the owner is the guest
    w, said, ok = WizardPlay({"3", "2", "3", "t", "", "", "password-1", "2", "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, Joined(w.this_args), "t --name pc --host --stun --remote me")
    testing.expect_value(t, Joined(w.other_args), "t --name me --guest --stun")

    // a prompts file of this computer is read at once: a wrong path is asked again
    folder: string = TempFolder("wizard")
    defer os.remove_all(folder)
    defer delete(folder)
    path: string = fmt.tprintf("%s/p.txt", folder)
    testing.expect_value(t, os.write_entire_file(path, "amsg-prompts 1\n## start\nbe brief\n"), nil)
    w, said, ok = WizardPlay({"2", "1", "1", "1", "solo", "", "", "", "/no/such/file", fmt.tprintf("\"%s\"", path), "2"})
    testing.expect(t, ok, said)
    testing.expect_value(t, w.prompts_file, path)
    testing.expect_value(t, w.this_args[len(w.this_args) - 1], path)
    testing.expect(t, strings.contains(said, "cannot read /no/such/file"))

    // the input ends: nothing is decided
    _, _, ok = WizardPlay({"2"})
    testing.expect(t, !ok)
    testing.expect(t, !WizardWordValid("-x") && !WizardWordValid("a b") && !WizardWordValid("a;b") && WizardWordValid("my-pc_2.lan"))
}
