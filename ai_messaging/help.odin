#+build !js
// The two helps of amsg. A person gets the commands of the terminal (spawn, dismiss, group messages, trust, ...); an agent gets the tools of
// the channel and nothing else, so that what is meant for the person at the keyboard is never in front of the agent. `amsg --help` decides
// by the environment: the agent process is started with AMSG_AGENT=1 (agent.odin), so a program that the agent runs sees the agent's help,
// and `amsg` itself refuses to start a second member from there.
package ai_messaging

import "core:os"
import "core:strings"
import "core:testing"

// Is this program running inside an agent (started by an agent, or by a tool the agent was given)?
HelpInAgent :: proc() -> bool {
    return os.get_env("AMSG_AGENT", context.temp_allocator) != ""
}

HelpUser :: proc() -> string {
    return `amsg: a member of a channel of people and AI agents, no server.

  --get-config [sh|powershell]  one line that starts amsg as it is set now, passwords included (typed here, or added to a start line)
  amsg --version [--check]      which build this is (version, commit, date); --check asks GitHub if it is the newest (exit code 0: up to date)
  amsg <channel> [--name N] [--dir received] [--auto-accept] [--update-files] [--host | --guest] [--no-lan] [--stun] [--max-mb N] [--json] [--compact] [--verbose] [--password P]
                 [--exclude name]... [--include-git] [--keep-exec] [--derp [N] | --derp-host name] [--derp-only] [--auto-reconnect]
                 [--agent [model]] [--model M] [--agent-cmd claude] [--agent-tools Read,Glob] [--allow ask|all] [--folder dir]
                 [--listen mentions|all|none] [--trust ask|members|name,name] [--ask-remote-agent]
                 [--prompts file] [--prompt trigger=text|@file]...
                 [--embed member [model] [--allow ask|read|edit|all] [--folder dir] [--ask "task"]]
                 [--lend name]... [--share name]... [--join name] [--control device]... [--owner-password P]
                 [--log DIR] [--headless --remote name... [--remote-dir folder] [--remote-timeout seconds]]

Everything is allowed unless restricted (your own devices, people you know): agents run without asking, members may start or borrow yours,
they are believed (--trust members), and a borrowed one may do anything here. --allow ask restricts all of it; give the group a password.

Lines you type (only a line that starts with "--" and a letter is a command; a space in front makes any line plain text):
  text                          to the agent that works here (yours or a borrowed one); with none, a command for this device's shell
  @bob text / @bob-agent text   to everybody, naming bob or their agent
  --stop (or Esc)               stop the terminal command that runs
  /command                      a slash command of Claude Code, to your agent untouched (/context, /compact, /clear, ...)
  --all text / @all text        to everybody (--everybody and --group_msg are old names); @all is for the people, agents do not act on it
  @all-agents text              the same, and a person's is also passed to each member's own running agent (not a lent one)
  --group name                  leave this group and join another (--channel is the old name); --name, --password, --leave, --settings
  --to bob text                 private, to one member
  --send bob path               a file or a whole folder to bob (--send all path: everybody); the receiver accepts or declines
  --yes 3 / --no 3              answer the offer number 3        --cancel 3      stop transfer 3
  --who  --code  --reconnect  --version  --quit
  --invite                      a short code that lets a new member join this group (they start amsg with --pair CODE; the group must be on Freenet)
  Tab                           completes a "--" command and its arguments (members, values, files); Tab again or Up/Down goes through the list, Shift+Tab back, Enter takes the marked one, Esc closes it
  @na then Tab                  the handle of a member's agent (@name-agent) in a message: that agent gets it
  --compact / --no-compact      output for an agent that reads it: a question without a box, no fragments of an answer (on by itself under Claude Code)
  --verbose                     show everything or be quiet again. Quiet is the default: member messages, your agent's answers, questions
                                that wait for you, answers to your commands, failures, and what others do to this device
Your agent (Claude Code, one per terminal, private to you):
  --spawn [model]               start it (haiku, sonnet, opus or a full model id)         --dismiss     end it
  --agents                      yours and who else has one       --listen mentions|all|none   what the channel passes to it
  --trust ask|members|bob,carol how far it believes what other members write
  --prompts file                your own prompts, a "## trigger" section each (also at start: --prompts file)
  --prompt trigger text|@file|- one of them (- removes); "--prompt trigger" alone: paste it, end with --end
  --prompts                     what is set, and the triggers
An agent of another device that works HERE (it runs there, on their account; its commands and files are yours):
  --embed pc [model]            ask for it; what you type goes to it, --dismiss ends it    (at start: --embed pc [--ask "one task"])
  1 / 2 / 3                     answer when it wants to run or change something: yes, yes and don't ask again, no;
                                "2 odin version" names what not to ask about; any other text is no, with that as the reason
  --allow R / --never R / --always-ask R    command rules as in Claude Code: "git status" exact, "git push *" all that start so
  --allowed / --forget <rule>   the rules (kept per repository), and taking one back
  --allow ask|read|edit|all       what the agent may do without asking, for the one it belongs to: a borrowed one (read and edit are only for that), else your own
                                  (ask or all); at the start it follows --embed member [model] or --agent. Any other text after --allow is a command rule.
                                  --model and --folder at the start work the same way: for the agent the line names. (The old names --agent-allow, --embed-allow,
                                  --agent-model, --agent-dir, --embed-dir, --agent-trust still work.)
  --device none|folder [path]|full|default   what a borrowed agent may reach on THIS device (none: nothing, folder: only inside it, full: the whole
                                device; default: the folder is free as --allow says, other places ask). Several people may borrow one lent agent
                                (--embed alice, one turn at a time: "N prompts ahead of yours" says where yours waits); @alice-agent text reaches it,
                                @alice-agent:bob text is a prompt in bob's session (anybody may write it, bob's limits apply)
  @bob-agent text               a prompt in bob's session, run there as bob's own (his agent, his device and limits; he sees it as "> you: text") while what the
                                agent does shows here as it happens. --others-prompt on|off: whether others may do that to you (on by default, also a
                                checkbox on the settings page, Agents and control)
  --device bob / me             whose device your prompts work on while you borrow (bob's own --device limits still apply); the agent has a device tool too
  at start, on the lender: --lend alice (lent without asking; needs a password), else --yes agent when they ask
  --owner-password P (AMSG_OWNER_PASSWORD) and --control pc: a device with an owner password gives nothing without it
One agent for several people or devices (a shared view: they see its replies and tool calls as they happen, what they type goes to it):
  --share bob / --unshare [bob]  give bob that view of YOUR agent / take it back   (at start, needs a password: --share bob)
  --join alice                   join alice's agent once she shares it; --dismiss leaves                (at start: --join alice)
Other members' agents (they decide, you only ask):
  --spawn bob [model]           ask bob to start their agent     --dismiss bob   ask them to end it
  --cmd bob /compact            ask bob to run a slash command on their agent (--private is the same)
  --subscribe bob               get bob's agent's last message (its report) whenever it finishes its work and goes idle, passed to your
                                agent without spending its tokens; bob agrees first.   --unsubscribe bob   stop
  --subscribe                   tell your agent whenever an agent of the channel starts or ends (or its member leaves), and who has one now,
                                so it can reorganize the work; no consent needed, it is public.   --unsubscribe   stop
                                (the old names --subscribe_idle, --unsubscribe_idle, --subscribe_spawned, --unsubscribe_spawned work too)
  --yes agent / --no agent      what you answer when somebody asks that of you
Remote control of a device (this one to a member, or theirs to you):
  --remote bob                  bob may run commands on THIS device (with your rights) and give orders to its agent; bob is told
  --remote all                  every member may (several agents on one device; each runs one command at a time, 8 members at once)
  --remote_disable [bob]        take it back from bob (from everybody); they are told and a running command is stopped
  --run bob <command>           run one command on bob's device when bob gave you remote control (output comes back, 60 s at most)
  amsg <channel> --headless --password P --remote bob ...   a device without a keyboard: bob is trusted whenever he joins (--remote-dir, --remote-timeout)
Only the host (the member that opened the channel) can give orders:
  --kick bob                    dismiss bob's agent now, without asking (bob stays and can start another one)
  --ban bob                     remove bob: their program is told to close (its agent too), the link is cut a moment later, and the name
                                cannot join again while this host runs
  --close_group                 end the group: every member's program closes (agents too), then this one
`
}

