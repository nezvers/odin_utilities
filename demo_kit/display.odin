#+build !js
package demo_kit

// Which display a demo window is put on when the demos are tested in a window. The person says it with the environment variable DEMO_MONITOR: a part of the name of
// the display, without regard to case ("dell" for "DELL U2720Q"). Without it the window opens where the operating system puts it. The captures tool sets it from its
// `--monitor` option or from a local file (see tool/captures/main.odin), the backends (glue_raylib, glue_karl2d) move the window there and make its size the one the
// demo asked for, whatever the scaling of that display is (Windows can scale a window by 125 %, 150 %: a picture of a scaled window is bigger than the stored one).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

DISPLAY_ENV :: "DEMO_MONITOR"
DISPLAY_RECT_ENV :: "DEMO_MONITOR_RECT"         // "x,y,width,height" of the display on the desktop, set by the captures tool for the backends that cannot read names (raylib)

DISPLAY_ANY :: "any"                            // the wish for no particular display: the windows open where the operating system puts them

// The wanted display: a part of its name, empty for no wish.
DisplayRequest :: proc() -> string {
    request: string = strings.trim_space(os.get_env(DISPLAY_ENV, context.temp_allocator))
    return "" if request == DISPLAY_ANY else request
}

// For a tool that opens test windows: what it was told about the display, by its `--monitor` option, else DEMO_MONITOR, else the test settings; "" when nothing says one.
// `folder` is the demo_kit folder (default: the one of this source).
TestDisplayRequest :: proc(option: string, folder: string = #directory) -> string {
    request: string = strings.trim_space(option)
    if request == "" { request = strings.trim_space(os.get_env(DISPLAY_ENV, context.temp_allocator)) }
    if request == "" { request = TestSetting("monitor", folder) }
    return request
}

// The display of `request` among the connected ones: its index, or -1 when the operating system may choose (DISPLAY_ANY, or nothing is said and there is no choice to make).
// A `problem` has to end the tool before a window opens: with several displays and no name the windows would cover the one somebody works on. That happened with a tool
// that was built in a worktree and run after the worktree was removed: the settings are read from the folder of the source, so they were silently gone.
TestDisplayFind :: proc(request: string, names: []string, folder: string = #directory) -> (index: int, problem: string) {
    if request == DISPLAY_ANY { return -1, "" }
    if request == "" {
        if len(names) <= 1 { return -1, "" }
        if !os.exists(strings.concatenate({folder, "/", TEST_SETTINGS_DEFAULT}, context.temp_allocator)) {
            return -1, fmt.tprintf("the test settings are gone: this program was built from %s, which is not there any more. Build it again in the checkout you work in, or name the display with --monitor. Connected: %s",
                folder, displaysListed(names))
        }
        return -1, fmt.tprintf("several displays are connected and none is named for the test windows: write `monitor: <part of its name>` in demo_kit/%s, or say --monitor <name> (`%s`: where the system puts them). Connected: %s",
            TEST_SETTINGS_LOCAL, DISPLAY_ANY, displaysListed(names))
    }
    for name, k in names { if DisplayMatches(name, request) { return k, "" } }
    return -1, fmt.tprintf("no connected display has \"%s\" in its name. Connected: %s", request, displaysListed(names))
}

displaysListed :: proc(names: []string) -> string {
    listed: []string = make([]string, len(names), context.temp_allocator)
    for name, k in names { listed[k] = fmt.tprintf("\"%s\"", name) }
    return strings.join(listed, ", ", context.temp_allocator)
}

// Where the wanted display is on the desktop, when the captures tool found it out: x, y, width, height in pixels.
DisplayRect :: proc() -> (rect: [4]int, ok: bool) {
    text: string = strings.trim_space(os.get_env(DISPLAY_RECT_ENV, context.temp_allocator))
    if text == "" { return }
    parts: []string = strings.split(text, ",", context.temp_allocator)
    if len(parts) != 4 { return }
    for part, i in parts {
        value, parsed := strconv.parse_int(strings.trim_space(part))
        if !parsed { return }
        rect[i] = value
    }
    return rect, true
}

// Does the name of a display hold the request (without regard to case)?
DisplayMatches :: proc(name: string, request: string) -> bool {
    return strings.contains(strings.to_lower(name, context.temp_allocator), strings.to_lower(request, context.temp_allocator))
}

@(test)
test_a_test_window_never_goes_to_a_display_nobody_chose :: proc(t: ^testing.T) {
    two: []string = {"Acme X270", "UV320K"}
    index, problem := TestDisplayFind("uv32", two)
    testing.expect(t, index == 1 && problem == "", "a part of the name, any case")
    index, problem = TestDisplayFind("Dell", two)
    testing.expect(t, index == -1 && strings.contains(problem, "\"Acme X270\", \"UV320K\""), "an unknown name is a problem that lists the displays")
    index, problem = TestDisplayFind("", two)
    testing.expect(t, index == -1 && strings.contains(problem, TEST_SETTINGS_LOCAL), "no name with two displays is a problem")
    index, problem = TestDisplayFind("", two, #directory + "/no_such_folder")
    testing.expect(t, index == -1 && strings.contains(problem, "not there any more"), "a program whose source folder is gone says so")
    index, problem = TestDisplayFind(DISPLAY_ANY, two)
    testing.expect(t, index == -1 && problem == "", "the system may choose when that is the wish")
    index, problem = TestDisplayFind("", two[:1], #directory + "/no_such_folder")
    testing.expect(t, index == -1 && problem == "", "one display leaves nothing to choose")
    testing.expect_value(t, TestDisplayRequest(" uv32 "), "uv32")
}
