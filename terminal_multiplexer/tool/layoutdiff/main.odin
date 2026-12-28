package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import mux "../.."
import pcap "../../../process_capture"

// Compares the layout tree with a real tmux: random sequences of split-window (-h -v -b -f -l), kill-pane, resize-pane, resize-window, select-layout
// (presets and layout strings) are done in a tmux server (in WSL on Windows, distribution `Ubuntu` or ODIN_WSL_DISTRO) and on the `mux` layout, and
// after every step the layout string (`#{window_layout}`) and the pane list order of tmux are compared with ours. A difference prints the commands, so
// a case can be turned into a test. The reference is tmux 3.6, the released one.
//   odin run tool/layoutdiff -- [cases (default 50)] [seed (default 1)] [steps per case (default 14)] [commands|layout] [top|bottom]
// The last argument sets `pane-border-status` on both sides.
// With `commands` the split-window, kill-pane and resize-pane steps go through the command language (`mux.CommandRunText`, the very text tmux gets) on a
// `mux.Window` of real programs in pseudo terminals, so the argument parser, the targets and the commands are compared too (use fewer cases: panes are processes).

PANES_MAX :: 12

// the layout of the window and its pane list, two lines (a string with braces is not a format for `fmt`)
QUERY :: "( $T display -p -t s: '#{window_layout}'; $T list-panes -t s: -F '#{pane_id}' | tr '\\n' ' '; echo )"

// in `commands` mode the active pane is compared too: its id is followed by a * in the pane list
QUERY_ACTIVE :: `( $T display -p -t s: '#{window_layout}'; $T list-panes -t s: -F '#{pane_id}#{?pane_active,*,}' | tr '\n' ' '; echo; $T list-windows -t s: -F '#{window_index}#{?window_active,*,}#{?window_last_flag,-,}' | tr '\n' ' '; printf '|'; while IFS= read -r f; do printf '%s|' "$($T display -p -t s: "$f")"; done < formats.txt; $T list-sessions -F '#{session_name} #{session_id}' | while read n i; do printf '%s%s{' "$n" "$i"; $T list-windows -t "$n:" -F '#{window_index}#{?window_active,*,}#{?window_last_flag,-,}#{window_panes}.#{window_id}' < /dev/null | tr '\n' ' '; printf '}'; done; echo )`

Model :: struct {
    layout: mux.Layout,
    cells: [96]mux.LayoutCell,
    order: [dynamic]int,                                 // the pane list of the window, in tmux's order
    next_id: int,
    history: [dynamic]string,                            // every layout string so far (for select-layout with a string)
    window: ^mux.Window,                                 // `commands` mode: the current window of the session (its layout is the model)
    session: ^mux.Session,
    bindings: mux.Bindings,
}

Step :: struct {
    command: string,                                     // the tmux command
    layout: string,                                      // what our tree says after it
    order: string,                                       // and our pane list, "%0 %3 %1 "
    windows: string,                                     // `commands` mode: the window numbers, "0 1*- 4 " (* current, - last)
}

