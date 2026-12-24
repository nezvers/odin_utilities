package widgets

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import tui ".."

// ping as a heart monitor, from cli-kit (see progress_art.odin): every reply is a beat, the big number is the latest reply time, a ping without a
// reply is a flat red line. The widget draws; running `ping` and reading its lines (`HeartMonitorReadPing`) is the program's.
HEART_MONITOR_COLUMNS :: 43
HEART_MONITOR_ROWS :: 20

HeartMonitorOptions :: struct {
    host: string,                                        // shown at the top; "" is "1.1.1.1"
    first: int,                                          // the number of the first ping, for the lines at the bottom
}

// What one line of ping said.
PingLine :: enum u8 {
    OTHER,                                               // a header, a summary, an empty line
    REPLY,                                               // `ms` is the reply time
    LOST,                                                // a timeout, an unreachable host
}

@(private = "file")
MONITOR_CELLS :: 40                                      // the trace, in characters
@(private = "file")
MONITOR_DOTS :: 80
@(private = "file")
MONITOR_BEAT :: 16                                       // dots a second
@(private = "file")
MONITOR_TRACE_ROWS :: 9
@(private = "file")
MONITOR_MIDDLE :: 23

// The digits as 3 by 5 pictures, for the big number out of half blocks.
@(private = "file")
MONITOR_DIGITS := [10][5]string{
    {"111", "101", "101", "101", "111"}, {"110", "010", "010", "010", "111"}, {"111", "001", "111", "100", "111"}, {"111", "001", "111", "001", "111"},
    {"101", "101", "111", "001", "001"}, {"111", "100", "111", "001", "111"}, {"111", "100", "111", "101", "111"}, {"111", "001", "001", "001", "001"},
    {"111", "101", "111", "101", "111"}, {"111", "101", "111", "001", "111"},
}

@(private = "file")
MonitorBump :: proc(u: f64, middle: f64, width: f64) -> f64 {
    d: f64 = (u - middle) / width
    return math.exp(-d * d)
}

// One beat, u 0..1 across it: a small bump, the spike, a dip, a slow wave (in dots, up is negative).
@(private = "file")
MonitorWave :: proc(u: f64) -> f64 {
    return -3 * MonitorBump(u, 0.2, 0.05) + 3.4 * MonitorBump(u, 0.335, 0.018) - 20 * MonitorBump(u, 0.38, 0.022) + 7 * MonitorBump(u, 0.43, 0.02) - 4.6 * MonitorBump(u, 0.64, 0.07)
}

@(private = "file")
Monitor :: struct {
    beats: []Maybe(f64),
    grid: [HEART_MONITOR_ROWS]ArtRow,
}

@(private = "file")
MonitorKnown :: proc(m: ^Monitor, k: int) -> bool {
    return k >= 0 && k < len(m.beats)
}

@(private = "file")
MonitorLost :: proc(m: ^Monitor, k: int) -> bool {
    _, replied := m.beats[k].?
    return !replied
}

@(private = "file")
MonitorY :: proc(m: ^Monitor, x: f64) -> f64 {
    k: int = ArtFloor(x / MONITOR_BEAT)
    if !MonitorKnown(m, k) || MonitorLost(m, k) {
        return MONITOR_MIDDLE
    }
    return MONITOR_MIDDLE + MonitorWave(x / MONITOR_BEAT - f64(k))
}

@(private = "file")
MonitorPut :: proc(m: ^Monitor, row: int, column: int, text: string, tone: ArtTone) {
    index: int = column
    for character in text {
        if index >= HEART_MONITOR_COLUMNS {
            break
        }
        if character != ' ' {
            m.grid[row].cells[index] = {character, tone, 0}
        }
        index += 1
    }
}

