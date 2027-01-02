package demo_kit

import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:time"

// Simulated user input and runtime checks, as data: a script is an array of Steps that a Player plays frame by frame into the
// Input of the demo. The same script drives a demo in a window (watch it) and headless (a test).
//
//     script: []Step = {
//         Wait(5),
//         Tap(.SPACE),                                        // pressed for one frame
//         Hold(.D, 30),                                       // held for 30 frames
//         Click({400, 300}),                                  // move the mouse there and press the left button
//         Check(proc(ctx: ^kit.Context) -> bool { return state.value == 3 }, "space added 3"),
//     }
//
// The constructors are contextless so a script can be a global (a package level array).
// A step that takes time (Wait, Tap, Hold, Click, Drag) holds the steps behind it; the others happen at once, in the same frame.
// A Check runs at the start of a frame, so it sees what the last frame's update did.

StepKind :: enum u8 {
    WAIT,
    WAIT_UNTIL,
    KEY_DOWN,
    KEY_UP,
    KEY_TAP,
    KEY_HOLD,
    PAD_TAP,
    MOUSE_MOVE,
    MOUSE_DOWN,
    MOUSE_UP,
    MOUSE_CLICK,
    MOUSE_DRAG,
    WHEEL,
    FINGER,
    FINGER_SECOND,
    MOUSE_DELTA,
    TEXT,
    CHECK,
    CAPTURE,
    AWAIT,
    AWAIT_ANY,
    NEVER,
    ALWAYS,
    RANDOM,
    CHECK_COUNT,
    CLOSE,
}

Step :: struct {
    kind: StepKind,
    frames: u32,                // Wait, Hold, Drag
    seconds: f32,               // WaitUntil: the most it waits, in real time on a quiet computer (the wait is longer by `TimeScale`)
    key: Key,
    button: MouseButton,
    pad: PadButton,             // PadTap
    position: Vec2,             // MoveTo, Click, Drag: where it goes
    from: Vec2,                 // Drag: where it starts
    amount: f32,                // Scroll
    text: string,               // Type, and the message of a Check
    check: proc(ctx: ^Context) -> bool,
    file: string,               // Capture: the file of the script, the golden images are next to it
    mask: [CAPTURE_FRAMES]Rect,     // CaptureIn: the masking frames (the rest of the picture is not looked at)
    mask_count: int,
    frame_target: ^Rect,        // CaptureAt: one frame that is read when the step runs
    target: ^Vec2,              // ClickAt: where the click goes is read when the step runs
    conds: [AWAIT_CONDITIONS]Cond,  // Await, AwaitAny
    cond_count: int,
    keys: KeySet,               // RandomInput: the keys it plays with
    click: bool,                // RandomInput: it clicks too
    seed: u64,                  // RandomInput
}