main :: proc() {
    count: int = 50
    seed: u64 = 1
    steps: int = 14
    use_commands: bool
    if len(os.args) > 1 {
        count, _ = strconv.parse_int(os.args[1])
    }
    if len(os.args) > 2 {
        seed = u64(strconv.parse_u64(os.args[2]) or_else 1)
    }
    if len(os.args) > 3 {
        steps, _ = strconv.parse_int(os.args[3])
    }
    use_commands = len(os.args) > 4 && os.args[4] == "commands"
    border_status: string = os.args[5] if len(os.args) > 5 else "off"
    temp, _ := os.temp_dir(context.allocator)
    folder: string = fmt.aprintf("%s/mux_layoutdiff", temp)
    os.make_directory_all(folder)

    state: rand.Default_Random_State = rand.create(seed)
    generator: rand.Generator = rand.default_random_generator(&state)
    context.random_generator = generator

    script: strings.Builder = strings.builder_make()
    fmt.sbprintf(&script, "cd '%s'\nT='tmux -L muxdiff -f tmux.conf'\n$T kill-server 2>/dev/null\n", ShellPath(folder))
    fmt.sbprintf(&script, "printf 'set -g status off\\nset -g default-command cat\\n' > tmux.conf\n")
    formats: [len(FORMATS)]string = FORMATS
    _ = os.write_entire_file(fmt.tprintf("%s/formats.txt", folder), transmute([]byte)strings.concatenate({strings.join(formats[:], "\n", context.temp_allocator), "\n"}, context.temp_allocator))
    cases: [dynamic][dynamic]Step
    sizes: [dynamic][2]int
    for index in 0 ..< count {
        model: ^Model = new(Model)
        sx: int = 10 + int(rand.int31_max(110))
        sy: int = 6 + int(rand.int31_max(40))
        append(&model.order, 0)
        model.next_id = 1
        if use_commands {
            model.session = new(mux.Session)
            program: []string = {"cmd", "/k"} when ODIN_OS == .Windows else {"/bin/sh"}
            if !mux.SessionInit(model.session, sx, sy, program, 10, context.allocator) {
                fmt.eprintln("cannot start a program for a pane")
                os.exit(2)
            }
            mux.ServerRename(model.session.server, model.session, "s")
            model.window = model.session.current
            option: mux.CommandContext = {session = model.session, window = model.window, bindings = &model.bindings}
            mux.CommandRunText(&option, fmt.tprintf("set -g pane-border-status %s", border_status))
            append(&model.history, strings.clone(mux.LayoutDump(&model.window.layout)))
        } else {
            mux.LayoutInit(&model.layout, model.cells[:], sx, sy, 0)
            model.layout.status = 1 if border_status == "top" else 2 if border_status == "bottom" else 0
            append(&model.history, strings.clone(mux.LayoutDump(&model.layout)))
        }
        case_steps: [dynamic]Step
        fmt.sbprintf(&script, "$T new-session -d -x %d -y %d -s s cat\n$T set -g pane-border-status %s\n", sx, sy, border_status)
        fmt.sbprintf(&script, "%s > case%d.out\n", QUERY_ACTIVE if use_commands else QUERY, index)
        append(&sizes, [2]int{sx, sy})
        for _ in 0 ..< steps {
            step: Step = RandomStep(model)
            append(&case_steps, step)
            fmt.sbprintf(&script, "$T %s 2>/dev/null\n", step.command)
            fmt.sbprintf(&script, "%s >> case%d.out\n", QUERY_ACTIVE if use_commands else QUERY, index)
        }
        fmt.sbprintf(&script, "$T kill-server\nsleep 0.15\n")   // the next server must not find the dying one
        append(&cases, case_steps)
        if model.session != nil {
            mux.SessionDestroy(model.session)
            free(model.session)
        }
        free(model)
    }
    script_path: string = fmt.tprintf("%s/run.sh", folder)
    _ = os.write_entire_file(script_path, transmute([]byte)strings.to_string(script))
    command: []string = {"bash", script_path}
    when ODIN_OS == .Windows {
        distro: string = os.get_env("ODIN_WSL_DISTRO", context.allocator)
        command = {"wsl", "-d", distro if distro != "" else "Ubuntu", "--", "bash", ShellPath(script_path)}
    }
    _, _, _, run_error := pcap.Exec({command = command}, context.allocator)
    if run_error != nil {
        fmt.eprintln("cannot run tmux:", run_error)
        os.exit(2)
    }

    different: int
    for steps_of_case, index in cases {
        data, read_error := os.read_entire_file(fmt.tprintf("%s/case%d.out", folder, index), context.temp_allocator)
        if read_error != nil {
            fmt.printfln("case%d: no output from tmux", index)
            different += 1
            continue
        }
        lines: []string = strings.split(strings.trim_right(string(data), "\n"), "\n", context.temp_allocator)
        // line 0 is the start, then two lines per step
        mismatch: bool
        for step, number in steps_of_case {
            per: int = 3 if use_commands else 2             // lines a query writes
            at: int = per + number * per
            if at + per - 1 >= len(lines) {
                mismatch = true
                fmt.printfln("case%d (seed %d, window %dx%d): the output ends at step %d", index, seed, sizes[index].x, sizes[index].y, number + 1)
                for earlier in steps_of_case[:number + 1] {
                    fmt.printfln("    tmux %s", earlier.command)
                }
                break
            }
            got_layout, got_order: string = strings.trim_right(lines[at], "\r"), strings.trim_right(lines[at + 1], "\r")
            got_windows: string = strings.trim_right(lines[at + 2], "\r") if use_commands else ""
            if got_layout != step.layout || got_order != step.order || got_windows != step.windows {
                mismatch = true
                fmt.printfln("case%d (seed %d): window %dx%d, step %d differs", index, seed, sizes[index].x, sizes[index].y, number + 1)
                for earlier in steps_of_case[:number + 1] {
                    fmt.printfln("    tmux %s", earlier.command)
                }
                if number > 0 {
                    fmt.printfln("  before: %s   [%s]", steps_of_case[number - 1].layout, steps_of_case[number - 1].order)
                }
                fmt.printfln("  ours: %s   [%s]", step.layout, step.order)
                fmt.printfln("  tmux: %s   [%s]", got_layout, got_order)
                if use_commands {
                    fmt.printfln("  windows ours [%s] tmux [%s]", step.windows, got_windows)
                }
                break
            }
        }
        if mismatch {
            different += 1
        }
        if different >= 10 {
            break
        }
    }
    fmt.printfln("%d cases, %d different", len(cases), different)
    os.exit(1 if different > 0 else 0)
}

