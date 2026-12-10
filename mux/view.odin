package mux

import "core:fmt"
import "core:strings"
import tui "../tui"

// What a client does with a key and sees on its screen, the same for a single process (`tool/mux1`) and for the server (`daemon.odin`).

// A key typed at the client: keys go to the active pane of the client's session, after the prefix key (`set -g prefix`, C-b) they run what is bound to them.
// True when the client should leave.
ClientKey :: proc(c: ^CommandContext, key: tui.Key, prefix: ^bool) -> bool {
    if c.home == nil {
        return c.quit
    }
    if c.prompt.kind != .NONE {
        PromptKey(c, key)
        return c.quit
    }
    name: string = "C-b"
    if OptionIsSet(c.home.global, "prefix") {
        name = OptionText(c.home.global, "prefix")
    }
    prefix_key, _ := KeyFromName(name)
    pane: ^Pane = WindowActive(c.home.current)
    if !prefix^ {
        if KeyEqual(key, prefix_key) {
            prefix^ = true
            return false
        }
        // a pane in copy mode takes the keys of its table; else a binding without a prefix, else the program
        if pane.copy != nil {
            keys, _ := OptionShow(&c.home.current.options, "mode-keys")
            if text := BindingFind(c.bindings, key, .COPY_VI if keys == "vi" else .COPY); text != "" {
                CommandRunText(c, text)
            }
        } else if text := BindingFind(c.bindings, key, .ROOT); text != "" {
            CommandRunText(c, text)
        } else {
            PaneKey(pane, key)
        }
        return c.quit
    }
    prefix^ = false
    if KeyEqual(key, prefix_key) {
        if pane.copy == nil {
            PaneKey(pane, key)                           // the prefix twice sends it to the program
        }
        return false
    }
    if text := BindingFind(c.bindings, key); text != "" {
        CommandRunText(c, text)
    }
    return c.quit
}

// Text pasted at the client: into the open prompt, else to the active pane.
ClientPaste :: proc(c: ^CommandContext, text: string) {
    if c.home == nil {
        return
    }
    if c.prompt.kind != .NONE {
        PromptPaste(&c.prompt, text)
        return
    }
    PanePaste(WindowActive(c.home.current), text)
}

// The lines the status line takes (`set -g status off`: none).
StatusRows :: proc(s: ^Session) -> int {
    return 0 if OptionNumber(&s.options, "status") == 0 else 1
}

// The session on the screen: the current window and under it the status line as tmux's formats say (`status-left`, then the windows with `window-status-format`
// and the current one with its own). An open prompt, else `message`, takes the status line's place.
SessionDraw :: proc(s: ^Session, t: ^tui.Tui, message: string, prompt: ^Prompt = nil) {
    WindowDraw(s.current, t, 0, 0)
    asking: bool = prompt != nil && prompt.kind != .NONE
    if StatusRows(s) == 0 && message == "" && !asking {
        return
    }
    ctx: FormatContext = {s, s.current, -1}
    status: string = fmt.tprintf("%s%s", FormatExpand(ctx, "#{E:status-left}"), FormatExpand(ctx, "#{W:#{E:window-status-format} ,#{E:window-status-current-format} }"))
    if message != "" {
        first: string = message
        if end := strings.index_byte(first, '\n'); end >= 0 {
            first = first[:end]
        }
        status = fmt.tprintf(" %s", first)
    }
    style: tui.Style = {fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN}
    if message != "" || asking {
        style.bg = tui.COLOR_YELLOW                      // tmux's `message-style`
    }
    for x in 0 ..< t.columns {
        tui.TuiPut(t, x, t.rows - 1, ' ', style)
    }
    if asking {
        PromptDraw(prompt, t, t.rows - 1, style)
        return
    }
    tui.TuiText(t, 0, t.rows - 1, status, style)
}

// Reads the programs of every session and ends what has no program left (panes, windows, sessions; `ServerKillSession` frees the session). True when something
// changed. `ended` runs before a session without windows is freed.
ServerPump :: proc(sv: ^Server) -> (changed: bool) {
    for i := sv.count - 1; i >= 0; i -= 1 {
        s: ^Session = sv.sessions[i]
        changed = SessionPump(s) || changed
        exited: bool
        for k in 0 ..< s.count {
            for j in 0 ..< s.windows[k].count {
                exited = exited || s.windows[k].panes[j].exited
            }
        }
        if exited {
            changed = true
            if !SessionReap(s) {
                ServerKillSession(sv, s)
            }
        }
    }
    return
}
