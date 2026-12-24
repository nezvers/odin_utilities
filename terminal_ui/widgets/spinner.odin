package widgets

import "core:fmt"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import tui ".."

SpinnerKind :: enum u8 {
    DOTS,                                                // ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏
    LINE,                                                // - \ | /
    ARC,                                                 // ◜ ◠ ◝ ◞ ◡ ◟
    // the agent spinners of cli-kit (see progress_art.odin): several cells wide, each with a verb (`SPINNER_VERB`)
    THINKING,
    SEARCHING,
    READING,
    WRITING,
    INSTALLING,
    COMPILING,
    RUNNING_TESTS,
    RETRYING,
    THINKING_DEEPER,
    WAITING_FOR_YOU,
    DEPLOYING,
    PLANNING,
    RANDOM_SELECTION,
    STREAMING,
    SPINNING_UP,
    UNDOING,
    HANDING_OFF,
    COMPACTING,
    REVIEWING,
    CONNECTING,
    FINDING_THE_BUG,
    RATE_LIMITED,
    DONE,
}

SpinnerOptions :: struct {
    kind: SpinnerKind,
    interval: time.Duration,                             // time per frame; 0: the speed of the kind
    style: tui.Style,                                    // patched over theme.accent: the spinning symbol
    verb: bool,                                          // without a label, the verb of the kind is the label ("Searching")
}

// A frame is a string of one code point per cell; the frames of a kind are all as wide.
@(rodata)
SPINNER_FRAMES := [SpinnerKind][]string {
    .DOTS = {"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"},
    .LINE = {"-", "\\", "|", "/"},
    .ARC = {"◜", "◠", "◝", "◞", "◡", "◟"},
    .THINKING = {"◌", "○", "◎", "◉", "◉", "◎", "○", "◌"},
    .SEARCHING = {"●···", "·●··", "··●·", "···●", "···●", "··●·", "·●··", "●···"},
    .READING = {"▬╍╍╍", "╍▬╍╍", "╍╍▬╍", "╍╍╍▬", "╍╍╍╍"},
    .WRITING = {"█   ", "█   ", "▪█  ", "▪█  ", "▪▪█ ", "▪▪█ ", "▪▪▪█", "▪▪▪█", "▪▪▪ ", "▪▪▪ ", "▪▪▪ ", "▪▪▪ ", "▪▪▪█", "▪▪▪█", "▪▪▪█", "▪▪▪█"},
    .INSTALLING = {"▁▁▁▁", "▔▁▁▁", "▀▁▁▁", "▄▁▁▁", "▄▔▁▁", "▄▀▁▁", "▄▄▁▁", "▄▄▔▁", "▄▄▀▁", "▄▄▄▁", "▄▄▄▔", "▄▄▄▀", "▄▄▄▄", "▄▄▄▄", "▄▄▄▄", "▄▄▄▄"},
    .COMPILING = {"▌  ▐", "▌  ▐", "▌  ▐", "▐  ▌", " ▌▐ ", " ▐▌ ", " ▐▌ ", " ▐▌ "},
    .RUNNING_TESTS = {"○○○○", "○○○○", "○●○○", "○●○●", "●●○●", "●●●●", "●●●●", "●●●●"},
    .RETRYING = {"●··▕", "●··▕", "●··▕", "●··▕", "●··▕", "●··▕", "·●·▕", "··●▕", "··●▐", "··●▐", "··●▕", "··●▕", "··●▕", "··●▕", "··●▕", "··●▕"},
    .THINKING_DEEPER = {"◐", "◓", "◑", "◒"},
    .WAITING_FOR_YOU = {"◉", "○"},
    .DEPLOYING = {"▁▁▁", "▁▁▁", "▂▁▁", "▃▁▁", "▄▁▁", "▅▂▁", "▆▃▁", "▇▄▁", "█▅▂", "▀▆▃", "▔▇▄", " █▅", "▁▀▆", "▁▔▇", "▁ █", "▁▁▀", "▁▁▔", "▁▁ ", "▁▁▁", "▁▁▁"},
    .PLANNING = {"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"},
    .RANDOM_SELECTION = {
        "○○○●", "○○●○", "○●○○", "○○●○", "○○○●", "○○●○", "●○○○", "○●○○", "○○○●", "○○○●", "○●○○", "○●○○", "○○○●", "○○○●", "○○●○", "○○●○",
        "●○○○", "●○○○", "●○○○", "○●○○", "○●○○", "○●○○", "○○●○", "○○●○", "○○●○", "○○●○", "○○●○", "○○●○", "··●·", "··●·", "··●·", "··●·",
        "··●·", "··●·", "··●·", "··●·", "··●·", "··●·", "··●·", "··●·", "●○○○", "○○●○", "○○○●", "○○●○", "○●○○", "●○○○", "○○○●", "○●○○",
        "○○●○", "○○●○", "○●○○", "○●○○", "●○○○", "●○○○", "○●○○", "○●○○", "●○○○", "●○○○", "●○○○", "○○●○", "○○●○", "○○●○", "●○○○", "●○○○",
        "●○○○", "●○○○", "●○○○", "●○○○", "●···", "●···", "●···", "●···", "●···", "●···", "●···", "●···", "●···", "●···", "●···", "●···",
    },
    .STREAMING = {"▁▃▅▇", "▃▅▇█", "▅▇█▇", "▇█▇▅", "█▇▅▃", "▇▅▃▁", "▅▃▁▃", "▃▁▃▅"},
    .SPINNING_UP = {"|", "/", "-", "\\"},
    .UNDOING = {"···◀", "··◀◀", "·◀◀·", "◀◀··", "◀···"},
    .HANDING_OFF = {"◉···", "◉···", "◉···", "◉›··", "◉·›·", "◉··›", "◉··●", "◉›·●", "◉·›●", "◉·●●", "◉›●●", "◉●●●", "◉●●●", "◉●●●", "◉●●●", "◉●●●", "◉●●●", "◉●●●", "◉●●●", "◉●●●"},
    .COMPACTING = {"░░░░", "░░░░", "░░░░", "░░░░", "░░░░", "▒░░ ", "▒░░ ", "▒▒  ", "▒▒  ", "▓░  ", "▓░  ", "█   ", "█   ", "█   ", "█   ", "█   ", "█   ", "█   ", "█   ", "█   "},
    .REVIEWING = {"····", "✔···", "✔✔··", "✔✔✘·", "✔✔✘✔", "✔✔✘✔", "✔✔✘✔", "✔✔✘✔", "✔✔✘✔", "····"},
    .CONNECTING = {"●──○", "○•─○", "○─•○", "○──●", "○──●", "○─•○", "○•─○", "●──○"},
    .FINDING_THE_BUG = {"████", "████", "████", "██··", "██··", "██··", "·█··", "·█··", "·█··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··", "·▐··"},
    .RATE_LIMITED = {"◷", "◶", "◵", "◴"},
    .DONE = {"✔"},
}

