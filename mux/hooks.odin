package mux

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

// tmux's hooks (`set-hook`, `show-hooks`). A hook is an array option whose items are command text (the end of `OPTION_TABLE`). Two kinds run, as in tmux:
// `after-<command>` and `command-error` right after the command (`cmdq_insert_hook` of cmd-queue.c), and the events (notify.c) once the whole command list is
// done. tmux raises events at the place that changes something; here sessions, windows and panes are compared with how they were before, after each command
// (`HooksEnter`, `HooksSync`, `HooksLeave`), so every way of changing them counts. Commands of a hook raise no hooks.

HOOK_EVENTS_MAX :: 64

HookEvent :: struct {
    name: string,
    session_id: int,                                     // -1: none (the target is the session used last)
    window_id: int,                                      // -1: none
    pane_id: int,                                        // -1: none
    session_name: string,                                // temp memory, "" for events about a window or a pane
    window_name: string,
    arguments: string,                                   // after hooks: the words of the command
    bare: bool,                                          // `set-hook -R`: only `#{hook}` is told
}

HookPaneSet :: struct {
    ids: [WINDOW_PANES_MAX]int,
    in_mode: [WINDOW_PANES_MAX]bool,
    count: int,
}

@(private)
HookWindow :: struct {
    session_id, window_id: int,
    name, session_name: string,
    layout: string,
    active, columns, rows: int,
    zoomed: bool,
    panes: HookPaneSet,
}

@(private)
HookSession :: struct {
    id, current: int,
    name: string,
}

@(private)
HookState :: struct {
    sessions: []HookSession,
    windows: []HookWindow,
}

HookQueue :: struct {
    used: bool,                                          // a hook was set once: before that nothing is compared
    events: [HOOK_EVENTS_MAX]HookEvent,
    count: int,
    before: ^HookState,                                  // temp memory, alive within one command or pump
}

OptionIsHook :: proc(index: int) -> bool {
    return index >= OPTION_HOOKS_FIRST
}

@(private)
HookServer :: proc(c: ^CommandContext) -> ^Server {
    if c.server != nil {
        return c.server
    }
    if c.home != nil {
        return c.home.server
    }
    return c.session.server if c.session != nil else nil
}

// Takes the picture that `HooksSync` compares with.
HooksBaseline :: proc(sv: ^Server) {
    if sv == nil || !sv.hooks.used {
        return
    }
    sv.hooks.before = HooksPicture(sv)
}

@(private)
HooksPicture :: proc(sv: ^Server) -> ^HookState {
    state: ^HookState = new(HookState, context.temp_allocator)
    sessions: [dynamic]HookSession = make([dynamic]HookSession, context.temp_allocator)
    windows: [dynamic]HookWindow = make([dynamic]HookWindow, context.temp_allocator)
    for s in sv.sessions[:sv.count] {
        append(&sessions, HookSession{s.id, s.current.id if s.current != nil else -1, strings.clone(s.name, context.temp_allocator)})
        for w in s.windows[:s.count] {
            root: LayoutCell = w.layout.cells[w.layout.root]
            record: HookWindow = {
                session_id = s.id, window_id = w.id, active = w.panes[w.active].id, columns = root.sx, rows = root.sy, zoomed = w.zoomed,
                name = strings.clone(w.name, context.temp_allocator), session_name = sessions[len(sessions) - 1].name,
                layout = strings.clone(LayoutDump(&w.layout), context.temp_allocator),
            }
            record.panes.count = w.count
            for p, i in w.panes[:w.count] {
                record.panes.ids[i], record.panes.in_mode[i] = p.id, p.copy != nil
            }
            append(&windows, record)
        }
    }
    state.sessions, state.windows = sessions[:], windows[:]
    return state
}

// Queues an event. A full queue drops it.
HookPush :: proc(sv: ^Server, event: HookEvent) {
    if sv == nil || !sv.hooks.used || sv.hooks.count >= HOOK_EVENTS_MAX {
        return
    }
    sv.hooks.events[sv.hooks.count] = event
    sv.hooks.count += 1
}

@(private)
HookFindWindow :: proc(state: ^HookState, session_id: int, window_id: int) -> ^HookWindow {
    for &w in state.windows {
        if w.session_id == session_id && w.window_id == window_id {
            return &w
        }
    }
    return nil
}

@(private)
HookFindSession :: proc(state: ^HookState, id: int) -> ^HookSession {
    for &s in state.sessions {
        if s.id == id {
            return &s
        }
    }
    return nil
}

@(private)
HookHasPane :: proc(set: ^HookPaneSet, id: int) -> (index: int, ok: bool) {
    for i in 0 ..< set.count {
        if set.ids[i] == id {
            return i, true
        }
    }
    return 0, false
}

