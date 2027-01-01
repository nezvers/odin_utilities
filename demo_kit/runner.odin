package demo_kit

import "core:fmt"
import "core:time"

// Runs the demos of a library on a backend: one demo at a time, a dropdown on the right to switch (mouse, or PAGE_UP / PAGE_DOWN), and a
// test mode that plays the script of every demo with simulated input.
//
//     // demo_raylib/main.odin and demo_karl2d/main.odin are one line each
//     kit_raylib.Run("property_tween", demo_common.demos[:])
//
// A demo is plain procs over globals of its file, like the demos before it:
//
//     demo: kit.Demo = {name = "loop", init = init, update = update, draw = draw, script = script}

Demo :: struct {
    name: string,
    init: proc(ctx: ^Context),
    finit: proc(ctx: ^Context),
    update: proc(ctx: ^Context),
    draw: proc(ctx: ^Context),
    script: []Step,             // what a test plays into the input, and the checks that say it is right
    rules: []Step,              // Always and Never steps that hold whatever the input is: in force during the script, the smoke test and random play
    fit: Rect,                  // optional: the part of the picture that has to stay visible. In a smaller window (a tiling window manager) the demo is drawn shrunk to fit and the mouse mapped back
    closing: proc(ctx: ^Context) -> bool,      // optional: the window is about to close (its button, or Escape). False keeps it open: a program with unsaved work asks first, and ends by itself later
    capture_max_bad: f32,       // optional: the part of the pixels a Capture may have off (0: CAPTURE_MAX_BAD). A demo that draws the same picture every run takes less, so a small change (a lost shadow) fails
}

MENU_WIDTH :: 170
CAPTURE_MAX_BAD :: f32(0.002)   // the part of the pixels a Capture may have off, unless the demo sets its own (capture.odin)
MENU_BUTTON_HEIGHT :: 24
MENU_MARGIN :: 8
SMOKE_TEST_FRAMES :: 60         // a demo without a script is run this long, to see that it starts, updates and draws

// How many times slower than a quiet development computer this device is: what a script waits for in real time (`WaitUntil`) is waited for this many times longer. 1 unless the program sets it;
// the test programs get it from the environment variable ODIN_SLOW (time_scale.odin).
TimeScale: f64 = 1

// Replaces the seed of every RandomInput step, to try other input: -define:DEMO_SEED=N, else the environment variable DEMO_SEED (time_scale.odin). 0: the seed of the step
DEMO_SEED :: #config(DEMO_SEED, 0)
RandomSeed: u64 = DEMO_SEED

Runner :: struct {
    demos: []Demo,
    backend: ^Backend,
    ctx: Context,
    current: int,
    started: bool,              // the current demo got its init
    player: Player,
    playing: bool,              // the input comes from the player
    fixed_delta: f32,           // 0: the time the backend measures. A test uses 1/60
    show_menu: bool,
    menu_open: bool,            // the dropdown of the demos is open
    run_time: f64,
    escape_exits: bool,         // Escape that the demo did not use closes a window (not in a scripted test, where Escape is only input for the demo)
    repeat: KeyRepeatState,     // the held keys that repeat (Input.keys_repeat)
    pad: PadState,              // what the gamepad holds (pad.odin)
    record: ^Recorder,          // what is played is written down as a script (record.odin), nil: not
    next_frame: time.Tick,      // a recording by hand keeps to 60 frames a second
    trace: ^Trace,              // the input is written while it happens (record_file.odin), nil: not
}

// `demos` has to live as long as the runner. With playing = false the devices drive the demo.
RunnerInit :: proc(runner: ^Runner, demos: []Demo, backend: ^Backend, first_demo: int = 0) {
    first: int = first_demo
    when DEMO_FIRST != "" {
        for demo, i in demos { if demo.name == DEMO_FIRST { first = i } }
    }
    runner^ = {demos = demos, backend = backend, current = first, show_menu = len(demos) > 1, escape_exits = !DEMO_TEST}      // a test plays Escape itself (a dialog, a menu): it must not close the window
    runner.ctx.backend = backend
    runner.record = RecorderOpen()
    if len(demos) > 0 { runner.trace = traceOpen(demos[first].name) }
    // a replay is a test with a fixed time step: what is recorded has to be played with the same one
    if runner.record != nil { runner.fixed_delta = 1.0 / 60.0 }
}

