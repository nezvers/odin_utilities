package mux

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

// The commands that move panes and windows about: `select-layout` and its relatives, `swap-pane`, `rotate-window`, `break-pane`, `join-pane`, `move-window`,
// `swap-window`, `last-pane` (tmux's `cmd-*.c` of those names). Which pane and window end up active and last follows what they do there;
// `tool/layoutdiff` compares them with tmux.

// A pane and where it is.
PaneAt :: struct {
    session: ^Session,
    window: ^Window,
    index: int,                                          // in the window's list
}

// The pane a target names, without changing what the command works on ("": the current one).
@(private)
FindPane :: proc(c: ^CommandContext, target: string) -> (at: PaneAt, ok: bool) {
    session, window := c.session, c.window
    defer c.session, c.window = session, window
    a: Arguments
    a.value['t'] = target
    at.index = TargetPane(c, &a) or_return
    at.session, at.window = c.session, c.window
    return at, true
}

// What `-s` names; without it the marked pane when there is one, as in tmux.
@(private)
SourcePane :: proc(c: ^CommandContext, a: ^Arguments) -> string {
    if a.present['s'] || c.session == nil || c.session.server.marked == 0 {
        return a.value['s']
    }
    return fmt.tprintf("%%%d", c.session.server.marked - 1)
}

// True when the marked pane is one of the window's.
WindowMarked :: proc(sv: ^Server, w: ^Window) -> bool {
    return sv.marked > 0 && WindowIndexOfId(w, sv.marked - 1) >= 0
}

// ---- the panes of a window -----------------------------------------------------------------------------------------------------------------------------

// The pane `to` is the active one now: the one that was (`current`, an id that may have left the window) goes on the stack of last panes.
@(private)
SwitchActive :: proc(w: ^Window, current: ^int, to: int) {
    if current^ == to {
        return
    }
    WindowLastRemove(w, to)
    WindowLastRemove(w, current^)
    copy(w.last[1:w.last_count + 1], w.last[:w.last_count])
    w.last[0] = current^
    w.last_count += 1
    current^ = to
    w.panes[WindowIndexOfId(w, to)].active_point = w.points^
    w.points^ += 1
}

// The panes of the window in the order of its list, as the layout's presets take them.
@(private)
PaneIds :: proc(w: ^Window) -> []int {
    ids: []int = make([]int, w.count, context.temp_allocator)
    for i in 0 ..< w.count {
        ids[i] = w.panes[i].id
    }
    return ids
}

// The main pane's size and the columns of `tiled` of the window's options (the size can be a percentage).
@(private)
PresetOptions :: proc(w: ^Window) -> LayoutOptions {
    options: LayoutOptions = LAYOUT_OPTIONS_DEFAULT
    if size, ok := ParseSize(OptionText(&w.options, "main-pane-width"), w.layout.sx); ok {
        options.main_pane_width = size
    }
    if size, ok := ParseSize(OptionText(&w.options, "main-pane-height"), w.layout.sy); ok {
        options.main_pane_height = size
    }
    options.other_pane_height = OptionText(&w.options, "other-pane-height")
    options.other_pane_width = OptionText(&w.options, "other-pane-width")
    options.tiled_max_columns = OptionNumber(&w.options, "tiled-layout-max-columns")
    return options
}