Wait :: proc "contextless" (frames: u32) -> Step { return {kind = .WAIT, frames = frames} }
KeyDownStep :: proc "contextless" (key: Key) -> Step { return {kind = .KEY_DOWN, key = key} }
KeyUpStep :: proc "contextless" (key: Key) -> Step { return {kind = .KEY_UP, key = key} }
Tap :: proc "contextless" (key: Key) -> Step { return {kind = .KEY_TAP, key = key} }
// A gamepad button pressed for one frame (a script has no pad: the input says it went down)
PadTap :: proc "contextless" (button: PadButton) -> Step { return {kind = .PAD_TAP, pad = button} }
Hold :: proc "contextless" (key: Key, frames: u32) -> Step { return {kind = .KEY_HOLD, key = key, frames = frames} }
MoveTo :: proc "contextless" (position: Vec2) -> Step { return {kind = .MOUSE_MOVE, position = position} }
MouseDownStep :: proc "contextless" (button: MouseButton = .LEFT) -> Step { return {kind = .MOUSE_DOWN, button = button} }
MouseUpStep :: proc "contextless" (button: MouseButton = .LEFT) -> Step { return {kind = .MOUSE_UP, button = button} }
Click :: proc "contextless" (position: Vec2, button: MouseButton = .LEFT) -> Step { return {kind = .MOUSE_CLICK, position = position, button = button} }
// A click at a place that is only known while the script runs: a Check before it finds a widget (by its rectangle of the last frame) and writes the point into `target`.
// For layouts that depend on the widths of texts, where a fixed number would be right for one font only.
ClickAt :: proc "contextless" (target: ^Vec2, button: MouseButton = .LEFT) -> Step { return {kind = .MOUSE_CLICK, target = target, button = button} }
// The pointer goes to a place that is only known while the script runs (see ClickAt): with MouseDownStep and MouseUpStep around it, a drag between widgets that a
// Check found.
MoveAt :: proc "contextless" (target: ^Vec2) -> Step { return {kind = .MOUSE_MOVE, target = target} }
// Hold a button and move from one point to another over `frames` frames
Drag :: proc "contextless" (from: Vec2, to: Vec2, frames: u32, button: MouseButton = .LEFT) -> Step { return {kind = .MOUSE_DRAG, from = from, position = to, frames = frames, button = button} }
// The mouse moves by this much in this frame (a captured mouse, a first person look) without a position
LookBy :: proc "contextless" (delta: Vec2) -> Step { return {kind = .MOUSE_DELTA, position = delta} }
// From here on the script plays a finger and not a mouse: `Input.touch` is set, the left button is the touch (a ui has no hover, scrolls by dragging, long press is a right click)
Finger :: proc "contextless" (on: bool = true) -> Step { return {kind = .FINGER, click = on} }
// A second finger for a pinch or a two finger scroll: down at `position` (a later step moves it), lifted by SecondFingerUp. Needs Finger first.
SecondFinger :: proc "contextless" (position: Vec2) -> Step { return {kind = .FINGER_SECOND, position = position, click = true} }
SecondFingerUp :: proc "contextless" () -> Step { return {kind = .FINGER_SECOND} }
Scroll :: proc "contextless" (amount: f32) -> Step { return {kind = .WHEEL, amount = amount} }
Type :: proc "contextless" (text: string) -> Step { return {kind = .TEXT, text = text} }
// The close button of the window: ends the script unless the demo has a `closing` that says no
CloseWindow :: proc "contextless" () -> Step { return {kind = .CLOSE} }
// Waits until `check` is true, looking at it in every frame, and goes on in that very frame (a condition that is true already costs no frame). A thing that happens on another clock than the
// frames of the script (a server that starts, a network that answers, a window of another program) is waited for with this, never with a fixed `Wait` that is right on a quiet computer and
// short on a busy one. The limit is REAL time, `seconds` on a quiet computer and `seconds * TimeScale` on a slower device (the environment variable ODIN_SLOW, see wait_for): a number of frames
// would be a different time on every computer. When the time is over the report says `message` (like a failed Check) and the script goes on.
WaitUntil :: proc "contextless" (check: proc(ctx: ^Context) -> bool, message: string, seconds: f32 = 60) -> Step { return {kind = .WAIT_UNTIL, check = check, text = message, seconds = seconds} }

// The check says if what the demo shows is right, `message` is what the report says when it is not
Check :: proc "contextless" (check: proc(ctx: ^Context) -> bool, message: string) -> Step { return {kind = .CHECK, check = check, text = message} }

AWAIT_CONDITIONS :: 4       // events and goals of one Await
AWAIT_FRAMES :: 600         // how long an Await waits when `Within` says nothing else: 10 seconds of a test
MAX_RULES :: 4              // Never and Always steps that can be in force at once

// Waits until all of the conditions happened or were reached, in any order (events.odin has the whole story). Time is counted in frames of the script, so a run is the
// same on every computer; for something on another clock (a server, a network) there is WaitUntil.
Await :: proc "contextless" (conds: ..Cond) -> Step {
    step: Step = {kind = .AWAIT}
    for cond, i in conds {
        if i >= AWAIT_CONDITIONS { break }
        step.conds[i] = cond
        step.cond_count += 1
    }
    return step
}

// Waits until the first of the conditions
AwaitAny :: proc "contextless" (conds: ..Cond) -> Step {
    step: Step = Await(..conds)
    step.kind = .AWAIT_ANY
    return step
}

// The same Await with another limit: `kit.Within(kit.Await(kit.On("land")), 60)` also says that it has to happen within a second
Within :: proc "contextless" (step: Step, frames: u32) -> Step {
    changed: Step = step
    changed.frames = frames
    return changed
}

