#+build !js
// A browser on the phone, to load a built web page there: Firefox for Android (Mozilla's release APK, pinned version and checksum) and the check of a page. The page is served from the
// computer on loopback and reaches the phone through `adb reverse` (the cable, so no LAN address and no firewall question); a wrapper page around it prints one line to the console when the
// page has set `window.odinStarted` (or when it did not in time), and Firefox's console goes to logcat (`GeckoConsole`), which is read from the computer.
package cross_dev

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import web_serve "../web_file_server"

FIREFOX_VERSION :: "162.0.2"
FIREFOX_PACKAGE :: "org.mozilla.firefox"
FIREFOX_ARM64_SHA256 :: "1443acb8c0fdb4eb47252d44baf71a9b3fb17506f58bbb731a1d748f60aad13d" // measured on the download of 2026-12-31 (Mozilla publishes no checksum beside the APK)
FIREFOX_START_MS :: 30000       // the longest a page gets to start, the first launch of the browser included
PAGE_CHECK_FILE :: "phone_page_check.html"
PAGE_CHECK_MARK :: "ODIN_PAGE_CHECK"
PAGE_MIN_COLORS :: 4             // a page that drew something has more colours than its background; the picture of a blank page has one
PAGE_TOP_SHARE :: 0.15           // the share of the screenshot (from the top) that is the status bar and Firefox's toolbar: not counted

// Firefox for the phone, from Mozilla's archive (only the arm64 build is pinned: the phones here are arm64)
AndroidFirefoxInstall :: proc(adb: string, device: Android_Device, dir: string) -> string {
    if device.abi != "arm64-v8a" { return fmt.tprintf("no Firefox build is pinned for the CPU %q", device.abi) }
    file: string = fmt.tprintf("fenix-%s.multi.android-arm64-v8a.apk", FIREFOX_VERSION)
    url: string = fmt.tprintf("https://archive.mozilla.org/pub/fenix/releases/%s/android/fenix-%s-android-arm64-v8a/%s", FIREFOX_VERSION, FIREFOX_VERSION, file)
    return AndroidInstallFile(adb, device, dir, fmt.tprintf("firefox/%s", FIREFOX_VERSION), file, url, FIREFOX_ARM64_SHA256)
}

AndroidFirefoxThere :: proc(adb: string, device: Android_Device) -> bool {
    text, ok := AndroidRun(adb, device.serial, "shell", "pm", "list", "packages", FIREFOX_PACKAGE)
    return ok && strings.contains(text, fmt.tprintf("package:%s", FIREFOX_PACKAGE))
}

Phone_Screen :: struct {
    saver_was_on: bool,
}