// `select-layout [-Enp] [-t pane] [layout-name]`, `next-layout [-t window]`, `previous-layout [-t window]`
@(private)
CmdSelectLayout :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    next: bool = name == "next-layout" || name == "nextl"
    previous: bool = name == "previous-layout" || name == "prevl"
    a, reason, ok := ArgsParse("t:" if next || previous else "Enpt:", args)
    if !ok || len(a.positional) > 1 {
        c.message = reason if !ok else "usage: select-layout [-Enp] [-t target-pane] [layout-name]"
        return false
    }
    index: int
    w: ^Window
    if next || previous {
        w = c.window
        if c.session != nil {
            w = TargetWindow(c, &a) or_return
        }
    } else {
        index = TargetPane(c, &a) or_return
        w = c.window
    }
    next, previous = next || a.present['n'], previous || a.present['p']
    WindowUnzoom(w)
    switch {
    case next:
        LayoutSelect(&w.layout, LayoutPresetNext(&w.layout), PaneIds(w), PresetOptions(w))
    case previous:
        LayoutSelect(&w.layout, LayoutPresetPrevious(&w.layout), PaneIds(w), PresetOptions(w))
    case a.present['E']:
        LayoutSpreadOut(&w.layout, w.panes[index].id)
    case len(a.positional) == 1:
        if preset, found := LayoutPresetLookup(a.positional[0]); found {
            LayoutSelect(&w.layout, preset, PaneIds(w), PresetOptions(w))
        } else if !LayoutParse(&w.layout, a.positional[0], PaneIds(w)) {
            c.message = fmt.tprintf("invalid layout: %s", a.positional[0])
            return false
        }
    case w.layout.last_preset >= 0:
        LayoutSelect(&w.layout, LayoutPreset(w.layout.last_preset), PaneIds(w), PresetOptions(w))
    }
    WindowFit(w)
    return true
}

// `swap-pane [-dDUZ] [-s source] [-t target]`
@(private)
CmdSwapPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("dDs:t:UZ", args)
    if !ok {
        c.message = reason
        return false
    }
    source, target: PaneAt
    source = FindPane(c, SourcePane(c, &a)) or_return
    target = FindPane(c, a.value['t']) or_return
    to: ^Window = target.window
    if a.present['D'] || a.present['U'] {
        step: int = 1 if a.present['D'] else to.count - 1
        source = {target.session, to, (target.index + step) % to.count}
    }
    from: ^Window = source.window
    first, second: ^Pane = from.panes[source.index], to.panes[target.index]
    // the zoom ends also when there is nothing to swap
    from_zoomed, to_zoomed: bool = from.zoomed, to.zoomed
    WindowUnzoom(from)
    WindowUnzoom(to)
    defer if a.present['Z'] {
        if from_zoomed {
            WindowZoom(from)
        }
        if to_zoomed {
            WindowZoom(to)
        }
    }
    if first == second {
        return true
    }
    from_active: int = from.panes[from.active].id
    to_active: int = to.panes[to.active].id
    first_cell: int = LayoutFind(&from.layout, first.id)
    second_cell: int = LayoutFind(&to.layout, second.id)
    from.panes[source.index], to.panes[target.index] = second, first
    from.layout.cells[first_cell].pane = second.id
    to.layout.cells[second_cell].pane = first.id
    to_current: ^int = &from_active if from == to else &to_active
    if !a.present['d'] {
        SwitchActive(from, &from_active, second.id)
        if from != to {
            SwitchActive(to, &to_active, first.id)
        }
    } else {
        if from_active == first.id {
            SwitchActive(from, &from_active, second.id)
        }
        if to_current^ == second.id {
            SwitchActive(to, to_current, first.id)
        }
    }
    from.active = WindowIndexOfId(from, from_active)
    to.active = WindowIndexOfId(to, to_current^)
    if from != to {
        WindowLastRemove(from, first.id)
        WindowLastRemove(to, second.id)
    }
    WindowFit(from)
    WindowFit(to)
    return true
}

// `rotate-window [-DUZ] [-t window]`: the panes move round the places of the layout.
@(private)
CmdRotateWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("Dt:UZ", args)
    if !ok {
        c.message = reason
        return false
    }
    w: ^Window = c.window
    if c.session != nil {
        w = TargetWindow(c, &a) or_return
    }
    zoomed: bool = w.zoomed
    WindowUnzoom(w)
    active: int = w.panes[w.active].id
    places: [WINDOW_PANES_MAX]int
    for i in 0 ..< w.count {
        places[i] = LayoutFind(&w.layout, w.panes[i].id)
    }
    down: bool = a.present['D']
    if down {
        last: ^Pane = w.panes[w.count - 1]
        copy(w.panes[1:w.count], w.panes[:w.count - 1])
        w.panes[0] = last
    } else {
        first: ^Pane = w.panes[0]
        copy(w.panes[:w.count - 1], w.panes[1:w.count])
        w.panes[w.count - 1] = first
    }
    for i in 0 ..< w.count {
        w.layout.cells[places[i]].pane = w.panes[i].id
    }
    at: int = WindowIndexOfId(w, active)
    to: int = w.panes[(at + (w.count - 1 if down else 1)) % w.count].id
    SwitchActive(w, &active, to)
    w.active = WindowIndexOfId(w, active)
    WindowFit(w)
    if zoomed && a.present['Z'] {
        WindowZoom(w)
    }
    return true
}