// A random command, done on our model; returns it as tmux text with what our model looks like after it.
RandomStep :: proc(m: ^Model) -> Step {
    if m.session != nil {
        m.window = m.session.current
    }
    lay: ^mux.Layout = &m.layout if m.window == nil else &m.window.layout
    direct: bool = m.window == nil                       // the model does the operation itself (else the command language does)
    if m.window != nil {
        m.window = m.session.current
        clear(&m.order)
        for i in 0 ..< m.window.count {
            append(&m.order, m.window.panes[i].id)
        }
    }
    pick: int = int(rand.int31_max(100))
    if m.window != nil && rand.int31_max(10) == 0 {
        return GroupStep(m)
    }
    if m.window != nil && rand.int31_max(8) == 0 {
        return LinkStep(m)
    }
    if m.window != nil && rand.int31_max(4) == 0 {
        return ArrangeStep(m)
    }
    if m.window != nil && pick >= 80 && pick < 94 {
        return SelectStep(m)
    }
    if m.window != nil && pick >= 74 && pick < 84 && rand.int31_max(2) == 0 {
        return WindowStep(m)
    }
    target: int = m.order[int(rand.int31_max(i32(len(m.order))))]
    command: string
    switch {
    case m.window != nil && rand.int31_max(100) < 8:
        command = fmt.tprintf("resize-pane -t %%%d -Z", target)
    case pick < 38 && len(m.order) < PANES_MAX:
        kind: mux.LayoutKind = .LEFT_RIGHT if rand.int31_max(2) == 0 else .TOP_BOTTOM
        before: bool = rand.int31_max(4) == 0
        full: bool = rand.int31_max(7) == 0
        size: int = -1
        builder: strings.Builder = strings.builder_make(context.temp_allocator)
        fmt.sbprintf(&builder, "split-window -t %%%d %s", target, "-h" if kind == .LEFT_RIGHT else "-v")
        if before {
            strings.write_string(&builder, " -b")
        }
        if full {
            strings.write_string(&builder, " -f")
        }
        if m.window != nil && rand.int31_max(5) == 0 {
            strings.write_string(&builder, " -d")       // the new pane does not become the active one
        }
        if rand.int31_max(5) < 2 {
            size = int(rand.int31_max(40))
            fmt.sbprintf(&builder, " -l %d", size)
        }
        command = strings.to_string(builder)
        if direct && mux.LayoutSplit(lay, target, kind, m.next_id, size, before, full) {
            at: int
            for pane, i in m.order {
                if pane == target {
                    at = i
                }
            }
            switch {
            case full:                                   // a pane over the whole window goes to the end of the pane list (or the start)
                inject_at(&m.order, 0 if before else len(m.order), m.next_id)
            case:
                inject_at(&m.order, at if before else at + 1, m.next_id)
            }
            m.next_id += 1
        }
    case pick < 48 && (len(m.order) > 1 || (m.session != nil && m.session.count > 1)):
        command = fmt.tprintf("kill-pane -t %%%d", target)
        if m.window != nil && rand.int31_max(8) == 0 {
            command = fmt.tprintf("kill-pane -a -t %%%d", target)       // the others go, in list order: which pane is active after it is tmux's rule
        }
        if direct && mux.LayoutClose(lay, target) {
            for pane, i in m.order {
                if pane == target {
                    ordered_remove(&m.order, i)
                    break
                }
            }
        }
    case pick < 68:
        flag: int = int(rand.int31_max(4))
        amount: int = 1 + int(rand.int31_max(10))
        names: [4]string = {"-L", "-R", "-U", "-D"}
        command = fmt.tprintf("resize-pane -t %%%d %s %d", target, names[flag], amount)
        switch flag if direct else -1 {
        case 0:
            mux.LayoutResizePane(lay, target, .LEFT_RIGHT, -amount, true)
        case 1:
            mux.LayoutResizePane(lay, target, .LEFT_RIGHT, amount, true)
        case 2:
            mux.LayoutResizePane(lay, target, .TOP_BOTTOM, -amount, true)
        case 3:
            mux.LayoutResizePane(lay, target, .TOP_BOTTOM, amount, true)
        }
    case pick < 74:
        amount: int = 1 + int(rand.int31_max(40))
        if rand.int31_max(2) == 0 {
            command = fmt.tprintf("resize-pane -t %%%d -x %d", target, amount)
            if direct {
                mux.LayoutResizePaneTo(lay, target, .LEFT_RIGHT, amount)
            }
        } else {
            amount = 1 + int(rand.int31_max(20))
            command = fmt.tprintf("resize-pane -t %%%d -y %d", target, amount)
            if direct {
                mux.LayoutResizePaneTo(lay, target, .TOP_BOTTOM, amount)
            }
        }
    case pick < 84:
        sx: int = 5 + int(rand.int31_max(120))
        sy: int = 3 + int(rand.int31_max(45))
        command = fmt.tprintf("resize-window -t s: -x %d -y %d", sx, sy)
        mux.LayoutResizeWindow(lay, sx, sy)
    case pick < 94:
        preset: mux.LayoutPreset = mux.LayoutPreset(int(rand.int31_max(i32(len(mux.LayoutPreset)))))
        command = fmt.tprintf("select-layout -t %%%d %s", target, mux.PRESET_NAMES[preset])
        mux.LayoutSelect(lay, preset, m.order[:])
    case:
        text: string = m.history[int(rand.int31_max(i32(len(m.history))))]
        command = fmt.tprintf("select-layout -t %%%d '%s'", target, text)
        if direct {
            mux.LayoutParse(lay, text, m.order[:])
        }
    }
    if m.window != nil {
        // (not with `-d`: tmux leaves the new pane, which is not shown, at the size of the window until the layout changes next)
        if strings.has_prefix(command, "split-window") && !strings.contains(command, " -d") && rand.int31_max(8) == 0 {
            command = fmt.tprintf("%s -Z", command)
        }
        switch {
        case strings.has_prefix(command, "split-window"), strings.has_prefix(command, "kill-pane"), strings.has_prefix(command, "resize-pane"), strings.has_prefix(command, "select-pane"), strings.has_prefix(command, "select-layout"):
            context_: mux.CommandContext = {session = m.session, window = m.window, bindings = &m.bindings}
            mux.CommandRunText(&context_, command)       // a command that fails here fails in tmux too (no room)
        case:
            mux.WindowFit(m.window)
        }
        m.window = m.session.current
        clear(&m.order)
        for i in 0 ..< m.window.count {
            append(&m.order, m.window.panes[i].id)
        }
    }
    if m.session != nil {
        lay = &m.session.current.layout
    }
    dump: string = strings.clone(mux.LayoutDump(lay))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for pane in m.order {
        fmt.sbprintf(&order, "%%%d%s ", pane, "*" if m.window != nil && m.window.panes[mux.WindowIndexOfId(m.window, pane)].id == m.window.panes[m.window.active].id else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order)), WindowsText(m)}
}

