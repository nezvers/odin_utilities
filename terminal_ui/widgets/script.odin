package widgets

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"
import tui ".."
import vt "../../virtual_terminal"

// Scripted input and checks for a program that uses the widgets, as `demo_kit` does for the windowed libraries: a script is a list of steps
// (wait, press keys, type, click, drag, scroll, paste, resize, check, capture); a `Player` turns it into events that go into the `Tui` before a
// frame, so the program under test is unchanged and cannot tell a script from a person. It works on any backend: headless on a memory terminal
// (`ScriptRun`, in tests), or in a real console while the program plays its own script (`PlayerFrame` before `UiBegin`).
//
//   script := []Step{
//       Wait(2),                                          // a frame of layout first: clicks need the rectangles of the last frame
//       ClickOn(.BUTTON, "Save"),                         // by what the screen says, not where it is
//       Type("hello"), Key(.ENTER),
//       Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "saved") }, "the status says saved"),
//       Capture("saved"),                                 // the screen as text against captures/saved.txt
//   }
//   report := ScriptRun(rig, script, draw_frame, &data)

StepKind :: enum u8 {
    WAIT,
    KEY,
    TYPE,
    PASTE,
    CLICK,                                               // at a cell, or on a named thing
    DOUBLE_CLICK,
    MOVE,
    PRESS,
    RELEASE,
    DRAG,
    SCROLL,
    RESIZE,
    FOCUS,
    CHECK,
    WAIT_UNTIL,
    CAPTURE,
}

Step :: struct {
    kind: StepKind,
    frames: u32,
    key: tui.Key,
    text: string,                                        // TYPE, PASTE, the name of CLICK on a named thing, the message of CHECK, the name of CAPTURE
    x, y: int,
    to_x, to_y: int,
    button: tui.MouseButton,
    modifiers: tui.Modifiers,
    amount: int,                                         // SCROLL: wheel steps, negative is up
    role: AccessRole,
    named: bool,                                         // CLICK, MOVE and DRAG: the target is the thing `role`/`text` (a DRAG then moves by `to_x`, `to_y`)
    check: proc(script: ^ScriptContext) -> bool,
    file: string,                                        // the file of the script (where captures/ lives)
}

// What a check sees: the Ui of the program (its last frame, `UiAccess*`, `UiRigRow` when run by ScriptRun), the frame count, and your data.
ScriptContext :: struct {
    ui: ^Ui,
    frame: int,
    data: rawptr,
}

Wait :: proc "contextless" (frames: u32) -> Step {
    return {kind = .WAIT, frames = frames}
}

Key :: proc "contextless" (code: tui.KeyCode, modifiers: tui.Modifiers = {}) -> Step {
    return {kind = .KEY, key = {code = code, modifiers = modifiers}}
}

// A letter with modifiers, `KeyChar('a', {.CTRL})` is Ctrl+A.
KeyChar :: proc "contextless" (character: rune, modifiers: tui.Modifiers = {}) -> Step {
    return {kind = .KEY, key = {code = .CHARACTER, character = character, modifiers = modifiers}}
}

Type :: proc "contextless" (text: string) -> Step {
    return {kind = .TYPE, text = text}
}

Paste :: proc "contextless" (text: string) -> Step {
    return {kind = .PASTE, text = text}
}

Click :: proc "contextless" (x: int, y: int, button: tui.MouseButton = .LEFT) -> Step {
    return {kind = .CLICK, x = x, y = y, button = button}
}

// Clicks the middle of the first thing with this role and name that the last frame listed (the name may be a part of it).
ClickOn :: proc "contextless" (role: AccessRole, name: string, button: tui.MouseButton = .LEFT) -> Step {
    return {kind = .CLICK, role = role, text = name, named = true, button = button}
}

DoubleClick :: proc "contextless" (x: int, y: int) -> Step {
    return {kind = .DOUBLE_CLICK, x = x, y = y, button = .LEFT}
}

MoveTo :: proc "contextless" (x: int, y: int) -> Step {
    return {kind = .MOVE, x = x, y = y}
}

MoveOn :: proc "contextless" (role: AccessRole, name: string) -> Step {
    return {kind = .MOVE, role = role, text = name, named = true}
}

