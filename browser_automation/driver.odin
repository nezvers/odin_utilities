package browser_drive

// Start a browser, load a page in it, click, type, read values from the page, answer its file chooser, take screenshots and collect what the page writes to its console as an error. One API over
// two protocols: Chrome and Edge speak the DevTools protocol (CDP), Firefox speaks WebDriver BiDi. Both are JSON messages over a WebSocket (websocket.odin), so no driver program is needed.
//
//     driver: ^Driver = new(Driver)                     // about 17 MB of buffers, once
//     if DriverStart(driver, {browser = .CHROME}) != .NONE { ... }
//     defer DriverStop(driver)
//     DriverNavigate(driver, "http://127.0.0.1:8000/")
//     DriverClick(driver, 84, 58)
//     DriverWait(driver, 500)                           // events (console, file dialogs) are handled while the driver waits or calls
//     title, _ := DriverEvaluate(driver, "document.title")
//
// Memory: the buffers are in `Driver`; the JSON of every message is parsed with the temp allocator, so free it now and then (`free_all(context.temp_allocator)`), and the strings that come back
// (`DriverEvaluate`, `DriverConsoleErrors`, `DriverLastError`) are valid until the next call.

import "core:encoding/base64"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:image/png"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"
import "core:sync"
import "core:testing"
import "core:thread"
import web_serve "../web_file_server"
import pcap "../process_capture"

INCOMING_CAPACITY :: 8 * 1024 * 1024        // one frame: a screenshot is one
MESSAGE_CAPACITY :: 8 * 1024 * 1024
OUTGOING_CAPACITY :: 256 * 1024
CONSOLE_CAPACITY :: 8192
LOG_CAPACITY :: 64 * 1024     // everything the page wrote to its console; when it is full the older half goes
PATH_CAPACITY :: 512
DEFAULT_TIMEOUT_MS :: 15000

Error :: enum {
    NONE,
    NO_BROWSER,             // the browser is not installed (not a failure of the test: skip)
    START_FAILED,
    CONNECT_FAILED,         // the browser started and did not answer, or a page did not load
    PROTOCOL,               // the browser answered with an error: DriverLastError says which
    TIMEOUT,
    CLOSED,
    SCRIPT,                 // the expression threw in the page
    FILE,
}

DriverConfig :: struct {
    browser: Browser,
    executable: string,     // "" - find the installed one
    width: int,             // the viewport, 0 - 1280
    height: int,            // 0 - 720
    visible: bool,          // a window instead of headless
    gpu: bool,              // Chrome and Edge: the graphics card renders (WebGL, canvas) instead of the software renderer, which is the default (a test run is the same on every machine; a measurement of a page's speed wants the card). Firefox always uses what it finds
    sound: bool,            // let the page be heard: by default the browser is muted (the page still plays, its audio code runs), so a test run is quiet
    arguments: []string,    // more command line arguments of the browser (a host resolver rule to serve a page under another name, ...)
    extension: string,      // Chrome and Edge: an unpacked extension folder to load (absolute path); see DriverExtensionId
    timeout_ms: int,        // for a call, a page load, the start; 0 - 15000
}

Driver :: struct {
    config: DriverConfig,
    protocol: Protocol,
    process: os.Process,
    job: uintptr,           // Windows: the job that owns the browser's whole process tree (driver_job_windows.odin)
    started: bool,
    port: int,
    profile: [PATH_CAPACITY]u8,
    profile_length: int,
    extension_id: [64]u8,           // DriverExtensionId
    extension_length: int,          // the id of the extension that driverLoadExtension loaded
    ws: WebSocket,
    next_id: int,
    context_id: [64]u8,                 // BiDi: the tab that is driven
    context_length: int,
    console: [CONSOLE_CAPACITY]u8,      // the errors the page wrote, a line each
    console_length: int,
    log: [LOG_CAPACITY]u8,              // every console line (log, info, warn, error), a line each
    log_length: int,
    pending_file: [PATH_CAPACITY]u8,    // the file the next file chooser gets
    pending_length: int,
    file_dialogs: int,                  // choosers that were answered
    last_error: [512]u8,
    last_error_length: int,
    incoming: [INCOMING_CAPACITY]u8,
    message: [MESSAGE_CAPACITY]u8,
    outgoing: [OUTGOING_CAPACITY]u8,
}

// --- start and stop ---

// A free port: the system hands one out for a socket that asks for port 0
@(private)
freePort :: proc() -> int {
    socket, listen_error := net.listen_tcp({net.IP4_Loopback, 0})
    if listen_error != nil { return 0 }
    defer net.close(socket)
    endpoint, _ := net.bound_endpoint(socket)
    return endpoint.port
}