// Queues what changed since the picture, in the order tmux raises it, and takes a new picture. `exits`: the panes that are gone ended by themselves.
HooksSync :: proc(sv: ^Server, exits: bool = false) {
    if sv == nil || !sv.hooks.used || sv.hooks.before == nil {
        return
    }
    old: ^HookState = sv.hooks.before
    new_state: ^HookState = HooksPicture(sv)
    sv.hooks.before = new_state

    SessionEvent :: proc(sv: ^Server, name: string, s: ^HookSession) {
        HookPush(sv, {name = name, session_id = s.id, window_id = -1, pane_id = -1, session_name = s.name})
    }
    LinkEvent :: proc(sv: ^Server, name: string, w: ^HookWindow) {
        HookPush(sv, {name = name, session_id = w.session_id, window_id = w.window_id, pane_id = -1, session_name = w.session_name, window_name = w.name})
    }
    WindowEvent :: proc(sv: ^Server, name: string, w: ^HookWindow) {
        HookPush(sv, {name = name, session_id = w.session_id, window_id = w.window_id, pane_id = -1, window_name = w.name})
    }
    PaneEvent :: proc(sv: ^Server, name: string, w: ^HookWindow, pane: int) {
        HookPush(sv, {name = name, session_id = w.session_id, window_id = w.window_id, pane_id = pane})
    }
    Exited :: proc(sv: ^Server, w: ^HookWindow, now: ^HookWindow) {
        for i in 0 ..< w.panes.count {
            gone: bool = now == nil
            if !gone {
                _, found := HookHasPane(&now.panes, w.panes.ids[i])
                gone = !found
            }
            if gone {
                PaneEvent(sv, "pane-exited", w, w.panes.ids[i])
            }
        }
    }

    for &s in old.sessions {
        if HookFindSession(new_state, s.id) == nil {
            for &w in old.windows {
                if w.session_id == s.id && exits {
                    Exited(sv, &w, nil)
                }
            }
            SessionEvent(sv, "session-closed", &s)
            for &w in old.windows {
                if w.session_id == s.id {
                    LinkEvent(sv, "window-unlinked", &w)
                }
            }
        }
    }
    for &s in new_state.sessions {
        was: ^HookSession = HookFindSession(old, s.id)
        if was == nil {
            for &w in new_state.windows {
                if w.session_id == s.id {
                    LinkEvent(sv, "window-linked", &w)
                }
            }
            SessionEvent(sv, "session-created", &s)
            continue
        }
        if was.name != s.name {
            SessionEvent(sv, "session-renamed", &s)
        }
        if was.current != s.current {
            SessionEvent(sv, "session-window-changed", &s)
        }
        for &w in new_state.windows {
            if w.session_id == s.id && HookFindWindow(old, s.id, w.window_id) == nil {
                LinkEvent(sv, "window-linked", &w)
            }
        }
        for &w in old.windows {
            if w.session_id != s.id {
                continue
            }
            now: ^HookWindow = HookFindWindow(new_state, s.id, w.window_id)
            if now == nil {
                if exits {
                    Exited(sv, &w, nil)
                }
                LinkEvent(sv, "window-unlinked", &w)
                continue
            }
            if exits {
                Exited(sv, &w, now)
            }
            if now.name != w.name {
                WindowEvent(sv, "window-renamed", now)
            }
            layout: bool = now.layout != w.layout || now.zoomed != w.zoomed
            // a pane that goes changes the layout before another one becomes active, a new pane is active before the layout is told
            closed: bool = now.panes.count < w.panes.count
            if layout && closed {
                WindowEvent(sv, "window-layout-changed", now)
            }
            if now.active != w.active {
                WindowEvent(sv, "window-pane-changed", now)
            }
            if layout && !closed {
                WindowEvent(sv, "window-layout-changed", now)
            }
            if now.columns != w.columns || now.rows != w.rows {
                WindowEvent(sv, "window-resized", now)
            }
            for i in 0 ..< now.panes.count {
                at, found := HookHasPane(&w.panes, now.panes.ids[i])
                if found && w.panes.in_mode[at] != now.panes.in_mode[i] {
                    PaneEvent(sv, "pane-mode-changed", now, now.panes.ids[i])
                }
            }
        }
    }
}

// Around everything that runs commands or changes a window: the events run when the outermost one is left.
HooksEnter :: proc(c: ^CommandContext) {
    if c.hook_depth == 0 && !c.in_hook {
        c.hooks_server = HookServer(c)
        HooksBaseline(c.hooks_server)
    }
    c.hook_depth += 1
}

