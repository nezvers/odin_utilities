package demo_kit

// Record and replay: play a demo, get a script back. Run it with DEMO_RECORD=<folder> (the environment, or -define:DEMO_RECORD=<folder>):
//
//     DEMO_RECORD=. odin run demo_raylib          play, then close the window: <demo>.recorded.odin.txt is in the folder
//
// The file holds `script: []kit.Step = { ... }` to paste over the script of the demo and edit: the input frame by frame, an Await where an event happened (events.odin),
// so that a replay goes on when the thing has happened, and at the end a check of how often each event did. A demo recorded this way runs with a fixed 1/60 s a frame, as a
// test does, so that the replay sees the same game; a demo that takes random numbers without a seed will still differ.
//
// A scripted run is recorded too, which turns random input into input that is written down: `DEMO_SEED=10 DEMO_RECORD=. odin test demo_common` gives the script of the
// run that failed, to cut down and keep.
//
// Not recorded: a pad button that is held (a script only taps them, and the tap takes two frames), the demo menu and its keys (switching demos starts a new recording).

import "core:fmt"
import "core:strings"

RECORD_STEPS :: 16384           // a recording that needs more is cut there, the file says so
RECORD_TEXT :: 16384            // bytes for the event names and the typed text of the steps

Recorder :: struct {
    steps: [RECORD_STEPS]Step,
    count: int,
    text: [RECORD_TEXT]u8,
    text_length: int,
    full: bool,                 // a step or a text did not fit
    pending: u32,               // frames that no step was needed for: the Wait that is not written yet
    frames: int,
    inputs: int,                // steps that are input: 0 means nobody did anything
    keys: KeySet,               // as the last frame had them
    buttons: MouseButtons,
    position: Vec2,
    sequence: u32,              // events up to here are in the steps
    input_only: bool,           // no Await or check for what happened: a trace (below)
}

// Begin a recording (again): at the start of a demo
RecorderStart :: proc(recorder: ^Recorder) {
    recorder.count, recorder.text_length, recorder.pending, recorder.frames, recorder.inputs = 0, 0, 0, 0, 0
    recorder.full = false
    recorder.keys, recorder.buttons, recorder.position, recorder.sequence = {}, {}, {}, 0
}

// One frame, after the demo updated and drew: `input` is what it was given. `skip_keys` are the keys that are not the demo's (the demo menu).
RecorderFrame :: proc(recorder: ^Recorder, ctx: ^Context, input: ^Input, skip_keys: KeySet = {}) {
    keys: KeySet = (input.keys_down + input.keys_pressed) - skip_keys        // a press and release within one frame is a press
    buttons: MouseButtons = input.mouse_down + input.mouse_pressed
    if ctx.ui_hover { buttons = {} }                                        // on the demo menu: not for the demo

    for key in Key {
        if key in keys && key not_in recorder.keys { recordInput(recorder, KeyDownStep(key)) }
        if key not_in keys && key in recorder.keys { recordInput(recorder, KeyUpStep(key)) }
    }
    if input.mouse_position != recorder.position { recordInput(recorder, MoveTo(input.mouse_position)) }
    // what the mouse moved that its position does not tell (a captured mouse)
    look: Vec2 = input.mouse_delta - (input.mouse_position - recorder.position)
    if look != {} { recordInput(recorder, LookBy(look)) }
    for button in MouseButton {
        if button in buttons && button not_in recorder.buttons { recordInput(recorder, MouseDownStep(button)) }
        if button not_in buttons && button in recorder.buttons { recordInput(recorder, MouseUpStep(button)) }
    }
    if input.mouse_wheel != 0 { recordInput(recorder, Scroll(input.mouse_wheel)) }
    if input.text_count > 0 { recordInput(recorder, Type(recordText(recorder, string(input.text[:input.text_count])))) }
    taps: u32
    for button in PadButton {
        if button in input.pad_pressed {
            recordInput(recorder, PadTap(button))
            taps += 2
        }
    }
    recorder.keys, recorder.buttons, recorder.position = keys, buttons, input.mouse_position

    recorder.frames += 1
    recorder.pending += 1
    recorder.pending -= min(taps, recorder.pending)     // a tap is a wait of its own
    if !recorder.input_only { recordEvents(recorder, ctx) }
}

// The end: what is left of the waiting, and how often each event happened. The steps are a script then.
RecorderFinish :: proc(recorder: ^Recorder, ctx: ^Context) -> []Step {
    if recorder.pending > 0 { recorder.pending -= 1 }        // a script plays one frame more than it waits: the one its last steps are in
    recordWait(recorder)
    for i in 0 ..< ctx.events.count {
        record: ^EventRecord = &ctx.events.records[i]
        recordStep(recorder, CheckCount(recordText(recorder, string(record.name[:record.length])), record.total))
    }
    return recorder.steps[:recorder.count]
}