// `last-pane [-Z] [-t window]`
@(private)
CmdLastPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:Z", args)
    if !ok {
        c.message = reason
        return false
    }
    w: ^Window = c.window
    if c.session != nil {
        w = TargetWindow(c, &a) or_return
    }
    index: int = -1
    if w.last_count > 0 {
        index = WindowIndexOfId(w, w.last[0])
    } else if w.count == 2 {
        index = 1 - w.active                             // the other one, also when it never was the active one
    }
    if index < 0 {
        c.message = "no last pane"
        return false
    }
    zoomed: bool = w.zoomed
    WindowSetActive(w, index)
    if zoomed && a.present['Z'] {
        WindowZoom(w)
    }
    return true
}

// ---- windows -------------------------------------------------------------------------------------------------------------------------------------------

// The windows are kept sorted by their numbers.
@(private)
SessionSort :: proc(s: ^Session) {
    for i in 1 ..< s.count {
        for j := i; j > 0 && s.numbers[j] < s.numbers[j - 1]; j -= 1 {
            s.numbers[j], s.numbers[j - 1] = s.numbers[j - 1], s.numbers[j]
            s.windows[j], s.windows[j - 1] = s.windows[j - 1], s.windows[j]
        }
    }
}

// Takes a window out of the list of a session without ending it. The caller has seen to which one is current.
@(private)
SessionUnlink :: proc(s: ^Session, window: ^Window) {
    LastRemove(s, window)
    for i in 0 ..< s.count {
        if s.windows[i] == window {
            copy(s.windows[i:s.count - 1], s.windows[i + 1:s.count])
            copy(s.numbers[i:s.count - 1], s.numbers[i + 1:s.count])
            s.count -= 1
            s.windows[s.count] = nil
            window.links -= 1
            break
        }
    }
    // a window takes its options from one of the sessions that have it
    if window.links > 0 && window.options.parent == &s.options {
        for other in s.server.sessions[:s.server.count] {
            if other != s && WindowNumber(other, window) >= 0 {
                WindowAdopt(window, other)
                break
            }
        }
    }
}

@(private)
WindowAdopt :: proc(window: ^Window, s: ^Session) {
    window.options.parent = &s.options
    window.command = s.command
    if window.count > 0 {
        WindowFit(window)                                // the session may have another `pane-border-status`
    }
}

// Puts a window into the session at `number`; one that is in no other session takes this one's options.
@(private)
SessionLink :: proc(s: ^Session, window: ^Window, number: int) {
    if window.links == 0 {
        WindowAdopt(window, s)
    }
    SessionInsert(s, window, number)
}

// The window leaves every session that has it, and ends (`kill-window`, the last pane going). A session left without windows ends too.
@(private)
WindowKill :: proc(c: ^CommandContext, window: ^Window, renumber: bool = true) {
    target: ^Session = c.session
    sv: ^Server = target.server if target != nil else c.server
    // one holder at a time: a group loses the window at once, and may end as a whole
    for s := WindowHolder(sv, window); s != nil; s = WindowHolder(sv, window) {
        if !SessionKillWindow(s, window, renumber) {
            SessionEmptied(c, s)
        }
    }
    if target != nil && slice.contains(sv.sessions[:sv.count], target) {
        c.session = target
    }
    if c.session != nil {
        c.window = c.session.current
    }
}

// A session lost its last window: it ends, and its group with it.
@(private)
SessionEmptied :: proc(c: ^CommandContext, s: ^Session) {
    server: ^Server = s.server
    s.current = nil
    members, count := GroupMembers(s)
    for member in members[:count] {
        AfterKill(c, member, server)
        ServerKillSession(server, member)
    }
    c.session, c.window = c.home, c.home.current if c.home != nil else nil
}

