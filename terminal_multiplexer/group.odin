package mux

import "core:slice"
import "core:strings"
import "core:testing"

// Session groups (tmux's `session_group`, `new-session -t`): the sessions of a group have the same windows with the same numbers, and each has its own current
// window and stack of the ones before. There is no shared list: a change to the list of one is copied to the others (`GroupSync`), where tmux calls
// `session_group_synchronize_from`.
SessionGroup :: struct {
    name: string,                                        // owned by the group; it stays when its sessions are renamed
    members: [SERVER_SESSIONS_MAX]^Session,              // in the order they joined
    count: int,                                          // 0: the place is free
}

GroupFind :: proc(sv: ^Server, name: string) -> ^SessionGroup {
    for &group in sv.groups {
        if group.count > 0 && group.name == name {
            return &group
        }
    }
    return nil
}

// The group of this name, else an empty one with it (a group without sessions is gone, so add one right away). There are as many places as sessions.
GroupNew :: proc(sv: ^Server, name: string) -> ^SessionGroup {
    if found := GroupFind(sv, name); found != nil {
        return found
    }
    for &group in sv.groups {
        if group.count == 0 {
            group.name = strings.clone(name, sv.allocator)
            return &group
        }
    }
    return nil
}

GroupAdd :: proc(group: ^SessionGroup, s: ^Session) {
    if group == nil || s.group != nil {
        return
    }
    group.members[group.count] = s
    group.count += 1
    s.group = group
}

// Takes the session out of its group (it is ending). The last one takes the group with it.
GroupLeave :: proc(s: ^Session) {
    group: ^SessionGroup = s.group
    if group == nil {
        return
    }
    s.group = nil
    for i in 0 ..< group.count {
        if group.members[i] == s {
            copy(group.members[i:group.count - 1], group.members[i + 1:group.count])
            group.count -= 1
            group.members[group.count] = nil
            break
        }
    }
    if group.count == 0 {
        delete(group.name, s.server.allocator)
        group.name = ""
    }
}

// The session and the rest of its group, as they are now (to end them one by one).
GroupMembers :: proc(s: ^Session) -> (members: [SERVER_SESSIONS_MAX]^Session, count: int) {
    if s.group == nil {
        members[0] = s
        return members, 1
    }
    return s.group.members, s.group.count
}

// The window is in a session that is not of this one's group (tmux's `session_is_linked`; the session has the window).
SessionIsLinked :: proc(s: ^Session, window: ^Window) -> bool {
    return window.links > (s.group.count if s.group != nil else 1)
}

// Copies the window list of `from` to the rest of its group. A list that became empty is not copied: the group ends with that session. `moved`: the number a
// window just left for another one in `from` (-1: none). tmux links it at the new number before it unlinks the old one, so the others see both lists.
GroupSync :: proc(from: ^Session, moved: int = -1) {
    group: ^SessionGroup = from.group
    if group == nil || from.count == 0 {
        return
    }
    for s in group.members[:group.count] {
        if s != from {
            GroupCopy(s, from, moved)
        }
    }
}

// What a session knows of its windows, by number only: tmux's winlinks, current one and stack of last ones.
@(private)
GroupView :: struct {
    numbers: [SESSION_WINDOWS_MAX + 1]int,               // in rising order
    count: int,
    current: int,
    last: [SESSION_WINDOWS_MAX]int,
    last_count: int,
}

// The list of the group changed to `numbers`: a current window whose number is gone gives way to the last one, else to the one before it (wrapping).
@(private)
GroupViewStep :: proc(view: ^GroupView, numbers: []int) {
    if !slice.contains(numbers, view.current) {
        if view.last_count > 0 {
            view.current = view.last[0]
        } else if view.count > 0 {
            before: int = view.numbers[view.count - 1]
            for number in view.numbers[:view.count] {
                if number < view.current {
                    before = number
                }
            }
            view.current = before
        }
    }
    kept: int
    for number in view.last[:view.last_count] {
        if number != view.current && slice.contains(numbers, number) {
            view.last[kept] = number
            kept += 1
        }
    }
    view.last_count = kept
    view.count = copy(view.numbers[:], numbers)
}

