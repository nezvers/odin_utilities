#+build !js
// Tests of the kit: the input player, the headless backend and the test runner, on a small demo of their own.
package demo_kit

import "core:fmt"
import "core:os"
import "core:slice"
import "core:sync"
import "core:strings"
import "core:testing"
import signal "../event_signals"
import "core:time"
import wait_for "../timed_wait"

@(private="file")
Toy :: struct {
    taps: int,
    held_frames: int,
    clicks: int,
    last_click: Vec2,
    wheel: f32,
    typed: [32]u8,
    typed_count: int,
    started: int,
    stopped: int,
    updates: int,
    texture: Texture,
}
@(private="file")
toy: Toy
// The tests that use the toy take this: the test runner runs tests on several threads, and they would count in the same toy
toy_lock: sync.Mutex

@(private="file")
toy_init :: proc(ctx: ^Context) {
    toy = {}
    toy.started = 1
}

@(private="file")
toy_update :: proc(ctx: ^Context) {
    toy.updates += 1
    if KeyPressed(&ctx.input, .SPACE) { toy.taps += 1 }
    if KeyDown(&ctx.input, .D) { toy.held_frames += 1 }
    if MousePressed(&ctx.input) {
        toy.clicks += 1
        toy.last_click = ctx.input.mouse_position
    }
    toy.wheel += ctx.input.mouse_wheel
    for character in InputText(&ctx.input) {
        if toy.typed_count < len(toy.typed) {
            toy.typed[toy.typed_count] = u8(character)
            toy.typed_count += 1
        }
    }
}

@(private="file")
toy_draw :: proc(ctx: ^Context) {
    DrawRect(ctx, {10, 10, 50, 50}, RED)
    DrawText(ctx, "toy", {20, 20}, 16, BLACK)
}

@(private="file")
toy_finit :: proc(ctx: ^Context) {
    toy.stopped += 1
}

@(private="file")
toy_script: []Step = {
    Wait(3),
    Check(proc(ctx: ^Context) -> bool { return toy.updates >= 3 && toy.taps == 0 }, "nothing pressed yet"),
    Tap(.SPACE),
    Tap(.SPACE),
    Check(proc(ctx: ^Context) -> bool { return toy.taps == 2 }, "two taps are two presses, not one held key"),
    Hold(.D, 10),
    Check(proc(ctx: ^Context) -> bool { return toy.held_frames == 10 }, "held for 10 frames"),
    Click({400, 300}),
    Check(proc(ctx: ^Context) -> bool { return toy.clicks == 1 && toy.last_click == Vec2{400, 300} }, "one click at the point"),
    Scroll(2),
    Scroll(-0.5),
    Type("hi"),
    Wait(1),
    Check(proc(ctx: ^Context) -> bool { return toy.wheel == 1.5 && string(toy.typed[:toy.typed_count]) == "hi" }, "wheel and text"),
    Drag({100, 100}, {200, 100}, 10),
    Check(proc(ctx: ^Context) -> bool { return toy.clicks == 2 }, "a drag starts with a press"),
}

@(private="file")
toy_demo :: proc() -> Demo {
    return {name = "toy", init = toy_init, finit = toy_finit, update = toy_update, draw = toy_draw, script = toy_script}
}

@(test)
test_a_script_plays_into_the_input_and_checks_pass :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_guard(&toy_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    report: Report = TestDemo(toy_demo(), &backend)
    for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
        testing.expectf(t, false, "check failed on frame %d: %s", failure.frame, failure.message)
    }
    testing.expect_value(t, report.failed, 0)
    testing.expect_value(t, report.checks, 6)
    testing.expect(t, report.finished)
    testing.expect(t, report.draw_calls >= report.frames * 2, "a frame drew the rectangle and the text")
    testing.expect_value(t, toy.started, 1)
    testing.expect_value(t, toy.stopped, 1)
}

@(test)
test_a_failing_check_is_reported_with_its_message :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    script: []Step = {
        Wait(2),
        Check(proc(ctx: ^Context) -> bool { return false }, "this one is wrong"),
        Check(proc(ctx: ^Context) -> bool { return true }, "this one is right"),
    }
    report: Report = TestDemo({name = "x", script = script}, &backend)
    testing.expect_value(t, report.checks, 2)
    testing.expect_value(t, report.failed, 1)
    testing.expect_value(t, report.failures[0].message, "this one is wrong")
}

@(test)
test_a_demo_without_a_script_is_a_smoke_test :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_guard(&toy_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    toy = {}
    report: Report = TestDemo({name = "smoke", update = toy_update, draw = toy_draw}, &backend)
    testing.expect_value(t, report.frames, SMOKE_TEST_FRAMES)
    testing.expect_value(t, toy.updates, SMOKE_TEST_FRAMES)
}

@(test)
test_a_script_that_never_ends_is_stopped :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    report: Report = TestDemo({name = "long", script = {Wait(1000)}}, &backend, 20)
    testing.expect(t, !report.finished)
    testing.expect_value(t, report.frames, 20)
}

@(test)
test_the_menu_switches_demos_by_click :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_guard(&toy_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    toy = {}
    demos: [2]Demo = {{name = "first", init = toy_init, finit = toy_finit}, {name = "second", update = toy_update}}
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    runner.fixed_delta = 1.0 / 60.0
    testing.expect(t, runner.show_menu)
    RunnerStep(&runner)
    testing.expect_value(t, toy.started, 1)
    RunnerSelect(&runner, 1)
    testing.expect_value(t, toy.stopped, 1)
    RunnerStep(&runner)
    testing.expect_value(t, runner.current, 1)
    testing.expect_value(t, toy.updates, 1)
    RunnerShutdown(&runner)
}

@(test)
test_the_menu_is_a_dropdown_that_opens_selects_and_closes :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_guard(&toy_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    toy = {}
    demos: [3]Demo = {{name = "first"}, {name = "second"}, {name = "third"}}
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    runner.fixed_delta = 1.0 / 60.0
    RunnerStep(&runner)
    click :: proc(runner: ^Runner, rect: Rect) {
        runner.ctx.input.mouse_position = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        runner.ctx.input.mouse_pressed = {.LEFT}
        runnerMenuInput(runner)
        runner.ctx.input.mouse_pressed = {}
    }
    testing.expect(t, !runner.menu_open, "closed: one box")
    runner.ctx.input.mouse_position = {runner.ctx.screen.x - 20, 20}
    testing.expect(t, menuHover(&runner), "the box takes the pointer")
    runner.ctx.input.mouse_position = {runner.ctx.screen.x - 20, 20 + 2 * (MENU_BUTTON_HEIGHT + 2)}
    testing.expect(t, !menuHover(&runner), "the rows are not there while it is closed")
    click(&runner, menuRect(&runner, -1))
    testing.expect(t, runner.menu_open)
    testing.expect(t, menuHover(&runner), "the open list takes the pointer")
    click(&runner, menuRect(&runner, 2))
    testing.expect(t, !runner.menu_open, "a choice closes the list")
    testing.expect_value(t, runner.current, 2)
    click(&runner, menuRect(&runner, -1))
    click(&runner, {10, 400, 10, 10})
    testing.expect(t, !runner.menu_open, "a click elsewhere closes it")
    testing.expect_value(t, runner.current, 2)
    RunnerShutdown(&runner)
}