// tmux's `server_link_window`, and the unlink that follows it unless `link`: the window `w` of `from` gets the number `number` (-1: the first free one)
// in `to`. A session has a window once (tmux can link it twice).
@(private)
MoveWindow :: proc(c: ^CommandContext, from: ^Session, w: ^Window, to: ^Session, number: int, kill: bool, select: bool, link: bool = false) -> bool {
    number, select := number, select
    if from != to && from.group != nil && from.group == to.group {
        c.message = "sessions are grouped"
        return false
    }
    if number < 0 {
        number = NextFreeIndex(to, OptionNumber(&to.options, "base-index"))
    }
    if from != to && to.count >= SESSION_WINDOWS_MAX {
        c.message = "too many windows"
        return false
    }
    if (link || from != to) && WindowNumber(to, w) >= 0 {
        c.message = "window already linked to the session"
        return false
    }
    if existing := SessionFind(to, number); existing != nil {
        if existing == w {
            c.message = fmt.tprintf("same index: %d", number)
            return false
        }
        if !kill {
            c.message = fmt.tprintf("index in use: %d", number)
            return false
        }
        if to.current == existing {
            to.current, select = nil, true
        }
        SessionDrop(to, existing, false)
    }
    if from == to && !link {
        old: int = WindowNumber(to, w)
        was_current: bool = to.current == w
        for i in 0 ..< to.count {
            if to.windows[i] == w {
                to.numbers[i] = number
            }
        }
        SessionSort(to)
        switch {
        case select && !was_current:
            SessionSetCurrent(to, w)
        case select:
            LastRemove(to, w)
        case !was_current:
            LastRemove(to, w)
        case:
            // the current window goes away from under the client: to the one used last, else the one before the old number (wrapping)
            LastRemove(to, w)
            if to.last_count > 0 {
                to.current = to.last[0]
                LastRemove(to, to.current)
            } else {
                to.current = to.windows[to.count - 1]
                for i in 0 ..< to.count {
                    if to.numbers[i] < old {
                        to.current = to.windows[i]
                    }
                }
            }
        }
        GroupSync(to, old)
        return true
    }
    if !link {
        if from.current == w {
            if from.last_count > 0 {
                SessionLast(from)
            } else if from.count > 1 {
                SessionPrevious(from)
            }
        }
        SessionUnlink(from, w)
    }
    SessionLink(to, w, number)
    if select || to.current == nil {
        SessionSetCurrent(to, w)
    }
    GroupSync(to)
    GroupSync(from)
    if from.count == 0 {
        SessionEmptied(c, from)
    }
    return true
}

// The session and the number a `-t` of `move-window` and `break-pane` names: the number need not be taken (-1: the first free one).
@(private)
TargetNumber :: proc(c: ^CommandContext, target: string) -> (s: ^Session, number: int, window: ^Window, ok: bool) {
    session, current := c.session, c.window
    defer c.session, c.window = session, current
    ApplySession(c, target) or_return
    s, number = c.session, -1
    window = s.current
    if text := WindowPart(target); text != "" {
        if value, is_number := strconv.parse_int(text); is_number && text[0] != '+' && text[0] != '-' {
            number, window = value, SessionFind(s, value)
        } else if found, valid := SessionResolve(s, text); valid {
            number, window = WindowNumber(s, found), found
        } else {
            c.message = fmt.tprintf("can't find window: %s", text)
            return
        }
    }
    return s, number, window, true
}

// The window of a `-s` ("": the current one), and its session.
@(private)
SourceWindow :: proc(c: ^CommandContext, target: string) -> (s: ^Session, w: ^Window, ok: bool) {
    session, current := c.session, c.window
    defer c.session, c.window = session, current
    a: Arguments
    a.value['t'] = target
    w = TargetWindow(c, &a) or_return
    return c.session, w, true
}