HooksLeave :: proc(c: ^CommandContext) {
    c.hook_depth -= 1
    if c.in_hook {
        return
    }
    sv: ^Server = c.hooks_server if c.hooks_server != nil else HookServer(c)
    HooksSync(sv)
    if c.hook_depth == 0 {
        HooksDrain(c, sv)
    }
}

// Runs the queued events.
HooksDrain :: proc(c: ^CommandContext, server: ^Server = nil) {
    sv: ^Server = server if server != nil else HookServer(c)
    if sv == nil || c.in_hook {
        return
    }
    // commands of a hook raise nothing, so the queue only gets shorter
    for i := 0; i < sv.hooks.count; i += 1 {
        HookRun(c, sv, sv.hooks.events[i])
    }
    sv.hooks.count = 0
}

@(private)
HookSessionById :: proc(sv: ^Server, id: int) -> ^Session {
    for s in sv.sessions[:sv.count] {
        if s.id == id {
            return s
        }
    }
    return nil
}

// Runs the commands of one hook for its session and window, if it is set there. `c.message` keeps what it said; a hook with nothing to say changes nothing.
HookRun :: proc(c: ^CommandContext, sv: ^Server, event: HookEvent) {
    event := event
    s: ^Session = HookSessionById(sv, event.session_id)
    if s == nil && sv.count > 0 {
        s = ServerNewest(sv, nil)
    }
    window: ^Window
    if s != nil && event.window_id >= 0 {
        for w in s.windows[:s.count] {
            if w.id == event.window_id {
                window = w
            }
        }
    }
    options: ^Options = &sv.global
    if s != nil {
        options = &s.options
    }
    index: int = OptionFind(event.name)
    user: bool = strings.has_prefix(event.name, "@")
    if index >= 0 && OPTION_TABLE[index].scope != .SESSION && (window != nil || (s != nil && s.current != nil)) {
        options = &window.options if window != nil else &s.current.options
    }
    if !user && index < 0 {
        return
    }
    text: string = OptionText(options, event.name)
    if text == "" {
        return
    }
    text = strings.clone(text, context.temp_allocator)   // a hook may set or unset itself

    session, home, current, target := c.session, c.home, c.window, c.hook_window
    server, shown := c.server, sv.client_homes[c.slot]
    c.server = sv                                        // a hook can run when its session is gone
    message, more := c.message, c.more
    c.session, c.home, c.hook_window = s, s, window
    c.message = ""
    c.in_hook = true
    sv.hook = &event
    lines: string = text
    for line in strings.split_lines_iterator(&lines) {
        if line == "" {
            continue
        }
        if !CommandRunText(c, line) {
            break
        }
        if c.home != s {                                 // `switch-client` in a hook stays
            break
        }
    }
    sv.hook = nil
    c.in_hook = false
    if c.home == s {
        c.home = home if home == nil || HookSessionAlive(sv, home) else ServerNewest(sv, nil)
        sv.client_homes[c.slot] = shown
        if HookSessionAlive(sv, session) {
            c.session, c.window = session, current
        } else {
            c.session, c.window = c.home, c.home.current if c.home != nil else nil
        }
    }
    c.server, c.hook_window = server, target
    if message != "" && c.message == "" {
        c.message = message
    }
    c.more = more
    HooksBaseline(sv)                                    // what the hook changed raises nothing
}

@(private)
HookSessionAlive :: proc(sv: ^Server, s: ^Session) -> bool {
    for other in sv.sessions[:sv.count] {
        if other == s {
            return true
        }
    }
    return false
}

// The variables of a hook's commands (`#{hook}`, `#{hook_session_name}`...).
HookVariable :: proc(event: ^HookEvent, name: string) -> (value: string, ok: bool) {
    if event == nil || (event.bare && name != "hook") {
        return "", false
    }
    switch name {
    case "hook":
        return event.name, true
    case "hook_arguments":
        return event.arguments, true
    case "hook_session":
        return fmt.tprintf("$%d", event.session_id) if event.session_name != "" else "", true
    case "hook_session_name":
        return event.session_name, true
    case "hook_window":
        return fmt.tprintf("@%d", event.window_id) if event.window_id >= 0 && event.pane_id < 0 else "", true
    case "hook_window_name":
        return event.window_name, true
    case "hook_pane":
        return fmt.tprintf("%%%d", event.pane_id) if event.pane_id >= 0 else "", true
    }
    return "", false
}