// The steps as Odin source, for the file of a demo
RecorderText :: proc(recorder: ^Recorder, builder: ^strings.Builder) {
    fmt.sbprint(builder, "script: []kit.Step = {\n")
    for step in recorder.steps[:recorder.count] { recorderStepText(step, builder) }
    fmt.sbprint(builder, "}\n")
}

// One step as a line of the script
@(private)
recorderStepText :: proc(step: Step, builder: ^strings.Builder) {
    step: Step = step       // (an array of a parameter cannot be sliced)
    fmt.sbprint(builder, "    ")
    #partial switch step.kind {
    case .WAIT: fmt.sbprintf(builder, "kit.Wait(%d)", step.frames)
    case .KEY_DOWN: fmt.sbprintf(builder, "kit.KeyDownStep(.%v)", step.key)
    case .KEY_UP: fmt.sbprintf(builder, "kit.KeyUpStep(.%v)", step.key)
    case .PAD_TAP: fmt.sbprintf(builder, "kit.PadTap(.%v)", step.pad)
    case .MOUSE_MOVE: fmt.sbprintf(builder, "kit.MoveTo({{%v, %v}})", step.position.x, step.position.y)
    case .MOUSE_DELTA: fmt.sbprintf(builder, "kit.LookBy({{%v, %v}})", step.position.x, step.position.y)
    case .MOUSE_DOWN: fmt.sbprintf(builder, "kit.MouseDownStep(.%v)", step.button)
    case .MOUSE_UP: fmt.sbprintf(builder, "kit.MouseUpStep(.%v)", step.button)
    case .WHEEL: fmt.sbprintf(builder, "kit.Scroll(%v)", step.amount)
    case .TEXT: fmt.sbprintf(builder, "kit.Type(%q)", step.text)
    case .CHECK_COUNT: fmt.sbprintf(builder, "kit.CheckCount(%q, %d)", step.conds[0].event, step.conds[0].count)
    case .AWAIT:
        fmt.sbprint(builder, "kit.Await(")
        for cond, i in step.conds[:step.cond_count] {
            if i > 0 { fmt.sbprint(builder, ", ") }
            if cond.count == 1 {
                fmt.sbprintf(builder, "kit.On(%q)", cond.event)
            } else {
                fmt.sbprintf(builder, "kit.On(%q, count = %d)", cond.event, cond.count)
            }
        }
        fmt.sbprint(builder, ")")
    }
    fmt.sbprint(builder, ",\n")
}

@(private)
recordStep :: proc(recorder: ^Recorder, step: Step) {
    if recorder.count >= RECORD_STEPS {
        recorder.full = true
        return
    }
    recorder.steps[recorder.count] = step
    recorder.count += 1
}

@(private)
recordWait :: proc(recorder: ^Recorder) {
    if recorder.pending == 0 { return }
    recordStep(recorder, Wait(recorder.pending))
    recorder.pending = 0
}

@(private)
recordInput :: proc(recorder: ^Recorder, step: Step) {
    recordWait(recorder)
    recordStep(recorder, step)
    recorder.inputs += 1
}

// A copy that lives as long as the recording
@(private)
recordText :: proc(recorder: ^Recorder, text: string) -> string {
    if recorder.text_length + len(text) > RECORD_TEXT {
        recorder.full = true
        return ""
    }
    start: int = recorder.text_length
    recorder.text_length += copy(recorder.text[start:], text)
    return string(recorder.text[start:recorder.text_length])
}

// The events of this frame as Awaits after its Wait. An Await uses up everything up to the latest event it waited for, so the names are taken in the order of their
// latest occurrence, AWAIT_CONDITIONS to an Await.
@(private)
recordEvents :: proc(recorder: ^Recorder, ctx: ^Context) {
    events: ^Events = &ctx.events
    if events.sequence == recorder.sequence { return }
    Happening :: struct {
        record: ^EventRecord,
        count: int,
        latest: u32,
    }
    list: [EVENT_NAMES]Happening
    length: int
    for i in 0 ..< events.count {
        record: ^EventRecord = &events.records[i]
        happening: Happening = {record = record}
        for k in max(record.total - EVENT_HISTORY, 0) ..< record.total {
            sequence: u32 = record.history[k % EVENT_HISTORY].sequence
            if sequence <= recorder.sequence { continue }
            happening.count += 1
            happening.latest = max(happening.latest, sequence)
        }
        if happening.count == 0 { continue }
        at: int = length
        for at > 0 && list[at - 1].latest > happening.latest {
            list[at] = list[at - 1]
            at -= 1
        }
        list[at] = happening
        length += 1
    }
    recorder.sequence = events.sequence
    recordWait(recorder)
    step: Step = {kind = .AWAIT}
    for happening, i in list[:length] {
        step.conds[step.cond_count] = On(recordText(recorder, string(happening.record.name[:happening.record.length])), happening.count)
        step.cond_count += 1
        if step.cond_count == AWAIT_CONDITIONS || i == length - 1 {
            recordStep(recorder, step)
            step = {kind = .AWAIT}
        }
    }
}