// `move-window [-abdkr] [-s source] [-t target]`, `link-window [-abdk] [-s source] [-t target]`
@(private)
CmdMoveWindow :: proc(c: ^CommandContext, args: []string, link: bool) -> bool {
    a, reason, ok := ArgsParse("abdks:t:" if link else "abdkrs:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    if a.present['r'] {
        // `-t` names the session here, a window after it is not looked at
        text: string = a.value['t']
        if colon := strings.index_byte(text, ':'); colon >= 0 {
            text = text[:colon]
        }
        s: ^Session = TargetSession(c, text) or_return
        SessionRenumber(s)
        return true
    }
    from, w := SourceWindow(c, a.value['s']) or_return
    to, number, target := TargetNumber(c, a.value['t']) or_return
    if a.present['a'] || a.present['b'] {
        if link && WindowNumber(to, w) >= 0 {
            c.message = "window already linked to the session"
            return false                                 // before the numbers make room for it
        }
        number = SessionShuffleUp(to, target if target != nil else to.current, a.present['b'])
        if number < 0 {
            c.message = "no free window number"
            return false
        }
    }
    renumber: bool = !a.present['s'] && OptionNumber(&from.options, "renumber-windows") != 0
    only: bool = !link && from != to && from.count == 1           // the session ends with it
    MoveWindow(c, from, w, to, number, a.present['k'], !a.present['d'], link) or_return
    if renumber && !only {
        GroupRenumber(from)
    }
    return true
}

// `unlink-window [-k] [-t window]`: out of the session; `-k` also when it is the only one that has it, which ends the window.
@(private)
CmdUnlinkWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("kt:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    window: ^Window = TargetWindow(c, &a) or_return
    s: ^Session = c.session
    if !a.present['k'] && !SessionIsLinked(s, window) {
        c.message = "window only linked to one session"
        return false
    }
    if !SessionKillWindow(s, window, false) {
        SessionEmptied(c, s)
        return true
    }
    c.window = s.current
    return true
}

// `swap-window [-d] [-s source] [-t target]`
@(private)
CmdSwapWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("ds:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    from, first := SourceWindow(c, SourcePane(c, &a)) or_return
    to, second := SourceWindow(c, a.value['t']) or_return
    if from != to && from.group != nil && from.group == to.group {
        c.message = "can't move window, sessions are grouped"
        return false
    }
    if first == second {
        return true
    }
    // the numbers stay where they are and the windows change places, so what is current or last by number now shows the other window
    Exchange :: proc(s: ^Session, a: ^Window, b: ^Window) {
        if s.current == a {
            s.current = b
        } else if s.current == b {
            s.current = a
        }
        for &w in s.last[:s.last_count] {
            if w == a {
                w = b
            } else if w == b {
                w = a
            }
        }
    }
    if from != to && (WindowNumber(from, second) >= 0 || WindowNumber(to, first) >= 0) {
        c.message = "window already linked to the session"
        return false
    }
    Place :: proc(s: ^Session, w: ^Window) -> int {
        for i in 0 ..< s.count {
            if s.windows[i] == w {
                return i
            }
        }
        return 0
    }
    at, other: int = Place(from, first), Place(to, second)
    from.windows[at], to.windows[other] = second, first
    Exchange(from, first, second)
    if from != to {
        Exchange(to, second, first)
        if second.options.parent == &to.options {
            WindowAdopt(second, from)
        }
        if first.options.parent == &from.options {
            WindowAdopt(first, to)
        }
    }
    if a.present['d'] {
        SessionSetCurrent(to, first)                     // the one that is at the target's number now
        if from != to {
            SessionSetCurrent(from, second)
        }
    }
    GroupSync(from)
    if from != to {
        GroupSync(to)
    }
    return true
}

// ---- panes between windows -----------------------------------------------------------------------------------------------------------------------------