// The name an `after-` hook is called by for a command or its alias, "" when tmux has none for it.
@(private)
HookCommandName :: proc(name: string) -> string {
    switch name {
    case "splitw": return "split-window"
    case "neww": return "new-window"
    case "new": return "new-session"
    case "selectp": return "select-pane"
    case "selectw", "next-window", "next", "previous-window", "prev", "last-window", "last": return "select-window"
    case "killp": return "kill-pane"
    case "display": return "display-message"
    case "displayp": return "display-panes"
    case "lsk": return "list-keys"
    case "lsp": return "list-panes"
    case "ls": return "list-sessions"
    case "lsw": return "list-windows"
    case "pasteb": return "paste-buffer"
    case "rename": return "rename-session"
    case "renamew": return "rename-window"
    case "resizep": return "resize-pane"
    case "resizew": return "resize-window"
    case "selectl": return "select-layout"
    case "send": return "send-keys"
    case "setb": return "set-buffer"
    case "setenv": return "set-environment"
    case "set": return "set-option"
    case "showenv": return "show-environment"
    case "show", "show-window-options", "showw": return "show-options"
    case "bind": return "bind-key"
    case "unbind": return "unbind-key"
    case "refresh": return "refresh-client"
    }
    return name
}

// After a command: its `after-` hook, or `command-error`, from the options of its session.
@(private)
HookAfterCommand :: proc(c: ^CommandContext, words: []string, ok: bool) {
    sv: ^Server = HookServer(c)
    if sv == nil || !sv.hooks.used || c.in_hook {
        return
    }
    HooksSync(sv)                                        // what the command changed, before the hook changes more
    name: string = "command-error"
    if ok {
        name = fmt.tprintf("after-%s", HookCommandName(words[0]))
        if OptionFind(name) < 0 {
            return
        }
        name = OPTION_TABLE[OptionFind(name)].name
    }
    s: ^Session = c.session if HookSessionAlive(sv, c.session) else nil
    window: ^Window = c.window if s != nil else nil
    if s != nil {
        found: bool
        for w in s.windows[:s.count] {
            found = found || w == window
        }
        if !found || name == "after-new-window" || name == "after-select-window" || name == "after-new-session" {
            window = s.current
        }
    }
    event: HookEvent = {
        name = name, session_id = s.id if s != nil else -1, window_id = window.id if window != nil else -1, pane_id = -1,
        arguments = strings.join(words[1:], " ", context.temp_allocator),
    }
    HookRun(c, sv, event)
}

