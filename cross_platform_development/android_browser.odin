#+build !js
// A browser on the phone, to load a built web page there: Firefox for Android (Mozilla's release APK, pinned version and checksum) and the check of a page. The page is served from the
// computer on loopback and reaches the phone through `adb reverse` (the cable, so no LAN address and no firewall question); a wrapper page around it prints one line to the console when the
// page has set `window.odinStarted` (or when it did not in time), and Firefox's console goes to logcat (`GeckoConsole`), which is read from the computer.
package cross_dev

import "base:intrinsics"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import dm "../device_monitoring"
import web_serve "../web_file_server"

FIREFOX_VERSION :: "162.0.2"
FIREFOX_PACKAGE :: "org.mozilla.firefox"
FIREFOX_ARM64_SHA256 :: "1443acb8c0fdb4eb47252d44baf71a9b3fb17506f58bbb731a1d748f60aad13d" // measured on the download of 2026-12-31 (Mozilla publishes no checksum beside the APK)
FIREFOX_SCRIPTS_START_MS :: 150000 // the same for a page that plays its scripts (spatial/geometry3d and web_build did not start in 45 s)
FIREFOX_START_MS :: 30000       // the longest a page gets to start, the first launch of the browser included
PAGE_CHECK_FILE :: "phone_page_check.html"
PAGE_CHECK_MARK :: "ODIN_PAGE_CHECK"
PAGE_MIN_COLORS :: 4             // a page that drew something has more colours than its background; the picture of a blank page has one
PAGE_GRID :: 8                  // the page area is cut into PAGE_GRID x PAGE_GRID cells; a cell has ink when 0.5 % of its pixels are not the background
PAGE_CELLS_MIN :: 16           // a stored mask with fewer cells is not checked: a few moving dots (a particle demo) land in other cells every time
PAGE_FRAME_SLOWER :: 1.5         // a page may take this many times the stored frame time (plus PAGE_FRAME_SLACK_MS): the phone's clock speed and the load of its other apps move it a little, a real slowdown a lot
PAGE_FRAME_SLACK_MS :: 4.0     // added to that, so a page that stores 16.7 ms (the display's rate) is not failed by 25.1 ms alone
PAGE_CELLS_KEPT :: 0.6          // a page has to have ink in this part of the cells that had ink when its baseline was stored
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

// The middle of the lowest wide button of a screen in a `uiautomator dump`: a clickable node without a description that is at least 60 % of the screen wide and starts in its lower
// half. The first run screens of Firefox (Compose, no resource ids, text in the phone's language) end in such a button; used when none of the known words is on the screen.
UiLowestWideButton :: proc(dump: string) -> (x, y: int, found: bool) {
    Box :: struct { left, top, right, bottom: int }
    screen, best: Box
    candidates: [128]Box // the clickable ones; a screen has a few dozen nodes
    candidate_count: int
    rest: string = dump
    for {
        at: int = strings.index(rest, "<node ")
        if at < 0 { break }
        rest = rest[at + 1:]
        end: int = strings.index(rest, ">")
        if end < 0 { break }
        node: string = rest[:end]
        b: int = strings.index(node, "bounds=\"[")
        if b < 0 { continue }
        numbers: [4]int
        count: int
        value: int
        digits: bool
        for character in node[b + len("bounds=\"["):] {
            if character >= '0' && character <= '9' {
                value = value * 10 + int(character - '0')
                digits = true
                continue
            }
            if digits && count < 4 {
                numbers[count] = value
                count += 1
            }
            value, digits = 0, false
            if character == '"' || count == 4 { break }
        }
        if count < 4 { continue }
        box: Box = {numbers[0], numbers[1], numbers[2], numbers[3]}
        screen.right = max(screen.right, box.right)
        screen.bottom = max(screen.bottom, box.bottom)
        if !strings.contains(node, "clickable=\"true\"") || !strings.contains(node, "content-desc=\"\"") { continue }
        if candidate_count < len(candidates) {
            candidates[candidate_count] = box
            candidate_count += 1
        }
    }
    // a root view that covers the screen is clickable too: only wide boxes that start in the lower half count
    for box in candidates[:candidate_count] {
        if (box.right - box.left) * 10 >= screen.right * 6 && box.top * 2 >= screen.bottom && box.bottom > best.bottom { best = box }
    }
    if best.bottom == 0 { return }
    return (best.left + best.right) / 2, (best.top + best.bottom) / 2, true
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
    quiet, fallbacks: int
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
        if !tapped && fallbacks < 3 {
            // the phone is not in English: the lowest wide button is the way on
            if x, y, found := UiLowestWideButton(dump); found {
                AndroidRun(adb, device.serial, "shell", "input", "tap", fmt.tprintf("%d", x), fmt.tprintf("%d", y))
                tapped = true
                fallbacks += 1
            }
        }
        quiet = 0 if tapped else quiet + 1
        if quiet >= 2 { break }
    }
    AndroidRun(adb, device.serial, "shell", "rm", "-f", "/sdcard/odin_ui.xml")
    return ""
}