@(test)
test_headless_backend_measures_text_and_reads_png_sizes :: proc(t: ^testing.T) {
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    ctx: Context = {backend = &backend}
    testing.expect_value(t, MeasureText(&ctx, "abcd", 10), Vec2{20, 10})
    png_header: [24]u8 = {0x89, 'P', 'N', 'G', 13, 10, 26, 10, 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 1, 0, 0, 0, 0, 128}
    texture: Texture = TextureLoad(&ctx, png_header[:])
    testing.expect_value(t, TextureSize(&ctx, texture), Vec2{256, 128})
    testing.expect_value(t, TextureSize(&ctx, TEXTURE_NONE), Vec2{})
}

@(test)
test_axis_keys_and_camera_helpers :: proc(t: ^testing.T) {
    input: Input = {keys_down = {.D}}
    testing.expect_value(t, AxisKeys(&input, .A, .D), 1)
    input.keys_down = {.A, .D}
    testing.expect_value(t, AxisKeys(&input, .A, .D), 0)
    camera: Camera = {target = {100, 100}, offset = {400, 300}, zoom = 2}
    testing.expect_value(t, CameraScreenToWorld(camera, {400, 300}), Vec2{100, 100})
    testing.expect_value(t, CameraWorldToScreen(camera, {110, 100}), Vec2{420, 300})
}

@(test)
test_png_round_trip_and_image_difference :: proc(t: ^testing.T) {
    width, height: int = 37, 5
    pixels: []u8 = make([]u8, width * height * 4)
    defer delete(pixels)
    for i in 0 ..< len(pixels) { pixels[i] = u8(i * 7) }
    path: string = "demo_kit_test_round_trip.png"
    defer os.remove(path)
    testing.expect(t, PngWrite(path, width, height, pixels))
    back, back_width, back_height, ok := PngRead(path)
    defer delete(back)
    testing.expect(t, ok)
    testing.expect_value(t, back_width, width)
    testing.expect_value(t, back_height, height)
    testing.expect(t, ok && slice.equal(back, pixels), "the pixels come back as they went in")

    other: []u8 = make([]u8, len(pixels))
    defer delete(other)
    copy(other, pixels)
    different, biggest := ImageDifference(pixels, other)
    testing.expect_value(t, different, 0)
    other[0] += 3                                   // under the tolerance
    other[8] += 100                                 // a pixel that differs
    other[15] -= 100                                // alpha: nobody sees it
    different, biggest = ImageDifference(pixels, other)
    testing.expect_value(t, different, 1)
    testing.expect_value(t, biggest, 100)
}

@(test)
test_a_small_spot_that_changed_clearly_fails_a_picture_and_a_moved_line_does_not :: proc(t: ^testing.T) {
    width, height: int = 203, 101                   // neither is a multiple of the square
    golden: []u8 = make([]u8, width * height * 4)
    defer delete(golden)
    picture: []u8 = make([]u8, len(golden))
    defer delete(picture)
    paint :: proc(picture: []u8, width: int, x0, y0, x1, y1: int, value: u8) {
        for y in y0 ..< y1 {
            for x in x0 ..< x1 { picture[(y * width + x) * 4 + 1] = value }
        }
    }
    MAX_BAD :: f32(0.01)                            // about 205 pixels: none of the changes below reaches it
    defer free_all(context.temp_allocator)

    // a filled square
    paint(picture, width, 50, 30, 58, 38, 200)
    difference: CaptureDifference = captureDifference(picture, golden, width, height, nil, MAX_BAD)
    testing.expect(t, difference.bad, "a spot of 8 x 8 pixels")
    testing.expect_value(t, difference.different, 64)
    testing.expect_value(t, [3]int{difference.spot, difference.spot_x, difference.spot_y}, [3]int{64, 50, 30})
    testing.expect(t, captureSpotText(difference) != "")

    // the same square a little lighter: under the tolerance of a spot
    paint(picture, width, 50, 30, 58, 38, 60)
    testing.expect(t, !captureDifference(picture, golden, width, height, nil, MAX_BAD).bad, "a faint change")

    // a line that rounds to the next pixel: two rows change, all along the picture's width
    paint(picture, width, 50, 30, 58, 38, 0)
    paint(picture, width, 10, 60, 110, 62, 255)
    difference = captureDifference(picture, golden, width, height, nil, MAX_BAD)
    testing.expect_value(t, difference.spot, 16)
    testing.expect(t, !difference.bad, "a moved line")
    testing.expect_value(t, captureSpotText(difference), "")

    // the last pixels of a picture count as well
    paint(picture, width, 10, 60, 110, 62, 0)
    paint(picture, width, width - 7, height - 7, width, height, 255)
    pixels, x, y := ImageSpot(picture, golden, width, height)
    testing.expect_value(t, pixels, 49)
    testing.expect_value(t, x, 195)
    testing.expect_value(t, y, 93)
}

@(test)
test_capture_is_skipped_on_the_headless_backend :: proc(t: ^testing.T) {
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    ctx: Context = {backend = &backend}
    _, _, _, ok := CaptureFrame(&ctx)
    testing.expect(t, !ok)
}

@(test)
test_a_display_is_found_by_a_part_of_its_name_without_regard_to_case :: proc(t: ^testing.T) {
    testing.expect(t, DisplayMatches("Acme X270", "x27"))
    testing.expect(t, DisplayMatches("Acme X270", "ACME"))
    testing.expect(t, DisplayMatches("UV320K", "uv320k"))
    testing.expect(t, !DisplayMatches("UV320K", "acme"))
    testing.expect(t, DisplayMatches("anything", ""), "an empty request matches")
}

@(test)
test_the_rectangle_of_a_display_comes_from_the_environment :: proc(t: ^testing.T) {
    os.set_env(DISPLAY_RECT_ENV, "3840,1065,1920,1080")
    rect, ok := DisplayRect()
    testing.expect(t, ok)
    testing.expect_value(t, rect, [4]int{3840, 1065, 1920, 1080})
    os.set_env(DISPLAY_RECT_ENV, "3840, 1065, 1920")
    _, ok = DisplayRect()
    testing.expect(t, !ok, "three numbers are not a rectangle")
    os.set_env(DISPLAY_RECT_ENV, "a,b,c,d")
    _, ok = DisplayRect()
    testing.expect(t, !ok)
    os.unset_env(DISPLAY_RECT_ENV)
    _, ok = DisplayRect()
    testing.expect(t, !ok)
}

@(test)
test_a_mask_keeps_the_pixels_inside_of_the_frames_and_clears_the_rest :: proc(t: ^testing.T) {
    width, height: int = 8, 6
    picture: []u8 = make([]u8, width * height * 4)
    defer delete(picture)
    for i in 0 ..< len(picture) { picture[i] = u8(1 + i % 200) }
    frames: [2]Rect = {{1, 1, 2, 2}, {6.5, 4.2, 10, 10}}                  // the second one reaches past the picture and starts between pixels
    masked: []u8 = CaptureMask(picture, width, height, frames[:])
    defer delete(masked)
    inside :: proc(x: int, y: int) -> bool {
        return (x >= 1 && x < 3 && y >= 1 && y < 3) || (x >= 6 && x < 8 && y >= 4 && y < 6)
    }
    for y in 0 ..< height {
        for x in 0 ..< width {
            at: int = (y * width + x) * 4
            same: bool = masked[at] == picture[at] && masked[at + 3] == picture[at + 3]
            cleared: bool = masked[at] == 0 && masked[at + 1] == 0 && masked[at + 2] == 0 && masked[at + 3] == 0
            testing.expectf(t, same if inside(x, y) else cleared, "pixel %d, %d", x, y)
        }
    }
    // a pixel that differs outside of the frames does not count, one inside does, however small the part of the picture
    changed: []u8 = make([]u8, len(picture))
    defer delete(changed)
    copy(changed, picture)
    changed[(0 * width + 0) * 4] += 100
    other: []u8 = CaptureMask(changed, width, height, frames[:])
    defer delete(other)
    different, _ := ImageDifference(masked, other)
    testing.expect_value(t, different, 0)
    changed[(1 * width + 1) * 4] += 100
    other = CaptureMask(changed, width, height, frames[:])
    different, _ = ImageDifference(masked, other)
    testing.expect_value(t, different, 1)
    // the step takes at most CAPTURE_FRAMES of them
    step: Step = CaptureIn("x", {{0, 0, 1, 1}, {1, 1, 1, 1}, {2, 2, 1, 1}, {3, 3, 1, 1}, {4, 4, 1, 1}})
    testing.expect_value(t, step.mask_count, CAPTURE_FRAMES)
}