// A path as the shell of tmux sees it (WSL: C:/x is /mnt/c/x).
ShellPath :: proc(path: string) -> string {
    when ODIN_OS == .Windows {
        p, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
        if len(p) > 2 && p[1] == ':' {
            return fmt.tprintf("/mnt/%c%s", p[0] | 0x20, p[2:])
        }
        return p
    } else {
        return path
    }
}

// `commands` mode: select-pane, with a direction or without, from any pane (the target is not the active pane); done by the command language and
// recorded as the text tmux gets. The model state after it is the window's, so the caller reads it from there.
SelectStep :: proc(m: ^Model) -> Step {
    target: int = m.order[int(rand.int31_max(i32(len(m.order))))]
    names: [5]string = {"", "-L", "-R", "-U", "-D"}
    flag: string = names[int(rand.int31_max(5))]
    command: string = fmt.tprintf("select-pane -t %%%d %s%s", target, flag, " -Z" if rand.int31_max(3) == 0 else "")
    context_: mux.CommandContext = {session = m.session, window = m.window, bindings = &m.bindings}
    mux.CommandRunText(&context_, command)
    dump: string = strings.clone(mux.LayoutDump(&m.window.layout))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< m.window.count {
        fmt.sbprintf(&order, "%%%d%s ", m.window.panes[i].id, "*" if i == m.window.active else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order)), WindowsText(m)}
}

