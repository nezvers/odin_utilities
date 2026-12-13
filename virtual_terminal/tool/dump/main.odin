package main

import "core:fmt"
import "core:os"
import "core:strconv"
import tui "../../../terminal_ui"
import vt "../.."

// Plays a file of terminal output through the emulator and prints the screen as text, one row per line (trailing blanks cut): the same as
// `tmux capture-pane -p` shows, so the two can be compared.
//   odin run tool/dump -- <file> [columns rows]
main :: proc() {
    if len(os.args) < 2 {
        fmt.eprintln("usage: dump <file> [columns rows]")
        os.exit(2)
    }
    columns, rows: int = 80, 24
    if len(os.args) >= 4 {
        columns, _ = strconv.parse_int(os.args[2])
        rows, _ = strconv.parse_int(os.args[3])
    }
    data, error := os.read_entire_file(os.args[1], context.allocator)
    if error != nil {
        fmt.eprintln("cannot read", os.args[1])
        os.exit(1)
    }
    cells: []tui.Cell = make([]tui.Cell, 2 * columns * rows)
    history: []tui.Cell = make([]tui.Cell, 10000 * columns)
    replies: []byte = make([]byte, 4096)
    v: vt.Vt
    if !vt.VtInit(&v, {columns = columns, rows = rows, cells = cells, history = history, replies = replies}) {
        fmt.eprintln("bad size")
        os.exit(1)
    }
    vt.VtWrite(&v, data)
    for y in 0 ..< rows {
        fmt.println(vt.VtRowText(&v, y))
        free_all(context.temp_allocator)
    }
}
