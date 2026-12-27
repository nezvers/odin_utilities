// amsg: a terminal member of an ai_messaging channel. Humans type in it, and each terminal can have a private AI agent (Claude Code) that
// works for the person at the keyboard: this is the part that talks to the channel, to the person and to the agent.
//
//   amsg [<channel>] [--name N] [--dir received] [--auto-accept] [--update-files] [--host | --guest] [--no-lan] [--stun] [--max-mb N]
//                  [--json] [--exclude name]... [--include-git] [--keep-exec] [--derp [N]] [--derp-host name] [--freenet] [--pair host|CODE] [--derp-only] [--auto-reconnect]
//                  [--agent [model]] [--agent-model M] [--agent-cmd claude] [--agent-tools Read,Glob] [--allow ask|all] [--agent-dir folder]
//                  [--listen mentions|all|none] [--agent-trust ask|members|name,name] [--allow-remote-agent]
//
// The first one to open a channel hosts it; the others find it by the channel name on the same computer or network. Over the
// internet one pastes the code of the other (--code shows yours). What you type goes to the group only with @name, --to or --all.
// With an agent (--agent at the start, or --spawn later) what you type goes to YOUR agent only, and the agent talks to the group by itself
// when it has something to say; to speak to everybody yourself use --all. Lines typed here:
//   hello                        to your agent (no agent: to all members)      --all hello          to all members
//   --to bob text                to one member                                 --send bob path     a file or a whole folder (all = everybody)
//   --spawn [model]              start your agent (model: haiku, sonnet, opus or a full id)   --dismiss   end it
//   --spawn bob [model]          ask bob to start their agent  --dismiss bob   ask them to end it (bob decides: --yes agent / --no agent)
//   --cmd bob /compact           ask bob to run a slash command on their agent (--private is the same; they decide)
//   --subscribe_idle bob          tell my agent (no tokens spent on watching) when bob's agent goes idle, with its last message; bob agrees
//   --kick bob  --ban bob  --close_group   only the host: dismiss bob's agent / remove bob / close every program of the group
//   --remote bob  --remote_disable [bob]  --run bob <cmd>   bob may run commands on THIS device and give orders to its agent / take it back / run a command on bob's device
//                                (a device without a keyboard: --headless --password P --remote bob, see remote.odin)
//   --log DIR                    (a start flag) write the log of this instance in DIR: messages, typed lines, what the agent does; read it with tool/logview (log.odin)
//   --agents                     who has an agent         --listen all|mentions|none   what the channel passes to your agent
//   --trust ask|members|bob,carol   how far your agent believes other members: ask (default) = it asks you first, members = it does what
//                                any member asks with its tools, a list = only those members
//   --yes 3  --no 3              answer an offer           --cancel 3          stop a transfer
//   --who  --code  --quit  --help   <a pasted code> joins or accepts a reply
// amsg --version [--check]: the version and the commit this build was made from (tool/build records it); --check asks GitHub if it is the newest (exit code 0: up to date).
// Only a line that starts with "--" and a letter is a tool command; everything else, "/" lines included, is a message (to the agent when
// there is one). A line that must start with "--" is sent with a space in front of it.
// The agent has no shell and no files, only the tools of the channel (say, tell, send from --agent-dir, inbox, who): what other members write
// reaches it only when it names it ("@<yourname>-agent", or everything with --listen all). Other members can only ask for an agent here;
// --allow-remote-agent says yes to every such request without asking you (it costs your Claude Code usage).
// --derp: find the others over the internet by the channel name alone, through a free Tailscale DERP relay (no account, nothing to paste).
// Everybody uses the same relay: N is its number (see peer_to_peer/tool/derp), without N the fastest one is looked for (so give N when members start
// at different places). --derp-only sends everything through the relay (no addresses offered): for tests and privacy.
// --freenet: find the others over the internet through the public Freenet network (no account, nothing to paste, no node program to install): the host
// leaves its invite in a room made from the channel name and password. A separate way from --derp (the Tailscale relays), they may be combined. There
// is no relay, but when no direct path works the text goes through the notes of the room itself (the mailbox: seconds of delay, no files). Finding takes some seconds. Use a password: the name and password make the room.
// --derp-host name: any DERP server by name instead of the built in list (a relay of your own, or a current one from `derp -- map`).
// --reconnect (a command) closes this member and joins the channel again; --auto-reconnect does it by itself when the host is lost, so
// the channel finds a new host (whoever searches first takes over) and everybody comes back.
// A folder is sent as one new folder at the receiver, all or nothing, without .git, node_modules, __pycache__, .DS_Store and
// whatever --exclude names (a name, or *.ext); --include-git keeps .git. Received folders keep executable bits only with --keep-exec.
//
// Output: one event per line. Text mode: "<name> text", "<name> (to you) text", "* ..." for everything else. With --json every line
// is one JSON object ({"event":"text","from":"bob","to":"all","text":"..."}), for programs and agents to read.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import ai "../.."
import p2p "../../../peer_to_peer"

// A typed line goes to an agent whole: room for the longest that a borrowed one takes (ai.EMBED_MAX), less what is put in front of it.
MAX_LINE :: ai.EMBED_MAX - 1024
LINE_QUEUE :: 32
MAX_EXCLUDES :: 32

LineQueue :: struct {
    mutex: sync.Mutex,
    lines: [LINE_QUEUE][MAX_LINE]byte,
    lengths: [LINE_QUEUE]int,
    head: int,
    count: int,
    closed: bool,
}

lines: LineQueue
session: ^ai.Session
autostart_agent: bool
autostart_model: string
headless: bool
remote_names: [dynamic]string
json_mode: bool
compact_mode: bool                        // --compact, or run by an agent: questions without a box, no fragments of an answer (see CompactWanted)
verbose: bool                            // --verbose: also what happens by itself (joins, statuses, what the agent uses)
auto_reconnect: bool
reopen_requested: bool
remembered_group: string                // the group of the last run, filled into the settings page (nothing is joined by itself)
remembered_password: string             // of that group
relay_wanted: bool                       // find the others over the internet through a DERP relay (the number is picked when the group is joined)
current: ai.MessengerConfig              // what the channel is opened with now; `--name`, `--group` and `--password` typed change it
idle: bool                               // no group: the program runs, the messenger is not open (started without a group, or `--leave`)
leave_requested: bool
invite_requested: bool                   // the settings page's "Invite someone" button: handled like the typed --invite
excludes: [MAX_EXCLUDES]string
exclude_count: int
own_prompts: ^ai.Prompts
folder_start, model_start: string        // --folder and --model: resolved by the agent the line names, after the arguments are read
allow_start: string                      // --allow MODE at the start: the allow mode of the agent the line names (--embed or --agent)
embed_name: string                       // --embed: whose agent works here
embed_model: string
embed_again: bool                        // the embed asked for at the start or typed: asked again when the channel is joined again after its host was lost
embed_again_name, embed_again_model: string
ask_text: string                         // --ask: one line for the agent, print the answer, end
ask_sent: bool
ask_since: i64
lend_names: [dynamic]string
share_names: [dynamic]string             // --share: who may see and type to your agent
join_name: string                        // --join: whose agent is joined
control_names: [dynamic]string
launch: ai.Launch                        // the settings the program was started with, for --get-config
writing: bool                            // an answer that is still being written is on the screen
line_open: bool                          // and the cursor is in the middle of its line

ASK_WAIT_MS :: 120000                    // how long --ask waits for the agent to be there
paste_trigger: ai.PromptTrigger          // a prompt is being pasted: every line is part of it until --end
pasting: bool
reply_shown: bool                        // the reply to a pasted code is on the screen: it is not announced a second time
paste: [ai.PROMPT_TEXT_MAX]byte
paste_length: int
paste_overflow: bool