// The event happened exactly `count` times since the demo started
CheckCount :: proc "contextless" (name: string, count: int) -> Step { return {kind = .CHECK_COUNT, conds = {0 = {event = name, count = count}}, cond_count = 1} }

// From this step to the end of the script the event must not happen
Never :: proc "contextless" (name: string, message: string) -> Step { return {kind = .NEVER, conds = {0 = On(name)}, cond_count = 1, text = message} }

// From this step to the end of the script `check` has to be true in every frame
Always :: proc "contextless" (check: proc(ctx: ^Context) -> bool, message: string) -> Step { return {kind = .ALWAYS, check = check, text = message} }

// Plays for `frames` frames with input that nobody thought of: `keys` are held and let go at random, the mouse moves by up to `look` pixels a frame and, with `click`,
// the pointer goes to places of the screen, presses and drags there, turns the wheel and types. The same seed plays the same input; a failure says the seed, and DEMO_SEED (a define or the environment) replaces it, to try
// others. What has to stay true is said by Always and Never steps before it.
RandomInput :: proc "contextless" (keys: KeySet, frames: u32, look: f32 = 0, click: bool = false, seed: u64 = 1) -> Step {
    return {kind = .RANDOM, keys = keys, frames = frames, amount = look, click = click, seed = seed}
}

CAPTURE_FRAMES :: 4         // masking frames of one capture (CaptureIn)