@(test)
test_the_log_of_a_run_has_the_steps_the_input_and_the_reactions_with_their_timing :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    target: Vec2 = {50, 60}
    script: []Step = {
        Wait(2),
        MoveTo({10, 20}),
        ClickAt(&target),
        Wait(3),
        Check(proc(ctx: ^Context) -> bool { return true }, "the click happened"),
        Check(proc(ctx: ^Context) -> bool { return false }, "this one fails"),
        Tap(.SPACE),
        Type("ab"),
        Wait(1),
    }
    demo: Demo = {name = "logged", script = script, draw = proc(ctx: ^Context) { LogNote(ctx, "drew frame %d", ctx.frame) }}
    lines: [dynamic]u8
    defer delete(lines)
    log: Log
    LogToBuffer(&log, &lines, LOG_ALL_KINDS)
    report: Report = TestDemo(demo, &backend, log = &log)
    text: string = string(lines[:])
    testing.expect_value(t, report.failed, 1)
    contains :: proc(t: ^testing.T, text: string, part: string) {
        testing.expectf(t, strings.contains(text, part), "the log has %q", part)
    }
    contains(t, text, "demo \"logged\" starts: 9 steps")
    contains(t, text, "INPUT     step 1 MOUSE_MOVE to (10.0, 20.0)")
    contains(t, text, "step 2 MOUSE_CLICK LEFT at (50.0, 60.0)")      // the target is read when the step runs
    contains(t, text, "mouse -> (50.0, 60.0)")
    contains(t, text, "LEFT down")
    contains(t, text, "LEFT up")
    contains(t, text, "REACTION  check PASS \"the click happened\"")
    contains(t, text, "REACTION  check FAIL \"this one fails\"")
    contains(t, text, "frames, ")                                      // the distance from the last input, in frames and in seconds
    contains(t, text, "key SPACE down")
    contains(t, text, "text \"ab\"")
    contains(t, text, "drew frame 0")                                  // a note of the demo
    contains(t, text, "FRAME     drew ")
    contains(t, text, "demo \"logged\" ends: 2 checks, 1 failed")
    // only the trace of the simulator: no reactions, no frames
    clear(&lines)
    LogToBuffer(&log, &lines, {.INPUT})
    TestDemo(demo, &backend, log = &log)
    text = string(lines[:])
    contains(t, text, "MOUSE_CLICK")
    testing.expect(t, !strings.contains(text, "REACTION") && !strings.contains(text, "FRAME  "), "input only")
    // the time of the lines is the simulated one: the same on every run
    first_run: string = strings.clone(text)
    defer delete(first_run)
    clear(&lines)
    LogToBuffer(&log, &lines, {.INPUT})
    TestDemo(demo, &backend, log = &log)
    testing.expect_value(t, string(lines[:]), first_run)
    // the kinds are read from a text
    testing.expect_value(t, LogKindsParse("input, Reaction"), LogKinds{.INPUT, .REACTION})
    testing.expect_value(t, LogKindsParse("all"), LOG_ALL_KINDS)
    testing.expect_value(t, LogKindsParse("nothing"), LogKinds{})
}

@(test)
test_the_log_goes_to_a_file_with_the_wall_clock_in_every_line :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    path: string = "demo_kit_log_test.log"
    defer os.remove(path)
    log: Log
    testing.expect(t, LogOpen(&log, path, {.INPUT, .REACTION}))
    script: []Step = {MoveTo({1, 2}), Wait(1), Check(proc(ctx: ^Context) -> bool { return true }, "fine")}
    TestDemo({name = "to file", script = script}, &backend, log = &log)
    LogClose(&log)
    data, err := os.read_entire_file(path, context.temp_allocator)
    testing.expect(t, err == nil)
    text: string = string(data)
    testing.expect(t, strings.contains(text, " ms]  INPUT") && strings.contains(text, "+"), "the wall clock is in the bracket")
    testing.expect(t, strings.contains(text, "check PASS \"fine\""))
    testing.expect(t, !LogOpen(&log, "no_such_folder_for_the_log/x.log"), "a file that cannot be made is refused")
}

// ---- the text field and the clipboard ----------------------------------------------------------------------------------------------------------------------

@(private = "file")
Field :: struct {
    buffer: [32]u8,
    length: int,
    focused: bool,
    submitted: int,
}
@(private = "file")
field: Field
field_lock: sync.Mutex

@(private = "file")
field_script: []Step = {
    Wait(2),
    Type("ab"),                                         // not focused yet: nothing is typed into the field
    Wait(2),
    Check(proc(ctx: ^Context) -> bool { return field.length == 0 && !field.focused }, "a field that is not focused takes no text"),
    Click({100, 34}),
    Type("hello"),
    Wait(2),
    Check(proc(ctx: ^Context) -> bool { return field.focused && string(field.buffer[:field.length]) == "hello" }, "a click focuses it and typing adds the letters"),
    Tap(.BACKSPACE),
    Wait(2),
    Check(proc(ctx: ^Context) -> bool { return string(field.buffer[:field.length]) == "hell" }, "backspace removes the last one"),
    Check(proc(ctx: ^Context) -> bool { ClipboardSet(ctx, "XY\nsecond line"); return true }, "the clipboard takes text"),
    KeyDownStep(.LEFT_CTRL),
    Tap(.V),
    KeyUpStep(.LEFT_CTRL),
    Wait(2),
    Check(proc(ctx: ^Context) -> bool { return string(field.buffer[:field.length]) == "hellXY" }, "ctrl+v pastes the first line of the clipboard"),
    Tap(.ENTER),
    Wait(2),
    Check(proc(ctx: ^Context) -> bool { return field.submitted == 1 }, "enter submits"),
    Click({600, 300}),
    Wait(2),
    Check(proc(ctx: ^Context) -> bool { return !field.focused }, "a click elsewhere takes the focus away"),
}

@(private = "file")
field_demo: Demo = {
    name = "field",
    init = proc(ctx: ^Context) { field = {} },
    draw = proc(ctx: ^Context) {
        if TextField(ctx, {20, 20, 200, 28}, field.buffer[:], &field.length, &field.focused, "name") { field.submitted += 1 }
    },
    script = field_script,
}

@(test)
test_a_text_field_takes_typing_and_pastes :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_lock(&field_lock)
    defer sync.mutex_unlock(&field_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    report: Report = TestDemo(field_demo, &backend)
    for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
        testing.expectf(t, false, "frame %d: %s", failure.frame, failure.message)
    }
    testing.expect(t, report.finished)
}

// ---- the keyboard on the gui widgets ------------------------------------------------------------------------------------------------------------------------