// One frame. False when the window was closed (or escape was pressed in a window).
RunnerStep :: proc(runner: ^Runner) -> bool {
    backend: ^Backend = runner.backend
    ctx: ^Context = &runner.ctx

    running, delta_time := backend.begin_frame(backend, &ctx.input)
    if !running { return false }
    close: bool = ctx.input.close               // of the window itself: the script writes over the input
    // Escape closes the window only when the demo had no use for it: asked after the demo ran
    escape: bool = runner.escape_exits && !backend.headless && KeyPressed(&ctx.input, .ESCAPE)
    ctx.escape_taken, ctx.escape_left = false, nil
    if runner.fixed_delta > 0 { delta_time = runner.fixed_delta }
    ctx.delta_time = delta_time
    runner.run_time += f64(delta_time)
    ctx.time = runner.run_time
    ctx.screen = backend.screen_size(backend)
    // the demo is there before the script looks at it: a rule or a Check of the first frame must not see what init has not set yet
    if runner.playing && !runner.started { runnerStartDemo(runner) }
    if runner.playing { PlayerFrame(&runner.player, ctx, &ctx.input) }
    if !ctx.pad_taken { PadTranslate(&ctx.input, &runner.pad, delta_time) }
    InputRepeat(&ctx.input, &runner.repeat, delta_time)           // after the player: a script that holds a key repeats it too

    // the menu is checked first: a click on it is not for the demo
    ctx.ui_hover = runner.show_menu && !runner.playing && menuHover(runner)
    ctx.ui_focus = guiHasFocus() || ctx.ui_focus_external
    if runner.show_menu && !runner.playing { runnerMenuInput(runner) }
    if !runner.started { runnerStartDemo(runner) }
    demo: ^Demo = &runner.demos[runner.current]

    // the demo sees its own coordinates, the menu those of the window
    view, shrunk := FitView(demo.fit, ctx.screen)
    window_input: Input = ctx.input
    window_screen: Vec2 = ctx.screen
    if shrunk {
        // a script says where it points in the coordinates of the demo already
        if !runner.playing {
            ctx.input.mouse_position = ctx.input.mouse_position / view.zoom + view.target
            ctx.input.mouse_delta /= view.zoom
        }
        ctx.screen = ctx.screen / view.zoom + view.target
    }

    seen: Input = ctx.input         // for a recording, in the coordinates of the demo
    if !ctx.pad_taken { seen.pad_pressed = {} }        // recorded as the keys it became
    if runner.trace != nil { traceFrame(runner.trace, ctx, &seen) }        // before the demo: it may not come back
    if demo.update != nil { demo.update(ctx) }

    backend.clear(backend, ctx.background)
    if shrunk { backend.camera_begin(backend, view) }
    if demo.draw != nil { demo.draw(ctx) }
    if shrunk {
        backend.camera_end(backend)
        ctx.input.mouse_position, ctx.input.mouse_delta, ctx.screen = window_input.mouse_position, window_input.mouse_delta, window_screen
    }
    if runner.record != nil { RecorderFrame(runner.record, ctx, &seen, {.PAGE_UP, .PAGE_DOWN} if runner.show_menu else {}) }
    if runner.show_menu { runnerMenuDraw(runner) }
    if runner.playing { Logf(runner.player.log, ctx, .FRAME, "drew %d calls so far, delta %.4f s", backend.stats.draw_calls, ctx.delta_time) }
    if runner.playing && runner.player.capture_name != "" { runnerCapture(runner) }
    backend.end_frame(backend)
    if runner.record != nil && !runner.playing && !backend.headless { runnerPace(runner) }
    backend.stats.frames += 1
    ctx.frame += 1
    close ||= ctx.input.close || (escape && !ctx.escape_taken && (ctx.escape_left == nil || ctx.escape_left^))
    if close && demo.closing != nil { return !demo.closing(ctx) }
    return !close
}