// Gives `s` the windows of `target` (tmux's `session_group_synchronize1`). Current and last windows are kept by their numbers, not by which window had them.
// A window that no session has after this ends.
@(private)
GroupCopy :: proc(s: ^Session, target: ^Session, moved: int) {
    view: GroupView = {count = s.count, current = WindowNumber(s, s.current), last_count = s.last_count}
    copy(view.numbers[:], s.numbers[:s.count])
    for window, i in s.last[:s.last_count] {
        view.last[i] = WindowNumber(s, window)
    }
    if moved >= 0 {
        both: [SESSION_WINDOWS_MAX + 1]int
        count: int = copy(both[:], target.numbers[:target.count])
        both[count] = moved
        slice.sort(both[:count + 1])
        GroupViewStep(&view, both[:count + 1])
    }
    GroupViewStep(&view, target.numbers[:target.count])

    old: [SESSION_WINDOWS_MAX]^Window = s.windows
    old_count: int = s.count
    for window in old[:old_count] {
        window.links -= 1
    }
    s.windows, s.numbers, s.count = target.windows, target.numbers, target.count
    for window in s.windows[:s.count] {
        window.links += 1
    }
    s.current = SessionFind(s, view.current)
    // its only number is gone (a `move-window -r` elsewhere renumbered without the group): tmux leaves such a session without a current window
    if s.current == nil {
        s.current = target.current
    }
    s.last_count = 0
    for number in view.last[:view.last_count] {
        if window := SessionFind(s, number); window != s.current {
            s.last[s.last_count] = window
            s.last_count += 1
        }
    }
    for window in old[:old_count] {
        if WindowNumber(s, window) >= 0 {
            continue
        }
        if window.links == 0 {
            OptionsDestroy(&window.options)
            WindowDestroy(window)
            free(window, s.allocator)
        } else if window.options.parent == &s.options {
            WindowAdopt(window, WindowHolder(s.server, window))
        }
    }
}

// What a session that joins a group starts with (tmux's `new-session -t`): the windows of `source`, the lowest numbered one current. tmux makes it a window of
// its own first, at `base-index`, and replaces that: when the group has a window of that number, it is the one before.
@(private)
GroupJoin :: proc(s: ^Session, source: ^Session) {
    s.windows, s.numbers, s.count = source.windows, source.numbers, source.count
    for window in s.windows[:s.count] {
        window.links += 1
    }
    s.current, s.last_count = nil, 0
    if first := SessionFind(s, OptionNumber(&s.options, "base-index")); first != nil {
        SessionSetCurrent(s, first)
    }
    SessionSetCurrent(s, s.windows[0])
}

// `renumber-windows` of `s`: its whole group is numbered again, each session keeping its current window (tmux's `server_renumber_session`).
GroupRenumber :: proc(s: ^Session) {
    if OptionNumber(&s.options, "renumber-windows") == 0 {
        return
    }
    if s.group == nil {
        SessionRenumber(s)
        return
    }
    for member in s.group.members[:s.group.count] {
        SessionRenumber(member)
    }
}