@(private = "file")
Keys :: struct {
    clicks: int,
    demo_space: int,                // Space seen by the demo itself, which asks ctx.ui_focus first
    demo_space_ignoring_focus: int, // and by a demo that does not ask
    toggled: bool,
    volume: f32,
}
@(private = "file")
keys: Keys
// Every test that runs a demo or steps a runner takes this: the gui keeps its state (focus, blocked mouse) in globals, and tests run at the same time
keys_lock: sync.Mutex

@(private = "file")
keys_script: []Step = {
    Wait(3),
    Tap(.SPACE), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.clicks == 0 && !keys.toggled && keys.demo_space == 1 }, "Space does nothing while no widget has the focus, the demo gets it"),
    Tap(.TAB), Wait(2),
    Tap(.SPACE), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.clicks == 1 }, "Tab focuses the first widget (the button), Space presses it"),
    Check(proc(ctx: ^Context) -> bool { return keys.demo_space == 1 && keys.demo_space_ignoring_focus == 2 }, "the demo that asks ctx.ui_focus does not see that Space: it was for the button"),
    Tap(.TAB), Wait(2),
    Tap(.ENTER), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.toggled && keys.clicks == 1 }, "Tab goes to the toggle, Enter flips it"),
    Tap(.TAB), Wait(2),
    Tap(.RIGHT), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.volume > 0.49 && keys.volume < 0.56 }, "Tab goes to the slider, Right moves it by a twentieth"),
    Tap(.TAB), Wait(2),
    Tap(.SPACE), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.clicks == 2 }, "Tab after the last widget comes round to the first"),
    KeyDownStep(.LEFT_SHIFT), Tap(.TAB), KeyUpStep(.LEFT_SHIFT), Wait(2),
    Tap(.RIGHT), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.volume > 0.54 && keys.volume < 0.61 }, "Shift+Tab goes back to the slider"),
    Click({20, 20 + 14}), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.clicks == 3 }, "a click presses a button"),
    Tap(.SPACE), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.clicks == 3 }, "and takes the focus away: Space does not press it again (a game jumps on Space)"),
    Check(proc(ctx: ^Context) -> bool { return keys.demo_space == 2 }, "and the demo gets that Space"),
    Tap(.TAB), Wait(2),
    Tap(.SPACE), Wait(2),
    Check(proc(ctx: ^Context) -> bool { return keys.clicks == 4 }, "Tab starts again at the first widget"),
}

@(private = "file")
keys_demo: Demo = {
    name = "keys",
    init = proc(ctx: ^Context) { keys = {volume = 0.5} },
    update = proc(ctx: ^Context) {
        if KeyPressed(&ctx.input, .SPACE) { keys.demo_space_ignoring_focus += 1 }
        if !ctx.ui_focus && KeyPressed(&ctx.input, .SPACE) { keys.demo_space += 1 }
    },
    draw = proc(ctx: ^Context) {
        if Button(ctx, {20, 20, 100, 28}, "Go") { keys.clicks += 1 }
        Toggle(ctx, {20, 60, 100, 28}, "On", &keys.toggled)
        Slider(ctx, {20, 100, 300, 28}, "Volume", &keys.volume, 0, 1)
    },
    script = keys_script,
}

@(test)
test_the_gui_widgets_take_tab_space_enter_and_arrows :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    report: Report = TestDemo(keys_demo, &backend)
    for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
        testing.expectf(t, false, "frame %d: %s", failure.frame, failure.message)
    }
    testing.expect(t, report.finished)
}

// Two demos that draw a button each: the runner switches between them with PageDown/PageUp, a focused widget owns the keyboard and the switch waits
@(private = "file")
menu_demo_a: Demo = {name = "a", draw = proc(ctx: ^Context) { Button(ctx, {20, 20, 100, 28}, "A") }}
@(private = "file")
menu_demo_b: Demo = {name = "b", draw = proc(ctx: ^Context) { Button(ctx, {20, 20, 100, 28}, "B") }}

@(test)
test_a_small_window_shows_the_demo_shrunk_with_the_mouse_mapped_back :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    fit: Rect = {174, 0, 1100, 620}
    _, needed := FitView(fit, {1280, 720})
    testing.expect(t, !needed, "a window that holds everything is left alone")
    _, needed = FitView({}, {100, 100})
    testing.expect(t, !needed, "a demo without `fit` is never shrunk")
    view, shrunk := FitView(fit, {550, 1000})
    testing.expect(t, shrunk)
    testing.expect_value(t, view.zoom, 0.5)
    testing.expect_value(t, view.target, Vec2{174, 0})
    view, shrunk = FitView(fit, {1200, 800})
    testing.expect(t, shrunk && view.zoom == 1, "wide enough without the left margin: only moved, never magnified")

    // a click in the window arrives where the thing is in the demo
    @(static) seen_mouse, seen_screen: Vec2
    demos: [1]Demo = {{name = "fit", fit = fit, update = proc(ctx: ^Context) { seen_mouse, seen_screen = ctx.input.mouse_position, ctx.screen }}}
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state, {550, 1000})
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    runner.ctx.input.mouse_position = {100, 50}
    RunnerStep(&runner)
    testing.expect_value(t, seen_mouse, Vec2{374, 100})
    testing.expect_value(t, seen_screen, Vec2{1274, 2000})
    testing.expect_value(t, runner.ctx.input.mouse_position, Vec2{100, 50})
}

@(test)
test_the_demo_menu_keys_wait_while_a_widget_has_the_focus :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    demos: [2]Demo = {menu_demo_a, menu_demo_b}
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    runner.fixed_delta = 1.0 / 60.0
    // one frame with the given keys down for a moment (the input is the caller's in a headless run), the mouse far from the menu and the buttons
    step :: proc(runner: ^Runner, keys: bit_set[Key; u128], mouse: bool = false) {
        runner.ctx.input.mouse_position = {600, 500}
        runner.ctx.input.keys_pressed = keys
        runner.ctx.input.keys_down = keys
        runner.ctx.input.mouse_pressed = {.LEFT} if mouse else {}
        runner.ctx.input.mouse_down = {.LEFT} if mouse else {}
        RunnerStep(runner)
        free_all(context.temp_allocator)
    }
    for _ in 0 ..< 3 { step(&runner, {}) }

    // a click on an empty place drops a focus that another test may have left behind (the gui state is global)
    step(&runner, {}, true)
    step(&runner, {})
    testing.expect(t, !runner.ctx.ui_focus, "no widget has the focus")
    step(&runner, {.PAGE_DOWN})
    testing.expect_value(t, runner.current, 1)                      // PageDown switches to the next demo
    step(&runner, {})
    step(&runner, {.PAGE_UP})
    testing.expect_value(t, runner.current, 0)                      // and PageUp back

    // Tab puts the focus on the button: the keyboard is the widget's, the menu keys wait
    step(&runner, {})
    step(&runner, {.TAB})
    step(&runner, {})
    testing.expect(t, runner.ctx.ui_focus, "Tab focused the button")
    step(&runner, {.PAGE_DOWN})
    testing.expect_value(t, runner.current, 0)
    step(&runner, {})
    step(&runner, {.PAGE_UP})
    testing.expect_value(t, runner.current, 0)

    // a gui of another library says so with ui_focus_external: the same
    step(&runner, {}, true)
    step(&runner, {})
    runner.ctx.ui_focus_external = true
    step(&runner, {.PAGE_DOWN})
    testing.expect_value(t, runner.current, 0)
    testing.expect(t, runner.ctx.ui_focus, "an external focus counts")
    runner.ctx.ui_focus_external = false
    step(&runner, {})
    testing.expect(t, !runner.ctx.ui_focus)

    // a mouse press drops the focus and the keys switch again
    step(&runner, {}, true)
    step(&runner, {})
    testing.expect(t, !runner.ctx.ui_focus, "a click drops the focus")
    step(&runner, {.PAGE_DOWN})
    testing.expect_value(t, runner.current, 1)
    RunnerShutdown(&runner)
}