// Formats both sides expand for the current window and its active pane (window names are left out: tmux names a window after its program, `cat` here).
FORMATS :: [?]string{
    "#{window_index}:#{window_flags}:#{window_active}:#{window_last_flag}:#{window_start_flag}:#{window_end_flag}:#{window_linked}:#{session_grouped}:#{session_group}:#{session_group_size}:#{session_group_list}",
    "#{window_width}x#{window_height}:#{window_panes}:#{window_id}:#{session_windows}:#{window_layout}:#{session_name}",
    "#{pane_id}:#{pane_index}:#{pane_width}x#{pane_height}@#{pane_left},#{pane_top}:#{pane_right},#{pane_bottom}:#{pane_at_left}#{pane_at_top}#{pane_at_right}#{pane_at_bottom}:#{pane_active}",
    "#{W:#{window_index}#{?window_active,*,}#{?window_last_flag,-,} ,[#{window_index}] }",
    "#{P:#{pane_id}:#{pane_index}:#{pane_width}x#{pane_height},[#{pane_id}] }",
    "#{?#{==:#{window_panes},1},one,many}#{e|+:#{window_index},#{pane_index}}#{=2:pane_id}#{p8:pane_id}|#{base-index}|#{s/%/P/:pane_id}#{?window_zoomed_flag,Z,}#{!=:#{pane_active},1}",
    "#{window_visible_layout}:#{window_zoomed_flag}",
}

// The window numbers of the session as tmux's list-windows prints them: * for the current window, - for the last one.
WindowsText :: proc(m: ^Model) -> string {
    if m.session == nil {
        return ""
    }
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< m.session.count {
        window: ^mux.Window = m.session.windows[i]
        last: bool = m.session.last_count > 0 && m.session.last[0] == window
        fmt.sbprintf(&builder, "%d%s%s ", m.session.numbers[i], "*" if window == m.session.current else "", "-" if last else "")
    }
    fmt.sbprintf(&builder, "|")
    for template in FORMATS {
        fmt.sbprintf(&builder, "%s|", mux.FormatExpand({m.session, m.session.current, -1}, template))
    }
    server: ^mux.Server = m.session.server
    for i in 0 ..< server.count {
        other: ^mux.Session = server.sessions[i]
        fmt.sbprintf(&builder, "%s$%d%s", other.name, other.id, "{")
        for k in 0 ..< other.count {
            window: ^mux.Window = other.windows[k]
            last: bool = other.last_count > 0 && other.last[0] == window
            fmt.sbprintf(&builder, "%d%s%s%d.@%d ", other.numbers[k], "*" if window == other.current else "", "-" if last else "", window.count, window.id)
        }
        fmt.sbprintf(&builder, "%s", "}")
    }
    return strings.clone(strings.to_string(builder))
}

// `commands` mode: a command on windows (new-window in its variants, select-window, next, previous, last, kill-window); tmux and we do the same text.
WindowStep :: proc(m: ^Model) -> Step {
    if rand.int31_max(3) == 0 {
        return SessionStep(m)
    }
    count: int = m.session.count
    // a number that is one of the windows most of the time, sometimes one that is not
    number: int = m.session.numbers[int(rand.int31_max(i32(count)))]
    if rand.int31_max(5) == 0 {
        number = int(rand.int31_max(9))
    }
    command: string
    switch rand.int31_max(18) {
    case 0, 1:
        command = "new-window -t s:"
    case 2:
        command = "new-window -d -t s:"
    case 3:
        command = fmt.tprintf("new-window -a -t s:%d", number)
    case 4:
        command = fmt.tprintf("new-window -b -t s:%d", number)
    case 5:
        command = fmt.tprintf("new-window -d -t s:%d -n w%d", int(rand.int31_max(9)), int(rand.int31_max(100)))
    case 6:
        command = fmt.tprintf("select-window -t s:%d", number)
    case 7:
        specs: [5]string = {"+", "-", "!", "+2", "-2"}
        command = fmt.tprintf("select-window -t s:%s", specs[int(rand.int31_max(5))])
    case 8:
        command = "next-window -t s"
    case 9:
        command = "previous-window -t s"
    case 10:
        command = "last-window -t s"
    case 11:
        command = fmt.tprintf("select-window -T -t s:%d", number)
    case 12:
        command = fmt.tprintf("set -g base-index %d", int(rand.int31_max(3)))
    case 13:
        command = fmt.tprintf("set -g renumber-windows %s", "on" if rand.int31_max(2) == 0 else "off")
    case 14:
        command = fmt.tprintf("set-option -t s: renumber-windows on")
    case 15:
        command = fmt.tprintf("set -g pane-base-index %d", int(rand.int31_max(3)))
    case:
        if count > 1 {
            command = fmt.tprintf("kill-window -t s:%d", number) if rand.int31_max(5) != 0 else fmt.tprintf("kill-window -a -t s:%d", number)
        } else {
            command = "new-window -t s:"
        }
    }
    if strings.has_prefix(command, "kill-window -a") && count < 2 {
        command = "next-window -t s"
    }
    context_: mux.CommandContext = {session = m.session, window = m.window, bindings = &m.bindings}
    mux.CommandRunText(&context_, command)       // a command that fails here fails in tmux too (no such window, index in use)
    m.window = m.session.current
    clear(&m.order)
    for i in 0 ..< m.window.count {
        append(&m.order, m.window.panes[i].id)
    }
    dump: string = strings.clone(mux.LayoutDump(&m.window.layout))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< m.window.count {
        fmt.sbprintf(&order, "%%%d%s ", m.window.panes[i].id, "*" if i == m.window.active else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order)), WindowsText(m)}
}