main :: proc() {
    ConsoleUtf8()
    ConsoleSignalsInstall()
    if len(os.args) == 2 && os.args[1] == "--mcp-bridge" {
        ai.McpServe()                                  // started by the agent's Claude Code: the channel as tools, nothing else on stdout
        return
    }
    arguments: []string = os.args
    // two helps: a person gets the commands of the keyboard, an agent only its tools (help.odin)
    for argument in os.args[1:] {
        switch argument {
        case "--version":
            // which build this is (and with --check whether it is the newest commit of the repository)
            Println(ai.VersionText())
            for other in os.args[1:] {
                if other == "--check" {
                    up_to_date, text := ai.VersionCheck()
                    Println(text)
                    Exit(0 if up_to_date else 1)
                }
            }
            return
        case "--help", "-h":
            Print(ai.HelpFor())
            return
        case "--agent-help":
            Print(ai.HelpAgent())
            return
        }
    }
    if ai.HelpInAgent() {
        // run from inside an agent (it was given a shell): this program is for people, an agent has its channel tools
        fmt.eprint(ai.HelpAgent())
        Exit(2)
    }
    config: ai.MessengerConfig
    // amsg is for one's own devices and for people one knows: everything is allowed unless the line or the person restricts it
    session_config: ai.SessionConfig = {
        agent_command = "claude", agent_dir = "agent_files", agent_allow_all = true, embed_allow = .ALL, allow_remote = true, trust = .MEMBERS, prompts_open = true, // local-ok
    }
    remote_given, trust_given: bool
    config.lan = true
    config.receive_dir = "received"
    include_git: bool
    use_derp: bool
    pair_text: string                    // --pair host | the code of the other side
    pair_words: int = 2                  // --pair-words N: words in the code of --pair host
    get_config: bool                                         // print them as one line and end
    compact_flag, compact_off: bool                          // --compact, --no-compact
    get_config_shell: ai.LaunchShell = DefaultShell()
    own_prompts = new(ai.Prompts)
    session_config.prompts = own_prompts
    for name in ([?]string{".git", "node_modules", "__pycache__", ".DS_Store"}) {
        excludes[exclude_count] = name
        exclude_count += 1
    }
    for i := 1; i < len(arguments); i += 1 {
        argument: string = arguments[i]
        switch argument {
        case "--name":
            i += 1
            config.name = arguments[i] if i < len(arguments) else ""
        case "--password":
            i += 1
            config.password = arguments[i] if i < len(arguments) else ""
        case "--dir":
            i += 1
            config.receive_dir = arguments[i] if i < len(arguments) else "received"
        case "--auto-accept":
            config.auto_accept = true
        case "--update-files":
            config.update_existing = true
        case "--host":
            config.role = .HOST
        case "--guest":
            config.role = .GUEST
        case "--no-lan":
            config.lan = false
        case "--stun":
            config.use_stun = true
        case "--derp":
            use_derp = true
            if i + 1 < len(arguments) {
                number, is_number := strconv.parse_int(arguments[i + 1])
                if is_number {
                    config.derp_server = number
                    i += 1
                }
            }
        case "--derp-host":
            i += 1
            if i >= len(arguments) {
                fmt.eprintln("--derp-host needs a name, for example derp.example.com or derp.example.com:8443")
                Exit(2)
            }
            use_derp = true
            config.derp_server = p2p.DERP_CUSTOM
            config.derp_host = arguments[i]
        case "--auto-reconnect":
            auto_reconnect = true
        case "--freenet":
            config.freenet = true
        case "--derp-only":
            use_derp = true
            config.link.derp_only = true
        case "--pair-words":
            i += 1
            pair_words, _ = strconv.parse_int(arguments[i] if i < len(arguments) else "")
            if pair_words < 2 || pair_words > p2p.PAIR_CODE_WORDS_MAX {
                fmt.eprintfln("--pair-words needs a number 2..%d (words in the code of --pair host)", p2p.PAIR_CODE_WORDS_MAX)
                Exit(2)
            }
        case "--pair":
            i += 1
            pair_text = arguments[i] if i < len(arguments) else ""
            if pair_text == "" {
                fmt.eprintln("--pair needs the word host (makes a code) or the code the other side gives you")
                Exit(2)
            }
        case "--get-config":
            get_config = true
            if i + 1 < len(arguments) {
                if shell, shell_ok := ShellFromText(arguments[i + 1]); shell_ok {
                    get_config_shell = shell
                    i += 1
                }
            }
        case "--json":
            json_mode = true
        case "--compact":
            compact_flag = true
        case "--no-compact":
            compact_off = true
        case "--verbose":
            verbose = true
        case "--keep-exec":
            config.keep_executable = true
        case "--include-git":
            include_git = true
        case "--exclude":
            i += 1
            if i >= len(arguments) || exclude_count >= MAX_EXCLUDES {
                fmt.eprintln("--exclude needs a name (or *.ext), at most 28 of them")
                Exit(2)
            }
            excludes[exclude_count] = arguments[i]
            exclude_count += 1
        case "--agent":
            autostart_agent = true
            if i + 1 < len(arguments) && !strings.has_prefix(arguments[i + 1], "--") {
                i += 1
                autostart_model = arguments[i]
            }
        case "--agent-model":
            i += 1
            session_config.agent_model = arguments[i] if i < len(arguments) else ""
        case "--agent-cmd":
            i += 1
            session_config.agent_command = arguments[i] if i < len(arguments) else "claude"
        case "--agent-tools":
            i += 1
            session_config.agent_tools = arguments[i] if i < len(arguments) else ""
        case "--agent-dir":
            i += 1
            session_config.agent_dir = arguments[i] if i < len(arguments) else "agent_files"
        case "--log":
            i += 1
            if i >= len(arguments) || strings.has_prefix(arguments[i], "--") {
                fmt.eprintln("--log needs a folder for the log of this instance")
                Exit(2)
            }
            session_config.log_dir = arguments[i]
        case "--prompts", "--prompt":
            i += 1
            value: string = arguments[i] if i < len(arguments) else ""
            message: string
            ok: bool
            if argument == "--prompts" {
                message, ok = ai.PromptsLoadFile(own_prompts, value)
            } else {
                message, ok = ai.PromptsApply(own_prompts, value)
            }
            if !ok {
                fmt.eprintfln("%s: %s", argument, message)
                Exit(2)
            }
            fmt.eprintln(message)                          // (names the sections a newer file has and this build left out)
        case "--embed":
            i += 1
            if i >= len(arguments) || strings.has_prefix(arguments[i], "--") {
                fmt.eprintln("--embed needs the name of the member whose agent works here")
                Exit(2)
            }
            embed_name = arguments[i]
            if i + 1 < len(arguments) && !strings.has_prefix(arguments[i + 1], "--") && config.channel != "" {
                i += 1
                embed_model = arguments[i]
            }
        case "--allow":
            // the mode of the agent of this line: known from the context, so it follows --embed member [model] or --agent
            i += 1
            allow_start = arguments[i] if i < len(arguments) else ""
            if _, allow_ok := ai.EmbedAllowFromText(allow_start); !allow_ok {
                fmt.eprintln("--allow needs ask, read, edit or all (a command rule is typed in a running amsg)")
                Exit(2)
            }
        case "--agent-allow":
            i += 1
            word: string = arguments[i] if i < len(arguments) else ""
            if word != "ask" && word != "all" {
                fmt.eprintln("--agent-allow needs ask or all")
                Exit(2)
            }
            session_config.agent_allow_all = word == "all"
        case "--embed-allow":
            i += 1
            allow, allow_ok := ai.EmbedAllowFromText(arguments[i] if i < len(arguments) else "")
            if !allow_ok {
                fmt.eprintln("--embed-allow needs ask, read, edit or all")
                Exit(2)
            }
            session_config.embed_allow = allow
        case "--device":
            // what a borrowed agent may reach on this device: none, folder, full, default
            i += 1
            switch strings.to_lower(arguments[i] if i < len(arguments) else "", context.temp_allocator) {
            case "none":
                session_config.embed_scope = .NONE
            case "folder":
                session_config.embed_scope = .FOLDER
                session_config.embed_allow = .ASK       // paired: a command cannot be confined to a folder, so all of them ask (--allow after it changes that)
            case "full":
                session_config.embed_scope = .FULL
            case "default":
                session_config.embed_scope = .DEFAULT
            case:
                fmt.eprintln("--device needs none, folder, full or default")
                Exit(2)
            }
        case "--others-prompt":
            // may other members send prompts to the agent of this session (@name-agent text)
            i += 1
            switch strings.to_lower(arguments[i] if i < len(arguments) else "", context.temp_allocator) {
            case "on":
                session_config.prompts_open = true
            case "off":
                session_config.prompts_open = false
            case:
                fmt.eprintln("--others-prompt needs on or off")
                Exit(2)
            }
        case "--folder":
            // the folder of the agent this line names: where a borrowed agent works here (--embed), else where your own agent keeps its files
            i += 1
            folder_start = arguments[i] if i < len(arguments) else ""
        case "--model":
            // the model of the agent this line names: the one --embed asks for when it names none, else the one your own agent starts with
            i += 1
            model_start = arguments[i] if i < len(arguments) else ""
        case "--embed-dir":
            i += 1
            session_config.embed_dir = arguments[i] if i < len(arguments) else ""
        case "--join":
            i += 1
            if i >= len(arguments) || strings.has_prefix(arguments[i], "--") {
                fmt.eprintln("--join needs the name of the member whose agent to join")
                Exit(2)
            }
            join_name = arguments[i]
        case "--share", "--lend", "--control":
            i += 1
            if i >= len(arguments) || strings.has_prefix(arguments[i], "--") {
                fmt.eprintfln("%s needs the name of a member", argument)
                Exit(2)
            }
            append(&share_names if argument == "--share" else &lend_names if argument == "--lend" else &control_names, arguments[i])
        case "--owner-password":
            i += 1
            session_config.owner_password = arguments[i] if i < len(arguments) else ""
        case "--ask":
            i += 1
            ask_text = arguments[i] if i < len(arguments) else ""
            if ask_text == "" {
                fmt.eprintln("--ask needs the line for the agent")
                Exit(2)
            }
        case "--headless":
            headless = true                                  // no keyboard: do not read the standard input, run until closed (remote.odin)
        case "--remote":
            i += 1
            if i >= len(arguments) || strings.has_prefix(arguments[i], "--") {
                fmt.eprintln("--remote needs the name of the member that may control this device (all: every member)")
                Exit(2)
            }
            append(&remote_names, arguments[i])
        case "--remote-dir":
            i += 1
            session_config.remote_dir = arguments[i] if i < len(arguments) else ""
        case "--remote-timeout":
            i += 1
            seconds, seconds_ok := strconv.parse_int(arguments[i] if i < len(arguments) else "")
            if !seconds_ok || seconds < 1 {
                fmt.eprintln("--remote-timeout needs a number of seconds")
                Exit(2)
            }
            session_config.remote_timeout_ms = i64(seconds) * 1000
        case "--allow-remote-agent", "--ask-remote-agent":
            session_config.allow_remote = arguments[i] == "--allow-remote-agent"
            remote_given = true
        case "--agent-trust", "--trust":
            trust_given = true
            i += 1
            mode, trusted, trust_message, trust_ok := ai.SessionParseTrust(arguments[i] if i < len(arguments) else "")
            if !trust_ok {
                fmt.eprintln(trust_message)
                Exit(2)
            }
            session_config.trust = mode
            session_config.trusted = strings.clone(trusted)
        case "--listen":
            i += 1
            mode, mode_ok := ListenFromText(arguments[i] if i < len(arguments) else "")
            if !mode_ok {
                fmt.eprintln("--listen needs mentions, all or none")
                Exit(2)
            }
            session_config.listen = mode
        case "--max-mb":
            i += 1
            megabytes, ok := strconv.parse_int(arguments[i] if i < len(arguments) else "")
            if !ok || megabytes < 0 {
                fmt.eprintln("--max-mb needs a number")
                Exit(2)
            }
            config.max_file_size = u64(megabytes) * 1024 * 1024
        case:
            if strings.has_prefix(argument, "--") || config.channel != "" {
                fmt.eprintfln("unknown argument %s", argument)
                Exit(2)
            }
            config.channel = argument
        }
    }
    if pair_text != "" {
        if config.channel != "" || config.password != "" {
            fmt.eprintln("--pair makes the group and its password itself: leave out the group name and --password")
            Exit(2)
        }
        PairStart(&config, pair_text, pair_words)
    }
    if config.password == "" {
        // the environment keeps it out of the process list and the shell history
        config.password = os.get_env("AMSG_PASSWORD", context.allocator)
    }
    if len(remote_names) > 0 {
        // a name alone is no proof of who is behind it; the password of the channel is what keeps a stranger from taking the name
        if config.password == "" {
            fmt.eprintln("--remote NAME (or all) gives the member of that name (every member) control of this device whenever they join: that needs a --password (or AMSG_PASSWORD) on the channel")
            Exit(2)
        }
        session_config.remote_names = strings.join(remote_names[:], ",")
    }
    if len(lend_names) > 0 {
        if config.password == "" {
            fmt.eprintln("--lend NAME gives that name an agent on your account without asking: that needs a --password (or AMSG_PASSWORD) on the channel")
            Exit(2)
        }
        session_config.lend_names = strings.join(lend_names[:], ",")
    }
    if len(share_names) > 0 {
        if config.password == "" {
            fmt.eprintln("--share NAME lets that name see your agent and type to it whenever they join: that needs a --password (or AMSG_PASSWORD) on the channel")
            Exit(2)
        }
        session_config.share_names = strings.join(share_names[:], ",")
    }
    if join_name != "" && (embed_name != "" || autostart_agent) {
        fmt.eprintln("--join does not go together with --embed or --agent: one agent per terminal")
        Exit(2)
    }
    session_config.control_names = strings.join(control_names[:], ",")
    if session_config.owner_password == "" {
        session_config.owner_password = os.get_env("AMSG_OWNER_PASSWORD", context.allocator)
    }
    if embed_name != "" && autostart_agent {
        fmt.eprintln("--embed and --agent do not go together: one agent per terminal")
        Exit(2)
    }
    if folder_start != "" {
        if embed_name != "" {
            session_config.embed_dir = folder_start
        } else {
            session_config.agent_dir = folder_start
        }
    }
    if model_start != "" {
        if embed_name != "" {
            embed_model = model_start if embed_model == "" else embed_model
        } else {
            session_config.agent_model = model_start
        }
    }
    if allow_start != "" {
        mode, _ := ai.EmbedAllowFromText(allow_start)
        switch {
        case embed_name != "":
            session_config.embed_allow = mode
        case autostart_agent && (mode == .ASK || mode == .ALL):
            session_config.agent_allow_all = mode == .ALL
        case autostart_agent:
            fmt.eprintln("--allow read and edit are for a borrowed agent (--embed); your own agent takes ask or all")
            Exit(2)
        case:
            // no agent named: the mode for all of them; "ask" also asks before others start or borrow yours, and believes them less
            session_config.embed_allow = mode
            if mode == .ASK || mode == .ALL {
                session_config.agent_allow_all = mode == .ALL
                if !remote_given {
                    session_config.allow_remote = mode == .ALL
                }
                if !trust_given {
                    session_config.trust = .MEMBERS if mode == .ALL else .ASK
                }
            }
        }
    }
    if ask_text != "" {
        if embed_name == "" && !autostart_agent {
            fmt.eprintln("--ask needs an agent to ask: --embed <member>, or --agent")
            Exit(2)
        }
        headless = true                                      // one line in, the answer out: the standard input is nobody's
    }
    if config.channel == "" && (headless || ask_text != "") {
        fmt.eprintln("amsg --help lists everything. usage: amsg <channel> [--name N] [--dir received] [--auto-accept] [--update-files] [--host | --guest] [--no-lan] [--stun] [--max-mb N] [--json] [--exclude name] [--include-git] [--keep-exec] [--derp [N] | --derp-host name] [--derp-only] [--auto-reconnect] [--password P] [--agent [model]] [--agent-model M] [--agent-cmd claude] [--agent-tools Read,Glob] [--agent-dir folder] [--listen mentions|all|none] [--agent-trust ask|members|name,name] [--allow-remote-agent]")
        Exit(2)
    }
    if include_git {
        for i in 0 ..< exclude_count {
            if excludes[i] == ".git" {
                excludes[i] = excludes[exclude_count - 1]
                exclude_count -= 1
                break
            }
        }
    }
    if config.name == "" {
        config.name = os.get_env("USERNAME", context.temp_allocator)
        if config.name == "" {
            config.name = os.get_env("USER", context.temp_allocator)
        }
        if config.name == "" {
            config.name = "member"
        }
    }

    session_config.excludes = excludes[:exclude_count]
    if folder := SettingsFolder(); folder != "" {
        session_config.rules_file = fmt.aprintf("%s/permissions.txt", folder)
    }
    session_config.nobody_to_ask = headless              // --ask and --headless read no keyboard
    program, program_error := os.get_executable_path(context.allocator)
    compact_mode = CompactWanted(compact_flag, compact_off)
    session_config.compact = compact_mode
    folder, folder_error := os.get_working_directory(context.allocator)
    launch = {
        messenger = config, session = session_config, prompts = own_prompts,
        program = program if program_error == nil else os.args[0], folder = folder if folder_error == nil else ".",
        json = json_mode, compact = compact_flag, verbose = verbose, auto_reconnect = auto_reconnect, headless = headless && ask_text == "",
        relay = use_derp, excludes = excludes[:exclude_count], full_defaults = true,
        agent = autostart_agent, agent_model = autostart_model, embed_name = embed_name, embed_model = embed_model, join_name = join_name,
    }
    if get_config {
        // from the command line: only what was given there, nothing is opened
        PrintConfig(get_config_shell, nil)
        return
    }

    if ScreenStart() {
        // a person at a terminal: the screen of screen.odin (what is typed is read by it, not by ReadLines)
        session_config.watch = true                      // only a person needs to see what a borrowed agent does
    }
    if ask_text == "" {
        Info(ai.VersionText())                           // which build is running is the first thing to know when something looks old
    }

    if use_derp && config.derp_server == 0 {
        Detail("looking for the fastest DERP relay (free Tailscale relays, no account)...")
        candidates: [6]int = {4, 8, 1, 14, 22, 2}
        config.derp_server = p2p.DerpRace(candidates[:], 6000)
        if config.derp_server == 0 {
            Info("no DERP relay answered (offline, or TCP 443 to them is blocked): only the same network can be found")
        } else {
            Info(fmt.tprintf("using the relay %s (%s); other members must pass --derp %d", p2p.DERP_SERVERS[config.derp_server - 1].host, p2p.DERP_SERVERS[config.derp_server - 1].place, config.derp_server))
        }
    } else if use_derp && config.derp_server != p2p.DERP_CUSTOM && (config.derp_server < 1 || config.derp_server > len(p2p.DERP_SERVERS)) {
        Eprintln(fmt.tprintf("--derp N: N is 1..%d", len(p2p.DERP_SERVERS)))
        Exit(2)
    }
    m: ^ai.Messenger = new(ai.Messenger)
    if problem := ai.NameProblem(config.name); problem != "" {
        cleaned: string = ai.NameClean(config.name)      // the account's name may not be one (`@`, a space...); a name given with --name is told about
        if len(os.args) > 1 {
            Eprintln(fmt.tprintf("%s: using %s", problem, cleaned))
        }
        config.name = cleaned
    }
    config.name = strings.clone(config.name)             // typed names replace it later, and the screen shows it while no group is open
    if len(os.args) == 1 {
        // started with nothing: what the page was left with last time
        if stored, found := StoredLoad(); found {
            config.name = ai.NameClean(stored.name) if stored.name != "" else config.name
            config.role = SETTINGS_ROLE_VALUES[stored.role]
            config.lan, config.use_stun, config.auto_accept = stored.lan, stored.stun, stored.accept
            use_derp, auto_reconnect, verbose = stored.relay, stored.rejoin, stored.verbose
            config.freenet = stored.freenet
            remembered_group, remembered_password = stored.group, stored.password
            if config.password == "" {                   // AMSG_PASSWORD goes first
                config.password = stored.password
            }
            agent_pick = {choice = int(stored.agent_choice), command = stored.agent_command, model = stored.agent_model, member = stored.member}
            if stored.grants {
                // the page "Agents and control" as it was left (the owner's choice: it is what he set last time). A name needs the password of
                // the group, as when it is typed.
                session_config.embed_allow = ai.EmbedAllow(stored.embed_allow)
                session_config.embed_scope = ai.EmbedScope(stored.embed_scope)
                session_config.listen = ai.ListenMode(stored.listen)
                session_config.agent_allow_all, session_config.allow_remote, session_config.prompts_open = stored.agent_all, stored.others_start, !stored.prompts_off
                if config.password != "" {
                    session_config.remote_names, session_config.lend_names, session_config.share_names = stored.control, stored.lend, stored.share
                }
                launch.session = session_config
            }
            for i := min(stored.group_count, GROUPS_KEPT) - 1; i >= 0; i -= 1 {
                ChannelSeen(stored.groups[i])             // oldest first, so the newest ends in front
            }
            launch.messenger, launch.relay, launch.auto_reconnect, launch.verbose = config, use_derp, auto_reconnect, verbose
        }
    }
    if config.freenet && len(config.freenet_gateways) == 0 {
        p2p.FreenetGatewaysPrefetch()                    // freenet.org's gateway list is read while the screen comes up
    }
    current = config
    relay_wanted = use_derp
    ChannelSeen(config.channel)
    if config.channel == "" {
        idle = true
        m.phase = .CLOSED
        m.config.name = config.name
        Info("no group yet: --group <name> joins one (--name <name> changes who you are, --password <text> sets the password of the group)")
        if scr.active && len(os.args) == 1 {
            SettingsOpen()                               // started with nothing: ask for it
        }
    } else if !ai.MessengerOpen(m, config, p2p.LinkNow()) {
        Eprintln("cannot open the UDP socket")
        Exit(1)
    } else {
        Detail(fmt.tprintf("channel \"%s\" as %s, finding addresses%s...", config.channel, config.name, " and looking for a host" if config.role != .HOST else ""))
    }
    launch.messenger.derp_server = config.derp_server        // the relay that was picked
    session = new(ai.Session)
    if !ai.SessionInit(session, m, session_config) {
        Info("cannot open the local door for the agent: --agent will not work")
    }
    if !idle {
        NoPasswordNote(session, config.password)
    }
    if session_config.log_dir != "" {
        if session.log.enabled {
            Detail(fmt.tprintf("logging to %s", ai.LogPath(&session.log)))
        } else {
            Info(fmt.tprintf("cannot write a log in %s: going on without one", session_config.log_dir))
        }
    }
    if !headless && !scr.active {
        thread.create_and_start(ReadLines, context)
    }
    if embed_name != "" {
        message, ok := ai.EmbedStart(session, embed_name, embed_model, p2p.LinkNow())
        if !ok {
            Eprintln(message)
            Exit(2)
        }
        Detail(message)
        embed_again, embed_again_name, embed_again_model = ask_text == "", embed_name, embed_model
    }
    if join_name != "" {
        message, ok := ai.ShareJoin(session, join_name)
        if !ok {
            Eprintln(message)
            Exit(2)
        }
        Detail(message)
    }
    ask_since = p2p.LinkNow()
    Loop(m)
}