@(rodata)
SPINNER_INTERVAL := [SpinnerKind]time.Duration {
    .DOTS = 80 * time.Millisecond,
    .LINE = 130 * time.Millisecond,
    .ARC = 100 * time.Millisecond,
    .THINKING = 200 * time.Millisecond,
    .SEARCHING = 100 * time.Millisecond,
    .READING = 200 * time.Millisecond,
    .WRITING = 100 * time.Millisecond,
    .INSTALLING = 100 * time.Millisecond,
    .COMPILING = 100 * time.Millisecond,
    .RUNNING_TESTS = 200 * time.Millisecond,
    .RETRYING = 100 * time.Millisecond,
    .THINKING_DEEPER = 400 * time.Millisecond,
    .WAITING_FOR_YOU = 500 * time.Millisecond,
    .DEPLOYING = 100 * time.Millisecond,
    .PLANNING = 100 * time.Millisecond,
    .RANDOM_SELECTION = 100 * time.Millisecond,
    .STREAMING = 100 * time.Millisecond,
    .SPINNING_UP = 100 * time.Millisecond,
    .UNDOING = 100 * time.Millisecond,
    .HANDING_OFF = 100 * time.Millisecond,
    .COMPACTING = 100 * time.Millisecond,
    .REVIEWING = 200 * time.Millisecond,
    .CONNECTING = 100 * time.Millisecond,
    .FINDING_THE_BUG = 100 * time.Millisecond,
    .RATE_LIMITED = 500 * time.Millisecond,
    .DONE = 1000 * time.Millisecond,
}