@(test)
SessionGroupTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    c: CommandContext = {session = &s, home = &s, window = s.current}
    Run :: proc(t: ^testing.T, c: ^CommandContext, text: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, text), c.message, loc = loc)
    }
    Shown :: proc(c: ^CommandContext, target: string) -> string {
        CommandRunText(c, strings.concatenate({"display-message -p -t ", target, ": '#{session_group}|#{session_group_list}|#{window_index}|#{session_windows}|#{window_linked}'"}, context.temp_allocator))
        return c.message
    }
    Numbers :: proc(c: ^CommandContext, target: string) -> string {
        CommandRunText(c, strings.concatenate({"list-windows -t ", target, " -F '#{window_index}#{?window_active,*,}#{?window_last_flag,-,}'"}, context.temp_allocator))
        out, _ := strings.replace_all(c.message, "\n", " ", context.temp_allocator)
        return out
    }

    Run(t, &c, "new-window -d")
    Run(t, &c, "new-session -d -t 0")
    other: ^Session = ServerFindName(s.server, "0-1")
    testing.expect(t, other != nil)
    testing.expect_value(t, Shown(&c, "0-1"), "0|0,0-1|0|2|1")   // `window_linked` counts the group, `unlink-window` does not (both as tmux)
    testing.expect_value(t, s.current.links, 2)

    // each session has its own current window; a new one reaches both
    Run(t, &c, "select-window -t 0-1:1")
    Run(t, &c, "new-window -t 0:5")
    testing.expect_value(t, Numbers(&c, "0"), "0- 1 5*")
    testing.expect_value(t, Numbers(&c, "0-1"), "0- 1* 5")

    // the current window of the other goes: it takes the one it had before
    Run(t, &c, "kill-window -t 0:1")
    testing.expect_value(t, Numbers(&c, "0"), "0- 5*")
    testing.expect_value(t, Numbers(&c, "0-1"), "0* 5")

    // by number, not by window: after a swap the other one shows what is at its number now
    before: ^Window = other.current
    Run(t, &c, "swap-window -d -s 0:0 -t 0:5")
    testing.expect_value(t, WindowNumber(other, other.current), 0)
    testing.expect(t, other.current != before)

    testing.expect(t, !CommandRunText(&c, "link-window -s 0:0 -t 0-1:8"))
    testing.expect_value(t, c.message, "sessions are grouped")
    testing.expect(t, !CommandRunText(&c, "swap-window -s 0:0 -t 0-1:5"))
    testing.expect_value(t, c.message, "can't move window, sessions are grouped")
    testing.expect(t, !CommandRunText(&c, "unlink-window -t 0:5"))
    testing.expect_value(t, c.message, "window only linked to one session")

    // a window of the group linked into a third session is linked, and unlinking takes it from the whole group
    Run(t, &c, "new-session -d -s apart")
    Run(t, &c, "link-window -d -s 0:5 -t apart:7")
    testing.expect_value(t, Shown(&c, "apart"), "||0|2|0")
    testing.expect_value(t, SessionFind(other, 5).links, 3)
    Run(t, &c, "unlink-window -t 0-1:5")
    testing.expect_value(t, Numbers(&c, "0"), "0*")
    testing.expect_value(t, SessionFind(ServerFindName(s.server, "apart"), 7).links, 1)

    // a group by name, and by a member of it; the sessions are named after the group
    Run(t, &c, "new-session -d -t work")
    Run(t, &c, "new-session -d -t work")
    Run(t, &c, "new-session -d -s third -t 0-1")
    testing.expect(t, GroupFind(s.server, "work") != nil && GroupFind(s.server, "work").count == 2)
    testing.expect_value(t, ServerFindName(s.server, "third").group.count, 3)
    testing.expect(t, !CommandRunText(&c, "new-session -d -n x -t 0"))
    testing.expect_value(t, c.message, "command or window name given with target")

    // killing one leaves the others; the last window going ends the whole group
    Run(t, &c, "kill-session -t third")
    testing.expect_value(t, other.group.count, 2)
    Run(t, &c, "kill-window -t 0-1:0")
    testing.expect(t, ServerFindName(s.server, "0-1") == nil)
    testing.expect(t, GroupFind(s.server, "0") == nil)
    testing.expect_value(t, GroupFind(s.server, "work").count, 2)

    // `move-window -r` numbers one session alone; when the other's only number is gone with the next change, it still gets a current window
    one: ^Session = GroupFind(s.server, "work").members[0]
    two: ^Session = GroupFind(s.server, "work").members[1]
    c.session, c.home, c.window = one, one, one.current      // the session the test began in is gone with its group
    Run(t, &c, strings.concatenate({"move-window -s ", one.name, ":0 -t ", one.name, ":2"}, context.temp_allocator))
    Run(t, &c, strings.concatenate({"move-window -r -t ", one.name, ":"}, context.temp_allocator))
    testing.expect_value(t, WindowNumber(two, two.current), 2)
    Run(t, &c, strings.concatenate({"new-window -d -t ", one.name, ":"}, context.temp_allocator))
    testing.expect(t, two.current == one.current)
}