// The camera that shows `fit` in a window of `screen` pixels. Not needed (false) without `fit` or when the window holds all of it where it is drawn. It never magnifies.
FitView :: proc(fit: Rect, screen: Vec2) -> (view: Camera, needed: bool) {
    view = {zoom = 1}
    if fit.z <= 0 || fit.w <= 0 || screen.x <= 0 || screen.y <= 0 { return view, false }
    if screen.x >= fit.x + fit.z && screen.y >= fit.y + fit.w { return view, false }
    view.target = {fit.x, fit.y}
    view.zoom = min(1, screen.x / fit.z, screen.y / fit.w)
    return view, true
}

// Switch demos: the old one gets its finit, the new one its init at the next frame
RunnerSelect :: proc(runner: ^Runner, index: int) {
    if index < 0 || index >= len(runner.demos) || index == runner.current && runner.started { return }
    runnerFinishDemo(runner)
    runner.current = index
}

RunnerShutdown :: proc(runner: ^Runner) {
    runnerFinishDemo(runner)
    runnerCloseRecorder(runner)
    if runner.backend.shutdown != nil { runner.backend.shutdown(runner.backend) }
}

// Run until the window is closed
Run :: proc(runner: ^Runner, demos: []Demo, backend: ^Backend) {
    RunnerInit(runner, demos, backend)
    for RunnerStep(runner) {
        free_all(context.temp_allocator)
    }
    RunnerShutdown(runner)
}

// ------------------------------------------------------------------------------------------------------------------------
// Tests: the scripts of the demos, played with simulated input

// A script being played, a frame at a time. It points into itself: it stays where TestDemoBegin was given it.
TestRun :: struct {
    runner: Runner,
    demos: [1]Demo,
    frames: int,            // frames of the script: the ones spent waiting in a WaitUntil do not count
    limit: int,
}

// Play the script of one demo from its init to its end. A demo without a script runs SMOKE_TEST_FRAMES frames. The backend can be
// a window (you watch it) or headless. `max_frames` stops a script that never ends.
TestDemo :: proc(demo: Demo, backend: ^Backend, max_frames: int = 36000, log: ^Log = nil) -> Report {
    run: TestRun
    // the log of the call, or the one that the environment asks for (log.odin): every event of the run goes to it
    // not on the stack: the compiler cannot see that the returned report does not point into it
    environment: ^Log = new(Log)
    defer free(environment)
    run_log: ^Log = log
    if run_log == nil && LogFromEnvironment(environment) { run_log = environment }
    TestDemoBegin(&run, demo, backend, max_frames, run_log)
    for {
        more, waiting := TestDemoStep(&run)
        if !more { break }
        // a script that waits in real time (WaitUntil) gives the computer a moment: a busy loop would burn a core that the thing that is
        // waited for (a server, a thread) needs
        if waiting {
            when ODIN_OS != .JS { time.sleep(500 * time.Microsecond) }
        }
    }
    return TestDemoEnd(&run)
}

// TestDemo in three parts, for a program that cannot loop (a web page is called once a frame): Begin, Step until it says no more, End.
TestDemoBegin :: proc(run: ^TestRun, demo: Demo, backend: ^Backend, max_frames: int = 36000, log: ^Log = nil) {
    run^ = {demos = {demo}, limit = max_frames if len(demo.script) > 0 else SMOKE_TEST_FRAMES}
    runner: ^Runner = &run.runner
    RunnerInit(runner, run.demos[:], backend)
    runner.show_menu = false
    runner.fixed_delta = 1.0 / 60.0
    runner.playing = true
    PlayerStart(&runner.player, demo.script, demo.rules)
    runner.player.log, runner.ctx.log = log, log
    Logf(log, &runner.ctx, .REACTION, "demo %q starts: %d steps", demo.name, len(demo.script))
}