DriverStart :: proc(driver: ^Driver, config: DriverConfig) -> Error {
    driver.config = config
    if driver.config.width == 0 { driver.config.width = 1280 }
    if driver.config.height == 0 { driver.config.height = 720 }
    if driver.config.timeout_ms == 0 { driver.config.timeout_ms = DEFAULT_TIMEOUT_MS }
    driver.protocol = BrowserProtocol(config.browser)
    driver.log_length, driver.extension_length = 0, 0
    driver.next_id, driver.console_length, driver.pending_length, driver.file_dialogs, driver.last_error_length, driver.context_length = 0, 0, 0, 0, 0, 0
    executable: string = config.executable if len(config.executable) > 0 else BrowserFind(config.browser)
    if len(executable) == 0 { return .NO_BROWSER }

    driver.port = freePort()
    if driver.port == 0 { return .START_FAILED }
    temp, _ := os.temp_directory(context.temp_allocator)
    profile: string = fmt.tprintf("%s/odin_utilities_browser_drive_%d", temp, driver.port)
    os.remove_all(profile)
    if (!os.exists(profile) && os.make_directory_all(profile) != nil) { return .START_FAILED }
    driver.profile_length = copy(driver.profile[:], profile)

    // Firefox has no switch for it: a pref of the profile scales every audio output of the page to nothing
    if driver.protocol == .BIDI && !config.sound {
        if os.write_entire_file(fmt.tprintf("%s/user.js", profile), `user_pref("media.volume_scale", "0.0");`) != nil { return .START_FAILED }
    }

    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, executable)
    if driver.protocol == .CDP {
        // a profile of its own: a browser that is already open would take the request and exit
        if !config.gpu { append(&command, "--disable-gpu") }
        append(&command, fmt.tprintf("--remote-debugging-port=%d", driver.port), fmt.tprintf("--user-data-dir=%s", profile), "--no-first-run",
            "--no-default-browser-check", "--autoplay-policy=no-user-gesture-required", fmt.tprintf("--window-size=%d,%d", driver.config.width, driver.config.height))
        // Chrome 137+ ignores --load-extension in the branded build; with this switch the browser endpoint takes Extensions.loadUnpacked instead (driverLoadExtension), also in Edge
        if len(config.extension) > 0 { append(&command, "--enable-unsafe-extension-debugging") }
        // without a GPU (a container, a VM) WebGL needs the software renderer, which Chrome no longer falls back to by itself. It is "unsafe" for pages of strangers: headless only
        if !config.visible { append(&command, "--headless=new") }
        if !config.visible && !config.gpu { append(&command, "--enable-unsafe-swiftshader") }
        if !config.sound { append(&command, "--mute-audio") }
        // A CI runner (GitHub sets CI=true) is a container or a VM where the sandbox of Chrome cannot start (user namespaces are restricted).
        when ODIN_OS == .Linux {
            if os.get_env("CI", context.temp_allocator) != "" { append(&command, "--no-sandbox", "--disable-dev-shm-usage") }
        }
    } else {
        append(&command, "--no-remote", "--profile", profile, "--remote-debugging-port", fmt.tprintf("%d", driver.port), "--width", fmt.tprintf("%d", driver.config.width),
            "--height", fmt.tprintf("%d", driver.config.height))
        if !config.visible { append(&command, "--headless") }
    }
    for argument in config.arguments { append(&command, argument) }
    append(&command, "about:blank")
    process, start_error := os.process_start({command = command[:]})
    if start_error != nil { return .START_FAILED }
    driver.process = process
    driver.job = driverJobMake(process.handle)
    driver.started = true

    WebSocketInit(&driver.ws, driver.incoming[:], driver.message[:], driver.outgoing[:])
    if driver.protocol == .CDP && len(config.extension) > 0 {
        if error := driverLoadExtension(driver, config.extension); error != .NONE {
            DriverStop(driver)
            return error
        }
    }
    if !driverConnect(driver) {
        DriverStop(driver)
        return .CONNECT_FAILED
    }
    if error := driverSetup(driver); error != .NONE {
        DriverStop(driver)
        return error
    }
    return .NONE
}