// The monitor at the top left of `area` (43 by 20, cut to the area). `beats` is one entry per ping, oldest first: the reply time in ms, or nil
// when no reply came. `seconds` is the monitor's clock: beat k is drawn during second k, so 3.5 is halfway through the fourth.
//
//   HeartMonitor(ui, area, beats[:count], time.duration_seconds(time.tick_since(first_reply)) - 1.15, {host = "1.1.1.1"})
HeartMonitor :: proc(ui: ^Ui, area: tui.Rect, beats: []Maybe(f64), seconds: f64, options: HeartMonitorOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    host: string = options.host if options.host != "" else "1.1.1.1"
    UiAccess(ui, {role = .CHART, name = host, rect = {area.x, area.y, min(area.width, HEART_MONITOR_COLUMNS), min(area.height, HEART_MONITOR_ROWS)}})
    m: Monitor = {beats = beats}
    for &row in m.grid {
        ArtRepeat(&row, ' ', HEART_MONITOR_COLUMNS, .BRIGHT)
    }
    t: f64 = max(seconds, 0)

    // the trace: behind the sweep is this pass, ahead of the gap the pass before
    ok_cells, bad_cells: [MONITOR_CELLS * MONITOR_TRACE_ROWS]u8
    ok, bad: ArtDots
    ArtDotsInit(&ok, ok_cells[:], MONITOR_CELLS, MONITOR_TRACE_ROWS)
    ArtDotsInit(&bad, bad_cells[:], MONITOR_CELLS, MONITOR_TRACE_ROWS)
    head: f64 = t * MONITOR_BEAT
    head_x: f64 = math.mod(head, MONITOR_DOTS)
    current: int = ArtFloor(t + 1e-6)
    beat: f64 = t - f64(current)
    last: int = current - (1 if beat < 0.38 else 0)
    for index in 0 ..< MONITOR_DOTS * 4 {
        x: f64 = f64(index) / 4
        gap: f64 = math.mod(x - head_x + MONITOR_DOTS, MONITOR_DOTS)
        if gap > 0 && gap < 5 {
            continue
        }
        gx: f64 = head - head_x + x if x <= head_x else head - head_x - MONITOR_DOTS + x
        k: int = ArtFloor(gx / MONITOR_BEAT)
        if !MonitorKnown(&m, k) {
            continue
        }
        pen: ^ArtDots = &bad if MonitorLost(&m, k) else &ok
        ArtDotSet(pen, x, MonitorY(&m, gx))
        if index > 0 {
            ArtDotLine(pen, x - 0.25, MonitorY(&m, gx - 0.25), x, MonitorY(&m, gx))
        }
    }
    for row in 0 ..< MONITOR_TRACE_ROWS {
        for column in 0 ..< MONITOR_CELLS {
            a: u8 = ArtDotsAt(&ok, column, row)
            b: u8 = ArtDotsAt(&bad, column, row)
            if a | b != 0 {
                m.grid[6 + row].cells[1 + column] = {ArtBraille(a | b), .RED if b != 0 else .GREEN, 0}
            }
        }
    }

    // the reading
    known: bool = MonitorKnown(&m, last)
    lost: bool = known && MonitorLost(&m, last)
    pulse: bool = beat >= 0.38 && beat < 0.55 && MonitorKnown(&m, current) && !MonitorLost(&m, current)
    MonitorPut(&m, 0, 1, "♥", .DIM_RED if lost else .GREEN if pulse else .DIM_GREEN)
    MonitorPut(&m, 0, 3, host, .DIM)
    text: [64]byte
    switch {
    case !known:
        MonitorPut(&m, 4, 1, "waiting for the first reply", .DIM)
    case lost:
        MonitorPut(&m, 3, 1, "▀▀▀ ▀▀▀", .RED)
        MonitorPut(&m, 4, 9, "no reply", .RED)
    case:
        reading: string = fmt.bprintf(text[:], "%.1f", m.beats[last].? or_else 0)
        dot: int = strings.index_byte(reading, '.')
        whole: string = reading[:dot] if dot >= 0 else reading
        width: int = MonitorBig(&m, whole)
        tail: [32]byte
        MonitorPut(&m, 4, 2 + width, fmt.bprintf(tail[:], "%s ms", reading[dot:] if dot >= 0 else ""), .GREEN)
    }
    // the last four pings, newest last
    for index in 0 ..< 4 {
        k: int = last - 3 + index
        if !MonitorKnown(&m, k) {
            continue
        }
        number: int = options.first + k
        if reply, replied := m.beats[k].?; replied {
            MonitorPut(&m, 16 + index, 1, fmt.bprintf(text[:], "64 bytes: icmp_seq=%d time=%.1f ms", number, reply), .BRIGHT if index == 3 else .DIM)
        } else {
            MonitorPut(&m, 16 + index, 1, fmt.bprintf(text[:], "Request timeout for icmp_seq %d", number), .RED)
        }
    }

    base: tui.Style = ui.theme.text
    for row in 0 ..< min(area.height, HEART_MONITOR_ROWS) {
        for column in 0 ..< min(area.width, HEART_MONITOR_COLUMNS) {
            cell: ArtCell = m.grid[row].cells[column]
            if cell.character != ' ' {
                tui.TuiPut(ui.t, area.x + column, area.y + row, cell.character, ArtStyle(base, cell.tone))
            }
        }
    }
    if known || len(beats) > 0 {
        ui.animating = true
    }
}