// What the agent is doing while the kind spins; the first three have none.
@(rodata)
SPINNER_VERB := [SpinnerKind]string {
    .DOTS = "",
    .LINE = "",
    .ARC = "",
    .THINKING = "Thinking",
    .SEARCHING = "Searching",
    .READING = "Reading",
    .WRITING = "Writing",
    .INSTALLING = "Installing",
    .COMPILING = "Compiling",
    .RUNNING_TESTS = "Running tests",
    .RETRYING = "Retrying",
    .THINKING_DEEPER = "Thinking deeper",
    .WAITING_FOR_YOU = "Waiting for you",
    .DEPLOYING = "Deploying",
    .PLANNING = "Planning",
    .RANDOM_SELECTION = "Random selection",
    .STREAMING = "Streaming",
    .SPINNING_UP = "Spinning up",
    .UNDOING = "Undoing",
    .HANDING_OFF = "Handing off",
    .COMPACTING = "Compacting",
    .REVIEWING = "Reviewing",
    .CONNECTING = "Connecting",
    .FINDING_THE_BUG = "Finding the bug",
    .RATE_LIMITED = "Rate limited",
    .DONE = "Done",
}

// An activity indicator on the first row of `area`, followed by an optional markup `label` after a gap. The frame shown comes from `elapsed`,
// so it spins at the same speed whatever the frame rate. It asks for frames (`ui.animating`) while it is drawn.
//
//   start: time.Tick = time.tick_now()
//   ...
//   Spinner(ui, area, time.tick_since(start), "Loading [dim]packages[/]")
//   Spinner(ui, area, time.tick_since(start), "", {kind = .SEARCHING, verb = true})       // ●··· Searching
Spinner :: proc(ui: ^Ui, area: tui.Rect, elapsed: time.Duration, label: string = "", options: SpinnerOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    shown: string = label
    if shown == "" && options.verb {
        shown = SPINNER_VERB[options.kind]
    }
    UiAccess(ui, {role = .STATUS, name = shown if shown != "" else "spinner", rect = area})
    frames: []string = SPINNER_FRAMES[options.kind]
    step: time.Duration = options.interval if options.interval > 0 else SPINNER_INTERVAL[options.kind]
    frame_index: int = int(max(elapsed, 0) / step) % len(frames)
    frame: string = frames[frame_index]
    // a font without braille (the classic Windows console) would show the dots as blocks that do not move: a turning line instead
    turning: [64]u8
    if ui.t.basic_glyphs {
        length: int
        cell: int
        for character in frame {
            shown: rune = character
            if character >= '⠀' && character <= '⣿' {
                shown = tui.BASIC_TURNING[(frame_index + cell) % len(tui.BASIC_TURNING)]
            }
            bytes, size := utf8.encode_rune(shown)
            if length + size > len(turning) {
                break
            }
            length += copy(turning[length:], bytes[:size])
            cell += 1
        }
        frame = string(turning[:length])
    }
    tui.TuiClip(ui.t, area)
    cells: int = tui.TuiText(ui.t, area.x, area.y, frame, StylePatch(ui.theme.accent, options.style)) - area.x
    tui.TuiClipEnd(ui.t)
    ui.animating = true

    if shown == "" || area.width <= cells + 1 {
        return
    }
    pen: Pen = PenBegin(ui.t, {area.x + cells + 1, area.y, area.width - cells - 1, 1}, ui.glyphs[:], .ELLIPSIS, .LEFT, ui.theme.text)
    PenMarkup(&pen, shown)
    PenFinish(&pen)
}