// One frame. `more` false: the script is over (or out of frames, or the window was closed). `waiting`: the frame was one of a WaitUntil
TestDemoStep :: proc(run: ^TestRun) -> (more: bool, waiting: bool) {
    if run.frames >= run.limit { return }
    if len(run.demos[0].script) > 0 && PlayerFinished(&run.runner.player) && run.frames > 0 { return }
    waiting = PlayerWaitingUntil(&run.runner.player)
    if !RunnerStep(&run.runner) { return }
    if !waiting { run.frames += 1 }
    return true, waiting
}

TestDemoEnd :: proc(run: ^TestRun) -> Report {
    runner: ^Runner = &run.runner
    scripted: bool = len(run.demos[0].script) > 0
    // the checks that were left for the last frame
    if scripted && PlayerFinished(&runner.player) {
        runner.ctx.frame = run.frames
        PlayerFrame(&runner.player, &runner.ctx, &runner.ctx.input)
    }
    report: Report = runner.player.report
    report.finished = !scripted || PlayerFinished(&runner.player)
    report.frames = run.frames
    report.draw_calls = runner.backend.stats.draw_calls
    runnerFinishDemo(runner)
    runnerCloseRecorder(runner)
    Logf(runner.player.log, &runner.ctx, .REACTION, "demo %q ends: %d checks, %d failed, %d frames, %d draw calls%s", run.demos[0].name, report.checks, report.failed, report.frames, report.draw_calls, "" if report.finished else ", the script did not finish")
    return report
}

// The last line a TestQueue prints, followed by the counts
TEST_QUEUE_DONE :: "[DEMO TEST] done:"

// RunTests for a program that cannot loop: the scripts of every demo, a few frames each call
TestQueue :: struct {
    run: TestRun,
    index: int,
    running: bool,
    done: bool,
    failed: int,        // demos with a failed check or a script that did not finish
}

// Play at most `steps` frames (fewer when a script waits in real time). Prints the report of each demo as RunTests does and, after the last,
// one TEST_QUEUE_DONE line. Returns true from then on.
TestQueueStep :: proc(queue: ^TestQueue, demos: []Demo, backend: ^Backend, steps: int = 1) -> bool {
    for _ in 0 ..< steps {
        if queue.done { return true }
        if !queue.running {
            if queue.index >= len(demos) {
                queue.done = true
                fmt.printfln("%s %d demos, %d failed", TEST_QUEUE_DONE, len(demos), queue.failed)
                return true
            }
            TestDemoBegin(&queue.run, demos[queue.index], backend)
            queue.running = true
        }
        more, waiting := TestDemoStep(&queue.run)
        if !more {
            report: Report = TestDemoEnd(&queue.run)
            PrintReport(demos[queue.index].name, report)
            if report.failed > 0 || !report.finished { queue.failed += 1 }
            queue.running = false
            queue.index += 1
        }
        if waiting { break }
    }
    return queue.done
}

// Plays every demo with input that nobody thought of instead of its script, `seeds` times each (tool/random): what it finds is a panic or a broken rule of the demo,
// and a line is printed before each run to say which it was. False when a run did not end or broke a rule.
RunRandom :: proc(demos: []Demo, seed: u64, seeds: int, frames: u32) -> bool {
    keys: KeySet
    for key in Key {
        if key != .None { keys += {key} }
    }
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    passed: bool = true
    for demo in demos {
        for i in 0 ..< seeds {
            fmt.printfln("[DEMO RANDOM] demo %q seed %d, %d frames", demo.name, seed + u64(i), frames)
            script: [1]Step = {RandomInput(keys, frames, look = 40, click = true, seed = seed + u64(i))}
            random: Demo = demo
            random.script = script[:]
            report: Report = testDemoEvents(random, &backend, "[DEMO EVENT]")
            if !report.finished {
                fmt.println("the run did not end")
                passed = false
            }
            for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
                fmt.printfln("broken on frame %d: %s", failure.frame, failure.message)
                passed = false
            }
            free_all(context.temp_allocator)
            if !passed && tracing() { return false }       // the trace of the run that failed stays in its file
        }
    }
    return passed
}