// The whole number of the reading in big half block digits on rows 2..4; returns its width.
@(private = "file")
MonitorBig :: proc(m: ^Monitor, digits: string) -> int {
    width: int = len(digits) * 4 - 1
    for line in 0 ..< 3 {
        y: int = line * 2
        for x in 0 ..< width {
            upper: bool = MonitorPixel(digits, x, y)
            lower: bool = y + 1 < 5 && MonitorPixel(digits, x, y + 1)
            character: rune = '█' if upper && lower else '▀' if upper else '▄' if lower else ' '
            if character != ' ' && 1 + x < HEART_MONITOR_COLUMNS {
                m.grid[2 + line].cells[1 + x] = {character, .GREEN, 0}
            }
        }
    }
    return width
}

// The pixel (x, y) of a row of digits drawn 3 wide with a blank column between them.
@(private = "file")
MonitorPixel :: proc(digits: string, x: int, y: int) -> bool {
    digit: int = x / 4
    column: int = x % 4
    if column == 3 || digit >= len(digits) || digits[digit] < '0' || digits[digit] > '9' {
        return false
    }
    return MONITOR_DIGITS[digits[digit] - '0'][y][column] == '1'
}

// Reads one line of `ping` (Windows, Linux, macOS): a reply time, a lost ping, or anything else.
HeartMonitorReadPing :: proc(line: string) -> (kind: PingLine, ms: f64) {
    // "time=23.9 ms", "time<1ms", "Zeit=12ms": the number after "time=" or "time<"
    for index in 0 ..< len(line) {
        if index + 5 > len(line) || !PingEqualFold(line[index:index + 4], "time") || (line[index + 4] != '=' && line[index + 4] != '<') {
            continue
        }
        rest: string = strings.trim_left(line[index + 5:], " ")
        end: int = 0
        for end < len(rest) && ((rest[end] >= '0' && rest[end] <= '9') || rest[end] == '.') {
            end += 1
        }
        unit: string = strings.trim_left(rest[end:], " ")
        if end > 0 && len(unit) >= 2 && PingEqualFold(unit[:2], "ms") {
            value: f64 = 0
            scale: f64 = 0
            for character in rest[:end] {
                if character == '.' {
                    scale = 1
                    continue
                }
                if scale > 0 {
                    scale /= 10
                    value += f64(character - '0') * scale
                } else {
                    value = value * 10 + f64(character - '0')
                }
            }
            return .REPLY, value
        }
    }
    for word in ([]string{"timeout", "timed out", "no answer", "unreachable"}) {
        for index in 0 ..= len(line) - len(word) {
            if PingEqualFold(line[index:index + len(word)], word) {
                return .LOST, 0
            }
        }
    }
    return .OTHER, 0
}

@(private = "file")
PingEqualFold :: proc(a: string, b: string) -> bool {
    if len(a) != len(b) {
        return false
    }
    for index in 0 ..< len(a) {
        x: u8 = a[index] | 0x20 if a[index] >= 'A' && a[index] <= 'Z' else a[index]
        if x != b[index] {
            return false
        }
    }
    return true
}

