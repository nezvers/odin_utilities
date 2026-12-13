package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import tui "../../../../terminal_ui"
import vt "../../../../virtual_terminal"
import pty "../.."

// Runs a command in a pseudo terminal, plays what it writes through the `vt` emulator and prints the final screen: the way to see what a real program
// puts on a terminal, and the test of `pty` and `vt` with real programs.
//   odin run tool/ptyrun -- [-c columns] [-r rows] [-t seconds] [-i input] -- command [arguments]
// `input` is written to the program after it started (\n \r \t \e and \\ are escapes). The program is ended after `seconds` (default 10).

main :: proc() {
    columns, rows: int = 80, 24
    seconds: f64 = 10
    input: string
    dump: bool
    command: [dynamic]string
    args: []string = os.args[1:]
    for index := 0; index < len(args); index += 1 {
        switch args[index] {
        case "-c":
            index += 1
            columns, _ = strconv.parse_int(args[index] if index < len(args) else "80")
        case "-r":
            index += 1
            rows, _ = strconv.parse_int(args[index] if index < len(args) else "24")
        case "-t":
            index += 1
            seconds, _ = strconv.parse_f64(args[index] if index < len(args) else "10")
        case "-i":
            index += 1
            input = Unescape(args[index] if index < len(args) else "")
        case "-d":
            dump = true
        case "--":
            append(&command, ..args[index + 1:])
            index = len(args)
        case:
            fmt.eprintln("usage: ptyrun [-c columns] [-r rows] [-t seconds] [-i input] -- command [arguments]")
            os.exit(2)
        }
    }
    cells: []tui.Cell = make([]tui.Cell, 2 * columns * rows)
    replies: [256]byte
    emulator: vt.Vt
    if !vt.VtInit(&emulator, {columns = columns, rows = rows, cells = cells, replies = replies[:]}) {
        fmt.eprintln("bad size")
        os.exit(2)
    }
    terminal: pty.Pty
    if !pty.PtyOpen(&terminal, {command = command[:], columns = columns, rows = rows}) {
        fmt.eprintln("cannot start the program")
        os.exit(2)
    }

    started: time.Time = time.now()
    sent: bool
    buffer: [4096]byte
    closed_at: time.Time
    for time.duration_seconds(time.since(started)) < seconds {
        count, status := pty.PtyRead(&terminal, buffer[:])
        if count > 0 {
            if dump {
                fmt.printfln("DUMP %.3f read %d %q", time.duration_seconds(time.since(started)), count, string(buffer[:count]))
            }
            vt.VtWrite(&emulator, buffer[:count])
            if answers := vt.VtTakeReplies(&emulator); len(answers) > 0 {
                pty.PtyWrite(&terminal, answers)
            }
            continue
        }
        if status == .CLOSED {
            if closed_at == {} {
                closed_at = time.now()                     // what conhost still has to say arrives a moment after the program ended
            }
            if time.duration_milliseconds(time.since(closed_at)) > 300 {
                break
            }
        }
        if !sent && input != "" && time.duration_milliseconds(time.since(started)) > 300 {
            pty.PtyWrite(&terminal, transmute([]byte)input)
            sent = true
        }
        pty.PtyWait(&terminal, 20)
    }
    alive, code := pty.PtyAlive(&terminal)
    for y in 0 ..< rows {
        fmt.println(vt.VtRowText(&emulator, y))
    }
    if alive {
        fmt.println("[still running]")
    } else {
        fmt.printfln("[exit %d]", code)
    }
    pty.PtyClose(&terminal)
    os.exit(0 if !alive && code == 0 else 1)
}

Unescape :: proc(text: string) -> string {
    builder: strings.Builder = strings.builder_make()
    for index := 0; index < len(text); index += 1 {
        if text[index] == '\\' && index + 1 < len(text) {
            index += 1
            switch text[index] {
            case 'n':
                strings.write_byte(&builder, '\n')
            case 'r':
                strings.write_byte(&builder, '\r')
            case 't':
                strings.write_byte(&builder, '\t')
            case 'e':
                strings.write_byte(&builder, 0x1b)
            case:
                strings.write_byte(&builder, text[index])
            }
            continue
        }
        strings.write_byte(&builder, text[index])
    }
    return strings.to_string(builder)
}
