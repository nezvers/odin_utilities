package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import mux "../.."

// Compares the layout tree with a real tmux: random sequences of split-window (-h -v -b -f -l), kill-pane, resize-pane, resize-window, select-layout
// (presets and layout strings) are done in a tmux server (in WSL on Windows, distribution `Ubuntu` or ODIN_WSL_DISTRO) and on the `mux` layout, and
// after every step the layout string (`#{window_layout}`) and the pane list order of tmux are compared with ours. A difference prints the commands, so
// a case can be turned into a test. The reference is tmux 3.6, the released one.
//   odin run tool/layoutdiff -- [cases (default 50)] [seed (default 1)] [steps per case (default 14)] [commands]
// With `commands` the split-window, kill-pane and resize-pane steps go through the command language (`mux.CommandRunText`, the very text tmux gets) on a
// `mux.Window` of real programs in pseudo terminals, so the argument parser, the targets and the commands are compared too (use fewer cases: panes are processes).

PANES_MAX :: 12

// the layout of the window and its pane list, two lines (a string with braces is not a format for `fmt`)
QUERY :: "( $T display -p -t s: '#{window_layout}'; $T list-panes -t s: -F '#{pane_id}' | tr '\\n' ' '; echo )"

// in `commands` mode the active pane is compared too: its id is followed by a * in the pane list
QUERY_ACTIVE :: "( $T display -p -t s: '#{window_layout}'; $T list-panes -t s: -F '#{pane_id}#{?pane_active,*,}' | tr '\\n' ' '; echo )"

Model :: struct {
    layout: mux.Layout,
    cells: [96]mux.LayoutCell,
    order: [dynamic]int,                                 // the pane list of the window, in tmux's order
    next_id: int,
    history: [dynamic]string,                            // every layout string so far (for select-layout with a string)
    window: ^mux.Window,                                 // `commands` mode: the window the commands run on (its layout is the model)
    bindings: mux.Bindings,
}

Step :: struct {
    command: string,                                     // the tmux command
    layout: string,                                      // what our tree says after it
    order: string,                                       // and our pane list, "%0 %3 %1 "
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
    temp, _ := os.temp_dir(context.allocator)
    folder: string = fmt.aprintf("%s/mux_layoutdiff", temp)
    os.make_directory_all(folder)

    state: rand.Default_Random_State = rand.create(seed)
    generator: rand.Generator = rand.default_random_generator(&state)
    context.random_generator = generator

    script: strings.Builder = strings.builder_make()
    fmt.sbprintf(&script, "cd '%s'\nT='tmux -L muxdiff -f tmux.conf'\n$T kill-server 2>/dev/null\n", ShellPath(folder))
    fmt.sbprintf(&script, "printf 'set -g status off\\nset -g default-command cat\\n' > tmux.conf\n")
    cases: [dynamic][dynamic]Step
    sizes: [dynamic][2]int
    for index in 0 ..< count {
        model: ^Model = new(Model)
        sx: int = 10 + int(rand.int31_max(110))
        sy: int = 6 + int(rand.int31_max(40))
        append(&model.order, 0)
        model.next_id = 1
        if use_commands {
            model.window = new(mux.Window)
            program: []string = {"cmd", "/k"} when ODIN_OS == .Windows else {"/bin/sh"}
            if !mux.WindowInit(model.window, sx, sy, program, 10, context.allocator) {
                fmt.eprintln("cannot start a program for a pane")
                os.exit(2)
            }
            append(&model.history, strings.clone(mux.LayoutDump(&model.window.layout)))
        } else {
            mux.LayoutInit(&model.layout, model.cells[:], sx, sy, 0)
            append(&model.history, strings.clone(mux.LayoutDump(&model.layout)))
        }
        case_steps: [dynamic]Step
        fmt.sbprintf(&script, "$T new-session -d -x %d -y %d -s s cat\n", sx, sy)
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
        if model.window != nil {
            mux.WindowDestroy(model.window)
            free(model.window)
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
    _, _, _, run_error := os.process_exec({command = command}, context.allocator)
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
            at: int = 2 + number * 2
            if at + 1 >= len(lines) {
                mismatch = true
                fmt.printfln("case%d (seed %d, window %dx%d): the output ends at step %d", index, seed, sizes[index].x, sizes[index].y, number + 1)
                for earlier in steps_of_case[:number + 1] {
                    fmt.printfln("    tmux %s", earlier.command)
                }
                break
            }
            got_layout, got_order: string = strings.trim_right(lines[at], "\r"), strings.trim_right(lines[at + 1], "\r")
            if got_layout != step.layout || got_order != step.order {
                mismatch = true
                fmt.printfln("case%d (seed %d): window %dx%d, step %d differs", index, seed, sizes[index].x, sizes[index].y, number + 1)
                for earlier in steps_of_case[:number + 1] {
                    fmt.printfln("    tmux %s", earlier.command)
                }
                fmt.printfln("  ours: %s   [%s]", step.layout, step.order)
                fmt.printfln("  tmux: %s   [%s]", got_layout, got_order)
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
    lay: ^mux.Layout = &m.layout if m.window == nil else &m.window.layout
    direct: bool = m.window == nil                       // the model does the operation itself (else the command language does)
    if m.window != nil {
        clear(&m.order)
        for i in 0 ..< m.window.count {
            append(&m.order, m.window.panes[i].id)
        }
    }
    pick: int = int(rand.int31_max(100))
    if m.window != nil && pick >= 80 && pick < 94 {
        return SelectStep(m)
    }
    target: int = m.order[int(rand.int31_max(i32(len(m.order))))]
    command: string
    switch {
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
    case pick < 48 && len(m.order) > 1:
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
        mux.LayoutParse(lay, text, m.order[:])
    }
    if m.window != nil {
        switch {
        case strings.has_prefix(command, "split-window"), strings.has_prefix(command, "kill-pane"), strings.has_prefix(command, "resize-pane"), strings.has_prefix(command, "select-pane"):
            context_: mux.CommandContext = {window = m.window, bindings = &m.bindings}
            mux.CommandRunText(&context_, command)       // a command that fails here fails in tmux too (no room)
        case:
            mux.WindowFit(m.window)
        }
        clear(&m.order)
        for i in 0 ..< m.window.count {
            append(&m.order, m.window.panes[i].id)
        }
    }
    dump: string = strings.clone(mux.LayoutDump(lay))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for pane in m.order {
        fmt.sbprintf(&order, "%%%d%s ", pane, "*" if m.window != nil && m.window.panes[mux.WindowIndexOfId(m.window, pane)].id == m.window.panes[m.window.active].id else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order))}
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
    command: string = fmt.tprintf("select-pane -t %%%d %s", target, flag)
    context_: mux.CommandContext = {window = m.window, bindings = &m.bindings}
    mux.CommandRunText(&context_, command)
    dump: string = strings.clone(mux.LayoutDump(&m.window.layout))
    append(&m.history, dump)
    order: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< m.window.count {
        fmt.sbprintf(&order, "%%%d%s ", m.window.panes[i].id, "*" if i == m.window.active else "")
    }
    return {strings.clone(command), dump, strings.clone(strings.to_string(order))}
}