@(test)
test_a_held_key_repeats_after_a_delay_like_a_keyboard :: proc(t: ^testing.T) {
    state: KeyRepeatState
    input: Input
    dt: f32 = 1.0 / 60.0
    repeats: int
    first_repeat_at: f32 = -1
    elapsed: f32
    // frame 0: the key goes down
    input.keys_down, input.keys_pressed = {.BACKSPACE}, {.BACKSPACE}
    InputRepeat(&input, &state, dt)
    testing.expect(t, .BACKSPACE in input.keys_repeat, "the press counts")
    // held for 2 seconds
    input.keys_pressed = {}
    for _ in 0 ..< 120 {
        elapsed += dt
        InputRepeat(&input, &state, dt)
        if .BACKSPACE in input.keys_repeat {
            repeats += 1
            if first_repeat_at < 0 { first_repeat_at = elapsed }
        }
    }
    testing.expect(t, first_repeat_at >= KEY_REPEAT_DELAY - dt && first_repeat_at <= KEY_REPEAT_DELAY + 2 * dt, "nothing before the delay, then the first repeat")
    // (2 - 0.4) s at 25 a second: about 40, the frames are 1/60 so the rate is a little under
    testing.expect(t, repeats >= 30 && repeats <= 42, "the repeats come at the rate of a keyboard")
    // letting go stops it and the next press starts the delay again
    input.keys_down = {}
    InputRepeat(&input, &state, dt)
    testing.expect(t, input.keys_repeat == {}, "no repeat after release")
    input.keys_down, input.keys_pressed = {.BACKSPACE}, {.BACKSPACE}
    InputRepeat(&input, &state, dt)
    input.keys_pressed = {}
    for _ in 0 ..< 20 { InputRepeat(&input, &state, dt) }             // 0.33 s
    testing.expect(t, .BACKSPACE not_in input.keys_repeat, "a new press waits for the delay again")
}

@(test)
test_keys_repeat_on_their_own_and_a_long_frame_does_not_burst :: proc(t: ^testing.T) {
    state: KeyRepeatState
    input: Input
    input.keys_down, input.keys_pressed = {.LEFT, .A}, {.LEFT, .A}
    InputRepeat(&input, &state, 0.016)
    input.keys_pressed = {}
    // A is let go, LEFT goes on: separate timers
    input.keys_down = {.LEFT}
    InputRepeat(&input, &state, 0.5)                                   // one frame of half a second (the window was dragged)
    testing.expect(t, .LEFT in input.keys_repeat, "it repeats after the delay")
    testing.expect(t, .A not_in input.keys_repeat, "the key that was let go does not")
    InputRepeat(&input, &state, 0.016)
    testing.expect(t, .LEFT not_in input.keys_repeat, "and the next frame is not another repeat: one repeat per frame at most, no burst")
    // the game's own sets are not changed by the repeat
    input.keys_pressed = {}
    testing.expect(t, KeyRepeated(&input, .LEFT) == (.LEFT in input.keys_repeat))
}

@(private = "file")
until_frame: int                  // the frame of the last step that noted it (a test reads it)
@(private = "file")
until_start: time.Tick            // when the condition that never comes was looked at for the first time

@(test)
test_wait_until_goes_on_when_the_condition_is_true_and_reports_when_it_is_not :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_guard(&toy_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    toy = {}
    until_start = {}
    script: []Step = {
        Wait(2),
        // true after 40 updates: the script waits for it, however long that takes in frames
        WaitUntil(proc(ctx: ^Context) -> bool { return toy.updates >= 40 }, "forty updates came", 30),
        Check(proc(ctx: ^Context) -> bool { until_frame = ctx.frame; return toy.updates >= 40 }, "and the script went on after it"),
        // already true: no frame is spent on it (the next check is in the same frame)
        WaitUntil(proc(ctx: ^Context) -> bool { return true }, "true already", 30),
        Check(proc(ctx: ^Context) -> bool { return ctx.frame == until_frame }, "no frame was used"),
        // never true: the report says what was waited for, after the REAL time it was given (not a number of frames), and the script goes on
        WaitUntil(proc(ctx: ^Context) -> bool { if until_start == {} { until_start = time.tick_now() }; return false }, "this never happens", 0.2),
        Check(proc(ctx: ^Context) -> bool { return time.duration_seconds(time.tick_since(until_start)) >= 0.2 * TimeScale - 0.001 }, "it waited the time it was given"),
        Check(proc(ctx: ^Context) -> bool { return true }, "the script went on after the timeout"),
    }
    report: Report = TestDemo({name = "until", init = toy_init, update = toy_update, draw = toy_draw, script = script}, &backend)
    testing.expect_value(t, report.failed, 1)
    testing.expect_value(t, report.failures[0].message, "this never happens")
    testing.expect_value(t, report.checks, 7)                 // every step that decides counts: 4 checks and the 3 waits for a condition
    testing.expect(t, report.finished)
}

// The thing waited for happens on another clock than the frames: a thread that sets a flag after some real time. A fixed Wait is right or wrong by luck, WaitUntil is right.
@(private = "file", thread_local)
other_clock_done: bool

@(test)
test_wait_until_waits_for_something_that_happens_on_another_clock :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    sync.mutex_guard(&toy_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    toy = {}
    other_clock_done = false
    start: time.Tick = time.tick_now()
    script: []Step = {
        // the "server": ready 150 ms of real time after the first frame (each frame of the toy is fast, so this is many frames or few depending on the computer)
        WaitUntil(proc(ctx: ^Context) -> bool {
            @(static) started: time.Tick
            if started == {} { started = time.tick_now() }
            time.sleep(time.Millisecond)                            // a frame that takes real time, as a demo that talks to a network does
            return time.duration_milliseconds(time.tick_since(started)) >= 150
        }, "the other clock ran out", 30),
        Check(proc(ctx: ^Context) -> bool { return true }, "and the script went on"),
    }
    report: Report = TestDemo({name = "clock", init = toy_init, update = toy_update, draw = toy_draw, script = script}, &backend)
    testing.expect_value(t, report.failed, 0)
    testing.expect(t, report.finished)
    testing.expect(t, time.duration_milliseconds(time.tick_since(start)) >= 150, "it really waited for the real time")
}

@(test)
test_the_time_scale_comes_from_the_environment_of_the_program :: proc(t: ^testing.T) {
    testing.expect_value(t, TimeScale, wait_for.Scale())
    testing.expect(t, TimeScale >= 1)
}

// ---- the dropdown -------------------------------------------------------------------------------------------------------------------------------------------

@(private = "file")
Choice :: struct {
    selected: int,
    open: bool,
    under: int,                     // presses of a button that lies under the open list
}
@(private = "file")
choice: Choice
@(private = "file")
choice_items: [3]string = {"one", "two", "three"}