// `break-pane [-abdP] [-F format] [-n name] [-s pane] [-t window]`: the pane gets a window of its own.
@(private)
CmdBreakPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("abdPF:n:s:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.session == nil {
        c.message = "no session"
        return false
    }
    source: PaneAt = FindPane(c, a.value['s']) or_return
    from: ^Window = source.window
    to, number, target := TargetNumber(c, a.value['t']) or_return
    if !a.present['t'] {
        number = -1
    }
    if a.present['a'] || a.present['b'] {
        number = SessionShuffleUp(to, target if target != nil else to.current, a.present['b'])
        if number < 0 {
            c.message = "no free window number"
            return false
        }
    }
    pane: ^Pane = from.panes[source.index]
    WindowUnzoom(from)
    window: ^Window = from
    if from.count == 1 {
        MoveWindow(c, source.session, from, to, number, false, !a.present['d']) or_return
    } else {
        if to.count >= SESSION_WINDOWS_MAX {
            c.message = "too many windows"
            return false
        }
        if number >= 0 && SessionFind(to, number) != nil {
            c.message = fmt.tprintf("index in use: %d", number)
            return false
        }
        if number < 0 {
            number = NextFreeIndex(to, OptionNumber(&to.options, "base-index"))
        }
        // the size of the tree: larger than the window was asked to be when its panes do not fit in that (tmux gives the window that size)
        root: LayoutCell = from.layout.cells[from.layout.root]
        columns, rows: int = root.sx, root.sy
        WindowDetachPane(from, source.index)
        window = new(Window, to.allocator)
        window^ = {history_lines = from.history_lines, allocator = to.allocator, ids = from.ids, points = from.points, id = to.server.next_window_id}
        to.server.next_window_id += 1
        window.panes[0], window.count = pane, 1
        LayoutInit(&window.layout, window.layout_cells[:], columns, rows, pane.id)
        OptionsInit(&window.options, &to.options, to.allocator)
        SessionLink(to, window, number)
        if !a.present['d'] || to.current == nil {
            SessionSetCurrent(to, window)
        }
        GroupSync(to)
    }
    if a.present['n'] {
        WindowRename(window, a.value['n'])
    }
    if a.present['P'] {
        c.message = FormatExpand({to, window, -1}, a.value['F'] if a.present['F'] else "#{session_name}:#{window_index}.#{pane_index}")
    }
    return true
}

// `join-pane [-bdfhv] [-l size] [-s source] [-t target]` (`move-pane` is the same): the source pane leaves its window for a split of the target's.
@(private)
CmdJoinPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bdfhvl:s:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    source, target: PaneAt
    source = FindPane(c, SourcePane(c, &a)) or_return
    target = FindPane(c, a.value['t']) or_return
    from, to: ^Window = source.window, target.window
    pane, beside: ^Pane = from.panes[source.index], to.panes[target.index]
    WindowUnzoom(to)
    WindowUnzoom(from)
    if pane == beside {
        c.message = "source and target panes must be different"
        return false
    }
    if from != to && to.count >= WINDOW_PANES_MAX {
        c.message = "no space for a new pane"
        return false
    }
    kind: LayoutKind = .LEFT_RIGHT if a.present['h'] else .TOP_BOTTOM
    size: int = -1
    if a.present['l'] {
        full: bool = a.present['f']
        r := WindowRect(to, beside)
        of: int = (to.layout.sx if full else r.width) if kind == .LEFT_RIGHT else (to.layout.sy if full else r.height)
        size, ok = ParseSize(a.value['l'], of)
        if !ok {
            c.message = fmt.tprintf("size %s: not a size", a.value['l'])
            return false
        }
    }
    // the split first, with a number no pane has: the source may be in the same window and give its space back after
    JOINING :: -2
    if !LayoutSplit(&to.layout, beside.id, kind, JOINING, size, a.present['b'], a.present['f']) {
        c.message = "no space for a new pane"
        return false
    }
    alone: bool = from.count == 1
    if alone {
        from.count, from.panes[0] = 0, nil
    } else {
        WindowDetachPane(from, source.index)
    }
    to.layout.cells[LayoutFind(&to.layout, JOINING)].pane = pane.id
    active: int = to.panes[to.active].id
    // next to the target in the list, also with `-f` (3.6; the newer source puts that one at an end, as `split-window` does)
    at: int = WindowIndexOfId(to, beside.id) + (0 if a.present['b'] else 1)
    copy(to.panes[at + 1:to.count + 1], to.panes[at:to.count])
    to.panes[at] = pane
    to.count += 1
    to.active = WindowIndexOfId(to, active)
    WindowFit(to)
    if !a.present['d'] {
        WindowSetActive(to, at)
        if target.session != nil {
            SessionSetCurrent(target.session, to)
        }
    }
    if alone && source.session != nil {
        WindowKill(c, from)
    }
    return true
}