// What the scripts of the demos make happen: one "[DEMO KNOWN] <demo>\t<event>" line for each, so that tool/random can say which of them random play never reached
PrintScriptEvents :: proc(demos: []Demo) {
    state: HeadlessState
    backend: Backend
    HeadlessInit(&backend, &state)
    for demo in demos {
        if len(demo.script) > 0 {
            testDemoEvents(demo, &backend, "[DEMO KNOWN]")
            free_all(context.temp_allocator)
        }
    }
}

// TestDemo that also prints the names of the events that happened, a line each with `tag`
@(private = "file")
testDemoEvents :: proc(demo: Demo, backend: ^Backend, tag: string) -> Report {
    run: ^TestRun = new(TestRun)
    defer free(run)
    TestDemoBegin(run, demo, backend)
    for {
        more, waiting := TestDemoStep(run)
        if !more { break }
        if waiting {
            when ODIN_OS != .JS { time.sleep(500 * time.Microsecond) }
        }
    }
    report: Report = TestDemoEnd(run)
    events: ^Events = &run.runner.ctx.events
    for &record in events.records[:events.count] {
        fmt.printfln("%s %s\t%s", tag, demo.name, string(record.name[:record.length]))
    }
    return report
}

// Every demo of a library, one after the other. The sum of the reports, and the first failures with the frame of their demo
TestAll :: proc(demos: []Demo, backend: ^Backend, max_frames: int = 36000) -> (total: Report) {
    total.finished = true
    for demo in demos {
        report: Report = TestDemo(demo, backend, max_frames)
        for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
            if total.failed < MAX_FAILURES { total.failures[total.failed] = failure }
            total.failed += 1
        }
        total.failed += max(0, report.failed - MAX_FAILURES)
        total.checks += report.checks
        total.frames += report.frames
        total.draw_calls = report.draw_calls
        total.finished &&= report.finished
    }
    return
}

// ------------------------------------------------------------------------------------------------------------------------

// The pixels of the frame against the golden image; a difference is a failure of the script like a failed check
@(private)
runnerCapture :: proc(runner: ^Runner) {
    player: ^Player = &runner.player
    max_bad: f32 = runner.demos[runner.current].capture_max_bad
    result, message := CaptureCompare(&runner.ctx, player.capture_file, player.capture_name, player.capture_frames[:player.capture_frame_count], max_bad if max_bad > 0 else CAPTURE_MAX_BAD)
    Logf(player.log, &runner.ctx, .REACTION, "capture %q %v%s%s", player.capture_name, result, ": " if message != "" else "", message)
    #partial switch result {
    case .SKIPPED: player.report.captures_skipped += 1
    case .WRITTEN:
        player.report.captures += 1
        player.report.captures_written += 1
    case .MATCH: player.report.captures += 1
    case:
        player.report.captures += 1
        if player.report.failed < MAX_FAILURES {
            player.report.failures[player.report.failed] = {message = message, frame = runner.ctx.frame}
        }
        player.report.failed += 1
    }
}

@(private)
runnerCloseRecorder :: proc(runner: ^Runner) {
    traceClose(runner.trace)
    runner.trace = nil
    if runner.record == nil { return }
    RecorderClose(runner.record)
    runner.record = nil
}

// Waits for the next sixtieth of a second, on a display that draws faster
@(private)
runnerPace :: proc(runner: ^Runner) {
    when ODIN_OS != .JS && DEMO_VSYNC {
        now: time.Tick = time.tick_now()
        left: time.Duration = time.tick_diff(now, runner.next_frame)
        if left > 0 { time.accurate_sleep(left) }
        step: time.Duration = time.Second / 60
        runner.next_frame = time.tick_add(runner.next_frame if left > -step else now, step)        // more than a frame late: no catching up
    }
}

