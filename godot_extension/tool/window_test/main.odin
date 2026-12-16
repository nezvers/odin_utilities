package main

// Runs a Godot scene that needs a window on the display chosen by name, without taking the focus:
//
//     odin run godot_extension/tool/window_test -- <project folder> <scene> [--monitor <name>] [--renderer <method>] [--viewport WxH] [--timeout seconds] [--sound] [--on-top] [-- arguments of the scene]
//
// The window goes behind the others once it is there, unless --on-top (or the environment variable DEMO_ON_TOP) says that it is to be watched.
//
// A test is not heard: the scene gets Godot's dummy audio driver unless --sound says that it has to be listened to.
//
// The display: --monitor, else the environment variable DEMO_MONITOR, else `monitor` of demo_kit/test_settings.txt (a local, git ignored file; `test_settings.default.txt` is the committed default, `wake_screen` and `on_top` live there too), as the window captures of demo_kit. A name that no
// connected display has ends the run: a window never goes to another display instead. The scene is told where it has to be in the environment variable WINDOW_TEST_RECT ("screen,x,y,width,height":
// Godot's number of the screen and the place of the display in real pixels, or "any" when no display is named) and has to refuse to run elsewhere (godot_ntsc/godot_project/test_display.gd).
// `godot_console` or `godot` in PATH, or the environment variable GODOT.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "../../../karl2d"
import kit "../../../demo_kit"

MARKER :: "; written by godot_extension/tool/window_test, removed after the run\n"

Options :: struct {
    project, scene: string,
    monitor, renderer, viewport: string,
    timeout: int,
    rest: []string,         // for the scene
    sound, on_top: bool,
}

parseOptions :: proc(arguments: []string) -> (options: Options, ok: bool) {
    options.timeout = 600
    positional: int
    for k: int = 0; k < len(arguments); k += 1 {
        argument: string = arguments[k]
        if argument == "--" {
            options.rest = arguments[k + 1:]
            break
        }
        if argument == "--sound" || argument == "--on-top" {
            if argument == "--sound" { options.sound = true } else { options.on_top = true }
            continue
        }
        if strings.has_prefix(argument, "--") {
            if k + 1 >= len(arguments) { return options, false }
            k += 1
            switch argument {
            case "--monitor": options.monitor = arguments[k]
            case "--renderer": options.renderer = arguments[k]
            case "--viewport": options.viewport = arguments[k]
            case "--timeout": options.timeout = strconv.parse_int(arguments[k]) or_return
            case: return options, false
            }
            continue
        }
        switch positional {
        case 0: options.project = argument
        case 1: options.scene = argument
        case: return options, false
        }
        positional += 1
    }
    return options, positional == 2
}

// The settings of the project for the run: no focus, and a viewport size when asked for ("" or "WxH")
overrideText :: proc(viewport: string, allocator := context.temp_allocator) -> (text: string, ok: bool) {
    b: strings.Builder = strings.builder_make(allocator)
    strings.write_string(&b, MARKER)
    strings.write_string(&b, "[display]\nwindow/size/no_focus=true\n")
    if viewport != "" {
        x: int = strings.index_byte(viewport, 'x')
        if x < 0 { return "", false }
        width := strconv.parse_int(viewport[:x]) or_return
        height := strconv.parse_int(viewport[x + 1:]) or_return
        fmt.sbprintf(&b, "window/size/viewport_width=%d\nwindow/size/viewport_height=%d\n", width, height)
    }
    return strings.to_string(b), true
}

// The first connected display whose name holds `name` (any case): its index (Godot and Karl2D both number the displays as Windows lists them) and where it is from the corner of all displays: its desktop starts at the top left corner of all displays together
findDisplay :: proc(monitors: []karl2d.Monitor_Info, name: string) -> (index: int, rect: [4]int, found: bool) {
    origin: [2]int
    for monitor, k in monitors {
        if k == 0 { origin = monitor.position }
        origin = {min(origin.x, monitor.position.x), min(origin.y, monitor.position.y)}
    }
    wanted: string = strings.to_lower(name, context.temp_allocator)
    for monitor, k in monitors {
        if !strings.contains(strings.to_lower(monitor.name, context.temp_allocator), wanted) { continue }
        return k, {monitor.position.x - origin.x, monitor.position.y - origin.y, monitor.size.x, monitor.size.y}, true
    }
    return -1, {}, false
}

displayName :: proc(option: string) -> string {
    name: string = strings.trim_space(option)
    if name == "" { name = strings.trim_space(os.get_env("DEMO_MONITOR", context.temp_allocator)) }
    if name == "" { name = kit.TestSetting("monitor") }
    return name
}