// What is stored of a page and compared again: how much of the page area is ink and which cells of a coarse grid hold ink (bit y * PAGE_GRID + x), so a half drawn page
// loses whole cells even when it draws a lot in total (a demo that draws little has a small share, but its cells still tell where it draws)
Page_Baseline :: struct {
    share: f32,
    cells: u64,
    frame_ms: f32, // average time between two animation frames of the page after its start (0: not measured); the display's rate is the floor (16.7 ms at 60 Hz), a heavy page is above it
}

// The cells of `now` that held ink in `stored`, as a share of the cells that held ink there; 1 when nothing, or too little to tell, is stored
PageCellsKept :: proc(stored, now: u64) -> f32 {
    wanted: int = int(intrinsics.count_ones(stored))
    if wanted < PAGE_CELLS_MIN { return 1 }
    return f32(intrinsics.count_ones(stored & now)) / f32(wanted)
}

// What a screenshot of the phone says about the page: the number of different colours (counted up to `limit`), the share of the page area (below the status bar and the browser's
// toolbar) that is not the page's most common colour, its "ink", and the grid of cells that hold ink. A blank or black page has one colour and no ink.
PagePictureStats :: proc(path: string, limit: int) -> (colors: int, measured: Page_Baseline, ok: bool) {
    picture, error := png.load_from_file(path, allocator = context.temp_allocator)
    if error != nil || picture == nil { return 0, {}, false }
    defer image.destroy(picture, context.temp_allocator)
    colors, measured = PageImageStats(picture.pixels[:], picture.width, picture.height, picture.channels, limit)
    return colors, measured, true
}

// The number of different colours of the whole screenshot (up to `limit`): a native program owns the screen, no browser bars to skip
PictureColorsWhole :: proc(path: string, limit: int) -> (colors: int, ok: bool) {
    picture, error := png.load_from_file(path, allocator = context.temp_allocator)
    if error != nil || picture == nil || picture.channels < 3 { return 0, false }
    defer image.destroy(picture, context.temp_allocator)
    seen: [dynamic][3]u8
    seen.allocator = context.temp_allocator
    for at := 0; at + 2 < len(picture.pixels); at += picture.channels {
        color: [3]u8 = {picture.pixels[at], picture.pixels[at + 1], picture.pixels[at + 2]}
        found: bool
        for known in seen { if known == color { found = true; break } }
        if !found {
            append(&seen, color)
            if len(seen) >= limit { break }
        }
    }
    return len(seen), true
}