// Takes the pixels of the frame that is drawn in this frame and compares them with the golden image `captures/<backend>/<name>.png` next to the
// script file (see capture.odin). Only with -define:DEMO_CAPTURE=true and a backend that can capture, else it does nothing.
Capture :: proc "contextless" (name: string, location := #caller_location) -> Step { return {kind = .CAPTURE, text = name, file = location.file_path} }

// A capture that looks only inside of masking frames (x, y, width, height; at most CAPTURE_FRAMES of them): the rest of the picture is masked out, so a picture that changes elsewhere (a clock, a
// scrolling log) does not fail it, and a small region (the corner of a node, the outline of a window) is compared on its own with no pixel allowed to differ (see capture.odin). The golden image is
// the frames' pixels on a transparent picture.
CaptureIn :: proc "contextless" (name: string, frames: []Rect, location := #caller_location) -> Step {
    step: Step = {kind = .CAPTURE, text = name, file = location.file_path}
    for i in 0 ..< min(len(frames), CAPTURE_FRAMES) {
        step.mask[i] = frames[i]
        step.mask_count += 1
    }
    return step
}

// The same with one frame that the script finds when the step runs (the place of an element of the last frame): `frame` is read then.
CaptureAt :: proc "contextless" (name: string, frame: ^Rect, location := #caller_location) -> Step {
    return {kind = .CAPTURE, text = name, file = location.file_path, frame_target = frame}
}

MAX_FAILURES :: 16

Failure :: struct {
    message: string,
    frame: int,
}

// What a run found. `checks` counts the Check steps that ran.
Report :: struct {
    checks: int,
    failed: int,
    failures: [MAX_FAILURES]Failure,    // the first ones, `failed` counts all
    frames: int,
    draw_calls: int,
    captures: int,                      // Capture steps that compared or wrote an image
    captures_skipped: int,
    captures_written: int,              // golden images that were made because there was none
    finished: bool,                     // the script played to its end (false: the frame limit stopped it)
}

Player :: struct {
    script: []Step,
    index: int,
    wait_left: u32,             // frames left of the step that takes time
    wait_started: time.Tick,    // WaitUntil: when it began
    wait_limit: time.Duration,  // and how long it may take (seconds times the scale)
    active: bool,               // a step that takes time is running
    held_keys: KeySet,
    held_buttons: MouseButtons,
    pad_now: PadButtons,        // a PadTap of this frame
    mouse_position: Vec2,
    finger: bool,               // the script plays a finger (Finger): the input says so
    second: Vec2,               // and a second one (SecondFinger) while `second_down`
    second_down: bool,
    release_next: KeySet,       // taps end on the frame after they began
    release_buttons_next: MouseButtons,
    drag_from: Vec2,
    drag_to: Vec2,
    drag_total: u32,
    capture_name: string,       // a Capture step of this frame: the runner takes it after the demo drew
    capture_file: string,
    capture_frames: [CAPTURE_FRAMES]Rect,   // the masking frames of that step (none: the whole picture)
    capture_frame_count: int,
    log: ^Log,                  // where the steps and the input go (nil: nowhere)
    report: Report,
    met: bit_set[0 ..< AWAIT_CONDITIONS],   // the conditions of the Await that runs
    rules: [MAX_RULES]^Step,    // the Never and Always steps in force (nil: free)
    rule_marks: [MAX_RULES]u32, // Never: the events after this one break it
    random: rand.Default_Random_State,
    random_seed: u64,           // of the last RandomInput, 0: none ran
    random_keys: KeySet,        // what it holds now
    random_keep: u32,           // changes of input that leave the keys as they are (a long press)
    random_left: u32,           // and for how many frames more
    random_buttons: MouseButtons,
    random_again: bool,         // press once more where the last press was: a double click
    random_target: Vec2,        // where its pointer is going
}

// `rules` are Always and Never steps in force from the first frame on, beside those of the script
PlayerStart :: proc(player: ^Player, script: []Step, rules: []Step = nil) {
    player^ = {script = script}
    for &step in rules {
        assert(step.kind == .ALWAYS || step.kind == .NEVER, "the rules of a demo are Always and Never steps")
        added: bool = playerAddRule(player, &step, 0)
        assert(added, "a demo has more rules than MAX_RULES")
    }
}

// Puts a Never or Always step in force; `mark` is the event sequence a Never looks from. False when there is no room.
@(private)
playerAddRule :: proc(player: ^Player, step: ^Step, mark: u32) -> bool {
    for &rule, i in player.rules {
        if rule != nil { continue }
        rule, player.rule_marks[i] = step, mark
        player.report.checks += 1
        return true
    }
    return false
}

// The player is in a WaitUntil step that has not ended
PlayerWaitingUntil :: proc(player: ^Player) -> bool {
    return player.active && player.index > 0 && player.script[player.index - 1].kind == .WAIT_UNTIL
}

PlayerFinished :: proc(player: ^Player) -> bool {
    return player.index >= len(player.script) && !player.active
}

// Make the input of this frame from the script. Called before the demo updates.
PlayerFrame :: proc(player: ^Player, ctx: ^Context, input: ^Input) {
    previous_keys: KeySet = player.held_keys
    previous_buttons: MouseButtons = player.held_buttons
    previous_position: Vec2 = player.mouse_position
    input^ = {}
    player.capture_name = ""
    player.capture_frame_count = 0

    // what a tap or a click of the last frame lets go of
    player.held_keys -= player.release_next
    player.held_buttons -= player.release_buttons_next
    player.release_next = {}
    player.release_buttons_next = {}
    player.pad_now = {}

    playerRules(player, ctx)

    // a step that takes time is counted down first. When it ends by letting go of something, the next step waits for the next
    // frame: let go and press again in one frame would be no press at all
    skip_steps: bool = false
    extra_delta: Vec2
    if player.active && player.script[player.index - 1].kind == .WAIT_UNTIL {
        // the condition is looked at in every frame; true: the script goes on in this frame; out of frames: the report says what was waited for
        waiting: ^Step = &player.script[player.index - 1]
        player.report.checks += 1
        if waiting.check != nil && waiting.check(ctx) {
            player.active = false
            logCheck(player.log, ctx, waiting.text, true)
        } else {
            player.report.checks -= 1                       // not decided yet: it counts when it is
            if time.tick_since(player.wait_started) >= player.wait_limit {
                player.report.checks += 1
                if player.report.failed < MAX_FAILURES { player.report.failures[player.report.failed] = {message = waiting.text, frame = ctx.frame} }
                player.report.failed += 1
                logCheck(player.log, ctx, waiting.text, false)
                player.active = false
            }
        }
    } else if player.active && (player.script[player.index - 1].kind == .AWAIT || player.script[player.index - 1].kind == .AWAIT_ANY) {
        waiting: ^Step = &player.script[player.index - 1]
        if playerAwait(player, ctx, waiting) {
            player.active = false
        } else {
            player.wait_left -= 1
            if player.wait_left == 0 {
                message: string = awaitMessage(ctx, waiting.conds[:waiting.cond_count], player.met, waiting.kind == .AWAIT_ANY, waiting.frames if waiting.frames > 0 else AWAIT_FRAMES)
                playerCheck(player, ctx, message, false)
                player.active = false
            }
        }
    } else if player.active && player.script[player.index - 1].kind == .RANDOM {
        step: ^Step = &player.script[player.index - 1]
        if player.wait_left > 0 {
            extra_delta += playerRandom(player, ctx, step, input)
            player.wait_left -= 1
        } else {
            player.held_keys -= step.keys
            if step.click { player.held_buttons -= {.LEFT, .RIGHT} }
            player.active = false
            skip_steps = true
        }
    } else if player.active {
        if player.drag_total > 0 {
            progress: f32 = 1 - f32(player.wait_left) / f32(player.drag_total)
            player.mouse_position = player.drag_from + (player.drag_to - player.drag_from) * progress
        }
        if player.wait_left > 0 { player.wait_left -= 1 }
        if player.wait_left == 0 {
            player.active = false
            step: ^Step = &player.script[player.index - 1]
            #partial switch step.kind {
            case .KEY_HOLD:
                player.held_keys -= {step.key}
                skip_steps = true
            case .MOUSE_DRAG:
                skip_steps = true
                player.held_buttons -= {step.button}
                player.mouse_position = step.position
            }
            player.drag_total = 0
        }
    }

    for !skip_steps && !player.active && player.index < len(player.script) {
        step: ^Step = &player.script[player.index]
        player.index += 1
        logStep(player.log, ctx, step, player.index - 1)
        // something is pressed: what an Await looks for is what happens from now on
        #partial switch step.kind {
        case .KEY_DOWN, .KEY_TAP, .KEY_HOLD, .PAD_TAP, .MOUSE_DOWN, .MOUSE_CLICK, .MOUSE_DRAG, .RANDOM:
            ctx.events.mark = ctx.events.sequence
        }
        switch step.kind {
        case .WAIT:
            if step.frames > 0 {
                player.active = true
                player.wait_left = step.frames
            }
        case .WAIT_UNTIL:
            if step.check != nil && step.check(ctx) {
                player.report.checks += 1
                logCheck(player.log, ctx, step.text, true)
            } else {
                player.active = true
                player.wait_left = 1                    // (the frames of a WaitUntil are not counted: the time is)
                player.wait_started = time.tick_now()
                player.wait_limit = time.Duration(f64(step.seconds) * max(TimeScale, 1) * f64(time.Second))
            }
        case .KEY_DOWN:
            player.held_keys += {step.key}
        case .KEY_UP:
            player.held_keys -= {step.key}
        case .KEY_TAP:
            player.held_keys += {step.key}
            player.release_next += {step.key}
            player.active = true
            player.wait_left = 2        // pressed in this frame, let go in the next: the next step starts after that, so two taps are two presses
        case .PAD_TAP:
            player.pad_now += {step.pad}
            player.active = true
            player.wait_left = 2
        case .KEY_HOLD:
            player.held_keys += {step.key}
            player.active = true
            player.wait_left = max(step.frames, 1)
        case .MOUSE_MOVE:
            player.mouse_position = step.target^ if step.target != nil else step.position
        case .MOUSE_DOWN:
            player.held_buttons += {step.button}
        case .MOUSE_UP:
            player.held_buttons -= {step.button}
        case .MOUSE_CLICK:
            player.mouse_position = step.target^ if step.target != nil else step.position
            player.held_buttons += {step.button}
            player.release_buttons_next += {step.button}
            player.active = true
            player.wait_left = 2
        case .MOUSE_DRAG:
            player.mouse_position = step.from
            player.held_buttons += {step.button}
            player.drag_from = step.from
            player.drag_to = step.position
            player.drag_total = max(step.frames, 1)
            player.active = true
            player.wait_left = player.drag_total
        case .FINGER:
            player.finger = step.click
            if !step.click { player.second_down = false }
        case .FINGER_SECOND:
            player.second_down, player.second = step.click, step.position
        case .WHEEL:
            input.mouse_wheel += step.amount
        case .CLOSE:
            input.close = true
        case .MOUSE_DELTA:
            extra_delta += step.position
        case .TEXT:
            for character in transmute([]u8)step.text {
                if int(input.text_count) >= TEXT_CAPACITY { break }
                input.text[input.text_count] = character
                input.text_count += 1
            }
        case .CAPTURE:
            player.capture_name = step.text
            player.capture_file = step.file
            player.capture_frames, player.capture_frame_count = step.mask, step.mask_count
            if step.frame_target != nil { player.capture_frames[0], player.capture_frame_count = step.frame_target^, 1 }
        case .CHECK:
            playerCheck(player, ctx, step.text, step.check == nil || step.check(ctx))
        case .CHECK_COUNT:
            name: string = step.conds[0].event
            passed: bool = EventCount(ctx, name) == step.conds[0].count
            playerCheck(player, ctx, "CheckCount" if passed else countMessage(name, step.conds[0].count, EventCount(ctx, name)), passed)
        case .AWAIT, .AWAIT_ANY:
            player.met = {}
            if !playerAwait(player, ctx, step) {
                player.active = true
                player.wait_left = step.frames if step.frames > 0 else AWAIT_FRAMES
            }
        case .NEVER, .ALWAYS:
            if !playerAddRule(player, step, ctx.events.mark) { playerCheck(player, ctx, "more than MAX_RULES Never and Always steps", false) }
        case .RANDOM:
            if step.frames > 0 {
                player.random_seed = RandomSeed if RandomSeed != 0 else step.seed
                player.random = rand.create_u64(player.random_seed)
                player.random_left = 0
                player.random_keep = 0
                player.active = true
                player.wait_left = step.frames - 1
                extra_delta += playerRandom(player, ctx, step, input)
            }
        }
    }

    input.pad_pressed = player.pad_now
    input.pad_down = player.pad_now
    input.keys_down = player.held_keys
    input.mouse_down = player.held_buttons
    input.touch = player.finger
    if player.finger { input.touch_count = 1 + int(player.second_down) }
    input.touch_second = player.second
    input.mouse_position = player.mouse_position
    input.mouse_delta = player.mouse_position - previous_position + extra_delta
    InputFromHeld(input, previous_keys, previous_buttons)
    logInput(player.log, ctx, input)
}