main :: proc() {
    options, ok := parseOptions(os.args[1:])
    _, viewport_ok := overrideText(options.viewport)
    if !ok || !viewport_ok {
        fmt.eprintln("usage: window_test <project folder> <scene> [--monitor <name>] [--renderer <method>] [--viewport WxH] [--timeout seconds] [--sound] [--on-top] [-- arguments of the scene]")
        os.exit(2)
    }

    rect_text: string = "any"
    screen: int = -1
    if name: string = displayName(options.monitor); name != "" {
        monitors: []karl2d.Monitor_Info = karl2d.get_monitors(context.temp_allocator)
        index, rect, found := findDisplay(monitors, name)
        if !found {
            fmt.eprintf("window_test: no connected display has \"%s\" in its name. Connected:", name)
            for monitor in monitors { fmt.eprintf(" \"%s\"", monitor.name) }
            fmt.eprintln()
            os.exit(2)
        }
        rect_text = fmt.tprintf("%d,%d,%d,%d,%d", index, rect[0], rect[1], rect[2], rect[3])
        screen = index
        fmt.printfln("window_test: windows on the display \"%s\" (%d x %d at %d, %d)", name, rect[2], rect[3], rect[0], rect[1])
    } else {
        fmt.println("window_test: no display named (monitor in demo_kit/test_settings.txt): the window goes where Godot puts it")
    }

    text, _ := overrideText(options.viewport)
    override_path: string = fmt.tprintf("%s/override.cfg", options.project)
    if data, err := os.read_entire_file(override_path, context.temp_allocator); err == nil && !strings.has_prefix(string(data), MARKER) {
        fmt.eprintfln("window_test: %s is there already and is not mine", override_path)
        os.exit(2)
    }
    if err := os.write_entire_file(override_path, transmute([]u8)text); err != nil {
        fmt.eprintfln("window_test: cannot write %s: %v", override_path, err)
        os.exit(2)
    }

    // a powered down display shows nothing (a handheld left alone): the same wake the demo windows do
    if kit.TestSettingOn("wake_screen", true) && kit.ScreenWake() { fmt.println("window_test: woke the screen") }
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "", "--path", options.project)
    if !options.sound { append(&command, "--audio-driver", "Dummy") }
    // Only `--screen` places the window: Godot centres it on the primary display by default whatever `--position` says, pulls a position given as a setting back to the primary one and did not
    // follow the setting of the initial screen
    if screen >= 0 { append(&command, "--screen", fmt.tprintf("%d", screen)) }
    if options.renderer != "" { append(&command, "--rendering-method", options.renderer) }
    append(&command, options.scene, "--")
    append(&command, ..options.rest)
    os.set_env("WINDOW_TEST_RECT", rect_text)

    binaries: []string = {os.get_env("GODOT", context.temp_allocator), "godot_console", "godot"}
    code: int = 2
    started: bool
    seen: GodotWindows
    godotWindows(&seen)          // those that are open already stay as they are
    seen.move = !options.on_top && os.get_env("DEMO_ON_TOP", context.temp_allocator) == "" && !kit.TestSettingOn("on_top", false)
    for binary in binaries {
        if binary == "" { continue }
        command[0] = binary
        process, start_error := os.process_start({command = command[:], stdout = os.stdout, stderr = os.stderr})
        if start_error != nil { continue }
        started = true
        // waited for in small steps: the window has to be found when it appears
        start: time.Tick = time.tick_now()
        state: os.Process_State
        wait_error: os.Error
        for {
            state, wait_error = os.process_wait(process, 100 * time.Millisecond)
            if wait_error != os.General_Error.Timeout || time.tick_since(start) >= time.Duration(options.timeout) * time.Second { break }
            godotWindows(&seen)
        }
        if wait_error != nil || !state.exited {
            fmt.eprintfln("window_test: stopped after %d s", options.timeout)
            _ = os.process_kill(process)
        } else {
            code = state.exit_code
        }
        break
    }
    if !started { fmt.eprintln("window_test: no Godot (godot_console or godot in PATH, or GODOT)") }
    _ = os.remove(override_path)
    os.exit(code)
}

@(test)
test_the_options_and_the_settings_of_a_run :: proc(t: ^testing.T) {
    options, ok := parseOptions({"project", "scene.tscn", "--renderer", "mobile", "--", "--monitor", "out"})
    testing.expect(t, ok)
    testing.expect_value(t, options.renderer, "mobile")
    testing.expect_value(t, options.monitor, "")                      // after "--" everything is the scene's
    testing.expect_value(t, len(options.rest), 2)
    _, ok = parseOptions({"project"})
    testing.expect(t, !ok)
    text, text_ok := overrideText("480x270")
    testing.expect(t, text_ok && strings.contains(text, "no_focus=true") && strings.contains(text, "viewport_height=270"))
    _, text_ok = overrideText("480")
    testing.expect(t, !text_ok)
}

@(test)
test_a_display_is_found_by_a_part_of_its_name_from_the_corner_of_all_displays :: proc(t: ^testing.T) {
    monitors: []karl2d.Monitor_Info = {{name = "UV320K", position = {0, 0}, size = {3840, 2160}}, {name = "Acme X270", position = {-1920, 500}, size = {1920, 1080}}}
    index, rect, found := findDisplay(monitors, "acme")
    testing.expect(t, found)
    testing.expect_value(t, index, 1)
    testing.expect_value(t, rect, [4]int{0, 500, 1920, 1080})
    index, rect, found = findDisplay(monitors, "UV32")
    testing.expect_value(t, rect, [4]int{1920, 0, 3840, 2160})
    _, _, found = findDisplay(monitors, "Dell")
    testing.expect(t, !found)
}
