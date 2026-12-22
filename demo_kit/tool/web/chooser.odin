package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:thread"
import browser_drive "../../../browser_automation"
import web_serve "../../../web_file_server"

// A page whose demo opens a file through the chooser of the browser: the button to click (in the 1280 x 720 picture of the page), the file the chooser is answered with and
// the text of the console line the page must not have produced. The check is that the browser opened the chooser, the program took the file and the picture changed.
Chooser :: struct {
    library: string,
    click_x, click_y: f64,
    file: string,
}

CHOOSERS :: [?]Chooser{
    {"meshoptimizer", 62, 50, "assets/gltf/Adventurer.glb"},
}

CHOOSER_WAIT_MS :: 15_000

// Exit codes: 0 passed, 1 failed, 3 the browser is not installed
chooserDrive :: proc(chooser: Chooser, page_directory: string, browser: browser_drive.Browser) -> int {
    name: string = browser_drive.BrowserName(browser)
    file, file_error := filepath.abs(chooser.file, context.temp_allocator)
    if file_error != nil || !os.exists(file) {
        fmt.printfln("%s: the file %s is not there", chooser.library, chooser.file)
        return 3
    }

    server: web_serve.Server
    if !web_serve.ServerInit(&server, {directory = page_directory, port = 0}) {
        fmt.eprintln("could not listen on a free port")
        return 1
    }
    defer web_serve.ServerShutdown(&server)
    ServeJob :: struct {
        server: ^web_serve.Server,
        stop: bool,
    }
    job: ServeJob = {server = &server}
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(&job, proc(job: ^ServeJob) {
        web_serve.ServerRun(job.server, &job.stop)
    })
    defer {
        sync.atomic_store(&job.stop, true)
        thread.join(runner)
        thread.destroy(runner)
    }

    driver: ^browser_drive.Driver = new(browser_drive.Driver)
    defer free(driver)
    #partial switch error := browser_drive.DriverStart(driver, {browser = browser}); error {
    case .NONE:
    case .NO_BROWSER:
        fmt.printfln("%s is not installed: the chooser check was not run", name)
        return 3
    case:
        fmt.printfln("%s did not start: %v %s", name, error, browser_drive.DriverLastError(driver))
        return 1
    }
    defer browser_drive.DriverStop(driver)

    failures: int
    check :: proc(failures: ^int, ok: bool, what: string, detail: string = "") {
        if ok { return }
        failures^ += 1
        fmt.printfln("  FAIL %s %s", what, detail)
    }
    check(&failures, browser_drive.DriverNavigate(driver, fmt.tprintf("http://127.0.0.1:%d/", server.port)) == .NONE, "the page loads", browser_drive.DriverLastError(driver))
    check(&failures, browser_drive.DriverWaitUntil(driver, "window.odinStarted === true") == .NONE, "the page starts")
    browser_drive.DriverWaitStable(driver, 300, CHOOSER_WAIT_MS)
    before, _ := browser_drive.DriverPictureHash(driver)

    browser_drive.DriverAnswerFileChooser(driver, file)
    browser_drive.DriverClick(driver, chooser.click_x, chooser.click_y)
    check(&failures, browser_drive.DriverWaitUntil(driver, "(window.fileBrowserPicksTaken || 0) >= 1", CHOOSER_WAIT_MS) == .NONE, "the program takes the chosen file")
    check(&failures, browser_drive.DriverWaitChanged(driver, before, 500, CHOOSER_WAIT_MS) == .NONE, "the picture changes after the file was opened")
    check(&failures, browser_drive.DriverFileDialogs(driver) == 1, "the button opens the file chooser of the browser")
    check(&failures, len(browser_drive.DriverConsoleErrors(driver)) == 0, "the page has no console errors", browser_drive.DriverConsoleErrors(driver))

    if failures > 0 { return 1 }
    fmt.printfln("%s chooser: %s opened in the page (%s)", chooser.library, chooser.file, name)
    return 0
}