@(private)
runnerStartDemo :: proc(runner: ^Runner) {
    runner.started = true
    runner.ctx.frame = 0
    runner.ctx.background = RAY_WHITE
    runner.ctx.ui_focus_external = false         // the new demo says so itself when its gui has a focus
    runner.ctx.pad_taken = false
    runner.ctx.events = {}                       // what the demo before said happened, and who listened to it
    guiReset()
    if runner.record != nil { RecorderStart(runner.record) }
    demo: ^Demo = &runner.demos[runner.current]
    if demo.init != nil { demo.init(&runner.ctx) }
}

@(private)
runnerFinishDemo :: proc(runner: ^Runner) {
    if !runner.started { return }
    runner.started = false
    demo: ^Demo = &runner.demos[runner.current]
    if runner.record != nil { RecorderSave(runner.record, &runner.ctx, demo.name) }
    if demo.finit != nil { demo.finit(&runner.ctx) }
}

// The menu is a dropdown: a box with the name of the demo that runs (index -1) and, when it is open, a row for every demo below it
@(private)
menuRect :: proc(runner: ^Runner, index: int) -> Rect {
    return {runner.ctx.screen.x - MENU_WIDTH - MENU_MARGIN, MENU_MARGIN + f32(index + 1) * (MENU_BUTTON_HEIGHT + 2), MENU_WIDTH, MENU_BUTTON_HEIGHT}
}

@(private)
menuHover :: proc(runner: ^Runner) -> bool {
    point: Vec2 = runner.ctx.input.mouse_position
    if PointInRect(point, menuRect(runner, -1)) { return true }
    if !runner.menu_open { return false }
    for i in 0 ..< len(runner.demos) {
        if PointInRect(point, menuRect(runner, i)) { return true }
    }
    return false
}

@(private)
runnerMenuInput :: proc(runner: ^Runner) {
    input: ^Input = &runner.ctx.input
    if runner.menu_open && KeyPressed(input, .ESCAPE) { runner.menu_open, runner.ctx.escape_taken = false, true }
    // a focused widget owns the keyboard: the demo menu keys wait
    if !runner.ctx.ui_focus && KeyPressed(input, .PAGE_DOWN) { RunnerSelect(runner, (runner.current + 1) % len(runner.demos)) }
    if !runner.ctx.ui_focus && KeyPressed(input, .PAGE_UP) { RunnerSelect(runner, (runner.current + len(runner.demos) - 1) % len(runner.demos)) }
    if !MousePressed(input) { return }
    if PointInRect(input.mouse_position, menuRect(runner, -1)) {
        runner.menu_open = !runner.menu_open
        return
    }
    if !runner.menu_open { return }
    for i in 0 ..< len(runner.demos) {
        if PointInRect(input.mouse_position, menuRect(runner, i)) { RunnerSelect(runner, i) }
    }
    runner.menu_open = false         // a click anywhere else closes the list too
}

@(private)
runnerMenuDraw :: proc(runner: ^Runner) {
    ctx: ^Context = &runner.ctx
    box: Rect = menuRect(runner, -1)
    DrawRect(ctx, box, LIGHT_GRAY)
    DrawText(ctx, runner.demos[runner.current].name, {box.x + 6, box.y + 4}, 16, BLACK)
    DrawText(ctx, "^" if runner.menu_open else "v", {box.x + box.z - 16, box.y + 4}, 16, BLACK)
    if !runner.menu_open { return }
    for demo, i in runner.demos {
        rect: Rect = menuRect(runner, i)
        DrawRect(ctx, rect, DARK_GRAY if i == runner.current else LIGHT_GRAY)
        DrawText(ctx, demo.name, {rect.x + 6, rect.y + 4}, 16, WHITE if i == runner.current else BLACK)
    }
}

// ------------------------------------------------------------------------------------------------------------------------

// A test is not heard: a window that plays scripts or compares pictures has its master volume at 0. -define:DEMO_SOUND=true for a test that has to be listened to.
DEMO_SOUND :: #config(DEMO_SOUND, false)
DEMO_SILENT :: (DEMO_TEST || DEMO_CAPTURE) && !DEMO_SOUND