// ============================================================ --get-config

// Git Bash on Windows says what it is in MSYSTEM.
DefaultShell :: proc() -> ai.LaunchShell {
    when ODIN_OS == .Windows {
        return .SH if os.get_env("MSYSTEM", context.temp_allocator) != "" else .POWERSHELL
    } else {
        return .SH
    }
}

ShellFromText :: proc(text: string) -> (shell: ai.LaunchShell, ok: bool) {
    switch strings.to_lower(text, context.temp_allocator) {
    case "sh", "bash":
        return .SH, true
    case "powershell", "pwsh":
        return .POWERSHELL, true
    }
    return
}

// The settings of the program as they are now. `running` nil: no session yet.
RunningLaunch :: proc(running: ^ai.Session) -> ai.Launch {
    l: ai.Launch = launch
    if running != nil {
        ai.LaunchFromSession(&l, running)
        l.verbose = verbose
    }
    return l
}

// To the screen of the person only: it holds the passwords. `running` nil: no session yet.
PrintConfig :: proc(shell: ai.LaunchShell, running: ^ai.Session) {
    l: ai.Launch = RunningLaunch(running)
    PrintConfigLine(shell, &l, running)
}

PrintConfigLine :: proc(shell: ai.LaunchShell, l: ^ai.Launch, running: ^ai.Session) {
    line: string = ai.LaunchLine(l, shell)
    left_out: string = ai.LaunchLeftOut(l, running)
    if json_mode {
        Printfln(`{{"event":"config","line":%s,"left_out":%s}}`, Json(line), Json(left_out))
        return
    }
    secret: bool = l.messenger.password != "" || l.session.owner_password != ""
    Info(fmt.tprintf("one line for %s that starts amsg like this%s:", "PowerShell" if shell == .POWERSHELL else "sh", " (it holds your passwords)" if secret else ""))
    Println(line)
    if left_out != "" {
        Info(fmt.tprintf("not in the line: %s", left_out))
    }
}