// Layouts tmux 3.6 printed for main-vertical and main-horizontal with `other-pane-width` and `other-pane-height`.
@(test)
OtherPaneTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 10, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "split-window -h; split-window -h"), c.message)
    Layout :: proc(t: ^testing.T, c: ^CommandContext, setup: string, want: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, setup), c.message, loc = loc)
        testing.expect_value(t, FormatExpand({c.session, c.session.current, -1}, "#{window_layout}"), want, loc = loc)
    }
    Layout(t, &c, "set -w main-pane-width 50; set -w other-pane-width 20; select-layout main-vertical", "47d7,80x24,0,0{59x24,0,0,0,20x24,60,0[20x12,60,0,1,20x11,60,13,2]}")
    Layout(t, &c, "set -w other-pane-width 40; select-layout main-vertical", "1b5c,80x24,0,0{50x24,0,0,0,29x24,51,0[29x12,51,0,1,29x11,51,13,2]}")
    Layout(t, &c, "set -w main-pane-width 30; set -w other-pane-width 25%; select-layout main-vertical", "6039,80x24,0,0{60x24,0,0,0,19x24,61,0[19x12,61,0,1,19x11,61,13,2]}")
    Layout(t, &c, "set -w other-pane-width 90%; select-layout main-vertical", "91a1,80x24,0,0{30x24,0,0,0,49x24,31,0[49x12,31,0,1,49x11,31,13,2]}")
    Layout(t, &c, "set -w main-pane-height 10; set -w other-pane-height 5; select-layout main-horizontal", "040b,80x24,0,0[80x18,0,0,0,80x5,0,19{40x5,0,19,1,39x5,41,19,2}]")
}

@(test)
ArrangeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 10, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    Shows :: proc(c: ^CommandContext, template: string) -> string {
        return FormatExpand({c.session, c.session.current, -1}, template)
    }
    // the list's order (`#{P:}` goes by number, as tmux does)
    Order :: proc(c: ^CommandContext) -> string {
        w: ^Window = c.session.current
        out: string
        for i in 0 ..< w.count {
            out = fmt.tprintf("%s%%%d%s ", out, w.panes[i].id, "*" if i == w.active else "")
        }
        return out
    }
    WINDOWS :: "#{W:#{window_index}:#{window_panes} ,#{window_index}:#{window_panes}* }"
    run :: proc(t: ^testing.T, c: ^CommandContext, line: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, line), c.message, loc = loc)
    }

    run(t, &c, "split-window -h; split-window -v")
    testing.expect_value(t, Order(&c), "%0 %1 %2* ")
    run(t, &c, "select-layout even-horizontal")
    testing.expect_value(t, Shows(&c, "#{pane_height}"), "24")
    run(t, &c, "swap-pane -U")
    testing.expect_value(t, Order(&c), "%0 %2* %1 ")
    run(t, &c, "rotate-window")
    testing.expect_value(t, Order(&c), "%2 %1* %0 ")
    run(t, &c, "last-pane")
    testing.expect_value(t, Order(&c), "%2* %1 %0 ")

    // a pane to a window of its own, back, and the windows about
    run(t, &c, "break-pane")
    testing.expect_value(t, Shows(&c, WINDOWS), "0:2 1:1* ")
    run(t, &c, "swap-window -t 0")
    testing.expect_value(t, Shows(&c, WINDOWS), "0:1 1:2* ")
    run(t, &c, "move-window -t 5")
    testing.expect_value(t, Shows(&c, WINDOWS), "0:1 5:2* ")
    run(t, &c, "move-window -r")
    testing.expect_value(t, Shows(&c, WINDOWS), "0:1 1:2* ")
    testing.expect(t, !CommandRunText(&c, "move-window -t 0"))
    testing.expect_value(t, c.message, "index in use: 0")
    run(t, &c, "join-pane -h -s :0")
    testing.expect_value(t, Shows(&c, WINDOWS), "1:3* ")
    testing.expect_value(t, Shows(&c, "#{window_panes}"), "3")
    testing.expect(t, !CommandRunText(&c, "join-pane"))
    testing.expect_value(t, c.message, "source and target panes must be different")
}