// `-define:DEMO_TEST=true` on a demo executable: instead of waiting for you it plays the scripts of its demos with simulated input
// in the window (so you see them), prints the report and exits with 1 when a check failed
DEMO_TEST :: #config(DEMO_TEST, false)

// `-define:DEMO_VSYNC=false`: the window does not wait for the refresh of the display and frames are not paced to 60 a second, for a
// measurement whose GPU sync would otherwise wait for the refresh (particles_gpu_3d measured 16.6 ms for an empty sync on Karl2D GL at
// 60 Hz) or whose GPU idles between paced frames
DEMO_VSYNC :: #config(DEMO_VSYNC, true)

// `-define:DEMO_FIRST=<name>`: the window starts with the demo of that name (a page of a phone check that needs one demo, `tool/web -- <library> --touch -define:DEMO_FIRST=touch`)
DEMO_FIRST :: #config(DEMO_FIRST, "")

// `-define:DEMO_SHORT=true`: a demo whose script is long (hundreds of frames of random input, a lap of a particle ring) plays a shorter one, for a display that
// draws a frame in a third of a second (the software OpenGL of a phone). The same checks run; only the waits and the random play are shorter. A demo whose
// script has no shorter variant ignores it.
DEMO_SHORT :: #config(DEMO_SHORT, false)

// `-define:DEMO_VECTOR_TEXT=slug` (or `scanline`): the text of the demos is drawn from the outlines of the font by the font library (odin_utilities/font) with that method instead of by the
// framework's own text. The pictures of such a run are stored apart (`captures/<backend>_<method>`, see backend names). Empty: the framework's text.
DEMO_VECTOR_TEXT :: #config(DEMO_VECTOR_TEXT, "")

// `-define:DEMO_SKIP=<name>,<name>`: the scripts of these demos are not played (a phone run: a demo that reads files of the checkout, or assumes a window of 1280 x 720; the list is
// `phone_skip.txt` in the library's `demo_common`, read by `cross_dev android apk --script`)
DEMO_SKIP :: #config(DEMO_SKIP, "")

@(private)
demoSkipped :: proc(name: string) -> bool {
    rest: string = DEMO_SKIP
    for rest != "" {
        end: int = len(rest)
        for i in 0 ..< len(rest) { if rest[i] == ',' { end = i; break } }
        if rest[:end] == name { return true }
        rest = rest[min(end + 1, len(rest)):]
    }
    return false
}

// Play the scripts of every demo on this backend and print what happened. Returns true when everything passed.
RunTests :: proc(demos: []Demo, backend: ^Backend) -> bool {
    all_passed: bool = true
    for demo in demos {
        if demoSkipped(demo.name) {
            fmt.printfln("[DEMO TEST] %s: skipped (DEMO_SKIP)", demo.name)
            continue
        }
        report: Report = TestDemo(demo, backend)
        PrintReport(demo.name, report)
        if report.failed > 0 || !report.finished { all_passed = false }
    }
    return all_passed
}

PrintReport :: proc(name: string, report: Report) {
    report := report
    fmt.printfln("[DEMO TEST] %s: %d checks, %d failed, %d frames, %d draw calls%s", name, report.checks, report.failed, report.frames, report.draw_calls, "" if report.finished else ", the script did NOT finish")
    if report.captures + report.captures_skipped > 0 {
        fmt.printfln("[DEMO TEST]   captures: %d compared (%d new golden images), %d skipped", report.captures, report.captures_written, report.captures_skipped)
    }
    for failure in report.failures[:min(report.failed, MAX_FAILURES)] {
        fmt.printfln("[DEMO TEST]   failed on frame %d: %s", failure.frame, failure.message)
    }
    if report.failed > MAX_FAILURES { fmt.printfln("[DEMO TEST]   and %d more failures not listed", report.failed - MAX_FAILURES) }
}