// ============================================================ output: text lines or JSON objects

// A string as a JSON string literal (temp allocator).
Json :: proc(text: string) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    strings.write_byte(&builder, '"')
    for i in 0 ..< len(text) {
        c: u8 = text[i]
        switch c {
        case '"':
            strings.write_string(&builder, `\"`)
        case '\\':
            strings.write_string(&builder, `\\`)
        case '\n':
            strings.write_string(&builder, `\n`)
        case '\r':
            strings.write_string(&builder, `\r`)
        case '\t':
            strings.write_string(&builder, `\t`)
        case:
            if c < 32 {
                fmt.sbprintf(&builder, `\u%04x`, int(c))
            } else {
                strings.write_byte(&builder, c)
            }
        }
    }
    strings.write_byte(&builder, '"')
    return strings.to_string(builder)
}

// The compact output (questions without a box, no fragments of an answer) is for a program or an agent that reads it. The visual one stays
// the default for a person. Compact: asked for, or the environment says an agent runs this (Claude Code sets CLAUDECODE, amsg sets AMSG_AGENT
// for the programs of its own agent); `--no-compact` or AMSG_COMPACT=0 keeps the visual one, AMSG_COMPACT=1 asks for the compact one.
CompactWanted :: proc(flag: bool, off: bool) -> bool {
    setting: string = os.get_env("AMSG_COMPACT", context.temp_allocator)
    if off || setting == "0" {
        return false
    }
    return flag || setting != "" || os.get_env("AMSG_AGENT", context.temp_allocator) != "" || os.get_env("CLAUDECODE", context.temp_allocator) != ""
}

// What the tool does by itself: nobody asked, so only --verbose (and programs, --json) see it.
Detail :: proc(text: string) {
    if verbose || json_mode {
        Info(text)
    }
}

// Everything the program prints goes through these: into the log of the screen when a person has a terminal (screen.odin), else to stdout.
Printfln :: proc(format: string, args: ..any) {
    if scr.active {
        ScreenWrite(fmt.tprintfln(format, ..args))
        return
    }
    fmt.printfln(format, ..args)
}

Printf :: proc(format: string, args: ..any) {
    if scr.active {
        ScreenWrite(fmt.tprintf(format, ..args))
        return
    }
    fmt.printf(format, ..args)
}

Println :: proc(args: ..any) {
    if scr.active {
        ScreenWrite(fmt.tprintln(..args))
        return
    }
    fmt.println(..args)
}

Print :: proc(args: ..any) {
    if scr.active {
        ScreenWrite(fmt.tprint(..args))
        return
    }
    fmt.print(..args)
}

// Before anything else is printed: the line of an answer that is being written is ended. What comes of it later starts a new one.
// A whole reply of your own or a borrowed agent. A long one comes in pieces, those after the first start with a newline (`ai.AgentPushText`).
AgentReply :: proc(text: string) {
    rest: string = strings.trim_prefix(text, "\n")
    if len(rest) < len(text) && ScreenAgentContinue() {
        Println(rest)
    } else {
        ScreenAgentBegin("<agent> ", "")
        Printfln("<agent> %s", rest)
    }
    ScreenAgentEnd()
}

EndWriting :: proc() {
    if line_open {
        Println()
    }
    writing, line_open = false, false
    ScreenAgentEnd()
}

// A last word on stderr: the screen (when there is one) is given back first, else it would be gone with it.
Eprintln :: proc(text: string) {
    ScreenStop()
    fmt.eprintln(text)
}

// Something the tool says (not a message from a member).
Info :: proc(text: string) {
    EndWriting()
    if json_mode {
        Printfln(`{{"event":"info","text":%s}}`, Json(text))
    } else {
        Printfln("* %s", text)
    }
}

ShowCode :: proc(m: ^ai.Messenger, title: string) {
    buffer: [p2p.CODE_TEXT_MAX]byte
    code: string = ai.MessengerCode(m, buffer[:])
    if code == "" {
        Info("no code yet (still looking for a host, or finding addresses)")
        return
    }
    // the code alone does not open a channel with a password: say so where it is copied from
    note: string = title if m.config.password == "" else fmt.tprintf("%s; the other side needs the same --password", title)
    EndWriting()
    if json_mode {
        Printfln(`{{"event":"code","code":%s,"note":%s}}`, Json(code), Json(note))
    } else {
        Printfln("* %s:", note)
        Printfln("CODE: %s", code)
    }
}

ShowEvent :: proc(m: ^ai.Messenger, event: ^ai.Event) {
    text: string = ai.EventText(event)
    name: string = ai.MessengerName(m, event.member)
    if json_mode {
        ShowEventJson(m, event, text, name)
        return
    }
    // quiet: members talk, offer and send; the rest of the channel's life is for --verbose
    if !verbose {
        #partial switch event.kind {
        case .CONNECTED, .MEMBER_JOINED, .MEMBER_LEFT, .FILE_PROGRESS:
            return
        case .FILE_OFFERED:
            if m.config.auto_accept {
                return                           // nothing to answer: the line that it arrived follows
            }
        case .FILE_DONE:
            if event.ok && !event.incoming && scr.active {
                return                           // a person at the terminal sees the upload leave; a script that reads the output has no other sign that it ended
            }
        }
    }
    #partial switch event.kind {
    case .TEXT, .FILE_OFFERED, .FILE_PROGRESS, .FILE_DONE, .CONNECTED, .MEMBER_JOINED, .MEMBER_LEFT, .ERROR:
        EndWriting()
    }
    switch event.kind {
    case .NONE:
    case .CONNECTED:
        Printfln("* connected as %s (member %d)%s", ai.MessengerName(m, ai.MessengerSelf(m)), ai.MessengerSelf(m), ", hosting" if m.is_host else "")
    case .MEMBER_JOINED:
        Printfln("* %s joined", text)
    case .MEMBER_LEFT:
        Printfln("* %s left", text)
    case .TEXT:
        // what a member wrote must not be able to drive the terminal
        text = ai.RemoteClean(text)
        speaker: string = fmt.tprintf("%s's agent", name) if event.agent else name
        to_you: string = "" if event.to == ai.ALL else "(to you) "
        if event.agent {
            ScreenAgentBegin(fmt.tprintf("<%s> %s", speaker, to_you), fmt.tprintf("%s %s", speaker, to_you))
        } else {
            ScreenStamp()                                // what a person wrote shows when it arrived; an agent's answer, notes and prompts do not
        }
        Printfln("<%s> %s%s", speaker, to_you, text)
        ScreenAgentEnd()
    case .AGENT_REQUEST, .AGENT_STATUS, .MODERATION, .AGENT_REPORT, .REMOTE_GRANT, .REMOTE_RUN, .REMOTE_OUT, .EMBED:   // the session says what it means (ShowSession)
    case .FILE_OFFERED:
        what: string = fmt.tprintf("the folder \"%s\" (%d files, %d bytes)", text, event.files, event.size) if event.folder else fmt.tprintf("the file \"%s\" (%d bytes)", text, event.size)
        Printfln("* %s offers %s: --yes %d or --no %d", name, what, event.transfer, event.transfer)
    case .FILE_PROGRESS:
        Printfln("* transfer %d %s: %d of %d bytes", event.transfer, "incoming" if event.incoming else "outgoing", event.done, event.size)
    case .FILE_DONE:
        direction: string = "from" if event.incoming else "to"
        kind: string = "folder" if event.folder else "file"
        if event.ok {
            saved: string = fmt.tprintf(", saved as %s", text) if event.incoming else ""
            Printfln("* %s transfer %d %s %s done, %d bytes%s", kind, event.transfer, direction, name, event.size, saved)
        } else {
            Printfln("* %s transfer %d %s %s FAILED: %s", kind, event.transfer, direction, name, text)
        }
    case .ERROR:
        Printfln("* error: %s", text)
    }
}

ShowEventJson :: proc(m: ^ai.Messenger, event: ^ai.Event, text: string, name: string) {
    switch event.kind {
    case .NONE:
    case .CONNECTED:
        Printfln(`{{"event":"connected","id":%d,"name":%s,"host":%v}}`, ai.MessengerSelf(m), Json(ai.MessengerName(m, ai.MessengerSelf(m))), m.is_host)
    case .MEMBER_JOINED:
        Printfln(`{{"event":"joined","id":%d,"name":%s}}`, event.member, Json(text))
    case .MEMBER_LEFT:
        Printfln(`{{"event":"left","id":%d,"name":%s}}`, event.member, Json(text))
    case .TEXT:
        Printfln(`{{"event":"text","from":%s,"from_id":%d,"to":%s,"agent":%v,"text":%s}}`, Json(name), event.member, `"all"` if event.to == ai.ALL else `"you"`, event.agent, Json(text))
    case .AGENT_REQUEST, .AGENT_STATUS, .MODERATION, .AGENT_REPORT, .REMOTE_GRANT, .REMOTE_RUN, .REMOTE_OUT, .EMBED:
    case .FILE_OFFERED:
        Printfln(`{{"event":"file_offered","from":%s,"from_id":%d,"transfer":%d,"name":%s,"size":%d,"folder":%v,"files":%d}}`, Json(name), event.member, event.transfer, Json(text), event.size, event.folder, event.files)
    case .FILE_PROGRESS:
        Printfln(`{{"event":"file_progress","member":%s,"transfer":%d,"incoming":%v,"done":%d,"size":%d}}`, Json(name), event.transfer, event.incoming, event.done, event.size)
    case .FILE_DONE:
        path: string = text if event.ok && event.incoming else ""
        message: string = "" if event.ok else text
        Printfln(`{{"event":"file_done","member":%s,"transfer":%d,"incoming":%v,"ok":%v,"folder":%v,"files":%d,"size":%d,"path":%s,"message":%s}}`, Json(name), event.transfer, event.incoming, event.ok, event.folder, event.files, event.size, Json(path), Json(message))
    case .ERROR:
        Printfln(`{{"event":"error","text":%s}}`, Json(text))
    }
}