// `commands` mode: the commands that move panes and windows about, between any panes and windows of the session.
ArrangeStep :: proc(m: ^Model) -> Step {
    panes: [dynamic]int = make([dynamic]int, context.temp_allocator)
    numbers: [dynamic]int = make([dynamic]int, context.temp_allocator)
    for i in 0 ..< m.session.count {
        append(&numbers, m.session.numbers[i])
        for j in 0 ..< m.session.windows[i].count {
            append(&panes, m.session.windows[i].panes[j].id)
        }
    }
    pane :: proc(list: []int) -> int {
        return list[int(rand.int31_max(i32(len(list))))]
    }
    // `s:2.%5`: a bare pane number of a window that another session has too would mean the one used last to tmux
    target :: proc(s: ^mux.Session, list: []int) -> string {
        id: int = list[int(rand.int31_max(i32(len(list))))]
        for i in 0 ..< s.count {
            for p in s.windows[i].panes[:s.windows[i].count] {
                if p.id == id {
                    return fmt.tprintf("s:%d.%%%d", s.numbers[i], id)
                }
            }
        }
        return fmt.tprintf("%%%d", id)
    }
    detached: string = " -d" if rand.int31_max(3) == 0 else ""
    command: string
    switch rand.int31_max(14) {
    case 0:
        names: [7]string = {"even-horizontal", "even-vertical", "main-horizontal", "main-horizontal-mirrored", "main-vertical", "main-vertical-mirrored", "tiled"}
        command = fmt.tprintf("select-layout -t %s %s", target(m.session, panes[:]), names[int(rand.int31_max(7))])
    case 1:
        steps: [4]string = {"next-layout -t s:", "previous-layout -t s:", "select-layout -E -t s:", "select-layout -t s:"}
        command = steps[int(rand.int31_max(4))]
        // tmux 3.6 hangs when spreading out would make a cell smaller than what is in it: where we change nothing, `-E` is not sent to it
        if strings.has_prefix(command, "select-layout -E") {
            current: ^mux.Window = m.session.current
            trial: mux.Layout = current.layout
            cells: []mux.LayoutCell = make([]mux.LayoutCell, len(current.layout.cells), context.temp_allocator)
            copy(cells, current.layout.cells)
            trial.cells = cells
            before: string = mux.LayoutDump(&trial)
            mux.LayoutSpreadOut(&trial, mux.WindowActive(current).id)
            if mux.LayoutDump(&trial) == before {
                command = "select-layout -t s:"
            }
        }
    case 2:
        command = fmt.tprintf("swap-pane%s -s %s -t %s%s", detached, target(m.session, panes[:]), target(m.session, panes[:]), " -Z" if rand.int31_max(3) == 0 else "")
    case 3:
        command = fmt.tprintf("swap-pane%s %s -t %s", detached, "-U" if rand.int31_max(2) == 0 else "-D", target(m.session, panes[:]))
    case 4:
        command = fmt.tprintf("rotate-window%s%s -t s:%d", " -D" if rand.int31_max(2) == 0 else "", " -Z" if rand.int31_max(3) == 0 else "", pane(numbers[:]))
    case 5:
        command = fmt.tprintf("last-pane%s -t s:", " -Z" if rand.int31_max(3) == 0 else "")
    case 6, 7:
        flags: [4]string = {"", " -a", " -b", ""}
        where_: string = fmt.tprintf(" -t s:%d", int(rand.int31_max(6))) if rand.int31_max(3) == 0 else " -t s:"
        command = fmt.tprintf("break-pane%s%s -s %s%s", detached, flags[int(rand.int31_max(4))], target(m.session, panes[:]), where_)
    case 8, 9:
        flags: [6]string = {"", " -h", " -v -b", " -h -f", " -f -b", " -h -l 5"}
        command = fmt.tprintf("join-pane%s%s -s %s -t %s", detached, flags[int(rand.int31_max(6))], target(m.session, panes[:]), target(m.session, panes[:]))
    case 10:
        command = fmt.tprintf("move-window%s%s -s s: -t s:%d", detached, " -k" if rand.int31_max(4) == 0 else "", int(rand.int31_max(6)))
    case 11:
        flags: [3]string = {"-a", "-b", "-r"}
        command = fmt.tprintf("move-window%s %s -s s:%d -t s:%d", detached, flags[int(rand.int31_max(3))], pane(numbers[:]), pane(numbers[:]))
    case 12:
        command = fmt.tprintf("swap-window%s -s s:%d -t s:%d", detached, pane(numbers[:]), pane(numbers[:]))
    case:
        command = fmt.tprintf("split-window -t %s %s", target(m.session, panes[:]), "-h" if rand.int31_max(2) == 0 else "-v")
    }
    context_: mux.CommandContext = {session = m.session, window = m.session.current, bindings = &m.bindings}
    mux.CommandRunText(&context_, command)               // a command that fails here fails in tmux too
    m.window = m.session.current
    clear(&m.order)
    for i in 0 ..< m.window.count {
        append(&m.order, m.window.panes[i].id)
    }
    dump: string = strings.clone(mux.LayoutDump(&m.window.layout))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< m.window.count {
        fmt.sbprintf(&order, "%%%d%s ", m.window.panes[i].id, "*" if i == m.window.active else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order)), WindowsText(m)}
}