// The answers are what tmux 3.6 printed for the same commands.
@(test)
HooksTmuxTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
        short: string = "cmd /c exit"
    } else {
        command: []string = {"/bin/sh"}
        short: string = "true"
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    run :: proc(t: ^testing.T, c: ^CommandContext, text: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, text), c.message, loc = loc)
    }
    // what the hooks wrote to `@o`, which is emptied again
    log :: proc(c: ^CommandContext) -> string {
        CommandRunText(c, "show-options -gv @o")
        text: string = strings.clone(c.message, context.temp_allocator)
        CommandRunText(c, "set -g @o ''")
        return text
    }
    answer :: proc(c: ^CommandContext, text: string) -> string {
        CommandRunText(c, text)
        return c.message
    }

    // set-hook and show-hooks
    run(t, &c, "set-hook -g after-split-window 'split-window -d'; set-hook -ga after-split-window 'display-message hi'")
    testing.expect_value(t, answer(&c, "show-hooks -g after-split-window"), "after-split-window[0] split-window -d\nafter-split-window[1] display-message hi")
    testing.expect_value(t, answer(&c, "show-options -g after-split-window"), "after-split-window[0] split-window -d\nafter-split-window[1] display-message hi")
    testing.expect_value(t, answer(&c, "show-hooks -g after-new-session"), "after-new-session")
    testing.expect_value(t, answer(&c, "show-hooks after-split-window"), "")
    run(t, &c, "set-hook -gu 'after-split-window[0]'")
    testing.expect_value(t, answer(&c, "show-hooks -g after-split-window"), "after-split-window[1] display-message hi")
    run(t, &c, "set-hook -ga after-split-window killp")
    testing.expect_value(t, answer(&c, "show-hooks -g after-split-window"), "after-split-window[0] killp\nafter-split-window[1] display-message hi")
    run(t, &c, "set-hook -g after-split-window ''")
    testing.expect_value(t, answer(&c, "show-hooks -g after-split-window"), "after-split-window")
    testing.expect(t, !CommandRunText(&c, "set-hook -g nothing x"))
    testing.expect_value(t, c.message, "invalid option: nothing")
    testing.expect(t, !CommandRunText(&c, "set-hook -g after-kill-pane bogus"))
    testing.expect_value(t, c.message, "unknown command: bogus")
    testing.expect(t, !CommandRunText(&c, "set-hook -g after-kill-pane"))
    run(t, &c, "set-hook -g window-renamed 'killp'; set-hook -g after-kill-pane 'display-message x'")
    all: string = answer(&c, "show-hooks -g")
    testing.expect(t, strings.has_prefix(all, "after-bind-key\n"), all)
    testing.expect(t, strings.contains(all, "\nafter-kill-pane[0] display-message x\n") && !strings.contains(all, "window-renamed"), all)
    testing.expect(t, strings.contains(answer(&c, "show-hooks -gw"), "\nwindow-renamed[0] killp\n"))
    testing.expect(t, !strings.contains(answer(&c, "show-options -g"), "after-"))
    run(t, &c, "set-hook window-renamed 'selectl tiled'")
    testing.expect_value(t, answer(&c, "show-hooks -w"), "window-renamed[0] selectl tiled")
    testing.expect_value(t, answer(&c, "show-hooks"), "")
    run(t, &c, "set-hook -uw window-renamed; set-hook -gu window-renamed; set-hook -gu after-kill-pane; set-hook -gu after-split-window")

    // a `{ }` block over several lines is one item
    run(t, &c, "set -g @o ''; set-hook -g after-kill-pane {\n  set -ga @o a,\n  set -ga @o b,\n}; set-hook -R after-kill-pane; set-hook -gu after-kill-pane")
    testing.expect_value(t, log(&c), "a,b,")

    // the formats of a hook's commands, `-R` and `command-error`
    run(t, &c, "set -g @o ''; set-hook -g @mine 'set -ga @o mine,'; set-hook -R @mine; set-hook -g after-kill-pane 'set -ga @o k,'; set-hook -R after-kill-pane")
    testing.expect_value(t, log(&c), "mine,k,")
    run(t, &c, `set-hook -g after-display-message 'set -gF @o "#{hook}|#{hook_arguments}"'; display-message -p yo`)
    testing.expect_value(t, log(&c), "after-display-message|-p yo")
    run(t, &c, `set-hook -gu after-display-message; set-hook -gu after-kill-pane; set-hook -g command-error 'set -gaF @o "#{hook}"'`)
    testing.expect(t, !CommandRunText(&c, "kill-pane -t %99"))
    testing.expect_value(t, log(&c), "command-error")

    // the after hook runs right after its command, the events when the list is done
    run(t, &c, "set-hook -g after-split-window 'set -ga @o after,'; set-hook -g window-pane-changed 'set -ga @o pane,'; set-hook -g window-layout-changed 'set -ga @o layout,'")
    run(t, &c, "split-window; set -ga @o next,")
    testing.expect_value(t, log(&c), "after,next,pane,layout,")
    run(t, &c, "set-hook -gu after-split-window; set-hook -gu window-pane-changed; set-hook -gu window-layout-changed")
    run(t, &c, "set-hook -g window-linked 'set -ga @o linked,'; set-hook -g session-window-changed 'set -ga @o swc,'; set-hook -g after-new-window 'set -ga @o after,'")
    run(t, &c, "new-window")
    testing.expect_value(t, log(&c), "after,swc,linked,")
    run(t, &c, "set-hook -g window-unlinked 'set -ga @o unlinked,'; kill-window")
    testing.expect_value(t, log(&c), "swc,unlinked,")
    run(t, &c, `set-hook -g window-pane-changed 'set -gaF @o "#{hook_window}/#{hook_pane}/#{pane_id},"'; select-pane -t %0`)
    testing.expect_value(t, log(&c), "@0//%0,")

    // a hook's commands raise none
    run(t, &c, "set-hook -g after-set-option 'set -ga @o so,'; set -g @p 1")
    testing.expect_value(t, answer(&c, "show-options -gv @o"), "so,")
    run(t, &c, "set-hook -gu after-set-option; set -g @o ''")

    // a program that ends: `pane-exited`, then what its going changes
    run(t, &c, `set-hook -g pane-exited 'set -gaF @o "exit=#{hook_pane}#{hook_window},"'; set-hook -gu window-pane-changed; set-hook -g window-layout-changed 'set -ga @o layout,'`)
    run(t, &c, fmt.tprintf("split-window '%s'", short))
    testing.expect_value(t, log(&c), "layout,")
    server: ^Server = s.server
    for _ in 0 ..< 500 {
        SessionPump(&s)
        if SessionHasExited(&s) {
            break
        }
        time.sleep(10 * time.Millisecond)
    }
    ServerPump(server)
    HooksDrain(&c)
    testing.expect_value(t, log(&c), "exit=%3,layout,")
}