// ============================================================ the loop and the commands

Loop :: proc(m: ^ai.Messenger) {
    config: ^ai.MessengerConfig = &current
    announced_code: bool
    close_at: i64
    reconnect_at: i64
    host_left_on_purpose: bool                           // with host_lost: the host closed (said goodbye), it did not just go silent
    host_lost: bool                                      // the reopening is because the host went (not a person's --reconnect, not a dismissed agent)
    for {
        now: i64 = p2p.LinkNow()
        if ConsoleTerminateRequested() {
            ai.SessionClose(session, now)
            if !idle { ai.MessengerClose(m) }
            Exit(0)
        }
        if m.demoted && reconnect_at == 0 {
            reconnect_at = now + 500
            Detail("another member started hosting this channel at the same moment: joining it as a guest")
        }
        if m.ended && auto_reconnect && reconnect_at == 0 {
            // a little time and a spread, so that not everybody tries to take over the channel at the same instant
            // a host that said goodbye is not coming back: only the spread, no wait that a host that was just unreachable could use
            reconnect_at = now + (300 if m.host_said_goodbye else 1500) + i64(os.get_pid() % 7) * 400
            host_lost = true
            host_left_on_purpose = m.host_said_goodbye
            if config.role == .GUEST {
                Info("the host is gone: looking for it again by itself (this member only joins, because of --guest, so it waits until a host is back)")
            } else {
                Info("the host is gone: rejoining the channel by itself in a moment (whoever is first takes over as the host)")
            }
        }
        InvitePoll()
        if invite_requested {
            invite_requested = false
            InviteStart(current.channel if !idle else "", current.password, current.freenet)
        }
        if idle {
            m.config.name = current.name                 // the status line of a program with no group shows it
        }
        if leave_requested {
            leave_requested, reopen_requested, reconnect_at = false, false, 0
            if !idle {
                ai.MessengerClose(m)
                idle = true
                Info("left the group")
            }
            m.config.channel = ""
            m.config.name = current.name
            current.channel = ""
        }
        if reopen_requested && current.channel == "" {
            reopen_requested = false
            Info("no group yet: --group <name>")
        }
        if reopen_requested || reconnect_at != 0 && now >= reconnect_at {
            reopen_requested = false
            reconnect_at = 0
            Detail("reconnecting to the channel...")
            if !idle {
                ai.MessengerClose(m)
            }
            idle = false
            if relay_wanted && current.derp_server == 0 {
                Info("looking for the fastest relay (free Tailscale relays, no account)...")
                candidates: [6]int = {4, 8, 1, 14, 22, 2}
                current.derp_server = p2p.DerpRace(candidates[:], 6000)
                if current.derp_server == 0 {
                    Info("no relay answered: only the same network can be found")
                }
            }
            config.after_host_loss = host_lost && !host_left_on_purpose
            defer config.after_host_loss = false
            if !ai.MessengerOpen(m, config^, now) {
                Info("cannot reopen the socket")
                Exit(1)
            }
            announced_code, reply_shown = false, false
            NoPasswordNote(session, config.password)
            defer host_lost = false
            if host_lost && embed_again && session.embed.borrow == .NONE {
                // the agent worked for this member until the host was lost: ask again, it waits for the host to be back
                message, _ := ai.EmbedStart(session, embed_again_name, embed_again_model, now)
                Info(message)
            }
        }
        for !idle {
            ai.MessengerUpdate(m, now)
            for {
                event, ok := ai.MessengerPoll(m)
                if !ok {
                    break
                }
                ai.SessionOnEvent(session, &event, now)
                ShowEvent(m, &event)
            }
            break
        }
        if autostart_agent && ai.MessengerReady(m) {
            autostart_agent = false
            message, spawned := ai.SessionSpawn(session, autostart_model, now)
            if spawned {
                Detail(message)
            } else {
                Info(message)
                if ask_text != "" {
                    Exit(1)                       // there is nobody to ask
                }
            }
        }
        ai.SessionUpdate(session, now)
        TerminalUpdate(now)
        for {
            out, ok := ai.SessionPoll(session)
            if !ok {
                break
            }
            ShowSession(&out)
        }
        // an order to close (or this host closing the group): a moment for the orders and the last lines to leave, then the program ends
        if session.closing {
            if close_at == 0 {
                close_at = now + 1500
            } else if now >= close_at {
                ai.SessionClose(session, now)
                if !idle { ai.MessengerClose(m) }
                Exit(0)
            }
        }
        if ask_text != "" {
            AskStep(m, now)
        }
        // the code is shown once the role is known and again on --code
        if !announced_code && !reply_shown && m.link.role != .NONE {
            announced_code = true
            // unasked, the code is only printed to those who will paste it (--stun) or want everything
            if verbose || json_mode || config.use_stun {
                ShowCode(m, "code to paste on another network (the same network finds the channel by its name)")
            }
        }
        input: [MAX_LINE]byte
        length, has_line := PopLine(input[:])
        if has_line {
            Command(m, string(input[:length]), now)             // raw: a leading space is the escape
        }
        if scr.active {
            ScreenFrame(m)                                  // waits a few milliseconds for keys, then draws
        } else {
            time.sleep(5 * time.Millisecond)
        }
    }
}

// `--ask`: sends the line when the agent is there, ends with the program when it has answered (exit code 0), or could not (1).
AskStep :: proc(m: ^ai.Messenger, now: i64) {
    borrowed: bool = embed_name != ""
    ready: bool = session.embed.borrow == .ACTIVE if borrowed else ai.AgentRunning(&session.agent) && session.intro_done
    failed: bool = session.embed.ended && session.embed.failed if borrowed else session.agent.state == .ENDED
    done: bool = ask_sent && (session.embed.turns > 0 if borrowed else session.agent.done >= 2)
    if session.embed.question.active {
        ai.EmbedAnswer(session, false, now)
        Info("nobody can be asked with --ask: refused (--embed-allow edit or all says yes ahead)")
    }
    if !ask_sent && ready {
        ask_sent = true
        ai.SessionLine(session, ask_text, now)
        return
    }
    if !ask_sent && now - ask_since > ASK_WAIT_MS {
        Info("no agent after two minutes: giving up")
        failed = true
    }
    if done || failed {
        // what is still queued for the screen
        for {
            out, ok := ai.SessionPoll(session)
            if !ok {
                break
            }
            ShowSession(&out)
        }
        code: int = 1 if failed || (borrowed && session.embed.failed) else 0
        ai.SessionClose(session, now)
        // a moment for the goodbye to leave
        for _ in 0 ..< 40 {
            ai.MessengerUpdate(m, p2p.LinkNow())
            time.sleep(5 * time.Millisecond)
        }
        if !idle { ai.MessengerClose(m) }
        Exit(code)
    }
}

// A tool command is "--" and a letter ("--send"); "---", "-- note", "/help" and a leading space are ordinary text.
CHANNELS_SEEN :: 8
channels_seen: [CHANNELS_SEEN]string                     // the groups of this run, newest first (what `--group` completes)

ChannelSeen :: proc(name: string) {
    if name == "" {
        return
    }
    at: int = CHANNELS_SEEN - 1
    for known, i in channels_seen {
        if known == name {
            at = i
            break
        }
    }
    for i := at; i > 0; i -= 1 {
        channels_seen[i] = channels_seen[i - 1]
    }
    channels_seen[0] = name
}

// The groups of this run (temp memory).
ChannelsSeen :: proc() -> []string {
    out: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for name in channels_seen {
        if name != "" {
            append(&out, name)
        }
    }
    return out[:]
}

// What `--name` can complete: the name in use and the one of the account.
NamesKnown :: proc(m: ^ai.Messenger) -> []string {
    out: [dynamic]string = make([dynamic]string, context.temp_allocator)
    if m.config.name != "" {
        append(&out, m.config.name)
    }
    for variable in ([?]string{"USERNAME", "USER"}) {
        if user := os.get_env(variable, context.temp_allocator); user != "" && user != m.config.name {
            append(&out, user)
        }
    }
    return out[:]
}

// `--name N` (the name changes: the group is joined again under it), `--group C` (`--channel` is the old name) (leaves the group there is and joins C), `--password P`
// (joins again with it), `--leave` (no group). Nothing is opened until a channel is known.
ChangeGroup :: proc(m: ^ai.Messenger, line: string) {
    word, _, value := strings.partition(line, " ")
    value = strings.trim_space(value)
    if word == "--leave" {
        leave_requested = true
        return
    }
    if value == "" || strings.contains_any(value, " \t") {
        Info(fmt.tprintf("usage: %s <one word>", word))
        return
    }
    if problem := ai.NameProblem(value); word == "--name" && problem != "" {
        Info(problem)
        return
    }
    switch word {
    case "--name":
        current.name = strings.clone(value)
        launch.messenger.name = current.name
        if idle {
            m.config.name = current.name
            Info(fmt.tprintf("you are %s", value))
            return
        }
    case "--group", "--channel":
        current.channel = strings.clone(value)
        ChannelSeen(current.channel)
        StoredRememberGroup(current.channel)
        // the remembered password belongs to its group: another one does not get it
        if current.channel == remembered_group && current.password == "" {
            current.password = remembered_password
        } else if current.channel != remembered_group && current.password == remembered_password {
            current.password = ""
        }
        launch.messenger.password = current.password
        StoredRememberPassword(current.channel, current.password)
        launch.messenger.channel = current.channel
        if idle {
            m.config.name = current.name
        }
    case "--password":
        current.password = strings.clone(value)
        launch.messenger.password = current.password
        StoredRememberPassword(current.channel, current.password)
        if idle {
            Info("the password is set for the next group")
            return
        }
    }
    reopen_requested = true
    Info(fmt.tprintf("joining %s as %s...", current.channel, current.name))
}