// Loads the unpacked extension through the browser endpoint (`/json/version`), the only place that has the Extensions domain. The socket of the driver is used for it and closed again:
// the page socket comes after. The browser needs the switch --enable-unsafe-extension-debugging.
@(private)
driverLoadExtension :: proc(driver: ^Driver, folder: string) -> Error {
    deadline: time.Time = time.time_add(time.now(), time.Duration(driver.config.timeout_ms) * time.Millisecond)
    connected: bool
    for time.diff(time.now(), deadline) > 0 {
        body, ok := HttpGet(driver.port, "/json/version", driver.message[:])
        if ok {
            version, parse_error := json.parse(transmute([]u8)body, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
            url: string = jsonText(jsonPath(version, "webSocketDebuggerUrl"))
            start: int = strings.index(url, "/devtools/")
            if parse_error == .None && start >= 0 && WebSocketConnect(&driver.ws, "127.0.0.1", driver.port, url[start:]) {
                connected = true
                break
            }
        }
        time.sleep(200 * time.Millisecond)
    }
    if !connected { return .CONNECT_FAILED }
    result, error := DriverCall(driver, "Extensions.loadUnpacked", fmt.tprintf(`{{"path":%s}}`, quote(folder)))
    WebSocketClose(&driver.ws)
    WebSocketInit(&driver.ws, driver.incoming[:], driver.message[:], driver.outgoing[:])
    if error != .NONE { return error }
    id: string = jsonText(jsonPath(result, "id"))
    if len(id) == 0 || len(id) > len(driver.extension_id) { return .PROTOCOL }
    copy(driver.extension_id[:], id)
    driver.extension_length = len(id)
    return .NONE
}

// The browser needs a moment before it listens: try until it does
@(private)
driverConnect :: proc(driver: ^Driver) -> bool {
    deadline: time.Time = time.time_add(time.now(), time.Duration(driver.config.timeout_ms) * time.Millisecond)
    tries, answers, pages, upgrades: int       // for the message when it never connects: which step was the last that worked
    for time.diff(time.now(), deadline) > 0 {
        tries += 1
        if driver.protocol == .BIDI {
            if WebSocketConnect(&driver.ws, "127.0.0.1", driver.port, "/session") { return true }
        } else {
            // the list of tabs: the first page is the one to drive
            body, ok := HttpGet(driver.port, "/json", driver.message[:])
            if ok {
                answers += 1
                list, parse_error := json.parse(transmute([]u8)body, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
                if array, is_array := list.(json.Array); parse_error == .None && is_array {
                    for item in array {
                        if jsonText(jsonPath(item, "type")) != "page" { continue }
                        pages += 1
                        url: string = jsonText(jsonPath(item, "webSocketDebuggerUrl"))
                        // ws://127.0.0.1:PORT/devtools/page/ID: the path is what the handshake needs
                        start: int = strings.index(url, "/devtools/")
                        if start >= 0 && WebSocketConnect(&driver.ws, "127.0.0.1", driver.port, url[start:]) { return true }
                        upgrades += 1
                    }
                }
            }
        }
        time.sleep(200 * time.Millisecond)
    }
    // is the browser still running: a process that has gone says it with an exit code, a running one times out
    state, wait_error := os.process_wait(driver.process, 0)
    running: bool = wait_error == .Timeout
    driverSetError(driver, fmt.tprintf("no connection on port %d after %d tries: %d answers of /json, %d pages, %d refused sockets; browser %s", driver.port, tries, answers, pages, upgrades,
        "still running" if running else fmt.tprintf("exited with %d", state.exit_code)))
    return false
}

// What has to be switched on before the page is used: the events that the driver collects, the viewport, the file chooser
@(private)
driverSetup :: proc(driver: ^Driver) -> Error {
    if driver.protocol == .CDP {
        for method in ([?]string{"Runtime.enable", "Page.enable", "Log.enable", "DOM.enable"}) {
            if _, error := DriverCall(driver, method); error != .NONE { return error }
        }
        // the file chooser does not open a window: the browser says that it wanted one (Page.fileChooserOpened) and the driver answers
        DriverCall(driver, "Page.setInterceptFileChooserDialog", `{"enabled":true}`)
        DriverCall(driver, "Emulation.setDeviceMetricsOverride", fmt.tprintf(`{{"width":%d,"height":%d,"deviceScaleFactor":1,"mobile":false}}`, driver.config.width, driver.config.height))
        return .NONE
    }
    if _, error := DriverCall(driver, "session.new", `{"capabilities":{}}`); error != .NONE { return error }
    if _, error := DriverCall(driver, "session.subscribe", `{"events":["log.entryAdded","input.fileDialogOpened"]}`); error != .NONE { return error }
    tree, error := DriverCall(driver, "browsingContext.getTree")
    if error != .NONE { return error }
    contexts, is_array := jsonPath(tree, "contexts").(json.Array)
    if !is_array || len(contexts) == 0 { return .PROTOCOL }
    driver.context_length = copy(driver.context_id[:], jsonText(jsonPath(contexts[0], "context")))
    // the window of Firefox has bars: the viewport is set to the size that was asked for (an older Firefox does not know the command, the window size stays)
    DriverCall(driver, "browsingContext.setViewport", fmt.tprintf(`{{"context":%s,"viewport":{{"width":%d,"height":%d}}}}`, quote(driverContext(driver)), driver.config.width, driver.config.height))
    return .NONE
}

DriverStop :: proc(driver: ^Driver) {
    if !driver.started { return }
    if driver.ws.open {
        // asks the browser to quit; it may close the socket before it answers
        DriverSend(driver, "Browser.close" if driver.protocol == .CDP else "browser.close", "{}")
        WebSocketClose(&driver.ws)
    }
    if _, error := os.process_wait(driver.process, 2000 * time.Millisecond); error != nil {
        _ = os.process_kill(driver.process)
        _, _ = os.process_wait(driver.process, 2000 * time.Millisecond)
    }
    driverJobEnd(driver.job) // the renderers and the GPU process too
    driver.job = 0
    driver.started = false
    // the browser may still hold files of its profile for a moment
    for _ in 0 ..< 5 {
        if os.remove_all(string(driver.profile[:driver.profile_length])) == nil { break }
        time.sleep(200 * time.Millisecond)
    }
}

// --- calls ---

// Send a call and wait for its answer; events that arrive meanwhile are handled. `result` is the answer's result (a JSON value in the temp allocator).
DriverCall :: proc(driver: ^Driver, method: string, params: string = "{}") -> (result: json.Value, error: Error) {
    driver.next_id += 1
    id: int = driver.next_id
    if !WebSocketSend(&driver.ws, fmt.tprintf(`{{"id":%d,"method":"%s","params":%s}}`, id, method, params)) { return nil, .CLOSED }
    deadline: time.Time = time.time_add(time.now(), time.Duration(driver.config.timeout_ms) * time.Millisecond)
    for {
        remaining: time.Duration = time.diff(time.now(), deadline)
        if remaining <= 0 { return nil, .TIMEOUT }
        text, status := WebSocketReceive(&driver.ws, int(time.duration_milliseconds(remaining)) + 1)
        switch status {
        case .MESSAGE:
        case .TIMEOUT: return nil, .TIMEOUT
        case .CLOSED: return nil, .CLOSED
        case .TOO_BIG: return nil, .PROTOCOL
        }
        root, parse_error := json.parse(transmute([]u8)text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
        object, is_object := root.(json.Object)
        if parse_error != .None || !is_object { continue }
        reply_id, is_reply := object["id"]
        if !is_reply {
            driverEvent(driver, object)
            continue
        }
        if number, is_number := reply_id.(json.Integer); !is_number || int(number) != id { continue }     // the answer to a call that nobody waits for
        if failure, failed := object["error"]; failed {
            // CDP: {"code":..,"message":..}, BiDi: "error" is a name and "message" the text
            message: string = jsonText(jsonPath(failure, "message"))
            if len(message) == 0 { message = fmt.tprintf("%s %s", jsonText(failure), jsonText(object["message"])) }
            driverSetError(driver, fmt.tprintf("%s: %s", method, message))
            return nil, .PROTOCOL
        }
        return object["result"], .NONE
    }
}

// A call whose answer nobody waits for (the answer arrives later and is dropped)
DriverSend :: proc(driver: ^Driver, method: string, params: string = "{}") -> bool {
    driver.next_id += 1
    return WebSocketSend(&driver.ws, fmt.tprintf(`{{"id":%d,"method":"%s","params":%s}}`, driver.next_id, method, params))
}

// Let the browser work for `ms`: events (console errors, file choosers) are handled meanwhile
DriverWait :: proc(driver: ^Driver, ms: int) {
    deadline: time.Time = time.time_add(time.now(), time.Duration(ms) * time.Millisecond)
    for {
        remaining: time.Duration = time.diff(time.now(), deadline)
        if remaining <= 0 || !driver.ws.open { return }
        text, status := WebSocketReceive(&driver.ws, int(time.duration_milliseconds(remaining)) + 1)
        if status != .MESSAGE { return }
        root, parse_error := json.parse(transmute([]u8)text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
        object, is_object := root.(json.Object)
        if parse_error == .None && is_object {
            if _, is_reply := object["id"]; !is_reply { driverEvent(driver, object) }
        }
    }
}

// The id of the unpacked extension (DriverConfig.extension, Chrome and Edge) with this manifest name: the host of its pages, `chrome-extension://<id>/options/options.html`. The browser's own
// chrome://extensions page knows it (a service worker target only exists once the worker was woken, and the browser's built in extensions have targets too), so this navigates the tab there:
// navigate again afterwards. "" when it is not found. Valid until the next call.
DriverExtensionId :: proc(driver: ^Driver, name: string) -> string {
    if driver.protocol != .CDP { return "" }
    // loaded through Extensions.loadUnpacked, which answers with the id
    if driver.extension_length > 0 { return string(driver.extension_id[:driver.extension_length]) }
    if DriverNavigate(driver, "chrome://extensions/") != .NONE { return "" }
    expression: string = fmt.tprintf("chrome.developerPrivate.getExtensionsInfo().then(list => (list.find(e => e.location === 'UNPACKED' && e.name === %s) || {{id: ''}}).id)", quote(name))
    id, error := DriverEvaluate(driver, expression)
    if error != .NONE || len(id) > len(driver.extension_id) { return "" }
    copy(driver.extension_id[:], id)
    return string(driver.extension_id[:len(id)])
}

// Load a page and wait until it says it is loaded
DriverNavigate :: proc(driver: ^Driver, url: string) -> Error {
    if driver.protocol == .CDP {
        result, error := DriverCall(driver, "Page.navigate", fmt.tprintf(`{{"url":%s}}`, quote(url)))
        if error != .NONE { return error }
        if failure := jsonText(jsonPath(result, "errorText")); len(failure) > 0 {
            driverSetError(driver, fmt.tprintf("%s: %s", url, failure))
            return .CONNECT_FAILED
        }
    } else {
        if _, error := DriverCall(driver, "browsingContext.navigate", fmt.tprintf(`{{"context":%s,"url":%s,"wait":"complete"}}`, quote(driverContext(driver)), quote(url))); error != .NONE { return error }
    }
    return DriverWaitUntil(driver, "document.readyState === 'complete'")
}

// The page's own value of an expression, as text (`String(expression)`: use JSON.stringify(...) in the expression for an object). A promise is waited for. The text is valid until the next call.
DriverEvaluate :: proc(driver: ^Driver, expression: string) -> (value: string, error: Error) {
    // the exception is caught in the page and told by a marker: Firefox cannot build the details of an exception when a preload script exists ("Missing stack"), and this is the same for both
    wrapped: string = quote(fmt.tprintf("(async () => {{ try {{ return String(await (%s)); }} catch (e) {{ return %s + String((e && e.stack) || e); }} }})()", expression, quote(EXCEPTION_MARK)))
    if driver.protocol == .CDP {
        result, call_error := DriverCall(driver, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s,"returnByValue":true,"awaitPromise":true}}`, wrapped))
        if call_error != .NONE { return "", call_error }
        if details, thrown := jsonPath(result, "exceptionDetails").(json.Object); thrown {
            text: string = jsonText(jsonPath(details["exception"], "description"))
            driverSetError(driver, text if len(text) > 0 else jsonText(details["text"]))
            return "", .SCRIPT
        }
        return driverResult(driver, jsonText(jsonPath(result, "result", "value")))
    }
    result, call_error := DriverCall(driver, "script.evaluate", fmt.tprintf(`{{"expression":%s,"target":{{"context":%s}},"awaitPromise":true,"resultOwnership":"none"}}`, wrapped, quote(driverContext(driver))))
    if call_error != .NONE { return "", call_error }
    if jsonText(jsonPath(result, "type")) == "exception" {
        driverSetError(driver, jsonText(jsonPath(result, "exceptionDetails", "text")))
        return "", .SCRIPT
    }
    return driverResult(driver, jsonText(jsonPath(result, "result", "value")))
}

EXCEPTION_MARK :: "__DRIVE_EXCEPTION__:"

// A value that the page's wrapper marked as an exception is a SCRIPT error with its text
@(private)
driverResult :: proc(driver: ^Driver, value: string) -> (string, Error) {
    if strings.has_prefix(value, EXCEPTION_MARK) {
        driverSetError(driver, value[len(EXCEPTION_MARK):])
        return "", .SCRIPT
    }
    return value, .NONE
}

// Wait until an expression of the page is true
DriverWaitUntil :: proc(driver: ^Driver, expression: string, timeout_ms: int = 0) -> Error {
    limit: int = timeout_ms if timeout_ms > 0 else driver.config.timeout_ms
    deadline: time.Time = time.time_add(time.now(), time.Duration(limit) * time.Millisecond)
    for time.diff(time.now(), deadline) > 0 {
        value, error := DriverEvaluate(driver, expression)
        if error == .NONE && value == "true" { return .NONE }
        if error == .CLOSED { return error }
        DriverWait(driver, 50)
    }
    return .TIMEOUT
}

// A click of the left mouse button at a point of the viewport (a person's click: the browser allows what needs a gesture, a file chooser or a download)
DriverClick :: proc(driver: ^Driver, x: f64, y: f64) -> Error {
    if driver.protocol == .CDP {
        for kind in ([?]string{"mouseMoved", "mousePressed", "mouseReleased"}) {
            buttons: int = 1 if kind == "mousePressed" else 0
            if _, error := DriverCall(driver, "Input.dispatchMouseEvent", fmt.tprintf(`{{"type":"%s","x":%v,"y":%v,"button":"left","buttons":%d,"clickCount":1}}`, kind, x, y, buttons)); error != .NONE { return error }
        }
        return .NONE
    }
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(
        `{{"context":%s,"actions":[{{"type":"pointer","id":"mouse","parameters":{{"pointerType":"mouse"}},"actions":[{{"type":"pointerMove","x":%d,"y":%d}},{{"type":"pointerDown","button":0}},{{"type":"pointerUp","button":0}}]}}]}}`,
        quote(driverContext(driver)), int(x), int(y)))
    return error
}

// Type text into what has the focus
DriverType :: proc(driver: ^Driver, text: string) -> Error {
    if driver.protocol == .CDP {
        _, error := DriverCall(driver, "Input.insertText", fmt.tprintf(`{{"text":%s}}`, quote(text)))
        return error
    }
    actions: strings.Builder
    strings.builder_init(&actions, context.temp_allocator)
    for character in text {
        one: string = quote(fmt.tprintf("%c", character))
        fmt.sbprintf(&actions, `%s{{"type":"keyDown","value":%s}},{{"type":"keyUp","value":%s}}`, "," if strings.builder_len(actions) > 0 else "", one, one)
    }
    _, error := DriverCall(driver, "input.performActions", fmt.tprintf(`{{"context":%s,"actions":[{{"type":"key","id":"keyboard","actions":[%s]}}]}}`, quote(driverContext(driver)), strings.to_string(actions)))
    return error
}

// The picture of the page as base64 PNG text (temp allocator, valid until the temp allocator is cleared)
@(private)
driverCapture :: proc(driver: ^Driver) -> (data: string, error: Error) {
    result: json.Value
    if driver.protocol == .CDP {
        result, error = DriverCall(driver, "Page.captureScreenshot", `{"format":"png"}`)
    } else {
        result, error = DriverCall(driver, "browsingContext.captureScreenshot", fmt.tprintf(`{{"context":%s}}`, quote(driverContext(driver))))
    }
    if error != .NONE { return "", error }
    data = jsonText(jsonPath(result, "data"))
    if len(data) == 0 { return "", .PROTOCOL }
    return data, .NONE
}

// The picture of the page as a PNG file
DriverScreenshot :: proc(driver: ^Driver, path: string) -> Error {
    data, error := driverCapture(driver)
    if error != .NONE { return error }
    png, decode_error := base64.decode(data, allocator = context.temp_allocator)
    if decode_error != nil || len(png) == 0 { return .PROTOCOL }
    if os.write_entire_file(path, png) != nil { return .FILE }
    return .NONE
}

// How many different colors the picture of the page has, counted up to `limit` (it stops there): a page that was started and drew nothing is one color. Decodes the PNG of a screenshot, so it
// is for a test, not for a loop.
DriverPictureColors :: proc(driver: ^Driver, limit: int) -> (colors: int, error: Error) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    data, capture_error := driverCapture(driver)
    if capture_error != .NONE { return 0, capture_error }
    file, decode_error := base64.decode(data, allocator = context.temp_allocator)
    if decode_error != nil { return 0, .PROTOCOL }
    image, image_error := png.load_from_bytes(file, allocator = context.temp_allocator)
    if image_error != nil || image.depth != 8 || image.channels < 3 { return 0, .PROTOCOL }
    pixels: []u8 = image.pixels[:]
    seen: map[u32]struct{}
    seen.allocator = context.temp_allocator
    for i := 0; i + image.channels <= len(pixels); i += image.channels {
        seen[u32(pixels[i]) << 16 | u32(pixels[i + 1]) << 8 | u32(pixels[i + 2])] = {}
        if len(seen) >= limit { break }
    }
    return len(seen), .NONE
}

// The share (0 to 1) of the pixels of the picture of the page that differ from the PNG file `golden` by more than `tolerance` in a color channel (the edges of letters differ a little between
// browsers). 1 when the sizes differ. .FILE when the golden is missing: make it with DriverScreenshot once and look at it.
DriverPictureDiff :: proc(driver: ^Driver, golden: string, tolerance: int = 8) -> (ratio: f64, error: Error) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    if !os.exists(golden) { return 1, .FILE }
    data, capture_error := driverCapture(driver)
    if capture_error != .NONE { return 1, capture_error }
    file, decode_error := base64.decode(data, allocator = context.temp_allocator)
    if decode_error != nil { return 1, .PROTOCOL }
    now, now_error := png.load_from_bytes(file, allocator = context.temp_allocator)
    before, before_error := png.load_from_file(golden, allocator = context.temp_allocator)
    if now_error != nil || before_error != nil || now.depth != 8 || before.depth != 8 || now.channels < 3 || before.channels < 3 { return 1, .PROTOCOL }
    if now.width != before.width || now.height != before.height { return 1, .NONE }
    different: int
    for pixel in 0 ..< now.width * now.height {
        for channel in 0 ..< 3 {
            a: int = int(now.pixels[pixel * now.channels + channel])
            b: int = int(before.pixels[pixel * before.channels + channel])
            if abs(a - b) > tolerance {
                different += 1
                break
            }
        }
    }
    return f64(different) / f64(now.width * now.height), .NONE
}

// A number that is the same for two pictures of the page that are the same (a hash of the PNG; the same pixels give the same PNG)
DriverPictureHash :: proc(driver: ^Driver) -> (hash: u64, error: Error) {
    // the picture is a few hundred KB of text: give it back at once, a wait takes many of them
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    data, capture_error := driverCapture(driver)
    if capture_error != .NONE { return 0, capture_error }
    hash = 14695981039346656037 // FNV-1a
    for b in transmute([]u8)data {
        hash = (hash ~ u64(b)) * 1099511628211
    }
    return hash, .NONE
}

// Wait until the picture of the page has not changed for `quiet_ms` (the default 200): for a canvas that is drawn in the frames after a click, where there is no event to wait for. A page that
// always moves (a blinking cursor, an animation) never gets quiet: .TIMEOUT after `timeout_ms` (0 - the driver's timeout).
DriverWaitStable :: proc(driver: ^Driver, quiet_ms: int = 200, timeout_ms: int = 0) -> Error {
    limit: int = timeout_ms if timeout_ms > 0 else driver.config.timeout_ms
    deadline: time.Time = time.time_add(time.now(), time.Duration(limit) * time.Millisecond)
    last, error := DriverPictureHash(driver)
    if error != .NONE { return error }
    since: time.Time = time.now()
    for time.diff(time.now(), deadline) > 0 {
        DriverWait(driver, 30)
        hash: u64
        hash, error = DriverPictureHash(driver)
        if error != .NONE { return error }
        if hash != last {
            last = hash
            since = time.now()
        } else if time.diff(since, time.now()) >= time.Duration(quiet_ms) * time.Millisecond {
            return .NONE
        }
    }
    return .TIMEOUT
}

// Wait until the picture differs from the one with hash `before` (take it with DriverPictureHash before the click) and is quiet again: the page reacted and finished drawing
DriverWaitChanged :: proc(driver: ^Driver, before: u64, quiet_ms: int = 200, timeout_ms: int = 0) -> Error {
    limit: int = timeout_ms if timeout_ms > 0 else driver.config.timeout_ms
    deadline: time.Time = time.time_add(time.now(), time.Duration(limit) * time.Millisecond)
    for time.diff(time.now(), deadline) > 0 {
        hash, error := DriverPictureHash(driver)
        if error != .NONE { return error }
        if hash != before { return DriverWaitStable(driver, quiet_ms, int(time.diff(time.now(), deadline) / time.Millisecond)) }
        DriverWait(driver, 30)
    }
    return .TIMEOUT
}

// The file that the next file chooser of the page gets (a page can only open it after a click: click, then DriverWait). The path is a path of this machine.
DriverAnswerFileChooser :: proc(driver: ^Driver, path: string) {
    driver.pending_length = copy(driver.pending_file[:], path)
}

// How many file choosers were answered so far
DriverFileDialogs :: proc(driver: ^Driver) -> int {
    return driver.file_dialogs
}

// Run a script (JavaScript statements) in every page that is loaded from now on, before the scripts of the page: to wrap what the page uses (Navigate comes after this).
DriverPreload :: proc(driver: ^Driver, script: string) -> Error {
    if driver.protocol == .CDP {
        _, error := DriverCall(driver, "Page.addScriptToEvaluateOnNewDocument", fmt.tprintf(`{{"source":%s}}`, quote(script)))
        return error
    }
    _, error := DriverCall(driver, "script.addPreloadScript", fmt.tprintf(`{{"functionDeclaration":%s}}`, quote(fmt.tprintf("() => {{ %s }}", script))))
    return error
}

// Remember the audio contexts the page makes (call it before DriverNavigate), so DriverAudio can say whether the page's sound ran while the browser is muted
DriverTrackAudio :: proc(driver: ^Driver) -> Error {
    return DriverPreload(driver, `const Original = window.AudioContext; if (Original) { window.__driveAudio = []; const Tracked = function (...a) { const c = new Original(...a); window.__driveAudio.push(c); return c; }; Tracked.prototype = Original.prototype; window.AudioContext = Tracked; }`)
}

// The audio contexts of the page as "state:seconds,state:seconds" (running:1.25 - a context that runs and has played for 1.25 s of its own time); "" when the page made none
DriverAudio :: proc(driver: ^Driver) -> string {
    value, _ := DriverEvaluate(driver, "(window.__driveAudio || []).map(c => c.state + ':' + c.currentTime.toFixed(2)).join(',')")
    return value
}

// Remember what the page saves as a download (an anchor with `download` that is clicked): a headless browser has no place to put it and no event for all browsers. Call it after each navigation.
DriverTrackDownloads :: proc(driver: ^Driver) -> Error {
    _, error := DriverEvaluate(driver, `(() => { if (!window.__driveDownloads) { window.__driveDownloads = []; const click = HTMLAnchorElement.prototype.click;
        HTMLAnchorElement.prototype.click = function () { const a = this; if (a.download) { fetch(a.href).then(r => r.arrayBuffer()).then(b => window.__driveDownloads.push(a.download + ':' + b.byteLength)); } return click.call(this); }; } return 'tracking'; })()`)
    return error
}

// The downloads so far as "name:bytes,name:bytes"
DriverDownloads :: proc(driver: ^Driver) -> string {
    value, _ := DriverEvaluate(driver, "window.__driveDownloads ? window.__driveDownloads.join(',') : ''")
    return value
}

// What the page wrote to its console as an error (an exception, console.error, a failed load), a line each
DriverConsoleErrors :: proc(driver: ^Driver) -> string {
    return string(driver.console[:driver.console_length])
}

DriverConsoleClear :: proc(driver: ^Driver) {
    driver.console_length = 0
}

// Everything the page wrote to its console (console.log and the rest too), a line each, the oldest lines dropped when 64 KB are full
DriverLog :: proc(driver: ^Driver) -> string {
    return string(driver.log[:driver.log_length])
}

DriverLogClear :: proc(driver: ^Driver) {
    driver.log_length = 0
}

// Wait until the page wrote a console line that contains `text` (a page that says "ready" or "saved", instead of a fixed wait). Clear the log first when an older line could match. .TIMEOUT
// after `timeout_ms` (0 - the driver's timeout).
DriverWaitForLog :: proc(driver: ^Driver, text: string, timeout_ms: int = 0) -> Error {
    limit: int = timeout_ms if timeout_ms > 0 else driver.config.timeout_ms
    deadline: time.Time = time.time_add(time.now(), time.Duration(limit) * time.Millisecond)
    for {
        if strings.contains(DriverLog(driver), text) { return .NONE }
        if time.diff(time.now(), deadline) <= 0 { return .TIMEOUT }
        DriverWait(driver, 20)
    }
}

// The text of the last error of the browser (the call that failed, and what it said)
DriverLastError :: proc(driver: ^Driver) -> string {
    return string(driver.last_error[:driver.last_error_length])
}

// --- events ---

@(private)
driverContext :: proc(driver: ^Driver) -> string {
    return string(driver.context_id[:driver.context_length])
}

@(private)
driverSetError :: proc(driver: ^Driver, text: string) {
    driver.last_error_length = copy(driver.last_error[:], text)
}

@(private)
driverLogAdd :: proc(driver: ^Driver, text: string) {
    if len(text) == 0 { return }
    if driver.log_length + len(text) + 1 > LOG_CAPACITY {
        half: int = driver.log_length / 2
        copy(driver.log[:], driver.log[half:driver.log_length])
        driver.log_length -= half
    }
    if len(text) + 1 > LOG_CAPACITY { return }
    driver.log_length += copy(driver.log[driver.log_length:], text)
    driver.log[driver.log_length] = '\n'
    driver.log_length += 1
}

@(private)
driverConsoleAdd :: proc(driver: ^Driver, text: string) {
    if len(text) == 0 || driver.console_length >= CONSOLE_CAPACITY - 1 { return }
    driver.console_length += copy(driver.console[driver.console_length:CONSOLE_CAPACITY - 1], text)
    driver.console[driver.console_length] = '\n'
    driver.console_length += 1
}

@(private)
driverEvent :: proc(driver: ^Driver, event: json.Object) {
    method: string = jsonText(event["method"])
    params: json.Value = event["params"]
    switch method {
    case "Runtime.consoleAPICalled":
        line: strings.Builder
        strings.builder_init(&line, context.temp_allocator)
        if arguments, is_array := jsonPath(params, "args").(json.Array); is_array {
            for argument in arguments {
                text: string = jsonText(jsonPath(argument, "value"))
                if len(text) == 0 { text = jsonText(jsonPath(argument, "description")) }
                if strings.builder_len(line) > 0 { strings.write_byte(&line, ' ') }
                strings.write_string(&line, text)
            }
        }
        driverLogAdd(driver, strings.to_string(line))
        if jsonText(jsonPath(params, "type")) == "error" { driverConsoleAdd(driver, strings.to_string(line)) }
    case "Runtime.exceptionThrown":
        details: json.Value = jsonPath(params, "exceptionDetails")
        text: string = jsonText(jsonPath(details, "exception", "description"))
        driverConsoleAdd(driver, text if len(text) > 0 else jsonText(jsonPath(details, "text")))
    case "Log.entryAdded":
        if jsonText(jsonPath(params, "entry", "level")) == "error" { driverConsoleAdd(driver, jsonText(jsonPath(params, "entry", "text"))) }
    case "log.entryAdded":
        driverLogAdd(driver, jsonText(jsonPath(params, "text")))
        if jsonText(jsonPath(params, "level")) == "error" { driverConsoleAdd(driver, jsonText(jsonPath(params, "text"))) }
    case "Page.fileChooserOpened":
        if driver.pending_length == 0 { return }
        node, is_number := jsonPath(params, "backendNodeId").(json.Integer)
        if !is_number { return }
        DriverSend(driver, "DOM.setFileInputFiles", fmt.tprintf(`{{"files":[%s],"backendNodeId":%d}}`, quote(string(driver.pending_file[:driver.pending_length])), node))
        driver.pending_length = 0
        driver.file_dialogs += 1
    case "input.fileDialogOpened":
        if driver.pending_length == 0 { return }
        path: string = string(driver.pending_file[:driver.pending_length])
        // Firefox takes a path of the system it runs on
        when ODIN_OS == .Windows { path, _ = strings.replace_all(path, "/", "\\", context.temp_allocator) }
        DriverSend(driver, "input.setFiles", fmt.tprintf(`{{"context":%s,"element":{{"sharedId":%s}},"files":[%s]}}`,
            quote(jsonText(jsonPath(params, "context"))), quote(jsonText(jsonPath(params, "element", "sharedId"))), quote(path)))
        driver.pending_length = 0
        driver.file_dialogs += 1
    }
}

// --- json helpers ---

// The value at a path of object keys, nil when a key is missing
@(private)
jsonPath :: proc(value: json.Value, keys: ..string) -> json.Value {
    current: json.Value = value
    for key in keys {
        object, is_object := current.(json.Object)
        if !is_object { return nil }
        next, found := object[key]
        if !found { return nil }
        current = next
    }
    return current
}

@(private)
jsonText :: proc(value: json.Value) -> string {
    text, is_string := value.(json.String)
    return string(text) if is_string else ""
}

// A string as JSON text, with its quotes (temp allocator)
@(private)
quote :: proc(text: string) -> string {
    bytes, _ := json.marshal(text, {}, context.temp_allocator)
    return string(bytes)
}

// ============================================================ tests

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
        fmt.printfln("SKIPPED: %s is not installed", BrowserName(browser))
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
            profile: string = fmt.tprintf("%s/odin_utilities_browser_drive_probe_%d", temp, os.get_pid())
            _, probe_out, probe_err, _ := pcap.Exec({command = {BrowserFind(browser), "--headless=new", "--no-sandbox", "--disable-gpu", fmt.tprintf("--user-data-dir=%s", profile), "--dump-dom", "about:blank"}}, context.temp_allocator)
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
    changed: Error = DriverWaitChanged(driver, before, 700) // the click itself changes the button (focus, hover): the quiet time has to be longer than the 400 ms of the page
    if changed != .NONE {
        // not even the button changed: the click was lost (Firefox on a slow Windows runner), once more
        DriverClick(driver, 30, 280)
        changed = DriverWaitChanged(driver, before, 700)
    }
    testing.expect_value(t, changed, Error.NONE)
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
        fmt.printfln("SKIPPED: %s: no audio device for the audio check", name)
    } else {
        runs: string = "window.__driveAudio.length === 1 && window.__driveAudio[0].state === 'running' && window.__driveAudio[0].currentTime > 0"
        started: Error = DriverWaitUntil(driver, runs, 15000)
        if started != .NONE {
            // Chrome on a macOS runner once had nothing running after 5 s. A lost click made no context: only then click again (a second one would be a second context)
            contexts, _ := DriverEvaluate(driver, "String(window.__driveAudio.length)")
            if contexts == "0" {
                DriverClick(driver, 30, 380)
                started = DriverWaitUntil(driver, runs, 15000)
            }
        }
        testing.expectf(t, started == .NONE, "%s: the audio context of the click runs: %v, contexts %q", name, started, DriverAudio(driver))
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

// The WebGL renderer a Chrome reports: the software one by default, the card with `gpu = true`
webglRenderer :: proc(gpu: bool) -> (name: string, ok: bool) {
    driver: ^Driver = new(Driver)
    defer free(driver)
    if DriverStart(driver, {browser = .CHROME, gpu = gpu}) != .NONE { return "", false }
    defer DriverStop(driver)
    value, error := DriverEvaluate(driver, "(() => { const gl = document.createElement('canvas').getContext('webgl2'); if (!gl) return 'none'; const e = gl.getExtension('WEBGL_debug_renderer_info'); return e ? gl.getParameter(e.UNMASKED_RENDERER_WEBGL) : 'unknown' })()")
    if error != .NONE { return "", false }
    return strings.clone(value, context.temp_allocator), true
}

@(test)
test_chrome_gpu_option_chooses_the_renderer :: proc(t: ^testing.T) {
    if BrowserFind(.CHROME) == "" {
        fmt.println("SKIPPED: Chrome is not installed")
        return
    }
    software, software_ok := webglRenderer(false)
    testing.expect(t, software_ok)
    testing.expectf(t, strings.contains(software, "SwiftShader"), "the default is the software renderer, got %q", software)
    card, card_ok := webglRenderer(true)
    testing.expect(t, card_ok)
    if card == "none" {
        fmt.println("SKIPPED: no graphics card gives WebGL here (the option only stops forcing the software renderer)")
        return
    }
    testing.expectf(t, !strings.contains(card, "SwiftShader"), "gpu = true uses the card, got %q", card)
}