@(test)
HeartMonitorTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 45, 21)
    defer UiRigDestroy(rig)
    beats: []Maybe(f64) = {23.9, 24.6, 22.8, 25.1, 23.4, 24.2, nil, 31.7, 24.9, 23.6}

    // before any reply it waits
    UiRigBegin(rig)
    HeartMonitor(&rig.ui, {0, 0, 45, 21}, nil, 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 4), " waiting for the first reply")
    testing.expect_value(t, UiRigRow(rig, 0), " ♥ 1.1.1.1")

    // halfway through the sixth beat: the reading of the fifth reply in big numbers, the four last pings below, the newest bright
    UiRigBegin(rig)
    HeartMonitor(&rig.ui, {0, 0, 45, 21}, beats, 5.5, {host = "example.org", first = 20})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " ♥ example.org")
    testing.expect_value(t, UiRigRow(rig, 2), " ▀▀█ █ █")
    testing.expect_value(t, UiRigRow(rig, 4), " ▀▀▀   ▀ .2 ms")
    testing.expect_value(t, UiRigRow(rig, 19), " 64 bytes: icmp_seq=25 time=24.2 ms")
    testing.expect_value(t, UiRigRow(rig, 16), " 64 bytes: icmp_seq=22 time=22.8 ms")
    testing.expect(t, .DIM in UiRigCell(rig, 1, 16).style.attrs)
    testing.expect(t, .DIM not_in UiRigCell(rig, 1, 19).style.attrs)
    trace: int = 0
    for row in 6 ..< 15 {
        for column in 1 ..< 41 {
            if UiRigCell(rig, column, row).character >= 0x2800 {
                trace += 1
                testing.expect_value(t, UiRigCell(rig, column, row).style.fg, tui.COLOR_GREEN)
            }
        }
    }
    testing.expect(t, trace > 40)

    // the lost one: a flat red line and "no reply"
    UiRigBegin(rig)
    HeartMonitor(&rig.ui, {0, 0, 45, 21}, beats, 7.2)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 4), "         no reply")
    testing.expect_value(t, UiRigRow(rig, 19), " Request timeout for icmp_seq 6")
    testing.expect_value(t, UiRigCell(rig, 1, 19).style.fg, tui.COLOR_RED)

    // a small area cuts the picture
    UiRigBegin(rig)
    HeartMonitor(&rig.ui, {0, 0, 5, 1}, beats, 3)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " ♥ 1.")
    testing.expect_value(t, UiRigRow(rig, 1), "")
}

@(test)
HeartMonitorReadPingTest :: proc(t: ^testing.T) {
    kind, ms := HeartMonitorReadPing("64 bytes from 1.1.1.1: icmp_seq=1 ttl=57 time=23.9 ms")
    testing.expect(t, kind == .REPLY && abs(ms - 23.9) < 1e-9)
    kind, ms = HeartMonitorReadPing("Reply from 1.1.1.1: bytes=32 time=12ms TTL=57")
    testing.expect(t, kind == .REPLY && ms == 12)
    kind, ms = HeartMonitorReadPing("Reply from 127.0.0.1: bytes=32 time<1ms TTL=128")
    testing.expect(t, kind == .REPLY && ms == 1)
    kind, _ = HeartMonitorReadPing("Request timeout for icmp_seq 6")
    testing.expect_value(t, kind, PingLine.LOST)
    kind, _ = HeartMonitorReadPing("Request timed out.")
    testing.expect_value(t, kind, PingLine.LOST)
    kind, _ = HeartMonitorReadPing("Destination host unreachable.")
    testing.expect_value(t, kind, PingLine.LOST)
    kind, _ = HeartMonitorReadPing("PING 1.1.1.1 (1.1.1.1): 56 data bytes")
    testing.expect_value(t, kind, PingLine.OTHER)
    kind, _ = HeartMonitorReadPing("")
    testing.expect_value(t, kind, PingLine.OTHER)
    kind, _ = HeartMonitorReadPing("time=")
    testing.expect_value(t, kind, PingLine.OTHER)
}