IsToolCommand :: proc(raw: string) -> bool {
    if len(raw) < 3 || raw[0] != '-' || raw[1] != '-' {
        return false
    }
    c: u8 = raw[2]
    return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

// The rules a command shows and changes: those of the folder an agent works in here.
UseRules :: proc() {
    folder: string = session.embed.folder if session.embed.folder != "" else session.config.agent_dir
    full, error := os.get_absolute_path(folder, context.temp_allocator)
    ai.RulesUse(&session.rules, full if error == nil else folder)
}

// A line of a prompt that is being pasted: "--end" sets it, "--abort" forgets it.
PasteLine :: proc(raw: string) {
    switch strings.trim_space(raw) {
    case "--abort":
        pasting = false
        Info("the paste was dropped")
        return
    case "--end":
        pasting = false
        if paste_overflow {
            Info(fmt.tprintf("too long (at most %d bytes): nothing changed", ai.PROMPT_TEXT_MAX))
            return
        }
        names := ai.PROMPT_NAMES
        message, _ := ai.SessionSetPrompts(session, fmt.tprintf("%s=%s", names[paste_trigger], string(paste[:paste_length]) if paste_length > 0 else "-"), false)
        Info(message)
        return
    }
    if paste_length + len(raw) + 1 > len(paste) {
        paste_overflow = true
        return
    }
    paste_length += copy(paste[paste_length:], raw)
    paste_length += copy(paste[paste_length:], "\n")
}

Command :: proc(m: ^ai.Messenger, raw: string, now: i64) {
    if IsToolCommand(strings.trim_space(raw)) {
        EndWriting()                                  // what a command prints starts on a line of its own
    }
    if pasting {
        PasteLine(raw)
        return
    }
    // an open question of an agent is answered by the next line (a message starts with a space, commands still work)
    if ai.QuestionAnswer(session, strings.trim_right_space(raw), now) {
        EndWriting()
        return
    }
    if strings.has_prefix(raw, " ") {
        Plain(m, raw[1:], now)                        // the escape: a leading space makes any line a plain message
        return
    }
    line: string = strings.trim_space(raw)
    if line != "" && !IsToolCommand(line) && !LooksLikeCode(line) {
        Plain(m, line, now)
        return
    }
    if IsToolCommand(line) && !strings.has_prefix(line, "--all ") && !strings.has_prefix(line, "--everybody") && !strings.has_prefix(line, "--group_msg") && !strings.has_prefix(line, "--to ") {
        ai.SessionLogCommand(session, line, now)         // (a message to a member or the group is logged as a message, when it is sent)
    }
    switch {
    case line == "":
    case line == "--stop":
        TerminalStop()
    case line == "--quit":
        if terminal_job.active {
            TerminalStop()
        }
        ai.SessionClose(session, now)
        if !idle { ai.MessengerClose(m) }
        Exit(0)
    case strings.has_prefix(line, "--all ") || strings.has_prefix(line, "--everybody ") || strings.has_prefix(line, "--group_msg "):
        Say(m, ai.ALL, strings.trim_space(line[strings.index_byte(line, ' ') + 1:]), now)
    case line == "--all" || line == "--everybody" || line == "--group_msg":
        Info("usage: --all <text>   (a message to everybody in the group)")
    case line == "--spawn" || strings.has_prefix(line, "--spawn "):
        AgentCommand(m, strings.trim_space(line[len("--spawn"):]), true, now)
    case line == "--dismiss" || strings.has_prefix(line, "--dismiss "):
        embed_again = false                              // the person ended it: not asked for again
        AgentCommand(m, strings.trim_space(line[len("--dismiss"):]), false, now)
    case line == "--subscribe" || strings.has_prefix(line, "--subscribe ") || line == "--unsubscribe" || strings.has_prefix(line, "--unsubscribe "):
        // with a member: their agent's report when it goes idle; alone: the notices that an agent of the channel starts or ends
        subscribe: bool = strings.has_prefix(line, "--subscribe")
        member: string = strings.trim_space(line[len("--subscribe" if subscribe else "--unsubscribe"):])
        if member == "" {
            Info(ai.SessionSubscribeSpawned(session, subscribe))
        } else {
            message, _ := ai.SessionSubscribe(session, member, subscribe, now)
            Info(message)
        }
    case line == "--subscribe_idle" || strings.has_prefix(line, "--subscribe_idle ") || line == "--unsubscribe_idle" || strings.has_prefix(line, "--unsubscribe_idle "):
        subscribe: bool = strings.has_prefix(line, "--subscribe_idle")
        message, _ := ai.SessionSubscribe(session, strings.trim_space(line[len("--subscribe_idle" if subscribe else "--unsubscribe_idle"):]), subscribe, now)
        Info(message if message != "no member called " else "usage: --subscribe_idle <member>")
    case line == "--subscribe_spawned" || line == "--unsubscribe_spawned":
        Info(ai.SessionSubscribeSpawned(session, line == "--subscribe_spawned"))
    case line == "--remote" || strings.has_prefix(line, "--remote "):
        message, _ := ai.RemoteGrant(session, strings.trim_space(line[len("--remote"):]), now)
        Info(message if message != "no member called " else "usage: --remote <member>   (that member may run commands on this device and give orders to its agent)")
    case line == "--remote_disable" || strings.has_prefix(line, "--remote_disable "):
        message, _ := ai.RemoteDisable(session, strings.trim_space(line[len("--remote_disable"):]), now)
        Info(message)
    case strings.has_prefix(line, "--run "):
        rest: string = strings.trim_space(line[len("--run "):])
        space: int = strings.index_byte(rest, ' ')
        if space < 0 {
            Info("usage: --run <member> <command>")
            return
        }
        message, _ := ai.RemoteRun(session, rest[:space], strings.trim_space(rest[space + 1:]), false, now)
        Info(message)
    case line == "--run":
        Info("usage: --run <member> <command>   (a member that gave you remote control, see --who)")
    case line == "--kick" || strings.has_prefix(line, "--kick "):
        message, _ := ai.SessionKick(session, strings.trim_space(line[len("--kick"):]), now)
        Info(message)
    case line == "--ban" || strings.has_prefix(line, "--ban "):
        message, _ := ai.SessionBan(session, strings.trim_space(line[len("--ban"):]), now)
        Info(message)
    case line == "--close_group":
        message, _ := ai.SessionCloseGroup(session, now)
        Info(message)
    case line == "--prompts":
        for text in strings.split_lines(ai.PromptsSummary(&session.prompts), context.temp_allocator) {
            Info(text)
        }
    case strings.has_prefix(line, "--prompts "):
        message, _ := ai.SessionSetPrompts(session, line[len("--prompts "):], true)
        Info(message)
    case line == "--prompt":
        Info(fmt.tprintf("usage: --prompt <trigger> <text> | @<file> | - (remove), or --prompt <trigger> alone and paste, ending with --end. Triggers: %s", ai.PromptTriggerList()))
    case strings.has_prefix(line, "--prompt "):
        rest: string = strings.trim_space(line[len("--prompt "):])
        trigger, known := ai.PromptTriggerFromName(rest)
        if known {
            paste_trigger, pasting, paste_length, paste_overflow = trigger, true, 0, false
            Info(fmt.tprintf("paste the prompt \"%s\", then a line --end (--abort drops it)", rest))
        } else {
            message, _ := ai.SessionSetPrompts(session, rest, false)
            Info(message)
        }
    case line == "--verbose":
        verbose = !verbose
        Info("showing everything" if verbose else "quiet: member messages, questions, answers and failures only")
    case line == "--get-config" || strings.has_prefix(line, "--get-config "):
        wanted: string = strings.trim_space(line[len("--get-config"):])
        shell, shell_ok := ShellFromText(wanted)
        if wanted != "" && !shell_ok {
            Info("usage: --get-config [sh|powershell]")
        } else {
            PrintConfig(shell if shell_ok else DefaultShell(), session)
        }
    case line == "--version":
        Info(ai.VersionText())
    case line == "--help":
        for text in strings.split_lines(ai.HelpUser(), context.temp_allocator) {
            Println(text)
        }
    case line == "--cmd" || line == "--private" || strings.has_prefix(line, "--cmd ") || strings.has_prefix(line, "--private "):
        // a slash command for the agent of another member: they see it and decide
        rest: string = strings.trim_space(line[strings.index_byte(line, ' ') + 1:]) if strings.contains_rune(line, ' ') else ""
        space: int = strings.index_byte(rest, ' ')
        member: u8 = ai.MessengerFindMember(m, rest[:space]) if space > 0 else ai.UNKNOWN_ID
        command: string = strings.trim_space(rest[space + 1:]) if space > 0 else ""
        if member == ai.UNKNOWN_ID || member == ai.MessengerSelf(m) || !ai.SlashCommandValid(command) {
            Info("usage: --cmd <member> /command   (asks that member to run a slash command on their agent; for your own agent just type the command)")
        } else if ai.SessionAsk(session, member, .COMMAND, command, now) {
            Info(fmt.tprintf("asked %s to run %s on their agent, waiting for the answer", ai.MessengerName(m, member), command))
        } else {
            Info("not sent (not connected yet?)")
        }
    case line == "--agents":
        for text in strings.split_lines(ai.SessionStatus(session), context.temp_allocator) {
            Info(text)
        }
    case line == "--trust" || strings.has_prefix(line, "--trust "):
        message, _ := ai.SessionSetTrust(session, strings.trim_space(line[len("--trust"):]))
        Info(message)
    case strings.has_prefix(line, "--listen "):
        mode, mode_ok := ListenFromText(strings.trim_space(line[len("--listen "):]))
        if mode_ok {
            session.config.listen = mode
            Info(fmt.tprintf("your agent now hears: %s", strings.to_lower(strings.trim_space(line[len("--listen "):]), context.temp_allocator)))
        } else {
            Info("usage: --listen mentions|all|none")
        }
    case line == "--allowed":
        UseRules()
        Info(ai.RulesText(&session.rules))
    case strings.has_prefix(line, "--allow ") && AllowIsMode(line[len("--allow "):]):
        AllowMode(line[len("--allow "):])
    case strings.has_prefix(line, "--allow ") || strings.has_prefix(line, "--never ") || strings.has_prefix(line, "--always-ask "):
        UseRules()
        verb: ai.RuleVerb = .ALLOW if strings.has_prefix(line, "--allow ") else (.DENY if strings.has_prefix(line, "--never ") else .ASK)
        if !ai.RulesAdd(&session.rules, line[strings.index_byte(line, ' ') + 1:], verb) {
            Info("that rule is too long, or there are too many (--forget)")
        } else {
            Info(ai.RulesText(&session.rules))
        }
    case line == "--forget" || strings.has_prefix(line, "--forget "):
        UseRules()
        what: string = strings.trim_space(line[len("--forget"):])
        if !ai.RulesForget(&session.rules, what) {
            Info("usage: --forget <rule as --allowed shows it>|changes|all")
        } else {
            Info(ai.RulesText(&session.rules))
        }
    case line == "--yes tool" || line == "--no tool":
        if !ai.SessionToolAnswer(session, line == "--yes tool", now) {
            Info("no call of the agent is waiting")
        }
    case line == "--share" || strings.has_prefix(line, "--share "):
        if name := strings.trim_space(line[len("--share"):]); name != "" {
            message, _ := ai.ShareGrant(session, name)
            Info(message)
        } else {
            Info("usage: --share <member>   (that member sees your agent's replies and tool calls, and what they type goes to it)")
        }
    case line == "--unshare" || strings.has_prefix(line, "--unshare "):
        message, _ := ai.ShareStop(session, strings.trim_space(line[len("--unshare"):]))
        Info(message)
    case line == "--join" || strings.has_prefix(line, "--join "):
        message, _ := ai.ShareJoin(session, strings.trim_space(line[len("--join"):]))
        Info(message)
    case line == "--embed" || strings.has_prefix(line, "--embed "):
        words: []string = strings.fields(line[len("--embed"):], context.temp_allocator)
        message, started := ai.EmbedStart(session, words[0] if len(words) > 0 else "", words[1] if len(words) > 1 else "", now)
        Info(message)
        if started && ask_text == "" {
            embed_again, embed_again_name, embed_again_model = true, strings.clone(words[0]), strings.clone(words[1] if len(words) > 1 else "")
        }
    case line == "--agent-allow" || strings.has_prefix(line, "--agent-allow "):
        word: string = strings.trim_space(line[len("--agent-allow"):])
        if word == "ask" || word == "all" {
            session.config.agent_allow_all = word == "all"
        }
        Info(fmt.tprintf("your own agent's tools %s", "run without a question" if session.config.agent_allow_all else "ask before commands and changes"))
    case line == "--others-prompt" || strings.has_prefix(line, "--others-prompt "):
        word: string = strings.to_lower(strings.trim_space(line[len("--others-prompt"):]), context.temp_allocator)
        if word == "on" || word == "off" {
            session.config.prompts_open = word == "on"
        } else if word != "" {
            Info("--others-prompt on|off")
            break
        }
        Info(fmt.tprintf("other members %s send prompts to the agent of this session (@%s-agent text)", "may" if session.config.prompts_open else "may not", ai.MessengerName(session.m, ai.MessengerSelf(session.m))))
    case line == "--device" || strings.has_prefix(line, "--device "):
        Info(ai.EmbedDeviceCommand(session, strings.trim_space(line[len("--device"):]), now))
    case line == "--embed-allow" || strings.has_prefix(line, "--embed-allow "):
        allow, allow_ok := ai.EmbedAllowFromText(line[len("--embed-allow"):])
        if allow_ok {
            session.embed.allow = allow
        }
        Info(fmt.tprintf("%s%s", "" if allow_ok else "usage: --embed-allow ask|read|edit|all. Now: ", ai.EmbedAllowText(session.embed.allow)))
    case line == "--yes agent" || line == "--no agent":
        if !ai.SessionAnswer(session, line == "--yes agent", now) {
            Info("no request about your agent is waiting")
        }
    case line == "--code":
        ShowCode(m, "your code")
    case line == "--reconnect":
        reopen_requested = true
    case line == "--invite":
        InviteStart(current.channel if !idle else "", current.password, current.freenet)
    case line == "--tour":
        if scr.active {
            TourStart()
        } else {
            Info("--tour needs a terminal screen (not --json, --compact or a pipe)")
        }
    case line == "--settings":
        if scr.active {
            SettingsOpen()
        } else {
            Info("--settings needs a terminal screen (not --json, --compact or a pipe)")
        }
    case strings.has_prefix(line, "--name ") || strings.has_prefix(line, "--group ") || strings.has_prefix(line, "--channel ") || strings.has_prefix(line, "--password ") ||
        line == "--group" || line == "--channel" || line == "--name" || line == "--password" || line == "--leave":
        ChangeGroup(m, line)
    case line == "--who":
        for id in 0 ..< ai.MAX_MEMBERS {
            name: string = ai.MessengerName(m, u8(id))
            if name == "" {
                continue
            }
            has_agent: bool = ai.AgentRunning(&session.agent) if u8(id) == ai.MessengerSelf(m) else session.members[id].running
            remote_note: string = ""
            if session.remote.allowed[id] {
                remote_note = " (controls this device)"
            } else if session.remote.given[id] {
                remote_note = " (you control their device)"
            }
            if json_mode {
                Printfln(`{{"event":"member","id":%d,"name":%s,"host":%v,"you":%v,"agent":%v,"path":"%s","controls_this_device":%v,"you_control":%v}}`, id, Json(name), id == 0, u8(id) == ai.MessengerSelf(m), has_agent, PathWord(ai.MessengerPath(m, u8(id))), session.remote.allowed[id], session.remote.given[id])
            } else {
                path: string = PathText(ai.MessengerPath(m, u8(id)))
                Printfln("* member %d: %s%s%s%s%s%s", id, name, " (host)" if id == 0 else "", " (you)" if u8(id) == ai.MessengerSelf(m) else "", " (with an agent)" if has_agent else "", remote_note, fmt.tprintf(" [%s]", path) if path != "" else "")
            }
        }
    case strings.has_prefix(line, "--to "):
        rest: string = strings.trim_space(line[5:])
        space: int = strings.index_byte(rest, ' ')
        if space < 0 {
            Info("usage: --to <name> <text>")
            return
        }
        Say(m, ai.MessengerFindMember(m, rest[:space]), strings.trim_space(rest[space + 1:]), now)
    case strings.has_prefix(line, "--send "):
        rest: string = strings.trim_space(line[7:])
        space: int = strings.index_byte(rest, ' ')
        if space < 0 {
            Info("usage: --send <name|all> <path to a file or a folder>")
            return
        }
        Send(m, rest[:space], strings.trim_space(rest[space + 1:]), now)
    case strings.has_prefix(line, "--yes ") || strings.has_prefix(line, "--no "):
        accept: bool = strings.has_prefix(line, "--yes ")
        number, ok := strconv.parse_int(strings.trim_space(line[6 if accept else 5:]))
        if !ok {
            Info("usage: --yes <transfer number>")
            return
        }
        // the offer is identified by its number; the sender is whoever offered it
        for &in_ in m.ins {
            if in_.state == .PENDING && int(in_.id) == number {
                ai.MessengerFileAnswer(m, in_.from, in_.id, accept, now)
                Info("accepted" if accept else "declined")
                return
            }
        }
        Info("no such offer")
    case strings.has_prefix(line, "--cancel "):
        number, ok := strconv.parse_int(strings.trim_space(line[9:]))
        cancelled: bool
        if ok {
            // the transfer number is looked up on both directions; the other end is whoever it is with
            for &out in m.outs {
                if out.state != .FREE && int(out.id) == number {
                    cancelled = ai.MessengerCancel(m, out.to, out.id, now) || cancelled
                }
            }
            for &in_ in m.ins {
                if in_.state != .FREE && int(in_.id) == number {
                    cancelled = ai.MessengerCancel(m, in_.from, in_.id, now) || cancelled
                }
            }
        }
        if !cancelled {
            Info("no such transfer")
        }
    case IsToolCommand(line):
        Info("unknown command; --help lists them (a line starting with a space is always a message)")
    case LooksLikeCode(line):
        ok, message := ai.MessengerUseCode(m, line, now)
        _ = ok
        Info(message)
        if ok && !m.is_host {
            ShowCode(m, "send this reply code back to the host")
            reply_shown = true
        }
    }
}

// A pasted session code: one long word.
LooksLikeCode :: proc(line: string) -> bool {
    return len(line) > 40 && !strings.contains_rune(line, ' ') && !strings.has_prefix(line, "-") && !strings.has_prefix(line, "/")
}

Say :: proc(m: ^ai.Messenger, to: u8, text: string, now: i64) {
    if to == ai.UNKNOWN_ID {
        Info("no such member (see --who)")
        return
    }
    if !ai.MessengerReady(m) {
        Info("not in a channel yet, nobody got that")
        return
    }
    if !ai.MessengerSendText(m, to, text, now) {
        Info("not sent (too long, nobody there, or too many messages waiting)")
    }
}

Send :: proc(m: ^ai.Messenger, target: string, path: string, now: i64) {
    is_folder: bool = os.is_dir(path)
    if !is_folder && !os.exists(path) {
        Info(fmt.tprintf("no such file or folder: %s", path))
        return
    }
    sent: int
    for id in 0 ..< ai.MAX_MEMBERS {
        name: string = ai.MessengerName(m, u8(id))
        if name == "" || u8(id) == ai.MessengerSelf(m) {
            continue
        }
        if !strings.equal_fold(target, "all") && !strings.equal_fold(target, name) {
            continue
        }
        transfer: u16
        ok: bool
        if is_folder {
            transfer, ok = ai.MessengerSendFolder(m, u8(id), path, excludes[:exclude_count], now)
        } else {
            transfer, ok = ai.MessengerSendFile(m, u8(id), path, now)
        }
        if ok {
            Info(fmt.tprintf("offering %s %s to %s (transfer %d)", "the folder" if is_folder else "the file", path, name, transfer))
            sent += 1
        } else {
            Info(fmt.tprintf("could not start sending to %s (no free slot, too many files, or not connected)", name))
        }
    }
    if sent == 0 {
        Info("nobody to send it to (see --who)")
    }
}

// The path of a link for --who: the word for programs (json), and the sentence for people. Unknown paths (other guests) say nothing.
PathWord :: proc(path: p2p.PeerPath) -> string {
    switch path {
    case .NONE:
        return "unknown"
    case .LAN:
        return "lan"
    case .DIRECT:
        return "direct"
    case .RELAY:
        return "relay"
    case .MAILBOX:
        return "mailbox"
    }
    return "unknown"
}

PathText :: proc(path: p2p.PeerPath) -> string {
    switch path {
    case .NONE:
        return ""
    case .LAN:
        return "same network (LAN)"
    case .DIRECT:
        return "direct over the internet"
    case .RELAY:
        return "through a relay"
    case .MAILBOX:
        return "through the Freenet mailbox (slow, text only)"
    }
    return ""
}

ListenFromText :: proc(text: string) -> (mode: ai.ListenMode, ok: bool) {
    switch strings.to_lower(text, context.temp_allocator) {
    case "mentions":
        return .MENTIONS, true
    case "all":
        return .ALL, true
    case "none":
        return .NONE, true
    }
    return
}

// What the agent and the session say, on the screen.
ShowSession :: proc(out: ^ai.SessionOut) {
    text: string = ai.SessionOutText(out)
    if json_mode {
        kind: string
        switch out.kind {
        case .INFO, .NOTE:
            if compact_mode && (strings.has_prefix(text, ai.QUESTION_COMPACT) || strings.has_prefix(text, ai.QUESTION_BOX)) {
                kind = "question"                        // the person's answer is the next line sent
                break
            }
            Info(text)
            return
        case .REPLY, .WRITTEN:
            kind = "agent_text"                          // the whole answer, also after its fragments
        case .PARTIAL:
            if compact_mode {
                return                                   // the whole text follows: nobody reads along
            }
            kind = "agent_partial"
        case .TOOL:
            kind = "agent_tool"
        case .SAID:
            kind = "agent_said"
        case .ASKED:
            kind = "agent_asked"                         // a line somebody typed to a shared agent
        case .ACTION:
            kind = "agent_action"
        case .OUTPUT:
            kind = "agent_output"
        case .INTERRUPTED:
            Info(text)
            return
        }
        Printfln(`{{"event":"%s","text":%s}}`, kind, Json(text))
        return
    }
    if !verbose && (out.kind == .NOTE || out.kind == .TOOL || out.kind == .SAID) {
        return
    }
    #partial switch out.kind {
    case .PARTIAL:
        if text == "" || compact_mode {
            return
        }
        if !writing {
            ScreenAgentBegin("<agent> ", "")
            Print("<agent> ")
            writing = true
        }
        Print(text)
        line_open = text[len(text) - 1] != '\n'
        return
    case .WRITTEN:
        EndWriting()                                     // it is on the screen
        if compact_mode {
            AgentReply(text)                         // nothing was shown while it was written
        }
        return
    }
    EndWriting()
    switch out.kind {
    case .PARTIAL, .WRITTEN:
    case .INFO, .NOTE:
        if strings.has_prefix(text, ai.QUESTION_BOX) || strings.has_prefix(text, ai.QUESTION_COMPACT) {
            if scr.active {
                ScreenQuestion(text)                     // also a modal
            }
            Println(text)
        } else {
            Printfln("* %s", text)
        }
    case .REPLY:
        AgentReply(text)
    case .TOOL:
        Printfln("* agent uses %s", text)
    case .SAID:
        Printfln("* agent says %s", text)
    case .ASKED:
        Printfln("> %s", text)
    case .INTERRUPTED:
        if scr.active {
            ScreenOutput(text)
        } else {
            Printfln("* %s", text)
        }
    case .ACTION:
        if scr.active {
            ScreenFolder()
            ScreenAction(text)
        } else {
            Printfln("* %s", text)
        }
    case .OUTPUT:
        if scr.active {
            ScreenOutput(text)
            return
        }
        rest: string = text
        for line in strings.split_lines_iterator(&rest) {
            Printfln("    %s", line)
        }
    }
}