PressAt :: proc "contextless" (x: int, y: int, button: tui.MouseButton = .LEFT, modifiers: tui.Modifiers = {}) -> Step {
    return {kind = .PRESS, x = x, y = y, button = button, modifiers = modifiers}
}

ReleaseAt :: proc "contextless" (x: int, y: int, button: tui.MouseButton = .LEFT) -> Step {
    return {kind = .RELEASE, x = x, y = y, button = button}
}

// Press at `from`, move to `to` over `frames` frames, release.
Drag :: proc "contextless" (from_x: int, from_y: int, to_x: int, to_y: int, frames: u32 = 4, button: tui.MouseButton = .LEFT) -> Step {
    return {kind = .DRAG, x = from_x, y = from_y, to_x = to_x, to_y = to_y, frames = max(frames, 1), button = button}
}

// Presses in the middle of the first thing with this role and name that the last frame listed, moves by `by_x`, `by_y` cells over `frames`
// frames, releases: a drag that holds at any screen size.
DragOn :: proc "contextless" (role: AccessRole, name: string, by_x: int, by_y: int, frames: u32 = 4, button: tui.MouseButton = .LEFT) -> Step {
    return {kind = .DRAG, role = role, text = name, named = true, to_x = by_x, to_y = by_y, frames = max(frames, 1), button = button}
}

// The wheel at a cell: positive steps down.
Scroll :: proc "contextless" (x: int, y: int, steps: int) -> Step {
    return {kind = .SCROLL, x = x, y = y, amount = steps}
}

Resize :: proc "contextless" (columns: int, rows: int) -> Step {
    return {kind = .RESIZE, x = columns, y = rows}
}

FocusTerminal :: proc "contextless" (gained: bool) -> Step {
    return {kind = .FOCUS, button = .LEFT if gained else .NONE}
}

// Checked with the state of the last frame, before the next one is drawn. No side effects in it: a WaitUntil calls it every frame.
Expect :: proc "contextless" (check: proc(script: ^ScriptContext) -> bool, message: string) -> Step {
    return {kind = .CHECK, check = check, text = message}
}

WaitUntil :: proc "contextless" (check: proc(script: ^ScriptContext) -> bool, message: string, frames: u32 = 600) -> Step {
    return {kind = .WAIT_UNTIL, check = check, text = message, frames = frames}
}

// The screen as text, compared with `captures/<name>.txt` next to the file of the script; written when it is missing, and with
// `-define:TUI_CAPTURE_UPDATE=true` written again (the picture that differs is left as `<name>.actual.txt`).
Capture :: proc "contextless" (name: string, location := #caller_location) -> Step {
    return {kind = .CAPTURE, text = name, file = location.file_path}
}

// ---- checks ---------------------------------------------------------------------------------------------------------------------------------------------------

// The row `y` of the last frame contains `text` (the screen of a ScriptRun; a program that plays its own script reads its own rows).
RowHas :: proc(script: ^ScriptContext, y: int, text: string) -> bool {
    buffer: [RIG_COLUMNS_MAX * 4]byte
    return strings.contains(tui.TuiRowText(script.ui.t, y, buffer[:]), text)
}

// Some row of the last frame contains `text`.
TextShown :: proc(script: ^ScriptContext, from_row: int, text: string) -> bool {
    buffer: [RIG_COLUMNS_MAX * 4]byte
    for y in from_row ..< script.ui.t.rows {
        if strings.contains(tui.TuiRowText(script.ui.t, y, buffer[:]), text) {
            return true
        }
    }
    return false
}

// The thing exists in the last frame.
ThingShown :: proc(script: ^ScriptContext, role: AccessRole, name: string) -> bool {
    _, ok := UiAccessFind(script.ui, role, name)
    return ok
}

IsFocused :: proc(script: ^ScriptContext, role: AccessRole, name: string) -> bool {
    node, ok := UiAccessFocused(script.ui)
    return ok && node.role == role && (name == "" || AccessContains(node.name, name))
}

// ---- the player -----------------------------------------------------------------------------------------------------------------------------------------------

// The text is kept in the failure: a message made with `fmt.tprintf` would be gone in a program that frees its temp memory every frame. Read it with `FailureMessage`.
Failure :: struct {
    step: int,
    frame: int,
    text: [FAILURE_TEXT_MAX]u8,
    length: int,
}

FAILURE_TEXT_MAX :: 200