// `link-window` and `unlink-window`: one window in two sessions, with a number in each.
@(test)
LinkWindowTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    defer ServerDestroy(&sv)
    sv.command, sv.history_lines = command, 10
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings}
    Run :: proc(t: ^testing.T, c: ^CommandContext, text: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, text), c.message, loc = loc)
    }
    Fails :: proc(t: ^testing.T, c: ^CommandContext, text: string, reason: string, loc := #caller_location) {
        testing.expect(t, !CommandRunText(c, text), text, loc = loc)
        testing.expect_value(t, c.message, reason, loc = loc)
    }
    // "0:one 1:two"
    Listed :: proc(t: ^testing.T, s: ^Session, want: string, loc := #caller_location) {
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        for w, i in s.windows[:s.count] {
            fmt.sbprintf(&out, "%s%d:%s", " " if i > 0 else "", s.numbers[i], w.name)
        }
        testing.expect_value(t, strings.to_string(out), want, loc = loc)
    }
    Run(t, &c, "new-session -d -s a -n one; new-session -d -s b -n two")
    a, b: ^Session = sv.sessions[0], sv.sessions[1]
    c.session, c.window = a, a.current
    one: ^Window = a.current

    Run(t, &c, "link-window -d -s a:0 -t b:5")
    Listed(t, a, "0:one")
    Listed(t, b, "0:two 5:one")
    testing.expect_value(t, one.links, 2)
    testing.expect_value(t, FormatExpand({b, one, -1}, "#{window_index} #{window_linked}"), "5 1")
    // a pane number of the shared window means the caller's session, not the other one that has it
    Run(t, &c, fmt.tprintf("display-message -p -t %%%d '#{{session_name}}:#{{window_index}}'", one.panes[0].id))
    testing.expect_value(t, c.message, "a:0")
    Fails(t, &c, "link-window -s a:0 -t b:7", "window already linked to the session")
    Fails(t, &c, "link-window -s b:0 -t a:0", "index in use: 0")
    Fails(t, &c, "move-window -s a:0 -t b:", "window already linked to the session")
    Fails(t, &c, "unlink-window -t b:0", "window only linked to one session")

    // the session that gave it its options goes: the other one does
    Run(t, &c, "unlink-window -t a:0")
    testing.expect_value(t, sv.count, 1)                 // `a` had nothing else
    testing.expect_value(t, one.links, 1)
    testing.expect(t, one.options.parent == &b.options)

    Run(t, &c, "new-session -d -s a -n three")
    a = sv.sessions[0]
    c.session, c.window = a, a.current
    Run(t, &c, "link-window -d -s b:5 -t a:2")
    Listed(t, a, "0:three 2:one")

    // a swap between sessions moves the link with the window
    Run(t, &c, "new-window -d -t b:6 -n four")
    Run(t, &c, "swap-window -d -s a:0 -t b:6")
    Listed(t, a, "0:four 2:one")
    Listed(t, b, "0:two 5:one 6:three")
    Fails(t, &c, "swap-window -s a:2 -t b:0", "window already linked to the session")

    // `kill-window` takes it out of both
    Run(t, &c, "kill-window -t a:2")
    Listed(t, a, "0:four")
    Listed(t, b, "0:two 6:three")

    // a session that ends leaves what another one has
    Run(t, &c, "link-window -d -s a:0 -t b:1; kill-session -t a")
    testing.expect_value(t, sv.count, 1)
    Listed(t, b, "0:two 1:four 6:three")
}

// A window asked to be smaller than its panes need is as big as they need, and so is the window `break-pane` makes from it (tmux).
@(test)
BreakSmallWindowTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 50, 20, command, 10, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "split-window -v; split-window -v; split-window -v; resize-window -x 50 -y 3; break-pane"), c.message)
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{window_width}x#{window_height}"), "50x7")
}