@(private = "file")
choice_demo: Demo = {
    name = "dropdown",
    init = proc(ctx: ^Context) { choice = {} },
    draw = proc(ctx: ^Context) {
        if Button(ctx, {20, 60, 200, 24}, "under the list") { choice.under += 1 }
        Dropdown(ctx, {20, 20, 200, 24}, choice_items[:], &choice.selected, &choice.open)
    },
    script = {
        Wait(3),
        Click({100, 32}), Wait(2),
        Check(proc(ctx: ^Context) -> bool { return choice.open && choice.selected == 0 }, "a click on the button opens the list"),
        Click({100, 44 + 24 + 12}), Wait(2),
        Check(proc(ctx: ^Context) -> bool { return !choice.open && choice.selected == 1 }, "a click on an item chooses it and closes the list"),
        Check(proc(ctx: ^Context) -> bool { return choice.under == 0 }, "the button under the list did not get that click"),
        Click({100, 72}), Wait(2),
        Check(proc(ctx: ^Context) -> bool { return choice.under == 1 }, "with the list closed the button reacts again"),
        Click({100, 32}), Wait(2),
        Click({600, 400}), Wait(2),
        Check(proc(ctx: ^Context) -> bool { return !choice.open && choice.selected == 1 }, "a click elsewhere closes the list and keeps the choice"),
        Click({100, 32}), Wait(2),
        Tap(.ESCAPE), Wait(2),
        Check(proc(ctx: ^Context) -> bool { return !choice.open }, "Escape closes the list"),
    },
}

@(test)
test_a_dropdown_opens_chooses_and_blocks_what_is_under_its_list :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    report: Report = TestDemo(choice_demo, &backend)
    for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
        testing.expectf(t, false, "frame %d: %s", failure.frame, failure.message)
    }
    testing.expect(t, report.finished)
}

@(test)
test_unloaded_textures_make_room_for_new_ones :: proc(t: ^testing.T) {
    backend: Backend
    state: ^HeadlessState = new(HeadlessState)
    defer free(state)
    HeadlessInit(&backend, state)
    pixels: [4]u8
    kept: Texture = backend.texture_from_pixels(&backend, 1, 1, pixels[:])
    last: Texture
    for _ in 0 ..< 10 * HEADLESS_TEXTURES {       // a demo that makes a new picture per render
        next: Texture = backend.texture_from_pixels(&backend, 2, 3, pixels[:])
        testing.expect(t, next != TEXTURE_NONE && next != kept)
        if next == TEXTURE_NONE { return }
        if last != TEXTURE_NONE { backend.texture_unload(&backend, last) }
        last = next
    }
}

@(test)
test_a_queue_plays_every_demo_a_few_frames_at_a_time :: proc(t: ^testing.T) {
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    demos: []Demo = {
        {name = "passes", script = {Wait(5), Check(proc(ctx: ^Context) -> bool { return true }, "true")}},
        {name = "smoke"},
        {name = "fails", script = {Check(proc(ctx: ^Context) -> bool { return false }, "the queue test expects this one to fail")}},
    }
    queue: ^TestQueue = new(TestQueue)
    defer free(queue)
    calls: int
    for !TestQueueStep(queue, demos, &backend, 4) && calls < 1000 { calls += 1 }
    testing.expect_value(t, queue.index, len(demos))
    testing.expect_value(t, queue.failed, 1)
    testing.expect(t, calls >= SMOKE_TEST_FRAMES / 4)        // no call played more than it was allowed
    testing.expect(t, TestQueueStep(queue, demos, &backend))  // done stays done
}

// In a window Escape closes the program only when the demo had no use for it
@(test)
test_escape_closes_a_window_only_when_the_demo_did_not_use_it :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    @(static) open, left, uses_gui: bool
    open, left, uses_gui = true, true, false
    demos: [1]Demo = {{name = "escape", draw = proc(ctx: ^Context) {
        @(static) choice: int
        items: [2]string = {"one", "two"}
        if uses_gui { ctx.escape_left = &left }
        Dropdown(ctx, {20, 20, 100, 28}, items[:], &choice, &open)
    }}}
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    backend.headless = false                                        // as a window
    runner.escape_exits = true
    escape :: proc(runner: ^Runner) -> bool {
        runner.ctx.input.keys_pressed, runner.ctx.input.keys_down = {.ESCAPE}, {.ESCAPE}
        running: bool = RunnerStep(runner)
        runner.ctx.input.keys_pressed, runner.ctx.input.keys_down = {}, {}
        return running
    }
    testing.expect(t, escape(&runner), "it closed the list")
    testing.expect(t, !open)
    testing.expect(t, !escape(&runner), "nothing to close any more: the window closes")
    uses_gui, left = true, false
    testing.expect(t, escape(&runner), "the gui used it")
    left = true
    testing.expect(t, !escape(&runner))
}

// The close button ends the program, unless the demo says no: the next request asks again
@(test)
test_a_demo_can_keep_its_window_open :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    @(static) asked: int
    asked = 0
    demos: [1]Demo = {{name = "close", closing = proc(ctx: ^Context) -> bool { asked += 1; return asked > 2 }}}
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    close :: proc(runner: ^Runner) -> bool {
        runner.ctx.input.close = true
        running: bool = RunnerStep(runner)
        runner.ctx.input.close = false
        return running
    }
    testing.expect(t, close(&runner))
    testing.expect(t, RunnerStep(&runner))
    testing.expect_value(t, asked, 1)
    testing.expect(t, close(&runner))
    testing.expect(t, !close(&runner))
    demos[0].closing = nil
    testing.expect(t, !close(&runner), "without a question it closes")
}

// ------------------------------------------------------------------------------------------------------------------------
// Events, rules and random input

// the toy keeps its state in globals and tests run side by side: one at a time
@(private="file")
event_toy_lock: sync.Mutex
@(private="file")
event_toy_held: int
@(private="file")
event_toy_trace: u64            // the input of every frame folded into a number
@(private="file")
event_toy_signal: signal.Signal(f32, 2, 1, FORWARD_BOUND)

// A toy that says "a" and "b" when those keys are pressed, "far" once D was held for 10 frames, and announces S through a signal
@(private="file")
eventToy :: proc(script: []Step) -> Demo {
    return {
        name = "events",
        script = script,
        init = proc(ctx: ^Context) {
            event_toy_held, event_toy_trace = 0, 0
            event_toy_signal = {}
            Forward(ctx, &event_toy_signal, "signalled")
        },
        update = proc(ctx: ^Context) {
            if KeyPressed(&ctx.input, .A) { Emit(ctx, "a", 1) }
            if KeyPressed(&ctx.input, .B) { Emit(ctx, "b", 2) }
            if KeyPressed(&ctx.input, .S) { signal.SignalEmit(&event_toy_signal, 7) }
            if KeyDown(&ctx.input, .D) {
                event_toy_held += 1
                if event_toy_held == 10 { Emit(ctx, "far") }
            }
            for key in Key {
                if KeyDown(&ctx.input, key) { event_toy_trace = event_toy_trace * 31 + u64(key) + u64(ctx.frame) }
            }
            event_toy_trace += u64(i64(ctx.input.mouse_delta.x * 100))
        },
    }
}

@(private="file")
runEventToy :: proc(script: []Step) -> Report {
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    return TestDemo(eventToy(script), &backend)
}