@(test)
SpinnerTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 3)
    defer UiRigDestroy(rig)

    // the frame follows the time, not the number of calls; it wraps around
    UiRigBegin(rig)
    testing.expect(t, !rig.ui.animating)
    Spinner(&rig.ui, {0, 0, 20, 1}, 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠋")
    testing.expect(t, rig.ui.animating)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.accent.fg)
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 20, 1}, 85 * time.Millisecond)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠙")
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 20, 1}, 805 * time.Millisecond)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠋")

    // a negative time is the first frame; the line kind and an own interval; an own style
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 20, 1}, -time.Second, "", {kind = .LINE})
    Spinner(&rig.ui, {0, 1, 20, 1}, 3 * time.Second, "", {kind = .LINE, interval = time.Second, style = {fg = tui.COLOR_RED}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "-")
    testing.expect_value(t, UiRigRow(rig, 1), "/")
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, tui.COLOR_RED)

    // the label follows after a gap, with markup, and is cut with an ellipsis; no room for it: only the symbol
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 12, 1}, 0, "[b]Load[/] packages", {kind = .ARC})
    Spinner(&rig.ui, {0, 1, 2, 1}, 0, "label")
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "◜ Load pack…")
    testing.expect(t, .BOLD in UiRigCell(rig, 2, 0).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 1), "⠋")

    // zero size draws nothing and does not ask for frames
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 0, 1}, 0, "x")
    Spinner(&rig.ui, {0, 0, 5, 0}, 0, "x")
    testing.expect(t, !rig.ui.animating)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "")
}

@(test)
SpinnerScriptTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)

    start: time.Tick
    draw :: proc(ui: ^Ui, data: rawptr) {
        start: ^time.Tick = cast(^time.Tick)data
        Spinner(ui, {0, 0, 20, 1}, time.tick_diff(start^, ui.now), "Loading")
        Spinner(ui, {0, 1, 20, 1}, 0)
    }
    start = time.tick_now()
    script := []Step{
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .STATUS, "Loading")
            _, bare := UiAccessFind(c.ui, .STATUS, "spinner")
            return ok && bare && node.rect == tui.Rect{0, 0, 20, 1} && !node.focusable && c.ui.animating
        }, "the spinner lists itself as a status and asks for frames"),
        Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "Loading") }, "the label is drawn"),
        // the symbol changes while time runs: the frame at the start is not the one after a second
        Wait(70),
        Expect(proc(c: ^ScriptContext) -> bool {
            first: [RIG_COLUMNS_MAX * 4]byte
            return tui.TuiRowText(c.ui.t, 0, first[:])[:3] != "⠋"
        }, "the symbol moved on"),
    }
    report: Report = ScriptRun(rig, script, draw, &start)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
SpinnerAgentTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)

    // the frames of a kind are all as wide, so the verb does not jump
    for kind in SpinnerKind {
        width: int = TextCells(SPINNER_FRAMES[kind][0])
        for frame in SPINNER_FRAMES[kind] {
            testing.expectf(t, TextCells(frame) == width, "%v: %q is not %d wide", kind, frame, width)
        }
        testing.expect(t, SPINNER_INTERVAL[kind] > 0)
        testing.expect(t, (SPINNER_VERB[kind] == "") == (kind <= .ARC))
    }

    // a wide frame, its verb after a gap; a label wins over the verb; the frame follows the time
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 30, 1}, 0, "", {kind = .SEARCHING, verb = true})
    Spinner(&rig.ui, {0, 1, 30, 1}, 250 * time.Millisecond, "the docs", {kind = .SEARCHING, verb = true})
    Spinner(&rig.ui, {0, 2, 3, 1}, 0, "", {kind = .SEARCHING, verb = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "●··· Searching")
    testing.expect_value(t, UiRigRow(rig, 1), "··●· the docs")
    testing.expect_value(t, UiRigRow(rig, 2), "●··")
    _, listed := UiAccessFind(&rig.ui, .STATUS, "Searching")
    testing.expect(t, listed)

    // frames with spaces paint over what was there
    UiRigBegin(rig)
    tui.TuiText(rig.ui.t, 0, 0, "xxxx", {})
    Spinner(&rig.ui, {0, 0, 30, 1}, 0, "", {kind = .WRITING})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "█")
}

@(test)
SpinnerBasicGlyphsTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 2)
    defer UiRigDestroy(rig)
    rig.ui.t.basic_glyphs = true
    // a braille frame would be a block that stays the same: the frames turn a line instead, one step a frame
    shown: [3]string
    for index in 0 ..< 3 {
        UiRigBegin(rig)
        Spinner(&rig.ui, {0, 0, 20, 1}, time.Duration(index) * 80 * time.Millisecond, "wait")
        UiRigEnd(rig)
        shown[index] = fmt.tprint(UiRigRow(rig, 0))
    }
    testing.expect_value(t, shown[0], "| wait")
    testing.expect_value(t, shown[1], "/ wait")
    testing.expect_value(t, shown[2], "- wait")
}