FailureMessage :: proc(failure: ^Failure) -> string {
    return string(failure.text[:failure.length])
}

Report :: struct {
    ok: bool,
    finished: bool,                                      // the script ran to its end
    frames: int,
    steps: int,
    failures: [8]Failure,
    failure_count: int,
    captures_written: int,                               // the pictures that did not exist and were written now
}

Player :: struct {
    script: []Step,
    index: int,
    frame: int,
    wait_left: u32,                                      // frames still to wait (WAIT, WAIT_UNTIL, the frames of a DRAG)
    drag_frame: u32,
    drag_from: [2]int,                                   // where the DRAG under way started (a named one is found when it starts)
    drag_to: [2]int,
    started: bool,                                       // the current step has begun (a multi frame one)
    report: Report,
}

PlayerStart :: proc(player: ^Player, script: []Step) {
    player^ = {script = script}
    player.report.ok = true
}

PlayerFinished :: proc(player: ^Player) -> bool {
    return player.index >= len(player.script)
}

// Runs the steps that need no frame of their own (checks, captures) and then the one that does, pushing its events into the Tui. Call it once
// per frame before `UiBegin`; the `ui` still has the things of the last frame.
PlayerFrame :: proc(player: ^Player, ui: ^Ui, data: rawptr = nil) {
    player.frame += 1
    player.report.frames = player.frame
    script_context: ScriptContext = {ui = ui, frame = player.frame, data = data}
    for player.index < len(player.script) {
        step: Step = player.script[player.index]
        switch step.kind {
        case .CHECK:
            if !step.check(&script_context) {
                PlayerFail(player, step.text)
            }
            PlayerNext(player)
            continue
        case .CAPTURE:
            PlayerCapture(player, ui, step)
            PlayerNext(player)
            continue
        case .WAIT:
            if !player.started {
                player.started = true
                player.wait_left = step.frames
            }
            if player.wait_left == 0 {
                PlayerNext(player)
                continue
            }
            player.wait_left -= 1
            return
        case .WAIT_UNTIL:
            if !player.started {
                player.started = true
                player.wait_left = step.frames
            }
            if step.check(&script_context) {
                PlayerNext(player)
                continue
            }
            if player.wait_left == 0 {
                PlayerFail(player, step.text)
                PlayerNext(player)
                continue
            }
            player.wait_left -= 1
            return
        case .DRAG:
            if !player.started {
                player.drag_from, player.drag_to = {step.x, step.y}, {step.to_x, step.to_y}
                if step.named {
                    node, found := UiAccessFind(ui, step.role, step.text)
                    if !found {
                        PlayerFail(player, fmt.tprintf("nothing to drag: %s %q", ACCESS_ROLE_NAMES[step.role], step.text))
                        PlayerNext(player)
                        continue
                    }
                    player.drag_from = {node.rect.x + node.rect.width / 2, node.rect.y + node.rect.height / 2}
                    player.drag_to = player.drag_from + {step.to_x, step.to_y}
                }
                player.started = true
                player.drag_frame = 0
                PlayerPush(ui, tui.Mouse{kind = .MOVE, x = player.drag_from.x, y = player.drag_from.y})
                PlayerPush(ui, tui.Mouse{kind = .PRESS, button = step.button, x = player.drag_from.x, y = player.drag_from.y})
                return
            }
            player.drag_frame += 1
            if player.drag_frame >= step.frames {
                PlayerPush(ui, tui.Mouse{kind = .DRAG, button = step.button, x = player.drag_to.x, y = player.drag_to.y})
                PlayerPush(ui, tui.Mouse{kind = .RELEASE, button = step.button, x = player.drag_to.x, y = player.drag_to.y})
                PlayerNext(player)
                return
            }
            along_x: int = player.drag_from.x + (player.drag_to.x - player.drag_from.x) * int(player.drag_frame) / int(step.frames)
            along_y: int = player.drag_from.y + (player.drag_to.y - player.drag_from.y) * int(player.drag_frame) / int(step.frames)
            PlayerPush(ui, tui.Mouse{kind = .DRAG, button = step.button, x = along_x, y = along_y})
            return
        case .KEY:
            PlayerPush(ui, step.key)
        case .TYPE:
            for character in step.text {
                PlayerPush(ui, tui.Key{code = .CHARACTER, character = character})
            }
        case .PASTE:
            PlayerPush(ui, tui.Paste{text = step.text})
        case .CLICK, .DOUBLE_CLICK, .MOVE:
            x, y := step.x, step.y
            if step.named {
                node, found := UiAccessFind(ui, step.role, step.text)
                if !found {
                    PlayerFail(player, fmt.tprintf("nothing to click: %s %q", ACCESS_ROLE_NAMES[step.role], step.text))
                    PlayerNext(player)
                    continue
                }
                x, y = node.rect.x + node.rect.width / 2, node.rect.y + node.rect.height / 2
            }
            PlayerPush(ui, tui.Mouse{kind = .MOVE, x = x, y = y})
            if step.kind != .MOVE {
                for _ in 0 ..< (2 if step.kind == .DOUBLE_CLICK else 1) {
                    PlayerPush(ui, tui.Mouse{kind = .PRESS, button = step.button, x = x, y = y})
                    PlayerPush(ui, tui.Mouse{kind = .RELEASE, button = step.button, x = x, y = y})
                }
            }
        case .PRESS:
            PlayerPush(ui, tui.Mouse{kind = .MOVE, x = step.x, y = step.y})
            PlayerPush(ui, tui.Mouse{kind = .PRESS, button = step.button, x = step.x, y = step.y, modifiers = step.modifiers})
        case .RELEASE:
            PlayerPush(ui, tui.Mouse{kind = .RELEASE, button = step.button, x = step.x, y = step.y})
        case .SCROLL:
            kind: tui.MouseKind = .WHEEL_DOWN if step.amount > 0 else .WHEEL_UP
            PlayerPush(ui, tui.Mouse{kind = .MOVE, x = step.x, y = step.y})
            for _ in 0 ..< abs(step.amount) {
                PlayerPush(ui, tui.Mouse{kind = kind, x = step.x, y = step.y})
            }
        case .RESIZE:
            PlayerPush(ui, tui.Resize{step.x, step.y})
        case .FOCUS:
            PlayerPush(ui, tui.Focus{gained = step.button == .LEFT})
        }
        PlayerNext(player)
        return                                           // the events are the work of this frame
    }
}