// A check is made: counted, logged, and written into the report when it failed
@(private)
playerCheck :: proc(player: ^Player, ctx: ^Context, message: string, passed: bool, counted: bool = true) {
    if counted { player.report.checks += 1 }
    if !passed {
        if player.report.failed < MAX_FAILURES { player.report.failures[player.report.failed] = {message = message, frame = ctx.frame} }
        player.report.failed += 1
        if player.random_seed != 0 { fmt.printfln("[DEMO TEST] frame %d failed after random input of seed %d (DEMO_SEED=%d plays it again)", ctx.frame, player.random_seed, player.random_seed) }
    }
    logCheck(player.log, ctx, message, passed)
}

// The Never and Always steps in force, at the start of every frame. One that breaks is reported once and dropped.
@(private)
playerRules :: proc(player: ^Player, ctx: ^Context) {
    for &rule, i in player.rules {
        if rule == nil { continue }
        broken: bool
        if rule.kind == .ALWAYS {
            broken = rule.check != nil && !rule.check(ctx)
        } else {
            record: ^EventRecord = eventFind(&ctx.events, rule.conds[0].event)
            broken = record != nil && record.history[(record.total - 1) % EVENT_HISTORY].sequence > player.rule_marks[i]
        }
        if broken {
            playerCheck(player, ctx, rule.text, false, counted = false)
            rule = nil
        }
    }
}