PageImageStats :: proc(pixels: []u8, width, height, channels, limit: int) -> (colors: int, measured: Page_Baseline) {
    if channels < 3 || width <= 0 || height <= 0 { return 0, {} }
    seen: [64][3]u8
    counts: [64]int
    overflow, total: int
    top: int = int(f32(height) * PAGE_TOP_SHARE)
    for y in top ..< height {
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
    if total == 0 { return 0, {} }
    background, background_at: int
    for i in 0 ..< colors {
        if counts[i] > background { background, background_at = counts[i], i }
    }
    measured.share = f32(total - background) / f32(total)
    // the grid: a second pass, the cells of the page area
    ink: [PAGE_GRID * PAGE_GRID]int
    for y in top ..< height {
        cell_y: int = (y - top) * PAGE_GRID / (height - top)
        for x in 0 ..< width {
            at: int = (y * width + x) * channels
            color: [3]u8 = {pixels[at], pixels[at + 1], pixels[at + 2]}
            if color == seen[background_at] { continue }
            ink[cell_y * PAGE_GRID + x * PAGE_GRID / width] += 1
        }
    }
    cell_pixels: int = max(1, total / (PAGE_GRID * PAGE_GRID))
    for count, i in ink {
        if count * 200 >= cell_pixels && count > 0 { measured.cells |= u64(1) << u64(i) }
    }
    if overflow > 0 { colors = max(colors, limit) }
    return
}

// The page that wraps the built one: same origin (an iframe of `index.html`), it looks every 100 ms at `odinStarted` of the inner window and prints the verdict as one console line
// With `console_until` the wrapper also takes the console of the page (the same origin: its console functions are replaced as soon as the page's document is there, long before the wasm
// has run) and, when a line holds that text, sends everything the page printed to the server in pieces (Firefox's release build does not write the page console to logcat).
PageCheckWrapper :: proc(timeout_ms: int, console_until := "") -> string {
    text :: `<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head><body style="margin:0"><iframe id="page" src="index.html" style="border:0;width:100vw;height:100vh"></iframe><script>
var waited = 0;
var timer = setInterval(function () {
  waited += 100;
  var started = false;
  try { started = document.getElementById("page").contentWindow.odinStarted === true; } catch (e) {}
  if (started) { clearInterval(timer); console.log("@MARK@ started after " + waited + " ms"); fetch("/@MARK@?started"); setTimeout(measure, 1000); }
  else if (waited >= @LIMIT@) { clearInterval(timer); console.log("@MARK@ not started after " + waited + " ms"); fetch("/@MARK@?failed"); }
}, 100);
// the time between the animation frames of the page, counted a second after its start (the first frames compile shaders and load textures): 90 frames or 4 s
function measure() {
  var w = document.getElementById("page").contentWindow;
  var n = 0, first = 0;
  function step(now) {
    if (n === 0) { first = now; }
    n += 1;
    if (n < 91 && now - first < 4000) { w.requestAnimationFrame(step); return; }
    var canvas = w.document.getElementById("webgl-canvas");
    if (canvas) { fetch("/@MARK@?canvas=" + canvas.width + "x" + canvas.height + "@" + w.devicePixelRatio); }
    fetch("/@MARK@?frames=" + ((now - first) / (n - 1)).toFixed(2));
  }
  w.requestAnimationFrame(step);
}
// DEMO_PHONE_DPR=1 renders the page at fewer pixels (the phone's ratio is 3: 9 times the pixels of 1), to tell a page that waits for the fill rate from one that waits for the CPU
var dprTimer = setInterval(function () {
  try {
    var w = document.getElementById("page").contentWindow;
    if (w.__dprSet || w.location.href.indexOf("index.html") < 0) { return; }
    w.__dprSet = true;
    Object.defineProperty(w, "devicePixelRatio", { value: @DPR@ });
    clearInterval(dprTimer);
  } catch (e) {}
}, 5);
@HOOK@
</script></body></html>
`
    hook :: `var lines = [];
async function sendAll() {
  var all = lines.join("\n");
  for (var i = 0; i < all.length; i += 300) { await fetch("/@MARK@?log=" + encodeURIComponent(all.slice(i, i + 300))); }
  fetch("/@MARK@?logdone");
}
setInterval(function () {
  try {
    var w = document.getElementById("page").contentWindow;
    if (w.__odinHooked || w.location.href.indexOf("index.html") < 0) { return; }
    w.__odinHooked = true;
    ["log", "info", "warn", "error"].forEach(function (kind) {
      var original = w.console[kind].bind(w.console);
      w.console[kind] = function () {
        var line = Array.prototype.slice.call(arguments).join(" ");
        lines.push(line);
        original.apply(null, arguments);
        if (line.indexOf("@UNTIL@") >= 0) { sendAll(); }
      };
    });
  } catch (e) {}
}, 5);`
    with_hook, _ := strings.replace_all(text, "@HOOK@", hook if console_until != "" else "", context.temp_allocator)
    with_until, _ := strings.replace_all(with_hook, "@UNTIL@", console_until, context.temp_allocator)
    marked, _ := strings.replace_all(with_until, "@MARK@", PAGE_CHECK_MARK, context.temp_allocator)
    dpr_env: string = os.get_env("DEMO_PHONE_DPR", context.temp_allocator)
    with_dpr, _ := strings.replace_all(marked, "@DPR@", dpr_env if dpr_env != "" else "w.devicePixelRatio", context.temp_allocator)
    limited, _ := strings.replace_all(with_dpr, "@LIMIT@", fmt.tprintf("%d", timeout_ms), context.temp_allocator)
    return limited
}

// What the page said: the server of the check sees the request `/ODIN_PAGE_CHECK?started` or `?failed`
Page_Report :: struct {
    state:      int,    // 0 nothing yet, 1 started, 2 failed (atomic: the server runs on its own thread)
    canvas:     [48]u8, // "<width>x<height>@<device pixel ratio>" of the page's canvas, what it renders at (written before frame_x100, which is the flag that it is there)
    frame_x100: int,    // the average frame time of the page in hundredths of a millisecond, 0 until the wrapper has measured it (atomic)
    log_done:   int,    // 1 when the console log is complete: a page whose scripts end in a few frames sends it before it says it started, so it is a flag of its own
    log:        [65536]u8, // what the page printed, in the pieces `?log=` brought (written by the server's thread before state 3, read after it)
    log_length: int,
}

// The scripts of a page built with DEMO_TEST: `until` is the text of the line that ends them, the log comes back in `log` (a temp allocated copy)
Page_Scripts :: struct {
    until:      string,
    timeout_ms: int,
    log:        string,
}

// `text` with its %XX escapes decoded, appended to `buffer` at `at`; returns the new length (what does not fit is dropped)
PercentDecodeInto :: proc(buffer: []u8, at: int, text: string) -> int {
    length: int = at
    hex :: proc(c: u8) -> int {
        switch {
        case c >= '0' && c <= '9': return int(c - '0')
        case c >= 'a' && c <= 'f': return int(c - 'a') + 10
        case c >= 'A' && c <= 'F': return int(c - 'A') + 10
        }
        return -1
    }
    i: int
    for i < len(text) {
        value: u8 = text[i]
        if value == '%' && i + 2 < len(text) + 0 && hex(text[i + 1]) >= 0 && hex(text[i + 2]) >= 0 {
            value = u8(hex(text[i + 1]) * 16 + hex(text[i + 2]))
            i += 2
        }
        if length < len(buffer) {
            buffer[length] = value
            length += 1
        }
        i += 1
    }
    return length
}

pageReport :: proc(target: string, user: rawptr) {
    report: ^Page_Report = cast(^Page_Report)user
    if target == "/" + PAGE_CHECK_MARK + "?started" { sync.atomic_store(&report.state, 1) }
    if target == "/" + PAGE_CHECK_MARK + "?failed" { sync.atomic_store(&report.state, 2) }
    if piece, found := strings.substring_from(target, len("/" + PAGE_CHECK_MARK + "?log=")); found && strings.has_prefix(target, "/" + PAGE_CHECK_MARK + "?log=") {
        report.log_length = PercentDecodeInto(report.log[:], report.log_length, piece)
    }
    if value, found := strings.substring_from(target, len("/" + PAGE_CHECK_MARK + "?canvas=")); found && strings.has_prefix(target, "/" + PAGE_CHECK_MARK + "?canvas=") {
        PercentDecodeInto(report.canvas[:], 0, value)
    }
    if value, found := strings.substring_from(target, len("/" + PAGE_CHECK_MARK + "?frames=")); found && strings.has_prefix(target, "/" + PAGE_CHECK_MARK + "?frames=") {
        ms, _ := strconv.parse_f32(value)
        sync.atomic_store(&report.frame_x100, int(ms * 100))
    }
    if target == "/" + PAGE_CHECK_MARK + "?logdone" { sync.atomic_store(&report.log_done, 1) }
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
// A page that never started may be held back by the first run screens of a Firefox whose profile was cleared (a VIEW intent does not come to the front then): they are closed
// once and the page is tried again, so the check does not depend on `firefox-install` having been run since the last reset.
AndroidPageCheck :: proc(adb: string, device: Android_Device, directory: string, picture := "", min_colors := PAGE_MIN_COLORS, stored: Page_Baseline = {}, touch := false, scripts: ^Page_Scripts = nil) -> (passed: bool, report: string, measured: Page_Baseline) {
    uptime_before: f64 = AndroidUptime(adb, device)
    passed, report, measured = androidPageCheckOnce(adb, device, directory, picture, min_colors, stored, touch, scripts)
    if !passed && strings.has_prefix(report, "the page did not") {
        if failed := AndroidFirefoxFirstRun(adb, device); failed == "" {
            again, again_report, again_measured := androidPageCheckOnce(adb, device, directory, picture, min_colors, stored, touch, scripts)
            if again { return again, fmt.tprintf("%s (after closing the first run screens of Firefox)", again_report), again_measured }
        }
    }
    // the phone restarted by itself during a check (2026-12-31: a kernel panic in the Mali driver while Firefox was stopped; `dumpsys dropbox --print SYSTEM_LAST_KMSG` has the dump): the page's verdict means nothing then
    if uptime_after: f64 = AndroidUptime(adb, device); uptime_before > 0 && uptime_after > 0 && uptime_after < uptime_before {
        return false, fmt.tprintf("the phone restarted during the check (up %.0f s before, %.0f s after): %s", uptime_before, uptime_after, report), measured
    }
    // a hot phone throttles: its frame times are worth less (device_monitoring)
    report = fmt.tprintf("%s%s", report, AndroidWarmNote(adb, device))
    return
}

// Seconds the phone has been up (/proc/uptime), 0 when it does not answer
AndroidUptime :: proc(adb: string, device: Android_Device) -> f64 {
    text, ok := AndroidRun(adb, device.serial, "shell", "cat", "/proc/uptime")
    if !ok { return 0 }
    seconds, _ := dm.ParseUptime(text)
    return seconds
}

@(test)
test_the_uptime_text_of_the_phone_is_one_number :: proc(t: ^testing.T) {
    seconds, ok := dm.ParseUptime("223847.21 700000.50\n")
    testing.expect(t, ok && seconds > 223847 && seconds < 223848)
}

androidPageCheckOnce :: proc(adb: string, device: Android_Device, directory: string, picture: string, min_colors: int, stored: Page_Baseline, touch: bool, scripts: ^Page_Scripts) -> (passed: bool, report: string, measured: Page_Baseline) {
    if !AndroidFirefoxThere(adb, device) { return false, "Firefox is not on the phone (odin run tool/cross_dev -- android firefox-install)", {} }
    if !os.exists(fmt.tprintf("%s/index.html", directory)) { return false, fmt.tprintf("%s has no index.html: build the page first", directory), {} }
    wrapper_path: string = fmt.tprintf("%s/%s", directory, PAGE_CHECK_FILE)
    // a page that plays its scripts runs several frames of them before its first frame is shown: it gets longer to start
    start_ms: int = FIREFOX_START_MS if scripts == nil else FIREFOX_SCRIPTS_START_MS
    if os.write_entire_file(wrapper_path, PageCheckWrapper(start_ms, scripts.until if scripts != nil else "")) != nil { return false, "the wrapper page could not be written", {} }
    defer os.remove(wrapper_path)

    server: web_serve.Server
    said: Page_Report
    if !web_serve.ServerInit(&server, {directory = directory, port = 0, on_request = pageReport, user = &said}) { return false, "no free port on the loopback address", {} }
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
    if text, ok := AndroidRun(adb, device.serial, "reverse", port, port); !ok { return false, fmt.tprintf("adb reverse failed: %s", text), {} }
    defer AndroidRun(adb, device.serial, "reverse", "--remove", port)
    screen := AndroidScreenOn(adb, device)
    defer AndroidScreenRestore(adb, device, screen)
    AndroidRun(adb, device.serial, "logcat", "-c")
    AndroidRun(adb, device.serial, "shell", "am", "force-stop", FIREFOX_PACKAGE)
    url: string = fmt.tprintf("http://127.0.0.1:%d/%s", server.port, PAGE_CHECK_FILE)
    if text, ok := AndroidRun(adb, device.serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", url, FIREFOX_PACKAGE); !ok {
        return false, fmt.tprintf("Firefox did not start: %s", text), {}
    }
    defer {
        AndroidRun(adb, device.serial, "shell", "am", "force-stop", FIREFOX_PACKAGE)
        // without it the window that was in front before (a black Termux:X11) comes back and looks like a failed page
        AndroidRun(adb, device.serial, "shell", "input", "keyevent", "KEYCODE_HOME")
    }

    deadline: time.Time = time.time_add(time.now(), time.Duration(start_ms + 15000) * time.Millisecond)
    for time.diff(time.now(), deadline) > 0 {
        time.sleep(200 * time.Millisecond)
        if scripts != nil && sync.atomic_load(&said.log_done) == 1 {
            scripts.log = strings.clone(string(said.log[:said.log_length]), context.temp_allocator)
            return true, "the scripts ended", {}
        }
        switch sync.atomic_load(&said.state) {
        case 1:
            if scripts != nil {
                // the scripts play in the page; its console reaches the server in pieces when the last line has been printed
                scripts_deadline: time.Time = time.time_add(time.now(), time.Duration(scripts.timeout_ms) * time.Millisecond)
                for sync.atomic_load(&said.log_done) != 1 {
                    if time.diff(time.now(), scripts_deadline) <= 0 { return false, fmt.tprintf("the scripts did not end in %d s on the phone", scripts.timeout_ms / 1000), {} }
                    time.sleep(500 * time.Millisecond)
                }
                scripts.log = strings.clone(string(said.log[:said.log_length]), context.temp_allocator)
                return true, "the scripts ended", {}
            }
            if min_colors <= 0 && stored.share <= 0 && stored.cells == 0 && picture == "" && !touch { return true, "the page started in Firefox on the phone", {} }
            // a few frames of the page first: a picture taken at the first frame shows the browser's flash, not the page
            time.sleep(3 * time.Second)
            // the wrapper measures the frames from a second after the start, 4 s at most
            for _ in 0 ..< 20 {
                if sync.atomic_load(&said.frame_x100) != 0 { break }
                time.sleep(250 * time.Millisecond)
            }
            frame_ms: f32 = f32(sync.atomic_load(&said.frame_x100)) / 100
            canvas: string = strings.clone_from_cstring(cstring(raw_data(said.canvas[:])), context.temp_allocator)
            path: string = picture if picture != "" else fmt.tprintf("%s/odin_page_%d.png", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
            AndroidRun(adb, device.serial, "shell", "screencap", "-p", "/sdcard/odin_page.png")
            AndroidRun(adb, device.serial, "pull", "/sdcard/odin_page.png", path)
            AndroidRun(adb, device.serial, "shell", "rm", "-f", "/sdcard/odin_page.png")
            defer if picture == "" { os.remove(path) }
            colors, now, counted := PagePictureStats(path, 64)
            if !counted { return false, "the page started, but its picture could not be read", {} }
            now.frame_ms = frame_ms
            if colors < min_colors { return false, fmt.tprintf("the page started but shows only %d colours (at least %d expected): it drew nothing", colors, min_colors), now }
            if now.share < stored.share { return false, fmt.tprintf("the page draws less than before: %.4f of its area is not background, the stored value needs %.4f", now.share, stored.share), now }
            kept: f32 = PageCellsKept(stored.cells, now.cells)
            if kept < PAGE_CELLS_KEPT { return false, fmt.tprintf("the page draws in fewer places than before: %.2f of the cells that had ink still have it, %.2f needed", kept, f32(PAGE_CELLS_KEPT)), now }
            if stored.frame_ms > 0 && frame_ms > stored.frame_ms * PAGE_FRAME_SLOWER + PAGE_FRAME_SLACK_MS {
                return false, fmt.tprintf("the page is slower than before: %.1f ms per frame, the stored value is %.1f ms (up to %.1f ms is allowed)", frame_ms, stored.frame_ms, stored.frame_ms * PAGE_FRAME_SLOWER + PAGE_FRAME_SLACK_MS), now
            }
            summary: string = fmt.tprintf("the page started in Firefox on the phone; %d or more colours, %.4f of the area drawn, %.2f of the stored cells, %.1f ms per frame, canvas %s", colors, now.share, kept, frame_ms, canvas)
            if touch {
                scrolled, said_scroll := AndroidTouchScroll(adb, device, path)
                if !scrolled { return false, said_scroll, now }
                // the drag first: the menu check switches to another demo
                dragged, said_drag := AndroidTouchDrag(adb, device, path)
                if !dragged { return false, said_drag, now }
                keyed, said_key := AndroidTouchKeyboard(adb, device, path)
                if !keyed { return false, said_key, now }
                touched, said_touch := AndroidTouchMenu(adb, device, path)
                if !touched { return false, said_touch, now }
                summary = fmt.tprintf("%s; %s; %s; %s; %s", summary, said_scroll, said_drag, said_key, said_touch)
            }
            return true, summary, now
        case 2: return false, "the page did not set window.odinStarted in time (Firefox on the phone)", {}
        }
    }
    dump, _ := AndroidRun(adb, device.serial, "logcat", "-d", "-s", "GeckoSession", "GeckoRuntime", "Gecko")
    return false, fmt.tprintf("the page did not report in time (%d requests reached the server); log of Firefox:\n%s", server.request_count, dump), {}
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
    colors, measured := PageImageStats(blank[:], 10, 20, 3, 4)
    testing.expect_value(t, colors, 1)
    testing.expect_value(t, measured.share, 0)
    testing.expect_value(t, measured.cells, 0)
    drawn: [10 * 20 * 3]u8
    for i in 0 ..< 10 { drawn[(10 * 20 * 3) - 3 * (i + 1)] = u8(i * 20 + 20) } // the last ten pixels differ
    colors, measured = PageImageStats(drawn[:], 10, 20, 3, 4)
    testing.expect(t, colors >= 4)
    rows: f32 = 20 - f32(int(f32(20) * PAGE_TOP_SHARE)) // the rows that are counted
    testing.expect(t, abs(measured.share - 10 / (rows * 10)) < 0.0001)
    top_only: [10 * 20 * 3]u8
    top_only[0] = 255 // inside the part that is not counted
    _, measured = PageImageStats(top_only[:], 10, 20, 3, 4)
    testing.expect_value(t, measured.share, 0)
}

@(test)
test_the_ink_cells_tell_where_the_page_draws :: proc(t: ^testing.T) {
    // 80 x 80 pixels, the lower right quarter of the page area is ink
    pixels: [80 * 80 * 3]u8
    top: int = int(f32(80) * PAGE_TOP_SHARE)
    for y in top + (80 - top) / 2 ..< 80 {
        for x in 40 ..< 80 {
            pixels[(y * 80 + x) * 3] = 200
        }
    }
    _, measured := PageImageStats(pixels[:], 80, 80, 3, 4)
    testing.expect(t, intrinsics.count_ones(measured.cells) >= 12 && intrinsics.count_ones(measured.cells) <= 20)
    testing.expect_value(t, measured.cells & 1, 0) // the upper left cell is empty
    testing.expect_value(t, measured.cells >> 63, 1) // the lower right one is not
    testing.expect_value(t, PageCellsKept(measured.cells, measured.cells), 1)
    testing.expect_value(t, PageCellsKept(measured.cells, 0), 0)
    testing.expect_value(t, PageCellsKept(0, 0), 1) // nothing stored: nothing asked
    testing.expect_value(t, PageCellsKept(0x7fff, 0), 1) // fifteen cells: too few to tell
    half: u64 = measured.cells & 0xffff_0000_0000_0000
    testing.expect(t, PageCellsKept(measured.cells, half) < PAGE_CELLS_KEPT)
}

@(test)
test_the_lowest_wide_button_is_found_without_words :: proc(t: ^testing.T) {
    dump: string = `<hierarchy><node text="" content-desc="" clickable="true" bounds="[294,286][751,814]" /><node text="" content-desc="legal" clickable="true" bounds="[144,1700][900,1900]" /><node text="" content-desc="" clickable="true" bounds="[120,1704][960,1848]"><node text="x" clickable="false" bounds="[453,1751][628,1801]" /></node><node text="" content-desc="" clickable="true" bounds="[0,0][1080,2000]" /></hierarchy>`
    x, y, found := UiLowestWideButton(dump)
    testing.expect(t, found)
    testing.expect_value(t, x, 540)
    testing.expect_value(t, y, 1776)
    _, _, other := UiLowestWideButton(`<hierarchy><node text="" content-desc="" clickable="true" bounds="[294,286][751,814]" /><node text="" content-desc="" clickable="false" bounds="[0,0][1080,2000]" /></hierarchy>`)
    testing.expect(t, !other)
}

// Plays the scripts of a page that was built with `-define:DEMO_TEST=true` (demo_kit's TestQueue) in Firefox on the phone and returns what the page printed. `passed` says only that the
// page started and printed its last line (`until`) in time; what the lines say is for the caller.
AndroidPageScripts :: proc(adb: string, device: Android_Device, directory: string, until: string, timeout_ms: int) -> (log: string, passed: bool, report: string) {
    request: Page_Scripts = {until = until, timeout_ms = timeout_ms}
    passed, report, _ = AndroidPageCheck(adb, device, directory, min_colors = 0, scripts = &request)
    return request.log, passed, report
}

@(test)
test_the_console_pieces_of_a_page_are_put_together :: proc(t: ^testing.T) {
    report: ^Page_Report = new(Page_Report, context.temp_allocator)
    pageReport("/ODIN_PAGE_CHECK?log=%5BDEMO%20TEST%5D%20done%3A%202%20demos%2C%20", report)
    pageReport("/ODIN_PAGE_CHECK?log=0%20failed%0Aline%20two", report)
    testing.expect_value(t, sync.atomic_load(&report.log_done), 0)
    pageReport("/ODIN_PAGE_CHECK?logdone", report)
    pageReport("/ODIN_PAGE_CHECK?started", report) // after the log: the log is still complete
    testing.expect_value(t, sync.atomic_load(&report.log_done), 1)
    testing.expect_value(t, sync.atomic_load(&report.state), 1)
    testing.expect_value(t, string(report.log[:report.log_length]), "[DEMO TEST] done: 2 demos, 0 failed\nline two")
    small: [4]u8
    testing.expect_value(t, PercentDecodeInto(small[:], 0, "abcdef%41"), 4) // what does not fit is dropped
}