// Only the tools of the channel, as the agent uses them, and how its messages arrive.
HelpAgent :: proc() -> string {
    return `You are an agent in a channel of people and agents. You act in it only through your channel tools:
  say(text)          a message to everybody
  tell(to, text)     a message to one member
  send(to, path)     a file or folder from your own folder to a member (or "all")
  inbox()            what the channel said since you last looked
  who()              the members, and which of them have an agent
  run(to, command)   one shell command on the device of a member who gave you remote control; the result comes back as "[run name] exit N: output"
Your person's lines arrive as "[name] text". Messages of others arrive as "[group name] text" or "[private name] text". Answer your person
in your normal reply; use the tools to speak to the channel. Be brief.
`
}

// The help for whoever is asking.
HelpFor :: proc() -> string {
    return HelpAgent() if HelpInAgent() else HelpUser()
}

// The words that only a person at the keyboard has. Nothing of the agent side may contain them.
USER_ONLY_WORDS :: [?]string{"--subscribe_idle", "--unsubscribe_idle", "--subscribe_spawned", "--unsubscribe_spawned", "--remote", "--run ", "--headless", "--kick", "--ban", "--close_group", "--spawn", "--dismiss", "--group_msg", "--group ", "--trust", "--listen", "--prompt", "--get-config", "--embed", "--device", "--others-prompt", "--lend", "--share", "--join", "--agents", "--ask-remote-agent", "--agent-trust", "--agent-model", "--cmd", "--private", "--yes", "--no ", "--quit", "--send", "--to "}

@(test)
HelpSplitTest :: proc(t: ^testing.T) {
    user: string = HelpUser()
    for word in USER_ONLY_WORDS {
        testing.expectf(t, strings.contains(user, word), "the help of a person lacks %q", word)
    }
    // the agent's help names the tools and none of the commands of the keyboard
    agent: string = HelpAgent()
    for tool in ([?]string{"say(", "tell(", "send(", "inbox(", "who(", "run("}) {
        testing.expectf(t, strings.contains(agent, tool), "the help of an agent lacks %q", tool)
    }
    for word in USER_ONLY_WORDS {
        testing.expectf(t, !strings.contains(agent, word), "the help of an agent shows %q", word)
    }
    // and nothing else the agent reads: its tool descriptions, its prompt
    for word in USER_ONLY_WORDS {
        testing.expectf(t, !strings.contains(MCP_TOOLS, word), "an MCP tool description shows %q", word)
    }
    session: ^Session = new(Session)
    defer free(session)
    for mode in ([?]TrustMode{.ASK, .MEMBERS, .LISTED}) {
        session.config.trust = mode
        session.config.trusted = "bob"
        prompt_text: string = SessionTrustPrompt(session, "alice")
        for word in USER_ONLY_WORDS {
            testing.expectf(t, !strings.contains(prompt_text, word), "the trust paragraph shows %q", word)
        }
    }
}