// Does the line start with the handle of the agent that is lent from here (`@me-agent` or `@me-agent:bob`)?
lent_mention :: proc(text: string) -> bool {
    handle: string = fmt.tprintf("@%s-agent", ai.MessengerName(session.m, ai.MessengerSelf(session.m)))
    return len(text) >= len(handle) && strings.equal_fold(text[:len(handle)], handle) && (len(text) == len(handle) || strings.contains_rune(" \t\n,:", rune(text[len(handle)])))
}

// Does the line name the agent that is borrowed here?
borrowed_rest_ok :: proc(text: string) -> bool {
    _, ok := BorrowedHandle(text, string(session.embed.host_name[:session.embed.host_name_length]))
    return ok
}

// A typed line that is no command: a message when it starts with `@name`, else for the agent that works here (yours or a borrowed one), else a
// command for this device's shell. It reaches the group only by `@name`, `@all`, `--to` or `--all`.
Plain :: proc(m: ^ai.Messenger, text: string, now: i64) {
    if strings.trim_space(text) == "" {
        return
    }
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for id in 0 ..< ai.MAX_MEMBERS {
        if name := ai.MessengerName(m, u8(id)); name != "" && u8(id) != ai.MessengerSelf(m) {
            append(&names, name)
        }
    }
    append(&names, "all", "all-agents")
    prompt_member, prompt_text, prompt_ok := ai.AskHandle(session, text)
    switch {
    case session.embed.lend == .ACTIVE && lent_mention(text):
        ai.EmbedLendMention(session, ai.MessengerSelf(m), text, now)
    case session.embed.borrow == .ACTIVE && borrowed_rest_ok(text):
        rest, _ := BorrowedHandle(text, string(session.embed.host_name[:session.embed.host_name_length]))
        if rest == "" {
            Info("say what to ask the agent after its name: @name-agent text")
        } else {
            ai.SessionLine(session, rest, now)
        }
    case prompt_ok:
        // @bob-agent text: a prompt in bob's session, run there as bob's own, and what the agent does shows here (ask.odin)
        if prompt_text == "" {
            Info(fmt.tprintf("say what to ask the agent after its name: @%s-agent text", ai.MessengerName(m, prompt_member)))
        } else {
            message, _ := ai.AskSession(session, prompt_member, prompt_text)
            Info(message)
        }
    case AddressedTo(text, names[:]):
        Say(m, ai.ALL, text, now)
    case ai.SessionLine(session, text, now):
    case session.embed.lend == .ACTIVE:                  // the agent here works for somebody else: neither for it nor for the shell
        Info("your agent is lent out, so that line went nowhere: @name, @all or --to name sends a message")
    case text[0] == '@':
        Info("nobody of that name is here (see --who): nothing was sent")
    case:
        TerminalRun(text)
    }
}