// `commands` mode: windows between the session that is compared and another one: linked, unlinked, moved, swapped and killed. A session has a window
// only once here (tmux can link it twice), so no command asks for that, and the compared session never loses its last window.
LinkStep :: proc(m: ^Model) -> Step {
    s: ^mux.Session = m.session
    server: ^mux.Server = s.server
    if server.count < 2 {
        return SessionStep(m)
    }
    other: ^mux.Session = s
    for other == s {
        other = server.sessions[int(rand.int31_max(i32(server.count)))]
    }
    mine: int = s.numbers[int(rand.int31_max(i32(s.count)))]
    theirs: int = other.numbers[int(rand.int31_max(i32(other.count)))]
    a: ^mux.Window = mux.SessionFind(s, mine)
    b: ^mux.Window = mux.SessionFind(other, theirs)
    a_shared: bool = mux.WindowNumber(other, a) >= 0
    b_shared: bool = mux.WindowNumber(s, b) >= 0
    detached: string = " -d" if rand.int31_max(2) == 0 else ""
    flags: [5]string = {"", "", " -k", " -a", " -b"}
    flag: string = flags[int(rand.int31_max(5))]
    // a target number, often one that is taken; none: the first free one
    number: string = fmt.tprintf("%d", int(rand.int31_max(6))) if rand.int31_max(2) == 0 || flag != "" else ""
    command: string = "next-window -t s"
    switch rand.int31_max(9) {
    case 0, 1:
        if !a_shared {
            command = fmt.tprintf("link-window%s%s -s s:%d -t %s:%s", detached, flag, mine, other.name, number)
        }
    case 2, 3:
        if !b_shared {
            command = fmt.tprintf("link-window%s%s -s %s:%d -t s:%s", detached, flag, other.name, theirs, number)
        }
    case 4:
        if s.count > 1 {
            command = fmt.tprintf("unlink-window%s -t s:%d", " -k" if rand.int31_max(2) == 0 else "", mine)
        }
    case 5:
        if s.count > 1 || mux.WindowNumber(s, b) < 0 {
            command = fmt.tprintf("unlink-window%s -t %s:%d", " -k" if rand.int31_max(2) == 0 else "", other.name, theirs)
        }
    case 6:
        if s.count > 1 && !a_shared {
            command = fmt.tprintf("move-window%s%s -s s:%d -t %s:%s", detached, flag, mine, other.name, number)
        } else if !b_shared {
            command = fmt.tprintf("move-window%s%s -s %s:%d -t s:%s", detached, flag, other.name, theirs, number)
        }
    case 7:
        if !a_shared && !b_shared {
            command = fmt.tprintf("swap-window%s -s s:%d -t %s:%d", detached, mine, other.name, theirs)
        }
    case:
        if s.count > 1 || mux.WindowNumber(s, b) < 0 {
            command = fmt.tprintf("kill-window -t %s:%d", other.name, theirs)
        }
    }
    return Finish(m, command)
}