// A sleeping screen or the screen saver (an always on clock here) keeps the browser out of the foreground and the page never runs: wake it, keep it on while the cable is in, no screen
// saver, no keyguard (one without a PIN). `AndroidScreenRestore` puts the settings back.
AndroidScreenOn :: proc(adb: string, device: Android_Device) -> (screen: Phone_Screen) {
    AndroidRun(adb, device.serial, "shell", "svc", "power", "stayon", "usb")
    saver, _ := AndroidRun(adb, device.serial, "shell", "settings", "get", "secure", "screensaver_enabled")
    if strings.trim_space(saver) == "1" {
        screen.saver_was_on = true
        AndroidRun(adb, device.serial, "shell", "settings", "put", "secure", "screensaver_enabled", "0")
    }
    AndroidRun(adb, device.serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP")
    AndroidRun(adb, device.serial, "shell", "input", "keyevent", "KEYCODE_MENU") // ends a screen saver that is running
    AndroidRun(adb, device.serial, "shell", "wm", "dismiss-keyguard")
    return
}

AndroidScreenRestore :: proc(adb: string, device: Android_Device, screen: Phone_Screen) {
    AndroidRun(adb, device.serial, "shell", "svc", "power", "stayon", "false")
    if screen.saver_was_on { AndroidRun(adb, device.serial, "shell", "settings", "put", "secure", "screensaver_enabled", "1") }
}

// The buttons that close what Firefox shows on its first start (the default browser question, the welcome and sync offers), in the order they are looked for
@(rodata)
FIREFOX_FIRST_RUN_BUTTONS := [?]string{"Cancel", "Not now", "Skip", "No thanks", "Maybe later", "Continue"}

// The middle of the node with `text` in a `uiautomator dump`: found by its text, so no screen size or language of the layout is assumed (English text: the phone's language is)
UiNodeCenter :: proc(dump, text: string) -> (x, y: int, found: bool) {
    needle: string = fmt.tprintf("text=\"%s\"", text)
    at: int = strings.index(dump, needle)
    if at < 0 { return }
    node_end: int = strings.index(dump[at:], "/>")
    node: string = dump[at:] if node_end < 0 else dump[at:][:node_end]
    marker: string = "bounds=\"["
    b: int = strings.index(node, marker)
    if b < 0 { return }
    numbers: [4]int
    count: int
    rest: string = node[b + len(marker) - 1:]
    value: int
    digits: bool
    for character in rest {
        if character >= '0' && character <= '9' {
            value = value * 10 + int(character - '0')
            digits = true
        } else {
            if digits && count < 4 {
                numbers[count] = value
                count += 1
            }
            value, digits = 0, false
            if character == '"' { break }
        }
    }
    if count < 4 { return }
    return (numbers[0] + numbers[2]) / 2, (numbers[1] + numbers[3]) / 2, true
}

// Starts Firefox and closes its first run screens by tapping their dismiss buttons, found in the screen dump by text. Stops when a screen has none of them (or after a few rounds).
// A Firefox that was used before has no such screen and the call changes nothing.
AndroidFirefoxFirstRun :: proc(adb: string, device: Android_Device) -> string {
    screen := AndroidScreenOn(adb, device)
    defer AndroidScreenRestore(adb, device, screen)
    AndroidRun(adb, device.serial, "shell", "am", "force-stop", FIREFOX_PACKAGE)
    // the launcher start shows the welcome screens; a VIEW intent opens the page without them (and after a cleared profile does not come to the front at all)
    if text, ok := AndroidRun(adb, device.serial, "shell", "monkey", "-p", FIREFOX_PACKAGE, "-c", "android.intent.category.LAUNCHER", "1"); !ok {
        return fmt.tprintf("Firefox did not start: %s", text)
    }
    defer AndroidRun(adb, device.serial, "shell", "am", "force-stop", FIREFOX_PACKAGE)
    quiet: int
    for _ in 0 ..< 12 {
        time.sleep(2 * time.Second)
        AndroidRun(adb, device.serial, "shell", "uibuf=/sdcard/odin_ui.xml; uiautomator dump $uibuf >/dev/null 2>&1")
        dump, _ := AndroidRun(adb, device.serial, "shell", "cat", "/sdcard/odin_ui.xml")
        tapped: bool
        for button in FIREFOX_FIRST_RUN_BUTTONS {
            x, y, found := UiNodeCenter(dump, button)
            if !found { continue }
            AndroidRun(adb, device.serial, "shell", "input", "tap", fmt.tprintf("%d", x), fmt.tprintf("%d", y))
            tapped = true
            break
        }
        quiet = 0 if tapped else quiet + 1
        if quiet >= 2 { break }
    }
    AndroidRun(adb, device.serial, "shell", "rm", "-f", "/sdcard/odin_ui.xml")
    return ""
}

// What a screenshot of the phone says about the page: the number of different colours (counted up to `limit`) and the share of the page area (below the status bar and the browser's
// toolbar) that is not the page's most common colour, its "ink". A blank or black page has one colour and no ink; the share is the baseline a demo is held to.
PagePictureStats :: proc(path: string, limit: int) -> (colors: int, share: f32, ok: bool) {
    picture, error := png.load_from_file(path, allocator = context.temp_allocator)
    if error != nil || picture == nil { return 0, 0, false }
    defer image.destroy(picture, context.temp_allocator)
    colors, share = PageImageStats(picture.pixels[:], picture.width, picture.height, picture.channels, limit)
    return colors, share, true
}

PageImageStats :: proc(pixels: []u8, width, height, channels, limit: int) -> (colors: int, share: f32) {
    if channels < 3 || width <= 0 || height <= 0 { return 0, 0 }
    seen: [64][3]u8
    counts: [64]int
    overflow, total: int
    for y in int(f32(height) * PAGE_TOP_SHARE) ..< height {
        for x in 0 ..< width {
            at: int = (y * width + x) * channels
            color: [3]u8 = {pixels[at], pixels[at + 1], pixels[at + 2]}
            total += 1
            found: bool
            for i in 0 ..< colors {
                if seen[i] == color {
                    counts[i] += 1
                    found = true
                    break
                }
            }
            if found { continue }
            if colors >= len(seen) {
                overflow += 1 // many more colours than the table holds: all of them are ink
                continue
            }
            seen[colors] = color
            counts[colors] = 1
            colors += 1
        }
    }
    if total == 0 { return 0, 0 }
    background: int
    for i in 0 ..< colors { background = max(background, counts[i]) }
    if overflow > 0 { colors = max(colors, limit) }
    return colors, f32(total - background) / f32(total)
}

// The page that wraps the built one: same origin (an iframe of `index.html`), it looks every 100 ms at `odinStarted` of the inner window and prints the verdict as one console line
PageCheckWrapper :: proc(timeout_ms: int) -> string {
    text :: `<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head><body style="margin:0"><iframe id="page" src="index.html" style="border:0;width:100vw;height:100vh"></iframe><script>
var waited = 0;
var timer = setInterval(function () {
  waited += 100;
  var started = false;
  try { started = document.getElementById("page").contentWindow.odinStarted === true; } catch (e) {}
  if (started) { clearInterval(timer); console.log("@MARK@ started after " + waited + " ms"); fetch("/@MARK@?started"); }
  else if (waited >= @LIMIT@) { clearInterval(timer); console.log("@MARK@ not started after " + waited + " ms"); fetch("/@MARK@?failed"); }
}, 100);
</script></body></html>
`
    marked, _ := strings.replace_all(text, "@MARK@", PAGE_CHECK_MARK, context.temp_allocator)
    limited, _ := strings.replace_all(marked, "@LIMIT@", fmt.tprintf("%d", timeout_ms), context.temp_allocator)
    return limited
}

// What the page said: the server of the check sees the request `/ODIN_PAGE_CHECK?started` or `?failed`
Page_Report :: struct {
    state: int, // 0 nothing yet, 1 started, 2 failed (atomic: the server runs on its own thread)
}

pageReport :: proc(target: string, user: rawptr) {
    report: ^Page_Report = cast(^Page_Report)user
    if target == "/" + PAGE_CHECK_MARK + "?started" { sync.atomic_store(&report.state, 1) }
    if target == "/" + PAGE_CHECK_MARK + "?failed" { sync.atomic_store(&report.state, 2) }
}

// The verdict line of a logcat dump: the last line that carries the mark. started is false for "not started", ok false when there is no line yet
PageCheckVerdict :: proc(logcat: string) -> (started: bool, line: string, ok: bool) {
    rest: string = logcat
    for text in strings.split_lines_iterator(&rest) {
        at: int = strings.index(text, PAGE_CHECK_MARK)
        if at < 0 { continue }
        line = strings.trim_space(text[at:])
        started = !strings.contains(line, "not started")
        ok = true
    }
    return
}

@(private = "file")
ServeJob :: struct {
    server: ^web_serve.Server,
    stop:   bool,
}

// Loads the built page of `directory` (it has an index.html) in Firefox on the phone and says whether it started. report: what happened (the console lines of Firefox when it did not).
AndroidPageCheck :: proc(adb: string, device: Android_Device, directory: string, picture := "", min_colors := PAGE_MIN_COLORS, min_share: f32 = 0) -> (passed: bool, report: string, share: f32) {
    if !AndroidFirefoxThere(adb, device) { return false, "Firefox is not on the phone (odin run tool/cross_dev -- android firefox-install)", 0 }
    if !os.exists(fmt.tprintf("%s/index.html", directory)) { return false, fmt.tprintf("%s has no index.html: build the page first", directory), 0 }
    wrapper_path: string = fmt.tprintf("%s/%s", directory, PAGE_CHECK_FILE)
    if os.write_entire_file(wrapper_path, PageCheckWrapper(FIREFOX_START_MS)) != nil { return false, "the wrapper page could not be written", 0 }
    defer os.remove(wrapper_path)

    server: web_serve.Server
    said: Page_Report
    if !web_serve.ServerInit(&server, {directory = directory, port = 0, on_request = pageReport, user = &said}) { return false, "no free port on the loopback address", 0 }
    defer web_serve.ServerShutdown(&server)
    job: ServeJob = {server = &server}
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(&job, proc(job: ^ServeJob) {
        web_serve.ServerRun(job.server, &job.stop)
    })
    defer {
        sync.atomic_store(&job.stop, true)
        thread.join(runner)
        thread.destroy(runner)
    }

    port: string = fmt.tprintf("tcp:%d", server.port)
    if text, ok := AndroidRun(adb, device.serial, "reverse", port, port); !ok { return false, fmt.tprintf("adb reverse failed: %s", text), 0 }
    defer AndroidRun(adb, device.serial, "reverse", "--remove", port)
    screen := AndroidScreenOn(adb, device)
    defer AndroidScreenRestore(adb, device, screen)
    AndroidRun(adb, device.serial, "logcat", "-c")
    AndroidRun(adb, device.serial, "shell", "am", "force-stop", FIREFOX_PACKAGE)
    url: string = fmt.tprintf("http://127.0.0.1:%d/%s", server.port, PAGE_CHECK_FILE)
    if text, ok := AndroidRun(adb, device.serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", url, FIREFOX_PACKAGE); !ok {
        return false, fmt.tprintf("Firefox did not start: %s", text), 0
    }
    defer {
        AndroidRun(adb, device.serial, "shell", "am", "force-stop", FIREFOX_PACKAGE)
        // without it the window that was in front before (a black Termux:X11) comes back and looks like a failed page
        AndroidRun(adb, device.serial, "shell", "input", "keyevent", "KEYCODE_HOME")
    }

    deadline: time.Time = time.time_add(time.now(), (FIREFOX_START_MS + 15000) * time.Millisecond)
    for time.diff(time.now(), deadline) > 0 {
        time.sleep(200 * time.Millisecond)
        switch sync.atomic_load(&said.state) {
        case 1:
            if min_colors <= 0 && min_share <= 0 && picture == "" { return true, "the page started in Firefox on the phone", 0 }
            // a few frames of the page first: a picture taken at the first frame shows the browser's flash, not the page
            time.sleep(3 * time.Second)
            path: string = picture if picture != "" else fmt.tprintf("%s/odin_page_%d.png", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
            AndroidRun(adb, device.serial, "shell", "screencap", "-p", "/sdcard/odin_page.png")
            AndroidRun(adb, device.serial, "pull", "/sdcard/odin_page.png", path)
            AndroidRun(adb, device.serial, "shell", "rm", "-f", "/sdcard/odin_page.png")
            defer if picture == "" { os.remove(path) }
            colors, ink, counted := PagePictureStats(path, 64)
            if !counted { return false, "the page started, but its picture could not be read", 0 }
            if colors < min_colors { return false, fmt.tprintf("the page started but shows only %d colours (at least %d expected): it drew nothing", colors, min_colors), ink }
            if ink < min_share { return false, fmt.tprintf("the page draws less than before: %.4f of its area is not background, the stored value needs %.4f", ink, min_share), ink }
            return true, fmt.tprintf("the page started in Firefox on the phone; %d or more colours, %.4f of the area drawn", colors, ink), ink
        case 2: return false, "the page did not set window.odinStarted in time (Firefox on the phone)", 0
        }
    }
    dump, _ := AndroidRun(adb, device.serial, "logcat", "-d", "-s", "GeckoSession", "GeckoRuntime", "Gecko")
    return false, fmt.tprintf("the page did not report in time (%d requests reached the server); log of Firefox:\n%s", server.request_count, dump), 0
}

@(test)
test_the_verdict_of_the_wrapper_page_is_read_from_logcat :: proc(t: ^testing.T) {
    started, line, ok := PageCheckVerdict("I/GeckoConsole(1): x\nI/GeckoConsole(1): ODIN_PAGE_CHECK started after 300 ms\n")
    testing.expect(t, ok && started)
    testing.expect_value(t, line, "ODIN_PAGE_CHECK started after 300 ms")
    started, _, ok = PageCheckVerdict("I/GeckoConsole(1): ODIN_PAGE_CHECK not started after 30000 ms\n")
    testing.expect(t, ok && !started)
    _, _, ok = PageCheckVerdict("I/GeckoConsole(1): nothing\n")
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(PageCheckWrapper(1000), "waited >= 1000"))
}

@(test)
test_a_button_is_found_in_the_screen_dump_by_its_text :: proc(t: ^testing.T) {
    dump: string = `<hierarchy><node index="0" text="Open all your links" bounds="[10,20][30,40]" /><node index="1" text="Not now" resource-id="x" bounds="[120,1572][960,1692]" /></hierarchy>`
    x, y, found := UiNodeCenter(dump, "Not now")
    testing.expect(t, found)
    testing.expect_value(t, x, 540)
    testing.expect_value(t, y, 1632)
    _, _, other := UiNodeCenter(dump, "Cancel")
    testing.expect(t, !other)
}

@(test)
test_a_blank_picture_has_one_colour_and_no_ink :: proc(t: ^testing.T) {
    blank: [10 * 20 * 3]u8
    colors, share := PageImageStats(blank[:], 10, 20, 3, 4)
    testing.expect_value(t, colors, 1)
    testing.expect_value(t, share, 0)
    drawn: [10 * 20 * 3]u8
    for i in 0 ..< 10 { drawn[(10 * 20 * 3) - 3 * (i + 1)] = u8(i * 20 + 20) } // the last ten pixels differ
    colors, share = PageImageStats(drawn[:], 10, 20, 3, 4)
    testing.expect(t, colors >= 4)
    rows: f32 = 20 - f32(int(f32(20) * PAGE_TOP_SHARE)) // the rows that are counted
    testing.expect(t, abs(share - 10 / (rows * 10)) < 0.0001)
    top_only: [10 * 20 * 3]u8
    top_only[0] = 255 // inside the part that is not counted
    _, share = PageImageStats(top_only[:], 10, 20, 3, 4)
    testing.expect_value(t, share, 0)
}