// Looks at what an Await waits for. True: done, and the events it used are behind the mark.
@(private)
playerAwait :: proc(player: ^Player, ctx: ^Context, step: ^Step) -> bool {
    latest: u32
    for i in 0 ..< step.cond_count {
        cond: ^Cond = &step.conds[i]
        if cond.check != nil {
            if i not_in player.met && cond.check(ctx) { player.met += {i} }
        } else if _, sequence := eventSince(&ctx.events, cond.event, cond.count, cond.min_value); sequence > 0 {
            player.met += {i}
            latest = max(latest, sequence)
        }
    }
    done: bool = player.met != {} if step.kind == .AWAIT_ANY else card(player.met) == step.cond_count
    if !done { return false }
    ctx.events.mark = max(ctx.events.mark, latest)
    player.report.checks += 1
    logCheck(player.log, ctx, "await", true)
    return true
}

// A press on a widget and a drag inside of it (a slider). The button is let go first when it is still down: a press is what widgets react to. Now and then it is
// the right button (a menu of its own) or pressed twice at one place (a double click).
@(private)
playerAim :: proc(player: ^Player, widget: Rect, random: runtime.Random_Generator) {
    if player.random_buttons != {} {
        if .LEFT in player.random_buttons && rand.float32(random) < 0.15 {
            player.random_again = true
            player.random_left = u32(1 + rand.int_max(3, random))
        }
        player.random_buttons = {}
        return
    }
    rect: Rect = widget
    // sometimes under it: the rows of an open Dropdown are there
    if rand.float32(random) < 0.25 { rect.y += rect.w * f32(1 + rand.int_max(6, random)) }
    player.random_buttons = {.RIGHT} if rand.float32(random) < 0.1 else {.LEFT}
    player.mouse_position = {rect.x + rand.float32(random) * rect.z, rect.y + rand.float32(random) * rect.w}
    player.random_target = {rect.x + rand.float32(random) * rect.z, rect.y + rand.float32(random) * rect.w}
    player.random_left = min(player.random_left, 8)
}