@(private)
PlayerNext :: proc(player: ^Player) {
    player.index += 1
    player.started = false
    player.report.steps = player.index
    player.report.finished = player.index >= len(player.script)
}

@(private)
PlayerPush :: proc(ui: ^Ui, event: tui.Event) {
    tui.TuiPushEvent(ui.t, event)
}

@(private)
PlayerFail :: proc(player: ^Player, message: string) {
    player.report.ok = false
    if player.report.failure_count < len(player.report.failures) {
        failure: ^Failure = &player.report.failures[player.report.failure_count]
        failure^ = {step = player.index, frame = player.frame}
        failure.length = copy(failure.text[:], message)    // a longer one is cut
        player.report.failure_count += 1
    }
}

@(private)
CAPTURE_UPDATE :: #config(TUI_CAPTURE_UPDATE, false)

// The text of the whole screen: a line per row, trailing spaces cut, a final newline.
ScreenText :: proc(t: ^tui.Tui, allocator := context.temp_allocator) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, allocator)
    row: [RIG_COLUMNS_MAX * 4]byte
    last: int = -1
    for y in 0 ..< t.rows {
        if len(strings.trim_right(tui.TuiRowText(t, y, row[:]), " ")) > 0 {
            last = y
        }
    }
    for y in 0 ..= last {
        strings.write_string(&builder, strings.trim_right(tui.TuiRowText(t, y, row[:]), " "))
        strings.write_byte(&builder, '\n')
    }
    return strings.to_string(builder)
}

@(private)
PlayerCapture :: proc(player: ^Player, ui: ^Ui, step: Step) {
    folder: string = fmt.tprintf("%s/captures", filepath.dir(step.file))
    path: string = fmt.tprintf("%s/%s.txt", folder, step.text)
    actual: string = ScreenText(ui.t)
    expected, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil || CAPTURE_UPDATE {
        if !os.exists(folder) {
            os.make_directory_all(folder)
        }
        if os.write_entire_file(path, transmute([]byte)actual) == nil {
            player.report.captures_written += 1
        } else {
            PlayerFail(player, fmt.tprintf("capture %s: cannot write %s", step.text, path))
        }
        return
    }
    if string(expected) != actual {
        _ = os.write_entire_file(fmt.tprintf("%s/%s.actual.txt", folder, step.text), transmute([]byte)actual)
        PlayerFail(player, fmt.tprintf("capture %s differs from %s (see %s.actual.txt)", step.text, path, step.text))
    }
}