@(test)
test_an_await_sees_what_happened_since_the_last_press :: proc(t: ^testing.T) {
    sync.guard(&event_toy_lock)
    // during a hold, in any order, any of them, from a signal, with a value
    report: Report = runEventToy({
        Hold(.D, 20),
        Await(On("far")),
        Tap(.B),
        Tap(.A),
        Check(proc(ctx: ^Context) -> bool { return EventCount(ctx, "b") == 1 && Happened(ctx, "b") == 0 && Happened(ctx, "a") == 1 }, "b is before the last press"),
        KeyDownStep(.A),
        KeyDownStep(.B),
        Await(On("b", min_value = 2), On("a"), When(proc(ctx: ^Context) -> bool { return true })),
        KeyUpStep(.A),
        KeyUpStep(.B),
        Wait(1),
        KeyDownStep(.S),
        AwaitAny(On("never"), On("signalled", min_value = 7)),
    })
    testing.expectf(t, report.failed == 0 && report.finished, "%d failed: %s", report.failed, report.failures[0].message)

    // what came before the last press is not seen, and an Await that is done uses up what it saw
    report = runEventToy({
        Tap(.A),
        Tap(.B),
        Within(Await(On("a")), 5),
        Tap(.A),
        Await(On("a")),
        Within(Await(On("a")), 5),
    })
    testing.expectf(t, report.failed == 2 && report.finished, "%d failed", report.failed)
    message: string = report.failures[0].message
    testing.expectf(t, strings.contains(message, "\"a\" (0 of 1)") && strings.contains(message, "b x1"), "the message says what is missing and what happened: %s", message)
}

@(test)
test_rules_hold_for_the_rest_of_the_script :: proc(t: ^testing.T) {
    sync.guard(&event_toy_lock)
    report: Report = runEventToy({
        Never("b", "no b"),
        Always(proc(ctx: ^Context) -> bool { return event_toy_held < 3 }, "not held long"),
        Tap(.A),
        Tap(.B),
        Tap(.B),
        Hold(.D, 8),
        Wait(2),
    })
    testing.expectf(t, report.failed == 2, "each rule is reported once, %d failed", report.failed)
    testing.expect_value(t, report.failures[0].message, "no b")
    testing.expect_value(t, report.failures[1].message, "not held long")
}

@(test)
test_random_input_is_the_same_for_the_same_seed :: proc(t: ^testing.T) {
    sync.guard(&event_toy_lock)
    traces: [3]u64
    for seed, i in ([3]u64{5, 5, 6}) {
        report: Report = runEventToy({
            RandomInput({.A, .B, .D}, 200, look = 5, seed = seed),
            Check(proc(ctx: ^Context) -> bool { return !KeyDown(&ctx.input, .A) && !KeyDown(&ctx.input, .D) && EventCount(ctx, "a") > 1 }, "it pressed and let go"),
        })
        testing.expectf(t, report.failed == 0 && report.finished, "seed %d: %d failed", seed, report.failed)
        traces[i] = event_toy_trace
    }
    testing.expect_value(t, traces[0], traces[1])
    testing.expect(t, traces[0] != traces[2], "another seed plays other input")
}

// Records a run of the toy (random input with all that it emits), then plays the recorded steps: the same input every frame, the same events, nothing waited for
@(test)
test_a_recorded_run_replays_as_it_was :: proc(t: ^testing.T) {
    sync.guard(&event_toy_lock)
    recorder: ^Recorder = new(Recorder)
    defer free(recorder)
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)

    run: ^TestRun = new(TestRun)
    defer free(run)
    TestDemoBegin(run, eventToy({
        RandomInput({.A, .B, .D, .S}, 300, look = 5, click = true, seed = 9),
        Scroll(2), Type("hi"), Wait(3),
    }), &backend)
    RecorderStart(recorder)
    run.runner.record = recorder
    for {
        // the runner saves and lets go of a recorder of its own; this one is the test's: taken back before the end
        more, _ := TestDemoStep(run)
        if !more { break }
    }
    script: []Step = RecorderFinish(recorder, &run.runner.ctx)
    run.runner.record = nil
    recorded_trace: u64 = event_toy_trace
    frames: int = run.frames
    counts: [3]int = {EventCount(&run.runner.ctx, "a"), EventCount(&run.runner.ctx, "signalled"), EventCount(&run.runner.ctx, "far")}
    _ = TestDemoEnd(run)
    testing.expect(t, counts[0] > 0 && counts[1] > 0 && counts[2] == 1, "the run made events")
    testing.expect(t, !recorder.full && recorder.inputs > 20, "it was recorded")

    report: Report = TestDemo(eventToy(script), &backend)
    testing.expectf(t, report.failed == 0 && report.finished, "%d failed: %s", report.failed, report.failures[0].message)
    testing.expect_value(t, report.frames, frames)
    testing.expect_value(t, event_toy_trace, recorded_trace)

    buffer: [dynamic]u8
    defer delete(buffer)
    builder: strings.Builder = {buf = buffer}
    defer delete(builder.buf)
    RecorderText(recorder, &builder)
    source: string = strings.to_string(builder)
    for part in ([?]string{"script: []kit.Step = {\n", "kit.KeyDownStep(.", "kit.Await(kit.On(", "kit.LookBy({", "kit.Scroll(2),", "kit.Type(\"hi\"),", "kit.CheckCount(\"far\", 1),"}) {
        testing.expectf(t, strings.contains(source, part), "the source has %q", part)
    }
}

// Played by hand, a recording runs at the rate its replay has: no faster on a display that draws faster
@(test)
test_a_recording_by_hand_keeps_to_sixty_frames_a_second :: proc(t: ^testing.T) {
    runner: ^Runner = new(Runner)
    defer free(runner)
    start: time.Tick = time.tick_now()
    for _ in 0 ..< 13 { runnerPace(runner) }        // the first one does not wait
    taken: time.Duration = time.tick_since(start)
    testing.expectf(t, taken >= 195 * time.Millisecond, "12 frames take a fifth of a second, they took %v", taken)
}

corner_presses: int

// Two small buttons in a corner and a slider: what nearly every random click of a screen misses
@(test)
test_random_input_finds_the_widgets :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    corner_presses = 0
    demos: [1]Demo = {{name = "corner", draw = proc(ctx: ^Context) {
        if Button(ctx, {10, 10, 40, 20}, "a") { corner_presses += 1 }
        if Button(ctx, {60, 10, 40, 20}, "b") { corner_presses += 1 }
    }}}
    testing.expect(t, RunRandom(demos[:], 1, 1, 600))
    testing.expectf(t, corner_presses >= 5, "600 frames press a button 5 times or more, they pressed %d", corner_presses)
}

rule_presses: int

@(test)
test_random_play_fails_on_a_broken_rule_of_a_demo :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    rule_presses = 0
    rules: [1]Step = {Always(proc(ctx: ^Context) -> bool { return rule_presses == 0 }, "no key is ever pressed (on purpose: random input presses them)")}
    demos: [1]Demo = {{name = "rule", rules = rules[:], update = proc(ctx: ^Context) {
        if ctx.input.keys_pressed != {} { rule_presses += 1 }
    }}}
    report: bool = RunRandom(demos[:], 1, 1, 600)
    testing.expect(t, !report, "the broken rule fails the run")
    testing.expect(t, rule_presses > 0)
}

initialized: bool

@(test)
test_rules_see_a_demo_that_has_been_started :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    initialized = false
    rules: [1]Step = {Always(proc(ctx: ^Context) -> bool { return initialized }, "init ran")}
    script: [1]Step = {Check(proc(ctx: ^Context) -> bool { return initialized }, "init ran")}
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    report: Report = TestDemo({name = "init", rules = rules[:], script = script[:], init = proc(ctx: ^Context) { initialized = true }}, &backend)
    testing.expect_value(t, report.failed, 0)
}