// `commands` mode: session groups. Makes them (with the compared session, another one, or by a name of its own) and works in the other sessions of the
// compared one, whose own current and last windows must follow what happens to the list.
GroupStep :: proc(m: ^Model) -> Step {
    s: ^mux.Session = m.session
    names: [4]string = {"t", "u", "v", "s2"}
    members: [dynamic]string = make([dynamic]string, context.temp_allocator)
    if s.group != nil {
        for member in s.group.members[:s.group.count] {
            if member != s {
                append(&members, member.name)
            }
        }
    }
    if len(members) == 0 || rand.int31_max(6) == 0 {
        targets: [4]string = {"s", "s", "s", "g"}
        named: string = fmt.tprintf(" -s %s", names[int(rand.int31_max(4))]) if rand.int31_max(4) == 0 else ""
        return Finish(m, fmt.tprintf("new-session -d%s -t %s", named, targets[int(rand.int31_max(4))]))
    }
    member: string = members[int(rand.int31_max(i32(len(members))))]
    number: int = s.numbers[int(rand.int31_max(i32(s.count)))]
    command: string
    switch rand.int31_max(10) {
    case 0, 1, 2:
        command = fmt.tprintf("select-window -t %s:%d", member, number)
    case 3:
        command = fmt.tprintf("last-window -t %s", member)
    case 4:
        command = fmt.tprintf("new-window%s -t %s:", " -d" if rand.int31_max(2) == 0 else "", member)
    case 5:
        command = fmt.tprintf("kill-window -t %s:%d", member, number) if s.count > 1 else fmt.tprintf("new-window -t %s:", member)
    case 6:
        command = fmt.tprintf("swap-window%s -s s:%d -t s:%d", " -d" if rand.int31_max(2) == 0 else "", number, s.numbers[int(rand.int31_max(i32(s.count)))])
    case 7:
        command = fmt.tprintf("move-window%s -s s:%d -t s:%d", " -d" if rand.int31_max(2) == 0 else "", number, int(rand.int31_max(8)))
    case 8:
        command = fmt.tprintf("kill-session -t %s", member)
    case:
        command = fmt.tprintf("link-window -s s:%d -t %s:%d", number, member, int(rand.int31_max(8)))       // refused: grouped
    }
    return Finish(m, command)
}

// Runs a command on the model and returns the step it made.
Finish :: proc(m: ^Model, command: string) -> Step {
    context_: mux.CommandContext = {session = m.session, window = m.window, bindings = &m.bindings}
    mux.CommandRunText(&context_, command)
    m.window = m.session.current
    clear(&m.order)
    for i in 0 ..< m.window.count {
        append(&m.order, m.window.panes[i].id)
    }
    dump: string = strings.clone(mux.LayoutDump(&m.window.layout))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< m.window.count {
        fmt.sbprintf(&order, "%%%d%s ", m.window.panes[i].id, "*" if i == m.window.active else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order)), WindowsText(m)}
}

// `commands` mode: commands on the other sessions (new, kill, rename, windows in them): the numbers of panes, windows and sessions are the server's, so what
// happens there shows in the next split or window of the session that is compared.
SessionStep :: proc(m: ^Model) -> Step {
    server: ^mux.Server = m.session.server
    others: [dynamic]^mux.Session = make([dynamic]^mux.Session, 0, 8, context.temp_allocator)
    for i in 0 ..< server.count {
        if server.sessions[i] != m.session {
            append(&others, server.sessions[i])
        }
    }
    names: [6]string = {"t", "u", "v", "a.b", "k:l", "t"}
    command: string
    other: string = others[int(rand.int31_max(i32(len(others))))].name if len(others) > 0 else ""
    switch rand.int31_max(11) {
    case 0, 1:
        command = "new-session -d -x 60 -y 20"
    case 2, 3:
        command = fmt.tprintf("new-session -d -s %s", names[int(rand.int31_max(6))])
    case 4:
        command = fmt.tprintf("new-session -d -n w -s %s", names[int(rand.int31_max(6))])
    case 5:
        command = fmt.tprintf("kill-session -t %s", other) if other != "" else "new-session -d"
    case 6:
        command = fmt.tprintf("rename-session -t %s %s", other, names[int(rand.int31_max(6))]) if other != "" else "new-session -d"
    case 7:
        command = fmt.tprintf("new-window -t %s:", other) if other != "" else "new-session -d"
    case 8:
        command = fmt.tprintf("new-window -d -t %s:%d", other, int(rand.int31_max(4))) if other != "" else "new-session -d"
    case 9:
        command = fmt.tprintf("split-window -t %s:", other) if other != "" else "new-session -d"
    case:
        command = "kill-session -a -t s" if rand.int31_max(4) == 0 else (fmt.tprintf("next-window -t %s", other) if other != "" else "new-session -d")
    }
    return Finish(m, command)
}
