package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import tui "../../../terminal_ui"
import vt "../.."
import pcap "../../../process_capture"

// Compares the emulator with a real tmux: byte streams (fixed cases and random sequences of cursor movement, erase, scroll, mode and print
// sequences) are played through `cat` in a tmux pane and through `vt`, and the rows of both screens are compared. tmux has to be installed (on Windows
// it is run in WSL, distribution `Ubuntu` or the one in ODIN_WSL_DISTRO). Differences are printed with the stream, so a case can be turned into a test.
//   odin run tool/tmuxdiff -- [random cases (default 100)] [seed (default 1)] [resize]
// With `resize` the random streams are text and cursor movements, after which the pane gets one to three other sizes; history, screen and cursor are
// compared after the last one.
// The result of tmux 3.6 is the reference (the released one); `references/tmux` is the master and differs in places (insert and delete line outside the scroll region).

COLUMNS :: 20
ROWS :: 6

Size :: struct {
    columns, rows: int,
}

Case :: struct {
    name: string,
    data: []byte,
    sizes: []Size,                                       // the pane's after the stream, one after the other
}

RESIZE_MAX :: 40                                         // columns and rows of a resize case stay below

main :: proc() {
    count: int = 100
    seed: u64 = 1
    if len(os.args) > 1 {
        count, _ = strconv.parse_int(os.args[1])
    }
    if len(os.args) > 2 {
        seed = u64(strconv.parse_u64(os.args[2]) or_else 1)
    }
    temp, _ := os.temp_dir(context.allocator)
    folder: string = fmt.aprintf("%s/vt_tmuxdiff", temp)
    os.make_directory_all(folder)

    resizing: bool = len(os.args) > 3 && os.args[3] == "resize"
    cases: [dynamic]Case
    for fixed in FIXED_CASES {
        if !resizing {
            append(&cases, Case{fixed.name, transmute([]byte)fixed.data, nil})
        }
    }
    state: rand.Default_Random_State = rand.create(seed)
    generator: rand.Generator = rand.default_random_generator(&state)
    for index in 0 ..< count {
        if !resizing {
            append(&cases, Case{fmt.aprintf("random%d", index), RandomStream(generator, VOCABULARY), nil})
            continue
        }
        sizes: []Size
        data: []byte = RandomStream(generator, RESIZE_VOCABULARY)
        context.random_generator = generator
        sizes = make([]Size, 1 + rand.int_max(3))
        for &size in sizes {
            size = {4 + rand.int_max(28), 2 + rand.int_max(11)}
        }
        append(&cases, Case{fmt.aprintf("resize%d", index), data, sizes})
    }

    // one shell script plays every case in tmux (a tmux server per case, so no state leaks)
    script: strings.Builder = strings.builder_make()
    fmt.sbprintf(&script, "cd '%s'\ntmux -L vtdiff kill-server 2>/dev/null\n", ShellPath(folder))
    fmt.sbprintf(&script, "echo 'set -g status off' > tmux.conf\n")
    for c in cases {
        _ = os.write_entire_file(fmt.tprintf("%s/%s.bin", folder, c.name), c.data)
        fmt.sbprintf(&script, "tmux -L vtdiff -f tmux.conf new-session -d -x %d -y %d -s s 'stty -onlcr; cat %s.bin; sleep 30\'\nsleep 0.5\n", COLUMNS, ROWS, c.name)
        for size in c.sizes {
            fmt.sbprintf(&script, "tmux -L vtdiff resize-window -t s -x %d -y %d\nsleep 0.15\n", size.columns, size.rows)
        }
        if len(c.sizes) > 0 {
            fmt.sbprintf(&script, "tmux -L vtdiff display-message -p -t s '#{{cursor_x}} #{{cursor_y}}' > %s.tmux\n", c.name)
            fmt.sbprintf(&script, "tmux -L vtdiff capture-pane -p -S - -t s >> %s.tmux\ntmux -L vtdiff kill-server\n", c.name)
        } else {
            fmt.sbprintf(&script, "tmux -L vtdiff capture-pane -p -t s > %s.tmux\ntmux -L vtdiff kill-server\n", c.name)
        }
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

    cells: [2 * COLUMNS * ROWS]tui.Cell
    history: [COLUMNS * 100]tui.Cell
    replies: [64]byte
    different: int
    for c in cases {
        expected_bytes, read_error := os.read_entire_file(fmt.tprintf("%s/%s.tmux", folder, c.name), context.allocator)
        if read_error != nil {
            fmt.println("no tmux output for", c.name)
            different += 1
            continue
        }
        if len(c.sizes) > 0 {
            if !SameAfterResize(c, string(expected_bytes)) {
                different += 1
            }
            free_all(context.temp_allocator)
            continue
        }
        v: vt.Vt
        vt.VtInit(&v, {columns = COLUMNS, rows = ROWS, cells = cells[:], history = history[:], replies = replies[:]})
        vt.VtWrite(&v, c.data)
        expected: [ROWS]string
        lines: []string = strings.split(string(expected_bytes), "\n", context.temp_allocator)
        for y in 0 ..< ROWS {
            if y < len(lines) {
                expected[y] = ExpandTabs(strings.trim_right(lines[y], " "))
            }
        }
        same: bool = true
        for y in 0 ..< ROWS {
            if expected[y] != Unline(vt.VtRowText(&v, y)) {
                same = false
            }
        }
        if !same {
            different += 1
            fmt.printfln("DIFF %s %q", c.name, string(c.data))
            for y in 0 ..< ROWS {
                marker: string = " " if expected[y] == Unline(vt.VtRowText(&v, y)) else "*"
                fmt.printfln(" %s tmux %q  vt %q", marker, expected[y], Unline(vt.VtRowText(&v, y)))
            }
        }
        free_all(context.temp_allocator)
    }
    fmt.printfln("%d cases, %d different", len(cases), different)
    os.exit(1 if different > 0 else 0)
}

// The stream, then the sizes: the cursor and every line, history first, against what tmux printed.
SameAfterResize :: proc(c: Case, expected: string) -> bool {
    cells: []tui.Cell = make([]tui.Cell, 2 * COLUMNS * ROWS, context.temp_allocator)
    history: []tui.Cell = make([]tui.Cell, RESIZE_MAX * 200, context.temp_allocator)
    scratch: []tui.Cell = make([]tui.Cell, RESIZE_MAX * 300, context.temp_allocator)
    replies: [64]byte
    v: vt.Vt
    vt.VtInit(&v, {columns = COLUMNS, rows = ROWS, cells = cells, history = history, replies = replies[:]})
    vt.VtWrite(&v, c.data)
    for size in c.sizes {
        vt.VtResize(&v, size.columns, size.rows, make([]tui.Cell, 2 * size.columns * size.rows, context.temp_allocator), scratch)
    }
    got: [dynamic]string = make([dynamic]string, context.temp_allocator)
    append(&got, fmt.tprintf("%d %d", v.cursor.x, v.cursor.y))
    for line in 0 ..< vt.VtHistoryCount(&v) {
        append(&got, strings.clone(strings.trim_right(vt.VtHistoryText(&v, line), " "), context.temp_allocator))
    }
    for y in 0 ..< v.rows {
        append(&got, strings.clone(strings.trim_right(vt.VtRowText(&v, y), " "), context.temp_allocator))
    }
    want: []string = strings.split(strings.trim_suffix(expected, "\n"), "\n", context.temp_allocator)
    for &line in want {
        line = strings.trim_right(line, " ")
    }
    // tmux shows the cursor one column past the edge after a line that filled it, the emulator keeps it on the last column (a pending wrap)
    if len(want) > 0 {
        fields: []string = strings.split(want[0], " ", context.temp_allocator)
        if len(fields) == 2 {
            x, _ := strconv.parse_int(fields[0])
            want[0] = fmt.tprintf("%d %s", min(x, v.columns - 1), fields[1])
        }
    }
    same: bool = len(want) == len(got)
    for i := 0; same && i < len(want); i += 1 {
        same = want[i] == got[i]
    }
    if !same {
        fmt.printfln("DIFF %s %q %v", c.name, string(c.data), c.sizes)
        fmt.printfln("   tmux %q", want)
        fmt.printfln("   vt   %q", got[:])
    }
    return same
}

// tmux shows the DEC line drawing characters as the letters they stand for.
Unline :: proc(text: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for r in text {
        index: int = -1
        for line, i in LINES {
            if line == r {
                index = i
            }
        }
        strings.write_rune(&builder, rune(0x60 + index) if index >= 0 else r)
    }
    return strings.to_string(builder)
}

LINES :: [31]rune{'◆', '▒', '␉', '␌', '␍', '␊', '°', '±', '␤', '␋', '┘', '┐', '┌', '└', '┼', '⎺', '⎻', '─', '⎼', '⎽', '├', '┤', '┴', '┬', '│', '≤', '≥', 'π', '≠', '£', '·'}

// tmux writes a tab that was typed over blank cells as a tab character.
ExpandTabs :: proc(line: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    column: int
    for r in line {
        if r == '\t' {
            for {
                strings.write_byte(&builder, ' ')
                column += 1
                if column % 8 == 0 {
                    break
                }
            }
        } else {
            strings.write_rune(&builder, r)
            column += 1
        }
    }
    return strings.to_string(builder)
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

// No wide characters and no tabs in the random streams: tmux keeps a tab as a cell of its own and leaves half of a wide character behind when a
// erase starts on its second cell, where this emulator blanks it (a deliberate difference: the grid stays valid for `tui`).
@(rodata)
VOCABULARY := []string{
    "a", "bc", "\r\n", "\r", "\n", "\x08", "\x1b[%dA", "\x1b[%dB", "\x1b[%dC", "\x1b[%dD", "\x1b[%d;%dH", "\x1b[%dJ", "\x1b[%dK", "\x1b[%dL", "\x1b[%dM",
    "\x1b[%dP", "\x1b[%d@", "\x1b[%dX", "\x1b[%dS", "\x1b[%dT", "\x1b[%d;%dr", "\x1b[%dG", "\x1b[%dd", "\x1bM", "\x1bD", "\x1bE", "\x1b7", "\x1b8",
    "\x1b[?7l", "\x1b[?7h", "\x1b[?6h", "\x1b[?6l", "\x1b[4h", "\x1b[4l", "\x1b[1;31m", "\x1b[0m",
}

// Lines that wrap, blank lines and a cursor somewhere in them.
@(rodata)
RESIZE_VOCABULARY := []string{
    "a", "bc", "def ghij", "klmnopqrstuvwxyz0123456789", "\r\n", "\r\n", "\r\n", "\r", "\x1b[%dA", "\x1b[%dB", "\x1b[%dC", "\x1b[%dD", "\x1b[%d;%dH",
    "\x1b[%dK", " ",
}

RandomStream :: proc(generator: rand.Generator, vocabulary: []string) -> []byte {
    context.random_generator = generator
    builder: strings.Builder = strings.builder_make()
    for _ in 0 ..< 5 + rand.int_max(20) {
        piece: string = vocabulary[rand.int_max(len(vocabulary))]
        for i := 0; i < len(piece); i += 1 {
            if piece[i] == '%' && i + 1 < len(piece) && piece[i + 1] == 'd' {
                fmt.sbprintf(&builder, "%d", rand.int_max(8))
                i += 1
            } else {
                strings.write_byte(&builder, piece[i])
            }
        }
    }
    return transmute([]byte)strings.to_string(builder)
}

FixedCase :: struct {
    name: string,
    data: string,
}

@(rodata)
FIXED_CASES := []FixedCase{
    {"text", "hello\r\nworld\r\n"},
    {"wrap", "0123456789012345678901234\r\n"},
    {"wide", "ab世界c\r\n世xxxxxxxxxxxxxxxxx世z"},
    {"scroll", "1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8"},
    {"region", "a\r\nb\r\nc\r\nd\r\ne\r\nf\x1b[2;4r\x1b[4;1H\n\n\x1b[1;1Hx"},
    {"erase", "abcdefghij\x1b[1;5H\x1b[K\x1b[2;1Hxyz\x1b[2;2H\x1b[1K\x1b[3;3Hq\x1b[1J"},
    {"insert_delete", "abcdef\x1b[1;3H\x1b[2P\x1b[1;2H\x1b[3@Z"},
    {"origin", "\x1b[2;4r\x1b[?6h\x1b[1;1Hx\x1b[9;9Hy"},
    {"alt_screen", "main\x1b[?1049h\x1b[2;2Halt\x1b[?1049lback"},
    {"line_drawing", "\x1b(0lqqk\r\nx  x\r\nmqqj\x1b(B"},
    {"lines", "1\r\n2\r\n3\r\n4\x1b[2;1H\x1b[2L\x1b[3M"},
    {"repeat", "a\x1b[5b\x1b[3Cb"},
    {"cursor", "\x1b[3;3H\x1b[2A\x1b[10C\x1b[1B\x1b[4Dx"},
    {"align_test", "\x1b#8\x1b[2;2Hab"},
    {"scroll_up_down", "1\r\n2\r\n3\r\n4\r\n5\x1b[2S\x1b[1T"},
    {"next_line", "a\x1bEb\x1bMc\x1bD\x1bDd"},
    {"insert_outside_region", "r0\r\nr1\r\nr2\r\nr3\r\nr4\r\nr5\x1b[3;5r\x1b[1;1H\x1b[4L"},
}