// ---- headless run ---------------------------------------------------------------------------------------------------------------------------------------------

// Plays a script against a program on the memory terminal of a rig: per frame the player pushes its events, `frame` draws the widgets between
// `UiBegin` and `UiEnd` (the screen is blank at the start of it) and the frame is presented, so the renderer is part of the test. Time runs 16 ms
// a frame. `max_frames` stops a script that waits for ever. After every frame the screen the bytes written give in an emulator must be the frame
// (the first difference fails the run once).
ScriptRun :: proc(rig: ^UiRig, script: []Step, frame: proc(ui: ^Ui, data: rawptr), data: rawptr = nil, max_frames: int = 10000) -> Report {
    player: Player
    PlayerStart(&player, script)
    rig.ui.now = time.tick_now()
    mirror_failed: bool
    for !PlayerFinished(&player) && player.frame < max_frames {
        PlayerFrame(&player, &rig.ui, data)
        rig.ui.now = time.tick_add(rig.ui.now, 16 * time.Millisecond)
        UiRigBegin(rig)
        frame(&rig.ui, data)
        UiRigEnd(rig)                                    // presents; compares the emulator's screen
        if rig.mirror_differ > 0 && !mirror_failed {
            mirror_failed = true
            PlayerFail(&player, fmt.tprintf("the renderer's bytes give another screen: %d cells differ", rig.mirror_differ))
        }
    }
    // the checks after the last frame
    PlayerFrame(&player, &rig.ui, data)
    if !PlayerFinished(&player) {
        PlayerFail(&player, "the script did not finish (max_frames)")
    }
    player.report.ok = player.report.ok && player.report.failure_count == 0
    return player.report
}

@(test)
ScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        clicked: int,
        text_state: TextInputState,
        text_buffer: [64]u8,
        undo: [256]byte,
        button: ButtonState,
    }
    program: ^Program = new(Program)
    defer free(program)
    TextInputInit(&program.text_state, program.text_buffer[:], program.undo[:])

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if Button(ui, {2, 1, 10, 1}, "Save", &program.button) {
            program.clicked += 1
        }
        TextInput(ui, {2, 3, 20, 1}, &program.text_state)
    }

    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 8)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .BUTTON, "Save") }, "the button lists itself"),
        ClickOn(.BUTTON, "Save"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).clicked == 1 }, "the click reached the button"),
        ClickOn(.TEXT_FIELD, ""),
        Type("héllo"),
        Key(.BACKSPACE),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 3, "héll") }, "typed text is drawn"),
        Expect(proc(c: ^ScriptContext) -> bool { return IsFocused(c, .TEXT_FIELD, "") }, "the field has the focus"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
    testing.expect_value(t, program.clicked, 1)
}

@(test)
ScriptMirrorTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 4)
    defer UiRigDestroy(rig)
    draw :: proc(ui: ^Ui, data: rawptr) {
        tui.TuiText(ui.t, 0, 0, "same every frame", {})
    }
    // a cell the renderer never sent (written into the emulator behind its back) stays there: the run fails, once
    rig.mirror_quiet = true
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { rig: ^UiRig = cast(^UiRig)c.data; vt.VtWrite(&rig.mirror.vt, transmute([]byte)string("\x1b[3;5HX")); return true }, "a stray cell"),
        Wait(3),
    }
    report: Report = ScriptRun(rig, script, draw, rig)
    testing.expect_value(t, report.failure_count, 1)
    testing.expect(t, report.failure_count == 1 && strings.contains(FailureMessage(&report.failures[0]), "renderer's bytes give another screen"))

    // a plain frame finds it too (UiRigEnd presents and compares); a frame that draws over the stray cell sends it and all is well again
    UiRigBegin(rig)
    draw(&rig.ui, nil)
    UiRigEnd(rig)
    testing.expect_value(t, rig.mirror_differ, 1)
    UiRigBegin(rig)
    tui.TuiText(rig.ui.t, 4, 2, "Y", {})
    UiRigEnd(rig)
    testing.expect_value(t, rig.mirror_differ, 0)
}