// The input of one frame of a RandomInput step: what it holds goes into the held keys and buttons, the movement of a captured mouse comes back
@(private)
playerRandom :: proc(player: ^Player, ctx: ^Context, step: ^Step, input: ^Input) -> (look: Vec2) {
    random: runtime.Random_Generator = rand.default_random_generator(&player.random)
    if player.random_left == 0 {
        if player.random_keep > 0 {
            player.random_keep -= 1
        } else {
            player.random_keys = {}
            for key in step.keys {
                // about a dozen of many keys at a time: all of a keyboard at once would be every shortcut in every frame
                if rand.float32(random) < min(0.35, 2.0 / f32(max(card(step.keys), 1))) { player.random_keys += {key} }
            }
            // now and then they stay for a second or two: walking somewhere takes that long, and keys that change three times a second go nowhere
            if rand.float32(random) < 0.1 { player.random_keep = u32(6 + rand.int_max(9, random)) }
        }
        player.random_left = u32(1 + rand.int_max(20, random))
        if step.click {
            widgets: []Rect = guiWidgets(ctx)
            aimed: []Rect = guiAimed(ctx)
            count: int = len(widgets) + len(aimed)
            // a widget is a small part of the screen: without aiming at them they are next to never pressed
            if player.random_again {
                player.random_again = false
                player.random_buttons = {.LEFT}
            } else if count > 0 && rand.float32(random) < 0.5 {
                pick: int = rand.int_max(count, random)
                playerAim(player, widgets[pick] if pick < len(widgets) else aimed[pick - len(widgets)], random)
            } else {
                player.random_buttons = {}
                if rand.float32(random) < 0.4 { player.random_buttons += {.LEFT} }
                if rand.float32(random) < 0.05 { player.random_buttons += {.RIGHT} }
                player.random_target = {rand.float32(random) * ctx.screen.x, rand.float32(random) * ctx.screen.y}
                // half of the time it is there at once (a click somewhere), else it moves there (a drag)
                if rand.float32(random) < 0.5 { player.mouse_position = player.random_target }
            }
        }
    }
    player.random_left -= 1
    player.held_keys = player.held_keys - step.keys + player.random_keys
    if step.click {
        player.mouse_position += (player.random_target - player.mouse_position) * 0.2
        player.held_buttons = player.held_buttons - {.LEFT, .RIGHT} + player.random_buttons
        if rand.float32(random) < 0.03 { input.mouse_wheel += rand.float32_range(-3, 3, random) }
        if rand.float32(random) < 0.03 {
            input.text[0] = u8(' ' + rand.int_max(95, random))
            input.text_count = 1
        }
    }
    if step.amount > 0 {
        look = {rand.float32_range(-step.amount, step.amount, random), rand.float32_range(-step.amount, step.amount, random)}
    }
    return
}