// Widgets that change their place, their neighbours and their text between frames: the focus stays with the widget
@(test)
test_the_focus_stays_with_a_widget_that_moves :: proc(t: ^testing.T) {
    sync.mutex_lock(&keys_lock)
    defer sync.mutex_unlock(&keys_lock)
    Layout :: struct {
        top: f32,               // where the first button is
        inserted: bool,         // a button above the others
        renamed: bool,          // the second one says something else
        pressed: string,
    }
    @(static) layout: Layout
    layout = {top = 100}
    demos: [1]Demo = {{name = "moving", draw = proc(ctx: ^Context) {
        y: f32 = layout.top
        row :: proc(ctx: ^Context, y: ^f32, text: string) {
            if Button(ctx, {20, y^, 100, 28}, text) { layout.pressed = text }
            y^ += 40
        }
        if layout.inserted { row(ctx, &y, "new") }
        row(ctx, &y, "one")
        row(ctx, &y, "two" if !layout.renamed else "2")
        row(ctx, &y, "three")
    }}}
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    runner: Runner
    RunnerInit(&runner, demos[:], &backend)
    runner.fixed_delta = 1.0 / 60.0
    step :: proc(runner: ^Runner, keys: bit_set[Key; u128] = {}) {
        runner.ctx.input.mouse_position = {600, 500}
        runner.ctx.input.keys_pressed = keys
        runner.ctx.input.keys_down = keys
        RunnerStep(runner)
        free_all(context.temp_allocator)
    }
    // what Space presses now
    space :: proc(runner: ^Runner) -> string {
        layout.pressed = ""
        step(runner, {.SPACE})
        step(runner)
        return layout.pressed
    }
    for _ in 0 ..< 3 { step(&runner) }
    step(&runner, {.TAB})
    step(&runner, {.TAB})
    step(&runner)
    testing.expect_value(t, space(&runner), "two")
    layout.top = 160                                    // everything moved down
    step(&runner)
    testing.expect_value(t, space(&runner), "two")
    layout.top = 120                                    // and up by a row: "three" is where "two" was
    step(&runner)
    testing.expect_value(t, space(&runner), "two")
    layout.inserted, layout.top = true, 80              // a button came above, the others stayed
    step(&runner)
    step(&runner)
    testing.expect_value(t, space(&runner), "two")
    layout.renamed = true                               // the text changed, in place
    step(&runner)
    testing.expect_value(t, space(&runner), "2")
    step(&runner, {.TAB})                               // Tab goes on from there
    step(&runner)
    testing.expect_value(t, space(&runner), "three")
}

@(test)
test_the_pad_holds_keys_and_mouse_buttons :: proc(t: ^testing.T) {
    state: PadState
    input: Input = {pad_down = {.FACE_DOWN, .RIGHT_TRIGGER}, pad_left = {-1, 0.2}, pad_right = {0.1, -1}}
    PadTranslate(&input, &state, 0.5)
    testing.expect_value(t, input.keys_down, KeySet{.SPACE, .A})
    testing.expect_value(t, input.keys_pressed, KeySet{.SPACE, .A})
    testing.expect_value(t, input.mouse_pressed, MouseButtons{.LEFT})
    testing.expect_value(t, input.mouse_delta, Vec2{45, -450})

    // held on: down, not pressed again; then let go
    input = {pad_down = {.FACE_DOWN}}
    PadTranslate(&input, &state, 0.5)
    testing.expect_value(t, input.keys_pressed, KeySet{})
    testing.expect_value(t, input.keys_released, KeySet{.A})
    testing.expect_value(t, input.mouse_released, MouseButtons{.LEFT})
    input = {}
    PadTranslate(&input, &state, 0.5)
    testing.expect_value(t, input.keys_released, KeySet{.SPACE})
}

@(test)
test_a_key_the_keyboard_holds_is_left_to_the_keyboard :: proc(t: ^testing.T) {
    state: PadState
    input: Input = {keys_down = {.SPACE}, pad_down = {.FACE_DOWN}}
    PadTranslate(&input, &state, 0)
    testing.expect_value(t, input.keys_pressed, KeySet{})
    input = {keys_down = {.SPACE}}
    PadTranslate(&input, &state, 0)
    testing.expect_value(t, input.keys_released, KeySet{})
}

@(test)
test_a_screen_is_asleep_when_no_connected_one_is_powered :: proc(t: ^testing.T) {
    folder, error := os.make_directory_temp("", "screens_*", context.temp_allocator)
    testing.expect(t, error == nil)
    defer os.remove_all(folder)
    put :: proc(folder, output, status, dpms: string) {
        os.make_directory(fmt.tprintf("%s/%s", folder, output))
        _ = os.write_entire_file(fmt.tprintf("%s/%s/status", folder, output), status)
        _ = os.write_entire_file(fmt.tprintf("%s/%s/dpms", folder, output), dpms)
    }
    testing.expect(t, !screensAsleep(folder))       // nothing known: not asleep
    put(folder, "card0-DP-1", "disconnected\n", "Off\n")
    put(folder, "card0-eDP-1", "connected\n", "Off\n")
    testing.expect(t, screensAsleep(folder))
    put(folder, "card0-HDMI-1", "connected\n", "On\n")
    testing.expect(t, !screensAsleep(folder))
}

@(test)
DropQueueTest :: proc(t: ^testing.T) {
    backend: Backend
    ctx: Context = {backend = &backend}
    buffer: [DROP_PATH_MAX]u8
    testing.expect_value(t, DropTake(&ctx, buffer[:]), "")
    for _ in 0 ..< DROP_CAPACITY { testing.expect(t, DropPush(&backend, "/a/model.obj")) }
    testing.expect(t, !DropPush(&backend, "/lost"), "a full queue refuses")
    testing.expect_value(t, DropTake(&ctx, buffer[:]), "/a/model.obj")
    testing.expect(t, DropPush(&backend, "/b/other.glb"), "a slot is free again")
    for _ in 0 ..< DROP_CAPACITY - 1 { testing.expect_value(t, DropTake(&ctx, buffer[:]), "/a/model.obj") }
    testing.expect_value(t, DropTake(&ctx, buffer[:]), "/b/other.glb")
    testing.expect_value(t, DropTake(&ctx, buffer[:]), "")
}

@(test)
test_a_wrapped_texture_takes_a_slot_and_is_not_the_kits_to_free :: proc(t: ^testing.T) {
    state: ^HeadlessState = new(HeadlessState)
    defer free(state)
    backend: Backend
    HeadlessInit(&backend, state)
    ctx: Context = {backend = &backend}
    native: int
    // a backend without the call answers "no texture", so a program falls back to pixels
    testing.expect_value(t, TextureWrap(&ctx, &native), TEXTURE_NONE)
    // one with it: a fake that keeps the pointer, like the glue of a framework
    Fake :: struct { used: [8]bool, count: u32, wrapped: [8]bool, unloaded: int }
    fake: Fake
    backend.state = &fake
    backend.texture_wrap = proc(backend: ^Backend, native: rawptr, flipped: bool) -> Texture {
        fake: ^Fake = cast(^Fake)backend.state
        slot: u32 = TextureSlotTake(fake.used[:], &fake.count)
        fake.wrapped[slot] = native != nil
        return Texture(slot)
    }
    backend.texture_unload = proc(backend: ^Backend, texture: Texture) {
        fake: ^Fake = cast(^Fake)backend.state
        fake.used[texture] = false
        if !fake.wrapped[texture] { fake.unloaded += 1 }
    }
    for _ in 0 ..< 20 {        // one picture a frame for a long time: the slots are reused
        wrapped: Texture = TextureWrap(&ctx, &native, true)
        testing.expect(t, wrapped != TEXTURE_NONE)
        TextureUnload(&ctx, wrapped)
    }
    testing.expect_value(t, fake.unloaded, 0)
}
