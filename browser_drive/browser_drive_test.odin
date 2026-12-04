#+build !js
package browser_drive

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import web_serve "../web_serve"

// The examples of RFC 6455
@(test)
test_the_accept_key_and_the_frames_of_the_rfc :: proc(t: ^testing.T) {
    buffer: [32]u8
    testing.expect_value(t, WebSocketAccept("dGhlIHNhbXBsZSBub25jZQ==", buffer[:]), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

    // a masked "Hello" (5.7): 81 85 37 fa 21 3d 7f 9f 4d 51 58
    out: [32]u8
    length: int = FrameEncode(out[:], .TEXT, transmute([]u8)string("Hello"), {0x37, 0xfa, 0x21, 0x3d})
    expected := [?]u8{0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}
    testing.expect_value(t, length, len(expected))
    testing.expect(t, string(out[:length]) == string(expected[:]), "the masked frame of the RFC")
    frame, used, complete := FrameParse(out[:length])
    testing.expect(t, complete && used == length && frame.fin && frame.opcode == .TEXT && frame.masked, "it parses back")
    testing.expect_value(t, string(frame.payload), "Hello")

    // an unmasked frame of a server: 81 05 "Hello"; a half frame is not complete
    server := [?]u8{0x81, 0x05, 'H', 'e', 'l', 'l', 'o'}
    frame, used, complete = FrameParse(server[:])
    testing.expect(t, complete && used == 7 && !frame.masked && string(frame.payload) == "Hello")
    _, _, complete = FrameParse(server[:5])
    testing.expect(t, !complete, "the payload is not all there")
    _, _, complete = FrameParse(server[:1])
    testing.expect(t, !complete, "not even the length")
}

// The three length forms (7 bit, 16 bit, 64 bit) round trip
@(test)
test_frames_of_every_length_form_round_trip :: proc(t: ^testing.T) {
    for size in ([?]int{0, 1, 125, 126, 300, 65535, 65536, 70000}) {
        payload: []u8 = make([]u8, size, context.temp_allocator)
        for i in 0 ..< size { payload[i] = u8(i * 7) }
        out: []u8 = make([]u8, size + 16, context.temp_allocator)
        length: int = FrameEncode(out, .BINARY, payload, {1, 2, 3, 4})
        testing.expectf(t, length > 0, "size %d fits", size)
        frame, used, complete := FrameParse(out[:length])
        ok: bool = complete && used == length && len(frame.payload) == size
        if ok { for i in 0 ..< size { if frame.payload[i] != u8(i * 7) { ok = false } } }
        testing.expectf(t, ok, "size %d round trips", size)
    }
    small: [4]u8
    testing.expect_value(t, FrameEncode(small[:], .TEXT, transmute([]u8)string("too long"), {}), 0)
}

@(private = "file")
PAGE :: `<!doctype html><title>start</title><link rel="icon" href="data:,">
<body style="margin:0">
<button style="position:absolute;left:10px;top:10px;width:100px;height:40px" onclick="document.title='clicked'">go</button>
<button style="position:absolute;left:10px;top:60px;width:100px;height:40px" onclick="console.error('boom from the page')">error</button>
<button style="position:absolute;left:10px;top:110px;width:100px;height:40px" onclick="pick()">file</button>
<button style="position:absolute;left:10px;top:160px;width:100px;height:40px" onclick="save()">save</button>
<input id="field" style="position:absolute;left:10px;top:210px;width:200px;height:30px">
<button style="position:absolute;left:10px;top:260px;width:100px;height:40px" onclick="paint()">paint</button>
<button style="position:absolute;left:10px;top:310px;width:100px;height:40px" onclick="setTimeout(() => console.log('ready-now', 42), 300)">log</button>
<div id="hit" style="position:absolute;left:400px;top:110px;width:100px;height:60px;background:#ccc" ondblclick="window.dbl = (window.dbl || 0) + 1" onwheel="window.wheelY = (window.wheelY || 0) + event.deltaY"></div>
<script>window.keys = []; window.codes = []; document.addEventListener('keydown', e => { window.codes.push(e.code); window.keys.push((e.ctrlKey ? 'C+' : '') + (e.metaKey ? 'M+' : '') + (e.shiftKey ? 'S+' : '') + e.key); });</script>
<button style="position:absolute;left:10px;top:360px;width:100px;height:40px" onclick="const c = new AudioContext(); c.resume()">audio</button>
<div id="box" style="position:absolute;left:250px;top:10px;width:80px;height:80px;background:blue"></div>
<div id="pad" style="position:absolute;left:600px;top:200px;width:60px;height:60px;background:purple;touch-action:none"></div>
<script>
// pointer events of a finger: where the pad is dragged to, how many moves it saw, which pointer types, and the taps
window.padTypes = ''; window.padMoves = 0; window.taps = 0; let padHeld = null;
pad.onpointerdown = e => { padHeld = {x: e.clientX, y: e.clientY}; window.padTypes += e.pointerType[0]; window.taps++; };
pad.onpointermove = e => { if (padHeld) { pad.style.left = (600 + e.clientX - padHeld.x) + 'px'; pad.style.top = (200 + e.clientY - padHeld.y) + 'px'; window.padMoves++; } };
window.addEventListener('pointerup', () => { padHeld = null; });
</script>
<div id="handle" style="position:absolute;left:400px;top:200px;width:60px;height:60px;background:orange"></div>
<script>
let held = null; window.dragMoves = 0;
handle.onmousedown = e => { held = {x: e.clientX, y: e.clientY}; };
window.onmousemove = e => { if (held && e.buttons === 1) { handle.style.left = (400 + e.clientX - held.x) + 'px'; handle.style.top = (200 + e.clientY - held.y) + 'px'; window.dragMoves++; } };
window.onmouseup = () => { held = null; window.dragDone = 1; };
</script>
<script>
function pick() { const i = document.createElement('input'); i.type = 'file'; i.onchange = () => { document.title = 'file:' + i.files[0].name + ':' + i.files[0].size; }; document.body.appendChild(i); i.click(); }
function paint() { setTimeout(() => { document.getElementById("box").style.background = "red"; }, 400); }
function save() { const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob(['hello'])); a.download = 'x.txt'; document.body.appendChild(a); a.click(); }
</script>`

@(private = "file")
ServeJob :: struct {
    server: ^web_serve.Server,
    stop: bool,
}

// A page with a button for each thing the driver does, served from a folder in the temp directory
@(private = "file")
drivePage :: proc(t: ^testing.T, browser: Browser) {
    if len(BrowserFind(browser)) == 0 {
        fmt.printfln("%s is not installed: its driver test is skipped", BrowserName(browser))
        return
    }
    temp, _ := os.temp_directory(context.temp_allocator)
    directory: string = fmt.tprintf("%s/odin_utilities_browser_drive_test_%s", temp, BrowserName(browser))
    os.remove_all(directory)
    os.make_directory_all(directory)
    defer os.remove_all(directory)
    testing.expect_value(t, os.write_entire_file(fmt.tprintf("%s/index.html", directory), PAGE), nil)
    upload: string = fmt.tprintf("%s/upload.txt", directory)
    testing.expect_value(t, os.write_entire_file(upload, "12345"), nil)

    server: web_serve.Server
    if !web_serve.ServerInit(&server, {directory = directory, port = 0}) { testing.fail_now(t, "no free port") }
    defer web_serve.ServerShutdown(&server)
    job: ServeJob = {server = &server}
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(&job, proc(job: ^ServeJob) { web_serve.ServerRun(job.server, &job.stop) })
    defer {
        sync.atomic_store(&job.stop, true)
        thread.join(runner)
        thread.destroy(runner)
    }

    driver: ^Driver = new(Driver)
    defer free(driver)
    name: string = BrowserName(browser)
    // A cold CI runner starts Edge in about 20 s (its debugging port answers only then), more than the 15 s of the default
    start_timeout: int = 60_000 if os.get_env("CI", context.temp_allocator) != "" else 0
    start_error: Error = DriverStart(driver, {browser = browser, timeout_ms = start_timeout})
    if start_error != .NONE && start_timeout != 0 {
        // once more: a cold runner that is busy with the other browser sometimes misses even the long time (Firefox on Windows)
        start_error = DriverStart(driver, {browser = browser, timeout_ms = start_timeout})
    }
    if start_error != .NONE {
        testing.expectf(t, false, "%s starts: %v %s", name, start_error, DriverLastError(driver))
        // The browser says why on its own stderr; the driver cannot show it, so run it once more for a second and print what it wrote.
        if os.get_env("CI", context.temp_allocator) != "" && browser != .FIREFOX {
            profile: string = fmt.tprintf("%s/odin_utilities_browser_drive_probe", temp)
            _, probe_out, probe_err, _ := os.process_exec({command = {BrowserFind(browser), "--headless=new", "--no-sandbox", "--disable-gpu", fmt.tprintf("--user-data-dir=%s", profile), "--dump-dom", "about:blank"}}, context.temp_allocator)
            fmt.eprintfln("PROBE %s stdout: %s", name, string(probe_out))
            fmt.eprintfln("PROBE %s stderr: %s", name, string(probe_err))
        }
        return
    }
    defer DriverStop(driver)

    testing.expect_value(t, DriverTrackAudio(driver), Error.NONE)
    // a first load on a busy runner can fail without a word (Firefox on Windows): the page is asked for again
    page: string = fmt.tprintf("http://127.0.0.1:%d/", server.port)
    loaded: bool = DriverNavigate(driver, page) == .NONE
    for _ in 0 ..< 2 {
        if loaded { break }
        loaded = DriverNavigate(driver, page) == .NONE
    }
    testing.expectf(t, loaded, "%s loads the page: %s", name, DriverLastError(driver))
    testing.expect_value(t, DriverAudio(driver), "")
    value, error := DriverEvaluate(driver, "1 + 1")
    testing.expectf(t, error == .NONE && value == "2", "%s evaluates: %q %v", name, value, error)
    value, _ = DriverEvaluate(driver, "document.title")
    testing.expect_value(t, value, "start")
    _, error = DriverEvaluate(driver, "thisDoesNotExist()")
    testing.expectf(t, error == .SCRIPT, "%s: an exception in the page is a SCRIPT error: %v", name, error)

    // a click
    DriverClick(driver, 30, 30)
    DriverWait(driver, 300)
    value, _ = DriverEvaluate(driver, "document.title")
    testing.expectf(t, value == "clicked", "%s clicks a button: title is %q", name, value)

    // what the page writes to its console as an error
    testing.expect_value(t, DriverConsoleErrors(driver), "")
    DriverClick(driver, 30, 80)
    DriverWait(driver, 500)
    testing.expectf(t, strings.contains(DriverConsoleErrors(driver), "boom from the page"), "%s collects console errors: %q", name, DriverConsoleErrors(driver))

    // the picture: a page that changes a moment after a click (a canvas has no event for that) is waited for by what it looks like
    stable: Error = DriverWaitStable(driver)
    if stable != .NONE { stable = DriverWaitStable(driver) }          // a slow runner (Firefox on Windows) can still be painting when the first wait ends: once more
    testing.expect_value(t, stable, Error.NONE)
    before, hash_error := DriverPictureHash(driver)
    testing.expect_value(t, hash_error, Error.NONE)
    again, _ := DriverPictureHash(driver)
    // a slow runner can catch the page between two paints (Firefox on Windows did): the page is waited for again, a page that really changes never settles
    for _ in 0 ..< 3 {
        if before == again { break }
        DriverWaitStable(driver)
        before, _ = DriverPictureHash(driver)
        again, _ = DriverPictureHash(driver)
    }
    testing.expectf(t, before == again, "%s: the same page has the same picture hash", name)
    DriverClick(driver, 30, 280)
    testing.expect_value(t, DriverWaitChanged(driver, before, 700), Error.NONE) // the click itself changes the button (focus, hover): the quiet time has to be longer than the 400 ms of the page
    value, _ = DriverEvaluate(driver, "document.getElementById('box').style.background")
    testing.expectf(t, value == "red", "%s: the page was drawn again when the wait ended: %q", name, value)

    // a console line that the page writes later, waited for (not an error)
    DriverLogClear(driver)
    errors_before: string = strings.clone(DriverConsoleErrors(driver), context.temp_allocator)
    DriverClick(driver, 30, 330)
    waited: Error = DriverWaitForLog(driver, "ready-now 42", 3000)
    if waited != .NONE {
        // a slow runner can lose the click while the page repaints after the one before (Firefox on Windows did): once more
        DriverClick(driver, 30, 330)
        waited = DriverWaitForLog(driver, "ready-now 42", 3000)
    }
    testing.expectf(t, waited == .NONE, "%s waits for a console line: %q", name, DriverLog(driver))
    testing.expectf(t, DriverWaitForLog(driver, "never-written", 200) == .TIMEOUT, "%s: a line that is not written times out", name)
    testing.expectf(t, DriverConsoleErrors(driver) == errors_before, "%s: console.log is not an error", name)

    // a sound in the muted browser (the browser starts muted): the page's audio context still runs
    DriverClick(driver, 30, 380)
    // Firefox on a CI runner (Linux and Windows) has no audio device: its context never starts to run (the Chromium browsers do not need one)
    no_audio_device: bool = browser == .FIREFOX && os.get_env("CI", context.temp_allocator) != ""
    if no_audio_device {
        fmt.printfln("%s: no audio device on this runner, the audio check is skipped", name)
    } else {
        testing.expect_value(t, DriverWaitUntil(driver, "window.__driveAudio.length === 1 && window.__driveAudio[0].state === 'running' && window.__driveAudio[0].currentTime > 0", 5000), Error.NONE)
        testing.expectf(t, strings.has_prefix(DriverAudio(driver), "running:"), "%s: the audio context is told: %q", name, DriverAudio(driver))
    }

    // a drag: the mouse goes down on the handle, moves in steps and comes up somewhere else
    testing.expect_value(t, DriverDrag(driver, 430, 230, 530, 330), Error.NONE)
    value, _ = DriverEvaluate(driver, "[handle.style.left, handle.style.top, window.dragDone, window.dragMoves >= 4].join(' ')")
    testing.expectf(t, value == "500px 300px 1 true", "%s: a drag moves the handle by the distance in steps: %q", name, value)

    // a finger: a drag of the pad is touch pointer events (not mouse ones) in steps, a tap is one pointer down
    testing.expect_value(t, DriverTouchDrag(driver, 630, 230, 730, 330), Error.NONE)
    value, _ = DriverEvaluate(driver, "[pad.style.left, pad.style.top, window.padTypes, window.padMoves >= 4].join(' ')")
    testing.expectf(t, value == "700px 300px t true", "%s: a touch drag moves the pad with touch pointers in steps: %q", name, value)
    testing.expect_value(t, DriverTap(driver, 730, 330), Error.NONE)
    value, _ = DriverEvaluate(driver, "window.padTypes + ' ' + window.taps")
    testing.expectf(t, value == "tt 2", "%s: a tap is one more touch pointer down: %q", name, value)

    // typing into a field
    DriverClick(driver, 30, 225)
    DriverType(driver, "abc")
    // the keys arrive one by one: a loaded runner has handled only the first when the value is read at once
    for _ in 0 ..< 20 {
        value, _ = DriverEvaluate(driver, "document.getElementById('field').value")
        if value == "abc" { break }
        DriverWait(driver, 100)
    }
    testing.expectf(t, value == "abc", "%s types: %q", name, value)

    // keys with a name, with modifiers held
    DriverPress(driver, "ArrowLeft")
    DriverType(driver, "X")
    value, _ = DriverEvaluate(driver, "document.getElementById('field').value")
    testing.expectf(t, value == "abXc", "%s: an arrow key moves the caret: %q", name, value)
    DriverPress(driver, "Backspace")
    value, _ = DriverEvaluate(driver, "document.getElementById('field').value")
    testing.expectf(t, value == "abc", "%s: Backspace deletes: %q", name, value)
    // select all is Cmd+A in Firefox on macOS (Ctrl+A moves to the line start there)
    select_all: Modifier = .META if ODIN_OS == .Darwin && browser == .FIREFOX else .CTRL
    DriverPress(driver, "a", {select_all})
    DriverPress(driver, "Delete")
    value, _ = DriverEvaluate(driver, "document.getElementById('field').value")
    testing.expectf(t, value == "", "%s: select all (Ctrl+A, Cmd+A in Firefox on macOS), Delete removes it: %q", name, value)
    DriverPress(driver, "Enter")
    DriverPress(driver, "Tab", {.SHIFT})
    value, _ = DriverEvaluate(driver, "window.keys.join('|')")
    testing.expectf(t, strings.contains(value, "ArrowLeft") && strings.contains(value, "M+a" if select_all == .META else "C+a") && strings.contains(value, "Enter") && strings.has_suffix(value, "S+Tab"), "%s: the page sees the keys: %q", name, value)
    codes, _ := DriverEvaluate(driver, "window.codes.join('|')")
    testing.expectf(t, strings.contains(codes, "Enter") && !strings.contains(codes, "NumpadEnter") && strings.contains(codes, "Backspace"), "%s: the keys have their DOM codes (Enter is not the numpad Enter): %q", name, codes)
    testing.expect_value(t, DriverPress(driver, "NoSuchKey"), Error.PROTOCOL)

    // double click and wheel
    DriverDoubleClick(driver, 450, 140)
    DriverWheel(driver, 450, 140, 120)
    DriverWait(driver, 200)
    value, _ = DriverEvaluate(driver, "(window.dbl || 0) + ' ' + Math.sign(window.wheelY || 0)")
    testing.expectf(t, value == "1 1", "%s: a double click and a wheel turn reach the page: %q", name, value)

    // a file chooser, answered with a file
    DriverAnswerFileChooser(driver, upload)
    DriverClick(driver, 30, 130)
    DriverWait(driver, 1500)
    value, _ = DriverEvaluate(driver, "document.title")
    testing.expectf(t, strings.has_prefix(value, "file:upload.txt:5"), "%s answers the file chooser: title is %q", name, value)
    testing.expect_value(t, DriverFileDialogs(driver), 1)

    // a download
    testing.expect_value(t, DriverTrackDownloads(driver), Error.NONE)
    DriverClick(driver, 30, 180)
    // the file is written by the browser at its own pace: a loaded runner needs longer than a fixed wait
    downloads: string
    for _ in 0 ..< 40 {
        DriverWait(driver, 200)
        downloads = DriverDownloads(driver)
        if downloads != "" { break }
    }
    testing.expect_value(t, downloads, "x.txt:5")

    // a picture
    shot: string = fmt.tprintf("%s/shot.png", directory)
    testing.expect_value(t, DriverScreenshot(driver, shot), Error.NONE)
    data, read_error := os.read_entire_file(shot, context.temp_allocator)
    testing.expectf(t, read_error == nil && len(data) > 100 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G', "%s writes a PNG", name)

    // the picture against a stored one: the same page matches, a page that changed does not
    ratio, diff_error := DriverPictureDiff(driver, shot)
    testing.expectf(t, diff_error == .NONE && ratio < 0.0001, "%s: the page matches its own picture: %v %v", name, ratio, diff_error)     // the caret of the focused field may blink between the two pictures: a few pixels
    colors, _ := DriverPictureColors(driver, 100)
    testing.expectf(t, colors >= 3, "%s: the page has several colors (%d)", name, colors)
    DriverEvaluate(driver, "document.getElementById('box').style.background = 'green'")
    DriverWait(driver, 100)
    ratio, diff_error = DriverPictureDiff(driver, shot)
    testing.expectf(t, diff_error == .NONE && ratio > 0.001 && ratio < 0.5, "%s: a changed page differs a little: %v", name, ratio)
    _, missing := DriverPictureDiff(driver, fmt.tprintf("%s/missing.png", directory))
    testing.expect_value(t, missing, Error.FILE)
}

@(test)
test_chrome_is_driven :: proc(t: ^testing.T) { drivePage(t, .CHROME) }

@(test)
test_edge_is_driven :: proc(t: ^testing.T) { drivePage(t, .EDGE) }

@(test)
test_firefox_is_driven :: proc(t: ^testing.T) { drivePage(t, .FIREFOX) }