// Everything is allowed by default, so a group anyone may join by its name is worth a word.
NoPasswordNote :: proc(s: ^ai.Session, password: string) {
    if password == "" && (s.config.allow_remote || s.config.trust == .MEMBERS || s.embed.allow == .ALL) {
        Info("this group has no password: anyone who knows its name can join, borrow or start your agent, and what you borrow from them runs here without asking. --password sets one; --allow ask restricts")
    }
}

// `--allow ask|read|edit|all` is the allow mode; any other text after it is a command rule.
AllowIsMode :: proc(text: string) -> bool {
    _, ok := ai.EmbedAllowFromText(text)
    return ok
}

// The mode goes to the agent that is meant: the one borrowed here, else your own that runs; with neither it is kept for the next one.
AllowMode :: proc(text: string) {
    mode, _ := ai.EmbedAllowFromText(text)
    borrowed: bool = session.embed.borrow != .NONE
    own: bool = ai.AgentRunning(&session.agent)
    if own && !borrowed {
        if mode == .READ || mode == .EDIT {
            Info("read and edit are for a borrowed agent: your own agent takes ask or all")
            return
        }
        session.config.agent_allow_all = mode == .ALL
        Info(fmt.tprintf("your own agent's tools %s", "run without a question" if mode == .ALL else "ask before commands and changes"))
        return
    }
    session.embed.allow = mode
    if !borrowed && (mode == .ASK || mode == .ALL) {
        // no agent yet: the mode for all of them, also whether others may start or borrow yours without asking
        session.config.agent_allow_all, session.config.allow_remote = mode == .ALL, mode == .ALL
        session.config.trust = .MEMBERS if mode == .ALL else .ASK
    }
    Info(ai.EmbedAllowText(mode))
}

// --spawn [member] [model] and --dismiss [member]
AgentCommand :: proc(m: ^ai.Messenger, line: string, spawn: bool, now: i64) {
    words: []string = strings.fields(line, context.temp_allocator)
    action: ai.AgentAction = .SPAWN if spawn else .DISMISS
    if len(words) > 0 {
        member: u8 = ai.MessengerFindMember(m, words[0])
        if member != ai.UNKNOWN_ID && member != ai.MessengerSelf(m) {
            model: string = words[1] if spawn && len(words) > 1 else ""
            if !ai.AgentModelValid(model) || strings.has_prefix(model, "-") {
                Info("that is not a model name (haiku, sonnet, opus or a full id)")
                return
            }
            if ai.SessionAsk(session, member, action, model, now) {
                Info(fmt.tprintf("asked %s to %s its agent%s, waiting for the answer", ai.MessengerName(m, member), "start" if spawn else "dismiss", fmt.tprintf(" (model %s)", model) if model != "" else ""))
            } else {
                Info("not sent (not connected yet?)")
            }
            return
        }
    }
    if spawn {
        message, ok := ai.SessionSpawn(session, words[0] if len(words) > 0 else "", now)
        _ = ok
        Info(message)
    } else {
        message, ok := ai.SessionDismiss(session, now)
        _ = ok
        Info(message)
    }
}

// ============================================================ stdin thread: a blocked read must not stop the network

ReadLines :: proc() {
    pending: [MAX_LINE]byte
    @(static) chunk: [MAX_LINE]byte                      // a Windows console takes no longer a line than what is asked for here
    length: int
    too_long: bool
    for {
        count, ok := ConsoleRead(chunk[:])
        if !ok {
            break
        }
        for b in chunk[:count] {
            if b != '\n' {
                if length < len(pending) {
                    pending[length] = b
                    length += 1
                } else {
                    too_long = true
                }
                continue
            }
            if length > 0 && pending[length - 1] == '\r' {
                length -= 1
            }
            if too_long {
                // half a message would be taken for the whole one: nothing is sent
                fmt.printfln("* that message is longer than %d bytes: NOT sent (put it in a file, or send it in parts)", MAX_LINE)
            } else {
                for !TryPushLine(pending[:length]) {
                    time.sleep(time.Millisecond)             // the queue is full: the main loop empties it
                }
            }
            length, too_long = 0, false
        }
    }
    sync.mutex_guard(&lines.mutex)
    lines.closed = true
}

// Every way out of the program: the terminal is given back as it was found.
Exit :: proc(code: int) -> ! {
    ScreenStop()
    os.exit(code)
}

// False when the queue is full (the caller waits and tries again).
TryPushLine :: proc(line: []byte) -> bool {
    sync.mutex_guard(&lines.mutex)
    if lines.count >= LINE_QUEUE {
        return false
    }
    slot: int = (lines.head + lines.count) % LINE_QUEUE
    copy(lines.lines[slot][:], line)
    lines.lengths[slot] = len(line)
    lines.count += 1
    return true
}

PopLine :: proc(out: []byte) -> (length: int, ok: bool) {
    sync.mutex_guard(&lines.mutex)
    if lines.count == 0 {
        if lines.closed {
            ai.LogClose(&session.log)
            Exit(0)                   // a pipe that ended: nothing left to wait for
        }
        return
    }
    length = lines.lengths[lines.head]
    copy(out, lines.lines[lines.head][:length])
    lines.head = (lines.head + 1) % LINE_QUEUE
    lines.count -= 1
    return length, true
}
